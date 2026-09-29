using System.Text;
using System.Text.Json;

namespace EBAY.WebhookService.NotificationValidation;

public static class EbaySignatureHeaderParser
{
    public static bool TryParse(string? encodedHeader, out EbaySignatureHeader? signatureHeader)
    {
        signatureHeader = null;
        if (string.IsNullOrWhiteSpace(encodedHeader)) return false;

        try
        {
            var json = Encoding.UTF8.GetString(Convert.FromBase64String(encodedHeader));
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object
                || !root.TryGetProperty("alg", out var algorithm)
                || !root.TryGetProperty("kid", out var keyId)
                || !root.TryGetProperty("signature", out var signature)
                || !root.TryGetProperty("digest", out var digest)) return false;

            var values = new[] { algorithm.GetString(), keyId.GetString(), signature.GetString(), digest.GetString() };
            if (values.Any(string.IsNullOrWhiteSpace)) return false;

            signatureHeader = new EbaySignatureHeader(values[0]!, values[1]!, values[2]!, values[3]!);
            return true;
        }
        catch (FormatException) { return false; }
        catch (JsonException) { return false; }
    }
}
