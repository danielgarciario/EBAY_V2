using Microsoft.AspNetCore.Mvc;

namespace EBAY.WebhookService.Controllers;

[ApiController]
[Route("health")]
public sealed class HealthController : ControllerBase
{
    [HttpGet]
    public IActionResult Get() => Ok();
}
