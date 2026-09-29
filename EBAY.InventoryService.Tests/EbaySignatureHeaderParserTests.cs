using EBAY.WebhookService.NotificationValidation;
using System.Text;

namespace EBAY.InventoryService.Tests;

public sealed class EbaySignatureHeaderParserTests
{
    [Fact]
    public void TryParse_ReadsBase64EncodedEbayHeader()
    {
        var encoded = Convert.ToBase64String(Encoding.UTF8.GetBytes("{\"alg\":\"ECDSA\",\"kid\":\"key-1\",\"signature\":\"signature\",\"digest\":\"SHA1\"}"));

        var valid = EbaySignatureHeaderParser.TryParse(encoded, out var header);

        Assert.True(valid);
        Assert.Equal("key-1", header!.KeyId);
    }

    [Theory]
    [InlineData("invalid")]
    [InlineData("e30=")]
    public void TryParse_RejectsMalformedHeaders(string encoded)
    {
        Assert.False(EbaySignatureHeaderParser.TryParse(encoded, out _));
    }
}
