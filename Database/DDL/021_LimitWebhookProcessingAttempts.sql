USE [EBAY];
GO

SET ANSI_NULLS ON;
GO

SET QUOTED_IDENTIFIER ON;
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
