USE [EBAY];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

-- Run manually after 029. All synthetic rows are rolled back.
-- The fixture uses complete shipping fields and preserves anonymized placeholders.
IF @@TRANCOUNT <> 0
    THROW 53200, N'Die Prüfungen dürfen nicht in einer bestehenden Transaktion gestartet werden.', 1;

DECLARE @Orders [ebay].[OrderImportWithTaxIdentifierTableType];
DECLARE @Shipping [ebay].[OrderShippingAddressImportTableType];
DECLARE @Lines [ebay].[OrderLineItemImportTableType];
DECLARE @Aspects [ebay].[OrderLineItemVariationAspectImportTableType];
DECLARE @Promotions [ebay].[OrderLineItemPromotionImportTableType];
DECLARE @Taxes [ebay].[OrderLineItemTaxImportTableType];
DECLARE @Refunds [ebay].[OrderRefundImportTableType];
DECLARE @OrderId nvarchar(64) = N'tax-test-' + CONVERT(nvarchar(36), NEWID()),
        @NowLocal datetime2(7) = CONVERT(datetime2(7), SYSDATETIMEOFFSET() AT TIME ZONE N'W. Europe Standard Time'),
        @BatchId bigint, @Case int = 1;

INSERT INTO @Orders
    ([OrderRowNumber], [EbayOrderId], [SellerId], [BuyerUsername], [CreationDateLocal],
     [LastModifiedDateLocal], [OrderFulfillmentStatus], [OrderPaymentStatus], [CancelState], [TotalAmount], [TotalCurrency])
VALUES
    (1, @OrderId, N'handwerker3000_de', N'tax-test-buyer', @NowLocal,
     @NowLocal, N'NOT_STARTED', N'PAID', N'NONE_REQUESTED', 12.50, 'EUR');

INSERT INTO @Shipping ([OrderRowNumber], [FullName], [AddressLine1], [City], [PostalCode], [CountryCode])
VALUES (1, N'-- Not given --', N'-- Not Specified --', N'-- Not given --', N'-- Not given --', 'DE');

INSERT INTO @Lines
    ([LineItemRowNumber], [OrderRowNumber], [EbayLineItemId], [Sku], [Title], [Quantity],
     [ListingMarketplaceId], [PurchaseMarketplaceId], [LineItemFulfillmentStatus], [TotalAmount], [TotalCurrency])
VALUES (1, 1, N'tax-test-line', N'tax-test.St', N'Synthetischer Steueridentifikationstest', 1,
        N'EBAY_DE', N'EBAY_DE', N'NOT_STARTED', 12.50, 'EUR');

DECLARE @Cases TABLE
(
    [Number] int PRIMARY KEY, [ModifiedMinutes] int,
    [IncomingId] nvarchar(256) NULL, [IncomingType] nvarchar(64) NULL, [IncomingCountry] char(2) NULL,
    [ExpectedId] nvarchar(256) NULL, [ExpectedType] nvarchar(64) NULL, [ExpectedCountry] char(2) NULL
);
INSERT INTO @Cases VALUES
    (1, 0, NULL, NULL, NULL, NULL, NULL, NULL),
    (2, 1, N'00123AB', N'VATIN', 'DE', N'00123AB', N'VATIN', 'DE'),
    (3, 1, N'00123AB', N'VATIN', 'DE', N'00123AB', N'VATIN', 'DE'),
    (4, 2, NULL, NULL, NULL, N'00123AB', N'VATIN', 'DE'),
    (5, 3, N'00123AB', NULL, NULL, N'00123AB', N'VATIN', 'DE'),
    (6, 4, N'00999CD', NULL, NULL, N'00999CD', NULL, NULL),
    (7, 2, N'OLD-ID', N'OLD_TYPE', 'ES', N'00999CD', NULL, NULL),
    (8, 5, NULL, N'DNI', 'ES', N'00999CD', NULL, NULL),
    (9, 6, N'00999CD', N'FUTURE_TAX_TYPE', 'IT', N'00999CD', N'FUTURE_TAX_TYPE', 'IT');

BEGIN TRY
    BEGIN TRANSACTION;

    WHILE @Case <= 9
    BEGIN
        UPDATE o SET
            [LastModifiedDateLocal] = DATEADD(minute, c.[ModifiedMinutes], @NowLocal),
            [BuyerTaxpayerId] = c.[IncomingId], [BuyerTaxIdentifierType] = c.[IncomingType],
            [BuyerTaxIssuingCountry] = c.[IncomingCountry]
        FROM @Orders AS o CROSS JOIN @Cases AS c WHERE c.[Number] = @Case;

        EXEC [ebay].[ImportOrdersWithTaxIdentifier]
            @Source = N'Polling', @SourceReference = N'synthetic-tax-test',
            @SourceContent = N'{"testOnly":true}', @SourceContentSha256 = '0000000000000000000000000000000000000000000000000000000000000000',
            @StartedAtLocal = @NowLocal, @CompletedAtLocal = @NowLocal, @ImportedAtLocal = @NowLocal,
            @Orders = @Orders, @ShippingAddresses = @Shipping, @LineItems = @Lines,
            @VariationAspects = @Aspects, @Promotions = @Promotions, @Taxes = @Taxes, @Refunds = @Refunds,
            @ImportBatchId = @BatchId OUTPUT;

        IF (SELECT COUNT(*) FROM [ebay].[EbayOrder] WHERE [EbayOrderId] = @OrderId) <> 1
            THROW 53201, N'Prüfung fehlgeschlagen: Die Bestellung fehlt oder wurde dupliziert.', 1;

        IF EXISTS
        (
            SELECT [BuyerTaxpayerId], [BuyerTaxIdentifierType], [BuyerTaxIssuingCountry]
            FROM [ebay].[EbayOrder] WHERE [EbayOrderId] = @OrderId
            EXCEPT
            SELECT [ExpectedId], [ExpectedType], [ExpectedCountry] FROM @Cases WHERE [Number] = @Case
        )
            THROW 53202, N'Prüfung fehlgeschlagen: Steuerdaten, Idempotenz oder Schutz vor veralteten Antworten sind ungültig.', 1;

        IF NOT EXISTS
        (
            SELECT 1 FROM [ebay].[EbayOrderShippingAddress] AS s
            INNER JOIN [ebay].[EbayOrder] AS o ON o.[Id] = s.[EbayOrderId]
            WHERE o.[EbayOrderId] = @OrderId AND s.[FullName] = N'-- Not given --'
              AND s.[AddressLine1] = N'-- Not Specified --'
        )
            THROW 53203, N'Prüfung fehlgeschlagen: Anonymisierte Versandwerte wurden verändert.', 1;

        SET @Case += 1;
    END;

    IF @@TRANCOUNT <> 1
        THROW 53204, N'Prüfung fehlgeschlagen: Der Import hat die äußere Transaktion verändert.', 1;

    ROLLBACK TRANSACTION;
    SELECT N'Alle neun Prüfungen bestanden; synthetische Zeilen wurden zurückgerollt.' AS [Result];
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
