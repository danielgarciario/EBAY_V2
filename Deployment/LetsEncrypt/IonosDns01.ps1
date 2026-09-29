[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('create', 'delete')]
    [string]$Action,

    [Parameter(Mandatory, Position = 1)]
    [string]$Identifier,

    [Parameter(Mandatory, Position = 2)]
    [string]$RecordName,

    [Parameter(Mandatory, Position = 3)]
    [string]$Token
)

$ErrorActionPreference = 'Stop'
$zoneId = '752dd808-d3fc-11eb-af9f-0a5864449510'
$apiKey = [Environment]::GetEnvironmentVariable('IONOS_DNS_API_KEY', 'Machine')

if ([string]::IsNullOrWhiteSpace($apiKey)) {
    throw 'IONOS_DNS_API_KEY is not configured as a machine environment variable.'
}

$headers = @{ 'X-API-Key' = $apiKey; Accept = 'application/json' }
$zoneUri = "https://api.hosting.ionos.com/dns/v1/zones/$zoneId"
$zone = Invoke-RestMethod -Method Get -Uri "${zoneUri}?recordType=TXT" -Headers $headers
$existing = @($zone.records | Where-Object {
    $_.name -eq $RecordName -and $_.type -eq 'TXT' -and $_.content -eq "`"$Token`""
})

if ($Action -eq 'create') {
    if ($existing.Count -eq 0) {
        $body = ConvertTo-Json @(,@{
            name = $RecordName
            type = 'TXT'
            content = $Token
            ttl = 60
            disabled = 'false'
            prio = 0
        })
        Invoke-RestMethod -Method Post -Uri "$zoneUri/records" -Headers $headers -ContentType 'application/json' -Body $body | Out-Null
    }
    exit 0
}

foreach ($record in $existing) {
    Invoke-RestMethod -Method Delete -Uri "$zoneUri/records/$($record.id)" -Headers $headers | Out-Null
}
