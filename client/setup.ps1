# Prepares the Flutter project: client/build = Flutter's platform folders + this app's code (client/app).
# client/build is generated (not in git); run this again after changing anything in client/app.
# Run from the client folder:
#     powershell -ExecutionPolicy Bypass -File .\setup.ps1
$ErrorActionPreference = "Stop"
$root  = $PSScriptRoot
$build = Join-Path $root "build"

if (-not (Test-Path $build)) {
    flutter create --project-name udc_library --org local.udclibrary --platforms=windows,android $build
}

# Copy this project's code over the generated template
Copy-Item (Join-Path $root "app\pubspec.yaml") $build -Force
$lib = Join-Path $build "lib"
if (Test-Path $lib) { Remove-Item $lib -Recurse -Force }
Copy-Item (Join-Path $root "app\lib") $lib -Recurse -Force
$tests = Join-Path $build "test"
if (Test-Path $tests) { Remove-Item $tests -Recurse -Force }
# widget tests (flutter test): screens drawn at laptop and phone sizes, English and Spanish
if (Test-Path (Join-Path $root "app\test")) { Copy-Item (Join-Path $root "app\test") $tests -Recurse -Force }
# pictures used by the app and by flutter_launcher_icons (the app icon)
$assets = Join-Path $build "assets"
if (Test-Path $assets) { Remove-Item $assets -Recurse -Force }
if (Test-Path (Join-Path $root "app\assets")) { Copy-Item (Join-Path $root "app\assets") $assets -Recurse -Force }

