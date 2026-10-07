namespace EBAYHttpClient;

public interface IEBayHttpClientFactory
{
    /// <summary>
    /// EBAY Client para acceder con el TOKEN del usuario.
    /// </summary>
    /// <returns></returns>
    HttpClient GetEbayHttpClient();
    /// <summary>
    /// EBAY Client para acceder con el Token de la applicacion
    /// </summary>
    /// <returns></returns>
    HttpClient GetEbayApplicationHttpClient();
    /// <summary>
    /// EBAY Client para acceder al Trading API.
    /// </summary>
    /// <returns></returns>
    HttpClient GetEbayTradingApiHttpClient();
}

public sealed class EBayHttpClientFactory : IEBayHttpClientFactory
{
    private readonly IHttpClientFactory httpclientfact;

    public EBayHttpClientFactory(IHttpClientFactory httpclientfact)
    {
        this.httpclientfact = httpclientfact;
    }

    public HttpClient GetEbayHttpClient() => httpclientfact.CreateClient(Constantes.HttpclientProd);
    public HttpClient GetEbayApplicationHttpClient() => httpclientfact.CreateClient(Constantes.HttpclientApplication);

    public HttpClient GetEbayTradingApiHttpClient() => httpclientfact.CreateClient(Constantes.HttpclientTrading);
}
