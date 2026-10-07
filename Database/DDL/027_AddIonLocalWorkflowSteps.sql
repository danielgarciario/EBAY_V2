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

-- Explicit migration for installations of 022 with BOD-only steps.
-- Existing rows become Bod; no workflow is renumbered or otherwise modified.
-- Apply before reapplying the updated 024 and before installing 028.
IF OBJECT_ID(N'[ion].[WorkflowStep]', N'U') IS NULL
    THROW 52700, N'Die Tabelle ion.WorkflowStep fehlt. Zuerst Skript 022 ausführen.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF COL_LENGTH(N'ion.WorkflowStep', N'StepType') IS NULL
        EXEC(N'ALTER TABLE [ion].[WorkflowStep] ADD [StepType] nvarchar(24) NOT NULL
            CONSTRAINT [DF_IonWorkflowStep_StepType] DEFAULT (N''Bod'') WITH VALUES;');
    IF COL_LENGTH(N'ion.WorkflowStep', N'LocalProcedureCode') IS NULL
        EXEC(N'ALTER TABLE [ion].[WorkflowStep] ADD [LocalProcedureCode] nvarchar(64) NULL;');

    -- Only these model-owned constraints are replaced. All changes are atomic.
    IF OBJECT_ID(N'[ion].[CK_IonWorkflowStep_RequiredText]', N'C') IS NOT NULL
        ALTER TABLE [ion].[WorkflowStep] DROP CONSTRAINT [CK_IonWorkflowStep_RequiredText];
    IF OBJECT_ID(N'[ion].[CK_IonWorkflowStep_Kind]', N'C') IS NOT NULL
        ALTER TABLE [ion].[WorkflowStep] DROP CONSTRAINT [CK_IonWorkflowStep_Kind];
    IF OBJECT_ID(N'[ion].[CK_IonWorkflowStep_Waiting]', N'C') IS NOT NULL
        ALTER TABLE [ion].[WorkflowStep] DROP CONSTRAINT [CK_IonWorkflowStep_Waiting];
    IF OBJECT_ID(N'[ion].[CK_IonWorkflowStep_Timeout]', N'C') IS NOT NULL
        ALTER TABLE [ion].[WorkflowStep] DROP CONSTRAINT [CK_IonWorkflowStep_Timeout];

    ALTER TABLE [ion].[WorkflowStep] ALTER COLUMN [BodNoun] nvarchar(128) NULL;
    ALTER TABLE [ion].[WorkflowStep] ALTER COLUMN [RequestVerb] nvarchar(32) NULL;
    ALTER TABLE [ion].[WorkflowStep] ALTER COLUMN [ExpectedResponseVerb] nvarchar(32) NULL;
    ALTER TABLE [ion].[WorkflowStep] ALTER COLUMN [ExpectedSenderLogicalId] nvarchar(250) NULL;
    ALTER TABLE [ion].[WorkflowStep] ALTER COLUMN [ResponseTimeoutSeconds] int NULL;

    -- Dynamic DDL compiles after new columns exist, including on the first run.
    EXEC(N'ALTER TABLE [ion].[WorkflowStep] WITH CHECK ADD
        CONSTRAINT [CK_IonWorkflowStep_RequiredText] CHECK (LEN(LTRIM(RTRIM([StepCode]))) > 0),
        CONSTRAINT [CK_IonWorkflowStep_Timeout] CHECK ([ResponseTimeoutSeconds] > 0),
        CONSTRAINT [CK_IonWorkflowStep_Kind] CHECK
            (([StepType] = N''Bod'' AND [LocalProcedureCode] IS NULL
              AND [BodNoun] IS NOT NULL AND LEN(LTRIM(RTRIM([BodNoun]))) > 0
              AND [RequestVerb] IS NOT NULL AND LEN(LTRIM(RTRIM([RequestVerb]))) > 0
              AND [ExpectedResponseVerb] IS NOT NULL AND LEN(LTRIM(RTRIM([ExpectedResponseVerb]))) > 0
              AND [ExpectedSenderLogicalId] IS NOT NULL AND LEN(LTRIM(RTRIM([ExpectedSenderLogicalId]))) > 0
              AND [ResponseTimeoutSeconds] IS NOT NULL AND [ResponseTimeoutSeconds] > 0)
             OR ([StepType] = N''LocalProcedure'' AND [LocalProcedureCode] IS NOT NULL
                 AND LEN(LTRIM(RTRIM([LocalProcedureCode]))) > 0
                 AND [BodNoun] IS NULL AND [RequestVerb] IS NULL AND [ExpectedResponseVerb] IS NULL
                 AND [ExpectedSenderLogicalId] IS NULL AND [ResponseTimeoutSeconds] IS NULL
                 AND [AcceptModified] = 0 AND [RequireEntityResult] = 0)),
        CONSTRAINT [CK_IonWorkflowStep_Waiting] CHECK
            ([Status] <> N''WaitingForResponse'' OR ([StepType] = N''Bod''
             AND [CurrentAttemptNumber] > 0 AND [LastSentAtLocal] IS NOT NULL AND [ResponseDueAtLocal] IS NOT NULL));');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
