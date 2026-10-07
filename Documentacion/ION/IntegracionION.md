# Integración con ION para importar pedidos en EfA

Fecha de documentación: 2026-10-05.

Este documento recoge el diseño conversado para intercambiar BODs con ION y crear pedidos de venta, llamados internamente `VKAuftrag`, en EfA / Infor LN 6.7. La dirección elegida es un flujo asíncrono persistido en SQL Server 2019 Standard, con trigger mínimo, Service Broker y procedimiento activado. La implementación y el contrato completo de mensajes siguen pendientes.

El [contrato de tablas recibido](ContratoTablas.md) conserva las definiciones de las cuatro tablas compartidas. El ejemplo real de respuesta decodificada se incluye en este documento.

El [modelo DDL inicial](ModeloDDL.md) desarrolla esta propuesta en scripts de tablas e infraestructura de Service Broker. Su sintaxis se comprueba localmente; la ejecución manual y las pruebas contra SQL Server siguen pendientes.

La [fase de procesamiento de inbox](ProcesamientoInbox.md) incorpora captura, correlación y avance del estado del paso. La publicación del siguiente BOD sigue pendiente de plantillas y contrato de cabeceras; actualmente se registra `NextStepReady`.

Las muestras adicionales recibidas el 2026-10-06 confirman los seis tipos previstos: [ContactMaster](Ejemplos/AcknowledgeContactMaster.xml), [CustomerPartyMaster](Ejemplos/AcknowledgeCustomerPartyMaster.xml), [ShipToPartyMaster](Ejemplos/AcknowledgeShipToPartyMaster.xml), [BillToPartyMaster](Ejemplos/AcknowledgeBillToPartyMaster.xml), [PayFromPartyMaster](Ejemplos/AcknowledgePayFromPartyMaster.xml) y [SalesOrder](Ejemplos/AcknowledgeSalesOrder.xml). El contacto usa `IDs/ID`; los otros interlocutores, `PartyIDs/ID`; el pedido, `SalesOrderHeader/DocumentID/ID`. `024` incorpora sus lectores y conserva los datos adicionales de facturación y pedido en eventos JSON, según el [contrato de procesamiento](ProcesamientoInbox.md).

## Alcance y hechos confirmados

1. ION es el componente del ERP utilizado para importar BODs, es decir, documentos XML de negocio.
2. EBAY V2 e ION comparten tablas en la base de datos de EBAY V2.
3. La dirección confirmada es: EBAY V2 publica solicitudes en `dbo.COR_OUTBOX_ENTRY` e ION deposita respuestas en `dbo.COR_INBOX_ENTRY`. Sus cabeceras se almacenan en `COR_OUTBOX_HEADERS` y `COR_INBOX_HEADERS`, respectivamente.
4. El usuario ha indicado que ION borra las entradas de `COR_OUTBOX_ENTRY`. No se dispone de una muestra de envío procedente de esa tabla.
5. El servidor es SQL Server 2019 Standard.
6. El usuario ha elegido trigger mínimo, Service Broker y procedimiento activado frente al sondeo periódico con SQL Server Agent.
7. Para crear un pedido es necesario preparar antes los objetos relacionados. Se han identificado `ContactMaster`, `CustomerPartyMaster`, `ShipToPartyMaster`, `BillToPartyMaster`, `PayFromPartyMaster` y el noun de pedido `SalesOrder`.
8. Cada paso debe evaluar la respuesta del anterior antes de enviar el siguiente BOD. Un rechazo debe detener la cadena afectada y registrar el problema.
9. Se han preparado scripts DDL del modelo propio y de Service Broker. El usuario ha intentado ejecutar `023` y ha comunicado errores de sintaxis, corregidos en el script. `023` conserva los procedimientos vacíos de preparación; `024` incorpora sus implementaciones de recepción y `025` el trigger inicialmente deshabilitado. La generación y publicación del siguiente BOD están pendientes. No se ha conectado el agente a ninguna base de datos.

