# Builds a release of the app and leaves it in client\release\<version>\ (not in git):
#   UDCLibrary-<version>-windows.zip   portable Windows app (unzip anywhere, run udc_library.exe)
#   UDCLibrary-<version>-android.apk   Android (arm64-v8a, any recent phone), signed with the key in key.properties
# It asks for the key's password (hidden) and uses it only while building; it is never written to a file.
# Run from the client folder:
#     powershell -ExecutionPolicy Bypass -File .\release.ps1
$ErrorActionPreference = "Stop"
$root  = $PSScriptRoot
$build = Join-Path $root "build"

$version = ((Get-Content (Join-Path $root "app\pubspec.yaml")) -match '^version:')[0] -replace '^version:\s*([^+\s]+).*', '$1'
$theme = Get-Content (Join-Path $root "app\lib\core\theme.dart") -Raw
if ($theme -notmatch "kAppVersion = '$([regex]::Escape($version))'") {
    throw "pubspec.yaml says $version but kAppVersion in theme.dart differs: make them equal."
}
$keyProps = Join-Path $root "key.properties"
if (-not (Test-Path $keyProps)) {
    throw "client\key.properties is missing: the APK would be signed with the debug key (see client\README.md)."
}
# key.properties says where the key is and its name; the password is asked here and never written down
$props = @{}
foreach ($line in Get-Content $keyProps) {
    if ($line -match '^\s*([A-Za-z]+)\s*=\s*(.*?)\s*$') { $props[$Matches[1]] = $Matches[2] }
}
if ($props.ContainsKey('storePassword') -or $props.ContainsKey('keyPassword')) {
    throw "client\key.properties has a password written in it: delete the storePassword and keyPassword lines (release.ps1 asks for it)."
}
$keystore = $props['storeFile']
$alias = $props['keyAlias']
if (-not $keystore -or -not (Test-Path $keystore)) { throw "The key in key.properties (storeFile=$keystore) does not exist." }
if (-not $alias) { throw "key.properties needs keyAlias=..." }
$keytool = (Get-Command keytool -ErrorAction SilentlyContinue).Source
if (-not $keytool) { $keytool = "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" }

$secure = Read-Host "Password of the signing key ($alias)" -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try { $env:BUDC_STORE_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
# check it now, not after minutes of building (keytool reads it from the environment, not the command line)
& $keytool -list -keystore $keystore -alias $alias -storepass:env BUDC_STORE_PASSWORD *> $null
if ($LASTEXITCODE -ne 0) {
    Remove-Item Env:BUDC_STORE_PASSWORD -ErrorAction SilentlyContinue
    throw "Wrong password (or the key has no alias '$alias')."
}

& (Join-Path $root "setup.ps1")
$out = Join-Path $root "release\$version"
New-Item -ItemType Directory -Force $out | Out-Null

Push-Location $build
try {
    flutter test
    if ($LASTEXITCODE -ne 0) { throw "flutter test failed" }
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed" }
    # only arm64 (every recent phone): a third of the work and of the memory of building the three kinds
    flutter build apk --release --split-per-abi --target-platform android-arm64
    if ($LASTEXITCODE -ne 0) {
        # the first build of the day may run short of memory; the second reuses what the first finished
        Write-Host "The APK build failed; trying once more..."
        flutter build apk --release --split-per-abi --target-platform android-arm64
        if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed (close the AI service and other big programs and try again)" }
    }
} finally {
    # the password leaves the environment, and Gradle's background process (which keeps its own copy) stops
    Remove-Item Env:BUDC_STORE_PASSWORD -ErrorAction SilentlyContinue
    if (Test-Path (Join-Path $build "android\gradlew.bat")) { & (Join-Path $build "android\gradlew.bat") -p (Join-Path $build "android") --stop *> $null }
    Pop-Location
}

$zip = Join-Path $out "UDCLibrary-$version-windows.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $build "build\windows\x64\runner\Release\*") -DestinationPath $zip
Copy-Item (Join-Path $build "build\app\outputs\flutter-apk\app-arm64-v8a-release.apk") `
          (Join-Path $out "UDCLibrary-$version-android.apk") -Force

Write-Host ""
Write-Host "Release $version in $out"
Get-ChildItem $out | ForEach-Object { "  {0}  ({1:N1} MB)" -f $_.Name, ($_.Length / 1MB) }
