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
        Write-Host "Building Windows ($BuildType)..."
        $buildArgs = @('build', 'windows', "--$buildTypeLower")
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

$runnerDir = Join-Path $repoRoot "build\windows\x64\runner\$BuildType"
if (-not (Test-Path $runnerDir)) {
    throw "Build output directory not found: $runnerDir"
}

$shortcutScript = Join-Path $PSScriptRoot 'create_desktop_shortcut.bat'
if (-not (Test-Path $shortcutScript)) {
    throw "Desktop shortcut script not found: $shortcutScript"
}
$shortcutFileName = '创建桌面快捷方式.bat'
Copy-Item -Path $shortcutScript -Destination (Join-Path $runnerDir $shortcutFileName) -Force

$distDir = Join-Path $repoRoot 'dist'
New-Item -ItemType Directory -Path $distDir -Force | Out-Null

$zipName = "ZakoViewer-$versionName-windows-x86_64-$buildTypeLower-portable.zip"
Get-ChildItem -Path $distDir -Filter "ZakoViewer-*-windows-*-$buildTypeLower-portable.zip" -ErrorAction SilentlyContinue |
    Remove-Item -Force
$zipPath = Join-Path $distDir $zipName

$stagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ("zako_portable_" + [System.Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null

try {
    # Copy runner output while preserving Flutter's data/flutter_assets & icudtl.dat
    # and excluding runtime ./data/{db,cache,logs,config} directories and symbol/linker bloat.
    $runtimeSubdirs = @('db', 'cache', 'logs', 'config')
    $excludedExtensions = @('.pdb', '.lib', '.exp', '.ilk', '.iobj', '.ipdb')
    Get-ChildItem -Path $runnerDir -Force | ForEach-Object {
        $destPath = Join-Path $stagingDir $_.Name
        if ($_.PSIsContainer -and $_.Name -ieq 'data') {
            New-Item -ItemType Directory -Path $destPath -Force | Out-Null
            Get-ChildItem -Path $_.FullName -Force | ForEach-Object {
                if ($_.PSIsContainer -and ($runtimeSubdirs -contains $_.Name.ToLowerInvariant())) {
                    return
                }
                Copy-Item -Path $_.FullName -Destination (Join-Path $destPath $_.Name) -Recurse -Force
            }
        }
        elseif (-not $_.PSIsContainer -and ($excludedExtensions -contains $_.Extension.ToLowerInvariant())) {
            return
        }
        else {
            Copy-Item -Path $_.FullName -Destination $destPath -Recurse -Force
        }
    }

    Get-ChildItem -Path $stagingDir -Recurse -File |
        Where-Object { $excludedExtensions -contains $_.Extension.ToLowerInvariant() } |
        Remove-Item -Force

    Copy-Item -Path $shortcutScript -Destination (Join-Path $stagingDir $shortcutFileName) -Force

    $peBinaries = Get-ChildItem -Path $stagingDir -Recurse -File |
        Where-Object { @('.exe', '.dll') -contains $_.Extension.ToLowerInvariant() }
    if (-not $peBinaries -or $peBinaries.Count -eq 0) {
        throw "PE architecture guard failed! No .exe or .dll binaries found in $stagingDir"
    }
    foreach ($bin in $peBinaries) {
        $bytes = [System.IO.File]::ReadAllBytes($bin.FullName)
        if ($bytes.Length -lt 64 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
            throw "Invalid PE header in $($bin.FullName)"
        }
        $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
        if ($peOffset -lt 0 -or ($peOffset + 6) -gt $bytes.Length) {
            throw "Invalid PE offset in $($bin.FullName)"
        }
        $machine = [BitConverter]::ToUInt16($bytes, $peOffset + 4)
        if ($machine -ne 0x8664) {
            $hexMachine = ('0x{0:X4}' -f $machine)
            throw "PE architecture guard failed for $($bin.Name): expected 0x8664 (x86_64), got $hexMachine"
        }
    }
    Write-Host "Verified $($peBinaries.Count) Windows PE binaries: all x86_64 (0x8664)"

    Compress-Archive -Path (Join-Path $stagingDir '*') -DestinationPath $zipPath -CompressionLevel Optimal
    $zipInfo = Get-Item -Path $zipPath
    $sizeMb = [Math]::Round($zipInfo.Length / 1MB, 2)
    Write-Host "Portable ZIP created: $zipPath ($($zipInfo.Length) bytes / $sizeMb MB)"
}
finally {
    if (Test-Path $stagingDir) {
        Remove-Item -Path $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
