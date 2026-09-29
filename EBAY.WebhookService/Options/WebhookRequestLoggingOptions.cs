namespace EBAY.WebhookService.Options;

public sealed class WebhookRequestLoggingOptions
{
    public const string SectionName = "WebhookRequestLogging";

    public int MaxBodyLength { get; init; } = 65536;
}
