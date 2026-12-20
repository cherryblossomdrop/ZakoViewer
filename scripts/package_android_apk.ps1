[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string]$BuildType = 'Release',

    [switch]$SkipBuild,

    [switch]$NoPub
)

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$pubspecPath = Join-Path $repoRoot 'pubspec.yaml'
if (-not (Test-Path $pubspecPath)) {
    throw "pubspec.yaml not found at $pubspecPath"
}

$versionMatch = Select-String -Path $pubspecPath -Pattern '^\s*version\s*:\s*([^\s#]+)' | Select-Object -First 1
if (-not $versionMatch) {
    throw "Could not parse version from $pubspecPath"
}

$rawVersion = $versionMatch.Matches[0].Groups[1].Value.Trim()
$versionName = ($rawVersion -split '\+')[0]
$buildTypeLower = $BuildType.ToLowerInvariant()

if (-not $SkipBuild) {
    Push-Location $repoRoot
    try {
        Write-Host "Building Android APK ($BuildType, arm64-v8a only)..."
        $buildArgs = @('build', 'apk', "--$buildTypeLower", '--target-platform', 'android-arm64')
        if ($NoPub) {
            $buildArgs += '--no-pub'
        }
        & flutter @buildArgs
        if ($LASTEXITCODE -ne 0) {
            throw "flutter $($buildArgs -join ' ') failed with exit code $LASTEXITCODE"
        }
    }
    finally {
        Pop-Location
    }
}

$apkOutDir = Join-Path $repoRoot 'build\app\outputs\flutter-apk'
$apkName = "ZakoViewer-$versionName-arm64-v8a-$buildTypeLower.apk"
$sourceApk = Join-Path $apkOutDir "app-$buildTypeLower.apk"

$distDir = Join-Path $repoRoot 'dist'
New-Item -ItemType Directory -Path $distDir -Force | Out-Null
Get-ChildItem -Path $distDir -Filter "ZakoViewer-*-$buildTypeLower.apk" -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -ne $apkName } |
    Remove-Item -Force

$distApk = Join-Path $distDir $apkName
if (Test-Path $sourceApk) {
    Move-Item -Path $sourceApk -Destination $distApk -Force
} elseif (-not (Test-Path $distApk)) {
    throw "Built APK not found at $sourceApk and packaged APK not found at $distApk"
}

foreach ($cleanDir in @(
    $apkOutDir,
    (Join-Path $repoRoot "build\app\outputs\apk\$buildTypeLower")
)) {
    if (Test-Path $cleanDir) {
        Get-ChildItem -Path $cleanDir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in '.apk', '.sha1' } |
            Remove-Item -Force
    }
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($distApk)
try {
    $libEntries = $zip.Entries | Where-Object { $_.FullName -like 'lib/*' }
    $abis = $libEntries |
        ForEach-Object { ($_.FullName -split '/')[1] } |
        Where-Object { $_ } |
        Sort-Object -Unique
    $foreignEntries = $libEntries | Where-Object { $_.FullName -notmatch '^lib/arm64-v8a/' }
    if ($foreignEntries) {
        $badPaths = ($foreignEntries | Select-Object -ExpandProperty FullName) -join ', '
        throw "ABI purity guard failed! Non-arm64-v8a entries found: $badPaths"
    }
    if (-not ($abis -contains 'arm64-v8a')) {
        throw "ABI purity guard failed! Missing lib/arm64-v8a/ entries in $distApk"
    }
    Write-Host "Verified APK ABIs: $($abis -join ', ') ($($libEntries.Count) native libs)"
}
finally {
    $zip.Dispose()
}

$apkInfo = Get-Item -Path $distApk
$sizeMb = [Math]::Round($apkInfo.Length / 1MB, 2)
Write-Host "Android APK packaged to dist: $distApk ($($apkInfo.Length) bytes / $sizeMb MB)"
