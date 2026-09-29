# Anforderungen an Continum: eBay-Webhooks

## 1. Ziel des Projekts

Die Anwendung `EBAY.WebhookService` empfängt Ereignisbenachrichtigungen von eBay über HTTPS. Der erste Anwendungsfall ist die technische Entgegennahme von Benachrichtigungen; fachliche Bestelldaten werden in dieser Phase noch nicht verarbeitet.

eBay prüft vor der Aktivierung eines Webhooks, ob die angegebene URL tatsächlich vom Integrationspartner kontrolliert wird. Dazu ruft eBay die URL per HTTPS mit einem einmaligen `challenge_code` auf. Der Server muss eine berechnete JSON-Antwort zurückgeben. Danach sendet eBay JSON-`POST`-Benachrichtigungen an dieselbe URL.

## 2. Zielarchitektur

```text
eBay
  |
  | HTTPS TCP/443 (GET für Verifikation, später POST für Webhooks)
  v
Öffentliche IP / Fortinet in Continum
  |
  | Bestehende NAT-Veröffentlichung TCP/80 und TCP/443
  v
c-app01-d56b, Windows Server 2022, IIS
  |
  | IIS-Binding nach Hostname/SNI
  v
https://ebay.stockwerker.com/webhooks/ebay
```

Der Server `c-app01-d56b` veröffentlicht bereits andere Anwendungen über TCP/80 und TCP/443. Daher werden **keine zusätzlichen externen Ports** benötigt. Die Trennung erfolgt im IIS über den Hostnamen `ebay.stockwerker.de` und bei HTTPS über SNI, nicht über einen neuen Port.

## 3. Anforderungen von eBay

eBay benötigt:

1. Eine aus dem Internet erreichbare, stabile HTTPS-URL:

   `https://ebay.stockwerker.de/webhooks/ebay`

2. Ein gültiges, öffentlich vertrauenswürdiges TLS-Zertifikat für `ebay.stockwerker.de`.
3. Unterstützung für `GET` und `POST` an dieser URL.
4. Eine erfolgreiche Antwort auf den eBay-Verifikationsaufruf:

   `GET /webhooks/ebay?challenge_code=<eindeutiger-code>`

5. Für den späteren Betrieb: ausgehenden HTTPS-Zugriff des Servers auf `api.ebay.com`. Dieser Zugriff wird benötigt, um die Signatur eingehender Nachrichten gegen öffentliche eBay-Schlüssel zu validieren und eBay-APIs aufzurufen.

eBay benötigt keine feste Quell-IP-Freigabe. Eine Begrenzung auf bekannte eBay-IP-Adressen ist nicht vorgesehen; die Anwendung prüft stattdessen die kryptografische Signatur jeder Nachricht.

## 4. Anforderungen an Continum

Bitte die folgenden Punkte umsetzen oder bestätigen:

1. Einen öffentlichen DNS-Record `A` für `ebay.stockwerker.com` auf die bereits für `c-app01-d56b` veröffentlichte öffentliche IP anlegen.
2. Sicherstellen, dass die bestehende Fortinet-NAT-Regel TCP/80 und TCP/443 für diesen Hostnamen an `c-app01-d56b` weiterleitet. Es wird keine neue Portfreigabe benötigt, sofern beide Ports bereits auf diesen IIS-Server zeigen.
3. Im IIS eine eigene Website oder ein eigenes Binding für `ebay.stockwerker.de` anlegen:
   - HTTPS-Binding auf TCP/443 mit Hostname `ebay.stockwerker.com` und aktivierter SNI-Unterstützung;
   - HTTP-Binding auf TCP/80 mit Hostname `ebay.stockwerker.com`, sofern die Zertifikatsvalidierung über HTTP-01 erfolgt;
   - Anwendungspfad `/webhooks/ebay`.
4. Den .NET 10 Hosting Bundle auf `c-app01-d56b` bereitstellen sowie eine App-Pool-Konfiguration mit `No Managed Code` erlauben.
5. Ausgehendes TCP/443 und DNS-Auflösung für `api.ebay.com` erlauben.
6. Bestätigen, wo TLS terminiert: direkt im IIS oder bereits am Fortinet/Reverse Proxy. Das Zertifikat muss an genau dieser TLS-Terminierungsstelle installiert werden.

## 5. Was Continum von uns benötigt

Wir stellen Continum bereit:

1. Den gewünschten FQDN: `ebay.stockwerker.com`.
2. Die veröffentlichte Anwendung `EBAY.WebhookService` und die IIS-Konfiguration.
3. Die erforderlichen Konfigurationswerte über einen sicheren Kanal, insbesondere den eBay-Verifizierungstoken. Der Token darf nicht in E-Mail, Quellcode oder Repository abgelegt werden.
4. Einen Termin für den eBay-Challenge-Test nach DNS-, Firewall- und Zertifikatsbereitstellung.

Für DNS und Zertifikat ist zu klären, wer die Zone `stockwerker.de` verwaltet. Continum benötigt entweder:

1. die Berechtigung, den DNS-Record anzulegen und zu verwalten, oder
2. unsere Unterstützung, damit wir den DNS-Record selbst setzen.

## 6. TLS-Zertifikat: Let’s Encrypt

Ein kostenfreies Zertifikat von Let’s Encrypt ist für `ebay.stockwerker.com` möglich, sofern der DNS-Name auf die öffentliche Continum-IP zeigt und die Kontrolle über den Domainnamen nachgewiesen werden kann.

Empfohlene Variante: **HTTP-01 mit win-acme auf dem IIS-Server**.

1. Let’s Encrypt ruft zur Validierung ausschließlich TCP/80 unter `/.well-known/acme-challenge/...` auf.
2. Da TCP/80 bereits für andere Webhooks veröffentlicht ist, wird kein zusätzlicher Port benötigt. IIS unterscheidet die Anfrage anhand des Host-Headers `ebay.stockwerker.com`.
3. win-acme erstellt das IIS-Binding, beantragt das Zertifikat und richtet eine automatische Erneuerung ein.
4. Der Zertifikatsprozess muss sicherstellen, dass die ACME-Challenge-URL nicht durch eine allgemeine Weiterleitung oder eine andere Anwendung abgefangen wird.

Alternative: **DNS-01**. Diese Variante benötigt keinen HTTP-Zugriff für die Zertifikatsausstellung, setzt aber automatisierbaren Zugriff auf die DNS-Zone oder einen durch Continum angelegten TXT-Record voraus. Sie ist sinnvoll, wenn TCP/80 nicht über den IIS erreichbar gemacht werden kann.

Let’s-Encrypt-Zertifikate müssen automatisiert erneuert werden; eine manuelle Erneuerung ist für den dauerhaften Betrieb nicht ausreichend.

## 7. Abnahme

Die technische Bereitstellung ist abgeschlossen, wenn:

1. `ebay.stockwerker.com` öffentlich auf die Continum-IP auflöst.
2. `https://ebay.stockwerker.com/health` von außerhalb des Firmennetzes `200 OK` liefert.
3. Das Zertifikat gültig ist und `ebay.stockwerker.com` enthält.
4. Der eBay-Challenge-Aufruf an `/webhooks/ebay` erfolgreich beantwortet wird.
5. Der eBay-Webhooks-`POST` bleibt bis zur fachlichen Aktivierung kontrolliert deaktiviert; dadurch werden in dieser Phase keine Bestelldaten verarbeitet.
