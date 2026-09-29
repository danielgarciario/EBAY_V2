using EBAY.WebhookService.EndpointVerification;
using EBAY.WebhookService.Options;
using Microsoft.Extensions.Options;

namespace EBAY.InventoryService.Tests;

public sealed class EndpointChallengeResponseGeneratorTests
{
    [Fact]
    public void Generate_HashesChallengeTokenAndEndpointInRequiredOrder()
    {
        var options = Options.Create(new EbayWebhookOptions
        {
            Endpoint = "c",
            VerificationToken = "b"
        });
        var generator = new EndpointChallengeResponseGenerator(options);

        var response = generator.Generate("a");

        Assert.Equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", response);
    }

    [Theory]
    [InlineData("https://c-app01-d56b.cn1000375.coag/webhooks/ebay", true)]
    [InlineData("http://c-app01-d56b.cn1000375.coag/webhooks/ebay", false)]
    [InlineData("https://localhost/webhooks/ebay", false)]
    public void IsValidEndpoint_RequiresPublicHttps(string endpoint, bool expected)
    {
        Assert.Equal(expected, EbayWebhookOptions.IsValidEndpoint(endpoint));
    }

    [Theory]
    [InlineData("01234567890123456789012345678901", true)]
    [InlineData("abc_def-01234567890123456789012345", true)]
    [InlineData("short", false)]
    [InlineData("0123456789012345678901234567890!", false)]
    public void IsValidVerificationToken_EnforcesEbayContract(string verificationToken, bool expected)
    {
        Assert.Equal(expected, EbayWebhookOptions.IsValidVerificationToken(verificationToken));
    }
}
