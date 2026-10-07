USE [EBAY];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
SET XACT_ABORT ON;
GO

-- Runtime diagnostics also preserve envelopes that cannot be associated with a workflow.
IF OBJECT_ID(N'[ion].[BrokerFailure]', N'U') IS NULL
BEGIN
    CREATE TABLE [ion].[BrokerFailure]
    (
        [Id] bigint IDENTITY(1,1) NOT NULL,
        [QueueName] nvarchar(128) NOT NULL,
        [ConversationHandle] uniqueidentifier NULL,
        [MessageTypeName] nvarchar(256) NULL,
        [MessageBody] varbinary(max) NULL,
        [ErrorNumber] int NULL,
        [ErrorDescription] nvarchar(2048) NOT NULL,
        [CreatedAtLocal] [ebay].[fechaLocal] NOT NULL
            CONSTRAINT [DF_IonBrokerFailure_CreatedAtLocal]
            DEFAULT (CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')),
        CONSTRAINT [PK_IonBrokerFailure] PRIMARY KEY CLUSTERED ([Id])
    );
END;
GO

-- Shared helpers do not commit or roll back: the queue reader owns the transaction.
CREATE OR ALTER PROCEDURE [ion].[SetInboxProcessingResult]
    @MessageId bigint,
    @Status nvarchar(16),
    @ErrorCode nvarchar(128) = NULL,
    @ErrorDescription nvarchar(2048) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE [ion].[Message]
    SET [ProcessingStatus] = @Status,
        [ProcessedAtLocal] = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time'),
        [LastErrorCode] = @ErrorCode, [LastError] = @ErrorDescription
    WHERE [Id] = @MessageId AND [Direction] = N'Inbound';
END;
GO

CREATE OR ALTER PROCEDURE [ion].[CaptureInboxMessageHeaders]
    @MessageId bigint
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Payload varbinary(max), @TenantId nvarchar(250), @ConnectorEntryId bigint;
    SELECT @Payload = [Payload], @TenantId = [TenantId], @ConnectorEntryId = [ConnectorEntryId]
    FROM [ion].[Message] WHERE [Id] = @MessageId AND [Direction] = N'Inbound';
    IF @ConnectorEntryId IS NULL RETURN;

    -- Capture available headers without claiming that later headers cannot arrive.
    DECLARE @LastHeaderNumber int = ISNULL((SELECT MAX([HeaderNumber]) FROM [ion].[MessageHeader] WHERE [MessageId] = @MessageId), 0);
    INSERT INTO [ion].[MessageHeader] ([MessageId], [HeaderNumber], [HeaderKey], [HeaderValue], [ConnectorHeaderId])
    SELECT @MessageId, @LastHeaderNumber + CONVERT(int, ROW_NUMBER() OVER (ORDER BY h.[C_ID])),
           h.[C_HEADER_KEY], h.[C_HEADER_VALUE], h.[C_ID]
    FROM [dbo].[COR_INBOX_HEADERS] AS h
    INNER JOIN [dbo].[COR_INBOX_ENTRY] AS e ON e.[C_ID] = h.[C_INBOX_ID]
    WHERE e.[C_ID] = @ConnectorEntryId AND e.[C_XML] = @Payload AND e.[C_TENANT_ID] = @TenantId
      AND NOT EXISTS
          (SELECT 1 FROM [ion].[MessageHeader] AS a WHERE a.[MessageId] = @MessageId AND a.[ConnectorHeaderId] = h.[C_ID]);
END;
GO

-- Common envelope only. Business identifiers are read by the noun-specific handlers below.
-- Output: <Acknowledgment noun="" bodId="" originalBodId="" sender="" actionCode=""/>.
CREATE OR ALTER PROCEDURE [ion].[ReadAcknowledgmentEnvelope]
    @Document xml,
    @TenantId nvarchar(250),
    @Envelope xml OUTPUT,
    @Classification nvarchar(16) OUTPUT,
    @IssueCode nvarchar(128) OUTPUT,
    @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Envelope = NULL, @Classification = N'Invalid', @IssueCode = NULL, @IssueDescription = NULL;
    DECLARE @RootName nvarchar(4000), @Namespace nvarchar(4000), @Sender nvarchar(4000),
            @BodId nvarchar(4000), @OriginalBodId nvarchar(4000), @XmlTenant nvarchar(4000), @Action nvarchar(4000);

    IF @Document IS NULL OR @Document.value('count(/*)', 'int') <> 1
    BEGIN
        SET @IssueCode = N'InvalidXml';
        SET @IssueDescription = N'Die Nachricht enthält kein gültiges XML-Dokument mit genau einem Wurzelelement.';
        RETURN;
    END;

    SET @RootName = @Document.value('local-name((/*)[1])', 'nvarchar(4000)');
    SET @Namespace = @Document.value('namespace-uri((/*)[1])', 'nvarchar(4000)');
    IF @Namespace NOT IN (N'', N'http://schema.infor.com/InforOAGIS/2')
    BEGIN
        SET @IssueCode = N'UnsupportedNamespace';
        SET @IssueDescription = N'Der XML-Namensraum wird noch nicht unterstützt.';
        RETURN;
    END;
    IF @Document.exist('//*[namespace-uri(.) != sql:variable("@Namespace")]') = 1
    BEGIN
        SET @IssueCode = N'MixedElementNamespaces';
        SET @IssueDescription = N'Gemischte Element-Namensräume benötigen einen ausdrücklich definierten Antwortvertrag.';
        RETURN;
    END;

    -- Keep the six confirmed wire names case-sensitive.
    IF @RootName COLLATE Latin1_General_100_BIN2 NOT IN
       (N'AcknowledgeBillToPartyMaster', N'AcknowledgeContactMaster', N'AcknowledgeCustomerPartyMaster',
        N'AcknowledgePayFromPartyMaster',
        N'AcknowledgeShipToPartyMaster', N'AcknowledgeSalesOrder')
    BEGIN
        SET @Classification = N'Ignored';
        SET @IssueCode = N'UnsupportedResponse';
        SET @IssueDescription = N'Dieser Antworttyp benötigt einen eigenen Parser. Die Nachricht wurde vollständig archiviert.';
        RETURN;
    END;

    IF @Document.value('count(/*/*[local-name(.)="ApplicationArea"])', 'int') <> 1
       OR @Document.value('count(/*/*[local-name(.)="DataArea"])', 'int') <> 1
       OR @Document.value('count(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"])', 'int') <> 1
    BEGIN
        SET @IssueCode = N'InvalidAcknowledgment';
        SET @IssueDescription = N'Die Bestätigung enthält keine eindeutige ApplicationArea und Acknowledge-Struktur.';
        RETURN;
    END;

    SET @Sender = @Document.value('(/*/*[local-name(.)="ApplicationArea"]/*[local-name(.)="Sender"]/*[local-name(.)="LogicalID"]/text())[1]', 'nvarchar(4000)');
    SET @BodId = @Document.value('(/*/*[local-name(.)="ApplicationArea"]/*[local-name(.)="BODID"]/text())[1]', 'nvarchar(4000)');
    SET @OriginalBodId = @Document.value('(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="OriginalApplicationArea"]/*[local-name(.)="BODID"]/text())[1]', 'nvarchar(4000)');
    SET @XmlTenant = @Document.value('(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="TenantID"]/text())[1]', 'nvarchar(4000)');
    SET @Action = @Document.value('(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="ResponseCriteria"]/*[local-name(.)="ResponseExpression"]/@actionCode)[1]', 'nvarchar(4000)');

    IF NULLIF(@OriginalBodId, N'') IS NULL OR LEN(@OriginalBodId) > 250
       OR NULLIF(@BodId, N'') IS NULL OR LEN(@BodId) > 250
       OR NULLIF(@Sender, N'') IS NULL OR LEN(@Sender) > 250
       OR NULLIF(@XmlTenant, N'') IS NULL OR LEN(@XmlTenant) > 250
       OR @XmlTenant COLLATE Latin1_General_100_BIN2 <> @TenantId COLLATE Latin1_General_100_BIN2
       OR @Action COLLATE Latin1_General_100_BIN2 NOT IN (N'Accepted', N'Modified', N'Rejected') OR @Action IS NULL
       OR @Document.value('count(/*/*[local-name(.)="ApplicationArea"]/*[local-name(.)="Sender"]/*[local-name(.)="LogicalID"])', 'int') <> 1
       OR @Document.value('count(/*/*[local-name(.)="ApplicationArea"]/*[local-name(.)="BODID"])', 'int') <> 1
       OR @Document.value('count(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="OriginalApplicationArea"]/*[local-name(.)="BODID"])', 'int') <> 1
       OR @Document.value('count(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="TenantID"])', 'int') <> 1
       OR @Document.value('count(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="ResponseCriteria"]/*[local-name(.)="ResponseExpression"])', 'int') <> 1
    BEGIN
        SET @IssueCode = N'InvalidResponseFields';
        SET @IssueDescription = N'Die Bestätigung enthält ungültige oder widersprüchliche Identifikatoren, Mandanten oder Ergebnisse.';
        RETURN;
    END;

    SET @Envelope =
    (
        SELECT SUBSTRING(@RootName, 12, 128) AS [@noun], @BodId AS [@bodId], @OriginalBodId AS [@originalBodId],
               @Sender AS [@sender], @Action AS [@actionCode]
        FOR XML PATH(N'Acknowledgment'), TYPE
    );
    -- Envelope validation only, including Rejected. Valid is not a persisted Message status.
    SET @Classification = N'Valid';
END;
GO

-- Correlation and state guards are shared by every noun; locks survive until the caller commits.
CREATE OR ALTER PROCEDURE [ion].[MatchAcknowledgmentToStep]
    @MessageId bigint,
    @Envelope xml,
    @StepId bigint OUTPUT,
    @Classification nvarchar(16) OUTPUT,
    @IssueCode nvarchar(128) OUTPUT,
    @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @StepId = NULL, @Classification = NULL, @IssueCode = NULL, @IssueDescription = NULL;
    DECLARE @TenantId nvarchar(250), @OutboundId bigint, @WorkflowId bigint, @CandidateStepId bigint, @AttemptNumber int;
    DECLARE @BodId nvarchar(250) = @Envelope.value('(/Acknowledgment/@bodId)[1]', 'nvarchar(250)'),
            @OriginalBodId nvarchar(250) = @Envelope.value('(/Acknowledgment/@originalBodId)[1]', 'nvarchar(250)'),
            @Sender nvarchar(250) = @Envelope.value('(/Acknowledgment/@sender)[1]', 'nvarchar(250)'),
            @Noun nvarchar(128) = @Envelope.value('(/Acknowledgment/@noun)[1]', 'nvarchar(128)'),
            @Action nvarchar(32) = @Envelope.value('(/Acknowledgment/@actionCode)[1]', 'nvarchar(32)');
    SELECT @TenantId = [TenantId] FROM [ion].[Message] WHERE [Id] = @MessageId;

    UPDATE [ion].[Message] SET [BodId] = @BodId, [OriginalBodId] = @OriginalBodId,
        [BodVerb] = N'Acknowledge', [BodNoun] = @Noun, [SenderLogicalId] = @Sender, [ResponseActionCode] = @Action
    WHERE [Id] = @MessageId;

    SELECT @OutboundId = [Id], @WorkflowId = [WorkflowId], @CandidateStepId = [WorkflowStepId], @AttemptNumber = [AttemptNumber]
    FROM [ion].[Message]
    WHERE [Direction] = N'Outbound' AND [ProcessingStatus] = N'Published'
      AND [TenantId] = @TenantId AND [BodId] = @OriginalBodId
      AND [TenantId] COLLATE Latin1_General_100_BIN2 = @TenantId COLLATE Latin1_General_100_BIN2
      AND [BodId] COLLATE Latin1_General_100_BIN2 = @OriginalBodId COLLATE Latin1_General_100_BIN2;
    IF @OutboundId IS NULL
    BEGIN
        SET @Classification = N'Unmatched';
        SET @IssueCode = N'UnknownOriginalBod';
        SET @IssueDescription = N'Für diese Antwort wurde keine veröffentlichte Ausgangsnachricht gefunden.';
        RETURN;
    END;

    DECLARE @WorkflowStatus nvarchar(24), @StepStatus nvarchar(24), @CurrentAttempt int,
            @ExpectedNoun nvarchar(128), @ExpectedVerb nvarchar(32), @ExpectedSender nvarchar(250), @StepNumber int,
            @StepType nvarchar(24);
    SELECT @WorkflowStatus = [Status] FROM [ion].[Workflow] WITH (UPDLOCK, HOLDLOCK) WHERE [Id] = @WorkflowId;
    SELECT @StepStatus = [Status], @CurrentAttempt = [CurrentAttemptNumber], @ExpectedNoun = [BodNoun],
           @ExpectedVerb = [ExpectedResponseVerb], @ExpectedSender = [ExpectedSenderLogicalId], @StepNumber = [StepNumber],
           @StepType = [StepType]
    FROM [ion].[WorkflowStep] WITH (UPDLOCK, HOLDLOCK) WHERE [Id] = @CandidateStepId AND [WorkflowId] = @WorkflowId;

    IF @StepType IS NULL OR @StepType <> N'Bod'
       OR @ExpectedVerb COLLATE Latin1_General_100_BIN2 <> N'Acknowledge'
       OR @Noun COLLATE Latin1_General_100_BIN2 <> @ExpectedNoun COLLATE Latin1_General_100_BIN2
       OR @Sender COLLATE Latin1_General_100_BIN2 <> @ExpectedSender COLLATE Latin1_General_100_BIN2
    BEGIN
        SET @Classification = N'Invalid';
        SET @IssueCode = N'UnexpectedResponseOrigin';
        SET @IssueDescription = N'Antworttyp oder Absender stimmen nicht mit dem erwarteten Schritt überein.';
        RETURN;
    END;

    UPDATE [ion].[Message] SET [WorkflowId] = @WorkflowId, [WorkflowStepId] = @CandidateStepId,
        [ReplyToMessageId] = @OutboundId, [AttemptNumber] = @AttemptNumber WHERE [Id] = @MessageId;
    IF EXISTS (SELECT 1 FROM [ion].[Message] WHERE [ReplyToMessageId] = @OutboundId AND [ProcessingStatus] = N'Applied')
    BEGIN
        SET @Classification = N'Duplicate';
        RETURN;
    END;
    IF @WorkflowStatus <> N'Running' OR @StepStatus <> N'WaitingForResponse' OR @CurrentAttempt <> @AttemptNumber
       OR EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [StepNumber] < @StepNumber AND [Status] <> N'Completed')
    BEGIN
        SET @Classification = N'Late';
        SET @IssueCode = N'UnexpectedWorkflowState';
        SET @IssueDescription = N'Die Antwort gehört nicht mehr zum aktiven Versuch.';
        RETURN;
    END;
    SET @StepId = @CandidateStepId;
