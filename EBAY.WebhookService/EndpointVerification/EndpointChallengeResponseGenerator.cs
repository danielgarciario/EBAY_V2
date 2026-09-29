using EBAY.WebhookService.Options;
using Microsoft.Extensions.Options;
using System.Security.Cryptography;
using System.Text;

namespace EBAY.WebhookService.EndpointVerification;

public sealed class EndpointChallengeResponseGenerator : IEndpointChallengeResponseGenerator
{
    private readonly EbayWebhookOptions options;

    public EndpointChallengeResponseGenerator(IOptions<EbayWebhookOptions> options)
    {
        this.options = options.Value;
    }

    public string Generate(string challengeCode)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(challengeCode);

        var value = string.Concat(challengeCode, options.VerificationToken, options.Endpoint);
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(value));
        return Convert.ToHexStringLower(hash);
    }
}