Las respuestas facilitadas ilustran `ContactMaster → CustomerPartyMaster → ShipToPartyMaster → BillToPartyMaster → PayFromPartyMaster → SalesOrder`. No establecen por sí solas las dependencias obligatorias de LN. Falta confirmar las solicitudes, sus verbos y plantillas, las referencias necesarias y el orden definitivo.

## Restricciones del proyecto

1. No conectar a ninguna base de datos para desarrollar o validar esta funcionalidad.
2. Preparar futuros cambios de base de datos exclusivamente como scripts para revisión y ejecución manual por el usuario.
3. Registrar las fechas internas en hora local Europe/Berlin, sin nombres ni defaults UTC.
4. Preservar el contenido original de los mensajes externos, incluidas sus fechas y declaraciones de codificación.
5. Mantener los identificadores y comentarios de código en inglés; redactar mensajes visibles para usuarios finales en alemán.

## Arquitectura elegida

ION continuará utilizando las tablas compartidas existentes. Service Broker se utilizará internamente en EBAY V2 para notificar y ejecutar trabajo pendiente; ION no necesita convertirse en un participante de Service Broker para este diseño.

```mermaid
flowchart TD
    A[Procedimiento de inicio] --> B[Registrar proceso y primer envío]
    B --> O[COR_OUTBOX_ENTRY y COR_OUTBOX_HEADERS]
    O --> I[ION y LN]
    I --> N[COR_INBOX_ENTRY y COR_INBOX_HEADERS]
    N --> T[Trigger mínimo sobre la entrada]
    T --> M[Conservar recepción binaria propia]
    M --> Q[Notificación en Service Broker]
    Q --> P[Procedimiento activado]
    P --> V{Validar y evaluar respuesta}
    V -->|Correcta y quedan pasos| S[Completar paso y publicar siguiente BOD]
    S --> O
    V -->|Último paso correcto| F[Completar proceso]
    V -->|Rechazo o incidencia| E[Registrar incidencia y detener cadena]
```

El diagrama representa el flujo conceptual. La escritura de entrada y cabeceras por parte de ION puede suceder en transacciones distintas; el trigger sobre la entrada no garantiza por sí solo que las cabeceras estén completas.

### Estado persistido

Se propone un esquema propio, provisionalmente `ion`, separado de las tablas del conector. Los nombres y campos definitivos no están aprobados.

| Objeto propuesto | Responsabilidad |
| --- | --- |
| `Workflow` | Operación completa, referencia al pedido, estado general, datos de partida y fechas locales |
| `WorkflowStep` | Tipo de BOD, dependencia u orden, estado, resultado, plazo e identificadores devueltos por LN |
| `Message` | Cada envío o recepción, binario original, BODID, correlación, intento y referencia a la fila del conector |
| `MessageHeader` | Copia de las cabeceras asociadas a nuestros mensajes |
| `StepResult` | Referencias devueltas por LN, con compañía y origen, para construir los pasos posteriores |
| `WorkflowEvent` | Historial de avances, incidencias, expiraciones y reanudaciones |
| `BrokerWorkItem` | Trabajo técnico de recepción o expiración, con diagnóstico y seguimiento de intentos |

`MessageHeader` desarrolla la necesidad de conservar cabeceras mencionada en la conversación; su existencia como tabla separada es una propuesta de modelado. La cola no sustituye estas tablas ni constituye el historial funcional.

Los estados deberán distinguir, como mínimo, un paso pendiente de envío, uno esperando respuesta, uno confirmado, un rechazo y una espera expirada. También se necesita representar incidencias técnicas o respuestas no correlacionadas. No se han fijado todavía los nombres de los estados ni todas sus transiciones.

### Procedimiento de inicio