END;
GO

-- Reusable extraction primitive for confirmed direct-child ID containers.
-- Handlers return data only: <Results><Result role="" entityId="" accountingEntityId="" logicalId=""/></Results>.
-- More complex noun-specific paths can replace this primitive inside one handler without changing the coordinator.
CREATE OR ALTER PROCEDURE [ion].[ExtractAcknowledgmentEntityIds]
    @Document xml,
    @Noun nvarchar(128),
    @StepInput nvarchar(max),
    @ResultRole nvarchar(64),
    @Results xml OUTPUT,
    @IssueCode nvarchar(128) OUTPUT,
    @IssueDescription nvarchar(2048) OUTPUT,
    @DefaultIdContainer nvarchar(128) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Results = CONVERT(xml, N'<Results/>'), @IssueCode = NULL, @IssueDescription = NULL;
    -- Rejections still reach their specific handler, but do not require successful-result IDs.
    IF @Document.value('(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="ResponseCriteria"]/*[local-name(.)="ResponseExpression"]/@actionCode)[1]', 'nvarchar(32)') = N'Rejected'
        RETURN;
    DECLARE @Namespace nvarchar(4000) = @Document.value('namespace-uri((/*)[1])', 'nvarchar(4000)');
    DECLARE @IdContainer nvarchar(4000) = JSON_VALUE(@StepInput, '$.responseContract.idContainer');
    IF @IdContainer IS NULL SET @IdContainer = @DefaultIdContainer;
    IF @IdContainer IS NULL RETURN;
    IF LEN(@IdContainer) > 128 OR NULLIF(@IdContainer, N'') IS NULL
    BEGIN
        SET @IssueCode = N'InvalidResultContract';
        SET @IssueDescription = N'Der konfigurierte ID-Container ist ungültig.';
        RETURN;
    END;
    SET @Results =
    (
        SELECT @ResultRole AS [@role], r.n.value('(text())[1]', 'nvarchar(4000)') AS [@entityId],
               r.n.value('(@accountingEntity)[1]', 'nvarchar(4000)') AS [@accountingEntityId],
               r.n.value('(@lid)[1]', 'nvarchar(4000)') AS [@logicalId]
        FROM @Document.nodes('/*/*[local-name(.)="DataArea" and namespace-uri(.)=sql:variable("@Namespace")]/*[local-name(.)=sql:variable("@Noun") and namespace-uri(.)=sql:variable("@Namespace")]/*[local-name(.)=sql:variable("@IdContainer") and namespace-uri(.)=sql:variable("@Namespace")]/*[local-name(.)="ID" and namespace-uri(.)=sql:variable("@Namespace")]') AS r(n)
        FOR XML PATH(N'Result'), ROOT(N'Results'), TYPE
    );
