# Modelo DDL del flujo de ION

Fecha: 2026-10-05. Estado: propuesta inicial de estructura para SQL Server 2019 Standard, con sintaxis comprobada localmente y pendiente de validación y ejecución manual en SQL Server.

El modelo da soporte al flujo explicado en [Integración con ION](IntegracionION.md): registrar una operación, publicar un BOD, conservar su respuesta, completar el paso y publicar el siguiente. Los scripts base `022` y `023` incluyen las tablas, la infraestructura de Service Broker y dos procedimientos de activación vacíos; por sí solos no procesan respuestas ni publican BODs.

Los scripts posteriores `024` a `026` desarrollan la [primera fase de procesamiento](ProcesamientoInbox.md): recepción y avance de estado, con una tabla adicional `BrokerFailure` para diagnóstico. La publicación automática y los temporizadores funcionales siguen pendientes; el `023` conserva su función de preparar la infraestructura sin sobrescribir implementaciones posteriores.

## Scripts preparados

1. [022_CreateIonWorkflowTables.sql](../../Database/DDL/022_CreateIonWorkflowTables.sql): esquema `ion`, siete tablas, relaciones, estados e índices.
2. [023_CreateIonServiceBroker.sql](../../Database/DDL/023_CreateIonServiceBroker.sql): tipo de mensaje interno, contrato, dos procedimientos de activación vacíos, dos colas, dos servicios y rutas locales.

El primer script depende del tipo `[ebay].[fechaLocal]` definido en [002_CreateTypes.sql](../../Database/DDL/002_CreateTypes.sql). No necesita modificar ni recrear las tablas `COR_*`. El segundo depende del primero. Ambos seleccionan la base de datos `EBAY`, siguiendo los scripts del repositorio.

Los scripts crean objetos ausentes dentro de una transacción. Son una base inicial, no un sistema de migraciones: no actualizan las definiciones de tablas, servicios ni procedimientos que ya existan. Como excepción explícita, `023` configura la activación deshabilitada de nuestras colas si ya existen pero todavía no tienen procedimiento de activación asociado.

## Tablas y relaciones

```mermaid
erDiagram
    Workflow ||--o{ WorkflowStep : contains
    WorkflowStep o|--o{ Message : identifies
    Message o|--o{ Message : answers
    Message ||--o{ MessageHeader : preserves
    Message ||--o{ StepResult : returns
    Workflow ||--o{ WorkflowEvent : records
    Message ||--o{ BrokerWorkItem : schedules
```

Una recepción puede existir inicialmente sin workflow ni paso porque el trigger todavía no ha interpretado su XML. Los eventos técnicos y errores de esas recepciones se conservan en `Message` y `BrokerWorkItem` hasta que se puedan correlacionar.

| Tabla | Qué representa | Campos principales |
| --- | --- | --- |
| `ion.Workflow` | Crear un cliente o importar un pedido completo | `PublicId`, `TenantId`, `WorkflowType`, `RequestKey`, `Status`, `InputData` |
| `ion.WorkflowStep` | Un paso concreto de esa operación | `StepNumber`, `StepCode`, `StepType`, `LocalProcedureCode`, `BodNoun`, verbos, emisor esperado, `Status`, `CurrentAttemptNumber` |
| `ion.Message` | Cada envío o recepción individual | Dirección, `BodId`, `OriginalBodId`, `ReplyToMessageId`, intento, binario y resultado |
| `ion.MessageHeader` | Cabeceras archivadas de un mensaje | `MessageId`, número, clave, valor y referencia original |
| `ion.StepResult` | Identificadores devueltos por LN | Paso, mensaje de origen, rol, `EntityId`, compañía y logical ID |
| `ion.WorkflowEvent` | Historial funcional del proceso | Tipo de evento, paso, mensaje, estados anterior y nuevo, detalles |
| `ion.BrokerWorkItem` | Trabajo técnico pendiente o ya atendido | Tipo, mensaje, estado, contador de intentos y conversación |

Los IDs `bigint` de estas tablas pertenecen a EBAY V2. No son los IDs funcionales de LN, ni los `C_ID` del conector.

### Workflow

`WorkflowType` permite distinguir operaciones, por ejemplo `CreateCustomer` e `ImportOrder`, sin fijar esa lista en el DDL. `RequestKey` es una clave estable de idempotencia elegida por la aplicación, con un máximo de 128 caracteres. La combinación tenant, tipo y clave es única, incluso si la operación anterior falló: una reanudación mantiene el mismo workflow.

`InputData` contiene una instantánea JSON de los datos necesarios. No es el BOD enviado. `SourceReference` permite conservar una referencia al pedido u origen sin introducir una FK al modelo de pedidos cuya retención puede ser diferente.