1. Recibe los datos del pedido o una referencia inequívoca a los datos almacenados.
2. Comprueba que esa operación no se haya iniciado ya. La referencia al pedido debe impedir cadenas duplicadas por repetición de la llamada.
3. Registra el proceso, sus pasos y los datos necesarios para generar los BODs. Se propone conservar una versión estable de esos datos para que un cambio posterior del pedido no altere silenciosamente una cadena en curso.
4. Genera el primer BOD y registra su identificador de envío.
5. Inserta la entrada en outbox, recupera su `C_ID` e inserta sus cabeceras.
6. Conserva el binario exacto y las cabeceras publicadas, y deja el paso esperando respuesta.
7. Confirma la transacción y devuelve el identificador del proceso.

Registrar el primer envío, actualizar el estado y publicar entrada más cabeceras se hará en una misma transacción corta. El procedimiento termina sin mantener una sesión o transacción abierta mientras ION procesa la solicitud.

### Trigger mínimo de recepción

Se propone un trigger `AFTER INSERT` sobre `dbo.COR_INBOX_ENTRY` que preserve el mensaje recibido en nuestras tablas y envíe una notificación pequeña con el identificador de esa copia a Service Broker.

1. No interpreta el XML ni aplica reglas de negocio.
2. Contempla inserciones de varias filas, no solo una fila por ejecución.
3. Conserva los bytes originales y metadatos disponibles de la entrada.
4. Registra la llegada y envía la notificación dentro de la transacción de ION.
5. Mantiene al mínimo su duración y las operaciones realizadas.

