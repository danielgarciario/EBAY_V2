using System.Text.RegularExpressions;

namespace EBAY.WebhookService.Options;

public sealed partial class EbayWebhookOptions
{
    public const string SectionName = "EBAYWebhook";

    public required string Endpoint { get; init; }

    public required string VerificationToken { get; init; }

    public int PublicKeyRequestTimeoutSeconds { get; init; } = 20;

    public static bool IsValidEndpoint(string? endpoint)
    {
        return Uri.TryCreate(endpoint, UriKind.Absolute, out var uri)
            && uri.Scheme == Uri.UriSchemeHttps
            && !uri.IsLoopback
            && !string.Equals(uri.Host, "localhost", StringComparison.OrdinalIgnoreCase);
    }

    public static bool IsValidVerificationToken(string? verificationToken)
    {
        return !string.IsNullOrWhiteSpace(verificationToken)
            && VerificationTokenPattern().IsMatch(verificationToken);
    }

    [GeneratedRegex("^[A-Za-z0-9_-]{32,80}$", RegexOptions.CultureInvariant)]
    private static partial Regex VerificationTokenPattern();
}
