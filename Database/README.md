# Base de datos EBAY

Scripts para crear los esquemas `ebay` e `ion` y sus objetos en la base de datos `EBAY`.

Orden de ejecución:

1. `DDL/001_CreateSchema.sql`
2. `DDL/002_CreateTypes.sql`
3. `DDL/003_CreateInventoryTables.sql`
4. `DDL/004_CreateInventoryImportTableTypes.sql`
5. `DDL/005_CreateInventoryImportProcedures.sql`
6. `DDL/006_CreateInventoryViews.sql`
7. `DDL/007_CreateMaintenanceProcedures.sql`
8. `DDL/008_CreateSqlAgentJobs.sql`
9. `DDL/009_ValidateArtikelInEFAProcedure.sql`
10. `DDL/010_CreateOrderTypes.sql`
11. `DDL/011_CreateOrderTables.sql`
12. `DDL/012_CreateOrderImportTableTypes.sql`
13. `DDL/013_CreateOrderImportProcedure.sql`
14. `DDL/014_CreateOrderViews.sql`
15. `DDL/015_CreateOrderMaintenanceProcedure.sql`
16. `DDL/016_CreateOrderCleanupSqlAgentJob.sql`
17. `DDL/017_CreateWebhookReception.sql`

Notas:

1. La base de datos `EBAY` ya existe en el servidor de Continum.
2. Los scripts de inventario y pedidos crean objetos dentro de `[ebay]`; la integración ION usa `[ion]`.
3. Los tipos comunes se definen como User Defined Data Types bajo `[ebay]`.
4. Los scripts de tablas son una base inicial, no un sistema de migraciones.
5. Las fechas se guardan como hora local Europe/Berlin.
6. La importación desde C# está pensada para DataTables enviados como table-valued parameters.
7. El job de SQL Server Agent borra diariamente los lotes de inventario cuya retención haya caducado.
8. El payload JSON original de los pedidos se conserva 30 días; los pedidos normalizados se conservan 6 meses.
9. Si se ejecuta en una instancia sin SQL Server Agent, no ejecutar `008_CreateSqlAgentJobs.sql` ni `016_CreateOrderCleanupSqlAgentJob.sql`.
10. Codex no valida estos scripts contra ninguna base de datos en este proyecto; la validación y ejecución las hace el usuario.

## Modelo inicial de ION

Este paquete tiene su propio orden de preparación:

1. `DDL/001_CreateSchema.sql` y `DDL/002_CreateTypes.sql`, si los objetos base todavía no existen.
2. [DDL/022_CreateIonWorkflowTables.sql](DDL/022_CreateIonWorkflowTables.sql): esquema `ion`, siete tablas, relaciones e índices.
3. [DDL/027_AddIonLocalWorkflowSteps.sql](DDL/027_AddIonLocalWorkflowSteps.sql): migración explícita para pasos `Bod` y `LocalProcedure`; conserva los workflows anteriores. Se aplica antes del `024` actualizado, aunque su número sea posterior.
4. [DDL/023_CreateIonServiceBroker.sql](DDL/023_CreateIonServiceBroker.sql): mensajes internos, contrato, colas, servicios, rutas locales y dos procedimientos vacíos asociados, con activación deshabilitada.
5. [DDL/024_CreateIonInboxProcessing.sql](DDL/024_CreateIonInboxProcessing.sql): coordinador de respuestas, helpers comunes y seis procesadores específicos por acknowledgment; clasificación, correlación, resultados, historial y diagnóstico técnico.
6. [DDL/025_CreateIonInboxReception.sql](DDL/025_CreateIonInboxReception.sql): captura por TVP, notificación por lote y trigger de inbox inicialmente deshabilitado.
7. [DDL/028_CreateIonOrderWorkflow.sql](DDL/028_CreateIonOrderWorkflow.sql): TVP de configuración y creación idempotente de un plan de siete pasos en `Draft`, sin envíos ni ejecución de acciones locales.

La [fase de procesamiento de inbox](../Documentacion/ION/ProcesamientoInbox.md) incluye [comprobaciones manuales](Validation/IonInboxProcessingChecks.sql). Tras revisarla y validarla, [DDL/026_EnableIonInboxProcessing.sql](DDL/026_EnableIonInboxProcessing.sql) permite habilitar explícitamente el receptor, siempre que Broker ya esté habilitado. La generación y publicación automática del siguiente BOD siguen pendientes de sus contratos reales.

La [creación del workflow de cliente y pedido](../Documentacion/ION/CreacionWorkflow.md) explica el plan Contact → Customer → ShipTo → BillTo → PayFrom → notificación local → SalesOrder. Sus [comprobaciones manuales](Validation/IonOrderWorkflowCreationChecks.sql) revierten las filas sintéticas, verifican idempotencia y comprueban que PayFrom no salte el paso local. Crear el plan no requiere habilitar el receptor. Para actualizar una instalación existente, aplicar `027`, reaplicar `024` e instalar `028`.

El [modelo documentado](../Documentacion/ION/ModeloDDL.md) explica las tablas y el recorrido de una creación de cliente. `022` y `023` crean la estructura; `024` y `025` desarrollan la recepción. `025` crea un trigger sobre `COR_INBOX_ENTRY` y lo deja deshabilitado. No se habilita ni reinicia Broker en la base de datos, no se publica en outbox y no se modifica `C_WAS_PROCESSED`.

Se ha comprobado sintaxis con Microsoft ScriptDom para SQL Server 2019, sin conexiones a bases de datos. La revisión de objetos, permisos y configuración, ejecución y pruebas de integración se realizan manualmente por el usuario. Los scripts base `022` y `023` crean objetos ausentes; no migran definiciones ya existentes. `023` también enlaza los procedimientos a nuestras colas existentes si carecen de un procedimiento de activación, manteniendo `STATUS = OFF`. No sobrescribe procedimientos ni configuraciones de activación ya existentes. `024` y `025` sí crean o actualizan los procedimientos y el trigger de recepción; reaplicar `025` deja el trigger deshabilitado.
