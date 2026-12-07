$ErrorActionPreference = 'Stop'

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $projectRoot

$jdkCandidates = @(
  $env:JAVA_HOME,
  (Join-Path $env:ProgramFiles 'Eclipse Adoptium\jdk-21*'),
  (Join-Path $env:ProgramFiles 'Java\jdk-21*')
) | Where-Object { $_ }

$jdkPaths = foreach ($candidate in $jdkCandidates) {
  if (Test-Path (Join-Path $candidate 'bin\javac.exe')) {
    (Resolve-Path $candidate).Path
  } else {
    Get-ChildItem -Path $candidate -Directory -ErrorAction SilentlyContinue |
      Where-Object { Test-Path (Join-Path $_.FullName 'bin\javac.exe') } |
      Select-Object -ExpandProperty FullName
  }
}

$jdkPath = $null
foreach ($candidate in $jdkPaths) {
  $versionText = & (Join-Path $candidate 'bin\javac.exe') -version 2>&1 | Out-String
  if ($versionText -match 'javac\s+(?<major>\d+)' -and [int]$Matches.major -ge 21) {
    $jdkPath = $candidate
    break
  }
}

if (-not $jdkPath) {
  throw 'No encuentro un JDK 21. Instala Eclipse Temurin 21 y vuelve a ejecutar npm run android:apk.'
}

$sdkPath = $env:ANDROID_HOME
if (-not $sdkPath) { $sdkPath = $env:ANDROID_SDK_ROOT }
if (-not $sdkPath) { $sdkPath = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
if (-not (Test-Path (Join-Path $sdkPath 'platforms\android-36\android.jar'))) {
  throw "No encuentro Android SDK Platform 36 en $sdkPath. Instálalo desde Android SDK Manager."
}

$env:JAVA_HOME = $jdkPath
$env:ANDROID_HOME = $sdkPath
$env:ANDROID_SDK_ROOT = $sdkPath
$env:Path = "$(Join-Path $jdkPath 'bin');$(Join-Path $sdkPath 'platform-tools');$env:Path"

& npm.cmd run build
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& (Join-Path $projectRoot 'node_modules\.bin\cap.cmd') sync android
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Push-Location (Join-Path $projectRoot 'android')
try {
  & .\gradlew.bat assembleDebug
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
  Pop-Location
}
