param(
  [Parameter(Mandatory = $true)]
  [ValidatePattern('^(https://[^/\s]+|http://[^/\s]+:\d+)$')]
  [string]$ServerUrl
)

$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

$jdkCandidates = @(
  (Get-ChildItem (Join-Path $env:ProgramFiles "Microsoft") -Directory -Filter "jdk-21*" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName),
  (Get-ChildItem (Join-Path $env:ProgramFiles "Microsoft") -Directory -Filter "jdk-17*" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName),
  (Get-ChildItem (Join-Path $env:ProgramFiles "Java") -Directory -Filter "jdk-17*" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName)
) | Where-Object { $_ -and (Test-Path (Join-Path $_ "bin\java.exe")) }
$compatibleJdk = $jdkCandidates | Select-Object -First 1
if ($compatibleJdk) {
  $env:JAVA_HOME = $compatibleJdk
  $env:PATH = (Join-Path $compatibleJdk "bin") + ";" + $env:PATH
} else {
  $studioJdkCandidates = @(
    (Join-Path $env:ProgramFiles "Android\Android Studio\jbr"),
    (Join-Path $env:LOCALAPPDATA "Programs\Android Studio\jbr")
  )
  $studioJdk = $studioJdkCandidates |
    Where-Object { Test-Path (Join-Path $_ "bin\java.exe") } |
    Select-Object -First 1
  if ($studioJdk) {
    $env:JAVA_HOME = $studioJdk
    $env:PATH = (Join-Path $studioJdk "bin") + ";" + $env:PATH
  } else {
    throw "No se encontró Java 17. Instala el JDK compatible y vuelve a intentarlo."
  }
}
if (-not $env:ANDROID_HOME -and -not $env:ANDROID_SDK_ROOT) {
  $defaultAndroidSdk = Join-Path $env:LOCALAPPDATA "Android\Sdk"
  if (Test-Path $defaultAndroidSdk) {
    $env:ANDROID_HOME = $defaultAndroidSdk
  } else {
    throw "No se encontró Android SDK. Instala Android Studio y configura ANDROID_HOME o ANDROID_SDK_ROOT."
  }
}

npm run build:web
if ($LASTEXITCODE -ne 0) {
  throw "No se pudo preparar la interfaz web para Android."
}

if (-not (Test-Path (Join-Path $projectRoot "android"))) {
  npm exec -- cap add android
  if ($LASTEXITCODE -ne 0) {
    throw "No se pudo crear el proyecto nativo Android."
  }
}

$capacitorConfigPath = Join-Path $projectRoot "capacitor.config.json"
$originalCapacitorConfig = [System.IO.File]::ReadAllText($capacitorConfigPath)
try {
  $capacitorConfig = $originalCapacitorConfig | ConvertFrom-Json
  if (-not $capacitorConfig.server) {
    $capacitorConfig | Add-Member -NotePropertyName server -NotePropertyValue ([pscustomobject]@{})
  }
  $capacitorConfig.server | Add-Member -NotePropertyName url -NotePropertyValue $ServerUrl -Force
  $serializedConfig = ($capacitorConfig | ConvertTo-Json -Depth 100) + [Environment]::NewLine
  [System.IO.File]::WriteAllText(
    $capacitorConfigPath,
    $serializedConfig,
    [System.Text.UTF8Encoding]::new($false)
  )

  npm exec -- cap sync android
  if ($LASTEXITCODE -ne 0) {
    throw "No se pudo sincronizar el proyecto Android."
  }
} finally {
  [System.IO.File]::WriteAllText(
    $capacitorConfigPath,
    $originalCapacitorConfig,
    [System.Text.UTF8Encoding]::new($false)
  )
}

$gradleWrapper = Join-Path $projectRoot "android\gradlew.bat"
if (-not (Test-Path $gradleWrapper)) {
  throw "Falta android\gradlew.bat. Ejecuta primero npm run android:add."
}
& $gradleWrapper -p (Join-Path $projectRoot "android") assembleDebug
if ($LASTEXITCODE -ne 0) {
  throw "No se pudo compilar el APK de depuración."
}

$apk = Join-Path $projectRoot "android\app\build\outputs\apk\debug\app-debug.apk"
$output = Join-Path $projectRoot "dist\android"
New-Item -ItemType Directory -Force -Path $output | Out-Null
Copy-Item -LiteralPath $apk -Destination (Join-Path $output "Pertineo-debug.apk") -Force
Write-Host "APK creado en dist\android\Pertineo-debug.apk"