# Android: internet permission, plain-HTTP over Tailscale, app name; notifications and the foreground service
# that keeps an upload going with the phone locked (core/notify.dart, flutter_local_notifications)
$manifest = Join-Path $build "android\app\src\main\AndroidManifest.xml"
if (Test-Path $manifest) {
    $xml = Get-Content $manifest -Raw
    if ($xml -notmatch "android.permission.INTERNET") {
        $xml = $xml -replace "<application", ("<uses-permission android:name=`"android.permission.INTERNET`"/>`n    <application")
    }
    if ($xml -notmatch "usesCleartextTraffic") {
        $xml = $xml -replace "<application", "<application android:usesCleartextTraffic=`"true`""
    }
    foreach ($perm in @('POST_NOTIFICATIONS', 'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_DATA_SYNC')) {
        if ($xml -notmatch "android.permission.$perm`"") {
            $xml = $xml -replace "<application", ("<uses-permission android:name=`"android.permission.$perm`"/>`n    <application")
        }
    }
    if ($xml -notmatch "flutterlocalnotifications.ForegroundService") {
        $xml = $xml -replace "</application>", ("    <service android:name=`"com.dexterous.flutterlocalnotifications.ForegroundService`"`n" +
            "            android:exported=`"false`" android:stopWithTask=`"false`" android:foregroundServiceType=`"dataSync`"/>`n    </application>")
    }
    $xml = $xml -replace 'android:label="[^"]*"', 'android:label="UDC Library"'
    Set-Content $manifest $xml -Encoding UTF8
}

# Android Gradle fixes (tested with Flutter 3.47 / AGP 9.1):
# - flutter_local_notifications needs desugaring and compileSdk 37, and AGP 9.1.1 to find the SDK platform
#   "android-37.0" (9.1.0 looks for "android-37"); targetSdk stays Flutter's
# - the template's kotlin { } block needs the Kotlin plugin: Flutter's template turns AGP's built-in Kotlin
#   off (android.builtInKotlin=false) because plugins such as file_picker still apply the Kotlin plugin
$gradle = Join-Path $build "android\app\build.gradle.kts"
if (Test-Path $gradle) {
    $kts = Get-Content $gradle -Raw
    $before = $kts
    if ($kts -notmatch "isCoreLibraryDesugaringEnabled") {
        $kts = $kts -replace '(compileOptions \{)', "`$1`n        isCoreLibraryDesugaringEnabled = true"
        $kts = $kts.TrimEnd() + "`n`ndependencies {`n    coreLibraryDesugaring(`"com.android.tools:desugar_jdk_libs:2.1.4`")`n}`n"
    }
    $kts = $kts -replace 'compileSdk = flutter\.compileSdkVersion', 'compileSdk = maxOf(flutter.compileSdkVersion, 37)'
    $props = Join-Path $build "android\gradle.properties"
    $builtIn = (Test-Path $props) -and ((Get-Content $props -Raw) -match 'android.builtInKotlin=true')
    if (-not $builtIn -and $kts -notmatch 'org.jetbrains.kotlin.android') {
        $kts = $kts -replace '(id\("com.android.application"\)\r?\n)', "`$1    id(`"org.jetbrains.kotlin.android`")`n"
    }
    if ($kts -ne $before) { Set-Content $gradle $kts -Encoding UTF8 }
}
# Gradle's memory: the template lets it take 8 GB; on a 16 GB laptop that also runs the server, the AI and
# VS Code, the release build ran out of memory ("garbage collector is thrashing", failing in packageRelease)
$gprops = Join-Path $build "android\gradle.properties"
if (Test-Path $gprops) {
    $gp = Get-Content $gprops -Raw
    $gp2 = $gp -replace '-Xmx8G', '-Xmx4G' -replace 'MaxMetaspaceSize=4G', 'MaxMetaspaceSize=1G' -replace 'ReservedCodeCacheSize=512m', 'ReservedCodeCacheSize=256m'
    if ($gp2 -ne $gp) { Set-Content $gprops $gp2 -Encoding UTF8 }
}
$settings = Join-Path $build "android\settings.gradle.kts"
if (Test-Path $settings) {
    $st = Get-Content $settings -Raw
    if ($st -match 'id\("com.android.application"\) version "9\.1\.0"') {
        Set-Content $settings ($st -replace 'version "9\.1\.0"', 'version "9.1.1"') -Encoding UTF8
    }
}

# Android: release signing with our own key, if client\key.properties exists (never in git; see README).
# key.properties holds only where the key is (storeFile) and its name (keyAlias), never the passwords.
$keyProps = Join-Path $root "key.properties"
if ((Test-Path $keyProps) -and (Test-Path $gradle)) {
    Copy-Item $keyProps (Join-Path $build "android\key.properties") -Force
    $kts = Get-Content $gradle -Raw
    if ($kts -notmatch "keystoreProperties") {
        $kts = "import java.io.FileInputStream`nimport java.util.Properties`n`n" + $kts
        $kts = $kts -replace '(?s)(plugins \{.*?\r?\n\}\r?\n)', ("`$1`n" +
            "// release key: android/key.properties (copied by client/setup.ps1 from client/key.properties)`n" +
            "val keystoreProperties = Properties()`n" +
            "val keystorePropertiesFile = rootProject.file(`"key.properties`")`n" +
            "if (keystorePropertiesFile.exists()) { keystoreProperties.load(FileInputStream(keystorePropertiesFile)) }`n")
        $kts = $kts -replace '(\n    buildTypes \{)', ("`n    signingConfigs {`n" +
            "        create(`"release`") {`n" +
            "            keyAlias = keystoreProperties[`"keyAlias`"] as String?`n" +
            "            storeFile = (keystoreProperties[`"storeFile`"] as String?)?.let { file(it) }`n" +
            "            // the passwords are not written anywhere: client/release.ps1 asks for them and passes them`n" +
            "            // to this build only, in these environment variables`n" +
            "            storePassword = System.getenv(`"BUDC_STORE_PASSWORD`")`n" +
            "            keyPassword = System.getenv(`"BUDC_KEY_PASSWORD`") ?: System.getenv(`"BUDC_STORE_PASSWORD`")`n" +
            "        }`n" +
            "    }`n`$1")
        $kts = $kts -replace 'signingConfig = signingConfigs\.getByName\("debug"\)',
            'signingConfig = signingConfigs.getByName(if (keystorePropertiesFile.exists()) "release" else "debug")'
        Set-Content $gradle $kts -Encoding UTF8
    }
    # a build prepared before the passwords left key.properties: read them from the environment instead
    if ($kts -match 'keystoreProperties\["storePassword"\]') {
        $kts = $kts -replace 'storePassword = keystoreProperties\["storePassword"\] as String\?', 'storePassword = System.getenv("BUDC_STORE_PASSWORD")'
        $kts = $kts -replace 'keyPassword = keystoreProperties\["keyPassword"\] as String\?', 'keyPassword = System.getenv("BUDC_KEY_PASSWORD") ?: System.getenv("BUDC_STORE_PASSWORD")'
        Set-Content $gradle $kts -Encoding UTF8
    }
    Write-Host "Android release builds are signed with the key in key.properties."
}

# Windows: window title
$main = Join-Path $build "windows\runner\main.cpp"
if (Test-Path $main) {
    $cpp = Get-Content $main -Raw
    $cpp = $cpp -replace 'L"udc_library"', 'L"UDC Library"'
    Set-Content $main $cpp -Encoding UTF8
}

Push-Location $build
flutter pub get
# the app icon (Windows .ico and Android launcher icons) from assets\icon (drawn by app\tool\make_icon.dart)
if (Test-Path (Join-Path $build "assets\icon\app_icon.png")) { dart run flutter_launcher_icons }
Pop-Location

Write-Host ""
Write-Host "Ready. Next steps (inside the client\build folder):"
Write-Host "  flutter run -d windows                      test on this PC"
Write-Host "  flutter build windows --release             portable Windows app"
Write-Host "  flutter build apk --release --split-per-abi Android APK"
