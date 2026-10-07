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

-- Manual checks for 024 only. Never inserts into COR tables or sends Broker messages.
-- Test rows are rolled back. Do not execute from Codex or against a database automatically.
IF @@TRANCOUNT <> 0
    THROW 52999, N'Die Prüfungen dürfen nicht innerhalb einer bestehenden Transaktion gestartet werden.', 1;
IF EXISTS (SELECT 1 FROM sys.databases WHERE [database_id] = DB_ID() AND [compatibility_level] < 130)
    THROW 52998, N'Die JSON-Array-Prüfung benötigt einen Datenbank-Kompatibilitätsgrad von mindestens 130.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @NowLocal datetime2(7) = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time');
    DECLARE @TestBodId nvarchar(250) = CONVERT(nvarchar(36), NEWID());
    DECLARE @TestKey nvarchar(128) = N'inbox-check-' + CONVERT(nvarchar(36), NEWID());
    DECLARE @Response xml = N'<AcknowledgeShipToPartyMaster>
      <ApplicationArea><Sender><LogicalID>lid://infor.ln.infor_ln_107_100_shpw</LogicalID><ConfirmationCode>OnError</ConfirmationCode></Sender><BODID>test</BODID></ApplicationArea>
      <DataArea><Acknowledge><TenantID>shpwr</TenantID><OriginalApplicationArea><BODID>test</BODID></OriginalApplicationArea><ResponseCriteria><ResponseExpression actionCode="Accepted"/></ResponseCriteria></Acknowledge>
        <ShipToPartyMaster><PartyIDs><ID accountingEntity="100" lid="lid://infor.ln.infor_ln_10_7_100">279911</ID></PartyIDs></ShipToPartyMaster>
      </DataArea></AcknowledgeShipToPartyMaster>';
    SET @Response.modify('replace value of (/AcknowledgeShipToPartyMaster/ApplicationArea/BODID/text())[1] with sql:variable("@TestBodId")');
    SET @Response.modify('replace value of (/AcknowledgeShipToPartyMaster/DataArea/Acknowledge/OriginalApplicationArea/BODID/text())[1] with sql:variable("@TestBodId")');

    -- Reader classification describes envelope validity, not acceptance by LN or a stored Message status.
    DECLARE @ReaderActions TABLE ([TestNumber] int PRIMARY KEY, [ActionCode] nvarchar(32));
    INSERT INTO @ReaderActions VALUES (1, N'Accepted'), (2, N'Modified'), (3, N'Rejected');
    DECLARE @ReaderTest int = 1, @ReaderAction nvarchar(32), @ReaderDocument xml,
            @ReaderEnvelope xml, @ReaderClassification nvarchar(16), @ReaderIssue nvarchar(128), @ReaderDescription nvarchar(2048);
    WHILE @ReaderTest <= 3
    BEGIN
        SELECT @ReaderAction = [ActionCode] FROM @ReaderActions WHERE [TestNumber] = @ReaderTest;
        SET @ReaderDocument = @Response;
        SET @ReaderDocument.modify('replace value of (/AcknowledgeShipToPartyMaster/DataArea/Acknowledge/ResponseCriteria/ResponseExpression/@actionCode)[1] with sql:variable("@ReaderAction")');
        EXEC [ion].[ReadAcknowledgmentEnvelope] @Document = @ReaderDocument, @TenantId = N'shpwr',
            @Envelope = @ReaderEnvelope OUTPUT, @Classification = @ReaderClassification OUTPUT,
            @IssueCode = @ReaderIssue OUTPUT, @IssueDescription = @ReaderDescription OUTPUT;
        IF ISNULL(@ReaderClassification, N'') <> N'Valid' OR @ReaderEnvelope IS NULL
           OR @ReaderIssue IS NOT NULL OR @ReaderDescription IS NOT NULL
           OR @ReaderEnvelope.value('(/Acknowledgment/@actionCode)[1]', 'nvarchar(32)') <> @ReaderAction
            THROW 52930, N'Prüfung fehlgeschlagen: eine gültige Antwort erhält nicht die Klassifikation Valid.', 1;
        SET @ReaderTest += 1;
    END;

    EXEC [ion].[ReadAcknowledgmentEnvelope] @Document = NULL, @TenantId = N'shpwr',
        @Envelope = @ReaderEnvelope OUTPUT, @Classification = @ReaderClassification OUTPUT,
        @IssueCode = @ReaderIssue OUTPUT, @IssueDescription = @ReaderDescription OUTPUT;
    IF ISNULL(@ReaderClassification, N'') <> N'Invalid' OR @ReaderEnvelope IS NOT NULL OR ISNULL(@ReaderIssue, N'') <> N'InvalidXml'
        THROW 52931, N'Prüfung fehlgeschlagen: ungültiges XML erhält nicht die Klassifikation Invalid.', 1;

    SET @ReaderDocument = CONVERT(xml, N'<ConfirmBOD/>');
    EXEC [ion].[ReadAcknowledgmentEnvelope] @Document = @ReaderDocument, @TenantId = N'shpwr',
        @Envelope = @ReaderEnvelope OUTPUT, @Classification = @ReaderClassification OUTPUT,
        @IssueCode = @ReaderIssue OUTPUT, @IssueDescription = @ReaderDescription OUTPUT;
    IF ISNULL(@ReaderClassification, N'') <> N'Ignored' OR @ReaderEnvelope IS NOT NULL OR ISNULL(@ReaderIssue, N'') <> N'UnsupportedResponse'
        THROW 52932, N'Prüfung fehlgeschlagen: ein nicht unterstützter Antworttyp erhält nicht die Klassifikation Ignored.', 1;

    INSERT INTO [ion].[Workflow] ([TenantId], [WorkflowType], [RequestKey], [Status], [InputData], [StartedAtLocal])
    VALUES (N'shpwr', N'InboxProcessorCheck', @TestKey, N'Running', N'{}', @NowLocal);
    DECLARE @WorkflowId bigint = SCOPE_IDENTITY();
    INSERT INTO [ion].[WorkflowStep]
        ([WorkflowId], [StepNumber], [StepCode], [BodNoun], [RequestVerb], [ExpectedResponseVerb], [ExpectedSenderLogicalId],
         [Status], [CurrentAttemptNumber], [ResponseTimeoutSeconds], [LastSentAtLocal], [ResponseDueAtLocal])
    VALUES (@WorkflowId, 1, N'ShipTo', N'ShipToPartyMaster', N'Process', N'Acknowledge', N'lid://infor.ln.infor_ln_107_100_shpw',
            N'WaitingForResponse', 1, 300, @NowLocal, DATEADD(second, 300, @NowLocal));
    DECLARE @StepId bigint = SCOPE_IDENTITY();
    INSERT INTO [ion].[WorkflowStep]
        ([WorkflowId], [StepNumber], [StepCode], [BodNoun], [RequestVerb], [ExpectedResponseVerb], [ExpectedSenderLogicalId], [ResponseTimeoutSeconds])
    VALUES (@WorkflowId, 2, N'BillTo', N'BillToPartyMaster', N'Process', N'Acknowledge', N'lid://infor.ln.infor_ln_107_100_shpw', 300);

    -- Synthetic stored send metadata only; this is deliberately not a real BOD template.
    INSERT INTO [ion].[Message]
        ([WorkflowId], [WorkflowStepId], [Direction], [TenantId], [BodId], [BodNoun], [BodVerb], [SenderLogicalId],
         [AttemptNumber], [Payload], [MessagePriority], [ProcessingStatus], [HeadersCaptureStatus], [SentAtLocal], [ConnectorEntryId])
    VALUES (@WorkflowId, @StepId, N'Outbound', N'shpwr', @TestBodId, N'ShipToPartyMaster', N'Process', N'lid://infor.stock.shpwr',
            1, CONVERT(varbinary(max), CONVERT(xml, N'<SyntheticSendMetadata/>')), 4, N'Published', N'Complete', @NowLocal, 0);
    DECLARE @OutboundId bigint = SCOPE_IDENTITY();
    INSERT INTO [ion].[Message] ([Direction], [TenantId], [Payload], [MessagePriority], [ProcessingStatus])
    VALUES (N'Inbound', N'shpwr', CONVERT(varbinary(max), @Response), 4, N'Pending');
    DECLARE @InboundId bigint = SCOPE_IDENTITY();

    SAVE TRANSACTION AcceptedCase;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied' AND [ReplyToMessageId] = @OutboundId)
        THROW 52900, N'Prüfung fehlgeschlagen: Accepted wurde nicht angewendet.', 1;
    IF NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId AND [EntityId] = N'279911' AND [AccountingEntityId] = N'100')
        THROW 52901, N'Prüfung fehlgeschlagen: LN-Identifikator oder Gesellschaft fehlt.', 1;
    IF NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @StepId AND [Status] = N'Completed')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId AND [EventType] = N'NextStepReady')
       OR NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId AND [Status] = N'Running')
        THROW 52902, N'Prüfung fehlgeschlagen: Schrittabschluss oder nächster Schritt ist inkonsistent.', 1;
    INSERT INTO [ion].[Message] ([Direction], [TenantId], [Payload], [MessagePriority], [ProcessingStatus])
    VALUES (N'Inbound', N'shpwr', CONVERT(varbinary(max), @Response), 4, N'Pending');
    DECLARE @DuplicateId bigint = SCOPE_IDENTITY();
    EXEC [ion].[ProcessInboxMessage] @MessageId = @DuplicateId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @DuplicateId AND [ProcessingStatus] = N'Duplicate')
       OR (SELECT COUNT(*) FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId AND [EventType] = N'NextStepReady') <> 1
        THROW 52903, N'Prüfung fehlgeschlagen: doppelte Antwort wurde erneut angewendet.', 1;
    ROLLBACK TRANSACTION AcceptedCase;

    SAVE TRANSACTION RejectedCase;
    DECLARE @Rejected xml = @Response;
    SET @Rejected.modify('replace value of (/AcknowledgeShipToPartyMaster/DataArea/Acknowledge/ResponseCriteria/ResponseExpression/@actionCode)[1] with "Rejected"');
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @Rejected) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId AND [Status] = N'Rejected')
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId AND [EventType] = N'NextStepReady')
        THROW 52904, N'Prüfung fehlgeschlagen: Rejected hat die Kette nicht angehalten.', 1;
    ROLLBACK TRANSACTION RejectedCase;

    SAVE TRANSACTION InvalidCase;
    UPDATE [ion].[Message] SET [Payload] = 0x123400 WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Invalid')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @StepId AND [Status] = N'WaitingForResponse')
        THROW 52905, N'Prüfung fehlgeschlagen: ungültiges XML hat den Schritt verändert.', 1;
    ROLLBACK TRANSACTION InvalidCase;

    SAVE TRANSACTION SenderCase;
    DECLARE @WrongSender xml = @Response;
    SET @WrongSender.modify('replace value of (/AcknowledgeShipToPartyMaster/ApplicationArea/Sender/LogicalID/text())[1] with "lid://unexpected"');
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @WrongSender) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Invalid')
        THROW 52906, N'Prüfung fehlgeschlagen: unerwarteter Absender wurde akzeptiert.', 1;
    ROLLBACK TRANSACTION SenderCase;

    SAVE TRANSACTION UnmatchedCase;
    DECLARE @UnknownOriginal xml = @Response;
    DECLARE @UnknownBodId nvarchar(250) = CONVERT(nvarchar(36), NEWID());
    SET @UnknownOriginal.modify('replace value of (/AcknowledgeShipToPartyMaster/DataArea/Acknowledge/OriginalApplicationArea/BODID/text())[1] with sql:variable("@UnknownBodId")');
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @UnknownOriginal) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Unmatched' AND [WorkflowId] IS NULL)
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @StepId AND [Status] = N'WaitingForResponse')
        THROW 52910, N'Prüfung fehlgeschlagen: eine nicht zugeordnete Antwort hat den Schritt verändert.', 1;
    ROLLBACK TRANSACTION UnmatchedCase;

    SAVE TRANSACTION TenantCase;
    UPDATE [ion].[Message] SET [TenantId] = N'other-tenant' WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Invalid')
        THROW 52911, N'Prüfung fehlgeschlagen: ein widersprüchlicher Mandant wurde akzeptiert.', 1;
    ROLLBACK TRANSACTION TenantCase;

    SAVE TRANSACTION MissingResultCase;
    DECLARE @MissingResult xml = @Response;
    SET @MissingResult.modify('delete /AcknowledgeShipToPartyMaster/DataArea/ShipToPartyMaster/PartyIDs/ID');
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @MissingResult) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Failed' AND [LastErrorCode] = N'MissingEntityResult')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @StepId AND [Status] = N'WaitingForResponse')
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId AND [EventType] = N'NextStepReady')
        THROW 52912, N'Prüfung fehlgeschlagen: fehlende LN-Referenzen haben den Schritt nicht angehalten.', 1;
    ROLLBACK TRANSACTION MissingResultCase;

    SAVE TRANSACTION ModifiedCase;
    DECLARE @Modified xml = @Response;
    SET @Modified.modify('replace value of (/AcknowledgeShipToPartyMaster/DataArea/Acknowledge/ResponseCriteria/ResponseExpression/@actionCode)[1] with "Modified"');
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @Modified) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Failed' AND [LastErrorCode] = N'ModifiedRequiresReview')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @StepId AND [Status] = N'WaitingForResponse')
        THROW 52913, N'Prüfung fehlgeschlagen: Modified wurde ohne Freigabe akzeptiert.', 1;
    UPDATE [ion].[WorkflowStep] SET [AcceptModified] = 1 WHERE [Id] = @StepId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
        THROW 52914, N'Prüfung fehlgeschlagen: freigegebenes Modified wurde nicht angewendet.', 1;
    ROLLBACK TRANSACTION ModifiedCase;

    SAVE TRANSACTION LateCase;
    UPDATE [ion].[WorkflowStep] SET [Status] = N'TimedOut' WHERE [Id] = @StepId;
    UPDATE [ion].[Workflow] SET [Status] = N'TimedOut' WHERE [Id] = @WorkflowId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Late')
        THROW 52907, N'Prüfung fehlgeschlagen: verspätete Antwort wurde angewendet.', 1;
    ROLLBACK TRANSACTION LateCase;

    SAVE TRANSACTION NamespaceCase;
    DECLARE @WithNamespace nvarchar(max) = REPLACE(CONVERT(nvarchar(max), @Response),
        N'<AcknowledgeShipToPartyMaster>', N'<AcknowledgeShipToPartyMaster xmlns="http://schema.infor.com/InforOAGIS/2">');
    -- XML -> varbinary includes a UTF-16 BOM; nvarchar -> varbinary alone would not.
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), CONVERT(xml, @WithNamespace)) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
        THROW 52908, N'Prüfung fehlgeschlagen: der Infor-Namensraum wird nicht verarbeitet.', 1;
    ROLLBACK TRANSACTION NamespaceCase;

    SAVE TRANSACTION Utf8Case;
    -- All characters in this fixture are ASCII, a valid subset of UTF-8 without a BOM.
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), CONVERT(varchar(max), @Response)) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
        THROW 52915, N'Prüfung fehlgeschlagen: die UTF-8-Antwort wurde nicht verarbeitet.', 1;
    ROLLBACK TRANSACTION Utf8Case;

    -- Direct-child contracts confirmed by real samples, without a JSON override.
    DECLARE @ConfirmedContracts TABLE ([TestNumber] int PRIMARY KEY, [Noun] nvarchar(128), [IdContainer] nvarchar(128), [EntityId] nvarchar(250));
    INSERT INTO @ConfirmedContracts VALUES (1, N'ContactMaster', N'IDs', N'700112702'),
        (2, N'CustomerPartyMaster', N'PartyIDs', N'206728'), (3, N'ShipToPartyMaster', N'PartyIDs', N'206728'),
        (4, N'BillToPartyMaster', N'PartyIDs', N'206728'), (5, N'PayFromPartyMaster', N'PartyIDs', N'206728');
    DECLARE @ContractTest int = 1, @ConfirmedNoun nvarchar(128), @ConfirmedContainer nvarchar(128),
            @ConfirmedId nvarchar(250), @ConfirmedResponse xml;
    WHILE @ContractTest <= 5
    BEGIN
        SELECT @ConfirmedNoun = [Noun], @ConfirmedContainer = [IdContainer], @ConfirmedId = [EntityId]
        FROM @ConfirmedContracts WHERE [TestNumber] = @ContractTest;
        -- Reuse synthetic correlation metadata; keep the structure and returned IDs of the real samples.
        SET @ConfirmedResponse = CONVERT(xml, REPLACE(REPLACE(REPLACE(CONVERT(nvarchar(max), @Response),
            N'ShipToPartyMaster', @ConfirmedNoun), N'PartyIDs', @ConfirmedContainer), N'>279911<', N'>' + @ConfirmedId + N'<'));
        SAVE TRANSACTION ConfirmedContractCase;
        UPDATE [ion].[WorkflowStep] SET [BodNoun] = @ConfirmedNoun, [InputData] = NULL WHERE [Id] = @StepId;
        UPDATE [ion].[Message] SET [BodNoun] = @ConfirmedNoun WHERE [Id] = @OutboundId;
        UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @ConfirmedResponse) WHERE [Id] = @InboundId;
        EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
        IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
           OR NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId AND [EntityId] = @ConfirmedId
                          AND [AccountingEntityId] = N'100' AND [LogicalId] = N'lid://infor.ln.infor_ln_10_7_100')
            THROW 52920, N'Prüfung fehlgeschlagen: ein bestätigter Standardvertrag liefert nicht die erwarteten LN-Referenzen.', 1;
        ROLLBACK TRANSACTION ConfirmedContractCase;
        SET @ContractTest += 1;
    END;

    SAVE TRANSACTION ContactWrongContainerCase;
    DECLARE @WrongContact xml = CONVERT(xml, REPLACE(CONVERT(nvarchar(max), @Response), N'ShipToPartyMaster', N'ContactMaster'));
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'ContactMaster', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'ContactMaster' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @WrongContact) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Failed' AND [LastErrorCode] = N'MissingEntityResult')
        THROW 52921, N'Prüfung fehlgeschlagen: ContactMaster verwendet fälschlich PartyIDs als Standardvertrag.', 1;
    ROLLBACK TRANSACTION ContactWrongContainerCase;

    -- Explicit direct-child overrides remain supported; SalesOrder uses its separate nested contract.
    DECLARE @Nouns TABLE ([TestNumber] int PRIMARY KEY, [Noun] nvarchar(128));
    INSERT INTO @Nouns VALUES (1, N'BillToPartyMaster'), (2, N'ContactMaster'), (3, N'CustomerPartyMaster'),
        (4, N'PayFromPartyMaster'), (5, N'ShipToPartyMaster');
    DECLARE @NounTest int = 1, @TestNoun nvarchar(128), @TestDocument xml, @ExpectedRole nvarchar(64);
    WHILE @NounTest <= 5
    BEGIN
        SELECT @TestNoun = [Noun] FROM @Nouns WHERE [TestNumber] = @NounTest;
        SET @TestDocument = CONVERT(xml, REPLACE(CONVERT(nvarchar(max), @Response), N'ShipToPartyMaster', @TestNoun));
        SET @ExpectedRole = N'ShipTo';
        SAVE TRANSACTION NounHandlerCase;
        UPDATE [ion].[WorkflowStep] SET [BodNoun] = @TestNoun,
            [InputData] = N'{"responseContract":{"idContainer":"PartyIDs"}}' WHERE [Id] = @StepId;
        UPDATE [ion].[Message] SET [BodNoun] = @TestNoun WHERE [Id] = @OutboundId;
        UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @TestDocument) WHERE [Id] = @InboundId;
        EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
        IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
           OR NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId AND [ResultRole] = @ExpectedRole AND [EntityId] = N'279911')
            THROW 52916, N'Prüfung fehlgeschlagen: ein typbezogener Ergebnisprozessor wurde nicht korrekt aufgerufen.', 1;
        ROLLBACK TRANSACTION NounHandlerCase;
        SET @NounTest += 1;
    END;

    -- Real BillTo payload; only correlation IDs are replaced to match the synthetic stored send.
    DECLARE @BillResponse xml = N'<AcknowledgeBillToPartyMaster>
  <ApplicationArea>
    <Sender>
      <LogicalID>lid://infor.ln.infor_ln_107_100_shpw</LogicalID>
      <ComponentID>erp</ComponentID>
      <ConfirmationCode>OnError</ConfirmationCode>
    </Sender>
    <CreationDateTime>2026-04-29T23:20:42Z</CreationDateTime>
    <BODID>A60576E2-96DB-42EC-A1EC-25675C5923BC</BODID>
  </ApplicationArea>
  <DataArea>
    <Acknowledge>
      <TenantID>shpwr</TenantID>
      <AccountingEntityID />
      <LocationID />
      <OriginalApplicationArea>
        <Sender>
          <LogicalID>lid://infor.stock.shpwr</LogicalID>
          <ComponentID>erp</ComponentID>
          <ConfirmationCode>OnError</ConfirmationCode>
        </Sender>
        <CreationDateTime>2026-04-29T23:20:37.780</CreationDateTime>
        <BODID>A60576E2-96DB-42EC-A1EC-25675C5923BC</BODID>
      </OriginalApplicationArea>
      <ResponseCriteria>
        <ResponseExpression actionCode="Accepted" />
      </ResponseCriteria>
    </Acknowledge>
    <BillToPartyMaster>
      <PartyIDs>
        <ID accountingEntity="100" lid="lid://infor.ln.infor_ln_10_7_100">206728</ID>
      </PartyIDs>
      <PaymentMethodCode>216</PaymentMethodCode>
      <Status>
        <EffectiveDateTime>2026-03-29T23:20:37Z</EffectiveDateTime>
      </Status>
      <CurrencyCode>EUR</CurrencyCode>
    </BillToPartyMaster>
  </DataArea>
