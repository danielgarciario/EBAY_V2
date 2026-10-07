USE [EBAY];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
SET XACT_ABORT ON;
GO

-- Initial model only. Runtime procedures and the connector trigger are separate.
-- Re-running creates missing objects; it does not migrate existing definitions.
-- Connector identifiers are historical references, never foreign keys to COR tables.
-- All internal defaults explicitly use Europe/Berlin, independent of server time zone.

IF TYPE_ID(N'ebay.fechaLocal') IS NULL
    THROW 52200, N'Der Datentyp ebay.fechaLocal fehlt. Zuerst das Skript 002_CreateTypes.sql ausführen.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF SCHEMA_ID(N'ion') IS NULL
        EXEC(N'CREATE SCHEMA [ion] AUTHORIZATION [dbo];');

    IF OBJECT_ID(N'[ion].[Workflow]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[Workflow]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [PublicId] uniqueidentifier NOT NULL
                CONSTRAINT [DF_IonWorkflow_PublicId] DEFAULT (NEWSEQUENTIALID()),
            [TenantId] nvarchar(250) NOT NULL,
            [WorkflowType] nvarchar(32) NOT NULL,
            [RequestKey] nvarchar(128) NOT NULL,
            [SourceReference] nvarchar(250) NULL,
            [Status] nvarchar(24) NOT NULL
                CONSTRAINT [DF_IonWorkflow_Status] DEFAULT (N'Draft'),
            [InputData] nvarchar(max) NOT NULL,
            [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
                CONSTRAINT [DF_IonWorkflow_CreatedAtLocal]
                DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
            [StartedAtLocal] [ebay].[fechaLocal] NULL,
            [CompletedAtLocal] [ebay].[fechaLocal] NULL,
            [LastErrorCode] nvarchar(128) NULL,
            [LastError] nvarchar(2048) NULL,
            [RetentionUntilLocal] [ebay].[fechaLocal] NULL,
            [Version] rowversion NOT NULL,
            CONSTRAINT [PK_IonWorkflow] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [UQ_IonWorkflow_PublicId] UNIQUE ([PublicId]),
            CONSTRAINT [UQ_IonWorkflow_TenantId_Id] UNIQUE ([TenantId], [Id]),
            CONSTRAINT [UQ_IonWorkflow_Request] UNIQUE ([TenantId], [WorkflowType], [RequestKey]),
            CONSTRAINT [CK_IonWorkflow_RequiredText] CHECK
                (LEN(LTRIM(RTRIM([TenantId]))) > 0
                 AND LEN(LTRIM(RTRIM([WorkflowType]))) > 0
                 AND LEN(LTRIM(RTRIM([RequestKey]))) > 0),
            CONSTRAINT [CK_IonWorkflow_InputData] CHECK (ISJSON([InputData]) = 1),
            CONSTRAINT [CK_IonWorkflow_Status] CHECK
                ([Status] IN (N'Draft', N'Running', N'Completed', N'Rejected', N'TimedOut', N'Failed', N'Cancelled')),
            CONSTRAINT [CK_IonWorkflow_Completed] CHECK
                ([Status] <> N'Completed' OR [CompletedAtLocal] IS NOT NULL)
        );
    END;

    IF OBJECT_ID(N'[ion].[WorkflowStep]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[WorkflowStep]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [WorkflowId] bigint NOT NULL,
            [StepNumber] int NOT NULL,
            [StepCode] nvarchar(64) NOT NULL,
            [StepType] nvarchar(24) NOT NULL
                CONSTRAINT [DF_IonWorkflowStep_StepType] DEFAULT (N'Bod'),
            [LocalProcedureCode] nvarchar(64) NULL,
            [BodNoun] nvarchar(128) NULL,
            [RequestVerb] nvarchar(32) NULL,
            [ExpectedResponseVerb] nvarchar(32) NULL,
            [ExpectedSenderLogicalId] nvarchar(250) NULL,
            [Status] nvarchar(24) NOT NULL
                CONSTRAINT [DF_IonWorkflowStep_Status] DEFAULT (N'Pending'),
            [CurrentAttemptNumber] int NOT NULL
                CONSTRAINT [DF_IonWorkflowStep_CurrentAttemptNumber] DEFAULT (0),
            [ResponseTimeoutSeconds] int NULL,
            [AcceptModified] bit NOT NULL
                CONSTRAINT [DF_IonWorkflowStep_AcceptModified] DEFAULT (0),
            [RequireEntityResult] bit NOT NULL
                CONSTRAINT [DF_IonWorkflowStep_RequireEntityResult] DEFAULT (1),
            [InputData] nvarchar(max) NULL,
            [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
                CONSTRAINT [DF_IonWorkflowStep_CreatedAtLocal]
                DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
            [LastSentAtLocal] [ebay].[fechaLocal] NULL,
            [ResponseDueAtLocal] [ebay].[fechaLocal] NULL,
            [CompletedAtLocal] [ebay].[fechaLocal] NULL,
            [LastErrorCode] nvarchar(128) NULL,
            [LastError] nvarchar(2048) NULL,
            [Version] rowversion NOT NULL,
            CONSTRAINT [PK_IonWorkflowStep] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [UQ_IonWorkflowStep_WorkflowId_Id] UNIQUE ([WorkflowId], [Id]),
            CONSTRAINT [UQ_IonWorkflowStep_Number] UNIQUE ([WorkflowId], [StepNumber]),
            CONSTRAINT [UQ_IonWorkflowStep_Code] UNIQUE ([WorkflowId], [StepCode]),
            CONSTRAINT [FK_IonWorkflowStep_Workflow] FOREIGN KEY ([WorkflowId])
                REFERENCES [ion].[Workflow] ([Id]),
            CONSTRAINT [CK_IonWorkflowStep_Number] CHECK ([StepNumber] > 0),
            CONSTRAINT [CK_IonWorkflowStep_Attempt] CHECK ([CurrentAttemptNumber] >= 0),
            CONSTRAINT [CK_IonWorkflowStep_Timeout] CHECK ([ResponseTimeoutSeconds] > 0),
            CONSTRAINT [CK_IonWorkflowStep_RequiredText] CHECK
                (LEN(LTRIM(RTRIM([StepCode]))) > 0),
            CONSTRAINT [CK_IonWorkflowStep_Kind] CHECK
                (([StepType] = N'Bod' AND [LocalProcedureCode] IS NULL
                  AND [BodNoun] IS NOT NULL AND LEN(LTRIM(RTRIM([BodNoun]))) > 0
                  AND [RequestVerb] IS NOT NULL AND LEN(LTRIM(RTRIM([RequestVerb]))) > 0
                  AND [ExpectedResponseVerb] IS NOT NULL AND LEN(LTRIM(RTRIM([ExpectedResponseVerb]))) > 0
                  AND [ExpectedSenderLogicalId] IS NOT NULL AND LEN(LTRIM(RTRIM([ExpectedSenderLogicalId]))) > 0
                  AND [ResponseTimeoutSeconds] IS NOT NULL AND [ResponseTimeoutSeconds] > 0)
                 OR ([StepType] = N'LocalProcedure' AND [LocalProcedureCode] IS NOT NULL
                     AND LEN(LTRIM(RTRIM([LocalProcedureCode]))) > 0
                     AND [BodNoun] IS NULL AND [RequestVerb] IS NULL AND [ExpectedResponseVerb] IS NULL
                     AND [ExpectedSenderLogicalId] IS NULL AND [ResponseTimeoutSeconds] IS NULL
                     AND [AcceptModified] = 0 AND [RequireEntityResult] = 0)),
            CONSTRAINT [CK_IonWorkflowStep_InputData] CHECK ([InputData] IS NULL OR ISJSON([InputData]) = 1),
            CONSTRAINT [CK_IonWorkflowStep_Status] CHECK
                ([Status] IN (N'Pending', N'WaitingForResponse', N'Completed', N'Rejected', N'TimedOut', N'Failed', N'Cancelled')),
            CONSTRAINT [CK_IonWorkflowStep_Waiting] CHECK
                ([Status] <> N'WaitingForResponse'
                 OR ([StepType] = N'Bod' AND [CurrentAttemptNumber] > 0
                     AND [LastSentAtLocal] IS NOT NULL AND [ResponseDueAtLocal] IS NOT NULL)),
            CONSTRAINT [CK_IonWorkflowStep_Completed] CHECK
                ([Status] <> N'Completed' OR [CompletedAtLocal] IS NOT NULL)
        );
    END;

    IF OBJECT_ID(N'[ion].[Message]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[Message]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [WorkflowId] bigint NULL,
            [WorkflowStepId] bigint NULL,
            [Direction] nvarchar(8) NOT NULL,
            [TenantId] nvarchar(250) NOT NULL,
            [BodId] nvarchar(250) NULL,
            [OriginalBodId] nvarchar(250) NULL,
            [BodNoun] nvarchar(128) NULL,
            [BodVerb] nvarchar(32) NULL,
            [SenderLogicalId] nvarchar(250) NULL,
            [ReplyToMessageId] bigint NULL,
            [AttemptNumber] int NULL,
            [Payload] varbinary(max) NOT NULL,
            [PayloadSha256] binary(32) NULL,
            [ConnectorEntryId] bigint NULL,
            [ConnectorLogicalId] nvarchar(250) NULL,
            [ConnectorCreatedDateTime] datetime NULL,
            [ConnectorWasProcessed] int NULL,
            [MessagePriority] int NOT NULL,
            [HeadersCaptureStatus] nvarchar(16) NOT NULL
                CONSTRAINT [DF_IonMessage_HeadersCaptureStatus] DEFAULT (N'Pending'),
            [ProcessingStatus] nvarchar(16) NOT NULL,
            [ResponseActionCode] nvarchar(32) NULL,
            [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
                CONSTRAINT [DF_IonMessage_CreatedAtLocal]
                DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
            [SentAtLocal] [ebay].[fechaLocal] NULL,
            [ProcessedAtLocal] [ebay].[fechaLocal] NULL,
            [LastErrorCode] nvarchar(128) NULL,
            [LastError] nvarchar(2048) NULL,
            [RetentionUntilLocal] [ebay].[fechaLocal] NULL,
            CONSTRAINT [PK_IonMessage] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [UQ_IonMessage_WorkflowId_Id] UNIQUE ([WorkflowId], [Id]),
            CONSTRAINT [UQ_IonMessage_StepId_Id] UNIQUE ([WorkflowStepId], [Id]),
            CONSTRAINT [FK_IonMessage_WorkflowTenant] FOREIGN KEY ([TenantId], [WorkflowId])
                REFERENCES [ion].[Workflow] ([TenantId], [Id]),
            CONSTRAINT [FK_IonMessage_WorkflowStep] FOREIGN KEY ([WorkflowId], [WorkflowStepId])
                REFERENCES [ion].[WorkflowStep] ([WorkflowId], [Id]),
            CONSTRAINT [FK_IonMessage_Reply] FOREIGN KEY ([WorkflowStepId], [ReplyToMessageId])
                REFERENCES [ion].[Message] ([WorkflowStepId], [Id]),
            CONSTRAINT [CK_IonMessage_Direction] CHECK ([Direction] IN (N'Inbound', N'Outbound')),
            CONSTRAINT [CK_IonMessage_Context] CHECK
                (([WorkflowId] IS NULL AND [WorkflowStepId] IS NULL)
                 OR ([WorkflowId] IS NOT NULL AND [WorkflowStepId] IS NOT NULL)),
            CONSTRAINT [CK_IonMessage_Attempt] CHECK ([AttemptNumber] IS NULL OR [AttemptNumber] > 0),
            CONSTRAINT [CK_IonMessage_Headers] CHECK
                ([HeadersCaptureStatus] IN (N'Pending', N'Complete', N'NotRequired')),
            CONSTRAINT [CK_IonMessage_DirectionStatus] CHECK
                (([Direction] = N'Outbound' AND [ProcessingStatus] IN (N'Prepared', N'Published'))
                 OR ([Direction] = N'Inbound' AND [ProcessingStatus] IN
                     (N'Pending', N'Applied', N'Duplicate', N'Unmatched', N'Late', N'Ignored', N'Invalid', N'Failed'))),
            CONSTRAINT [CK_IonMessage_Outbound] CHECK
                ([Direction] <> N'Outbound'
                 OR ([WorkflowStepId] IS NOT NULL AND [AttemptNumber] IS NOT NULL
                     AND [BodId] IS NOT NULL AND LEN(LTRIM(RTRIM([BodId]))) > 0
                     AND [BodNoun] IS NOT NULL AND [BodVerb] IS NOT NULL AND [SenderLogicalId] IS NOT NULL
                     AND [ReplyToMessageId] IS NULL)),
            CONSTRAINT [CK_IonMessage_Published] CHECK
                ([ProcessingStatus] <> N'Published'
                 OR ([SentAtLocal] IS NOT NULL AND [ConnectorEntryId] IS NOT NULL AND [HeadersCaptureStatus] = N'Complete')),
            CONSTRAINT [CK_IonMessage_ReplyContext] CHECK
                ([ReplyToMessageId] IS NULL OR ([Direction] = N'Inbound' AND [WorkflowStepId] IS NOT NULL)),
            CONSTRAINT [CK_IonMessage_NoSelfReply] CHECK ([ReplyToMessageId] IS NULL OR [ReplyToMessageId] <> [Id]),
            CONSTRAINT [CK_IonMessage_Applied] CHECK
                ([ProcessingStatus] <> N'Applied'
                 OR ([ReplyToMessageId] IS NOT NULL AND [ProcessedAtLocal] IS NOT NULL))
        );
    END;

    IF OBJECT_ID(N'[ion].[MessageHeader]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[MessageHeader]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [MessageId] bigint NOT NULL,
            [HeaderNumber] int NOT NULL,
            [HeaderKey] nvarchar(250) NOT NULL,
            [HeaderValue] nvarchar(250) NOT NULL,
            [ConnectorHeaderId] bigint NULL,
            CONSTRAINT [PK_IonMessageHeader] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [UQ_IonMessageHeader_Number] UNIQUE ([MessageId], [HeaderNumber]),
            CONSTRAINT [FK_IonMessageHeader_Message] FOREIGN KEY ([MessageId]) REFERENCES [ion].[Message] ([Id]),
            CONSTRAINT [CK_IonMessageHeader_Number] CHECK ([HeaderNumber] > 0)
        );
    END;

    IF OBJECT_ID(N'[ion].[StepResult]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[StepResult]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [WorkflowStepId] bigint NOT NULL,
            [SourceMessageId] bigint NOT NULL,
            [ResultNumber] int NOT NULL,
            [ResultRole] nvarchar(64) NOT NULL,
            [EntityId] nvarchar(250) NOT NULL,
            [AccountingEntityId] nvarchar(250) NULL,
            [LogicalId] nvarchar(250) NULL,
            [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
                CONSTRAINT [DF_IonStepResult_CreatedAtLocal]
                DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
            CONSTRAINT [PK_IonStepResult] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [UQ_IonStepResult_Number] UNIQUE ([SourceMessageId], [ResultNumber]),
            CONSTRAINT [FK_IonStepResult_Message] FOREIGN KEY ([WorkflowStepId], [SourceMessageId])
                REFERENCES [ion].[Message] ([WorkflowStepId], [Id]),
            CONSTRAINT [CK_IonStepResult_Number] CHECK ([ResultNumber] > 0),
            CONSTRAINT [CK_IonStepResult_RequiredText] CHECK
                (LEN(LTRIM(RTRIM([ResultRole]))) > 0 AND LEN(LTRIM(RTRIM([EntityId]))) > 0)
        );
    END;

    IF OBJECT_ID(N'[ion].[WorkflowEvent]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[WorkflowEvent]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [WorkflowId] bigint NOT NULL,
            [WorkflowStepId] bigint NULL,
            [MessageId] bigint NULL,
            [EventType] nvarchar(64) NOT NULL,
            [PreviousStatus] nvarchar(24) NULL,
            [NewStatus] nvarchar(24) NULL,
            [ErrorCode] nvarchar(128) NULL,
            [Description] nvarchar(2048) NULL,
            [Details] nvarchar(max) NULL,
            [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
                CONSTRAINT [DF_IonWorkflowEvent_CreatedAtLocal]
                DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
            CONSTRAINT [PK_IonWorkflowEvent] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [FK_IonWorkflowEvent_Workflow] FOREIGN KEY ([WorkflowId]) REFERENCES [ion].[Workflow] ([Id]),
            CONSTRAINT [FK_IonWorkflowEvent_Step] FOREIGN KEY ([WorkflowId], [WorkflowStepId])
                REFERENCES [ion].[WorkflowStep] ([WorkflowId], [Id]),
            CONSTRAINT [FK_IonWorkflowEvent_Message] FOREIGN KEY ([WorkflowId], [MessageId])
                REFERENCES [ion].[Message] ([WorkflowId], [Id]),
            CONSTRAINT [FK_IonWorkflowEvent_StepMessage] FOREIGN KEY ([WorkflowStepId], [MessageId])
                REFERENCES [ion].[Message] ([WorkflowStepId], [Id]),
            CONSTRAINT [CK_IonWorkflowEvent_Type] CHECK (LEN(LTRIM(RTRIM([EventType]))) > 0),
            CONSTRAINT [CK_IonWorkflowEvent_Details] CHECK ([Details] IS NULL OR ISJSON([Details]) = 1)
        );
    END;

    -- Persistent technical work allows diagnostics and bounded retry tracking.
    -- ResponseTimeout always points to a specific outbound message/attempt.
    IF OBJECT_ID(N'[ion].[BrokerWorkItem]', N'U') IS NULL
    BEGIN
        CREATE TABLE [ion].[BrokerWorkItem]
        (
            [Id] bigint IDENTITY(1,1) NOT NULL,
            [WorkType] nvarchar(24) NOT NULL,
            [MessageId] bigint NOT NULL,
            [Status] nvarchar(16) NOT NULL
                CONSTRAINT [DF_IonBrokerWorkItem_Status] DEFAULT (N'Pending'),
            [AttemptCount] int NOT NULL
                CONSTRAINT [DF_IonBrokerWorkItem_AttemptCount] DEFAULT (0),
            [MaxAttemptCount] int NOT NULL,
            [ConversationHandle] uniqueidentifier NULL,
            [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
                CONSTRAINT [DF_IonBrokerWorkItem_CreatedAtLocal]
                DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
            [NextAttemptAtLocal] [ebay].[fechaLocal] NULL,
            [LastAttemptAtLocal] [ebay].[fechaLocal] NULL,
            [CompletedAtLocal] [ebay].[fechaLocal] NULL,
            [LastErrorCode] nvarchar(128) NULL,
            [LastError] nvarchar(2048) NULL,
            CONSTRAINT [PK_IonBrokerWorkItem] PRIMARY KEY CLUSTERED ([Id]),
            CONSTRAINT [UQ_IonBrokerWorkItem_TypeMessage] UNIQUE ([WorkType], [MessageId]),
            CONSTRAINT [FK_IonBrokerWorkItem_Message] FOREIGN KEY ([MessageId]) REFERENCES [ion].[Message] ([Id]),
            CONSTRAINT [CK_IonBrokerWorkItem_Type] CHECK ([WorkType] IN (N'InboxReceived', N'ResponseTimeout')),
            CONSTRAINT [CK_IonBrokerWorkItem_Status] CHECK
                ([Status] IN (N'Pending', N'Processing', N'Completed', N'Failed', N'Quarantined', N'Cancelled')),
            CONSTRAINT [CK_IonBrokerWorkItem_Attempts] CHECK
                ([AttemptCount] >= 0 AND [MaxAttemptCount] > 0 AND [AttemptCount] <= [MaxAttemptCount]),
            CONSTRAINT [CK_IonBrokerWorkItem_Completed] CHECK
                ([Status] <> N'Completed' OR [CompletedAtLocal] IS NOT NULL)
        );
    END;

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[Workflow]') AND [name] = N'IX_IonWorkflow_Status')
        CREATE INDEX [IX_IonWorkflow_Status] ON [ion].[Workflow] ([Status], [CreatedAtLocal]);

    -- The initial model is sequential: only one outstanding step per workflow.
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[WorkflowStep]') AND [name] = N'UX_IonWorkflowStep_OneWaiting')
        CREATE UNIQUE INDEX [UX_IonWorkflowStep_OneWaiting] ON [ion].[WorkflowStep] ([WorkflowId])
            WHERE [Status] = N'WaitingForResponse';

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[WorkflowStep]') AND [name] = N'IX_IonWorkflowStep_Waiting')
        CREATE INDEX [IX_IonWorkflowStep_Waiting] ON [ion].[WorkflowStep] ([ResponseDueAtLocal])
            INCLUDE ([WorkflowId], [CurrentAttemptNumber], [Status]) WHERE [Status] = N'WaitingForResponse';

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[Message]') AND [name] = N'UX_IonMessage_OutboundBodId')
        CREATE UNIQUE INDEX [UX_IonMessage_OutboundBodId] ON [ion].[Message] ([TenantId], [BodId])
            WHERE [Direction] = N'Outbound';

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[Message]') AND [name] = N'UX_IonMessage_OutboundAttempt')
        CREATE UNIQUE INDEX [UX_IonMessage_OutboundAttempt] ON [ion].[Message] ([WorkflowStepId], [AttemptNumber])
            WHERE [Direction] = N'Outbound';

    -- Applied is reserved for the one terminal business response to an attempt.
    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[Message]') AND [name] = N'UX_IonMessage_AppliedResponse')
        CREATE UNIQUE INDEX [UX_IonMessage_AppliedResponse] ON [ion].[Message] ([ReplyToMessageId])
            WHERE [ProcessingStatus] = N'Applied';

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[Message]') AND [name] = N'IX_IonMessage_InboundCorrelation')
        CREATE INDEX [IX_IonMessage_InboundCorrelation] ON [ion].[Message] ([TenantId], [OriginalBodId])
            INCLUDE ([ProcessingStatus], [ReplyToMessageId], [WorkflowStepId]) WHERE [Direction] = N'Inbound';

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[Message]') AND [name] = N'IX_IonMessage_ConnectorReference')
        CREATE INDEX [IX_IonMessage_ConnectorReference] ON [ion].[Message] ([Direction], [ConnectorEntryId]);

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[StepResult]') AND [name] = N'IX_IonStepResult_Step')
        CREATE INDEX [IX_IonStepResult_Step] ON [ion].[StepResult] ([WorkflowStepId], [ResultRole]);

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[WorkflowEvent]') AND [name] = N'IX_IonWorkflowEvent_Workflow')
        CREATE INDEX [IX_IonWorkflowEvent_Workflow] ON [ion].[WorkflowEvent] ([WorkflowId], [Id]);

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[BrokerWorkItem]') AND [name] = N'IX_IonBrokerWorkItem_Pending')
        CREATE INDEX [IX_IonBrokerWorkItem_Pending] ON [ion].[BrokerWorkItem] ([Status], [NextAttemptAtLocal], [Id])
            INCLUDE ([WorkType], [MessageId], [AttemptCount], [MaxAttemptCount]);

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE [object_id] = OBJECT_ID(N'[ion].[BrokerWorkItem]') AND [name] = N'UX_IonBrokerWorkItem_Conversation')
        CREATE UNIQUE INDEX [UX_IonBrokerWorkItem_Conversation] ON [ion].[BrokerWorkItem] ([ConversationHandle])
            WHERE [ConversationHandle] IS NOT NULL;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