Estados: `Draft`, `Running`, `Completed`, `Rejected`, `TimedOut`, `Failed` y `Cancelled`. `PublicId` permite identificar la operación desde la aplicación; `Version` es un `rowversion` para control de concurrencia, no una fecha.

### WorkflowStep

El modelo inicial es secuencial. El siguiente paso es el de menor `StepNumber` que pueda ejecutarse tras confirmar los anteriores; esa decisión corresponde al orquestador. No se presupone que los números sean consecutivos ni se fija una plantilla universal de cliente en el DDL.

Estados: `Pending`, `WaitingForResponse`, `Completed`, `Rejected`, `TimedOut`, `Failed` y `Cancelled`. Un índice único filtrado impide que un workflow tenga dos pasos en `WaitingForResponse` a la vez.

Cada paso `Bod` configura noun, verbo de solicitud, verbo esperado y emisor esperado. `ResponseTimeoutSeconds` es obligatorio para ese tipo y no tiene un plazo arbitrario por defecto. `AcceptModified` y `RequireEntityResult` expresan la política de evaluación. El tratamiento de `ConfirmBOD` será transversal y no queda excluido por el verbo esperado.

La extensión `027` añade `StepType = Bod | LocalProcedure` y `LocalProcedureCode`. Un paso local conserva un código lógico de acción y no tiene noun, verbos, emisor ni timeout BOD; no espera un acknowledgment. El [procedimiento de creación `028`](CreacionWorkflow.md) prepara seis pasos BOD y una notificación local entre PayFrom y SalesOrder. No implementa todavía el ejecutor local ni la publicación de mensajes.

`CurrentAttemptNumber` empieza en cero y se incrementa al publicar un envío nuevo. Los datos específicos del paso pueden conservarse en `InputData`; las referencias devueltas por LN se obtienen de `StepResult` al construir los pasos posteriores.

### Message y MessageHeader

Un envío `Outbound` está vinculado a un workflow y paso, y tiene `BodId` e intento. Una recepción `Inbound` puede capturarse sin esos vínculos y sin haber extraído todavía sus identificadores.

La captura admite también binarios vacíos y tenants vacíos tal como permiten las columnas del conector. Su validación corresponde al procesador; rechazarlos en la tabla de archivo podría hacer fallar el trigger y deshacer la escritura de ION. Un envío propio sí pertenece a un workflow cuyo tenant no puede estar vacío.

`OriginalBodId` se extrae del XML recibido. Después de correlacionar, `ReplyToMessageId` apunta al envío concreto y `AttemptNumber` permite registrar el intento al que corresponde la respuesta. El procedimiento debe verificar que el mensaje referenciado es un envío y que el intento coincide; las FK comprueban pertenencia al paso y tenant, no toda la semántica del diálogo.

1. Los envíos tienen estados `Prepared` y `Published`. `Published` significa publicado en outbox, no confirmado por LN.
2. Las recepciones tienen estados `Pending`, `Applied`, `Duplicate`, `Unmatched`, `Late`, `Ignored`, `Invalid` y `Failed`.
3. `Applied` se reserva para la respuesta funcional terminal aplicada a un intento, sea positiva o negativa. Un índice permite una sola respuesta `Applied` por envío. Respuestas informativas adicionales se clasifican sin aplicar un segundo resultado terminal.
4. El mismo BODID puede aparecer en el envío y su respuesta. La unicidad del BODID por tenant se exige solo a los envíos, no a todas las filas.
5. Cada nuevo intento de publicación utiliza un BODID nuevo en este modelo. Antes de reenviar una creación hay que conciliar el resultado desconocido en LN. Los intentos técnicos de interpretar una respuesta no generan un nuevo envío.
6. El binario exacto se almacena en `Payload`. El hash opcional puede ayudar en el diagnóstico, pero no se trata como prueba suficiente de duplicidad funcional.
7. Las referencias `ConnectorEntryId` y `ConnectorHeaderId` no tienen FK a `COR_*`: la limpieza de ION no elimina el archivo propio. Los IDs del conector pueden valer cero.
8. Se admite repetir una clave de cabecera, como permite el contrato recibido. `HeaderNumber` distingue sus filas dentro del mensaje.
9. `HeadersCaptureStatus` distingue captura pendiente, completa o no requerida. La regla para declarar una recepción completa sigue pendiente del contrato real.

`ConnectorCreatedDateTime`, `ConnectorWasProcessed` y `ConnectorLogicalId` son copias de valores recibidos o publicados, no interpretaciones de su semántica ni estados propios. La fecha del conector se conserva sin atribuirle una zona que todavía no conocemos.

### StepResult y WorkflowEvent

`StepResult` permite conservar varios identificadores por respuesta. Por ejemplo, la muestra real de `ShipToPartyMaster` devuelve `EntityId = 279911`, compañía `100` y el `lid` asociado. El identificador se almacena como texto, no como entero, para admitir ceros iniciales y otros formatos de negocio.

