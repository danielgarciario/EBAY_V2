using EBAY.WebhookService.EndpointVerification;
using EBAY.WebhookService.Options;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace EBAY.WebhookService;

public static class ServiceCollectionExtensions
{
    public static IServiceCollection AddEbayWebhookService(this IServiceCollection services, IConfiguration configuration)
    {
        services.AddOptions<EbayWebhookOptions>()
            .Bind(configuration.GetSection(EbayWebhookOptions.SectionName))
            .Validate(
                options => EbayWebhookOptions.IsValidEndpoint(options.Endpoint),
                "Der eBay-Webhook-Endpunkt muss eine öffentliche HTTPS-URL sein.")
            .Validate(
                options => EbayWebhookOptions.IsValidVerificationToken(options.VerificationToken),
                "Das eBay-Verifizierungstoken muss 32 bis 80 Zeichen enthalten und darf nur Buchstaben, Zahlen, Unterstriche und Bindestriche enthalten.")
            .ValidateOnStart();

        services.AddSingleton<IEndpointChallengeResponseGenerator, EndpointChallengeResponseGenerator>();
        services.AddOptions<WebhookRequestLoggingOptions>()
            .Bind(configuration.GetSection(WebhookRequestLoggingOptions.SectionName));
        services.AddControllers();
        return services;
    }
}
