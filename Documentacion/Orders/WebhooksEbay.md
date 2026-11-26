# Webhooks de eBay para pedidos

## Objetivo

Recibir una señal inmediata cuando se confirma un pedido eBay de `handwerker3000_de`, sin sustituir la importación completa e idempotente ya definida para `getOrders`.

La señal recomendada es el tema REST/JSON `ORDER_CONFIRMATION` de la **Commerce Notification API**. Cuando llega, el receptor valida su autenticidad, registra el `notificationId` y solicita el pedido completo mediante Fulfillment API antes de importarlo con el flujo existente.

No se debe usar el webhook como única fuente de verdad: puede llegar más de una vez, fuera de orden o no llegar. El sondeo periódico de `getOrders` sigue siendo la red de seguridad y la reconciliación.

## Estado de implementación

Se ha creado el proyecto web `EBAY.WebhookService`, destinado a IIS en Continum. Esta primera entrega expone:

1. `GET /health` para comprobación operativa.
2. `GET /webhooks/ebay?challenge_code=...`, que calcula y devuelve el `challengeResponse` de eBay.
3. Configuración `EBAYWebhook:Endpoint` y `EBAYWebhook:VerificationToken`, validada al iniciar. Los valores de producción se suministrarán mediante la gestión de secretos del servidor, nunca desde el repositorio.

El `POST /webhooks/ebay` devuelve de forma intencionada `503 Service Unavailable` en esta fase. No se habilitará para que eBay lo acepte hasta implementar validación de `X-EBAY-SIGNATURE`, registro durable, deduplicación y el worker basado en `Channel<T>`.

## Decisión de API

eBay mantiene dos mecanismos que no son intercambiables:

| Mecanismo | Transporte y formato | Configuración | Uso para esta feature |
| --- | --- | --- | --- |
| Commerce Notification API | Webhook HTTPS, JSON, firma ECC en `X-EBAY-SIGNATURE` | REST OAuth: destinos y suscripciones | **Elegido**. `ORDER_CONFIRMATION` se añadió en diciembre de 2025 y avisa al vendedor al completar el checkout. |
| Platform Notifications de Trading API | Webhook SOAP/XML, firma basada en credenciales | `SetNotificationPreferences` | No usar para la nueva recepción de pedidos. Solo conservarlo si fuese necesario cubrir un evento legacy que no exista en la API moderna. |

Las Platform Notifications no comparten ni el challenge, ni el formato de payload, ni la validación criptográfica de Commerce Notification API. Por tanto, no se deben mezclar ambos contratos en el mismo endpoint lógico.

## Flujo propuesto

```text
eBay ── GET ?challenge_code=... ──> Endpoint público
eBay <── 200 { challengeResponse } ── Endpoint público

eBay ── POST JSON + X-EBAY-SIGNATURE ──> Endpoint público
eBay <── 200 OK ── Endpoint público
                                      │
                                      └─ validar firma, deduplicar, encolar
                                                       │
                                  Fulfillment API: getOrder / getOrders
                                                       │
                                  ImportOrders (mismo flujo idempotente)
```

El endpoint debe ser público, HTTPS y estable. Se desplegará en **Continum**, preferentemente en el servidor **Windows Server 2022 con IIS**, mediante una aplicación ASP.NET Core. Esto encaja con el stack .NET y el modelo habitual de despliegue del proyecto. La URL no puede apuntar a `localhost` ni a una IP interna. Debe conservarse exactamente la URL registrada, incluidos ruta y barra final, porque participa en el hash de validación.

## Preparación y alta en eBay

Estos pasos se ejecutan una vez por entorno y se automatizarán posteriormente desde una herramienta administrativa; no se ejecutan desde este documento.

1. Registrar en el portal de desarrolladores la aplicación de producción y, si procede, la de sandbox. La Notification API dispone de sandbox, pero su cobertura de temas y cuentas debe comprobarse antes de depender de ella.
2. Obtener un token OAuth para la cuenta vendedora mediante **Authorization Code Grant**. Para una suscripción de usuario se requiere `https://api.ebay.com/oauth/api_scope/commerce.notification.subscription`, además de la scope base. Cada tema puede requerir scopes adicionales; se consultan siempre con `getTopics` antes de crear la suscripción.
3. Crear o revisar la configuración de alertas de la aplicación. eBay requiere una dirección de correo operativo para alertas de la plataforma.
4. Publicar el endpoint que atienda tanto `GET` de verificación como `POST` de notificación.
5. Crear el destino. Esta llamada dispara inmediatamente la verificación por `GET`; no debe realizarse hasta que el endpoint esté disponible.
6. Tras validar el destino, crear una suscripción habilitada a `ORDER_CONFIRMATION` y probarla con `testSubscription`.
7. Monitorizar periódicamente destinos y suscripciones, y mantener el polling de pedidos aunque el webhook esté sano.

