param(
    [Parameter(Mandatory)][string]$RustDeskSource,
    [Parameter(Mandatory)][string]$FlutterSdk
)
$ErrorActionPreference = 'Stop'
$src = (Resolve-Path -LiteralPath $RustDeskSource).Path
$sdk = (Resolve-Path -LiteralPath $FlutterSdk).Path
$cli = Join-Path $sdk 'bin/flutter.bat'
$sdkInfo = Get-Content (Join-Path $sdk 'bin/cache/flutter.version.json') -Raw | ConvertFrom-Json
if ($sdkInfo.frameworkRevision -ne 'dec2ee5c1f98f8e84a7d5380c05eb8a3d0a81668') {
    throw 'This build uses Flutter 3.24.5 stable.'
}
$ui = Join-Path $src flutter
foreach ($name in 'lib/generated_bridge.dart','lib/generated_bridge.freezed.dart') {
    if (!(Test-Path -LiteralPath (Join-Path $ui $name))) { throw "Missing RustDesk 1.5.3 bridge input: $name" }
}
$patch = Join-Path $src '.github/patches/flutter_3.24.4_dropdown_menu_enableFilter.diff'
git -C $sdk apply --reverse --check --quiet $patch 2>$null
if ($LASTEXITCODE -ne 0) {
    git -C $sdk apply $patch
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the upstream Flutter SDK patch.' }
}
Push-Location $ui
try {
    $env:FLUTTER_ROOT = $sdk
    & (Join-Path $sdk 'bin/cache/dart-sdk/bin/dart.exe') pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { throw 'Could not resolve the locked dependencies.' }
    $defines = @('DISPLAY_HOST','DISPLAY_PEER_ID') | ForEach-Object {
        $value = [Environment]::GetEnvironmentVariable($_)
        if ($value) { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$_=$value")) }
    }
    $defineArgs = @()
    if ($defines) { $defineArgs += "-dDartDefines=$($defines -join ',')" }
    & $cli assemble @defineArgs --no-version-check --output build/r5-aot `
        -dTargetPlatform=android -dBuildMode=release `
        -dAndroidArchs=android-arm64 -dMinSdkVersion=22 -dTreeShakeIcons=true `
        android_aot_bundle_release_android-arm64
    if ($LASTEXITCODE -ne 0) { throw 'Android release compilation failed.' }
    Get-FileHash -Algorithm SHA256 -LiteralPath 'build/r5-aot/arm64-v8a/app.so'
} finally {
    Pop-Location
}
