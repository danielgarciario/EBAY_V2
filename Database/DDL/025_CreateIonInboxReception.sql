USE [EBAY];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- Matches the connector entry shape and supports multi-row INSERT statements.
IF TYPE_ID(N'ion.InboxEntryCaptureTableType') IS NULL
    EXEC(N'CREATE TYPE [ion].[InboxEntryCaptureTableType] AS TABLE
    (
        [C_ID] bigint NOT NULL PRIMARY KEY,
        [C_XML] varbinary(max) NOT NULL,
        [C_TENANT_ID] nvarchar(250) NOT NULL,
        [C_MESSAGE_PRIORITY] int NOT NULL,
        [C_CREATED_DATE_TIME] datetime NOT NULL,
        [C_WAS_PROCESSED] int NOT NULL,
        [C_LOGICAL_ID] nvarchar(250) NULL
    );');
GO

CREATE OR ALTER PROCEDURE [ion].[NotifyInboxWorkItems]
    @WorkItems xml
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT = 0
        THROW 52500, N'Die Broker-Benachrichtigung benötigt eine aktive Transaktion.', 1;
    IF @WorkItems IS NULL OR @WorkItems.exist('/IonWorkItems/Item') = 0
        THROW 52501, N'Es wurden keine Inbox-Arbeitsaufträge angegeben.', 1;

    DECLARE @Handle uniqueidentifier;
    DECLARE @BrokerInstance nvarchar(36) = CONVERT(nvarchar(36),
        (SELECT [service_broker_guid] FROM sys.databases WHERE [database_id] = DB_ID()));
    BEGIN DIALOG CONVERSATION @Handle
        FROM SERVICE [EBAY.ION.ControlService]
        TO SERVICE N'EBAY.ION.WorkService', @BrokerInstance
        ON CONTRACT [EBAY.ION.WorkContract]
        WITH ENCRYPTION = OFF;
    SEND ON CONVERSATION @Handle MESSAGE TYPE [EBAY.ION.WorkItem] (@WorkItems);
    -- The target ends the dialog after processing; ControlQueue closes the initiator.
END;
GO

CREATE OR ALTER PROCEDURE [ion].[CaptureInboxEntries]
    @Entries [ion].[InboxEntryCaptureTableType] READONLY
AS
BEGIN
    SET NOCOUNT ON;
    SET ANSI_PADDING ON;
    SET ANSI_WARNINGS ON;
    SET ARITHABORT ON;
    SET CONCAT_NULL_YIELDS_NULL ON;
    SET NUMERIC_ROUNDABORT OFF;
    IF @@TRANCOUNT = 0
        THROW 52502, N'Die Inbox-Erfassung benötigt eine aktive Transaktion.', 1;
    IF NOT EXISTS (SELECT 1 FROM @Entries) RETURN;

    DECLARE @CapturedMessages TABLE ([Id] bigint PRIMARY KEY);
    DECLARE @WorkItems TABLE ([Id] bigint PRIMARY KEY);

    INSERT INTO [ion].[Message]
        ([Direction], [TenantId], [Payload], [PayloadSha256], [ConnectorEntryId], [ConnectorLogicalId],
         [ConnectorCreatedDateTime], [ConnectorWasProcessed], [MessagePriority], [ProcessingStatus])
    OUTPUT inserted.[Id] INTO @CapturedMessages ([Id])
    SELECT N'Inbound', [C_TENANT_ID], [C_XML], HASHBYTES(N'SHA2_256', [C_XML]), [C_ID], [C_LOGICAL_ID],
           [C_CREATED_DATE_TIME], [C_WAS_PROCESSED], [C_MESSAGE_PRIORITY], N'Pending'
    FROM @Entries;

    INSERT INTO [ion].[BrokerWorkItem] ([WorkType], [MessageId], [MaxAttemptCount])
    OUTPUT inserted.[Id] INTO @WorkItems ([Id])
    SELECT N'InboxReceived', [Id], 3 FROM @CapturedMessages;

    DECLARE @Envelope xml = (SELECT [Id] AS [@id] FROM @WorkItems ORDER BY [Id] FOR XML PATH(N'Item'), ROOT(N'IonWorkItems'), TYPE);
    EXEC [ion].[NotifyInboxWorkItems] @WorkItems = @Envelope;
END;
GO

-- Manual archival/replay of a selected existing connector row. Business application is deduplicated later.
CREATE OR ALTER PROCEDURE [ion].[CaptureExistingInboxEntry]
    @ConnectorEntryId bigint
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT <> 0
        THROW 52504, N'Die manuelle Inbox-Erfassung darf nicht innerhalb einer bestehenden Transaktion gestartet werden.', 1;
    SET XACT_ABORT ON;
    DECLARE @Entries [ion].[InboxEntryCaptureTableType];
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT INTO @Entries
        SELECT [C_ID], [C_XML], [C_TENANT_ID], [C_MESSAGE_PRIORITY], [C_CREATED_DATE_TIME], [C_WAS_PROCESSED], [C_LOGICAL_ID]
        FROM [dbo].[COR_INBOX_ENTRY] WHERE [C_ID] = @ConnectorEntryId;
        IF NOT EXISTS (SELECT 1 FROM @Entries)
            THROW 52503, N'Der Inbox-Eintrag wurde nicht gefunden.', 1;
        EXEC [ion].[CaptureInboxEntries] @Entries = @Entries;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Create/alter and disable atomically: other sessions must never see an enabled new trigger here.
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC(N'CREATE OR ALTER TRIGGER [dbo].[TR_IonCaptureInbox]
ON [dbo].[COR_INBOX_ENTRY]
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted) RETURN;
    DECLARE @Entries [ion].[InboxEntryCaptureTableType];
    INSERT INTO @Entries
    SELECT [C_ID], [C_XML], [C_TENANT_ID], [C_MESSAGE_PRIORITY], [C_CREATED_DATE_TIME], [C_WAS_PROCESSED], [C_LOGICAL_ID]
    FROM inserted;
    EXEC [ion].[CaptureInboxEntries] @Entries = @Entries;
END;');

-- Capture is enabled explicitly by 026 after the user has reviewed and tested the receiver.
    DISABLE TRIGGER [dbo].[TR_IonCaptureInbox] ON [dbo].[COR_INBOX_ENTRY];
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
