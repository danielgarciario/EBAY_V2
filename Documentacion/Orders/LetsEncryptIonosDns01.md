# Let’s Encrypt DNS-01 con IONOS

## Objetivo

Emitir y renovar automáticamente el certificado de `ebay.stockwerker.com` en `c-app01-d56b` sin abrir TCP/80. La validación DNS-01 crea temporalmente un TXT en IONOS.

## Script canónico

La versión completa y única del script es [IonosDns01.ps1](../../Deployment/LetsEncrypt/IonosDns01.ps1). No copiar versiones parciales desde mensajes anteriores.

## Instalación

1. Copiar el script a `C:\Program Files\win-acme\Scripts\IonosDns01.ps1`.
2. Guardar la clave de IONOS como variable de entorno de máquina, en una consola elevada:

   ```powershell
   [Environment]::SetEnvironmentVariable('IONOS_DNS_API_KEY', '<ionos-api-key>', 'Machine')
   ```

3. Cerrar y abrir de nuevo la consola de PowerShell. La clave no debe incorporarse al script, `web.config` ni al repositorio.
4. Ejecutar `wacs.exe` como administrador y seleccionar DNS-01 mediante script.
5. Usar el mismo script para creación y limpieza, con estos argumentos respectivamente:

   ```text
   create {Identifier} {RecordName} {Token}
   delete {Identifier} {RecordName} {Token}
   ```

El script usa la zona IONOS `stockwerker.com` con identificador `752dd808-d3fc-11eb-af9f-0a5864449510`. Envía el token sin comillas en el `POST`, tal como requiere la API, y solo borra el TXT que coincide exactamente con el token de la validación.
