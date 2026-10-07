using EBAYHttpClient.Options;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

namespace EBAYHttpClient.Services;

public interface IApplicationOAuthTokenService
{
    Task<string> GetAccessTokenAsync(CancellationToken cancellationToken = default);
}

public sealed class ApplicationOAuthTokenService(IHttpClientFactory httpClientFactory, IOptions<EBAYClientOptions> options, ILogger<ApplicationOAuthTokenService> log) : IApplicationOAuthTokenService
{
    private readonly SemaphoreSlim gate = new(1, 1);
    private readonly EBAYClientOptions clientOptions = options.Value;
    private ApplicationTokenResponse? cachedToken;

    public async Task<string> GetAccessTokenAsync(CancellationToken cancellationToken = default)
    {
        await gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (cachedToken is { } token && token.ExpiresAtUtc > DateTimeOffset.UtcNow.AddMinutes(1)) return token.AccessToken;
            using var request = new HttpRequestMessage(HttpMethod.Post, "/identity/v1/oauth2/token")
            {
                Content = new FormUrlEncodedContent(new Dictionary<string, string>
                {
                    ["grant_type"] = "client_credentials",
                    ["scope"] = "https://api.ebay.com/oauth/api_scope"
                })
            };
            request.Headers.Authorization = new AuthenticationHeaderValue("Basic", Convert.ToBase64String(System.Text.Encoding.ASCII.GetBytes($"{clientOptions.Appid}:{clientOptions.Certid}")));
            using var response = await httpClientFactory.CreateClient(Constantes.HttpclientOauth2).SendAsync(request, cancellationToken).ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
            var body = await response.Content.ReadFromJsonAsync<ApplicationTokenResponseDto>(cancellationToken).ConfigureAwait(false) ?? throw new InvalidOperationException("Die eBay-OAuth-Antwort enthält keinen Anwendungstoken.");
            if (string.IsNullOrWhiteSpace(body.AccessToken) || body.ExpiresIn <= 0) throw new InvalidOperationException("Die eBay-OAuth-Antwort enthält einen ungültigen Anwendungstoken.");
            cachedToken = new ApplicationTokenResponse(body.AccessToken, DateTimeOffset.UtcNow.AddSeconds(body.ExpiresIn));
            return cachedToken.AccessToken;
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            log.LogWarning("Der Abruf eines eBay-Anwendungstokens wurde abgebrochen oder hat sein Zeitlimit erreicht.");
            throw;
        }
        finally { gate.Release(); }
    }

    private sealed record ApplicationTokenResponse(string AccessToken, DateTimeOffset ExpiresAtUtc);
    private sealed class ApplicationTokenResponseDto
    {
        [System.Text.Json.Serialization.JsonPropertyName("access_token")]
        public string? AccessToken { get; init; }

        [System.Text.Json.Serialization.JsonPropertyName("expires_in")]
        public int ExpiresIn { get; init; }
    }
}
