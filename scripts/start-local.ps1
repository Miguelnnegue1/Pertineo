$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
  throw "Docker Desktop no está instalado. Instálalo, inicia Docker y vuelve a ejecutar npm run start:local."
}
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
  throw "Node.js y npm son necesarios para iniciar Pertineo."
}

docker info 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
  throw "Docker no está iniciado. Abre Docker Desktop y vuelve a intentarlo."
}

Write-Host "Iniciando Supabase local en Docker..."
npm exec -- supabase start
if ($LASTEXITCODE -ne 0) {
  throw "No se pudo iniciar Supabase local."
}

$status = npm exec -- supabase status -o env
if ($LASTEXITCODE -ne 0) {
  throw "No se pudo leer la configuración de Supabase local."
}

$apiMatch = [regex]::Match(($status -join "`n"), '(?m)^API_URL="?([^"\r\n]+)"?\s*$')
$anonMatch = [regex]::Match(($status -join "`n"), '(?m)^(?:ANON_KEY|PUBLISHABLE_KEY)="?([^"\r\n]+)"?\s*$')
if (-not $apiMatch.Success -or -not $anonMatch.Success) {
  throw "Supabase no devolvió la URL y la clave pública esperadas. Ejecuta npm run db:status para revisar el estado."
}

$envPath = Join-Path $projectRoot ".env"
$lines = @()
if (Test-Path $envPath) {
  $lines = @(Get-Content -Path $envPath)
} else {
  $examplePath = Join-Path $projectRoot ".env.example"
  if (Test-Path $examplePath) {
    $lines = @(Get-Content -Path $examplePath)
  }
}

$updates = @{
  SUPABASE_URL = $apiMatch.Groups[1].Value
  SUPABASE_ANON_KEY = $anonMatch.Groups[1].Value
  HOST = "0.0.0.0"
}
foreach ($key in $updates.Keys) {
  $pattern = '^\s*' + [regex]::Escape($key) + '\s*='
  $found = $false
  for ($index = 0; $index -lt $lines.Count; $index++) {
    if ($lines[$index] -match $pattern) {
      $lines[$index] = "$key=$($updates[$key])"
      $found = $true
      break
    }
  }
  if (-not $found) {
    $lines += "$key=$($updates[$key])"
  }
}
[System.IO.File]::WriteAllLines(
  $envPath,
  [string[]]$lines,
  [System.Text.UTF8Encoding]::new($false)
)

if ($env:APPDATA) {
  $appConfigDirectory = Join-Path $env:APPDATA "Pertineo"
  New-Item -ItemType Directory -Force -Path $appConfigDirectory | Out-Null
  Copy-Item -LiteralPath $envPath -Destination (Join-Path $appConfigDirectory ".env") -Force
}

Write-Host "Configuración local guardada en .env; no se ha copiado ninguna clave service-role."
Write-Host "Iniciando servidor web. Pulsa Ctrl+C para detenerlo."
npm start
if ($LASTEXITCODE -ne 0) {
  throw "El servidor web de Pertineo terminó con un error."
}
