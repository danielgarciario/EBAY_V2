USE [EBAY];
GO

-- Run manually in SSMS before preparing the buyer tax identifier migration.
-- Reads catalog metadata only; does not read customer rows or modify objects.
-- Export every result set, including module definitions, without truncation.
-- Missing objects may also indicate insufficient metadata visibility.
SET NOCOUNT ON;
GO

-- 1. Confirm that the required objects are visible.
WITH RequiredObjects AS
(
    SELECT [ObjectName], [ExpectedKind]
    FROM (VALUES
        (N'EbayOrder', N'TABLE'),
        (N'EbayOrderShippingAddress', N'TABLE'),
        (N'OrderImportBatch', N'TABLE'),
        (N'OrderImportTableType', N'TABLE_TYPE'),
        (N'OrderShippingAddressImportTableType', N'TABLE_TYPE'),
        (N'ImportOrders', N'PROCEDURE'),
        (N'vwEbayOrderOverview', N'VIEW'),
        (N'vwEbayOrdersReadyForEfa', N'VIEW')
    ) AS Required([ObjectName], [ExpectedKind])
)
SELECT
    DB_NAME() AS [DatabaseName],
    N'ebay' AS [SchemaName],
    r.[ObjectName],
    r.[ExpectedKind],
    CASE
        WHEN r.[ExpectedKind] = N'TABLE_TYPE' AND tt.[user_type_id] IS NOT NULL
            THEN N'Vorhanden'
        WHEN r.[ExpectedKind] = N'TABLE' AND o.[type] = N'U' THEN N'Vorhanden'
        WHEN r.[ExpectedKind] = N'PROCEDURE' AND o.[type] = N'P' THEN N'Vorhanden'
        WHEN r.[ExpectedKind] = N'VIEW' AND o.[type] = N'V' THEN N'Vorhanden'
        ELSE N'Nicht vorhanden oder nicht sichtbar'
    END AS [ObjectStatus]
FROM RequiredObjects AS r
LEFT JOIN sys.schemas AS s ON s.[name] = N'ebay'
LEFT JOIN sys.objects AS o ON o.[schema_id] = s.[schema_id] AND o.[name] = r.[ObjectName]
LEFT JOIN sys.table_types AS tt ON tt.[schema_id] = s.[schema_id] AND tt.[name] = r.[ObjectName]
ORDER BY r.[ExpectedKind], r.[ObjectName];

-- 2. Capture exact column order, alias types, lengths, nullability and defaults.
WITH InspectedObjects AS
(
    SELECT s.[name] AS [SchemaName], t.[name] AS [ObjectName],
        N'TABLE' AS [ObjectKind], t.[object_id]
    FROM sys.tables AS t
    INNER JOIN sys.schemas AS s ON s.[schema_id] = t.[schema_id]
    WHERE s.[name] = N'ebay'
      AND t.[name] IN (N'EbayOrder', N'EbayOrderShippingAddress', N'OrderImportBatch')
    UNION ALL
    SELECT s.[name], tt.[name], N'TABLE_TYPE', tt.[type_table_object_id]
    FROM sys.table_types AS tt
    INNER JOIN sys.schemas AS s ON s.[schema_id] = tt.[schema_id]
    WHERE s.[name] = N'ebay'
      AND tt.[name] IN (N'OrderImportTableType', N'OrderShippingAddressImportTableType')
)
SELECT
    o.[SchemaName], o.[ObjectName], o.[ObjectKind],
    c.[column_id] AS [ColumnPosition], c.[name] AS [ColumnName],
    ts.[name] AS [TypeSchema], t.[name] AS [DeclaredType],
    TYPE_NAME(c.[system_type_id]) AS [BaseType],
    c.[max_length] AS [MaxLengthBytes],
    CASE WHEN c.[system_type_id] NOT IN (167, 175, 231, 239) THEN NULL
         WHEN c.[max_length] = -1 THEN -1
         WHEN c.[system_type_id] IN (231, 239) THEN c.[max_length] / 2
         ELSE c.[max_length] END AS [MaxLengthCharacters],
    c.[precision], c.[scale], c.[is_nullable], c.[is_identity],
    c.[collation_name], dc.[name] AS [DefaultConstraintName],
    dc.[definition] AS [DefaultDefinition], cc.[definition] AS [ComputedDefinition]
FROM InspectedObjects AS o
INNER JOIN sys.columns AS c ON c.[object_id] = o.[object_id]
INNER JOIN sys.types AS t ON t.[user_type_id] = c.[user_type_id]
INNER JOIN sys.schemas AS ts ON ts.[schema_id] = t.[schema_id]
LEFT JOIN sys.default_constraints AS dc ON dc.[object_id] = c.[default_object_id]
LEFT JOIN sys.computed_columns AS cc
    ON cc.[object_id] = c.[object_id] AND cc.[column_id] = c.[column_id]
ORDER BY o.[ObjectKind], o.[ObjectName], c.[column_id];

-- 3. Capture checks, including country-code restrictions.
SELECT
    s.[name] AS [SchemaName],
    COALESCE(tt.[name], o.[name]) AS [ObjectName],
    ch.[name] AS [ConstraintName], ch.[definition],
    ch.[is_disabled], ch.[is_not_trusted]