END;
GO

-- Bill-to IDs and optional commercial fields confirmed by the supplied real response.
CREATE OR ALTER PROCEDURE [ion].[ProcessAcknowledgeBillToPartyMaster]
    @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC [ion].[ExtractAcknowledgmentEntityIds] @Document = @Document, @Noun = N'BillToPartyMaster',
        @StepInput = @StepInput, @ResultRole = @ResultRole, @Results = @Results OUTPUT,
        @IssueCode = @IssueCode OUTPUT, @IssueDescription = @IssueDescription OUTPUT,
        @DefaultIdContainer = N'PartyIDs';
    IF @IssueCode IS NOT NULL OR @Document.value('(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="ResponseCriteria"]/*[local-name(.)="ResponseExpression"]/@actionCode)[1]', 'nvarchar(32)') = N'Rejected'
        RETURN;

    DECLARE @BillTo xml = @Document.query('/*/*[local-name(.)="DataArea"]/*[local-name(.)="BillToPartyMaster"]');
    IF @BillTo.value('count(/*)', 'int') <> 1
       OR @BillTo.value('count(/*/*[local-name(.)="PaymentMethodCode"])', 'int') > 1
       OR @BillTo.value('count(/*/*[local-name(.)="CurrencyCode"])', 'int') > 1
       OR @BillTo.value('count(/*/*[local-name(.)="Status"])', 'int') > 1
       OR @BillTo.value('count(/*/*[local-name(.)="Status"]/*[local-name(.)="EffectiveDateTime"])', 'int') > 1
    BEGIN
        SET @IssueCode = N'InvalidBillToDetails';
        SET @IssueDescription = N'Die zusätzlichen Rechnungsdaten sind nicht eindeutig.';
        RETURN;
    END;
    DECLARE @PaymentMethod nvarchar(max) = NULLIF(@BillTo.value('(/*/*[local-name(.)="PaymentMethodCode"]/text())[1]', 'nvarchar(max)'), N''),
            @Currency nvarchar(max) = NULLIF(@BillTo.value('(/*/*[local-name(.)="CurrencyCode"]/text())[1]', 'nvarchar(max)'), N''),
            @EffectiveDateTime nvarchar(max) = NULLIF(@BillTo.value('(/*/*[local-name(.)="Status"]/*[local-name(.)="EffectiveDateTime"]/text())[1]', 'nvarchar(max)'), N'');
    IF @PaymentMethod IS NULL AND @Currency IS NULL AND @EffectiveDateTime IS NULL RETURN;
    -- Preserve the external timestamp text and its zone, not an internal local date default.
    DECLARE @Details nvarchar(max) =
        (SELECT @PaymentMethod AS [paymentMethodCode], @Currency AS [currencyCode], @EffectiveDateTime AS [effectiveDateTime]
         FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER);
    DECLARE @DetailsNode xml = (SELECT @Details AS [@json] FOR XML PATH(N'Details'), TYPE);
    SET @Results.modify('insert sql:variable("@DetailsNode") as last into (/Results)[1]');
