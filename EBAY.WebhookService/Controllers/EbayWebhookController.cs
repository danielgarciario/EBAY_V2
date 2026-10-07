using EBAY.WebhookService.EndpointVerification;
using EBAY.WebhookService.NotificationValidation;
using EBAY.WebhookService.Processing;
using EBAY.OrdersService.Webhooks;
using Microsoft.AspNetCore.Mvc;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace EBAY.WebhookService.Controllers;

[ApiController]
[Route("webhooks/ebay")]
public sealed class EbayWebhookController(IEndpointChallengeResponseGenerator challengeResponseGenerator, IEbayNotificationSignatureValidator signatureValidator, IWebhookReceptionStore receptionStore, WebhookProcessingQueue processingQueue, ILogger<EbayWebhookController> log) : ControllerBase
{
    [HttpGet]
    public IActionResult Verify([FromQuery(Name = "challenge_code")] string? challengeCode)
    {
        if (string.IsNullOrWhiteSpace(challengeCode))
        {
            return BadRequest(new { error = "Ungültiger eBay-Verifizierungscode." });
        }

        return Ok(new { challengeResponse = challengeResponseGenerator.Generate(challengeCode) });
    }

    [HttpPost]
    public async Task<IActionResult> Receive(CancellationToken cancellationToken)
    {
        var payload = await ReadPayloadAsync(cancellationToken).ConfigureAwait(false);
        if (payload is null) return StatusCode(StatusCodes.Status412PreconditionFailed);
        // The delivery peer can abort the request while its signature key is being fetched.
        // Signature validation has its own short timeout and must not inherit RequestAborted.
        var validSignature = await signatureValidator.ValidateAsync(Request.Headers["X-EBAY-SIGNATURE"], payload, CancellationToken.None).ConfigureAwait(false);
        if (validSignature.IsErr)
        {
            log.LogError("No se pudo validar la firma de eBay: {Error}", validSignature.Error.MsgErr);
            return StatusCode(StatusCodes.Status503ServiceUnavailable);
        }
        if (!validSignature.Value) return StatusCode(StatusCodes.Status412PreconditionFailed);

        var text = TryDecodeUtf8(payload);
        var notification = TryReadNotification(text);
        if (notification is null || !IsSupportedTopic(notification.Value.Topic)) return StatusCode(StatusCodes.Status412PreconditionFailed);
        var stored = await receptionStore.StoreAsync(new WebhookReceptionToStore(notification.Value.NotificationId, notification.Value.Topic, text!, Convert.ToHexStringLower(SHA256.HashData(payload))), cancellationToken).ConfigureAwait(false);
        if (stored.IsErr)
        {
            log.LogError("No se pudo guardar el webhook eBay {NotificationId}: {Error}", notification.Value.NotificationId, stored.Error.MsgErr);
            return StatusCode(StatusCodes.Status503ServiceUnavailable);
        }
        if (stored.Value.WasInserted && string.Equals(notification.Value.Topic, "ORDER_CONFIRMATION", StringComparison.Ordinal)) processingQueue.TryEnqueue(stored.Value.Id);
        return Ok();
    }

    private async Task<byte[]?> ReadPayloadAsync(CancellationToken cancellationToken)
    {
        try
        {
            using var memory = new MemoryStream();
            await Request.Body.CopyToAsync(memory, cancellationToken).ConfigureAwait(false);
            return memory.Length is > 0 and <= 1_048_576 ? memory.ToArray() : null;
        }
        catch (IOException) { return null; }
    }

    private static string? TryDecodeUtf8(byte[] payload)
    {
        try { return new UTF8Encoding(false, true).GetString(payload); }
        catch (DecoderFallbackException) { return null; }
    }

    private static (string Topic, string NotificationId)? TryReadNotification(string? payload)
    {
        if (string.IsNullOrWhiteSpace(payload)) return null;
        try
        {
            using var document = JsonDocument.Parse(payload);
            var root = document.RootElement;
            if (!root.TryGetProperty("metadata", out var metadata) || !root.TryGetProperty("notification", out var notification)) return null;
            var topic = metadata.TryGetProperty("topic", out var topicValue) ? topicValue.GetString() : null;
            var id = notification.TryGetProperty("notificationId", out var idValue) ? idValue.GetString() : null;
            return string.IsNullOrWhiteSpace(topic) || string.IsNullOrWhiteSpace(id) ? null : (topic, id);
        }
        catch (JsonException) { return null; }
    }

    private static bool IsSupportedTopic(string topic) => topic is "ORDER_CONFIRMATION" or "MARKETPLACE_ACCOUNT_DELETION";
}
