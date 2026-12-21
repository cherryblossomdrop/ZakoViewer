[CmdletBinding()]
param(
    [ValidateSet('Windows', 'Android')]
    [string[]]$Platforms = @('Windows', 'Android'),

    [ValidateSet('Release', 'Debug')]
    [string[]]$BuildTypes = @('Release'),

    [switch]$AllBuildTypes
)

$ErrorActionPreference = 'Stop'

if ($AllBuildTypes) {
    $BuildTypes = @('Release', 'Debug')
}

$selectedPlatforms = @($Platforms | Select-Object -Unique)
$selectedBuildTypes = @($BuildTypes | Select-Object -Unique)

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$windowsScript = Join-Path $PSScriptRoot 'package_windows_portable.ps1'
$androidScript = Join-Path $PSScriptRoot 'package_android_apk.ps1'

Push-Location $repoRoot
try {
    Write-Host "Running serial 'flutter pub get' at $repoRoot..."
    & flutter pub get
    if ($LASTEXITCODE -ne 0) {
        throw "flutter pub get failed with exit code $LASTEXITCODE"
    }
}
finally {
    Pop-Location
}

$jobs = @()
foreach ($platform in $selectedPlatforms) {
    if ($jobs.Count -gt 0) {
        Start-Sleep -Seconds 3
    }
    $scriptPath = if ($platform -eq 'Windows') { $windowsScript } else { $androidScript }
    $job = Start-Job -Name "Build-$platform" -ScriptBlock {
        param($TargetScript, $Types, $WorkingDir)
        $ErrorActionPreference = 'Continue'
        Set-Location $WorkingDir
        foreach ($bt in $Types) {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $TargetScript -BuildType $bt -NoPub 2>&1 |
                ForEach-Object { $_.ToString() }
            if ($LASTEXITCODE -ne 0) {
                throw "$TargetScript ($bt) failed with exit code $LASTEXITCODE"
            }
        }
    } -ArgumentList $scriptPath, $selectedBuildTypes, $repoRoot

    $jobs += [PSCustomObject]@{
        Platform = $platform
        Job      = $job
    }
    Write-Host "Started parallel build job for $platform (JobId=$($job.Id), BuildTypes=$($selectedBuildTypes -join ', '))"
}

if ($jobs.Count -gt 0) {
    $null = Wait-Job -Job ($jobs | ForEach-Object { $_.Job })
}

$failedPlatforms = @()
foreach ($entry in $jobs) {
    $job = $entry.Job
    Write-Host ""
    Write-Host "=== $($entry.Platform) Build Output ==="
    try {
        Receive-Job -Job $job -ErrorAction Stop | ForEach-Object { Write-Host $_ }
        if ($job.State -ne 'Completed') {
            $failedPlatforms += "$($entry.Platform) (state=$($job.State))"
        }
    }
    catch {
        Write-Host "ERROR [$($entry.Platform)]: $_"
        $failedPlatforms += $entry.Platform
    }
    finally {
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    }
}

if ($failedPlatforms.Count -gt 0) {
    throw "Parallel build failed for platform(s): $($failedPlatforms -join ', ')"
}

$distDir = Join-Path $repoRoot 'dist'
Write-Host ""
Write-Host "=== Packaged Artifacts in $distDir ==="
if (Test-Path $distDir) {
    $packageFiles = Get-ChildItem -Path $distDir -File |
        Where-Object { $_.Extension -in '.apk', '.zip' } |
        Sort-Object Name
    if ($packageFiles.Count -gt 0) {
        $sumLines = foreach ($pkg in $packageFiles) {
            $hash = (Get-FileHash -Path $pkg.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            "$hash  $($pkg.Name)"
        }
        $shaSumsPath = Join-Path $distDir 'SHA256SUMS.txt'
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($shaSumsPath, (($sumLines -join "`n") + "`n"), $utf8NoBom)
        Write-Host "Generated checksum manifest: $shaSumsPath"
    }

    $artifacts = Get-ChildItem -Path $distDir -File | Sort-Object Name
    if ($artifacts.Count -eq 0) {
        Write-Host "(No artifacts found in $distDir)"
    }
    else {
        $artifacts |
            Select-Object Name,
                @{ Name = 'Bytes'; Expression = { $_.Length } },
                @{ Name = 'SizeMB'; Expression = { [Math]::Round($_.Length / 1MB, 2) } } |
            Format-Table -AutoSize |
            Out-String |
            Write-Host
    }
}
else {
    Write-Host "(dist directory does not exist: $distDir)"
}