</AcknowledgeBillToPartyMaster>';
    SET @BillResponse.modify('replace value of (/AcknowledgeBillToPartyMaster/ApplicationArea/BODID/text())[1] with sql:variable("@TestBodId")');
    SET @BillResponse.modify('replace value of (/AcknowledgeBillToPartyMaster/DataArea/Acknowledge/OriginalApplicationArea/BODID/text())[1] with sql:variable("@TestBodId")');
    SAVE TRANSACTION BillToDetailsCase;
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'BillToPartyMaster', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'BillToPartyMaster' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @BillResponse) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    DECLARE @BillDetails nvarchar(max) =
        (SELECT [Details] FROM [ion].[WorkflowEvent] WHERE [MessageId] = @InboundId AND [EventType] = N'AcknowledgmentDetails');
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
       OR NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId AND [EntityId] = N'206728')
       OR @BillDetails IS NULL
       OR ISNULL(JSON_VALUE(@BillDetails, '$.paymentMethodCode'), N'') <> N'216'
       OR ISNULL(JSON_VALUE(@BillDetails, '$.currencyCode'), N'') <> N'EUR'
       OR ISNULL(JSON_VALUE(@BillDetails, '$.effectiveDateTime'), N'') <> N'2026-03-29T23:20:37Z'
        THROW 52922, N'Prüfung fehlgeschlagen: die bestätigten Rechnungsdaten wurden nicht vollständig erhalten.', 1;
    ROLLBACK TRANSACTION BillToDetailsCase;

    -- Real SalesOrder payload; LN DocumentID and Customer AlternateDocumentID must not be confused.
    DECLARE @SalesResponse xml = N'<AcknowledgeSalesOrder>
  <ApplicationArea>
    <Sender>
      <LogicalID>lid://infor.ln.infor_ln_107_100_shpw</LogicalID>
      <ComponentID>erp</ComponentID>
      <ConfirmationCode>OnError</ConfirmationCode>
    </Sender>
    <CreationDateTime>2026-04-29T23:20:54Z</CreationDateTime>
    <BODID>98052B75-658F-42FE-BAF6-D4FDAD4A3357</BODID>
  </ApplicationArea>
  <DataArea>
    <Acknowledge>
      <TenantID>shpwr</TenantID>
      <AccountingEntityID />
      <LocationID />
      <OriginalApplicationArea>
        <Sender>
          <LogicalID>lid://infor.stock.shpwr</LogicalID>
          <ComponentID>erp</ComponentID>
          <ConfirmationCode>OnError</ConfirmationCode>
        </Sender>
        <CreationDateTime>2026-04-29T23:20:48.033</CreationDateTime>
        <BODID>98052B75-658F-42FE-BAF6-D4FDAD4A3357</BODID>
      </OriginalApplicationArea>
      <ResponseCriteria>
        <ResponseExpression actionCode="Accepted" />
      </ResponseCriteria>
    </Acknowledge>
    <SalesOrder>
      <SalesOrderHeader>
        <DocumentID>
          <ID accountingEntity="100" location="D_HW3000" lid="lid://infor.ln.infor_ln_10_7_100">500122843</ID>
        </DocumentID>
        <AlternateDocumentID schemeName="Customer">
          <ID>4310822</ID>
        </AlternateDocumentID>
      </SalesOrderHeader>
      <SalesOrderLine>
        <LineNumber>2</LineNumber>
        <AlternateLineNumber />
      </SalesOrderLine>
      <SalesOrderLine>
        <LineNumber>4</LineNumber>
        <AlternateLineNumber />
      </SalesOrderLine>
      <SalesOrderLine>
        <LineNumber>6</LineNumber>
        <AlternateLineNumber />
      </SalesOrderLine>
      <SalesOrderLine>
        <LineNumber>8</LineNumber>
        <AlternateLineNumber />
      </SalesOrderLine>
      <SalesOrderLine>
        <LineNumber>10</LineNumber>
        <AlternateLineNumber />
      </SalesOrderLine>
    </SalesOrder>
  </DataArea>