`ResultRole` indica para qué se utiliza una referencia en los siguientes BODs. La ruta de extracción y el rol de cada tipo de resultado se definirán por noun. La FK exige que el mensaje y el resultado pertenezcan al mismo paso; el procesador verifica además el resultado funcional.

`WorkflowEvent` registra los cambios y sus motivos. Las FK evitan enlazar un evento con un paso o mensaje de otro proceso. Los errores originales de LN pueden conservarse literalmente; los mensajes propios que se muestren a usuarios se redactarán en alemán.

El procesamiento de `024` usa `ResultRole = SalesOrderNumber` para el número LN devuelto por `SalesOrderHeader/DocumentID/ID`. Ubicación, referencia de cliente, líneas del pedido y datos de facturación se conservan como JSON en `WorkflowEvent.Details`, mediante el evento `AcknowledgmentDetails`. Esta separación aprovecha el modelo existente sin añadir columnas; las [rutas y muestras confirmadas](ProcesamientoInbox.md) describen su contrato.

### BrokerWorkItem

Esta tabla desarrolla el seguimiento técnico del trabajo, que la cola por sí sola no proporciona una vez consumido el evento.

1. `InboxReceived` referencia la copia de una recepción pendiente de analizar.
2. `ResponseTimeout` referencia el envío concreto cuyo plazo se está vigilando, no solamente el paso. Así un temporizador antiguo no afecta a un nuevo intento.
3. Un mensaje puede tener como máximo un work item de cada tipo. Reintentar el procesamiento reutiliza ese registro.
4. `AttemptCount` y `MaxAttemptCount` cuentan intentos técnicos, no creaciones de objetos en LN. El límite es obligatorio y aún debe fijarse operativamente.
5. `ConversationHandle` relaciona el trabajo con la conversación de Broker cuando corresponde. Reabrir una conversación no borra el historial funcional de mensajes y eventos.
6. Estados: `Pending`, `Processing`, `Completed`, `Failed`, `Quarantined` y `Cancelled`.

La tabla no implementa por sí sola reintentos ni evita una cola deshabilitada por errores repetidos. Los procedimientos futuros deberán persistir los fallos de forma recuperable y manejar transacciones inutilizables; no basta con guardar un contador dentro de una transacción que finalmente se revierte.

## Ejemplo de creación de cliente

Este recorrido es ilustrativo; no se insertan datos de ejemplo en los scripts y los nombres exactos de BOD y dependencias siguen pendientes.

| Momento | Qué se guarda |
| --- | --- |
| Preparación | Un `Workflow` y pasos para contacto, cliente y direcciones; los pasos empiezan en `Pending` |
| Envío de contacto | Un `Message` saliente, intento 1, sus cabeceras y publicación en outbox; el paso cambia a `WaitingForResponse` |
| Vigilancia | Un `BrokerWorkItem` de tipo `ResponseTimeout` enlazado a ese envío |
| Llegada de respuesta | Un `Message` entrante con el binario original y un work item `InboxReceived`; todavía pueden carecer de correlación interpretada |
| Confirmación de contacto | Se enlaza la respuesta al envío, se marca `Applied`, se guardan resultados y eventos, se completa el paso y se atiende el work item |
| Siguiente envío | En esa misma transacción se publica `CustomerPartyMaster`, con copia propia y sus cabeceras, y se deja su paso esperando respuesta |
| Rechazo | Se conserva la respuesta terminal y se detiene el proceso sin publicar el siguiente paso |

Al completar un paso, el temporizador asociado se cancela o su evento posterior se reconoce como obsoleto. El cierre de las conversaciones debe implementarse expresamente.

## Objetos de Service Broker

| Objeto | Nombre o función |
| --- | --- |
| Tipo de mensaje | `EBAY.ION.WorkItem`, validado como XML bien formado |
| Contrato | `EBAY.ION.WorkContract`, mensaje enviado por el iniciador |
| Cola de trabajo | `ion.WorkQueue`, para eventos internos que procesará el orquestador |
| Procesador de trabajo | `ion.ProcessWorkQueue`, inicialmente vacío |
| Servicio de trabajo | `EBAY.ION.WorkService` |
| Cola de control | `ion.ControlQueue`, para eventos del extremo iniciador y temporizadores locales |
| Procesador de control | `ion.ProcessControlQueue`, inicialmente vacío |
| Servicio de control | `EBAY.ION.ControlService` |
| Rutas | `IonWorkLocalRoute` e `IonControlLocalRoute`, con dirección `LOCAL` |

El mensaje interno será un pequeño sobre como `<IonWorkItem id="123"/>`; el BOD real está archivado en `Message`. El XML bien formado no basta para validar ese sobre: el procesador deberá comprobar su estructura e identificador.

