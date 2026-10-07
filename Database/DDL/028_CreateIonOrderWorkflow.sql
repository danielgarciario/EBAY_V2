USE [EBAY];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH(N'ion.WorkflowStep', N'StepType') IS NULL
    THROW 52800, N'Die Erweiterung für lokale Schritte fehlt. Zuerst Skript 027 ausführen.', 1;
GO

-- These are explicit transport/response policies, not outgoing BOD templates.
-- Request verbs, expected senders and timeouts must be supplied by the caller.
IF TYPE_ID(N'ion.OrderBodStepConfigurationTableType') IS NULL
    EXEC(N'CREATE TYPE [ion].[OrderBodStepConfigurationTableType] AS TABLE
    (
        [BodNoun] nvarchar(128) NOT NULL PRIMARY KEY,
        [RequestVerb] nvarchar(32) NOT NULL,
        [ExpectedSenderLogicalId] nvarchar(250) NOT NULL,
        [ResponseTimeoutSeconds] int NOT NULL,
        [AcceptModified] bit NOT NULL DEFAULT (0),
        [InputData] nvarchar(max) NULL,
        CHECK (LEN(LTRIM(RTRIM([RequestVerb]))) > 0),
        CHECK (LEN(LTRIM(RTRIM([ExpectedSenderLogicalId]))) > 0),
        CHECK ([ResponseTimeoutSeconds] > 0),
        CHECK ([InputData] IS NULL OR ISJSON([InputData]) = 1)
    );');
GO

-- Plan creation only. No connector writes, SEND, BOD generation or procedure execution.
-- LocalProcedureCode is a logical action code for a future explicit dispatcher.
CREATE OR ALTER PROCEDURE [ion].[CreateOrderWorkflow]
    @TenantId nvarchar(max),
    @RequestKey nvarchar(max),
    @InputData nvarchar(max),
    @NotificationProcedureCode nvarchar(max),
    @BodSteps [ion].[OrderBodStepConfigurationTableType] READONLY,
    @WorkflowId bigint OUTPUT,
    @WasCreated bit OUTPUT,
    @SourceReference nvarchar(max) = NULL,
    @NotificationInputData nvarchar(max) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET ANSI_PADDING ON;
    SET ANSI_WARNINGS ON;
    SET ARITHABORT ON;
    SET CONCAT_NULL_YIELDS_NULL ON;
    SET NUMERIC_ROUNDABORT OFF;
    SELECT @WorkflowId = NULL, @WasCreated = 0;

    -- Validate before converting to bounded columns, so long values cannot be truncated.
    IF @TenantId IS NULL OR LEN(LTRIM(RTRIM(@TenantId))) = 0 OR DATALENGTH(@TenantId) > 500
       OR @RequestKey IS NULL OR LEN(LTRIM(RTRIM(@RequestKey))) = 0 OR DATALENGTH(@RequestKey) > 256
       OR @NotificationProcedureCode IS NULL OR LEN(LTRIM(RTRIM(@NotificationProcedureCode))) = 0
       OR DATALENGTH(@NotificationProcedureCode) > 128
       OR (@SourceReference IS NOT NULL AND DATALENGTH(@SourceReference) > 500)
        THROW 52801, N'Mandant, Anforderungsschlüssel, Referenz oder Aktionscode sind ungültig.', 1;
    IF @InputData IS NULL OR ISJSON(@InputData) <> 1
       OR (@NotificationInputData IS NOT NULL AND ISJSON(@NotificationInputData) <> 1)
        THROW 52802, N'Die Eingabedaten müssen gültiges JSON enthalten.', 1;

    DECLARE @Plan TABLE
    (
        [StepNumber] int NOT NULL PRIMARY KEY,
        [StepCode] nvarchar(64) NOT NULL,
        [StepType] nvarchar(24) NOT NULL,
        [LocalProcedureCode] nvarchar(64) NULL,
        [BodNoun] nvarchar(128) NULL,
        [RequestVerb] nvarchar(32) NULL,
        [ExpectedResponseVerb] nvarchar(32) NULL,
        [ExpectedSenderLogicalId] nvarchar(250) NULL,
        [ResponseTimeoutSeconds] int NULL,
        [AcceptModified] bit NOT NULL,
        [RequireEntityResult] bit NOT NULL,
        [InputData] nvarchar(max) NULL
    );

    INSERT INTO @Plan
        ([StepNumber], [StepCode], [StepType], [BodNoun], [RequestVerb], [ExpectedResponseVerb],
         [ExpectedSenderLogicalId], [ResponseTimeoutSeconds], [AcceptModified], [RequireEntityResult], [InputData])
    SELECT D.[StepNumber], D.[BodNoun], N'Bod', D.[BodNoun], C.[RequestVerb], N'Acknowledge',
           C.[ExpectedSenderLogicalId], C.[ResponseTimeoutSeconds], C.[AcceptModified], 1, C.[InputData]
    FROM (VALUES
        (1, N'ContactMaster'), (2, N'CustomerPartyMaster'), (3, N'ShipToPartyMaster'),
        (4, N'BillToPartyMaster'), (5, N'PayFromPartyMaster'), (7, N'SalesOrder')
    ) AS D([StepNumber], [BodNoun])
    INNER JOIN @BodSteps AS C
        ON C.[BodNoun] COLLATE Latin1_General_100_BIN2 = D.[BodNoun] COLLATE Latin1_General_100_BIN2;

    IF (SELECT COUNT(*) FROM @BodSteps) <> 6 OR (SELECT COUNT(*) FROM @Plan) <> 6
        THROW 52803, N'Genau eine Konfiguration je BOD-Typ ist erforderlich: ContactMaster, CustomerPartyMaster, ShipToPartyMaster, BillToPartyMaster, PayFromPartyMaster und SalesOrder.', 1;

    INSERT INTO @Plan ([StepNumber], [StepCode], [StepType], [LocalProcedureCode],
                       [AcceptModified], [RequireEntityResult], [InputData])
    VALUES (6, N'NotifyCustomerCreated', N'LocalProcedure', @NotificationProcedureCode, 0, 0, @NotificationInputData);

    -- Stable serialization compares the immutable plan, not evolving runtime state.
    DECLARE @PlanJson nvarchar(max) =
        (SELECT [StepNumber], [StepCode], [StepType], [LocalProcedureCode], [BodNoun], [RequestVerb],
                [ExpectedResponseVerb], [ExpectedSenderLogicalId], [ResponseTimeoutSeconds],
                [AcceptModified], [RequireEntityResult], [InputData]
         FROM @Plan ORDER BY [StepNumber] FOR JSON PATH, INCLUDE_NULL_VALUES);
    DECLARE @StoredPlanJson nvarchar(max), @StoredInput nvarchar(max), @StoredReference nvarchar(250),
            @OwnTransaction bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @BoundTenantId nvarchar(250) = @TenantId, @BoundRequestKey nvarchar(128) = @RequestKey;

    BEGIN TRY
        IF @OwnTransaction = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION CreateIonOrderWorkflow;

        -- The unique request index and range lock serialize concurrent calls for one key.
        SELECT @WorkflowId = [Id], @StoredInput = [InputData], @StoredReference = [SourceReference]
        FROM [ion].[Workflow] WITH (UPDLOCK, HOLDLOCK)
        WHERE [TenantId] = @BoundTenantId AND [WorkflowType] = N'ImportOrder' AND [RequestKey] = @BoundRequestKey;

        IF @WorkflowId IS NOT NULL
        BEGIN
            SET @StoredPlanJson =
                (SELECT [StepNumber], [StepCode], [StepType], [LocalProcedureCode], [BodNoun], [RequestVerb],
                        [ExpectedResponseVerb], [ExpectedSenderLogicalId], [ResponseTimeoutSeconds],
                        [AcceptModified], [RequireEntityResult], [InputData]
                 FROM [ion].[WorkflowStep] WITH (UPDLOCK, HOLDLOCK)
                 WHERE [WorkflowId] = @WorkflowId ORDER BY [StepNumber] FOR JSON PATH, INCLUDE_NULL_VALUES);

            IF @StoredInput COLLATE Latin1_General_100_BIN2 <> @InputData COLLATE Latin1_General_100_BIN2
               OR DATALENGTH(@StoredInput) <> DATALENGTH(@InputData)
               OR (@StoredReference IS NULL AND @SourceReference IS NOT NULL)
               OR (@StoredReference IS NOT NULL AND @SourceReference IS NULL)
               OR @StoredReference COLLATE Latin1_General_100_BIN2 <> @SourceReference COLLATE Latin1_General_100_BIN2
               OR DATALENGTH(@StoredReference) <> DATALENGTH(@SourceReference)
               OR @StoredPlanJson COLLATE Latin1_General_100_BIN2 <> @PlanJson COLLATE Latin1_General_100_BIN2
               OR DATALENGTH(@StoredPlanJson) <> DATALENGTH(@PlanJson)
               OR NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId
                   AND [TenantId] COLLATE Latin1_General_100_BIN2 = @BoundTenantId COLLATE Latin1_General_100_BIN2
                   AND DATALENGTH([TenantId]) = DATALENGTH(@BoundTenantId)
                   AND [WorkflowType] COLLATE Latin1_General_100_BIN2 = N'ImportOrder'
                   AND [RequestKey] COLLATE Latin1_General_100_BIN2 = @BoundRequestKey COLLATE Latin1_General_100_BIN2
                   AND DATALENGTH([RequestKey]) = DATALENGTH(@BoundRequestKey))
                THROW 52804, N'Der Anforderungsschlüssel ist bereits mit anderen Eingabedaten oder einem anderen Ablauf belegt.', 1;
            -- An identical retry returns the existing workflow in any state, without resetting it.
        END;
        ELSE
        BEGIN
            INSERT INTO [ion].[Workflow] ([TenantId], [WorkflowType], [RequestKey], [SourceReference], [Status], [InputData])
            VALUES (@BoundTenantId, N'ImportOrder', @BoundRequestKey, @SourceReference, N'Draft', @InputData);
            SET @WorkflowId = CONVERT(bigint, SCOPE_IDENTITY());

            INSERT INTO [ion].[WorkflowStep]
                ([WorkflowId], [StepNumber], [StepCode], [StepType], [LocalProcedureCode], [BodNoun],
                 [RequestVerb], [ExpectedResponseVerb], [ExpectedSenderLogicalId], [ResponseTimeoutSeconds],
                 [AcceptModified], [RequireEntityResult], [InputData])
            SELECT @WorkflowId, [StepNumber], [StepCode], [StepType], [LocalProcedureCode], [BodNoun],
                   [RequestVerb], [ExpectedResponseVerb], [ExpectedSenderLogicalId], [ResponseTimeoutSeconds],
                   [AcceptModified], [RequireEntityResult], [InputData]
            FROM @Plan;

            INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [EventType], [NewStatus], [Description], [Details])
            VALUES (@WorkflowId, N'WorkflowCreated', N'Draft', N'Der Ablauf mit sechs BOD-Schritten und einem lokalen Benachrichtigungsschritt wurde angelegt.',
                    N'{"stepCount":7,"bodStepCount":6,"localStepCount":1}');
            SET @WasCreated = 1;
        END;

        IF @OwnTransaction = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @OwnTransaction = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF @OwnTransaction = 0 AND XACT_STATE() = 1 ROLLBACK TRANSACTION CreateIonOrderWorkflow;
        -- An uncommittable ambient transaction must be rolled back by its owner.
        SELECT @WorkflowId = NULL, @WasCreated = 0;
        THROW;
    END CATCH;
END;
GO
