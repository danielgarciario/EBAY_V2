# EBAY_V2 - Documentación

Esta carpeta contiene la documentación de investigación y planificación del proyecto `EBAY_V2`.

El objetivo de esta fase es entender el alcance, los sistemas implicados, las restricciones técnicas y las decisiones pendientes antes de escribir código.

## Documentos

- [Contexto del proyecto](ContextoDelProyecto.md): información conocida, vocabulario interno, sistemas conectados y restricciones.
- [Plan de investigación](PlanDeInvestigacion.md): preguntas abiertas, áreas que hay que estudiar y entregables esperados.
- [Artículos](Articulos.md): investigación del grupo de trabajo de artículos, lectura de inventario activo en eBay y actualización de stock desde EfA.
- [Active Inventory Report real de eBay](Articulos/InventoryReportXml.md): análisis del XML real descargado desde eBay.
- [Modelo de datos para artículos](Articulos/ModeloDatosArticulos.md): propuesta inicial de tablas para guardar inventario, variaciones y compatibilidad con EfA.
- [Importación idempotente de artículos](Articulos/ImportacionIdempotente.md): TVPs y stored procedures para importar el inventory report desde C#.
- [Modelo de datos para pedidos](Orders/ModeloDatosPedidos.md): modelo relacional, retención, importación y preparación para EfA de pedidos recibidos mediante la Fulfillment API.
- [Integración con ION para importar pedidos en EfA](ION/IntegracionION.md): diseño acordado con trigger mínimo, Service Broker y procedimiento activado, análisis de una respuesta real y decisiones pendientes.
- [Contrato de tablas compartidas con ION](ION/ContratoTablas.md): DDL recibido de las entradas y cabeceras de inbox y outbox, y observaciones para la integración.
- [Modelo DDL del flujo de ION](ION/ModeloDDL.md): siete tablas propias, estados, correlación por intento, infraestructura de Service Broker y límites del entregable inicial.
- [Procesamiento de respuestas de ION](ION/ProcesamientoInbox.md): captura, correlación y clasificación de respuestas, avance de estado, controles manuales y activación separada del receptor.
- [Creación del workflow de cliente y pedido](ION/CreacionWorkflow.md): procedimiento idempotente que prepara seis pasos BOD y una notificación local antes de SalesOrder, sin ejecutar todavía el plan.
- [Webhooks de eBay para pedidos](Orders/WebhooksEbay.md): decisión de API, alta y verificación del endpoint, contrato de mensajes, validación de firma y llamadas necesarias.
- [Anforderungen an Continum für eBay-Webhooks](Orders/AnforderungenContinumEbayWebhooks.md): especificación alemana de DNS, Fortinet, IIS, TLS y aceptación técnica.
- [Let’s Encrypt DNS-01 con IONOS](Orders/LetsEncryptIonosDns01.md): guía operativa para el certificado de `ebay.stockwerker.com` sin abrir TCP/80.

## Reglas de trabajo para esta fase

- No escribir código hasta que se cierre una dirección técnica clara.
- Documentar primero las decisiones, dudas y dependencias.
- Separar hechos confirmados de hipótesis.
- Mantener los textos internos en castellano.
- Mantener nombres técnicos, identificadores y futuros comentarios de código en inglés.
- Preparar los textos visibles para usuarios finales en alemán cuando llegue la fase de implementación.