END;
GO

-- Contact-specific extension point; the supplied response confirms IDs/ID, not PartyIDs/ID.
CREATE OR ALTER PROCEDURE [ion].[ProcessAcknowledgeContactMaster]
    @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC [ion].[ExtractAcknowledgmentEntityIds] @Document = @Document, @Noun = N'ContactMaster',
        @StepInput = @StepInput, @ResultRole = @ResultRole, @Results = @Results OUTPUT,
        @IssueCode = @IssueCode OUTPUT, @IssueDescription = @IssueDescription OUTPUT,
        @DefaultIdContainer = N'IDs';
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ProcessAcknowledgeCustomerPartyMaster]
    @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC [ion].[ExtractAcknowledgmentEntityIds] @Document = @Document, @Noun = N'CustomerPartyMaster',
        @StepInput = @StepInput, @ResultRole = @ResultRole, @Results = @Results OUTPUT,
        @IssueCode = @IssueCode OUTPUT, @IssueDescription = @IssueDescription OUTPUT,
        @DefaultIdContainer = N'PartyIDs';
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ProcessAcknowledgePayFromPartyMaster]
    @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC [ion].[ExtractAcknowledgmentEntityIds] @Document = @Document, @Noun = N'PayFromPartyMaster',
        @StepInput = @StepInput, @ResultRole = @ResultRole, @Results = @Results OUTPUT,
        @IssueCode = @IssueCode OUTPUT, @IssueDescription = @IssueDescription OUTPUT,
        @DefaultIdContainer = N'PartyIDs';
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ProcessAcknowledgeShipToPartyMaster]
    @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    -- Confirmed by the supplied real ShipTo acknowledgment.
    EXEC [ion].[ExtractAcknowledgmentEntityIds] @Document = @Document, @Noun = N'ShipToPartyMaster',
        @StepInput = @StepInput, @ResultRole = @ResultRole, @Results = @Results OUTPUT,
        @IssueCode = @IssueCode OUTPUT, @IssueDescription = @IssueDescription OUTPUT,
        @DefaultIdContainer = N'PartyIDs';
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ProcessAcknowledgeSalesOrder]
    @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Results = CONVERT(xml, N'<Results/>'), @IssueCode = NULL, @IssueDescription = NULL;
    IF @Document.value('(/*/*[local-name(.)="DataArea"]/*[local-name(.)="Acknowledge"]/*[local-name(.)="ResponseCriteria"]/*[local-name(.)="ResponseExpression"]/@actionCode)[1]', 'nvarchar(32)') = N'Rejected'
        RETURN;

    -- This noun has its own nested contract; the generic direct-child container override does not apply.
    DECLARE @Order xml = @Document.query('/*/*[local-name(.)="DataArea"]/*[local-name(.)="SalesOrder"]');
    IF @Order.value('count(/*)', 'int') <> 1
       OR @Order.value('count(/*/*[local-name(.)="SalesOrderHeader"])', 'int') <> 1
       OR @Order.value('count(/*/*[local-name(.)="SalesOrderHeader"]/*[local-name(.)="DocumentID"])', 'int') <> 1
       OR @Order.value('count(/*/*[local-name(.)="SalesOrderHeader"]/*[local-name(.)="DocumentID"]/*[local-name(.)="ID"])', 'int') <> 1
       OR @Order.value('count(/*/*[local-name(.)="SalesOrderHeader"]/*[local-name(.)="AlternateDocumentID" and @schemeName="Customer"])', 'int') > 1
       OR @Order.value('count(/*/*[local-name(.)="SalesOrderHeader"]/*[local-name(.)="AlternateDocumentID" and @schemeName="Customer"]/*[local-name(.)="ID"])', 'int') > 1
    BEGIN
        SET @IssueCode = N'MissingSalesOrderNumber';
        SET @IssueDescription = N'Die LN-Auftragsnummer fehlt oder die Auftragskopfdaten sind nicht eindeutig.';
        RETURN;
    END;

    DECLARE @OrderId xml = @Order.query('/*/*[local-name(.)="SalesOrderHeader"]/*[local-name(.)="DocumentID"]/*[local-name(.)="ID"]');
    DECLARE @OrderNumber nvarchar(max) = @OrderId.value('(/*/text())[1]', 'nvarchar(max)'),
            @Company nvarchar(max) = NULLIF(@OrderId.value('(/*/@accountingEntity)[1]', 'nvarchar(max)'), N''),
            @LogicalId nvarchar(max) = NULLIF(@OrderId.value('(/*/@lid)[1]', 'nvarchar(max)'), N''),
            @Location nvarchar(max) = NULLIF(@OrderId.value('(/*/@location)[1]', 'nvarchar(max)'), N''),
            @CustomerReference nvarchar(max) = NULLIF(@Order.value('(/*/*[local-name(.)="SalesOrderHeader"]/*[local-name(.)="AlternateDocumentID" and @schemeName="Customer"]/*[local-name(.)="ID"]/text())[1]', 'nvarchar(max)'), N'');
    IF NULLIF(LTRIM(RTRIM(@OrderNumber)), N'') IS NULL OR LEN(@OrderNumber) > 250
    BEGIN
        SET @IssueCode = N'MissingSalesOrderNumber';
        SET @IssueDescription = N'Die LN-Auftragsnummer ist leer oder zu lang.';
        RETURN;
    END;

    IF EXISTS
       (SELECT 1 FROM @Order.nodes('/*/*[local-name(.)="SalesOrderLine"]') AS l(n)
        WHERE l.n.value('count(*[local-name(.)="LineNumber"])', 'int') <> 1
           OR l.n.value('count(*[local-name(.)="AlternateLineNumber"])', 'int') > 1
           OR NULLIF(LTRIM(RTRIM(l.n.value('(*[local-name(.)="LineNumber"]/text())[1]', 'nvarchar(max)'))), N'') IS NULL)
    BEGIN
        SET @IssueCode = N'InvalidSalesOrderLines';
        SET @IssueDescription = N'Die zurückgegebenen Auftragspositionen sind nicht eindeutig oder unvollständig.';
        RETURN;
    END;
    DECLARE @Lines nvarchar(max) =
    (
        SELECT l.n.value('(*[local-name(.)="LineNumber"]/text())[1]', 'nvarchar(max)') AS [lineNumber],
               NULLIF(l.n.value('(*[local-name(.)="AlternateLineNumber"]/text())[1]', 'nvarchar(max)'), N'') AS [alternateLineNumber]
        FROM @Order.nodes('/*/*[local-name(.)="SalesOrderLine"]') AS l(n)
        FOR JSON PATH, INCLUDE_NULL_VALUES
    );
    DECLARE @Details nvarchar(max) =
        (SELECT @Location AS [locationId], @CustomerReference AS [customerOrderReference], JSON_QUERY(@Lines) AS [lines]
         FOR JSON PATH, INCLUDE_NULL_VALUES, WITHOUT_ARRAY_WRAPPER);
    -- Order numbers remain text, including leading zeros. The alternate customer ID is not the LN number.
    SET @Results =
    (
        SELECT N'SalesOrderNumber' AS [Result/@role], @OrderNumber AS [Result/@entityId],
               @Company AS [Result/@accountingEntityId], @LogicalId AS [Result/@logicalId], @Details AS [Details/@json]
        FOR XML PATH(N'Results'), TYPE
    );