## Mensajes del setup

Base de producción: `https://api.ebay.com/commerce/notification/v1`.

Base de sandbox: `https://api.sandbox.ebay.com/commerce/notification/v1`.

Todas las llamadas REST de eBay llevan `Authorization: Bearer <access-token>` y `Content-Type: application/json` cuando tienen cuerpo. Los ejemplos son esquemas de integración: los valores exactos de `schemaVersion` y scopes se obtienen de `getTopics` para el tema seleccionado.

### 1. Configuración de alertas

```http
PUT /commerce/notification/v1/config

{
  "alertEmail": "operaciones@ejemplo.de"
}
```

Comprobar previamente o después con `GET /commerce/notification/v1/config`.

### 2. Creación del destino y challenge

El token de verificación es un secreto por destino: entre 32 y 80 caracteres y solo letras, números, `_` o `-`. Debe residir en la gestión de secretos, nunca en el repositorio ni en el log.

```http
POST /commerce/notification/v1/destination

{
  "name": "ebay-orders-production",
  "deliveryConfig": {
    "endpoint": "https://<host-publico>/webhooks/ebay/orders",
    "verificationToken": "<secret-32-a-80-caracteres>"
  }
}
```

Lo que he usado exactamente:

```http
POST /commerce/notification/v1/destination

{
  "name": "ebay-orders-production",
  "status": "ENABLED",
  "deliveryConfig": {
    "endpoint": "https://ebay.stockwerker.com/webhooks/ebay",
    "verificationToken": "2ktznXu35ltyax4p0tiHxr7Qlq1neu6AqGBolZGlPzEm"
  }
}
```

Esto ha funcionado correctamente.


Me ha devuelto en el header de respuesta:
| Key | Value |
| ---- | ---- | 
| location | 	https://api.ebay.com/commerce/notification/v1/destination/93ddff53-17b2-4c7f-bcaf-70e5b75b01c2 |


Al guardar el destino, eBay realiza esta petición al endpoint:

```http
GET /webhooks/ebay/orders?challenge_code=<codigo-unico>
```

El endpoint responde antes de agotar el plazo de eBay con estado `200 OK`, `Content-Type: application/json`, y el siguiente JSON:

```json
{
  "challengeResponse": "<sha256-en-hexadecimal-minuscula>"
}
```

El valor se calcula sobre bytes UTF-8, sin separadores:

```text
SHA-256(challenge_code + verificationToken + endpoint)
```

`endpoint` es la cadena exacta registrada en eBay. No se incluye el query string del challenge. Si la URL, el token o el orden cambian, eBay rechaza el destino. El challenge no es una notificación de negocio y no debe encolarse ni persistirse como pedido.

### 3. Descubrimiento del tema y creación de la suscripción

Antes de fijar el request, consultar:

```http
GET /commerce/notification/v1/topic
GET /commerce/notification/v1/topic/ORDER_CONFIRMATION
```

La respuesta confirma que el tema está disponible para la aplicación/cuenta, sus `authorizationScopes`, su `schemaVersion`, formatos admitidos y si permite filtros.

Ejemplo conceptual de alta:

```http
POST /commerce/notification/v1/subscription

{
  "topicId": "ORDER_CONFIRMATION",
  "destinationId": "<destination-id-devuelto-por-ebay>",
  "status": "ENABLED",
  "payload": {
    "format": "JSON",
    "schemaVersion": "<version-devuelta-por-getTopic>"
  }
}
```

Esta hecho con:
```http
{
  "topicId": "ORDER_CONFIRMATION",
  "destinationId": "{{destinationId}}",
  "status": "ENABLED",
  "payload": {
    "format": "JSON",
    "deliveryProtocol": "HTTPS",
    "schemaVersion": "{{schema_version}}"
  }
}
``` 

con:
| Key | Valor |
| --- | ---- | 
| destinationId |93ddff53-17b2-4c7f-bcaf-70e5b75b01c2 |
| schema_version | 1.0 | 

devuelve location por lo que el valor de esta subscripcion seria:
| Key | Valor |
| --- | ---- | 
| location | 	https://api.ebay.com/commerce/notification/v1/subscription/0eab6f9a-34ea-4df5-8105-5459c4130aad |
| SubscriptionId | 0eab6f9a-34ea-4df5-8105-5459c4130aad | 






Guardar de forma segura los identificadores devueltos `destinationId` y `subscriptionId`; son necesarios para auditoría, prueba, actualización o baja. Probar la recepción con:

```http
POST /commerce/notification/v1/subscription/<subscriptionId>/test
```

## Contrato de recepción

### Notificación de negocio

eBay realiza `POST` HTTPS con JSON. Cada intento incorpora `X-EBAY-SIGNATURE`. Para `ORDER_CONFIRMATION`, el envelope contiene `metadata` y `notification`; los datos de interés inicial son:

