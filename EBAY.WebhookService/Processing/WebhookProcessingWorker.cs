using EBAY.OrdersService.OrderImport;
using EBAY.OrdersService.Webhooks;
using Microsoft.Extensions.DependencyInjection;
using System.Text.Json;

namespace EBAY.WebhookService.Processing;

public sealed class WebhookProcessingWorker(IServiceScopeFactory scopeFactory, WebhookProcessingQueue queue, ILogger<WebhookProcessingWorker> log) : BackgroundService
{
    private static readonly TimeSpan RetryDelay = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(30);
    private static readonly JsonSerializerOptions JsonOptions = new() { PropertyNameCaseInsensitive = true };

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await RecoverAsync(stoppingToken).ConfigureAwait(false);
        while (!stoppingToken.IsCancellationRequested)
        {
            await RecoverAsync(stoppingToken).ConfigureAwait(false);
            await DrainAsync(stoppingToken).ConfigureAwait(false);
            var waitForSignal = queue.Reader.WaitToReadAsync(stoppingToken).AsTask();
            var waitForPoll = Task.Delay(PollInterval, stoppingToken);
            await Task.WhenAny(waitForSignal, waitForPoll).ConfigureAwait(false);
            while (queue.Reader.TryRead(out _)) { }
        }
    }

    private async Task RecoverAsync(CancellationToken cancellationToken)
    {
        using var scope = scopeFactory.CreateScope();
        var result = await scope.ServiceProvider.GetRequiredService<IWebhookReceptionStore>().RecoverStaleAsync(cancellationToken).ConfigureAwait(false);
        if (result.IsErr) log.LogError("Die Wiederherstellung offener eBay-Webhooks ist fehlgeschlagen: {Error}", result.Error.MsgErr);
    }

    private async Task DrainAsync(CancellationToken cancellationToken)
    {
        while (!cancellationToken.IsCancellationRequested)
        {
            using var scope = scopeFactory.CreateScope();
            var store = scope.ServiceProvider.GetRequiredService<IWebhookReceptionStore>();
            var claim = await store.ClaimNextAsync(cancellationToken).ConfigureAwait(false);
            if (claim.IsErr) { log.LogError("Das Abrufen eines eBay-Webhooks ist fehlgeschlagen: {Error}", claim.Error.MsgErr); return; }
            if (claim.Value is null) return;
            await ProcessAsync(claim.Value, store, scope.ServiceProvider.GetRequiredService<IOrderImportService>(), cancellationToken).ConfigureAwait(false);
        }
    }

    private async Task ProcessAsync(ClaimedWebhookReception reception, IWebhookReceptionStore store, IOrderImportService orders, CancellationToken cancellationToken)
    {
        try
        {
            var envelope = JsonSerializer.Deserialize<OrderConfirmationEnvelope>(reception.Payload, JsonOptions);
            var orderId = envelope?.Notification?.Data?.Order?.OrderId;
            if (string.IsNullOrWhiteSpace(orderId)) throw new InvalidOperationException("Der gespeicherte ORDER_CONFIRMATION-Webhook enthält keine Bestellnummer.");
            var import = await orders.ImportOrderAsync(orderId, cancellationToken).ConfigureAwait(false);
            if (import.Status is OrderImportRunStatus.Completed or OrderImportRunStatus.NoOrders)
            {
                var complete = await store.CompleteAsync(reception.Id, cancellationToken).ConfigureAwait(false);
                if (complete.IsErr) log.LogError("Der eBay-Webhook {NotificationId} wurde importiert, konnte aber nicht als erledigt markiert werden: {Error}", reception.NotificationId, complete.Error.MsgErr);
                return;
            }
            throw new InvalidOperationException(import.ErrorMessage ?? $"Der Bestellimport endete mit Status {import.Status}.");
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { throw; }
        catch (Exception ex)
        {
            log.LogError(ex, "Die Verarbeitung des eBay-Webhooks {NotificationId} ist fehlgeschlagen.", reception.NotificationId);
            var failed = await store.FailAsync(reception.Id, ex.Message, NowBerlinLocal().Add(RetryDelay), cancellationToken).ConfigureAwait(false);
            if (failed.IsErr) log.LogError("Der eBay-Webhook {NotificationId} konnte nicht für einen Wiederholungsversuch markiert werden: {Error}", reception.NotificationId, failed.Error.MsgErr);
        }
    }

    private sealed record OrderConfirmationEnvelope(OrderConfirmationNotification? Notification);
    private sealed record OrderConfirmationNotification(OrderConfirmationData? Data);
    private sealed record OrderConfirmationData(OrderConfirmationOrder? Order);
    private sealed record OrderConfirmationOrder(string? OrderId);

    private static DateTime NowBerlinLocal()
    {
        try { return TimeZoneInfo.ConvertTime(DateTimeOffset.UtcNow, TimeZoneInfo.FindSystemTimeZoneById("W. Europe Standard Time")).DateTime; }
        catch (TimeZoneNotFoundException) { return TimeZoneInfo.ConvertTime(DateTimeOffset.UtcNow, TimeZoneInfo.FindSystemTimeZoneById("Europe/Berlin")).DateTime; }
    }
}
