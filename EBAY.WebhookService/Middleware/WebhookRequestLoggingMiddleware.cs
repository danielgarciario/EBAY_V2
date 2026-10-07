using EBAY.WebhookService.Options;
using Microsoft.Extensions.Options;
using Serilog;
using System.Text;

namespace EBAY.WebhookService.Middleware;

public sealed class WebhookRequestLoggingMiddleware(RequestDelegate next, IOptions<WebhookRequestLoggingOptions> options)
{
    private static readonly HashSet<string> RedactedHeaders = new(StringComparer.OrdinalIgnoreCase)
    {
        "Authorization", "Cookie", "Set-Cookie", "X-API-Key", "X-EBAY-SIGNATURE"
    };

    public async Task Invoke(HttpContext context)
    {
        context.Request.EnableBuffering();
        var requestBody = HttpMethods.IsPost(context.Request.Method) ? "[REDACTED]" : await ReadBodyAsync(context.Request.Body, options.Value.MaxBodyLength, context.RequestAborted);
        context.Request.Body.Position = 0;

        var originalResponseBody = context.Response.Body;
        await using var responseBuffer = new MemoryStream();
        context.Response.Body = responseBuffer;

        try
        {
            await next(context);
        }
        finally
        {
            responseBuffer.Position = 0;
            var responseBody = await ReadBodyAsync(responseBuffer, options.Value.MaxBodyLength, context.RequestAborted);
            responseBuffer.Position = 0;
            await responseBuffer.CopyToAsync(originalResponseBody, context.RequestAborted);
            context.Response.Body = originalResponseBody;

            Log.Information("Webhook HTTP {Method} {Path}{QueryString} from {RemoteIpAddress} responded {StatusCode}. RequestHeaders: {@RequestHeaders}; RequestBody: {RequestBody}; ResponseHeaders: {@ResponseHeaders}; ResponseBody: {ResponseBody}",
                context.Request.Method,
                context.Request.Path,
                context.Request.QueryString,
                context.Connection.RemoteIpAddress?.ToString(),
                context.Response.StatusCode,
                Headers(context.Request.Headers),
                requestBody,
                Headers(context.Response.Headers),
                responseBody);
        }
    }

    private static Dictionary<string, string> Headers(IHeaderDictionary headers) => headers.ToDictionary(
        pair => pair.Key,
        pair => RedactedHeaders.Contains(pair.Key) ? "[REDACTED]" : pair.Value.ToString(),
        StringComparer.OrdinalIgnoreCase);

    private static async Task<string> ReadBodyAsync(Stream stream, int maxLength, CancellationToken cancellationToken)
    {
        using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
        var body = await reader.ReadToEndAsync(cancellationToken);
        return maxLength > 0 && body.Length > maxLength ? $"{body[..maxLength]} [TRUNCATED]" : body;
    }
}
