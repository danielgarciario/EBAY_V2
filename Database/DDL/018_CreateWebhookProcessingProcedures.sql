USE [EBAY];
GO

SET ANSI_NULLS ON;
GO

SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH(N'[ebay].[WebhookReception]', N'NextProcessingAttemptAtLocal') IS NULL
BEGIN
    ALTER TABLE [ebay].[WebhookReception]
        ADD [NextProcessingAttemptAtLocal] [ebay].[fechaLocal] NULL;
END;
GO

CREATE OR ALTER PROCEDURE [ebay].[ClaimNextWebhookReception]
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @NowLocal datetime2(7) = SYSDATETIME();
    DECLARE @Claimed TABLE
    (
        [Id] bigint NOT NULL,
        [NotificationId] nvarchar(128) NOT NULL,
        [Topic] nvarchar(128) NOT NULL,
        [Payload] nvarchar(max) NOT NULL
    );

    BEGIN TRANSACTION;

    ;WITH [Candidate] AS
    (
        SELECT TOP (1) *
        FROM [ebay].[WebhookReception] WITH (UPDLOCK, READPAST, ROWLOCK)
        WHERE [ProcessingStatus] IN (N'Pending', N'Failed')
          AND [ProcessingAttemptCount] < 3
          AND ([NextProcessingAttemptAtLocal] IS NULL OR [NextProcessingAttemptAtLocal] <= @NowLocal)
        ORDER BY [ReceivedAtLocal], [Id]
    )
    UPDATE [Candidate]
    SET [ProcessingStatus] = N'Processing',
        [ProcessingAttemptCount] = [ProcessingAttemptCount] + 1,
        [LastProcessingAttemptAtLocal] = @NowLocal,
        [NextProcessingAttemptAtLocal] = NULL,
        [LastError] = NULL
    OUTPUT inserted.[Id], inserted.[NotificationId], inserted.[Topic], inserted.[Payload]
    INTO @Claimed;

    COMMIT TRANSACTION;
    SELECT [Id], [NotificationId], [Topic], [Payload] FROM @Claimed;
END;
GO

CREATE OR ALTER PROCEDURE [ebay].[CompleteWebhookReception]
    @WebhookReceptionId bigint
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [ebay].[WebhookReception]
    SET [ProcessingStatus] = N'Completed', [CompletedAtLocal] = SYSDATETIME(), [LastError] = NULL
    WHERE [Id] = @WebhookReceptionId AND [ProcessingStatus] = N'Processing';
END;
GO

CREATE OR ALTER PROCEDURE [ebay].[FailWebhookReception]
    @WebhookReceptionId bigint,
    @LastError nvarchar(2048),
    @NextProcessingAttemptAtLocal [ebay].[fechaLocal]
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [ebay].[WebhookReception]
    SET [ProcessingStatus] = N'Failed', [LastError] = @LastError, [NextProcessingAttemptAtLocal] = @NextProcessingAttemptAtLocal
    WHERE [Id] = @WebhookReceptionId AND [ProcessingStatus] = N'Processing';
END;
GO

CREATE OR ALTER PROCEDURE [ebay].[RecoverStaleWebhookReceptions]
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [ebay].[WebhookReception]
    SET [ProcessingStatus] = N'Failed',
        [LastError] = N'Die Verarbeitung wurde nach einem Dienstneustart erneut eingeplant.',
        [NextProcessingAttemptAtLocal] = SYSDATETIME()
    WHERE [ProcessingStatus] = N'Processing'
      AND [LastProcessingAttemptAtLocal] < DATEADD(minute, -15, SYSDATETIME());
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
    WHERE [PayloadRetentionUntilLocal] < @EffectiveCutoffLocal
      AND [Topic] <> N'MARKETPLACE_ACCOUNT_DELETION'
      AND [ProcessingStatus] IN (N'Completed', N'Failed');
    SET @DeletedWebhookReceptions = @@ROWCOUNT;
END;
GO
