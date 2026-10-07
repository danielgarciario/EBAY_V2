using EBAY.DatabaseConnection;
using EBAY.Shared;
using Microsoft.Data.SqlClient;
using System.Data;

namespace EBAY.OrdersService.Webhooks;

public sealed record WebhookReceptionToStore(string NotificationId, string Topic, string Payload, string PayloadSha256);
public sealed record StoredWebhookReception(long Id, bool WasInserted);
public sealed record ClaimedWebhookReception(long Id, string NotificationId, string Topic, string Payload);

public interface IWebhookReceptionStore
{
    Task<Result<StoredWebhookReception, MiError>> StoreAsync(WebhookReceptionToStore reception, CancellationToken cancellationToken);
    Task<Result<ClaimedWebhookReception?, MiError>> ClaimNextAsync(CancellationToken cancellationToken);
    Task<Result<bool, MiError>> CompleteAsync(long id, CancellationToken cancellationToken);
    Task<Result<bool, MiError>> FailAsync(long id, string error, DateTime retryAtLocal, CancellationToken cancellationToken);
    Task<Result<bool, MiError>> RecoverStaleAsync(CancellationToken cancellationToken);
}

public sealed class WebhookReceptionStore(IEbayDatabaseConnectionFactory connectionFactory) : IWebhookReceptionStore
{
    public async Task<Result<StoredWebhookReception, MiError>> StoreAsync(WebhookReceptionToStore reception, CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = connectionFactory.CreateConnection();
            await connection.OpenAsync(cancellationToken).ConfigureAwait(false);
            await using var command = CreateCommand(connection, "[ebay].[StoreWebhookReception]");
            Add(command, "@NotificationId", SqlDbType.NVarChar, 128, reception.NotificationId);
            Add(command, "@Topic", SqlDbType.NVarChar, 128, reception.Topic);
            Add(command, "@Payload", SqlDbType.NVarChar, -1, reception.Payload);
            Add(command, "@PayloadSha256", SqlDbType.Char, 64, reception.PayloadSha256);
            var id = command.Parameters.Add("@WebhookReceptionId", SqlDbType.BigInt); id.Direction = ParameterDirection.Output;
            var inserted = command.Parameters.Add("@WasInserted", SqlDbType.Bit); inserted.Direction = ParameterDirection.Output;
            await command.ExecuteNonQueryAsync(cancellationToken).ConfigureAwait(false);
            return new StoredWebhookReception((long)id.Value, (bool)inserted.Value);
        }
        catch (Exception ex) { return MiError.FromException(ex); }
    }

    public async Task<Result<ClaimedWebhookReception?, MiError>> ClaimNextAsync(CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = connectionFactory.CreateConnection();
            await connection.OpenAsync(cancellationToken).ConfigureAwait(false);
            await using var command = CreateCommand(connection, "[ebay].[ClaimNextWebhookReception]");
            await using var reader = await command.ExecuteReaderAsync(cancellationToken).ConfigureAwait(false);
            if (!await reader.ReadAsync(cancellationToken).ConfigureAwait(false)) return (ClaimedWebhookReception?)null;
            return new ClaimedWebhookReception(reader.GetInt64(0), reader.GetString(1), reader.GetString(2), reader.GetString(3));
        }
        catch (Exception ex) { return MiError.FromException(ex); }
    }

    public Task<Result<bool, MiError>> CompleteAsync(long id, CancellationToken cancellationToken) => SetStateAsync("[ebay].[CompleteWebhookReception]", id, null, null, cancellationToken);
    public Task<Result<bool, MiError>> FailAsync(long id, string error, DateTime retryAtLocal, CancellationToken cancellationToken) => SetStateAsync("[ebay].[FailWebhookReception]", id, error, retryAtLocal, cancellationToken);
    public Task<Result<bool, MiError>> RecoverStaleAsync(CancellationToken cancellationToken) => SetStateAsync("[ebay].[RecoverStaleWebhookReceptions]", null, null, null, cancellationToken);

    private async Task<Result<bool, MiError>> SetStateAsync(string procedure, long? id, string? error, DateTime? retryAtLocal, CancellationToken cancellationToken)
    {
        try
        {
            await using var connection = connectionFactory.CreateConnection();
            await connection.OpenAsync(cancellationToken).ConfigureAwait(false);
            await using var command = CreateCommand(connection, procedure);
            if (id.HasValue) Add(command, "@WebhookReceptionId", SqlDbType.BigInt, 0, id.Value);
            if (error is not null) Add(command, "@LastError", SqlDbType.NVarChar, 2048, error[..Math.Min(error.Length, 2048)]);
            if (retryAtLocal.HasValue) Add(command, "@NextProcessingAttemptAtLocal", SqlDbType.DateTime2, 0, retryAtLocal.Value);
            await command.ExecuteNonQueryAsync(cancellationToken).ConfigureAwait(false);
            return true;
        }
        catch (Exception ex) { return MiError.FromException(ex); }
    }

    private SqlCommand CreateCommand(SqlConnection connection, string procedure) => new(procedure, connection) { CommandType = CommandType.StoredProcedure, CommandTimeout = connectionFactory.CommandTimeOutSeconds };
    private static void Add(SqlCommand command, string name, SqlDbType type, int size, object value) => command.Parameters.Add(name, type, size).Value = value;
}
