namespace EBAY.WebhookService.EndpointVerification;

public interface IEndpointChallengeResponseGenerator
{
    string Generate(string challengeCode);
}
