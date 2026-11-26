USE [EBAY];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

-- Run manually after 029. Default mode previews recoverable values only.
-- Set @ApplyChanges to 1 only after reviewing the preview.
-- Supports both getOrders pages and individual getOrder payloads.
-- Never overwrites a known identifier or changes shipping/customer values.
IF @@TRANCOUNT <> 0
    THROW 53300, N'Die Wiederherstellung darf nicht in einer bestehenden Transaktion gestartet werden.', 1;

DECLARE @ApplyChanges bit = 0;
DECLARE @NowLocal datetime2(7) = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time');

DECLARE @Candidates TABLE
(
    [EbayOrderInternalId] bigint PRIMARY KEY,
    [EbayOrderId] nvarchar(64) NOT NULL,
    [SourceBatchId] bigint NOT NULL,
    [BuyerTaxpayerId] nvarchar(256) NOT NULL,
    [BuyerTaxIdentifierType] nvarchar(64) NULL,
    [BuyerTaxIssuingCountry] char(2) NULL
);

WITH Payloads AS
(
    SELECT b.[Id], b.[ImportedAtLocal],
        CASE WHEN ISJSON(b.[SourceContent]) = 1 THEN b.[SourceContent] ELSE N'{}' END AS [JsonContent]
    FROM [ebay].[OrderImportBatch] AS b
    WHERE b.[SourceContent] IS NOT NULL AND b.[SourceContentRetentionUntilLocal] > @NowLocal
), Extracted AS
(
    SELECT b.[Id] AS [SourceBatchId], b.[ImportedAtLocal], j.[EbayOrderId],
        NULLIF(LTRIM(RTRIM(j.[BuyerTaxpayerId])), N'') AS [BuyerTaxpayerId],
        NULLIF(LTRIM(RTRIM(j.[BuyerTaxIdentifierType])), N'') AS [BuyerTaxIdentifierType],
        NULLIF(LTRIM(RTRIM(j.[BuyerTaxIssuingCountry])), N'') AS [BuyerTaxIssuingCountry],
        CONVERT(datetime2(7), TRY_CONVERT(datetimeoffset(7), j.[LastModifiedDate])
            AT TIME ZONE N'W. Europe Standard Time') AS [LastModifiedDateLocal]
    FROM Payloads AS b
    CROSS APPLY OPENJSON
    (
        CASE WHEN JSON_QUERY(b.[JsonContent], '$.orders') IS NOT NULL
             THEN JSON_QUERY(b.[JsonContent], '$.orders')
             ELSE N'[' + b.[JsonContent] + N']' END
    ) WITH
    (
        [EbayOrderId] nvarchar(64) '$.orderId',
        [BuyerTaxpayerId] nvarchar(max) '$.buyer.taxIdentifier.taxpayerId',
        [BuyerTaxIdentifierType] nvarchar(max) '$.buyer.taxIdentifier.taxIdentifierType',
        [BuyerTaxIssuingCountry] nvarchar(max) '$.buyer.taxIdentifier.issuingCountry',
        [LastModifiedDate] nvarchar(64) '$.lastModifiedDate'
    ) AS j
), Ranked AS
(
    SELECT o.[Id] AS [EbayOrderInternalId], e.*,
        ROW_NUMBER() OVER
        (
            PARTITION BY o.[Id]
            ORDER BY e.[LastModifiedDateLocal] DESC, e.[ImportedAtLocal] DESC, e.[SourceBatchId] DESC
        ) AS [CandidateRank]
    FROM Extracted AS e
    INNER JOIN [ebay].[EbayOrder] AS o ON o.[EbayOrderId] = e.[EbayOrderId]
    WHERE o.[BuyerTaxpayerId] IS NULL
      AND e.[BuyerTaxpayerId] IS NOT NULL
      AND e.[BuyerTaxpayerId] NOT IN (N'-- Not given --', N'-- Not Specified --')
      AND DATALENGTH(e.[BuyerTaxpayerId]) <= 512
      AND (e.[BuyerTaxIdentifierType] IS NULL OR DATALENGTH(e.[BuyerTaxIdentifierType]) <= 128)
      AND (e.[BuyerTaxIssuingCountry] IS NULL OR LEN(e.[BuyerTaxIssuingCountry]) = 2)
      AND e.[LastModifiedDateLocal] <= o.[LastModifiedDateLocal]
)
INSERT INTO @Candidates
SELECT [EbayOrderInternalId], [EbayOrderId], [SourceBatchId],
    [BuyerTaxpayerId], [BuyerTaxIdentifierType], [BuyerTaxIssuingCountry]
FROM Ranked WHERE [CandidateRank] = 1;

SELECT COUNT(*) AS [RecoverableOrderCount] FROM @Candidates;
SELECT * FROM @Candidates ORDER BY [EbayOrderId];

IF @ApplyChanges = 1
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;

        MERGE [ebay].[EbayOrder] WITH (HOLDLOCK) AS target
        USING @Candidates AS source ON source.[EbayOrderInternalId] = target.[Id]
        WHEN MATCHED AND target.[BuyerTaxpayerId] IS NULL THEN
            UPDATE SET [BuyerTaxpayerId] = source.[BuyerTaxpayerId],
                [BuyerTaxIdentifierType] = source.[BuyerTaxIdentifierType],
                [BuyerTaxIssuingCountry] = source.[BuyerTaxIssuingCountry];

        DECLARE @RecoveredCount int = @@ROWCOUNT;
        COMMIT TRANSACTION;
        SELECT @RecoveredCount AS [RecoveredOrderCount];
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
