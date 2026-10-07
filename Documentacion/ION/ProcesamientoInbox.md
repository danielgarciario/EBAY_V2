# Procesamiento de respuestas de ION

Fecha: 2026-10-06. Estado: scripts preparados y comprobados estáticamente; ejecución y pruebas en SQL Server pendientes del usuario.

Esta fase implementa la captura de respuestas, su análisis, correlación, aplicación al paso y cierre de los diálogos internos. Cuando queda otro paso por ejecutar, registra `NextStepReady`. La generación y publicación del siguiente BOD todavía necesitan plantillas y cabeceras reales: ese evento no significa que el siguiente BOD haya sido enviado.

## Scripts y orden de revisión

1. [024_CreateIonInboxProcessing.sql](../../Database/DDL/024_CreateIonInboxProcessing.sql) añade `ion.BrokerFailure`, implementa los dos procedimientos vacíos del `023`, crea el coordinador `ion.ProcessInboxMessage`, sus helpers, seis procesadores específicos de acknowledgments y la vista `ion.InboxProcessingStatus`.
2. [025_CreateIonInboxReception.sql](../../Database/DDL/025_CreateIonInboxReception.sql) crea un TVP con la forma de la entrada compartida, los procedimientos de captura y notificación y el trigger `dbo.TR_IonCaptureInbox`. La creación o actualización del trigger y su deshabilitación son atómicas; queda deshabilitado también si se reaplica.
3. [IonInboxProcessingChecks.sql](../../Database/Validation/IonInboxProcessingChecks.sql) contiene comprobaciones manuales del procesador funcional. Usa filas sintéticas en `ion`, las revierte y no publica mensajes ni escribe en las tablas `COR_*`. No se ha ejecutado desde el agente.
4. [026_EnableIonInboxProcessing.sql](../../Database/DDL/026_EnableIonInboxProcessing.sql) es una activación manual separada del receptor. Comprueba que Broker ya esté habilitado y que existan los procesadores reales; después habilita su activación y el trigger. No habilita Broker en la base de datos.

Prerequisitos: DDL `022` y `023`, y las cuatro tablas del conector ya existentes. Para instalaciones del modelo anterior, aplicar `027` antes del `024` actualizado: el correlador usa ahora `WorkflowStep.StepType` y solo admite pasos `Bod`. Antes de ejecutar `026` se revisará esta fase, el impacto del trigger y los permisos del conector. No debe ejecutarse como si ya estuviera implementada la cadena completa de envíos.

## Flujo implementado

1. ION inserta una o varias filas en `COR_INBOX_ENTRY`.
2. El trigger pasa el conjunto `inserted` al TVP y a `ion.CaptureInboxEntries`.
3. La captura conserva los bytes y metadatos en `ion.Message` y crea un `BrokerWorkItem` por recepción, con tres intentos técnicos máximos.
4. Envía una sola notificación por lote con un sobre XML `IonWorkItems` que contiene los IDs de esos work items. Así el trigger no necesita interpretar BODs ni recorrer las filas para notificar individualmente.
5. La copia, los work items y el envío de Broker participan en la transacción de la inserción de ION. Un error de captura puede deshacer esa inserción, conforme al acoplamiento acordado.
6. `ion.ProcessWorkQueue` recibe el sobre y aplica sus respuestas dentro de una transacción.
7. El extremo de trabajo cierra el diálogo y `ion.ProcessControlQueue` atiende `EndDialog` y cierra el extremo iniciador.

El sobre de recepción amplía el ejemplo inicial de un único `IonWorkItem`: se utiliza `IonWorkItems` con elementos `Item` para soportar inserciones múltiples. `Message` sigue conteniendo los BODs originales; la cola solo transporta referencias internas.

## Interpretación y correlación

`ion.ProcessInboxMessage` requiere una transacción del llamador, para que los cambios funcionales se puedan confirmar junto con `RECEIVE`. Los lectores de cola gestionan sus propias transacciones y deben ejecutarse sin una transacción exterior.

`ReadAcknowledgmentEnvelope` devuelve `@Classification = Valid` cuando la envoltura es correcta, `Invalid` cuando contiene un problema e `Ignored` cuando el tipo no está soportado. En el caso válido, entrega `@Envelope` y deja `@IssueCode` y `@IssueDescription` en `NULL`. Esta clasificación no expresa aceptación por LN: una respuesta `Rejected` puede ser `Valid`. Tampoco añade `Valid` a los estados persistidos de `Message`; el coordinador solo guarda la clasificación del lector cuando hay un problema, y después realiza la correlación y el tratamiento funcional.

