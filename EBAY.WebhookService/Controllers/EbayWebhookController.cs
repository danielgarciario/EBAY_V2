using EBAY.WebhookService.EndpointVerification;
using Microsoft.AspNetCore.Mvc;

namespace EBAY.WebhookService.Controllers;

[ApiController]
[Route("webhooks/ebay")]
public sealed class EbayWebhookController(IEndpointChallengeResponseGenerator challengeResponseGenerator) : ControllerBase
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
    public IActionResult Receive() => StatusCode(StatusCodes.Status503ServiceUnavailable);
}
