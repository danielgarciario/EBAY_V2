USE [EBAY];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
GO

-- Manual only. All fixtures are rolled back; no COR writes, SEND or notifications.
-- Process and 300 seconds are synthetic test policies, not confirmed production settings.
IF @@TRANCOUNT <> 0
    THROW 53000, N'Die Prüfungen dürfen nicht in einer bestehenden Transaktion gestartet werden.', 1;

DECLARE @Configuration [ion].[OrderBodStepConfigurationTableType];
INSERT INTO @Configuration ([BodNoun], [RequestVerb], [ExpectedSenderLogicalId], [ResponseTimeoutSeconds], [AcceptModified])
SELECT D.[BodNoun], N'Process', N'lid://infor.ln.infor_ln_107_100_shpw', 300, 0
FROM (VALUES (N'ContactMaster'), (N'CustomerPartyMaster'), (N'ShipToPartyMaster'),
             (N'BillToPartyMaster'), (N'PayFromPartyMaster'), (N'SalesOrder')) AS D([BodNoun]);
DECLARE @TestKey nvarchar(128) = N'workflow-check-' + CONVERT(nvarchar(36), NEWID()),
        @WorkflowId bigint, @RepeatedId bigint, @Created bit,
        @NowLocal datetime2(7) = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time');

BEGIN TRY
    BEGIN TRANSACTION;
    EXEC [ion].[CreateOrderWorkflow] @TenantId = N'shpwr', @RequestKey = @TestKey,
        @InputData = N'{"fixture":true,"sourceOrderReference":"test-only"}',
        @NotificationProcedureCode = N'NotifyCustomerCreated', @BodSteps = @Configuration,
        @WorkflowId = @WorkflowId OUTPUT, @WasCreated = @Created OUTPUT;
    IF ISNULL(@Created, 0) <> 1 OR @WorkflowId IS NULL
       OR NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId
                      AND [WorkflowType] = N'ImportOrder' AND [Status] = N'Draft' AND [StartedAtLocal] IS NULL)
        THROW 53001, N'Prüfung fehlgeschlagen: der Entwurf wurde nicht angelegt.', 1;
    IF (SELECT COUNT(*) FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId) <> 7
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId
                   AND ([Status] <> N'Pending' OR [CurrentAttemptNumber] <> 0 OR [LastSentAtLocal] IS NOT NULL
                        OR [ResponseDueAtLocal] IS NOT NULL OR [CompletedAtLocal] IS NOT NULL))
        THROW 53002, N'Prüfung fehlgeschlagen: der Ablauf enthält nicht sieben ungestartete Schritte.', 1;
    IF (SELECT COUNT(*) FROM [ion].[WorkflowStep] AS S
        INNER JOIN (VALUES (1, N'ContactMaster'), (2, N'CustomerPartyMaster'), (3, N'ShipToPartyMaster'),
                           (4, N'BillToPartyMaster'), (5, N'PayFromPartyMaster'), (7, N'SalesOrder')) AS D([Number], [Noun])
            ON S.[StepNumber] = D.[Number] AND S.[BodNoun] = D.[Noun]
        WHERE S.[WorkflowId] = @WorkflowId AND S.[StepType] = N'Bod' AND S.[ExpectedResponseVerb] = N'Acknowledge'
          AND S.[RequireEntityResult] = 1 AND S.[LocalProcedureCode] IS NULL) <> 6
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [StepNumber] = 6
            AND [StepType] = N'LocalProcedure' AND [StepCode] = N'NotifyCustomerCreated'
            AND [LocalProcedureCode] = N'NotifyCustomerCreated' AND [BodNoun] IS NULL
            AND [RequestVerb] IS NULL AND [ExpectedResponseVerb] IS NULL AND [ExpectedSenderLogicalId] IS NULL
            AND [ResponseTimeoutSeconds] IS NULL AND [RequireEntityResult] = 0)
        THROW 53003, N'Prüfung fehlgeschlagen: Reihenfolge oder lokaler Schritt sind ungültig.', 1;
    IF EXISTS (SELECT 1 FROM [ion].[Message] WHERE [WorkflowId] = @WorkflowId)
       OR (SELECT COUNT(*) FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId) <> 1
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId AND [EventType] = N'WorkflowCreated')
        THROW 53004, N'Prüfung fehlgeschlagen: die Planung hat Nachrichten oder unerwartete Ereignisse erzeugt.', 1;

    EXEC [ion].[CreateOrderWorkflow] @TenantId = N'shpwr', @RequestKey = @TestKey,
        @InputData = N'{"fixture":true,"sourceOrderReference":"test-only"}',
        @NotificationProcedureCode = N'NotifyCustomerCreated', @BodSteps = @Configuration,
        @WorkflowId = @RepeatedId OUTPUT, @WasCreated = @Created OUTPUT;
    IF @RepeatedId IS NULL OR @RepeatedId <> @WorkflowId OR ISNULL(@Created, 1) <> 0
       OR (SELECT COUNT(*) FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId) <> 1
        THROW 53005, N'Prüfung fehlgeschlagen: eine identische Anforderung wurde dupliziert.', 1;

    -- Synthetic runtime setup: four completed steps and a stored PayFrom send.
    -- No real XML request is generated or published.
    UPDATE [ion].[Workflow] SET [Status] = N'Running', [StartedAtLocal] = @NowLocal WHERE [Id] = @WorkflowId;
    UPDATE [ion].[WorkflowStep] SET [Status] = N'Completed', [CompletedAtLocal] = @NowLocal
    WHERE [WorkflowId] = @WorkflowId AND [StepNumber] < 5;
    UPDATE [ion].[WorkflowStep] SET [Status] = N'WaitingForResponse', [CurrentAttemptNumber] = 1,
        [LastSentAtLocal] = @NowLocal, [ResponseDueAtLocal] = DATEADD(second, 300, @NowLocal)
    WHERE [WorkflowId] = @WorkflowId AND [StepNumber] = 5;
    DECLARE @PayStepId bigint = (SELECT [Id] FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [StepNumber] = 5),
            @LocalStepId bigint = (SELECT [Id] FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [StepNumber] = 6),
            @TestBodId nvarchar(250) = CONVERT(nvarchar(36), NEWID());
    INSERT INTO [ion].[Message]
        ([WorkflowId], [WorkflowStepId], [Direction], [TenantId], [BodId], [BodNoun], [BodVerb], [SenderLogicalId],
         [AttemptNumber], [Payload], [MessagePriority], [ProcessingStatus], [HeadersCaptureStatus], [SentAtLocal], [ConnectorEntryId])
    VALUES (@WorkflowId, @PayStepId, N'Outbound', N'shpwr', @TestBodId, N'PayFromPartyMaster', N'Process', N'lid://infor.stock.shpwr',
            1, CONVERT(varbinary(max), CONVERT(xml, N'<SyntheticSendMetadata/>')), 4, N'Published', N'Complete', @NowLocal, 0);
    DECLARE @Acknowledgment xml =
        (SELECT N'lid://infor.ln.infor_ln_107_100_shpw' AS [ApplicationArea/Sender/LogicalID],
                @TestBodId AS [ApplicationArea/BODID], N'shpwr' AS [DataArea/Acknowledge/TenantID],
                @TestBodId AS [DataArea/Acknowledge/OriginalApplicationArea/BODID],
                N'Accepted' AS [DataArea/Acknowledge/ResponseCriteria/ResponseExpression/@actionCode],
                N'100' AS [DataArea/PayFromPartyMaster/PartyIDs/ID/@accountingEntity],
                N'206728' AS [DataArea/PayFromPartyMaster/PartyIDs/ID]
         FOR XML PATH(N'AcknowledgePayFromPartyMaster'), TYPE);
    INSERT INTO [ion].[Message] ([Direction], [TenantId], [Payload], [MessagePriority], [ProcessingStatus])
    VALUES (N'Inbound', N'shpwr', CONVERT(varbinary(max), @Acknowledgment), 4, N'Pending');
    DECLARE @InboxId bigint = SCOPE_IDENTITY();
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboxId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @PayStepId AND [Status] = N'Completed')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId
                      AND [WorkflowStepId] = @LocalStepId AND [EventType] = N'NextStepReady')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @LocalStepId AND [Status] = N'Pending')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [StepNumber] = 7 AND [Status] = N'Pending')
       OR NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId AND [Status] = N'Running')
        THROW 53006, N'Prüfung fehlgeschlagen: PayFrom hat den lokalen Schritt übersprungen.', 1;

    -- Idempotent creation also preserves an already progressing workflow.
    EXEC [ion].[CreateOrderWorkflow] @TenantId = N'shpwr', @RequestKey = @TestKey,
        @InputData = N'{"fixture":true,"sourceOrderReference":"test-only"}',
        @NotificationProcedureCode = N'NotifyCustomerCreated', @BodSteps = @Configuration,
        @WorkflowId = @RepeatedId OUTPUT, @WasCreated = @Created OUTPUT;
    IF @RepeatedId IS NULL OR @RepeatedId <> @WorkflowId OR ISNULL(@Created, 1) <> 0
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @PayStepId AND [Status] = N'Completed')
       OR NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId AND [Status] = N'Running')
        THROW 53007, N'Prüfung fehlgeschlagen: die Wiederholung hat den Ablauf zurückgesetzt.', 1;

    SELECT [Id], [WorkflowType], [RequestKey], [Status] FROM [ion].[Workflow] WHERE [Id] = @WorkflowId;
    SELECT [StepNumber], [StepCode], [StepType], [LocalProcedureCode], [BodNoun], [Status]
    FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId ORDER BY [StepNumber];
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

