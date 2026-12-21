param(
    [string]$BaseCommit = "",
    [switch]$SyncLoc,
    [switch]$Verify
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $RepoRoot
$ExitCode = 0

try {
    $LibSoftDartLoc = 600
    $LibHardDartLoc = 800
    $TestHardDartLoc = 1000
    $IndexPath = Join-Path $RepoRoot "CODEBASE_INDEX.md"

    # 1. 解析锚点 LAST_INDEXED_COMMIT
    if ([string]::IsNullOrWhiteSpace($BaseCommit) -and (Test-Path $IndexPath)) {
        $headerText = (Get-Content -Path $IndexPath -TotalCount 10 -Encoding UTF8) -join "`n"
        if ($headerText -match 'LAST_INDEXED_COMMIT=([0-9a-fA-F]+)') {
            $BaseCommit = $Matches[1]
        }
    }

    $HeadCommit = (git rev-parse --short HEAD 2>$null)
    if ($LASTEXITCODE -ne 0) { $HeadCommit = "UNKNOWN" }

    # 2. 分区归类函数（严格对应 CODEBASE_INDEX.md 的 @SEC1..@SEC5）
    $Sec1Exact = @(
        "pubspec.yaml",
        "analysis_options.yaml",
        "lib/main.dart",
        "lib/app.dart",
        "android/app/build.gradle.kts",
        "android/app/src/main/AndroidManifest.xml",
        "android/app/src/main/res/xml/file_paths.xml",
        "windows/runner/CMakeLists.txt",
        "windows/runner/main.cpp",
        "windows/runner/win32_window.cpp",
        "windows/runner/Runner.rc"
    )

    function Get-IndexSection([string]$RelPath) {
        $p = $RelPath.Replace('\', '/')
        if ($Sec1Exact -contains $p) { return "@SEC1_ENTRY_HOST" }
        if ($p -like "android/app/src/main/kotlin/*.kt") { return "@SEC1_ENTRY_HOST" }
        if ($p -like "lib/core/*.dart") { return "@SEC2_CORE" }
        if ($p -like "lib/data/*.dart" -or $p -like "lib/shared/*.dart") { return "@SEC3_DATA_SHARED" }
        if ($p -like "lib/features/*.dart") { return "@SEC4_FEATURES" }
        if ($p -like "lib/*.dart") { return "@UNMAPPED_LIB" }
        if ($p -like "test/*.dart") { return "@SEC5_TESTS_SCRIPTS" }
        if ($p -match '^scripts/[^/]+\.(ps1|bat|dart)$') { return "@SEC5_TESTS_SCRIPTS" }
        return $null
    }

    function Get-ExactLoc([string]$RelPath) {
        $full = Join-Path $RepoRoot $RelPath
        if (-not (Test-Path $full -PathType Leaf)) { return 0 }
        return [System.Linq.Enumerable]::Count([System.IO.File]::ReadLines($full))
    }

    # 3. 收集增量变动文件（git diff + git status）
    $DeltaMap = [ordered]@{}
    if (-not [string]::IsNullOrWhiteSpace($BaseCommit)) {
        $diffLines = git diff --name-status "$BaseCommit..HEAD" 2>$null
        foreach ($line in $diffLines) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $cols = $line -split "`t"
            $status = $cols[0].Trim()
            if ($status -like "R*") {
                $oldP = $cols[1].Replace('\', '/')
                $newP = $cols[2].Replace('\', '/')
                if (Get-IndexSection $oldP) { $DeltaMap[$oldP] = "D" }
                if (Get-IndexSection $newP) { $DeltaMap[$newP] = "R($oldP)" }
            } else {
                $path = $cols[1].Replace('\', '/')
                if (Get-IndexSection $path) { $DeltaMap[$path] = $status.Substring(0, 1) }
            }
        }
    }

    $statusLines = git status --porcelain 2>$null
    foreach ($line in $statusLines) {
        if ($line.Length -lt 4) { continue }
        $xy = $line.Substring(0, 2)
        $rawPath = $line.Substring(3).Trim().Trim('"')
        if ($rawPath -match ' -> ') {
            $parts = $rawPath -split ' -> '
            $oldP = $parts[0].Replace('\', '/')
            $newP = $parts[1].Replace('\', '/')
            if (Get-IndexSection $oldP) { $DeltaMap[$oldP] = "D" }
            if (Get-IndexSection $newP) { $DeltaMap[$newP] = "R($oldP)" }
            continue
        }
        $p = $rawPath.Replace('\', '/')
        if (-not (Get-IndexSection $p)) { continue }
        if ($xy -match '\?|A') { $DeltaMap[$p] = "A" }
        elseif ($xy -match 'D') { $DeltaMap[$p] = "D" }
        else { $DeltaMap[$p] = "M" }
    }

    # 4. 全量枚举 5 个分区用于纯终端精确统计（不向 Agent 输出源码内容）
    $AllIndexed = New-Object System.Collections.Generic.List[string]
    foreach ($f in $Sec1Exact) {
        if (Test-Path (Join-Path $RepoRoot $f) -PathType Leaf) { $AllIndexed.Add($f) }
    }
    $ScanDirs = @(
        @{ Dir = "android/app/src/main/kotlin"; Filter = "*.kt"; Recurse = $true },
        @{ Dir = "lib/core"; Filter = "*.dart"; Recurse = $true },
        @{ Dir = "lib/data"; Filter = "*.dart"; Recurse = $true },
        @{ Dir = "lib/shared"; Filter = "*.dart"; Recurse = $true },
        @{ Dir = "lib/features"; Filter = "*.dart"; Recurse = $true },
        @{ Dir = "lib"; Filter = "*.dart"; Recurse = $true },
        @{ Dir = "test"; Filter = "*.dart"; Recurse = $true },
        @{ Dir = "scripts"; Filter = "*.*"; Recurse = $false }
    )
    foreach ($cfg in $ScanDirs) {
        $dirPath = Join-Path $RepoRoot $cfg.Dir
        if (-not (Test-Path $dirPath)) { continue }
        $items = Get-ChildItem -Path $dirPath -Filter $cfg.Filter -File -Recurse:$cfg.Recurse
        foreach ($item in $items) {
            $rel = $item.FullName.Substring($RepoRoot.Length + 1).Replace('\', '/')
            if ((Get-IndexSection $rel) -and (-not $AllIndexed.Contains($rel))) {
                $AllIndexed.Add($rel)
            }
        }
    }

    $SecStats = [ordered]@{
        "@SEC1_ENTRY_HOST"    = @{ Files = 0; Loc = 0 }
        "@SEC2_CORE"          = @{ Files = 0; Loc = 0 }
        "@SEC3_DATA_SHARED"   = @{ Files = 0; Loc = 0 }
        "@SEC4_FEATURES"      = @{ Files = 0; Loc = 0 }
        "@SEC5_TESTS_SCRIPTS" = @{ Files = 0; Loc = 0 }
    }

    $LibCount = 0; $LibLoc = 0
    $TestCount = 0; $TestLoc = 0
    $HostCount = 0; $HostLoc = 0
    $SoftWarnDart = New-Object System.Collections.Generic.List[string]
    $HardFailDart = New-Object System.Collections.Generic.List[string]
    $MaxLibLoc = 0; $MaxLibPath = ""
    $MaxTestLoc = 0; $MaxTestPath = ""
    $AllModulesSet = New-Object System.Collections.Generic.HashSet[string]
    $EncapModulesSet = New-Object System.Collections.Generic.HashSet[string]

    $DiskLocMap = [ordered]@{}
    $DiskSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    foreach ($rel in $AllIndexed) {
        $sec = Get-IndexSection $rel
        $loc = Get-ExactLoc $rel
        $DiskLocMap[$rel] = $loc
        [void]$DiskSet.Add($rel)
        if ($SecStats.Contains($sec)) {
            $SecStats[$sec].Files++
            $SecStats[$sec].Loc += $loc
        }

        if ($rel -like "lib/*") { $LibCount++; $LibLoc += $loc }
        elseif ($rel -like "test/*") { $TestCount++; $TestLoc += $loc }
        else { $HostCount++; $HostLoc += $loc }

        if ($rel -cmatch '^lib/(core|data|features)/([^/]+)/(.+)$') {
            $modId = "$($Matches[1])/$($Matches[2])"
            [void]$AllModulesSet.Add($modId)
            $innerRel = $Matches[3]
            if (($innerRel -notmatch '/') -and $innerRel.EndsWith('_api.dart')) {
                [void]$EncapModulesSet.Add($modId)
            }
        }

        if ($rel -like "lib/*.dart") {
            if ($loc -gt $MaxLibLoc) { $MaxLibLoc = $loc; $MaxLibPath = $rel }
            if ($loc -gt $LibHardDartLoc) {
                $HardFailDart.Add("$rel | $loc LOC (lib hard limit $LibHardDartLoc)")
            } elseif ($loc -gt $LibSoftDartLoc) {
                $SoftWarnDart.Add("$rel | $loc LOC")
            }
        } elseif ($rel -like "test/*.dart") {
            if ($loc -gt $MaxTestLoc) { $MaxTestLoc = $loc; $MaxTestPath = $rel }
            if ($loc -gt $TestHardDartLoc) {
                $HardFailDart.Add("$rel | $loc LOC (test hard limit $TestHardDartLoc)")
            }
        }
    }

    $SortedAllModules = [string[]]@($AllModulesSet)
    [System.Array]::Sort($SortedAllModules, [System.StringComparer]::Ordinal)
    $SortedEncapModules = [string[]]@($EncapModulesSet)
    [System.Array]::Sort($SortedEncapModules, [System.StringComparer]::Ordinal)
    $SortedRemainModules = [string[]]@($SortedAllModules | Where-Object { -not $EncapModulesSet.Contains($_) })

    $TotalModCount = $SortedAllModules.Count
    $EncapModCount = $SortedEncapModules.Count
    $RemainModCount = $SortedRemainModules.Count
    $EncapPct = if ($TotalModCount -eq 0) {
        "0.0"
    } else {
        [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, "{0:F1}", ($EncapModCount * 100.0 / $TotalModCount))
    }

    $TotalFiles = $LibCount + $TestCount + $HostCount
    $TotalLoc = $LibLoc + $TestLoc + $HostLoc
    $UnderHardLimitFlag = if ($HardFailDart.Count -eq 0) { "TRUE" } else { "FALSE" }

    # 4.5 全盘路径对账与可选确定性行数同步 (-SyncLoc)
    $IndexedMap = [ordered]@{}
    $DuplicateInIndex = New-Object System.Collections.Generic.List[string]
    $SyncedLocList = New-Object System.Collections.Generic.List[string]

    if (Test-Path $IndexPath -PathType Leaf) {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $rawIndex = [System.IO.File]::ReadAllText($IndexPath, [System.Text.Encoding]::UTF8)
        $lineEnding = if ($rawIndex.Contains("`r`n")) { "`r`n" } else { "`n" }
        $hasTrailingNewline = $rawIndex.EndsWith("`n")
        $rawLines = $rawIndex -split "\r?\n"
        if ($hasTrailingNewline -and $rawLines.Count -gt 0 -and $rawLines[$rawLines.Count - 1] -eq "") {
            if ($rawLines.Count -gt 1) {
                $rawLines = $rawLines[0..($rawLines.Count - 2)]
            } else {
                $rawLines = @()
            }
        }

        $indexModified = $false
        $updatedLines = New-Object System.Collections.Generic.List[string]
        foreach ($line in $rawLines) {
            $outLine = $line
            if ($line -match '^(-\s+`([^`]+)`\s*\|\s*)(\d+)(\s*\|.*)$') {
                $prefix = $Matches[1]
                $entryPath = $Matches[2].Replace('\', '/')
                $entryLoc = [int]$Matches[3]
                $suffix = $Matches[4]

                if ($IndexedMap.Contains($entryPath)) {
                    $DuplicateInIndex.Add($entryPath)
                } else {
                    $IndexedMap[$entryPath] = $entryLoc
                }

                if ($SyncLoc -and $DiskSet.Contains($entryPath)) {
                    $actualLoc = $DiskLocMap[$entryPath]
                    if ($entryLoc -ne $actualLoc) {
                        $outLine = "$prefix$actualLoc$suffix"
                        $IndexedMap[$entryPath] = $actualLoc
                        $SyncedLocList.Add("$entryPath | $entryLoc -> $actualLoc")
                        $indexModified = $true
                    }
                }
            }
            $updatedLines.Add($outLine)
        }

        if ($SyncLoc -and $indexModified) {
            $newText = ($updatedLines -join $lineEnding)
            if ($hasTrailingNewline) {
                $newText += $lineEnding
            }
            [System.IO.File]::WriteAllText($IndexPath, $newText, $utf8NoBom)
        }
    }

    $MissingInIndex = @($DiskSet | Where-Object { -not $IndexedMap.Contains($_) })
    [System.Array]::Sort($MissingInIndex, [System.StringComparer]::Ordinal)

    $GhostInIndex = @($IndexedMap.Keys | Where-Object { -not $DiskSet.Contains($_) })
    [System.Array]::Sort($GhostInIndex, [System.StringComparer]::Ordinal)

    $MissingByBase = @{}
    foreach ($mp in $MissingInIndex) {
        $baseName = [System.IO.Path]::GetFileName($mp).ToLowerInvariant()
        if (-not $MissingByBase.ContainsKey($baseName)) {
            $MissingByBase[$baseName] = New-Object System.Collections.Generic.List[string]
        }
        $MissingByBase[$baseName].Add($mp)
    }

    $RenameCandidates = New-Object System.Collections.Generic.List[string]
    foreach ($gp in $GhostInIndex) {
        $baseName = [System.IO.Path]::GetFileName($gp).ToLowerInvariant()
        if ($MissingByBase.ContainsKey($baseName)) {
            $RenameCandidates.Add("$gp -> $($MissingByBase[$baseName] -join ', ')")
        }
    }

    $LocDrift = New-Object System.Collections.Generic.List[string]
    $SortedIndexedKeys = [string[]]@($IndexedMap.Keys)
    [System.Array]::Sort($SortedIndexedKeys, [System.StringComparer]::Ordinal)
    foreach ($ip in $SortedIndexedKeys) {
        if ($DiskSet.Contains($ip)) {
            $idxLoc = $IndexedMap[$ip]
            $realLoc = $DiskLocMap[$ip]
            if ($idxLoc -ne $realLoc) {
                $LocDrift.Add("$ip | index=$idxLoc -> disk=$realLoc")
            }
        }
    }

    # 5. 输出结构化结果
    Write-Output "=== INDEX DELTA REPORT ==="
    Write-Output "BASE_COMMIT=$(if ($BaseCommit) { $BaseCommit } else { 'NONE (working tree only)' })"
    Write-Output "HEAD_COMMIT=$HeadCommit"
    Write-Output ""
    Write-Output "--- CHANGED FILES (ONLY READ A/M/R FILES BELOW) ---"
    if ($DeltaMap.Count -eq 0) {
        Write-Output "(No indexed file changes detected)"
    } else {
        foreach ($kv in $DeltaMap.GetEnumerator()) {
            $sec = Get-IndexSection $kv.Key
            $loc = if ($kv.Value -eq "D") { 0 } else { Get-ExactLoc $kv.Key }
            Write-Output "[$($kv.Value)] $sec | $($kv.Key) | $loc"
        }
    }
    Write-Output ""
    Write-Output "--- FULL INDEX RECONCILIATION ---"
    Write-Output "INDEXED_ENTRIES=$($IndexedMap.Count) | DISK_TRACKED=$($DiskSet.Count) | MISSING_IN_INDEX=$($MissingInIndex.Count) | GHOST_IN_INDEX=$($GhostInIndex.Count) | DUPLICATE_IN_INDEX=$($DuplicateInIndex.Count) | RENAME_CANDIDATES=$($RenameCandidates.Count) | LOC_DRIFT=$($LocDrift.Count)"
    Write-Output "MISSING_IN_INDEX ($($MissingInIndex.Count)):"
    if ($MissingInIndex.Count -eq 0) {
        Write-Output "  (none)"
    } else {
        foreach ($mp in $MissingInIndex) {
            $sec = Get-IndexSection $mp
            Write-Output "  + $sec | $mp | $($DiskLocMap[$mp])"
        }
    }
    Write-Output "GHOST_IN_INDEX ($($GhostInIndex.Count)):"
    if ($GhostInIndex.Count -eq 0) {
        Write-Output "  (none)"
    } else {
        foreach ($gp in $GhostInIndex) {
            Write-Output "  - $gp | index=$($IndexedMap[$gp])"
        }
    }
    if ($DuplicateInIndex.Count -gt 0) {
        Write-Output "DUPLICATE_IN_INDEX ($($DuplicateInIndex.Count)):"
        foreach ($dp in $DuplicateInIndex) {
            Write-Output "  ! $dp"
        }
    }
    Write-Output "RENAME_CANDIDATES ($($RenameCandidates.Count)):"
    if ($RenameCandidates.Count -eq 0) {
        Write-Output "  (none)"
    } else {
        foreach ($rc in $RenameCandidates) {
            Write-Output "  ~ $rc"
        }
    }
    if ($SyncLoc) {
        Write-Output "SYNC_LOC_UPDATED ($($SyncedLocList.Count)):"
        if ($SyncedLocList.Count -eq 0) {
            Write-Output "  (none)"
        } else {
            foreach ($sl in $SyncedLocList) {
                Write-Output "  = $sl"
            }
        }
    }
    Write-Output "LOC_DRIFT ($($LocDrift.Count)):"
    if ($LocDrift.Count -eq 0) {
        Write-Output "  (none)"
    } else {
        foreach ($ld in $LocDrift) {
            Write-Output "  ~ $ld"
        }
    }
    Write-Output ""
    Write-Output "--- READY-TO-PASTE HEADER STATS ---"
    Write-Output "LAST_INDEXED_COMMIT=$HeadCommit | TOTAL_FILES=$TotalFiles | TOTAL_LOC=$TotalLoc | ALL_LIB<=800_TEST<=1000_LOC=$UnderHardLimitFlag | MODULES_ENCAPSULATED=$EncapModCount/$TotalModCount($EncapPct%)"
    $subStr = ($SecStats.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value.Files)/$($_.Value.Loc)" }) -join " | "
    Write-Output "SUBTOTALS: $subStr"
    Write-Output "README_BREAKDOWN: lib/=$LibCount/$LibLoc | test/=$TestCount/$TestLoc | host_scripts=$HostCount/$HostLoc"
    Write-Output "LOC_MAX: lib_max=$MaxLibLoc/$LibHardDartLoc ($MaxLibPath) | test_max=$MaxTestLoc/$TestHardDartLoc ($MaxTestPath)"
    Write-Output ""
    Write-Output "--- READY-TO-PASTE DECOUPLING PROGRESS (@SEC0) ---"
    Write-Output "## @SEC0 DECOUPLING_PROGRESS"
    Write-Output "- ``已封口: $EncapModCount / 总模块: $TotalModCount ($EncapPct%) | 待封口: $RemainModCount``"
    $EncapListStr = if ($EncapModCount -eq 0) {
        "none"
    } else {
        ($SortedEncapModules | ForEach-Object { "``$_``" }) -join ", "
    }
    Write-Output "- ``Encapsulated`` ($EncapModCount): $EncapListStr"
    Write-Output "- ``Remaining`` ($RemainModCount):"
    foreach ($layer in @("core", "data", "features")) {
        $prefix = "$layer/"
        $layerRemain = @(
            $SortedRemainModules |
                Where-Object { $_.StartsWith($prefix) } |
                ForEach-Object { $_.Substring($prefix.Length) }
        )
        $layerStr = if ($layerRemain.Count -eq 0) {
            "none"
        } else {
            ($layerRemain | ForEach-Object { "``$_``" }) -join ", "
        }
        Write-Output "  - ``$layer`` ($($layerRemain.Count)): $layerStr"
    }

    if ($SoftWarnDart.Count -gt 0) {
        Write-Output ""
        Write-Output "--- NOTICE: LIB DART FILES BETWEEN 601-$LibHardDartLoc LOC (SOFT TARGET $LibSoftDartLoc) ---"
        foreach ($item in $SoftWarnDart) { Write-Output "  ~ $item" }
    }
    if ($HardFailDart.Count -gt 0) {
        Write-Output ""
        Write-Output "--- FAIL: DART FILES EXCEEDING TIERED HARD LIMITS (lib>$LibHardDartLoc / test>$TestHardDartLoc) ---"
        foreach ($item in $HardFailDart) { Write-Output "  ! $item" }
    }

    if ($Verify) {
        Write-Output ""
        if ($MissingInIndex.Count -gt 0 -or $GhostInIndex.Count -gt 0 -or $DuplicateInIndex.Count -gt 0) {
            Write-Output "[VERIFY] FAIL (MISSING_IN_INDEX=$($MissingInIndex.Count), GHOST_IN_INDEX=$($GhostInIndex.Count), DUPLICATE_IN_INDEX=$($DuplicateInIndex.Count), LOC_DRIFT=$($LocDrift.Count))"
            $ExitCode = 1
        } else {
            Write-Output "[VERIFY] PASS (MISSING_IN_INDEX=0, GHOST_IN_INDEX=0, DUPLICATE_IN_INDEX=0, LOC_DRIFT=$($LocDrift.Count))"
        }
    }
}
finally {
    Pop-Location
}

if ($ExitCode -ne 0) {
    exit $ExitCode
}
