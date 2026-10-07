    USE [EBAY];
    GO

    SET ANSI_NULLS ON;
    GO

    SET QUOTED_IDENTIFIER ON;
    GO

    CREATE TABLE [ebay].[WebhookReception]
    (
        [Id] bigint IDENTITY(1, 1) NOT NULL,
        [NotificationId] nvarchar(128) NOT NULL,
        [Topic] nvarchar(128) NOT NULL,
    [Payload] nvarchar(max) NULL,
        [PayloadSha256] [ebay].[sha256] NOT NULL,
        [ReceivedAtLocal] [ebay].[fechaLocal] NOT NULL CONSTRAINT [DF_WebhookReception_ReceivedAtLocal] DEFAULT (SYSDATETIME()),
        [PayloadRetentionUntilLocal] [ebay].[fechaLocal] NOT NULL,
        [ProcessingStatus] nvarchar(25) NOT NULL CONSTRAINT [DF_WebhookReception_ProcessingStatus] DEFAULT (N'Pending'),
        [ProcessingAttemptCount] int NOT NULL CONSTRAINT [DF_WebhookReception_ProcessingAttemptCount] DEFAULT (0),
        [LastProcessingAttemptAtLocal] [ebay].[fechaLocal] NULL,
        [CompletedAtLocal] [ebay].[fechaLocal] NULL,
        [LastError] nvarchar(2048) NULL,
        CONSTRAINT [PK_WebhookReception] PRIMARY KEY CLUSTERED ([Id]),
        CONSTRAINT [UQ_WebhookReception_NotificationId] UNIQUE ([NotificationId]),
        CONSTRAINT [CK_WebhookReception_Topic] CHECK ([Topic] IN (N'ORDER_CONFIRMATION', N'MARKETPLACE_ACCOUNT_DELETION')),
    CONSTRAINT [CK_WebhookReception_ProcessingStatus] CHECK ([ProcessingStatus] IN (N'Pending', N'Processing', N'Completed', N'Failed', N'PendingPrivacyReview')),
    CONSTRAINT [CK_WebhookReception_Payload] CHECK ([Payload] IS NULL OR ISJSON([Payload]) = 1)
    );
    GO

    CREATE INDEX [IX_WebhookReception_Pending]
        ON [ebay].[WebhookReception] ([ProcessingStatus], [ReceivedAtLocal])
        WHERE [ProcessingStatus] IN (N'Pending', N'Failed');
    GO

    CREATE PROCEDURE [ebay].[StoreWebhookReception]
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

        IF NULLIF(LTRIM(RTRIM(@NotificationId)), N'') IS NULL
        OR NULLIF(LTRIM(RTRIM(@Topic)), N'') IS NULL
        OR ISJSON(@Payload) <> 1
        OR @PayloadSha256 IS NULL OR LEN(@PayloadSha256) <> 64
        BEGIN
            THROW 51700, 'La recepción webhook no contiene un identificador, tema, payload o hash válido.', 1;
        END;

        BEGIN TRANSACTION;

        SELECT @WebhookReceptionId = [Id]
        FROM [ebay].[WebhookReception] WITH (UPDLOCK, HOLDLOCK)
        WHERE [NotificationId] = @NotificationId;

        IF @WebhookReceptionId IS NULL
        BEGIN
            INSERT INTO [ebay].[WebhookReception]
            (
            [NotificationId], [Topic], [Payload], [PayloadSha256], [ReceivedAtLocal], [PayloadRetentionUntilLocal], [ProcessingStatus]
            )
            VALUES
            (
                @NotificationId, @Topic, @Payload, @PayloadSha256, @EffectiveReceivedAtLocal,
            CASE WHEN @Topic = N'MARKETPLACE_ACCOUNT_DELETION' THEN DATEADD(day, 7, @EffectiveReceivedAtLocal) ELSE DATEADD(day, 30, @EffectiveReceivedAtLocal) END,
            CASE WHEN @Topic = N'MARKETPLACE_ACCOUNT_DELETION' THEN N'PendingPrivacyReview' ELSE N'Pending' END
            );

            SET @WebhookReceptionId = CONVERT(bigint, SCOPE_IDENTITY());
            SET @WasInserted = 1;
        END;
        ELSE
        BEGIN
            SET @WasInserted = 0;
        END;

        COMMIT TRANSACTION;

        SELECT @WebhookReceptionId AS [WebhookReceptionId], @WasInserted AS [WasInserted];
    END;
    GO