Un fallo del trigger puede deshacer la escritura de ION: el acoplamiento transaccional sigue existiendo aunque la lógica de negocio se ejecute después. Microsoft documenta tanto la [transacción compartida del trigger](https://learn.microsoft.com/en-us/sql/relational-databases/triggers/dml-triggers) como la necesidad de [soportar múltiples filas](https://learn.microsoft.com/en-us/sql/relational-databases/triggers/create-dml-triggers-to-handle-multiple-rows-of-data).

### Service Broker y procedimiento activado

Se necesitan tipos de mensaje internos, contrato, servicios, cola de procesamiento y procedimiento activado. El tratamiento de los mensajes del extremo iniciador y el cierre de conversaciones también formarán parte del diseño; no basta con crear una única cola y olvidarse del ciclo de los diálogos.

1. El procedimiento activado recibe las notificaciones pendientes.
2. Recupera nuestra copia de la respuesta y la interpreta.
3. Localiza el envío original y comprueba tenant, emisor, tipo de BOD y estado esperado.
4. Aplica una única vez el resultado funcional y conserva los identificadores devueltos.
5. Si corresponde, genera y publica el siguiente BOD, incluidas sus cabeceras y copia propia.
6. Registra el avance o incidencia y confirma la transacción.

El procedimiento activado gestionará sus propias transacciones y se ejecutará en una sesión de fondo distinta de la conexión de ION. [Contexto de activación interna](https://learn.microsoft.com/en-us/sql/database-engine/service-broker/internal-activation-context).

Se propone separar recepción de eventos, interpretación de respuestas, orquestación y generación de cada BOD en procedimientos distintos. Para empezar se propone un único lector activado, con protección del estado de cada proceso frente a avances simultáneos. El paralelismo posterior no debe permitir publicar dos veces un siguiente paso.

## Límites transaccionales y recuperación

| Operación | Elementos que deben confirmarse conjuntamente |
| --- | --- |
| Inicio o envío | Registro del envío y su binario, cabeceras propias, actualización del paso, entrada y cabeceras de outbox |
| Recepción por el trigger | Entrada escrita por ION, copia propia de la recepción y notificación a Broker |
| Respuesta válida | Recepción del evento de Broker, marca de respuesta aplicada, actualización del paso, registro de resultado y publicación del siguiente BOD cuando corresponda |

Las operaciones de Broker participan en las transacciones SQL. Si una transacción de procesamiento se revierte, su recepción puede volver a estar disponible; el diseño debe protegerse frente a reaplicaciones. [Mensajería transaccional](https://learn.microsoft.com/en-us/sql/database-engine/service-broker/transactional-messaging).

El estado persistido permite continuar desde el último paso confirmado después de una interrupción. Esto no garantiza por sí solo ejecución única en LN: si LN creó un objeto pero no tenemos su respuesta, reenviar puede duplicarlo. No existe una transacción SQL que abarque toda la cadena y deshaga los objetos ya confirmados por LN.

La eliminación de una fila de outbox indica una actuación del transporte, pero no constituye confirmación funcional. La copia propia de un envío no dependerá de que ION conserve la fila ni tendrá una relación que provoque su borrado en cascada al desaparecer esa fila.

## Contrato de mensajes y cabeceras

### Binario y codificación

`C_XML` es `varbinary(max)`, no una columna de tipo `xml`. Conservaremos ese binario como referencia y lo convertiremos a XML para interpretarlo en el procesador, comprobando que realmente contiene XML sin otro envoltorio.

SQL Server permite interpretar un flujo binario como XML y determinar la codificación a partir de ese flujo. Evitaremos convertir primero a texto suponiendo UTF-8 o UTF-16. La generación de envíos deberá respetar la codificación y declaración que admita el conector. [Creación de instancias XML](https://learn.microsoft.com/en-us/sql/relational-databases/xml/create-instances-of-xml-data).

### Disponibilidad de cabeceras

1. Si ION inserta entrada y cabeceras en la misma transacción, al quedar disponible la notificación el conjunto ya puede leerse confirmado.
2. Si las confirma por separado, la notificación de la entrada puede llegar antes que las cabeceras. Necesitaremos una señal fiable de finalización o conocer cuáles son obligatorias si el procesamiento depende de ellas.
3. Un retraso fijo no garantiza que hayan llegado todas las cabeceras.
4. El ejemplo recibido contiene correlación y resultado en el XML. Si ese patrón se confirma para los demás BODs, el avance funcional podrá basarse en XML sin esperar cabeceras.
5. Aunque no sean necesarias para avanzar, las cabeceras siguen siendo relevantes para transporte, publicación y archivo. Falta definir cómo capturarlas de forma completa si llegan posteriormente.

### Campos cuya semántica sigue pendiente

1. `C_WAS_PROCESSED`: conocemos su tipo y default `0`, pero no los demás valores, quién los establece ni qué obligaciones tiene EBAY V2. Los estados propios no sustituyen el cumplimiento del contrato del conector.
2. `C_LOGICAL_ID`: no se puede deducir su función solo por el nombre; en la muestra es `NULL`. La correlación se extraerá del XML, no se atribuirá a este campo.
3. `C_MESSAGE_PRIORITY`: su default es `4`; falta acordar cómo se utiliza. No representa el orden de los pasos del workflow.
4. `C_CREATED_DATE_TIME`: no tiene default ni información de zona en el tipo SQL. Su zona real y la exigida en envíos deben confirmarse.
5. Cabeceras: no tenemos todavía ejemplos de claves y valores ni reglas sobre obligatoriedad o repetición de claves.

## Correlación e idempotencia

1. Distinguir el identificador del workflow, el del paso y el de cada intento de envío.
2. Guardar el `BODID` del envío original y buscarlo en la respuesta bajo `OriginalApplicationArea`. El identificador de una fila `C_ID` solo da trazabilidad local.
3. Definir el ámbito de unicidad del BODID y verificar tenant y emisor antes de aplicar una respuesta.
4. Comprobar que el tipo de respuesta corresponde al paso que está esperando confirmación.
5. Evitar que una respuesta repetida publique de nuevo el siguiente BOD. La clave definitiva de deduplicación está pendiente; no basta con suponer que un único BODID distingue siempre envío y respuesta.
6. Conservar y clasificar respuestas desconocidas, tardías o fuera del estado esperado, sin avanzar automáticamente una cadena distinta.
7. Guardar los identificadores devueltos junto con su compañía o contexto, no solo como un número aislado.

Si se reutilizan clientes entre pedidos, se necesitará además coordinación por cliente para evitar creaciones simultáneas. La decisión de reutilizar o crear clientes nuevos está pendiente de alinear con la documentación previa de pedidos.

## Resultado funcional y gestión de errores

| Respuesta o situación | Tratamiento propuesto |
| --- | --- |
| `Acknowledge` con `Accepted` | Validar tipo, origen e identificadores necesarios; completar el paso y avanzar |
| `Acknowledge` con `Modified` | Aplicar una regla por tipo de BOD; puede incluir valores asignados o ajustados por LN |
| `Acknowledge` con `Rejected` | Registrar resultado y motivo disponibles; detener la cadena afectada |
| `ConfirmBOD` | Interpretar el contenido y severidad antes de decidir; falta una muestra real |
| XML inválido o respuesta no correlacionada | Conservar la recepción y registrar una incidencia para revisión |
| Error técnico transitorio | Recuperación con intentos acotados, separada del resultado funcional |
| Espera expirada | Registrar la expiración y comprobar el estado antes de decidir un reenvío |

`ConfirmationCode = OnError` no significa que el mensaje recibido sea un error. En el ejemplo, el resultado funcional está en `ResponseExpression/@actionCode` y es `Accepted`. La documentación de LN contempla `Accepted`, `Modified` y `Rejected`, además de respuestas `Confirm`; el comportamiento concreto de cada BOD instalado debe contrastarse con muestras y configuración reales. [BODs de solicitud en LN](https://docs.infor.com/ln/2025.x/en-us/lnesolh/lnstudiointdg/urm1504267851635.html).

Un rechazo de negocio debe registrarse como resultado y consumirse de la cola. No debe provocar un rollback repetido que impida procesar otros mensajes.

Service Broker puede desactivar una cola tras cinco rollbacks de transacciones que reciben mensajes. Se necesita tratamiento de mensajes problemáticos, conservación de la incidencia y supervisión de la cola. La recuperación cuando una transacción queda inutilizable requiere un diseño explícito; no se presupone que cualquier error pueda registrarse y confirmarse dentro de esa misma transacción. [Gestión de mensajes problemáticos](https://learn.microsoft.com/en-us/sql/database-engine/service-broker/handling-poison-messages).

### Plazos y conversaciones

Se propone utilizar temporizadores de Service Broker asociados a los pasos e intentos. Al vencer, un evento comprobará si la respuesta continúa pendiente. Un evento antiguo no debe hacer expirar un paso ya completado o un nuevo intento.

Los temporizadores no reenviarán automáticamente creaciones cuyo resultado en LN sea desconocido. La política concreta de conciliación, reintentos y reanudación se definirá por tipo de BOD.

Los diálogos de notificación y los usados para temporizadores tendrán un ciclo de vida explícito. Ambos extremos deben gestionar los mensajes de sistema y cerrar sus conversaciones. [Diálogos y temporizadores](https://learn.microsoft.com/en-us/sql/database-engine/service-broker/dialog-conversations), [ciclo de las conversaciones](https://learn.microsoft.com/en-us/sql/database-engine/service-broker/creating-service-broker-applications).

## Ejemplo real de respuesta

La muestra facilitada corresponde a esta entrada:

| Columna | Valor recibido |
| --- | --- |
| `C_ID` | `86036` |
| `C_XML` | Binario hexadecimal decodificado como el XML siguiente |
| `C_TENANT_ID` | `shpwr` |
| `C_MESSAGE_PRIORITY` | `4` |
| `C_CREATED_DATE_TIME` | `2026-08-19 07:02:06.513` |
| `C_WAS_PROCESSED` | `0` |
| `C_LOGICAL_ID` | `NULL` |

El [binario hexadecimal original de la muestra](Ejemplos/AcknowledgeShipToPartyMaster.hex) se conserva por separado para poder reconstruir los bytes recibidos. El XML siguiente se muestra con sangrado para lectura; esta representación no sustituye esos bytes y no debe utilizarse como plantilla de un envío.

```xml
<?xml version="1.0"?>
<AcknowledgeShipToPartyMaster>
  <ApplicationArea>
    <Sender>
      <LogicalID>lid://infor.ln.infor_ln_107_100_shpw</LogicalID>
      <ComponentID>erp</ComponentID>
      <ConfirmationCode>OnError</ConfirmationCode>
    </Sender>
    <CreationDateTime>2026-08-19T07:02:06Z</CreationDateTime>
    <BODID>59A53BE7-7A71-4ABF-9318-D3607E050F9A</BODID>
  </ApplicationArea>
  <DataArea>
    <Acknowledge>
      <TenantID>shpwr</TenantID>
      <AccountingEntityID></AccountingEntityID>
      <LocationID></LocationID>
      <OriginalApplicationArea>
        <Sender>
          <LogicalID>lid://infor.stock.shpwr</LogicalID>
          <ComponentID>erp</ComponentID>
          <ConfirmationCode>OnError</ConfirmationCode>
        </Sender>
        <CreationDateTime>2026-08-19T07:02:01.587</CreationDateTime>
        <BODID>59A53BE7-7A71-4ABF-9318-D3607E050F9A</BODID>
      </OriginalApplicationArea>
      <ResponseCriteria>
        <ResponseExpression actionCode="Accepted"/>
      </ResponseCriteria>
    </Acknowledge>
    <ShipToPartyMaster>
      <PartyIDs>
        <ID accountingEntity="100" lid="lid://infor.ln.infor_ln_10_7_100">279911</ID>
      </PartyIDs>
    </ShipToPartyMaster>
  </DataArea>
</AcknowledgeShipToPartyMaster>
```

### Interpretación de la muestra

| Dato | Ruta en el XML | Valor |
| --- | --- | --- |
| Tipo de respuesta | Elemento raíz | `AcknowledgeShipToPartyMaster` |
| Correlación con el envío | `DataArea/Acknowledge/OriginalApplicationArea/BODID` | `59A53BE7-7A71-4ABF-9318-D3607E050F9A` |
| Resultado | `DataArea/Acknowledge/ResponseCriteria/ResponseExpression/@actionCode` | `Accepted` |
| Identificador devuelto | `DataArea/ShipToPartyMaster/PartyIDs/ID` | `279911` |
| Compañía del identificador | Atributo `accountingEntity` de ese `ID` | `100` |
| Tenant | `DataArea/Acknowledge/TenantID` | `shpwr` |

1. El BODID principal y el original coinciden en esta muestra. Se usará la ubicación del original para correlacionar, sin asumir que siempre coincidan.
2. `AccountingEntityID` está vacío en el verbo, pero el identificador del objeto tiene `accountingEntity="100"`. Esa compañía no debe perderse.
3. El emisor, el tenant y los atributos `lid` se conservarán y validarán según configuración; una sola muestra no los convierte en valores universales del proyecto.
4. `Accepted` y el identificador devuelto proporcionan una base para completar el paso, una vez verificado que corresponde al envío esperado. La muestra no permite distinguir por sí sola si la solicitud original creó o actualizó el objeto.
5. No hay declaraciones de namespace en esta muestra ni en las seis respuestas positivas adicionales. El receptor admite también el namespace Infor configurado; los errores y otras variantes deben contrastarse con sus propios XML.
6. La fecha de la respuesta termina en `Z`, mientras que la fecha original y la columna SQL no incluyen zona. Conservaremos los valores externos; no deduciremos su zona por comparación de las horas.

## Relación con el modelo existente de pedidos

El [modelo de datos de pedidos](../Orders/ModeloDatosPedidos.md) ya documenta una referencia externa única `orderId`, la aptitud para EfA de pedidos pagados y un estado técnico `EfaImportStatus` con `Pending`, `Exported` y `Failed`.

1. La nueva integración deberá definir cuándo cambia ese estado y qué referencia de pedido LN se guarda al terminar. Publicar el primer BOD no equivale a haber importado el pedido completo.
2. El documento anterior indica que EfA recibirá siempre un cliente nuevo y que no se deduplicarán clientes. En esta conversación se ha contemplado crear o actualizar. Esa regla sigue pendiente de alinear; este documento no modifica automáticamente la decisión anterior.
3. El documento anterior no prevé una cola de revisión manual de pedidos. Aquí se propone conservar incidencias técnicas y permitir reanudación. Falta concretar su operación y si requiere alguna interfaz; no se ha acordado construir una nueva cola funcional de revisión.
4. La retención de los mensajes ION y de los workflows debe definirse expresamente. No se han trasladado automáticamente los plazos de retención de JSON y pedidos a los BODs.

## Operación y validación previstas

Se proponen vistas de consulta y procedimientos para examinar procesos, identificar esperas, reanudar desde un punto confirmado y reprocesar incidencias de forma controlada. La supervisión incluirá cola habilitada, activación, acumulación de trabajo, errores de transmisión y cierre de conversaciones. Los permisos del trigger y del procedimiento activado deberán cubrir únicamente las operaciones necesarias.

La habilitación de Broker, las colas, los permisos y cualquier índice sobre las tablas del conector se prepararán como scripts revisables. La habilitación efectiva, la compatibilidad con el conector y los posibles bloqueos durante el despliegue deben comprobarse manualmente antes de ejecutarlos.

Los futuros criterios de aceptación incluirán:

1. Una respuesta correcta publica exactamente el siguiente paso permitido dentro de EBAY V2.
2. Una respuesta duplicada no repite ese envío.
3. Un rechazo detiene solo la cadena afectada y conserva el motivo.
4. Una respuesta tardía o de otro tenant no se aplica a un intento distinto.
5. La inserción de varias respuestas en una operación genera el trabajo correspondiente.
6. La desaparición de filas de outbox no elimina nuestro historial ni impide correlacionar.
7. Una interrupción antes o después de confirmar una transacción permite recuperar el proceso coherentemente.
8. Un XML inválido no causa un bloqueo indefinido de la cola.
9. La llegada separada de cabeceras se trata según el contrato finalmente acordado.
10. Un temporizador antiguo no afecta a un paso completado y una expiración no duplica objetos en LN.

Estos son escenarios de validación futura, no pruebas ya ejecutadas. Toda validación de base de datos corresponde al usuario según las instrucciones del proyecto.

## Información pendiente

1. Cabeceras reales de la entrada `86036` y cabeceras necesarias para los envíos.
2. Un XML de solicitud generado por el sistema actual, aunque no sobreviva en outbox.
3. Respuestas reales de error, incluyendo `Rejected` y `ConfirmBOD`, y una muestra de `Modified` si existe.
4. Semántica, valores y propietario de `C_WAS_PROCESSED` en ambas direcciones.
5. Transacciones y orden con que ION publica entradas y cabeceras; posibles actualizaciones posteriores de entradas.
6. Garantía de respuesta para cada BOD utilizado. No se inferirá solo por `ConfirmationCode = OnError` que siempre habrá una respuesta positiva.
7. Secuencia definitiva de objetos, dependencias e identificadores necesarios; verbos y plantillas de solicitud. El noun de pedido `SalesOrder` ya está confirmado por su respuesta.
8. Política de creación o actualización de clientes y su alineación con el modelo anterior.
9. Reglas por BOD para aceptar `Modified`, interpretar `ConfirmBOD` y manejar resultados parciales.
10. Plazos, límites de reintento, conciliación de resultados desconocidos y tratamiento de respuestas tardías.
11. Codificación de envíos, namespaces, valores de tenant y logical IDs, y zona real de las fechas del conector.
12. Retención, límites de tamaño, volumen esperado, permisos y operación del historial.
13. Estado real de Service Broker e índices existentes, para comprobación manual posterior sin conexiones desde el agente.
