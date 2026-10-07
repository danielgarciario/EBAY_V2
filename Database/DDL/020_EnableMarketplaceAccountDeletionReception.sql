USE [EBAY];
GO

SET ANSI_NULLS ON;
GO

SET QUOTED_IDENTIFIER ON;
GO

ALTER TABLE [ebay].[WebhookReception] DROP CONSTRAINT [CK_WebhookReception_ProcessingStatus];
GO

ALTER TABLE [ebay].[WebhookReception]
    ADD CONSTRAINT [CK_WebhookReception_ProcessingStatus]
    CHECK ([ProcessingStatus] IN (N'Pending', N'Processing', N'Completed', N'Failed', N'PendingPrivacyReview'));
GO

ALTER TABLE [ebay].[WebhookReception] ALTER COLUMN [Payload] nvarchar(max) NULL;
GO

ALTER TABLE [ebay].[WebhookReception] DROP CONSTRAINT [CK_WebhookReception_Payload];
GO

ALTER TABLE [ebay].[WebhookReception]
    ADD CONSTRAINT [CK_WebhookReception_Payload] CHECK ([Payload] IS NULL OR ISJSON([Payload]) = 1);
GO

CREATE OR ALTER PROCEDURE [ebay].[StoreWebhookReception]
    @NotificationId nvarchar(128),
    @Topic nvarchar(128),
    @Payload nvarchar(max),
    @PayloadSha256 [ebay].[sha256],
    @ReceivedAtLocal [ebay].[fechaLocal] = NULL,
    @WebhookReceptionId bigint OUTPUT,
    @WasInserted bit OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @EffectiveReceivedAtLocal datetime2(7) = ISNULL(@ReceivedAtLocal, SYSDATETIME());
    IF NULLIF(LTRIM(RTRIM(@NotificationId)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@Topic)), N'') IS NULL OR ISJSON(@Payload) <> 1 OR @PayloadSha256 IS NULL OR LEN(@PayloadSha256) <> 64
        THROW 51700, 'La recepción webhook no contiene un identificador, tema, payload o hash válido.', 1;

    BEGIN TRANSACTION;
    SELECT @WebhookReceptionId = [Id] FROM [ebay].[WebhookReception] WITH (UPDLOCK, HOLDLOCK) WHERE [NotificationId] = @NotificationId;
    IF @WebhookReceptionId IS NULL
    BEGIN
        INSERT INTO [ebay].[WebhookReception]
            ([NotificationId], [Topic], [Payload], [PayloadSha256], [ReceivedAtLocal], [PayloadRetentionUntilLocal], [ProcessingStatus])
        VALUES
            (@NotificationId, @Topic, @Payload, @PayloadSha256, @EffectiveReceivedAtLocal,
             CASE WHEN @Topic = N'MARKETPLACE_ACCOUNT_DELETION' THEN DATEADD(day, 7, @EffectiveReceivedAtLocal) ELSE DATEADD(day, 30, @EffectiveReceivedAtLocal) END,
             CASE WHEN @Topic = N'MARKETPLACE_ACCOUNT_DELETION' THEN N'PendingPrivacyReview' ELSE N'Pending' END);
        SET @WebhookReceptionId = CONVERT(bigint, SCOPE_IDENTITY());
        SET @WasInserted = 1;
    END
    ELSE SET @WasInserted = 0;
    COMMIT TRANSACTION;
    SELECT @WebhookReceptionId AS [WebhookReceptionId], @WasInserted AS [WasInserted];
END;
GO

CREATE OR ALTER PROCEDURE [ebay].[CompleteMarketplaceAccountDeletionReview]
    @WebhookReceptionId bigint
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [ebay].[WebhookReception]
    SET [ProcessingStatus] = N'Completed', [CompletedAtLocal] = SYSDATETIME()
    WHERE [Id] = @WebhookReceptionId
      AND [Topic] = N'MARKETPLACE_ACCOUNT_DELETION'
      AND [ProcessingStatus] = N'PendingPrivacyReview';
END;
GO

CREATE OR ALTER PROCEDURE [ebay].[CleanupWebhookReceptions]
    @RetentionCutoffLocal datetime2(7) = NULL,
    @DeletedWebhookReceptions int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @EffectiveCutoffLocal datetime2(7) = ISNULL(@RetentionCutoffLocal, SYSDATETIME());

    UPDATE [ebay].[WebhookReception]
    SET [Payload] = NULL
    WHERE [Topic] = N'MARKETPLACE_ACCOUNT_DELETION'
      AND [Payload] IS NOT NULL
      AND [PayloadRetentionUntilLocal] < @EffectiveCutoffLocal;

    DELETE FROM [ebay].[WebhookReception]
    WHERE [Topic] <> N'MARKETPLACE_ACCOUNT_DELETION'
      AND [PayloadRetentionUntilLocal] < @EffectiveCutoffLocal
      AND [ProcessingStatus] IN (N'Completed', N'Failed');
    SET @DeletedWebhookReceptions = @@ROWCOUNT;
END;
GO
