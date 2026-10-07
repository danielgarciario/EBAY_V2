using EBAY.WebhookService;
using EBAY.WebhookService.Middleware;
using EBAY.OrdersService;
using Serilog;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddSerilog((services, configuration) => configuration.ReadFrom.Configuration(builder.Configuration));
builder.Services.AddEbayWebhookService(builder.Configuration);
builder.Services.AddEbayOrdersService(builder.Configuration);

var app = builder.Build();

app.UseMiddleware<WebhookRequestLoggingMiddleware>();
app.MapControllers();

app.Run();

public partial class Program;