Desde el 2026-10-06, los nombres propios de mensajes, contratos y servicios usan puntos en lugar de barras. En el DDL se delimitan como un único identificador, por ejemplo `[EBAY.ION.WorkService]`; los puntos forman parte del nombre y no indican esquema o base de datos. [Nombres de servicios de Broker](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-service-transact-sql).

Este cambio actualiza los scripts iniciales; no renombra objetos que ya se hayan desplegado con la nomenclatura anterior.

Ambas colas se crean disponibles, con una configuración completa de `ACTIVATION`: `STATUS = OFF`, su `PROCEDURE_NAME`, `MAX_QUEUE_READERS = 1` y `EXECUTE AS OWNER`. Los dos procedimientos existen desde esta fase, pero solo contienen `SET NOCOUNT ON` y `RETURN`, además de comentarios sobre su futura función. Así se puede leer y reutilizar la estructura completa de `023` antes de implementar el procesamiento. [Configuración de colas y activación](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-queue-transact-sql).

La activación debe permanecer deshabilitada mientras los procedimientos estén vacíos: todavía no reciben mensajes ni procesan respuestas o temporizadores. Antes de activar el flujo se implementarán el trigger, los procesadores de trabajo y control, los temporizadores y el manejo de `EndDialog`, `Error` y `DialogTimer`. La identidad `OWNER` es la configuración inicial; los permisos y la identidad final se revisarán antes de poner el flujo en marcha.

`023` se puede volver a ejecutar para enlazar los procedimientos a colas creadas con la versión sin `ACTIVATION`, siempre que todavía no tengan un procedimiento asociado. Si ya tienen configuración de activación, se conserva, igual que el cuerpo de cualquier procedimiento existente. Las futuras implementaciones se incorporarán mediante `ALTER PROCEDURE` en sus propios scripts; reaplicar `023` no las sustituye por los cuerpos vacíos. El script no habilita ni reinicia Broker en la base de datos y no genera mensajes.

## Fechas y retención

Los campos internos usan `[ebay].[fechaLocal]`, basado en `datetime2(7)`. Los defaults convierten explícitamente la hora actual a `W. Europe Standard Time`, la zona Windows correspondiente a Berlín, antes de guardar la hora local. No dependen de que el servidor tenga configurada esa zona. [Conversión de zona horaria](https://learn.microsoft.com/en-us/sql/t-sql/queries/at-time-zone-transact-sql).

El XML conserva sus fechas externas originales. No se imponen comparaciones cronológicas entre campos locales que puedan fallar durante el retroceso del horario de verano. Los plazos efectivos deberán programarse en segundos con los temporizadores; `ResponseDueAtLocal` sirve para operación y consulta, no sustituye esa lógica.

`RetentionUntilLocal` es nullable porque todavía no se han acordado plazos. No hay borrados en cascada entre tablas propias ni procedimientos de limpieza en este entregable. La conservación y eliminación deberán coordinar workflow, mensajes, cabeceras, resultados y work items sin perder procesos abiertos.

## Qué garantiza el DDL y qué requiere procedimientos

El DDL garantiza unicidad de la operación por clave, número y código de paso por proceso, pertenencia de mensajes al tenant y paso indicados, unicidad de cada envío e intento, un paso esperando respuesta por workflow y una respuesta terminal aplicada por envío. También define estados permitidos y relaciones del historial.

Los procedimientos deberán garantizar el orden de pasos, la coincidencia de intento actual, la validación del XML, la política por BOD, la captura completa de cabeceras, las transiciones de estado y las transacciones de publicación y avance. Una tabla con estados y FK no ejecuta por sí sola el flujo.

La generación de `ContactMaster`, `CustomerPartyMaster`, direcciones y pedido necesita plantillas y datos reales. No se ha fijado una política nueva de creación o actualización de clientes, ni se modifica todavía `EfaImportStatus` del modelo de pedidos.

## Verificación realizada

1. Los dos scripts se analizan localmente con `TSql150Parser` de Microsoft ScriptDom, correspondiente a SQL Server 2019.
2. Se revisan estructura, relaciones, índices y enlaces de documentación sin abrir conexiones a base de datos.
3. La comprobación sintáctica no verifica resolución de objetos y tipos, permisos, configuración de Broker ni comportamiento transaccional en el motor.
4. La ejecución, comprobación semántica y pruebas de integración corresponden al usuario y siguen pendientes.

El 2026-10-06, el usuario informó de errores `Msg 102` al ejecutar `023` en las dos definiciones de cola. La cláusula original `ACTIVATION (STATUS = OFF)` estaba incompleta y ScriptDom no detectó el problema del motor. La versión actual incluye los dos procedimientos vacíos solicitados por el usuario y todos los parámetros de activación, con `STATUS = OFF`. La ejecución de esta versión en SQL Server sigue pendiente de confirmación del usuario.