END;
GO

-- Explicit routing, never dynamic EXEC from an XML-derived procedure name.
CREATE OR ALTER PROCEDURE [ion].[DispatchAcknowledgment]
    @Noun nvarchar(128), @Document xml, @StepInput nvarchar(max), @ResultRole nvarchar(64),
    @Results xml OUTPUT, @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Results = NULL, @IssueCode = NULL, @IssueDescription = NULL;
    IF @Noun COLLATE Latin1_General_100_BIN2 = N'BillToPartyMaster'
        EXEC [ion].[ProcessAcknowledgeBillToPartyMaster] @Document, @StepInput, @ResultRole, @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    ELSE IF @Noun COLLATE Latin1_General_100_BIN2 = N'ContactMaster'
        EXEC [ion].[ProcessAcknowledgeContactMaster] @Document, @StepInput, @ResultRole, @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    ELSE IF @Noun COLLATE Latin1_General_100_BIN2 = N'CustomerPartyMaster'
        EXEC [ion].[ProcessAcknowledgeCustomerPartyMaster] @Document, @StepInput, @ResultRole, @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    ELSE IF @Noun COLLATE Latin1_General_100_BIN2 = N'PayFromPartyMaster'
        EXEC [ion].[ProcessAcknowledgePayFromPartyMaster] @Document, @StepInput, @ResultRole, @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    ELSE IF @Noun COLLATE Latin1_General_100_BIN2 = N'ShipToPartyMaster'
        EXEC [ion].[ProcessAcknowledgeShipToPartyMaster] @Document, @StepInput, @ResultRole, @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    ELSE IF @Noun COLLATE Latin1_General_100_BIN2 = N'SalesOrder'
        EXEC [ion].[ProcessAcknowledgeSalesOrder] @Document, @StepInput, @ResultRole, @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    ELSE
    BEGIN
        SET @IssueCode = N'UnsupportedResultHandler';
        SET @IssueDescription = N'Für diesen BOD-Typ ist kein Ergebnisprozessor registriert.';
    END;
END;
GO

