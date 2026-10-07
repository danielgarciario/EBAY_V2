# Creación del workflow de cliente y pedido

`ion.CreateOrderWorkflow` crea una operación `ImportOrder` con seis pasos BOD y una notificación local entre el alta del cliente y la creación del pedido. Guarda el workflow en `Draft`, todos los pasos en `Pending` y un evento `WorkflowCreated`. No envía mensajes ni ejecuta procedimientos de negocio.

## Plan de siete pasos

| StepNumber | StepCode | StepType | BodNoun | Qué debe ocurrir para completar el paso |
| --- | --- | --- | --- | --- |
| 1 | `ContactMaster` | `Bod` | `ContactMaster` | Confirmación de LN y referencia del contacto |
| 2 | `CustomerPartyMaster` | `Bod` | `CustomerPartyMaster` | Confirmación de LN y referencia del cliente |
| 3 | `ShipToPartyMaster` | `Bod` | `ShipToPartyMaster` | Confirmación de LN y referencia del destinatario |
| 4 | `BillToPartyMaster` | `Bod` | `BillToPartyMaster` | Confirmación de LN y referencia de facturación |
| 5 | `PayFromPartyMaster` | `Bod` | `PayFromPartyMaster` | Confirmación de LN y referencia del pagador |
| 6 | `NotifyCustomerCreated` | `LocalProcedure` | `NULL` | Ejecución satisfactoria de la acción local, pendiente de implementar |
| 7 | `SalesOrder` | `Bod` | `SalesOrder` | Confirmación de LN y número de pedido |

Es el plan concreto acordado para este caso. No cambia ni renumera workflows anteriores y no decide cuándo reutilizar un cliente existente. La necesidad de crear o actualizar cada entidad deberá resolverse con los contratos de los BODs de salida.

## Preparación de los objetos

1. [027_AddIonLocalWorkflowSteps.sql](../../Database/DDL/027_AddIonLocalWorkflowSteps.sql) amplía instalaciones existentes de `WorkflowStep`. Añade `StepType` y `LocalProcedureCode`; los pasos anteriores reciben `StepType = Bod`. Los campos propios del transporte BOD admiten `NULL`, pero los constraints siguen exigiéndolos para pasos `Bod`. Un paso `LocalProcedure` debe tener código de acción, carecer de configuración BOD y usar `RequireEntityResult = 0` y `AcceptModified = 0`.
2. Reaplicar [024_CreateIonInboxProcessing.sql](../../Database/DDL/024_CreateIonInboxProcessing.sql), después de `027`, incorpora el control de tipo de paso en la correlación. Un acknowledgment nunca puede completar un paso local. La descripción de `NextStepReady` ya admite ambos tipos.
3. [028_CreateIonOrderWorkflow.sql](../../Database/DDL/028_CreateIonOrderWorkflow.sql) crea el TVP `ion.OrderBodStepConfigurationTableType` y el procedimiento `ion.CreateOrderWorkflow`.
4. [IonOrderWorkflowCreationChecks.sql](../../Database/Validation/IonOrderWorkflowCreationChecks.sql) permite comprobar manualmente el plan, la idempotencia, los conflictos y el avance desde PayFrom al paso local. Todas sus filas de prueba se revierten; no escribe en `COR_*` ni envía mensajes de Broker. El verbo `Process` y el plazo de 300 segundos de esas pruebas son valores sintéticos, no una configuración de producción confirmada.

Para una instalación nueva, `022` ya incluye las nuevas columnas. Puede aplicarse también `027`; el orden completo está en [Database/README.md](../../Database/README.md). No es necesario habilitar Broker ni el trigger para crear un plan.

## Datos de entrada y configuración