1. Interpreta directamente el binario como XML, sin suponer una conversión previa a texto.
2. Admite XML sin namespace y con `http://schema.infor.com/InforOAGIS/2`. En esta primera fase los elementos deben compartir el namespace raíz; otras variantes se conservan y requieren un contrato explícito.
3. Comprueba uno de los seis tipos de acknowledgment previstos, campos de correlación y resultado inequívocos, tenant y emisor esperado.
4. Obtiene la correlación de `OriginalApplicationArea/BODID`, nunca del `C_ID` ni del `ConfirmationCode`.
5. Busca un envío propio `Published` del mismo tenant y BODID. Sin ese registro propio, clasifica la recepción como `Unmatched` y no crea un workflow automáticamente.
6. Serializa las transiciones del workflow, verifica el intento actual, el paso en espera y la confirmación de los anteriores.

Los identificadores textuales extraídos se comprueban antes de guardarlos para evitar que un truncamiento haga coincidir una respuesta con otro envío. Tenant, BODID, noun, emisor y códigos de resultado se contrastan con comparaciones sensibles a mayúsculas.

El parser recibe los bytes originales y deja que XML reconozca su codificación. Las pruebas incluyen bytes ASCII compatibles con UTF-8, como la muestra recibida, y serialización XML a UTF-16 con BOM. No se convierte primero el binario a `nvarchar`, porque eso impondría una codificación distinta a la del mensaje. [Creación de instancias XML](https://learn.microsoft.com/en-us/sql/relational-databases/xml/create-instances-of-xml-data).

## Coordinador y procesadores por tipo

`ion.ProcessInboxMessage` conserva el punto de entrada que llama la cola. Su función es coordinar cinco operaciones; las rutas XML de negocio no están en él:

1. `CaptureInboxMessageHeaders` conserva las cabeceras disponibles y `ReadAcknowledgmentEnvelope` valida y extrae la información común del BOD.
2. `MatchAcknowledgmentToStep` correlaciona el envío y mantiene los bloqueos y controles de origen, duplicidad e intento vigente.
3. `DispatchAcknowledgment` selecciona explícitamente el procedimiento específico del noun. No construye nombres de procedimientos ni ejecuta SQL derivado del XML.
4. `SaveAcknowledgmentResults` valida los identificadores y el JSON adicional antes de guardar `StepResult` y, si corresponde, un evento `AcknowledgmentDetails`.
5. `ApplyAcknowledgmentToWorkflow` aplica la respuesta y completa o rechaza el paso, conservando el mismo avance transaccional.

Los seis procedimientos específicos son puntos de extensión independientes:

| Tipo de respuesta | Procedimiento en `ion` | Contrato inicial |
| --- | --- | --- |
| `AcknowledgeBillToPartyMaster` | `ProcessAcknowledgeBillToPartyMaster` | `PartyIDs/ID`, forma de pago, moneda y fecha efectiva |
| `AcknowledgeContactMaster` | `ProcessAcknowledgeContactMaster` | `IDs/ID`, confirmado por la muestra recibida |
| `AcknowledgeCustomerPartyMaster` | `ProcessAcknowledgeCustomerPartyMaster` | `PartyIDs/ID`, confirmado por la muestra recibida |
| `AcknowledgePayFromPartyMaster` | `ProcessAcknowledgePayFromPartyMaster` | `PartyIDs/ID`, confirmado por la muestra recibida |
| `AcknowledgeShipToPartyMaster` | `ProcessAcknowledgeShipToPartyMaster` | `PartyIDs/ID`, confirmado por la muestra recibida |
| `AcknowledgeSalesOrder` | `ProcessAcknowledgeSalesOrder` | `SalesOrderHeader/DocumentID/ID`; referencia del cliente, ubicación y líneas |

El nombre confirmado es `PayFromPartyMaster`, con `Party` en mayúscula. Solo se admite esa escritura; el noun del paso debe coincidir exactamente con el del XML recibido, incluidas las mayúsculas.

Cada procesador recibe el XML, el JSON del paso y el rol por defecto. Devuelve un XML interno `Results` y, si no puede interpretar su contrato, un código y descripción de problema. No abre transacciones, no escribe en las tablas del conector, no completa pasos ni envía BODs. La llamada normal siempre pasa por el coordinador, después de validar y correlacionar el mensaje.

Los identificadores se devuelven con la forma `<Results><Result role="SalesOrderNumber" entityId="500122843" accountingEntityId="100" logicalId="..."/></Results>`. Es el contrato interno normalizado, no el XML original de LN. Puede haber varios identificadores con distintos roles y un elemento opcional `Details` cuyo atributo `json` contiene los datos adicionales. `SaveAcknowledgmentResults` valida todo el conjunto antes de persistir nada.

Los cinco procesadores de interlocutores reutilizan `ExtractAcknowledgmentEntityIds` para sus contenedores directos. Facturación añade sus campos específicos y `SalesOrder` tiene su propio lector de estructura anidada; los cinco admiten un contenedor directo explícito como override, pero esa configuración no sustituye el contrato anidado de pedido. Los rechazos también se enrutan a su procedimiento y no necesitan IDs de éxito; el coordinador aplica el rechazo sin guardar resultados ni datos adicionales de aceptación.

Para actualizar una instalación que ya tenga el receptor, aplicar primero `027` para ampliar `WorkflowStep`, reaplicar el `024` completo y ejecutar las comprobaciones manuales actualizadas. No hay que recrear el trigger o las colas. El `026` comprueba también que existan los helpers y los seis procesadores antes de habilitar el receptor. El [nuevo plan de siete pasos](CreacionWorkflow.md) registra `NextStepReady` para la acción local tras PayFrom, pero todavía no la ejecuta.

## Resultados funcionales

| Situación | Resultado |
| --- | --- |
| `Accepted` válido | Guarda referencias LN, aplica la respuesta y completa el paso |
| `Modified` permitido por el paso | Mismo avance, sujeto a obtener las referencias requeridas |
| `Modified` no permitido | `Message.Failed`, evento `ResponseNeedsContract`; no completa el paso |
| `Rejected` válido | Aplica el rechazo, marca paso y workflow como `Rejected`, conserva el XML y no avanza |
| Respuesta ya aplicada al mismo envío | `Duplicate`; no vuelve a generar eventos de avance ni resultados |
| Respuesta de un intento antiguo o estado distinto | `Late`; no modifica el resultado actual |
| Sin envío registrado | `Unmatched`; queda archivada para correlación posterior |
| XML, tenant, estructura u origen inválidos | `Invalid`; el paso no cambia |
| Tipo fuera de la lista admitida, incluido `ConfirmBOD` | `Ignored` con `UnsupportedResponse`; conserva el mensaje y requiere un parser específico |

`BrokerWorkItem.Completed` significa que se ha atendido el trabajo técnico. No equivale a `Message.Applied`: el procesamiento puede haber clasificado una respuesta como inválida o no correlacionada.

Los errores originales de LN siguen disponibles en el XML archivado. No se inventa todavía una ruta de extracción de su detalle, ni se presupone que `ConfirmBOD` o una falta de respuesta equivalgan a éxito.

## Referencias devueltas por LN

Las muestras reales confirman los seis tipos. Los procedimientos conservan el valor `ID`, su `accountingEntity` y su `lid`; los interlocutores usan `StepCode` como rol y el pedido usa `SalesOrderNumber`:

| Muestra recibida | Ruta bajo `DataArea` | ID devuelto | Compañía |
| --- | --- | --- | --- |
| [ContactMaster](Ejemplos/AcknowledgeContactMaster.xml) | `ContactMaster/IDs/ID` | `700112702` | `100` |
| [CustomerPartyMaster](Ejemplos/AcknowledgeCustomerPartyMaster.xml) | `CustomerPartyMaster/PartyIDs/ID` | `206728` | `100` |
| [ShipToPartyMaster](Ejemplos/AcknowledgeShipToPartyMaster.xml) | `ShipToPartyMaster/PartyIDs/ID` | `206728` | `100` |
| [BillToPartyMaster](Ejemplos/AcknowledgeBillToPartyMaster.xml) | `BillToPartyMaster/PartyIDs/ID` | `206728` | `100` |
| [PayFromPartyMaster](Ejemplos/AcknowledgePayFromPartyMaster.xml) | `PayFromPartyMaster/PartyIDs/ID` | `206728` | `100` |
| [SalesOrder](Ejemplos/AcknowledgeSalesOrder.xml) | `SalesOrder/SalesOrderHeader/DocumentID/ID` | `500122843` | `100` |

Los seis documentos usan `Accepted`, tenant `shpwr` y el mismo emisor LN. En estas muestras cliente, envío, facturación y pagador devuelven el mismo ID, pero se conservan como resultados de pasos distintos, cada uno correlacionado con su BOD original. El contacto tiene un ID diferente. Estas rutas funcionan por defecto sin configurar JSON.

`SalesOrder` exige un único `SalesOrderHeader/DocumentID/ID`. Su número se conserva en `StepResult.EntityId` como texto, sin conversión numérica ni pérdida de ceros iniciales. Una respuesta positiva que solo contenga `AlternateDocumentID` no completa el paso, aunque haya una referencia de cliente válida.

Los siguientes datos se guardan en `WorkflowEvent.Details`, en un evento `AcknowledgmentDetails` asociado al mismo paso y mensaje. No se añaden columnas ni tablas para esta ampliación:

| Respuesta | Campo JSON | Valor de la muestra |
| --- | --- | --- |
| BillToPartyMaster | `paymentMethodCode` | `216` |
| BillToPartyMaster | `currencyCode` | `EUR` |
| BillToPartyMaster | `effectiveDateTime` | `2026-03-29T23:20:37Z` |
| SalesOrder | `locationId` | `D_HW3000` |
| SalesOrder | `customerOrderReference` | `4310822` |
| SalesOrder | `lines[].lineNumber` | `2`, `4`, `6`, `8`, `10` |
| SalesOrder | `lines[].alternateLineNumber` | `null` en las cinco líneas |

La referencia `4310822` procede exclusivamente de `AlternateDocumentID` con `schemeName="Customer"`; no es el número LN ni se vincula automáticamente a un pedido eBay. Las líneas se conservan como datos devueltos por LN: al estar vacíos los números alternativos, la muestra no establece una correspondencia con líneas del marketplace ni autoriza una renumeración. No se depende del orden del array para correlacionarlas.

La fecha efectiva externa se conserva literalmente, incluido `Z` y su fecha de marzo. No se cambia a abril por la fecha de creación del BOD ni se utiliza como fecha local del workflow. Las propiedades opcionales ausentes se expresan como `null`; si facturación no contiene ninguno de sus tres campos adicionales, no genera ese evento. Los números y códigos se conservan como texto.

El JSON se genera con `FOR JSON PATH`; `JSON_QUERY` incorpora las líneas como array, no como texto escapado. [JSON_QUERY y FOR JSON](https://learn.microsoft.com/en-us/sql/t-sql/functions/json-query-transact-sql).

Si `RequireEntityResult = 1` y faltan IDs o la ruta está pendiente, la respuesta queda como `Failed`, se registra `ResponseNeedsContract` y no se completa el paso. No se supone que `ContactMaster` tenga la misma estructura que `ShipToPartyMaster`.

## Paso siguiente y finalización

Una respuesta positiva guarda resultados, marca `Message.Applied` y completa el paso en la misma transacción.

1. Si todos los pasos están completados, marca el workflow como `Completed` y registra `WorkflowCompleted`.
2. Si queda otro paso `Pending`, registra `NextStepReady` para el de menor número y conserva el workflow como `Running`.
3. En esta fase no se escribe en `COR_OUTBOX_ENTRY`: falta definir cómo generar el nuevo XML a partir de los datos de entrada y los IDs devueltos por LN.

El objetivo final sigue siendo confirmar el paso y publicar el siguiente BOD de forma atómica. Antes de habilitar esa publicación se incorporará el generador al avance transaccional; el evento actual es un punto de continuación visible, no una cola automática de envíos ya implementada.

## Errores técnicos y conservación

El lector de trabajo limita su ejecución a una sesión mediante un application lock. En una excepción técnica revierte la recepción y sus cambios funcionales; después, en otra transacción, conserva el fallo y aumenta los contadores. Así los contadores no desaparecen con el rollback que intentan diagnosticar.

Después de un máximo de tres fallos se consume el sobre de la cola, se conserva en `BrokerFailure` y se dejan los work items afectados en `Quarantined`. Sus BODs no se eliminan. El límite es inferior a los cinco rollbacks que pueden deshabilitar una cola por mensajes problemáticos. [Tratamiento de mensajes problemáticos](https://learn.microsoft.com/en-us/sql/database-engine/service-broker/handling-poison-messages).

El lote del sobre se procesa atómicamente. Un fallo técnico puede hacer repetir el lote; las respuestas de negocio inválidas o rechazadas se clasifican normalmente y no provocan ese rollback. Si falla la propia infraestructura de diagnóstico o recuperación, el error se propaga y requiere intervención; no se afirma recuperación automática ante cualquier fallo del motor.

`BrokerFailure` conserva también errores de Broker y tipos de eventos de control no soportados. Los temporizadores de respuesta y su efecto sobre el workflow todavía no se implementan ni se programan en esta fase.

## Cabeceras y campos del conector

Se copian las cabeceras disponibles al procesar, comprobando que la fila original conserva los mismos bytes y tenant para no asociar cabeceras a un `C_ID` reutilizado. Se mantiene `HeadersCaptureStatus = Pending`: ver algunas cabeceras no demuestra que hayan llegado todas.

Todavía hay que definir la captura de cabeceras que lleguen después y la retención del conector. Ningún procedimiento modifica `C_WAS_PROCESSED`; su contrato sigue pendiente de confirmación. Los defaults locales propios no reinterpretan la fecha externa `C_CREATED_DATE_TIME`.

## Consulta y captura manual

La vista `ion.InboxProcessingStatus` muestra resultado de la recepción, correlación, errores y estado técnico. `ion.BrokerFailure` permite investigar fallos de sobres y colas. Los workflows pendientes del generador se identifican mediante eventos `NextStepReady` y pasos `Pending`.

`ion.CaptureExistingInboxEntry` permite archivar y notificar una fila concreta que todavía esté en inbox, por ejemplo para revisar la muestra `86036`. Se ejecuta sin una transacción exterior. No se capturan automáticamente todos los mensajes históricos. Recapturar genera otra recepción archivada; el procesador evita aplicar dos veces una respuesta a un mismo envío. Sin un envío propio registrado, la muestra seguirá siendo `Unmatched`, que es el resultado esperado.

## Comprobaciones preparadas

El script manual comprueba una aceptación y sus referencias, preparación del siguiente paso, duplicidad, rechazo, XML inválido, emisor o tenant inesperados, BOD original desconocido, referencias ausentes, política de `Modified`, respuesta tardía, namespace Infor, codificación y finalización del último paso. Se ejecuta sin una transacción exterior; sus filas se revierten y no se envía ningún BOD de prueba a ION.

Comprueba también el contrato de clasificación del lector: `Accepted`, `Modified` y `Rejected` con envoltura correcta devuelven `Valid` sin problema; una entrada XML nula devuelve `Invalid` y un tipo no soportado devuelve `Ignored`.

Incluye además los defaults de los cinco interlocutores, conservación de ceros iniciales en números de pedido, detención de `SalesOrder` sin número LN y rechazo de tipos no soportados. Usa los XML completos de facturación y pedido con sus BODID sustituidos por la correlación sintética; comprueba sus campos adicionales, las cinco líneas, duplicidad sin repetir detalles, namespace Infor y rechazo sin exigir número de pedido. También comprueba que un JSON adicional inválido no produzca persistencia parcial.

La prueba de arrays usa `OPENJSON` y requiere compatibilidad de base de datos de al menos `130`; el script la comprueba y no la cambia. Todos los fixtures propios se revierten, sin publicar en ION ni leer los archivos de muestra desde SQL Server.

Desde el agente solo se comprueban sintaxis y estructura de scripts y documentos. El analizador no verifica XQuery en el motor, permisos, activación ni comportamiento real de transacciones. Las comprobaciones manuales y la integración con ION siguen pendientes de ejecución por el usuario.

## Información necesaria para la publicación automática

1. Plantillas o procedimientos reales que generen cada BOD, y datos que necesitan del paso anterior.
2. Cabeceras requeridas para publicar en outbox y semántica de `C_LOGICAL_ID` y `C_WAS_PROCESSED`.
3. Reglas de uso de los resultados adicionales y correspondencia de las líneas con el origen; las seis respuestas positivas ya tienen muestras.
4. Una respuesta real de `ConfirmBOD` y un rechazo con detalle para completar sus parsers.
5. Política de `Modified`, tiempos de espera, conciliación y reanudación.
