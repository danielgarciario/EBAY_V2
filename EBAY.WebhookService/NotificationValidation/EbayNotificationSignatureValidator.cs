using EBAY.Shared;
using EBAYHttpClient;
using EBAY.WebhookService.Options;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Options;
using System.Security.Cryptography;
using System.Text.Json;

namespace EBAY.WebhookService.NotificationValidation;

public interface IEbayNotificationSignatureValidator
{
    Task<Result<bool, MiError>> ValidateAsync(string? encodedHeader, byte[] payload, CancellationToken cancellationToken);
}

public sealed class EbayNotificationSignatureValidator(IEBayHttpClientFactory httpClientFactory, IMemoryCache cache, IOptions<EbayWebhookOptions> options, ILogger<EbayNotificationSignatureValidator> log) : IEbayNotificationSignatureValidator
{
    private static readonly TimeSpan KeyCacheDuration = TimeSpan.FromHours(1);

    public async Task<Result<bool, MiError>> ValidateAsync(string? encodedHeader, byte[] payload, CancellationToken cancellationToken)
    {
        if (!EbaySignatureHeaderParser.TryParse(encodedHeader, out var header) || header is null) return false;
        if (!string.Equals(header.Algorithm, "ECDSA", StringComparison.OrdinalIgnoreCase)) return false;

        var keyResult = await GetPublicKeyAsync(header.KeyId, cancellationToken).ConfigureAwait(false);
        if (keyResult.IsErr) return keyResult.Error;
        var key = keyResult.Value;
        if (!string.Equals(header.Digest, key.Digest, StringComparison.OrdinalIgnoreCase) || !string.Equals(key.Algorithm, "ECDSA", StringComparison.OrdinalIgnoreCase)) return false;

        try
        {
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportSubjectPublicKeyInfo(Convert.FromBase64String(RemovePemMarkers(key.Key)), out _);
            var hashAlgorithm = header.Digest.ToUpperInvariant() switch { "SHA1" => HashAlgorithmName.SHA1, "SHA256" => HashAlgorithmName.SHA256, _ => default };
            if (hashAlgorithm == default) return false;
            return ecdsa.VerifyData(payload, Convert.FromBase64String(header.Signature), hashAlgorithm, DSASignatureFormat.Rfc3279DerSequence);
        }
        catch (CryptographicException ex) { log.LogWarning(ex, "Die eBay-Signatur enthält keine verwendbare öffentliche Schlüssel- oder Signaturcodierung."); return false; }
        catch (FormatException) { return false; }
    }

    private async Task<Result<EbayPublicKey, MiError>> GetPublicKeyAsync(string keyId, CancellationToken cancellationToken)
    {
        if (cache.TryGetValue(keyId, out EbayPublicKey? cached) && cached is not null) return cached;
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromSeconds(options.Value.PublicKeyRequestTimeoutSeconds));
        try
        {
            using var client = httpClientFactory.GetEbayApplicationHttpClient();
            using var response = await client.GetAsync($"/commerce/notification/v1/public_key/{Uri.EscapeDataString(keyId)}", timeout.Token).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode) return await MiError.FromHttpResponse(response).ConfigureAwait(false);
            var key = await response.Content.ReadFromJsonAsync<EbayPublicKey>(timeout.Token).ConfigureAwait(false);
            if (key is null || string.IsNullOrWhiteSpace(key.Key) || string.IsNullOrWhiteSpace(key.Algorithm) || string.IsNullOrWhiteSpace(key.Digest)) return MiError.FromMsg("eBay hat keine gültige öffentliche Schlüsselantwort geliefert.");
            cache.Set(keyId, key, KeyCacheDuration);
            return key;
        }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested)
        {
            return MiError.FromMsg($"Die eBay-Antwort für den öffentlichen Schlüssel hat das Zeitlimit von {options.Value.PublicKeyRequestTimeoutSeconds} Sekunden überschritten.");
        }
        catch (Exception ex) { return MiError.FromException(ex); }
    }

    private static string RemovePemMarkers(string value) => value.Replace("-----BEGIN PUBLIC KEY-----", string.Empty, StringComparison.Ordinal).Replace("-----END PUBLIC KEY-----", string.Empty, StringComparison.Ordinal).Replace("\r", string.Empty).Replace("\n", string.Empty).Trim();
    private sealed record EbayPublicKey(string Key, string Algorithm, string Digest);
}