-- A conflicting request raises 52804. Use a separate rollback-only transaction
-- because THROW with XACT_ABORT can make the caller's transaction uncommittable.
DECLARE @ConflictCase int = 1, @ConflictInput nvarchar(max), @ConflictAction nvarchar(64), @CaughtError int;
WHILE @ConflictCase <= 3
BEGIN
    SET @CaughtError = NULL;
    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC [ion].[CreateOrderWorkflow] @TenantId = N'shpwr', @RequestKey = @TestKey,
            @InputData = N'{"fixture":true}', @NotificationProcedureCode = N'NotifyCustomerCreated',
            @BodSteps = @Configuration, @WorkflowId = @WorkflowId OUTPUT, @WasCreated = @Created OUTPUT;
        SET @ConflictInput = CASE WHEN @ConflictCase = 1 THEN N'{"fixture":false}' ELSE N'{"fixture":true}' END;
        SET @ConflictAction = CASE WHEN @ConflictCase = 2 THEN N'DifferentAction' ELSE N'NotifyCustomerCreated' END;
        IF @ConflictCase = 3 UPDATE @Configuration SET [ResponseTimeoutSeconds] = 301 WHERE [BodNoun] = N'SalesOrder';
        EXEC [ion].[CreateOrderWorkflow] @TenantId = N'shpwr', @RequestKey = @TestKey,
            @InputData = @ConflictInput, @NotificationProcedureCode = @ConflictAction,
            @BodSteps = @Configuration, @WorkflowId = @RepeatedId OUTPUT, @WasCreated = @Created OUTPUT;
        ROLLBACK TRANSACTION;
    END TRY
    BEGIN CATCH
        SET @CaughtError = ERROR_NUMBER();
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        IF @CaughtError <> 52804 THROW;
    END CATCH;
    IF @CaughtError IS NULL
        THROW 53008, N'Prüfung fehlgeschlagen: eine widersprüchliche Anforderung wurde akzeptiert.', 1;
    SET @ConflictCase += 1;
END;
PRINT N'Alle Ablaufprüfungen waren erfolgreich. Die Testdaten wurden zurückgerollt.';
GO