| Parámetro | Contenido |
| --- | --- |
| `@TenantId` | Tenant de la operación, hasta 250 caracteres |
| `@RequestKey` | Clave estable de la solicitud, hasta 128 caracteres |
| `@InputData` | Instantánea JSON de los datos de contacto, cliente, direcciones y pedido; todavía no es XML BOD |
| `@SourceReference` | Referencia opcional al origen, hasta 250 caracteres |
| `@BodSteps` | Una fila por cada uno de los seis nouns canónicos de la tabla anterior |
| `@NotificationProcedureCode` | Código lógico de la acción local, hasta 64 caracteres; por ejemplo `NotifyCustomerCreated` |
| `@NotificationInputData` | JSON opcional con datos específicos de la notificación |
| `@WorkflowId OUTPUT` | ID interno del workflow creado o recuperado |
| `@WasCreated OUTPUT` | `1` si se creó ahora; `0` si ya existía el mismo plan |

Cada fila del TVP configura `BodNoun`, `RequestVerb`, `ExpectedSenderLogicalId`, `ResponseTimeoutSeconds`, `AcceptModified` e `InputData` opcional del paso. El procedimiento fija `ExpectedResponseVerb = Acknowledge` y `RequireEntityResult = 1` para los seis BODs. No deduce el verbo de solicitud de una respuesta ni fija automáticamente un timeout. El JSON del paso puede incluir el contrato de respuesta ya soportado por el receptor.

La llamada, una vez preparada la variable `@Configuration` del TVP, tiene esta forma:

```sql
DECLARE @WorkflowId bigint, @WasCreated bit;

EXEC [ion].[CreateOrderWorkflow]
    @TenantId = @TenantId,
    @RequestKey = @RequestKey,
    @InputData = @OrderSnapshotJson,
    @NotificationProcedureCode = N'NotifyCustomerCreated',
    @BodSteps = @Configuration,
    @WorkflowId = @WorkflowId OUTPUT,
    @WasCreated = @WasCreated OUTPUT;

SELECT * FROM [ion].[Workflow] WHERE [Id] = @WorkflowId;
SELECT * FROM [ion].[WorkflowStep]
WHERE [WorkflowId] = @WorkflowId ORDER BY [StepNumber];
```

El script de comprobaciones contiene una llamada completa con configuración sintética y `ROLLBACK`. Para conservar un plan real, el llamador debe aportar sus datos y políticas reales. El procedimiento abre y confirma su propia transacción si no hay otra; dentro de una transacción exterior no la confirma. El llamador debe revertir una transacción exterior que quede inutilizable tras un error.

## Idempotencia y conservación del estado

La identidad funcional es `(TenantId, WorkflowType = ImportOrder, RequestKey)`. Dos llamadas concurrentes con esa clave se serializan mediante bloqueos y la restricción única existente.

1. Si la clave no existe, se guardan el workflow, los siete pasos y el evento inicial en una sola transacción.
2. Si existe con los mismos datos y configuración, se devuelve el mismo ID. No se duplican eventos ni se reinician estados, fechas o intentos, aunque el workflow ya esté en marcha o haya terminado.
3. Si cambia el snapshot, la referencia de origen, la acción local o la configuración de los pasos, se rechaza la llamada. No se sustituye silenciosamente el plan anterior.

Los JSON se comparan como texto exacto, no por equivalencia semántica: cambiar espacios, orden de propiedades o representación también puede producir un conflicto. La aplicación debe reutilizar la misma instantánea al reintentar.

## Qué sucede después de PayFrom

Cuando el receptor aplica un `AcknowledgePayFromPartyMaster` válido al paso 5, conserva la referencia LN, completa ese paso y registra `NextStepReady` para el paso 6. El workflow permanece `Running`; la notificación y SalesOrder permanecen `Pending`.

`LocalProcedureCode` no es SQL ejecutable ni un nombre de procedimiento que se invoque dinámicamente. Un futuro coordinador deberá reconocer el código mediante una selección explícita, ejecutar el procedimiento correspondiente, registrar su resultado y solo entonces habilitar SalesOrder. Los procesadores de acknowledgments siguen dedicados a interpretar respuestas.

Todavía falta implementar el arranque del workflow, la generación y publicación de BODs y la ejecución del paso local. Si la notificación implica correo o un servicio externo, deberá acordarse si el paso se completa al encolarla o al confirmar su entrega; ese criterio no queda oculto dentro del acknowledgment de PayFrom.