```json
{
  "metadata": {
    "topic": "ORDER_CONFIRMATION",
    "schemaVersion": "<version>"
  },
  "notification": {
    "notificationId": "<identificador-unico-de-notificacion>",
    "eventDate": "2026-09-28T10:15:30.000Z",
    "publishDate": "2026-09-28T10:15:31.000Z",
    "publishAttemptCount": 1,
    "data": {
      "order": {
        "orderId": "<ebay-order-id>",
        "orderLineItems": [
          {
            "orderLineItemId": "<line-id>",
            "listingId": "<listing-id>",
            "quantity": 1
          }
        ]
      }
    }
  }
}
```

El payload es una señal de evento, no la representación completa que ya modela el proyecto (importe, pago, dirección, impuestos, reembolsos, etc.). Tras verificarlo, se recupera la versión completa por `GET /sell/fulfillment/v1/order/{orderId}` o mediante `GET /sell/fulfillment/v1/order` (`getOrders`) y se invoca la importación normal.

eBay documenta hasta tres intentos de entrega para estos temas. Por eso `notificationId` debe ser la clave de deduplicación del receptor y la importación de pedidos debe seguir siendo idempotente por `EbayOrderId` y fecha de modificación. Un intento posterior o un webhook entregado antes que otro no puede degradar el pedido persistido.

Para desacoplar la recepción se usará `System.Threading.Channels`. El `Channel<T>` acelera la entrega del trabajo a un servicio en segundo plano, pero no es persistente: un reinicio del proceso perdería sus elementos pendientes. Antes de devolver `200 OK`, el receptor debe dejar un registro durable de la recepción y de su estado. Al arrancar, un proceso de recuperación vuelve a introducir en el canal las recepciones pendientes. Ese registro durable, y no el canal, es la fuente de verdad del trabajo aceptado.

### Respuesta del receptor

1. Si el `POST` es válido, registrar de forma durable la recepción mínima, encolar el trabajo y responder `200 OK` sin esperar a Fulfillment API, SQL ni EfA.
2. Si falta o no valida `X-EBAY-SIGNATURE`, no procesar el payload y responder `412 Precondition Failed`.
3. Ante una indisponibilidad temporal antes de haber registrado el trabajo, responder un `5xx` para que eBay pueda reintentar. La política de reintentos internos comienza después de aceptar la notificación.
4. Nunca responder datos de pedido, errores internos, secretos o trazas al llamador.

## Validación de autenticidad

El encabezado `X-EBAY-SIGNATURE` está codificado en Base64. Al decodificarlo se obtiene un objeto con esta forma:

```json
{
  "alg": "ECDSA",
  "kid": "<public-key-id>",
  "signature": "<firma-base64>",
  "digest": "SHA1"
}
```

Procedimiento:

1. Conservar los bytes exactos del cuerpo HTTP antes de deserializar o reformatear el JSON.
2. Decodificar `X-EBAY-SIGNATURE` y extraer `kid` y `signature`.
3. Solicitar la clave pública de eBay con `GET /commerce/notification/v1/public_key/{kid}`. Esta llamada usa OAuth de aplicación; puede obtenerse con Client Credentials y la scope base.
4. Crear la clave ECC/X.509 a partir del valor devuelto por eBay y verificar la firma ECDSA sobre los bytes originales del payload, con el algoritmo indicado por el header (`SHA1withECDSA` en la documentación actual).
5. Cachear por `kid` la clave pública durante un periodo razonable; eBay recomienda una hora. No llamar a `getPublicKey` por cada notificación.
6. Solo tras una verificación correcta, deserializar, validar `metadata.topic`, aplicar deduplicación y aceptar el trabajo.

No basta con confiar en dirección IP, TLS o en que el JSON parezca correcto. Tampoco se debe recomponer o serializar de nuevo el JSON antes de validar, pues cualquier cambio de bytes invalida la firma.

eBay publica un SDK de Event Notification para .NET que cubre challenge y firma. Antes de adoptarlo se evaluará su compatibilidad con `.NET 11`, mantenimiento y dependencias; implementar el contrato directamente con `System.Security.Cryptography` también es viable si se cubre con tests de payloads firmados.

## Llamadas relevantes

