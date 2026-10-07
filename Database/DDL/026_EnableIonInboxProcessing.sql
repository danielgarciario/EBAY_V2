USE [EBAY];
GO

SET XACT_ABORT ON;
GO

-- Opt-in receiver activation only. No outgoing BODs or response timers are created here.
-- Execute manually after 024/025 and the receiver checks, not as part of blind deployment.
BEGIN TRY
    BEGIN TRANSACTION;
    IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE [database_id] = DB_ID() AND [is_broker_enabled] = 1)
        THROW 52600, N'Service Broker ist für diese Datenbank nicht aktiviert. Die Konfiguration muss zuerst geprüft werden.', 1;
    IF OBJECT_ID(N'[ion].[BrokerFailure]', N'U') IS NULL
       OR OBJECT_ID(N'[ion].[CaptureInboxEntries]', N'P') IS NULL
       OR OBJECT_ID(N'[dbo].[TR_IonCaptureInbox]', N'TR') IS NULL
        THROW 52601, N'Die ION-Inbox-Komponenten fehlen. Zuerst die Skripte 024 und 025 ausführen.', 1;
    -- Avoid enabling the empty procedures left by 023 when 024 has not been deployed.
    IF OBJECT_ID(N'[ion].[InboxProcessingStatus]', N'V') IS NULL
       OR OBJECT_ID(N'[ion].[ProcessInboxMessage]', N'P') IS NULL
       OR EXISTS
          (SELECT 1 FROM (VALUES
              (N'ion.ReadAcknowledgmentEnvelope'), (N'ion.MatchAcknowledgmentToStep'),
              (N'ion.CaptureInboxMessageHeaders'), (N'ion.SetInboxProcessingResult'),
              (N'ion.DispatchAcknowledgment'), (N'ion.ExtractAcknowledgmentEntityIds'),
              (N'ion.SaveAcknowledgmentResults'), (N'ion.ApplyAcknowledgmentToWorkflow'),
              (N'ion.ProcessAcknowledgeBillToPartyMaster'), (N'ion.ProcessAcknowledgeContactMaster'),
              (N'ion.ProcessAcknowledgeCustomerPartyMaster'), (N'ion.ProcessAcknowledgePayFromPartyMaster'),
              (N'ion.ProcessAcknowledgeShipToPartyMaster'), (N'ion.ProcessAcknowledgeSalesOrder')
           ) AS required([ProcedureName]) WHERE OBJECT_ID(required.[ProcedureName], N'P') IS NULL)
       OR NOT EXISTS
          (SELECT 1 FROM sys.sql_expression_dependencies
           WHERE [referencing_id] = OBJECT_ID(N'[ion].[ProcessWorkQueue]', N'P')
             AND [referenced_id] = OBJECT_ID(N'[ion].[ProcessInboxMessage]', N'P'))
       OR NOT EXISTS
          (SELECT 1 FROM sys.sql_expression_dependencies
           WHERE [referencing_id] = OBJECT_ID(N'[ion].[ProcessControlQueue]', N'P')
             AND [referenced_id] = OBJECT_ID(N'[ion].[BrokerFailure]', N'U'))
        THROW 52602, N'Die Implementierung der Inbox-Verarbeitung fehlt.', 1;

    ALTER QUEUE [ion].[WorkQueue] WITH ACTIVATION
        (STATUS = ON, PROCEDURE_NAME = [ion].[ProcessWorkQueue], MAX_QUEUE_READERS = 1, EXECUTE AS OWNER);
    ALTER QUEUE [ion].[ControlQueue] WITH ACTIVATION
        (STATUS = ON, PROCEDURE_NAME = [ion].[ProcessControlQueue], MAX_QUEUE_READERS = 1, EXECUTE AS OWNER);
    ENABLE TRIGGER [dbo].[TR_IonCaptureInbox] ON [dbo].[COR_INBOX_ENTRY];
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