</AcknowledgeSalesOrder>';
    SET @SalesResponse.modify('replace value of (/AcknowledgeSalesOrder/ApplicationArea/BODID/text())[1] with sql:variable("@TestBodId")');
    SET @SalesResponse.modify('replace value of (/AcknowledgeSalesOrder/DataArea/Acknowledge/OriginalApplicationArea/BODID/text())[1] with sql:variable("@TestBodId")');
    SAVE TRANSACTION SalesOrderCase;
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'SalesOrder', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'SalesOrder' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @SalesResponse) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    DECLARE @OrderDetails nvarchar(max) =
        (SELECT [Details] FROM [ion].[WorkflowEvent] WHERE [MessageId] = @InboundId AND [EventType] = N'AcknowledgmentDetails');
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
       OR NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId
                      AND [ResultRole] = N'SalesOrderNumber' AND [EntityId] = N'500122843' AND [AccountingEntityId] = N'100'
                      AND [LogicalId] = N'lid://infor.ln.infor_ln_10_7_100')
       OR @OrderDetails IS NULL
       OR ISNULL(JSON_VALUE(@OrderDetails, '$.locationId'), N'') <> N'D_HW3000'
       OR ISNULL(JSON_VALUE(@OrderDetails, '$.customerOrderReference'), N'') <> N'4310822'
        THROW 52923, N'Prüfung fehlgeschlagen: LN-Auftragsnummer, Kundenreferenz oder Standort wurden verwechselt oder nicht gespeichert.', 1;

    DECLARE @ReturnedLines TABLE ([LineNumber] nvarchar(250), [AlternateLineNumber] nvarchar(250));
    INSERT INTO @ReturnedLines
    SELECT [lineNumber], [alternateLineNumber] FROM OPENJSON(@OrderDetails, '$.lines')
    WITH ([lineNumber] nvarchar(250) '$.lineNumber', [alternateLineNumber] nvarchar(250) '$.alternateLineNumber');
    IF (SELECT COUNT(*) FROM @ReturnedLines) <> 5
       OR EXISTS (SELECT [LineNumber] FROM (VALUES (N'2'), (N'4'), (N'6'), (N'8'), (N'10')) AS expected([LineNumber])
                  EXCEPT SELECT [LineNumber] FROM @ReturnedLines)
       OR EXISTS (SELECT 1 FROM @ReturnedLines WHERE [AlternateLineNumber] IS NOT NULL)
        THROW 52924, N'Prüfung fehlgeschlagen: die zurückgegebenen LN-Positionen wurden nicht vollständig erhalten.', 1;

    INSERT INTO [ion].[Message] ([Direction], [TenantId], [Payload], [MessagePriority], [ProcessingStatus])
    VALUES (N'Inbound', N'shpwr', CONVERT(varbinary(max), @SalesResponse), 4, N'Pending');
    DECLARE @DuplicateSalesId bigint = SCOPE_IDENTITY();
    EXEC [ion].[ProcessInboxMessage] @MessageId = @DuplicateSalesId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @DuplicateSalesId AND [ProcessingStatus] = N'Duplicate')
       OR (SELECT COUNT(*) FROM [ion].[WorkflowEvent] WHERE [WorkflowId] = @WorkflowId AND [EventType] = N'AcknowledgmentDetails') <> 1
        THROW 52925, N'Prüfung fehlgeschlagen: zusätzliche Auftragsdaten wurden durch ein Duplikat erneut gespeichert.', 1;
    ROLLBACK TRANSACTION SalesOrderCase;

    SAVE TRANSACTION SalesOrderNumberCase;
    DECLARE @ZeroPaddedSales xml = @SalesResponse;
    SET @ZeroPaddedSales.modify('replace value of (/AcknowledgeSalesOrder/DataArea/SalesOrder/SalesOrderHeader/DocumentID/ID/text())[1] with "000012345"');
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'SalesOrder', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'SalesOrder' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @ZeroPaddedSales) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId AND [ResultRole] = N'SalesOrderNumber' AND [EntityId] = N'000012345')
        THROW 52917, N'Prüfung fehlgeschlagen: führende Nullen der Auftragsnummer gingen verloren.', 1;
    ROLLBACK TRANSACTION SalesOrderNumberCase;

    SAVE TRANSACTION SalesOrderMissingNumberCase;
    DECLARE @MissingSalesNumber xml = @SalesResponse;
    SET @MissingSalesNumber.modify('delete /AcknowledgeSalesOrder/DataArea/SalesOrder/SalesOrderHeader/DocumentID');
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'SalesOrder', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'SalesOrder' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @MissingSalesNumber) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Failed' AND [LastErrorCode] = N'MissingSalesOrderNumber')
       OR NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [Id] = @StepId AND [Status] = N'WaitingForResponse')
       OR EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId)
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [MessageId] = @InboundId AND [EventType] = N'AcknowledgmentDetails')
        THROW 52918, N'Prüfung fehlgeschlagen: die Kundenreferenz wurde als fehlende LN-Auftragsnummer verwendet.', 1;
    ROLLBACK TRANSACTION SalesOrderMissingNumberCase;

    SAVE TRANSACTION SalesOrderNamespaceCase;
    DECLARE @SalesWithNamespace xml = CONVERT(xml, REPLACE(CONVERT(nvarchar(max), @SalesResponse),
        N'<AcknowledgeSalesOrder>', N'<AcknowledgeSalesOrder xmlns="http://schema.infor.com/InforOAGIS/2">'));
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'SalesOrder', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'SalesOrder' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @SalesWithNamespace) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Applied')
       OR NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId AND [EntityId] = N'500122843')
        THROW 52926, N'Prüfung fehlgeschlagen: der verschachtelte Auftragsvertrag funktioniert nicht mit dem Infor-Namensraum.', 1;
    ROLLBACK TRANSACTION SalesOrderNamespaceCase;

    SAVE TRANSACTION SalesOrderRejectedCase;
    DECLARE @RejectedSales xml = @MissingSalesNumber;
    SET @RejectedSales.modify('replace value of (/AcknowledgeSalesOrder/DataArea/Acknowledge/ResponseCriteria/ResponseExpression/@actionCode)[1] with "Rejected"');
    UPDATE [ion].[WorkflowStep] SET [BodNoun] = N'SalesOrder', [InputData] = NULL WHERE [Id] = @StepId;
    UPDATE [ion].[Message] SET [BodNoun] = N'SalesOrder' WHERE [Id] = @OutboundId;
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @RejectedSales) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId AND [Status] = N'Rejected')
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [MessageId] = @InboundId AND [EventType] = N'AcknowledgmentDetails')
        THROW 52927, N'Prüfung fehlgeschlagen: für eine Ablehnung wurde fälschlich eine LN-Auftragsnummer verlangt.', 1;
    ROLLBACK TRANSACTION SalesOrderRejectedCase;

    SAVE TRANSACTION InvalidDetailsCase;
    DECLARE @InvalidDetails xml = N'<Results><Result role="SalesOrderNumber" entityId="500122843"/><Details json="not-json"/></Results>';
    DECLARE @DetailsIssue nvarchar(128), @DetailsError nvarchar(2048);
    EXEC [ion].[SaveAcknowledgmentResults] @MessageId = @InboundId, @StepId = @StepId, @Results = @InvalidDetails,
        @RequireEntityResult = 1, @IssueCode = @DetailsIssue OUTPUT, @IssueDescription = @DetailsError OUTPUT;
    IF ISNULL(@DetailsIssue, N'') <> N'InvalidAcknowledgmentDetails'
       OR EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @InboundId)
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowEvent] WHERE [MessageId] = @InboundId AND [EventType] = N'AcknowledgmentDetails')
        THROW 52928, N'Prüfung fehlgeschlagen: ungültige Zusatzdaten wurden teilweise gespeichert.', 1;
    ROLLBACK TRANSACTION InvalidDetailsCase;

    SAVE TRANSACTION UnsupportedNounCase;
    DECLARE @UnknownNoun xml = CONVERT(xml, REPLACE(CONVERT(nvarchar(max), @Response), N'ShipToPartyMaster', N'UnknownNoun'));
    UPDATE [ion].[Message] SET [Payload] = CONVERT(varbinary(max), @UnknownNoun) WHERE [Id] = @InboundId;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Message] WHERE [Id] = @InboundId AND [ProcessingStatus] = N'Ignored' AND [LastErrorCode] = N'UnsupportedResponse')
        THROW 52919, N'Prüfung fehlgeschlagen: ein nicht unterstützter BOD-Typ wurde weiterverarbeitet.', 1;
    ROLLBACK TRANSACTION UnsupportedNounCase;

    SAVE TRANSACTION FinalStepCase;
    DELETE FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [StepNumber] = 2;
    EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundId;
    IF NOT EXISTS (SELECT 1 FROM [ion].[Workflow] WHERE [Id] = @WorkflowId AND [Status] = N'Completed' AND [CompletedAtLocal] IS NOT NULL)
        THROW 52909, N'Prüfung fehlgeschlagen: der letzte Schritt hat den Prozess nicht abgeschlossen.', 1;
    ROLLBACK TRANSACTION FinalStepCase;

    ROLLBACK TRANSACTION;
    PRINT N'Inbox-Prüfungen erfolgreich. Alle Testdaten wurden zurückgerollt; keine COR-Nachricht wurde veröffentlicht.';
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
