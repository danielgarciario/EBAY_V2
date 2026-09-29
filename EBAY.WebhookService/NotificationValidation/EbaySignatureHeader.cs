namespace EBAY.WebhookService.NotificationValidation;

public sealed record EbaySignatureHeader(string Algorithm, string KeyId, string Signature, string Digest);