-- Validate all normalized results before any insert, regardless of the producing handler.
CREATE OR ALTER PROCEDURE [ion].[SaveAcknowledgmentResults]
    @MessageId bigint, @StepId bigint, @Results xml, @RequireEntityResult bit,
    @IssueCode nvarchar(128) OUTPUT, @IssueDescription nvarchar(2048) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @IssueCode = NULL, @IssueDescription = NULL;
    DECLARE @Details nvarchar(max);
    DECLARE @Rows TABLE ([ResultRole] nvarchar(4000), [EntityId] nvarchar(4000), [AccountingEntityId] nvarchar(4000), [LogicalId] nvarchar(4000));
    IF @Results IS NOT NULL
        INSERT INTO @Rows
        SELECT r.n.value('(@role)[1]', 'nvarchar(4000)'), r.n.value('(@entityId)[1]', 'nvarchar(4000)'),
               r.n.value('(@accountingEntityId)[1]', 'nvarchar(4000)'), r.n.value('(@logicalId)[1]', 'nvarchar(4000)')
        FROM @Results.nodes('/Results/Result') AS r(n);

    IF @Results IS NULL OR @Results.value('count(/*)', 'int') <> 1 OR @Results.value('count(/Results)', 'int') <> 1
       OR @Results.exist('//*[namespace-uri(.)!=""]') = 1
       OR @Results.exist('/Results/*[local-name(.)!="Result" and local-name(.)!="Details"]') = 1
       OR @Results.value('count(/Results/Details)', 'int') > 1
       OR (@RequireEntityResult = 1 AND NOT EXISTS (SELECT 1 FROM @Rows))
       OR EXISTS (SELECT 1 FROM @Rows WHERE NULLIF(LTRIM(RTRIM([EntityId])), N'') IS NULL
                  OR NULLIF(LTRIM(RTRIM([ResultRole])), N'') IS NULL
                  OR LEN([ResultRole]) > 64 OR LEN([EntityId]) > 250 OR LEN([AccountingEntityId]) > 250 OR LEN([LogicalId]) > 250)
    BEGIN
        SET @IssueCode = N'MissingEntityResult';
        SET @IssueDescription = N'Die erforderlichen LN-Identifikatoren fehlen oder ihr Extraktionsvertrag ist noch nicht definiert.';
        RETURN;
    END;

    IF @Results.exist('/Results/Details') = 1
    BEGIN
        SET @Details = @Results.value('(/Results/Details/@json)[1]', 'nvarchar(max)');
        IF ISJSON(@Details) <> 1 OR @Details IS NULL
        BEGIN
            SET @IssueCode = N'InvalidAcknowledgmentDetails';
            SET @IssueDescription = N'Der Ergebnisprozessor hat ungültige Zusatzdaten zurückgegeben.';
            RETURN;
        END;
    END;

    INSERT INTO [ion].[StepResult] ([WorkflowStepId], [SourceMessageId], [ResultNumber], [ResultRole], [EntityId], [AccountingEntityId], [LogicalId])
    SELECT @StepId, @MessageId, CONVERT(int, ROW_NUMBER() OVER (ORDER BY [ResultRole], [EntityId], [AccountingEntityId], [LogicalId])),
           CONVERT(nvarchar(64), [ResultRole]), CONVERT(nvarchar(250), [EntityId]),
           NULLIF(CONVERT(nvarchar(250), [AccountingEntityId]), N''), NULLIF(CONVERT(nvarchar(250), [LogicalId]), N'') FROM @Rows;
    IF @Details IS NOT NULL
        INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [WorkflowStepId], [MessageId], [EventType], [Details], [Description])
        SELECT [WorkflowId], @StepId, @MessageId, N'AcknowledgmentDetails', @Details, N'Zusätzliche LN-Antwortdaten wurden gespeichert.'
        FROM [ion].[WorkflowStep] WHERE [Id] = @StepId;
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ApplyAcknowledgmentToWorkflow]
    @MessageId bigint
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT = 0
        THROW 52404, N'Der Schrittabschluss benötigt eine aktive Transaktion.', 1;
    DECLARE @WorkflowId bigint, @StepId bigint, @Action nvarchar(32), @MessageStatus nvarchar(16);
    SELECT @WorkflowId = [WorkflowId], @StepId = [WorkflowStepId], @Action = [ResponseActionCode], @MessageStatus = [ProcessingStatus]
    FROM [ion].[Message] WHERE [Id] = @MessageId AND [Direction] = N'Inbound';

    -- This helper is called only after matching and result validation, with workflow locks already held.
    IF @StepId IS NULL OR @MessageStatus NOT IN (N'Pending', N'Failed', N'Unmatched')
       OR @MessageStatus IS NULL OR @Action IS NULL OR @Action NOT IN (N'Accepted', N'Modified', N'Rejected')
        THROW 52405, N'Die Bestätigung wurde nicht für einen Schrittabschluss vorbereitet.', 1;
    DECLARE @StepStatus nvarchar(24), @RequireResult bit;
    SELECT @StepStatus = [Status], @RequireResult = [RequireEntityResult] FROM [ion].[WorkflowStep] WHERE [Id] = @StepId;
    IF @StepStatus <> N'WaitingForResponse'
       OR (@Action IN (N'Accepted', N'Modified') AND @RequireResult = 1
           AND NOT EXISTS (SELECT 1 FROM [ion].[StepResult] WHERE [SourceMessageId] = @MessageId AND [WorkflowStepId] = @StepId))
        THROW 52406, N'Der Schritt ist nicht bereit für den Abschluss.', 1;

    DECLARE @NowLocal datetime2(7) = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time');
    EXEC [ion].[SetInboxProcessingResult] @MessageId = @MessageId, @Status = N'Applied';
    IF @Action = N'Rejected'
    BEGIN
        UPDATE [ion].[WorkflowStep] SET [Status] = N'Rejected', [ResponseDueAtLocal] = NULL,
            [LastErrorCode] = N'LnRejected', [LastError] = N'LN hat den BOD abgelehnt. Einzelheiten stehen im archivierten XML.' WHERE [Id] = @StepId;
        UPDATE [ion].[Workflow] SET [Status] = N'Rejected', [LastErrorCode] = N'LnRejected',
            [LastError] = N'LN hat einen Schritt abgelehnt. Es wurde kein weiterer BOD veröffentlicht.' WHERE [Id] = @WorkflowId;
        INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [WorkflowStepId], [MessageId], [EventType], [PreviousStatus], [NewStatus], [Description])
        VALUES (@WorkflowId, @StepId, @MessageId, N'StepRejected', @StepStatus, N'Rejected', N'LN hat den Schritt abgelehnt.');
        RETURN;
    END;

    UPDATE [ion].[WorkflowStep] SET [Status] = N'Completed', [CompletedAtLocal] = @NowLocal, [ResponseDueAtLocal] = NULL,
        [LastErrorCode] = NULL, [LastError] = NULL WHERE [Id] = @StepId;
    INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [WorkflowStepId], [MessageId], [EventType], [PreviousStatus], [NewStatus], [Description])
    VALUES (@WorkflowId, @StepId, @MessageId, N'StepCompleted', @StepStatus, N'Completed', N'LN hat den Schritt bestätigt.');

    IF NOT EXISTS (SELECT 1 FROM [ion].[WorkflowStep] WHERE [WorkflowId] = @WorkflowId AND [Status] <> N'Completed')
    BEGIN
        UPDATE [ion].[Workflow] SET [Status] = N'Completed', [CompletedAtLocal] = @NowLocal,
            [LastErrorCode] = NULL, [LastError] = NULL WHERE [Id] = @WorkflowId;
        INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [MessageId], [EventType], [PreviousStatus], [NewStatus], [Description])
        VALUES (@WorkflowId, @MessageId, N'WorkflowCompleted', N'Running', N'Completed', N'Alle Schritte wurden bestätigt.');
    END;
    ELSE
    BEGIN
        DECLARE @NextStepId bigint;
        SELECT TOP (1) @NextStepId = [Id] FROM [ion].[WorkflowStep]
        WHERE [WorkflowId] = @WorkflowId AND [Status] = N'Pending' ORDER BY [StepNumber];
        IF @NextStepId IS NOT NULL
            INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [WorkflowStepId], [EventType], [Description])
            -- Source message belongs to the completed step, not the next one.
            VALUES (@WorkflowId, @NextStepId, N'NextStepReady', N'Der nächste Schritt ist für die Ausführung mit den bestätigten LN-Referenzen bereit.');
    END;
END;
GO