| Fase | API / llamada | Finalidad |
| --- | --- | --- |
| Descubrimiento | `GET /commerce/notification/v1/topic` y `GET /topic/{topicId}` | Confirmar tema, schema, scopes y filtros disponibles. |
| Operación | `GET`/`PUT /commerce/notification/v1/config` | Consultar o configurar email de alertas. |
| Alta del endpoint | `POST /commerce/notification/v1/destination` | Registrar URL y token; activa el challenge. |
| Operación del destino | `GET`, `PUT`, `DELETE /destination...` | Auditar, modificar o retirar destinos. No borrar uno usado por una suscripción activa. |
| Alta del evento | `POST /commerce/notification/v1/subscription` | Suscribir el destino a `ORDER_CONFIRMATION`. |
| Prueba y gestión | `POST /subscription/{id}/test`, `GET`, `PUT`, `enable`, `disable`, `DELETE` | Probar y administrar la suscripción. |
| Validación | `GET /commerce/notification/v1/public_key/{kid}` | Obtener y cachear la clave pública para validar firmas. |
| Pedido completo | Fulfillment API `getOrder` y `getOrders` | Recuperar y reconciliar la fuente de verdad para la importación existente. |

Los filtros de suscripción son opcionales y solo pueden aplicarse si el tema declara `filterable: true`; no son requisito para el primer alcance de una sola cuenta `EBAY_DE`.

## Temas a evaluar después de `ORDER_CONFIRMATION`

1. `ORDER_CANCELLATION_ACTIVITY`: cambios del ciclo de cancelación; puede complementar el refresco por `getOrders`.
2. Temas de devoluciones e incidencias: solo cuando el proceso de postventa entre en alcance.
3. `ITEM_MARKED_SHIPPED`: no es necesario para enviar tracking desde EfA a eBay, y su scope es de shipping; evaluar únicamente si se necesita observar cambios hechos fuera del sistema.
4. `MARKETPLACE_ACCOUNT_DELETION`: **obligatorio** para esta aplicación, pues persiste datos eBay de compradores. Se configurará en la página *Alerts and Notifications* del portal de desarrolladores, se validará con el mismo challenge HTTPS y se probará antes de la primera llamada de producción.

## Retención y borrado de datos

1. Los payloads de webhooks de pedidos y su trazabilidad técnica se retendrán durante **30 días**, en consonancia con la política de pedidos existente.
2. `MARKETPLACE_ACCOUNT_DELETION` es una excepción: al recibir y validar el evento se localizarán todos los datos personales asociados a `userId` y/o `eiasToken` y se eliminarán o anonimizarán de forma irreversible. El payload de borrado no entra en la retención general de 30 días.
3. Solo se podrán conservar datos personales afectados cuando exista una obligación legal concreta y demostrable (por ejemplo, fiscal, cobros o AML). La identificación de esos registros y de su plazo debe acordarse con el responsable legal/fiscal antes de activar producción.
4. Se conservará una evidencia técnica mínima no personal de la operación de borrado (identificador interno, fecha local Europe/Berlin, resultado y referencia de notificación protegida) para auditoría, siempre que no permita reidentificar a la persona.

## Decisiones pendientes antes de implementar

1. Concretar para el IIS de Continum el FQDN público, DNS, firewall, bindings del sitio y el mecanismo de despliegue de la aplicación .NET. El certificado actual de `c-app01-d56b.cn1000375.coag` está caducado; debe renovarse e instalarse antes de exponer o registrar el endpoint de producción.
2. Confirmar el secreto/gestor de configuración que guardará `verificationToken`, OAuth client secret, refresh token, IDs de destino y suscripción.
3. Consultar `getTopic(ORDER_CONFIRMATION)` en Bruno para confirmar los scopes y el schema activos, y autorizar de nuevo la cuenta vendedora si el refresh token actual no los incluye.
4. Definir el registro durable y su recuperación para los trabajos que pasarán por `System.Threading.Channels`; el canal no sustituye la persistencia.
5. Acordar con legal/fiscal qué datos asociados a una `MARKETPLACE_ACCOUNT_DELETION` deben conservarse por obligación legal y durante cuánto tiempo.

## Fuentes oficiales

1. [Guía de comunicación y configuración de notificaciones](https://www.developer.ebay.com/develop/guides/buy/buy-communication-guide): challenge, OAuth, destinos, suscripciones, filtros y pruebas.
2. [Visión general de Notification API](https://edp.ebay.com/api-docs/commerce/notification/overview.html): formato de `X-EBAY-SIGNATURE`, clave pública y validación.
3. [Catálogo de Notification Topics](https://developer.ebay.com/develop/api/sell/notification_events): contrato vigente de `ORDER_CONFIRMATION`, scopes y reintentos.
4. [Referencia de Notification API](https://developer.ebay.com/develop/api/buy/notification_api): recursos y métodos disponibles.
5. [Notas de versión de Notification API](https://developer.ebay.com/develop/api/notification-api/release-notes): incorporación de `ORDER_CONFIRMATION`.
6. [Guía de Platform Notifications de Trading API](https://developer.ebay.com/api-docs/static/platform-notifications-landing.html): distinción con el mecanismo SOAP legacy.
7. [Marketplace Account Deletion](https://developer.ebay.com/develop/guides/sell/marketplace-user-account-deletion): requisito de suscripción, alta en el portal, acknowledgement y borrado de datos.
