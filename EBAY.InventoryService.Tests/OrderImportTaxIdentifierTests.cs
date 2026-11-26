using EBAY.OrdersService.OrderImport;
using Microsoft.Data.SqlClient;
using System.Data;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace EBAY.InventoryService.Tests;

public sealed class OrderImportTaxIdentifierTests
{
    private const string OrderJson = """
        {
          "orderId": "test-order-1",
          "sellerId": "handwerker3000_de",
          "creationDate": "2026-10-07T10:00:00Z",
          "lastModifiedDate": "2026-10-07T10:01:00Z",
          "orderFulfillmentStatus": "NOT_STARTED",
          "orderPaymentStatus": "PAID",
          "cancelStatus": { "cancelState": "NONE_REQUESTED" },
          "buyer": {
            "username": "test-buyer",
            "buyerRegistrationAddress": { "fullName": "-- Not given --" },
            "taxAddress": { "countryCode": "DE" }
          },
          "pricingSummary": { "total": { "value": "12.50", "currency": "EUR" } },
          "fulfillmentStartInstructions": [{
            "fulfillmentInstructionsType": "SHIP_TO",
            "shippingStep": { "shipTo": {
              "fullName": "-- Not Specified --",
              "contactAddress": {
                "addressLine1": "-- Not given --",
                "city": "-- Not given --",
                "postalCode": "-- Not given --",
                "countryCode": "DE"
              }
            }}
          }]
        }
        """;

    [Theory]
    [InlineData("CODICE_FISCALE", "IT")]
    [InlineData("VATIN", "DE")]
    [InlineData("FUTURE_TAX_TYPE", "ES")]
    public void Build_ImportsTaxIdentifierWithoutLosingZerosOrUnknownTypes(string type, string country)
    {
        var tables = Build(new JsonObject
        {
            ["taxpayerId"] = " 00123AB ",
            ["taxIdentifierType"] = type,
            ["issuingCountry"] = country
        });

        var order = tables.Orders.Rows[0];
        Assert.Equal("00123AB", order["BuyerTaxpayerId"]);
        Assert.Equal(type, order["BuyerTaxIdentifierType"]);
        Assert.Equal(country, order["BuyerTaxIssuingCountry"]);
        Assert.Equal("DE", order["BuyerTaxCountryCode"]);
        Assert.Equal("-- Not given --", order["BuyerRegistrationFullName"]);
        Assert.Equal("-- Not Specified --", tables.ShippingAddresses.Rows[0]["FullName"]);
        Assert.Equal("-- Not given --", tables.ShippingAddresses.Rows[0]["AddressLine1"]);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("{}")]
    [InlineData("{\"taxpayerId\":null,\"taxIdentifierType\":\" \",\"issuingCountry\":\"\"}")]
    public void Build_MissingOrEmptyTaxIdentifierProducesDatabaseNulls(string? taxJson)
    {
        var order = Build(taxJson is null ? null : JsonNode.Parse(taxJson)).Orders.Rows[0];

        Assert.True(order.IsNull("BuyerTaxpayerId"));
        Assert.True(order.IsNull("BuyerTaxIdentifierType"));
        Assert.True(order.IsNull("BuyerTaxIssuingCountry"));
    }

    [Fact]
    public void Build_PartialTaxIdentifierKeepsAvailableFields()
    {
        var order = Build(new JsonObject { ["taxpayerId"] = "000123" }).Orders.Rows[0];

        Assert.Equal("000123", order["BuyerTaxpayerId"]);
        Assert.True(order.IsNull("BuyerTaxIdentifierType"));
        Assert.True(order.IsNull("BuyerTaxIssuingCountry"));
    }

    [Theory]
    [InlineData("taxpayerId", 257)]
    [InlineData("taxIdentifierType", 65)]
    [InlineData("issuingCountry", 3)]
    public void Build_RejectsOversizedTaxFieldsWithoutIncludingTheirValuesInErrors(string field, int length)
    {
        var value = new string('X', length);
        var error = Assert.Throws<InvalidOperationException>(() => Build(new JsonObject { [field] = value }));

        Assert.Contains($"buyer.taxIdentifier.{field}", error.Message);
        Assert.DoesNotContain(value, error.Message);
    }

    [Fact]
    public void CreateImportCommand_UsesExtendedTypeAndProcedureWithoutOpeningConnection()
    {
        var tables = Build(new JsonObject { ["taxpayerId"] = "000123" });
        var localTime = new DateTime(2026, 10, 7, 12, 0, 0);
        var import = new ImportOrdersCommand
        {
            Source = "Polling", SourceReference = "test-only", SourceContent = OrderJson,
            SourceContentSha256 = new string('0', 64),
            StartedAtLocal = localTime, CompletedAtLocal = localTime, ImportedAtLocal = localTime,
            Orders = tables.Orders, ShippingAddresses = tables.ShippingAddresses,
            LineItems = tables.LineItems, VariationAspects = tables.VariationAspects,
            Promotions = tables.Promotions, Taxes = tables.Taxes, Refunds = tables.Refunds
        };

        using var connection = new SqlConnection();
        using var command = OrderImportSqlCommandFactory.CreateImportCommand(connection, import, 30);

        Assert.Equal(ConnectionState.Closed, connection.State);
        Assert.Equal("[ebay].[ImportOrdersWithTaxIdentifier]", command.CommandText);
        Assert.Equal("ebay.OrderImportWithTaxIdentifierTableType", command.Parameters["@Orders"].TypeName);
        Assert.Same(tables.Orders, command.Parameters["@Orders"].Value);
        Assert.Equal(ParameterDirection.Output, command.Parameters["@ImportBatchId"].Direction);
    }

    private static OrderImportTables Build(JsonNode? taxIdentifier)
    {
        var json = JsonNode.Parse(OrderJson)!;
        if (taxIdentifier is not null)
        {
            json["buyer"]!["taxIdentifier"] = taxIdentifier;
        }

        var order = JsonSerializer.Deserialize<EbayOrderDto>(json.ToJsonString(),
            new JsonSerializerOptions { PropertyNameCaseInsensitive = true })!;
        return OrderImportDataTableBuilder.Build(new GetOrdersResponseDto { Orders = [order] });
    }
}