-- Coordinator: read, match, dispatch, save, apply. Business XML paths belong to individual handlers.
-- The caller owns the transaction, including RECEIVE and the work item update.
CREATE OR ALTER PROCEDURE [ion].[ProcessInboxMessage]
    @MessageId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SET ANSI_PADDING ON;
    SET ANSI_WARNINGS ON;
    SET ARITHABORT ON;
    SET CONCAT_NULL_YIELDS_NULL ON;
    SET NUMERIC_ROUNDABORT OFF;
    IF @@TRANCOUNT = 0
        THROW 52400, N'Die Nachrichtenverarbeitung benötigt eine aktive Transaktion.', 1;

    DECLARE @Payload varbinary(max), @TenantId nvarchar(250), @MessageStatus nvarchar(16);
    SELECT @Payload = [Payload], @TenantId = [TenantId], @MessageStatus = [ProcessingStatus]
    FROM [ion].[Message] WITH (UPDLOCK, HOLDLOCK)
    WHERE [Id] = @MessageId AND [Direction] = N'Inbound';
    IF @MessageStatus IS NULL
        THROW 52401, N'Die eingehende Nachricht wurde nicht gefunden.', 1;
    IF @MessageStatus NOT IN (N'Pending', N'Failed', N'Unmatched') RETURN;

    -- 1. Archive available connector headers and read the common response envelope.
    EXEC [ion].[CaptureInboxMessageHeaders] @MessageId = @MessageId;
    DECLARE @Document xml = TRY_CONVERT(xml, @Payload), @Envelope xml, @Classification nvarchar(16),
            @IssueCode nvarchar(128), @IssueDescription nvarchar(2048);
    EXEC [ion].[ReadAcknowledgmentEnvelope] @Document, @TenantId, @Envelope OUTPUT,
        @Classification OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    IF @IssueCode IS NOT NULL
    BEGIN
        EXEC [ion].[SetInboxProcessingResult] @MessageId, @Classification, @IssueCode, @IssueDescription;
        RETURN;
    END;

    -- 2. Correlate, lock the workflow and reject duplicates, stale attempts or unexpected senders.
    DECLARE @StepId bigint;
    EXEC [ion].[MatchAcknowledgmentToStep] @MessageId, @Envelope, @StepId OUTPUT,
        @Classification OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
    IF @StepId IS NULL
    BEGIN
        EXEC [ion].[SetInboxProcessingResult] @MessageId, @Classification, @IssueCode, @IssueDescription;
        RETURN;
    END;

    -- 3. Route each supported noun to its own handler, including rejections.
    DECLARE @Noun nvarchar(128) = @Envelope.value('(/Acknowledgment/@noun)[1]', 'nvarchar(128)'),
            @Action nvarchar(32) = @Envelope.value('(/Acknowledgment/@actionCode)[1]', 'nvarchar(32)'),
            @WorkflowId bigint, @StepCode nvarchar(64), @StepInput nvarchar(max),
            @AcceptModified bit, @RequireResult bit, @Results xml;
    SELECT @WorkflowId = [WorkflowId], @StepCode = [StepCode], @StepInput = [InputData],
           @AcceptModified = [AcceptModified], @RequireResult = [RequireEntityResult]
    FROM [ion].[WorkflowStep] WHERE [Id] = @StepId;

    IF @Action = N'Modified' AND @AcceptModified = 0
    BEGIN
        SET @IssueCode = N'ModifiedRequiresReview';
        SET @IssueDescription = N'Der Schritt erlaubt noch keine Bestätigung mit Modified.';
    END;
    ELSE
    BEGIN
        EXEC [ion].[DispatchAcknowledgment] @Noun, @Document, @StepInput, @StepCode,
            @Results OUTPUT, @IssueCode OUTPUT, @IssueDescription OUTPUT;
        -- 4. Persist normalized results only after validating the complete set.
        IF @IssueCode IS NULL AND @Action IN (N'Accepted', N'Modified')
            EXEC [ion].[SaveAcknowledgmentResults] @MessageId, @StepId, @Results, @RequireResult,
                @IssueCode OUTPUT, @IssueDescription OUTPUT;
    END;
    IF @IssueCode IS NOT NULL
    BEGIN
        EXEC [ion].[SetInboxProcessingResult] @MessageId, N'Failed', @IssueCode, @IssueDescription;
        INSERT INTO [ion].[WorkflowEvent] ([WorkflowId], [WorkflowStepId], [MessageId], [EventType], [ErrorCode], [Description])
        VALUES (@WorkflowId, @StepId, @MessageId, N'ResponseNeedsContract', @IssueCode, @IssueDescription);
        RETURN;
    END;

    -- 5. Apply the business response and expose the next pending step, without publishing a BOD yet.
    EXEC [ion].[ApplyAcknowledgmentToWorkflow] @MessageId = @MessageId;
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ProcessWorkQueue]
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT <> 0
        THROW 52402, N'Der Warteschlangenleser darf nicht innerhalb einer bestehenden Transaktion gestartet werden.', 1;
    SET XACT_ABORT ON;
    SET ANSI_PADDING ON;
    SET ANSI_WARNINGS ON;
    SET ARITHABORT ON;
    SET CONCAT_NULL_YIELDS_NULL ON;
    SET NUMERIC_ROUNDABORT OFF;

    DECLARE @LockResult int;
    EXEC @LockResult = sys.sp_getapplock @Resource = N'EBAY.ION.WorkQueue.Reader', @LockMode = N'Exclusive',
        @LockOwner = N'Session', @LockTimeout = 0;
    IF @LockResult < 0 RETURN;

    BEGIN TRY
        WHILE 1 = 1
        BEGIN
            DECLARE @Handle uniqueidentifier = NULL, @Type nvarchar(256) = NULL, @Body varbinary(max) = NULL;
            DECLARE @Envelope xml = NULL;
            BEGIN TRY
                BEGIN TRANSACTION;
                WAITFOR
                (
                    RECEIVE TOP (1) @Handle = [conversation_handle], @Type = [message_type_name], @Body = [message_body]
                    FROM [ion].[WorkQueue]
                ), TIMEOUT 1000;
                IF @Handle IS NULL
                BEGIN
                    COMMIT TRANSACTION;
                    BREAK;
                END;

                IF @Type = N'EBAY.ION.WorkItem'
                BEGIN
                    SET @Envelope = TRY_CONVERT(xml, @Body);
                    IF @Envelope IS NULL OR @Envelope.value('count(/*)', 'int') <> 1
                       OR @Envelope.exist('/IonWorkItems/Item') = 0
                        THROW 52410, N'Der interne Arbeitsauftrag ist ungültig.', 1;

                    IF EXISTS
                    (
                        SELECT 1 FROM @Envelope.nodes('/IonWorkItems/Item') AS w(n)
                        WHERE TRY_CONVERT(bigint, w.n.value('(@id)[1]', 'nvarchar(64)')) IS NULL
                    ) THROW 52411, N'Der interne Arbeitsauftrag enthält eine ungültige ID.', 1;

                    DECLARE @WorkId bigint, @InboundMessageId bigint, @WorkStatus nvarchar(16), @WorkType nvarchar(24),
                            @Attempts int, @MaxAttempts int;
                    DECLARE WorkItems CURSOR LOCAL FAST_FORWARD FOR
                        SELECT DISTINCT CONVERT(bigint, w.n.value('(@id)[1]', 'nvarchar(64)'))
                        FROM @Envelope.nodes('/IonWorkItems/Item') AS w(n);
                    OPEN WorkItems;
                    FETCH NEXT FROM WorkItems INTO @WorkId;
                    WHILE @@FETCH_STATUS = 0
                    BEGIN
                        SET @WorkStatus = NULL;
                        SELECT @InboundMessageId = [MessageId], @WorkStatus = [Status], @WorkType = [WorkType],
                               @Attempts = [AttemptCount], @MaxAttempts = [MaxAttemptCount]
                        FROM [ion].[BrokerWorkItem] WITH (UPDLOCK, HOLDLOCK) WHERE [Id] = @WorkId;
                        IF @WorkStatus IS NULL OR @WorkType <> N'InboxReceived'
                            THROW 52412, N'Der interne Arbeitsauftrag ist unbekannt oder gehört nicht zur Inbox-Verarbeitung.', 1;
                        IF @WorkStatus IN (N'Pending', N'Failed')
                        BEGIN
                            IF @Attempts >= @MaxAttempts
                                UPDATE [ion].[BrokerWorkItem] SET [Status] = N'Quarantined',
                                    [LastErrorCode] = N'AttemptLimit', [LastError] = N'Die maximale Anzahl technischer Versuche wurde erreicht.' WHERE [Id] = @WorkId;
                            ELSE
                            BEGIN
                                UPDATE [ion].[BrokerWorkItem] SET [Status] = N'Processing', [AttemptCount] = [AttemptCount] + 1,
                                    [LastAttemptAtLocal] = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time') WHERE [Id] = @WorkId;
                                EXEC [ion].[ProcessInboxMessage] @MessageId = @InboundMessageId;
                                UPDATE [ion].[BrokerWorkItem] SET [Status] = N'Completed',
                                    [CompletedAtLocal] = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time'),
                                    [LastErrorCode] = NULL, [LastError] = NULL WHERE [Id] = @WorkId;
                            END;
                        END;
                        FETCH NEXT FROM WorkItems INTO @WorkId;
                    END;
                    CLOSE WorkItems;
                    DEALLOCATE WorkItems;
                    END CONVERSATION @Handle;
                END;
                ELSE
                BEGIN
                    IF @Type <> N'http://schemas.microsoft.com/SQL/ServiceBroker/EndDialog'
                        INSERT INTO [ion].[BrokerFailure] ([QueueName], [ConversationHandle], [MessageTypeName], [MessageBody], [ErrorDescription])
                        VALUES (N'ion.WorkQueue', @Handle, @Type, @Body, N'Broker-Systemereignis oder noch nicht unterstützter Nachrichtentyp.');
                    END CONVERSATION @Handle;
                END;
                COMMIT TRANSACTION;
            END TRY
            BEGIN CATCH
                DECLARE @ErrorNumber int = ERROR_NUMBER(), @ErrorText nvarchar(2048) = LEFT(ERROR_MESSAGE(), 2048);
                IF CURSOR_STATUS(N'local', N'WorkItems') >= 0 CLOSE WorkItems;
                IF CURSOR_STATUS(N'local', N'WorkItems') > -3 DEALLOCATE WorkItems;
                IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;

                -- Persist retry counts after rollback, otherwise they disappear with the failed attempt.
                BEGIN TRANSACTION;
                INSERT INTO [ion].[BrokerFailure] ([QueueName], [ConversationHandle], [MessageTypeName], [MessageBody], [ErrorNumber], [ErrorDescription])
                VALUES (N'ion.WorkQueue', @Handle, @Type, @Body, @ErrorNumber, @ErrorText);
                IF @Handle IS NULL THROW;

                SET @Envelope = TRY_CONVERT(xml, @Body);
                UPDATE wi SET [AttemptCount] = CASE WHEN [AttemptCount] < [MaxAttemptCount] THEN [AttemptCount] + 1 ELSE [AttemptCount] END,
                    [Status] = N'Failed', [LastErrorCode] = CONVERT(nvarchar(128), @ErrorNumber), [LastError] = @ErrorText,
                    [LastAttemptAtLocal] = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time')
                FROM [ion].[BrokerWorkItem] AS wi
                WHERE wi.[Status] IN (N'Pending', N'Failed', N'Processing') AND wi.[Id] IN
                    (SELECT TRY_CONVERT(bigint, w.n.value('(@id)[1]', 'nvarchar(64)')) FROM @Envelope.nodes('/IonWorkItems/Item') AS w(n));

                -- At most three failed RECEIVE attempts: quarantine before Broker's five-rollback limit.
                IF NOT EXISTS
                (
                    SELECT 1 FROM [ion].[BrokerWorkItem] AS wi
                    WHERE wi.[Status] = N'Failed' AND wi.[AttemptCount] < wi.[MaxAttemptCount] AND wi.[AttemptCount] < 3
                      AND wi.[Id] IN (SELECT TRY_CONVERT(bigint, w.n.value('(@id)[1]', 'nvarchar(64)')) FROM @Envelope.nodes('/IonWorkItems/Item') AS w(n))
                )
                BEGIN
                    DECLARE @DiscardHandle uniqueidentifier = NULL;
                    RECEIVE TOP (1) @DiscardHandle = [conversation_handle] FROM [ion].[WorkQueue] WHERE conversation_handle = @Handle;
                    IF @DiscardHandle IS NOT NULL END CONVERSATION @DiscardHandle;
                    UPDATE wi SET [Status] = N'Quarantined' FROM [ion].[BrokerWorkItem] AS wi
                    WHERE wi.[Status] = N'Failed' AND wi.[Id] IN
                        (SELECT TRY_CONVERT(bigint, w.n.value('(@id)[1]', 'nvarchar(64)')) FROM @Envelope.nodes('/IonWorkItems/Item') AS w(n));
                END;
                COMMIT TRANSACTION;
            END CATCH;
        END;
        EXEC sys.sp_releaseapplock @Resource = N'EBAY.ION.WorkQueue.Reader', @LockOwner = N'Session';
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        EXEC sys.sp_releaseapplock @Resource = N'EBAY.ION.WorkQueue.Reader', @LockOwner = N'Session';
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE [ion].[ProcessControlQueue]
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT <> 0
        THROW 52403, N'Der Steuerungsleser darf nicht innerhalb einer bestehenden Transaktion gestartet werden.', 1;
    SET XACT_ABORT ON;
    WHILE 1 = 1
    BEGIN
        DECLARE @Handle uniqueidentifier = NULL, @Type nvarchar(256), @Body varbinary(max);
        BEGIN TRY
            BEGIN TRANSACTION;
            WAITFOR
            (
                RECEIVE TOP (1) @Handle = [conversation_handle], @Type = [message_type_name], @Body = [message_body]
                FROM [ion].[ControlQueue]
            ), TIMEOUT 1000;
            IF @Handle IS NULL
            BEGIN
                COMMIT TRANSACTION;
                BREAK;
            END;
            IF @Type <> N'http://schemas.microsoft.com/SQL/ServiceBroker/EndDialog'
                INSERT INTO [ion].[BrokerFailure] ([QueueName], [ConversationHandle], [MessageTypeName], [MessageBody], [ErrorDescription])
                VALUES (N'ion.ControlQueue', @Handle, @Type, @Body, N'Broker-Fehler oder noch nicht unterstütztes Steuerereignis.');
            END CONVERSATION @Handle;
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH;
    END;
END;
GO

-- Reviewable diagnostics: technical completion is distinct from an applied business response.
CREATE OR ALTER VIEW [ion].[InboxProcessingStatus]
AS
    SELECT m.[Id] AS [MessageId], m.[ConnectorEntryId], m.[TenantId], m.[BodNoun], m.[OriginalBodId],
           m.[ResponseActionCode], m.[ProcessingStatus], m.[WorkflowId], m.[WorkflowStepId],
           m.[LastErrorCode], m.[LastError], m.[CreatedAtLocal], m.[ProcessedAtLocal],
           wi.[Id] AS [WorkItemId], wi.[Status] AS [WorkItemStatus], wi.[AttemptCount]
    FROM [ion].[Message] AS m
    LEFT JOIN [ion].[BrokerWorkItem] AS wi ON wi.[MessageId] = m.[Id] AND wi.[WorkType] = N'InboxReceived'
    WHERE m.[Direction] = N'Inbound';
GO
