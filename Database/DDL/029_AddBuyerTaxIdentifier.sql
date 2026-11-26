USE [EBAY];
GO

SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

-- Apply manually before deploying the updated OrdersService.
-- Preserve the existing import procedure, TVPs, address defaults and ION functions.
-- No existing customer or shipping values are rewritten by this migration.
IF @@TRANCOUNT <> 0
    THROW 53100, N'Die Migration darf nicht in einer bestehenden Transaktion gestartet werden.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'ebay.EbayOrder', N'U') IS NULL
       OR OBJECT_ID(N'ebay.ImportOrders', N'P') IS NULL
       OR TYPE_ID(N'ebay.OrderImportTableType') IS NULL
        THROW 53101, N'Die vorhandene Bestellimport-Struktur fehlt oder ist nicht sichtbar.', 1;

    IF COL_LENGTH(N'ebay.EbayOrder', N'BuyerTaxpayerId') IS NULL
        ALTER TABLE [ebay].[EbayOrder] ADD [BuyerTaxpayerId] nvarchar(256) NULL;
    IF COL_LENGTH(N'ebay.EbayOrder', N'BuyerTaxIdentifierType') IS NULL
        ALTER TABLE [ebay].[EbayOrder] ADD [BuyerTaxIdentifierType] nvarchar(64) NULL;
    IF COL_LENGTH(N'ebay.EbayOrder', N'BuyerTaxIssuingCountry') IS NULL
        ALTER TABLE [ebay].[EbayOrder] ADD [BuyerTaxIssuingCountry] char(2) NULL;

    IF EXISTS
    (
        SELECT 1
        FROM (VALUES (N'BuyerTaxpayerId', N'nvarchar', 512),
                     (N'BuyerTaxIdentifierType', N'nvarchar', 128),
                     (N'BuyerTaxIssuingCountry', N'char', 2)) AS expected([Name], [TypeName], [MaxLengthBytes])
        LEFT JOIN sys.columns AS c
            ON c.[object_id] = OBJECT_ID(N'ebay.EbayOrder') AND c.[name] = expected.[Name]
        WHERE c.[column_id] IS NULL OR TYPE_NAME(c.[user_type_id]) <> expected.[TypeName]
           OR c.[max_length] <> expected.[MaxLengthBytes] OR c.[is_nullable] <> 1
    )
        THROW 53102, N'Die vorhandenen Steueridentifikationsspalten haben eine unerwartete Definition.', 1;

    IF TYPE_ID(N'ebay.OrderImportWithTaxIdentifierTableType') IS NULL
        EXEC(N'CREATE TYPE [ebay].[OrderImportWithTaxIdentifierTableType] AS TABLE
        (
            [OrderRowNumber] int NOT NULL,
            [EbayOrderId] [ebay].[eBayOrderId] NOT NULL,
            [LegacyOrderId] [ebay].[eBayOrderId] NULL,
            [SalesRecordReference] nvarchar(64) NULL,
            [SellerId] nvarchar(128) NOT NULL,
            [BuyerUsername] nvarchar(128) NOT NULL,
            [CreationDateLocal] [ebay].[fechaLocal] NOT NULL,
            [LastModifiedDateLocal] [ebay].[fechaLocal] NOT NULL,
            [OrderFulfillmentStatus] [ebay].[statusCode] NOT NULL,
            [OrderPaymentStatus] [ebay].[statusCode] NOT NULL,
            [CancelState] [ebay].[statusCode] NOT NULL,
            [PriceSubtotalAmount] [ebay].[dinero] NULL,
            [PriceSubtotalCurrency] [ebay].[currencyCode] NULL,
            [PriceDiscountAmount] [ebay].[dinero] NULL,
            [DeliveryCostAmount] [ebay].[dinero] NULL,
            [DeliveryDiscountAmount] [ebay].[dinero] NULL,
            [TotalAmount] [ebay].[dinero] NOT NULL,
            [TotalCurrency] [ebay].[currencyCode] NOT NULL,
            [TotalFeeBasisAmount] [ebay].[dinero] NULL,
            [TotalFeeBasisCurrency] [ebay].[currencyCode] NULL,
            [TotalMarketplaceFeeAmount] [ebay].[dinero] NULL,
            [TotalMarketplaceFeeCurrency] [ebay].[currencyCode] NULL,
            [BuyerTaxCity] nvarchar(128) NULL,
            [BuyerTaxPostalCode] nvarchar(32) NULL,
            [BuyerTaxCountryCode] char(2) NULL,
            [BuyerRegistrationFullName] nvarchar(256) NULL,
            [BuyerRegistrationAddressLine1] nvarchar(256) NULL,
            [BuyerRegistrationAddressLine2] nvarchar(256) NULL,
            [BuyerRegistrationCity] nvarchar(128) NULL,
            [BuyerRegistrationPostalCode] nvarchar(32) NULL,
            [BuyerRegistrationCountryCode] char(2) NULL,
            [BuyerRegistrationPrimaryPhone] nvarchar(64) NULL,
            [BuyerRegistrationSecondaryPhone] nvarchar(64) NULL,
            [BuyerRegistrationEmail] nvarchar(320) NULL,
            [BuyerTaxpayerId] nvarchar(256) NULL,
            [BuyerTaxIdentifierType] nvarchar(64) NULL,
            [BuyerTaxIssuingCountry] char(2) NULL,
            PRIMARY KEY CLUSTERED ([OrderRowNumber]),
            UNIQUE ([EbayOrderId])
        );');

    -- The original type must still match the first 34 columns of the new type.
    DECLARE @OriginalTypeObjectId int =
        (SELECT [type_table_object_id] FROM sys.table_types WHERE [user_type_id] = TYPE_ID(N'ebay.OrderImportTableType'));
    DECLARE @ExtendedTypeObjectId int =
        (SELECT [type_table_object_id] FROM sys.table_types WHERE [user_type_id] = TYPE_ID(N'ebay.OrderImportWithTaxIdentifierTableType'));

    IF (SELECT COUNT(*) FROM sys.columns WHERE [object_id] = @OriginalTypeObjectId) <> 34
       OR (SELECT COUNT(*) FROM sys.columns WHERE [object_id] = @ExtendedTypeObjectId) <> 37
       OR EXISTS
       (
           SELECT 1 FROM sys.columns AS original
           LEFT JOIN sys.columns AS extended
               ON extended.[object_id] = @ExtendedTypeObjectId AND extended.[column_id] = original.[column_id]
           WHERE original.[object_id] = @OriginalTypeObjectId
             AND (extended.[name] IS NULL OR original.[name] <> extended.[name]
                  OR original.[user_type_id] <> extended.[user_type_id]
                  OR original.[max_length] <> extended.[max_length]
                  OR original.[precision] <> extended.[precision] OR original.[scale] <> extended.[scale]
                  OR original.[is_nullable] <> extended.[is_nullable])
       )
       OR EXISTS
       (
           SELECT 1
           FROM (VALUES (35, N'BuyerTaxpayerId', N'nvarchar', 512),
                        (36, N'BuyerTaxIdentifierType', N'nvarchar', 128),
                        (37, N'BuyerTaxIssuingCountry', N'char', 2)) AS expected([Position], [Name], [TypeName], [MaxLengthBytes])
           LEFT JOIN sys.columns AS c
               ON c.[object_id] = @ExtendedTypeObjectId AND c.[column_id] = expected.[Position]
           WHERE c.[name] IS NULL OR c.[name] <> expected.[Name]
              OR TYPE_NAME(c.[user_type_id]) <> expected.[TypeName]
              OR c.[max_length] <> expected.[MaxLengthBytes] OR c.[is_nullable] <> 1
       )
        THROW 53103, N'Der ursprüngliche oder erweiterte Bestellimport-TVP hat eine unerwartete Struktur.', 1;

    EXEC(N'CREATE OR ALTER PROCEDURE [ebay].[ImportOrdersWithTaxIdentifier]
        @Source [ebay].[orderImportSource],
        @SourceReference nvarchar(2048) = NULL,
        @SourceContent nvarchar(max),
        @SourceContentSha256 [ebay].[sha256],
        @StartedAtLocal [ebay].[fechaLocal] = NULL,
        @CompletedAtLocal [ebay].[fechaLocal] = NULL,
        @ImportedAtLocal [ebay].[fechaLocal] = NULL,
        @Orders [ebay].[OrderImportWithTaxIdentifierTableType] READONLY,
        @ShippingAddresses [ebay].[OrderShippingAddressImportTableType] READONLY,
        @LineItems [ebay].[OrderLineItemImportTableType] READONLY,
        @VariationAspects [ebay].[OrderLineItemVariationAspectImportTableType] READONLY,
        @Promotions [ebay].[OrderLineItemPromotionImportTableType] READONLY,
        @Taxes [ebay].[OrderLineItemTaxImportTableType] READONLY,
        @Refunds [ebay].[OrderRefundImportTableType] READONLY,
        @ImportBatchId bigint OUTPUT
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        DECLARE @OriginalOrders [ebay].[OrderImportTableType];
        INSERT INTO @OriginalOrders
        (
            [OrderRowNumber], [EbayOrderId], [LegacyOrderId], [SalesRecordReference], [SellerId], [BuyerUsername],
            [CreationDateLocal], [LastModifiedDateLocal], [OrderFulfillmentStatus], [OrderPaymentStatus], [CancelState],
            [PriceSubtotalAmount], [PriceSubtotalCurrency], [PriceDiscountAmount], [DeliveryCostAmount], [DeliveryDiscountAmount],
            [TotalAmount], [TotalCurrency], [TotalFeeBasisAmount], [TotalFeeBasisCurrency],
            [TotalMarketplaceFeeAmount], [TotalMarketplaceFeeCurrency], [BuyerTaxCity], [BuyerTaxPostalCode], [BuyerTaxCountryCode],
            [BuyerRegistrationFullName], [BuyerRegistrationAddressLine1], [BuyerRegistrationAddressLine2],
            [BuyerRegistrationCity], [BuyerRegistrationPostalCode], [BuyerRegistrationCountryCode],
            [BuyerRegistrationPrimaryPhone], [BuyerRegistrationSecondaryPhone], [BuyerRegistrationEmail]
        )
        SELECT
            [OrderRowNumber], [EbayOrderId], [LegacyOrderId], [SalesRecordReference], [SellerId], [BuyerUsername],
            [CreationDateLocal], [LastModifiedDateLocal], [OrderFulfillmentStatus], [OrderPaymentStatus], [CancelState],
            [PriceSubtotalAmount], [PriceSubtotalCurrency], [PriceDiscountAmount], [DeliveryCostAmount], [DeliveryDiscountAmount],
            [TotalAmount], [TotalCurrency], [TotalFeeBasisAmount], [TotalFeeBasisCurrency],
            [TotalMarketplaceFeeAmount], [TotalMarketplaceFeeCurrency], [BuyerTaxCity], [BuyerTaxPostalCode], [BuyerTaxCountryCode],
            [BuyerRegistrationFullName], [BuyerRegistrationAddressLine1], [BuyerRegistrationAddressLine2],
            [BuyerRegistrationCity], [BuyerRegistrationPostalCode], [BuyerRegistrationCountryCode],
            [BuyerRegistrationPrimaryPhone], [BuyerRegistrationSecondaryPhone], [BuyerRegistrationEmail]
        FROM @Orders;

        BEGIN TRY
            BEGIN TRANSACTION;

            EXEC [ebay].[ImportOrders]
                @Source = @Source, @SourceReference = @SourceReference,
                @SourceContent = @SourceContent, @SourceContentSha256 = @SourceContentSha256,
                @StartedAtLocal = @StartedAtLocal, @CompletedAtLocal = @CompletedAtLocal,
                @ImportedAtLocal = @ImportedAtLocal, @Orders = @OriginalOrders,
                @ShippingAddresses = @ShippingAddresses, @LineItems = @LineItems,
                @VariationAspects = @VariationAspects, @Promotions = @Promotions,
                @Taxes = @Taxes, @Refunds = @Refunds, @ImportBatchId = @ImportBatchId OUTPUT;

            -- Only update orders actually accepted by the original import in this batch.
            -- A stale response cannot modify tax fields on a newer order.
            MERGE [ebay].[EbayOrder] WITH (HOLDLOCK) AS target
            USING
            (
                SELECT incoming.[EbayOrderId],
                    NULLIF(LTRIM(RTRIM(incoming.[BuyerTaxpayerId])), N'''') AS [BuyerTaxpayerId],
                    NULLIF(LTRIM(RTRIM(incoming.[BuyerTaxIdentifierType])), N'''') AS [BuyerTaxIdentifierType],
                    NULLIF(LTRIM(RTRIM(incoming.[BuyerTaxIssuingCountry])), '''') AS [BuyerTaxIssuingCountry]
                FROM @Orders AS incoming
                INNER JOIN [ebay].[EbayOrder] AS accepted
                    ON accepted.[EbayOrderId] = incoming.[EbayOrderId]
                   AND accepted.[LastImportBatchId] = @ImportBatchId
            ) AS source
                ON target.[EbayOrderId] = source.[EbayOrderId]
            WHEN MATCHED AND
                (source.[BuyerTaxpayerId] IS NOT NULL
                 OR (target.[BuyerTaxpayerId] IS NULL
                     AND (source.[BuyerTaxIdentifierType] IS NOT NULL OR source.[BuyerTaxIssuingCountry] IS NOT NULL))) THEN
                UPDATE SET
                    [BuyerTaxpayerId] = source.[BuyerTaxpayerId],
                    [BuyerTaxIdentifierType] = CASE
                        WHEN source.[BuyerTaxpayerId] = target.[BuyerTaxpayerId]
                            THEN COALESCE(source.[BuyerTaxIdentifierType], target.[BuyerTaxIdentifierType])
                        ELSE source.[BuyerTaxIdentifierType] END,
                    [BuyerTaxIssuingCountry] = CASE
                        WHEN source.[BuyerTaxpayerId] = target.[BuyerTaxpayerId]
                            THEN COALESCE(source.[BuyerTaxIssuingCountry], target.[BuyerTaxIssuingCountry])
                        ELSE source.[BuyerTaxIssuingCountry] END;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH;
    END;');

    -- Expose fiscal data without replacing locally customized existing views.
    EXEC(N'CREATE OR ALTER VIEW [ebay].[vwEbayOrderBuyerTaxIdentifier]
    AS
        SELECT [Id] AS [EbayOrderInternalId], [EbayOrderId],
            [BuyerTaxpayerId], [BuyerTaxIdentifierType], [BuyerTaxIssuingCountry]
        FROM [ebay].[EbayOrder];');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
