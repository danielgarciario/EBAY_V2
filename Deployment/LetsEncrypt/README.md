# Let’s Encrypt DNS-01 con IONOS

Estos scripts emiten y renuevan el certificado de `ebay.stockwerker.com` sin publicar TCP/80.

## Preparación en c-app01-d56b

1. Copiar `IonosDns01.ps1` a `C:\ProgramData\win-acme\Scripts\IonosDns01.ps1`.
2. En una consola PowerShell elevada, establecer la API key de IONOS. No guardar la clave en ningún archivo:

   ```powershell
   [Environment]::SetEnvironmentVariable('IONOS_DNS_API_KEY', '<ionos-api-key>', 'Machine')
   ```

3. Reiniciar la consola o el servidor para que la tarea programada de win-acme lea la variable.
4. Descargar e instalar win-acme en una ruta permanente, por ejemplo `C:\Program Files\win-acme`.

## Emisión

Ejecutar `wacs.exe` como administrador y crear un certificado avanzado para `ebay.stockwerker.com`.

Seleccionar validación `dns-01` mediante script y configurar:

```text
Script: C:\ProgramData\win-acme\Scripts\IonosDns01.ps1
Argumentos: create {Identifier} {RecordName} {Token}
```

Para la limpieza, configurar el mismo script con:

```text
Argumentos: delete {Identifier} {RecordName} {Token}
```

Elegir instalación IIS para que win-acme cree o actualice el binding HTTPS 443 con SNI para `ebay.stockwerker.com` y aceptar la tarea programada de renovación.

El script solo crea o elimina TXT que coincidan exactamente con el nombre y token que win-acme solicita.
