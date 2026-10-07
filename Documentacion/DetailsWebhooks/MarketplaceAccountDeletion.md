---
title: marketplace_account_deletion
description: "Notification when a user requests their account be closed."
event_label: MARKETPLACE_ACCOUNT_DELETION
delivery_channel: HTTPS webhook (POST)
notification_group: Account Management

origen: "https://developer.ebay.com/develop/api/buy/notification_events"
---



# marketplace_account_deletion

## Overview

**Event Label:** MARKETPLACE_ACCOUNT_DELETION  
**Delivery Channel:** HTTPS webhook (POST)  
**Summary:** Notification when a user requests their account be closed.

## Event Details

A subscription for this topic initiates notifications being sent to a developer when an eBay user has requested that their personal data be deleted and their account closed.

For more information, refer to the [eBay Marketplace Account Deletion](https://developer.ebay.com/marketplace-account-deletion) page.

## Spec

**Spec Name:** marketplace_account_deletion  
**Spec Type:** REST  
**Version:** 1.0.0

```yaml
asyncapi: 2.0.0
info:
  title: eBay Notifications
  version: 1.0.0
  description: This contract defines eBay notification for event subsciptions
channels:
  MARKETPLACE_ACCOUNT_DELETION:
    subscribe:
      message:
        $ref: '#/components/messages/message'
      bindings:
        http:
          type: request
          method: POST
          headers:
            type: object
            properties:
              Content-Type:
                type: string
                enum: ['application/json']
components:
  messages:
    message:
      headers:
        type: object
        properties:
          X-EBAY-SIGNATURE:
            description: The ECC message signature. This signature is used to process and validate the message payload.
            type: string
      payload:
        type: object
        properties:
          metadata:
            $ref: '#/components/schemas/MetaData'
          notification:
            $ref: '#/components/schemas/Notification'
  schemas:
    MetaData:
      type: object
      description: 'This type specifies the metadata included with the notification.'
      properties:
        topic:
          type: string
          description: 'This specifies the topic to which the notification is subscribed.'
        schemaVersion:
          type: string
          description: 'This specifies the schema for this topic.'
        deprecated:
          type: boolean
          description: 'This specifies if this is a deprecated schema or topic.'
          default: 'false'

    Notification:
      type: object
      description: 'This type includes information about the notification.'
      properties:
        notificationId:
          type: string
          description: 'This specifies the notification ID.'
        eventDate:
          type: string
          description: 'This specifices the event date associated with this notification in UTC format.'
        publishDate:
          type: string
          description: 'This specifies the publish date of the message in UTC format.'
        publishAttemptCount:
          type: integer
          description: 'This indicates the number of attempts made to publish this message.'
        data:
         description: 'This field references the marketplace account deletion data.'
         $ref: '#/components/schemas/MarketplaceAccountDeletionData'
    
    MarketplaceAccountDeletionData:
      type: object
      description: 'This type contains the Account Deletion payload.'
      properties:
        username:
          type: string
          description: 'This string is the username for the user. Effective September 26, 2025, select developers will no longer receive username data for U.S. users through this field. Instead, an immutable user ID will be returned in its place.'
        userId:
          type: string
          description: 'This string is the immutable public userId for the user.'
        eiasToken:
          type: string
          description: 'This string is the legacy eiasToken specific to the user.'
```

## Notification Group

**Group:** Account Management  
**Summary:** Account management notifications for buyers and seller.

## How to Subscribe

### New Platform (Notification API)

Use the [Notification API](https://developer.ebay.com/api-docs/sell/notification/resources/methods) to manage subscriptions programmatically:

1. **Create a destination** — Register your HTTPS endpoint using the [createDestination](https://developer.ebay.com/api-docs/sell/notification/resources/destination/methods/createDestination) method.
2. **Create a subscription** — Subscribe to this notification topic using the [createSubscription](https://developer.ebay.com/api-docs/sell/notification/resources/subscription/methods/createSubscription) method.
3. **Verify your endpoint** — eBay will send a challenge to your endpoint to confirm it is reachable.

### Legacy Platform (Trading API)

For applications using the Trading API, configure notifications via [Platform Notifications](https://developer.ebay.com/api-docs/user-guides/static/trading-user-guide/platform-notifications.html).

## Resources

### Documentation

- [Notification Documentation](https://developer.ebay.com/notifications)
- [Developer Program](https://developer.ebay.com)
- [SDKs and Widgets](https://developer.ebay.com/develop/sdks-and-widgets)

### Notification Subscription

- [Legacy Platform - Platform Notifications](https://developer.ebay.com/api-docs/user-guides/static/trading-user-guide/platform-notifications.html)
- [New Platform - Notification API](https://developer.ebay.com/api-docs/sell/notification/resources/methods)

### Guide

- TBD

### Support

- [Developer Support](https://developer.ebay.com/support)

---
*Generated on 2026-04-20T21:02:47.201Z*
