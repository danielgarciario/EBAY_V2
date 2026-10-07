USE [EBAY];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET XACT_ABORT ON;
GO

-- Structural DDL with empty activation procedures: no trigger or SEND is created.
-- Activation stays OFF until the procedures implement message processing.
-- Existing procedure bodies and configured queue activation are preserved.
-- Existing queues without an activation procedure receive the initial OFF binding.
-- This script never enables or resets database-level Service Broker.
-- Future handlers must process EndDialog, Error and DialogTimer as appropriate.
-- Dotted Broker names are single identifiers, enclosed in one pair of brackets.

IF SCHEMA_ID(N'ion') IS NULL OR OBJECT_ID(N'[ion].[BrokerWorkItem]', N'U') IS NULL
    THROW 52300, N'Das ION-Datenmodell fehlt. Zuerst das Skript 022_CreateIonWorkflowTables.sql ausführen.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    -- Internal envelope: <IonWorkItem id="123"/>. This is not an ERP BOD.
    IF NOT EXISTS (SELECT 1 FROM sys.service_message_types WHERE [name] = N'EBAY.ION.WorkItem')
        CREATE MESSAGE TYPE [EBAY.ION.WorkItem] VALIDATION = WELL_FORMED_XML;

    IF NOT EXISTS (SELECT 1 FROM sys.service_contracts WHERE [name] = N'EBAY.ION.WorkContract')
        CREATE CONTRACT [EBAY.ION.WorkContract]
            ([EBAY.ION.WorkItem] SENT BY INITIATOR);

    -- CREATE PROCEDURE must be the first statement in its own batch.
    -- Create placeholders only when absent; never overwrite later implementations.
    IF OBJECT_ID(N'[ion].[ProcessWorkQueue]', N'P') IS NULL
        EXEC(N'CREATE PROCEDURE [ion].[ProcessWorkQueue]
AS
BEGIN
    SET NOCOUNT ON;
    -- TODO: Receive work items and advance the associated workflow transactionally.
    -- Keep queue activation OFF while this procedure is a placeholder.
    RETURN;
END;');

    IF OBJECT_ID(N'[ion].[ProcessControlQueue]', N'P') IS NULL
        EXEC(N'CREATE PROCEDURE [ion].[ProcessControlQueue]
AS
BEGIN
    SET NOCOUNT ON;
    -- TODO: Handle EndDialog, Error and DialogTimer and close conversations.
    -- Keep queue activation OFF while this procedure is a placeholder.
    RETURN;
END;');

    IF OBJECT_ID(N'[ion].[WorkQueue]', N'SQ') IS NULL
        CREATE QUEUE [ion].[WorkQueue]
            WITH STATUS = ON,
                 RETENTION = OFF,
                 ACTIVATION
                 (
                     STATUS = OFF,
                     PROCEDURE_NAME = [ion].[ProcessWorkQueue],
                     MAX_QUEUE_READERS = 1,
                     EXECUTE AS OWNER
                 ),
                 POISON_MESSAGE_HANDLING (STATUS = ON);
    ELSE IF EXISTS
    (
        SELECT 1 FROM sys.service_queues
        WHERE [object_id] = OBJECT_ID(N'[ion].[WorkQueue]', N'SQ')
          AND NULLIF([activation_procedure], N'') IS NULL
    )
        ALTER QUEUE [ion].[WorkQueue]
            WITH ACTIVATION
            (
                STATUS = OFF,
                PROCEDURE_NAME = [ion].[ProcessWorkQueue],
                MAX_QUEUE_READERS = 1,
                EXECUTE AS OWNER
            );

    -- The initiator also needs a queue for lifecycle events and local timers.
    IF OBJECT_ID(N'[ion].[ControlQueue]', N'SQ') IS NULL
        CREATE QUEUE [ion].[ControlQueue]
            WITH STATUS = ON,
                 RETENTION = OFF,
                 ACTIVATION
                 (
                     STATUS = OFF,
                     PROCEDURE_NAME = [ion].[ProcessControlQueue],
                     MAX_QUEUE_READERS = 1,
                     EXECUTE AS OWNER
                 ),
                 POISON_MESSAGE_HANDLING (STATUS = ON);
    ELSE IF EXISTS
    (
        SELECT 1 FROM sys.service_queues
        WHERE [object_id] = OBJECT_ID(N'[ion].[ControlQueue]', N'SQ')
          AND NULLIF([activation_procedure], N'') IS NULL
    )
        ALTER QUEUE [ion].[ControlQueue]
            WITH ACTIVATION
            (
                STATUS = OFF,
                PROCEDURE_NAME = [ion].[ProcessControlQueue],
                MAX_QUEUE_READERS = 1,
                EXECUTE AS OWNER
            );

    IF NOT EXISTS (SELECT 1 FROM sys.services WHERE [name] = N'EBAY.ION.WorkService')
        CREATE SERVICE [EBAY.ION.WorkService]
            AUTHORIZATION [dbo]
            ON QUEUE [ion].[WorkQueue] ([EBAY.ION.WorkContract]);

    IF NOT EXISTS (SELECT 1 FROM sys.services WHERE [name] = N'EBAY.ION.ControlService')
        CREATE SERVICE [EBAY.ION.ControlService]
            AUTHORIZATION [dbo]
            ON QUEUE [ion].[ControlQueue];

    IF NOT EXISTS (SELECT 1 FROM sys.routes WHERE [name] = N'IonWorkLocalRoute')
        CREATE ROUTE [IonWorkLocalRoute] AUTHORIZATION [dbo]
            WITH SERVICE_NAME = N'EBAY.ION.WorkService', ADDRESS = N'LOCAL';

    IF NOT EXISTS (SELECT 1 FROM sys.routes WHERE [name] = N'IonControlLocalRoute')
        CREATE ROUTE [IonControlLocalRoute] AUTHORIZATION [dbo]
            WITH SERVICE_NAME = N'EBAY.ION.ControlService', ADDRESS = N'LOCAL';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
