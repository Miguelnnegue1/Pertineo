$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

$envPath = Join-Path $projectRoot ".env"
if (-not (Test-Path $envPath)) {
  throw "No se encontró .env. Configura SUPABASE_URL y SUPABASE_ANON_KEY antes de iniciar Pertineo."
}

$configLines = @(Get-Content -Path $envPath)
foreach ($key in @("SUPABASE_URL", "SUPABASE_ANON_KEY")) {
  $setting = $configLines | Where-Object { $_ -match ('^\s*' + [regex]::Escape($key) + '\s*=\s*\S+') } | Select-Object -First 1
  if (-not $setting) {
    throw "Falta $key en .env. Usa únicamente la URL del proyecto y la clave pública anon/publishable."
  }
}

if ($env:APPDATA) {
  $appConfigDirectory = Join-Path $env:APPDATA "Pertineo"
  New-Item -ItemType Directory -Force -Path $appConfigDirectory | Out-Null
  Copy-Item -LiteralPath $envPath -Destination (Join-Path $appConfigDirectory ".env") -Force
}

$env:HOST = "0.0.0.0"
Write-Host "Configuración Supabase sincronizada con la app de Windows."
Write-Host "Servidor web disponible en el puerto configurado (3000 por defecto) y en la IP privada de este PC."
Write-Host "Usa solo una red Wi-Fi privada de confianza; no publiques el puerto en Internet."

node --env-file=.env server.js
if ($LASTEXITCODE -ne 0) {
  throw "El servidor web de Pertineo terminó con un error."
}