FROM sys.check_constraints AS ch
INNER JOIN sys.objects AS o ON o.[object_id] = ch.[parent_object_id]
INNER JOIN sys.schemas AS s ON s.[schema_id] = o.[schema_id]
LEFT JOIN sys.table_types AS tt ON tt.[type_table_object_id] = o.[object_id]
WHERE s.[name] = N'ebay'
  AND COALESCE(tt.[name], o.[name]) IN
      (N'EbayOrder', N'EbayOrderShippingAddress', N'OrderImportBatch',
       N'OrderImportTableType', N'OrderShippingAddressImportTableType')
ORDER BY [ObjectName], ch.[name];

-- 4. Capture procedure and view definitions without executing them.
SELECT
    s.[name] AS [SchemaName], o.[name] AS [ObjectName], o.[type_desc],
    m.[uses_ansi_nulls], m.[uses_quoted_identifier],
    CASE WHEN m.[definition] IS NULL
         THEN N'Definition nicht verfügbar: Berechtigung oder Verschlüsselung prüfen'
         ELSE N'Definition verfügbar' END AS [DefinitionStatus],
    m.[definition] AS [SqlDefinition]
FROM sys.objects AS o
INNER JOIN sys.schemas AS s ON s.[schema_id] = o.[schema_id]
LEFT JOIN sys.sql_modules AS m ON m.[object_id] = o.[object_id]
WHERE s.[name] = N'ebay'
  AND o.[name] IN (N'ImportOrders', N'vwEbayOrderOverview', N'vwEbayOrdersReadyForEfa')
ORDER BY o.[name];

-- 4b. Export definitions in numbered chunks below SSMS's default text-cell limit.
-- Concatenate chunks in order to reconstruct the exact definition.
WITH Definitions AS
(
    SELECT s.[name] AS [SchemaName], o.[name] AS [ObjectName], m.[definition]
    FROM sys.objects AS o
    INNER JOIN sys.schemas AS s ON s.[schema_id] = o.[schema_id]
    INNER JOIN sys.sql_modules AS m ON m.[object_id] = o.[object_id]
    WHERE s.[name] = N'ebay'
      AND o.[name] IN (N'ImportOrders', N'vwEbayOrderOverview', N'vwEbayOrdersReadyForEfa')
      AND m.[definition] IS NOT NULL
), Chunks AS
(
    SELECT [SchemaName], [ObjectName], [definition], 1 AS [ChunkNumber], 1 AS [StartPosition]
    FROM Definitions
    UNION ALL
    SELECT [SchemaName], [ObjectName], [definition], [ChunkNumber] + 1, [StartPosition] + 200
    FROM Chunks WHERE [StartPosition] + 200 <= LEN([definition] + N'.') - 1
)
SELECT [SchemaName], [ObjectName], [ChunkNumber],
    SUBSTRING([definition], [StartPosition], 200) AS [SqlDefinitionChunk]
FROM Chunks
ORDER BY [ObjectName], [ChunkNumber]
OPTION (MAXRECURSION 0);

-- 5. Identify parameter dependencies before changing a table-valued type.
SELECT
    ts.[name] AS [TypeSchema], t.[name] AS [TypeName],
    os.[name] AS [ReferencingSchema], o.[name] AS [ReferencingObject],
    o.[type_desc], p.[name] AS [ParameterName]
FROM sys.parameter_type_usages AS u
INNER JOIN sys.types AS t ON t.[user_type_id] = u.[user_type_id]
INNER JOIN sys.schemas AS ts ON ts.[schema_id] = t.[schema_id]
INNER JOIN sys.objects AS o ON o.[object_id] = u.[object_id]
INNER JOIN sys.schemas AS os ON os.[schema_id] = o.[schema_id]
INNER JOIN sys.parameters AS p
    ON p.[object_id] = u.[object_id] AND p.[parameter_id] = u.[parameter_id]
WHERE ts.[name] = N'ebay'
  AND t.[name] IN (N'OrderImportTableType', N'OrderShippingAddressImportTableType')
ORDER BY t.[name], os.[name], o.[name], p.[parameter_id];

-- 6. Include named SQL dependencies beyond the import procedure and views.
-- Dynamic SQL and external callers are not represented in this catalog.
SELECT DISTINCT
    OBJECT_SCHEMA_NAME(d.[referencing_id]) AS [ReferencingSchema],
    OBJECT_NAME(d.[referencing_id]) AS [ReferencingObject],
    d.[referenced_schema_name] AS [ReferencedSchema],
    d.[referenced_entity_name] AS [ReferencedObject],
    d.[referenced_class_desc], d.[is_schema_bound_reference]
FROM sys.sql_expression_dependencies AS d
WHERE d.[referenced_schema_name] = N'ebay'
  AND d.[referenced_entity_name] IN
      (N'EbayOrder', N'EbayOrderShippingAddress', N'OrderImportTableType',
       N'OrderShippingAddressImportTableType', N'ImportOrders')
ORDER BY [ReferencedObject], [ReferencingSchema], [ReferencingObject];
GO
