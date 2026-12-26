# Portable smoke tests. Run directly with PowerShell 5.1 or 7, no Pester or WinForms needed.
$ErrorActionPreference = 'Stop'
$entry = (Resolve-Path (Join-Path $PSScriptRoot '../../windows/CodexGauge.ps1')).Path
$tokens = $null
$parseErrors = $null
$tree = [System.Management.Automation.Language.Parser]::ParseFile($entry, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -ne 0) { throw ($parseErrors | Out-String) }

# Load only functions defined by the local script. Its top level starts a real desktop window.
foreach ($statement in $tree.EndBlock.Statements) {
    if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        Set-Item -Path ('Function:' + $statement.Name) -Value $statement.Body.GetScriptBlock()
    }
}

function Assert-GaugeEqual {
    param($Actual, $Expected, [string]$What)
    if ($Actual -ne $Expected) { throw "$What expected <$Expected> but received <$Actual>" }
}

function New-FixtureEvent {
    param([double]$Percent, [int]$Age, $Reset)
    return @{
        type = 'event_msg'
        timestamp = $now.AddSeconds(-$Age).ToString('o')
        payload = @{
            type = 'token_count'
            rate_limits = @{
                limit_id = 'codex'
                primary = @{ used_percent = $Percent; window_minutes = 300; resets_at = $Reset }
            }
        }
    } | ConvertTo-Json -Compress -Depth 6
}

$now = [DateTimeOffset]::UtcNow
$homeDir = Join-Path ([System.IO.Path]::GetTempPath()) ('CodexGauge-' + [guid]::NewGuid())
$SessionsPath = Join-Path $homeDir 'sessions'
$script:ReadingCache = @{}
$encoding = [System.Text.UTF8Encoding]::new($false)
try {
    [void][System.IO.Directory]::CreateDirectory($SessionsPath)
    $art = Get-ArtFolder (Split-Path -Parent $entry)
    $styles = Get-ThemeStyles
    Assert-GaugeEqual (($styles.Keys | Sort-Object) -join ',') 'bujin,eva,huolin,lavender,mecha,mint,sakura' 'themed face IDs'
    foreach ($style in $styles.Values) {
        Assert-GaugeEqual $style.Crop.Count 3 'parked artwork location'
        Assert-GaugeEqual $style.Source.Count 2 'source label position'
    }
    foreach ($name in (@('orbit', 'coast', 'crane') + @($styles.Keys))) {
        Assert-GaugeEqual (Test-Path -LiteralPath (Join-Path $art ($name + '.jpg')) -PathType Leaf) $true ('artwork ' + $name)
    }
    foreach ($name in $styles.Keys) {
        Assert-GaugeEqual (Test-Path -LiteralPath (Join-Path $art ($name + '-frame.png')) -PathType Leaf) $true ('frame ' + $name)
    }
    $bundleArt = Join-Path $homeDir 'Artwork'
    [void][System.IO.Directory]::CreateDirectory($bundleArt)
    Assert-GaugeEqual (Get-ArtFolder $homeDir) $bundleArt 'portable artwork folder'
    $first = Join-Path $SessionsPath 'rollout-a.jsonl'
    $second = Join-Path $SessionsPath 'rollout-b.jsonl'
    $meta = '{"type":"session_meta","payload":{"model_provider":"test-one"}}'
    $reset = $now.AddHours(2).ToUnixTimeSeconds()
    $lines = @($meta, ('x' * 4300000), (New-FixtureEvent 42 100 $reset), (New-FixtureEvent 42 25 $null), '{"type":')
    [System.IO.File]::WriteAllLines($first, [string[]]$lines, $encoding)
    $result = Get-CodexSnapshot
    Assert-GaugeEqual $result.Reading.Windows[0].Used 42 'bounded tail and incomplete record'
    Assert-GaugeEqual $result.Reading.Windows[0].Reset.ToUnixTimeSeconds() $reset 'same-session reset recovery'
    $cached = $script:ReadingCache[$first]
    $null = Get-CodexSnapshot
    Assert-GaugeEqual ([object]::ReferenceEquals($cached, $script:ReadingCache[$first])) $true 'clean cache'
    $lines = @($meta, (New-FixtureEvent 28 80 ($now.AddSeconds(-5).ToUnixTimeSeconds())))
    [System.IO.File]::WriteAllLines($first, [string[]]$lines, $encoding)
    $expired = Get-CodexSnapshot
    Assert-GaugeEqual ($null -eq $expired.Reading) $true 'all windows expired'
    $lines = @($meta.Replace('test-one', 'test-two'), (New-FixtureEvent 68 90 $null))
    [System.IO.File]::WriteAllLines($second, [string[]]$lines, $encoding)
    $active = Get-CodexSnapshot
    Assert-GaugeEqual $active.Reading.Provider 'test-two' 'expired provider cannot mask a usage-only event'
    [System.IO.File]::Delete($first)
    $null = Get-CodexSnapshot
    Assert-GaugeEqual $script:ReadingCache.Count 1 'rotated file leaves cache'

    Assert-GaugeEqual (Get-Countdown $now.AddSeconds(27) $now) '<1m' 'last minute'
    Assert-GaugeEqual (Get-Countdown $now.AddMinutes(59) $now) '59m' 'do not round 59 minutes up to one hour'
    Assert-GaugeEqual (Get-Countdown $now.AddMinutes(119) $now) '1h 59m' 'one hour and 59 minutes'
    Assert-GaugeEqual (Get-Countdown $now.AddHours(20) $now) '20h 0m' '20 hours is under a day'
    Assert-GaugeEqual (Get-Countdown $now.AddHours(46) $now) '1d 22h' '46 hours is under two days'
    $wrong = @{ primary = @{ used_percent = $true; window_minutes = 300 } }
    Assert-GaugeEqual @(Get-RateLimitWindows $wrong).Count 0 'boolean is not a percentage'
    $wrong.primary.used_percent = 43
    $wrong.primary.window_minutes = 0.6
    Assert-GaugeEqual @(Get-RateLimitWindows $wrong).Count 0 'invalid window length'

    $minute = [DateTimeOffset]::Parse('2026-12-26T00:00:00Z')
    $sample = @{ Reading = @{ At = $minute; Windows = @(@{ Minutes = 300; Used = 42; Reset = $minute.AddSeconds(125) }) } }
    $frame = Get-GaugeDisplayKey $sample $minute
    Assert-GaugeEqual (Get-GaugeDisplayKey $sample $minute.AddSeconds(2)) $frame 'skip redundant paint'
    Assert-GaugeEqual ((Get-GaugeDisplayKey $sample $minute.AddSeconds(5)) -eq $frame) $false 'countdown with offset'
    $sample.Reading.Windows[0].Reset = $null
    $frame = Get-GaugeDisplayKey $sample $minute
    Assert-GaugeEqual (Get-GaugeDisplayKey $sample $minute.AddSeconds(1799)) $frame 'usage-only is stable'
    Assert-GaugeEqual ((Get-GaugeDisplayKey $sample $minute.AddMinutes(30)) -eq $frame) $false 'exact stale boundary'
    $staleKey = Get-GaugeDisplayKey $sample $minute.AddMinutes(40)
    $sample.Reading.At = $minute.AddMinutes(1)
    Assert-GaugeEqual ((Get-GaugeDisplayKey $sample $minute.AddMinutes(40)) -eq $staleKey) $false 'stale sync time changes'
    $sample.Reading.At = $minute
    $sample.Reading.Windows[0].Used = 50
    Assert-GaugeEqual ((Get-GaugeDisplayKey $sample $minute) -eq $frame) $false 'changed percentage'
    $reading = @{ At = $minute; Windows = @(
        @{ Minutes = 300; Used = 61; Reset = $minute.AddHours(2) },
        @{ Minutes = 10080; Used = 32; Reset = $minute.AddDays(4).AddHours(6) }
    ) }
    $q = Get-ThemeReading $reading $minute
    Assert-GaugeEqual $q.Caption '5H 已用' 'primary caption'
    Assert-GaugeEqual $q.Value '61%' 'primary percentage'
    Assert-GaugeEqual $q.Next '7D 32%' 'second period'
    Assert-GaugeEqual $q.NextClock $reading.Windows[1].Reset.ToLocalTime().ToString('HH:mm') 'independent clock'
    Assert-GaugeEqual $q.Timer '2h0m' 'primary duration'
    Assert-GaugeEqual $q.ShowDetail $false 'no duplicated information on portraits'
    $q = Get-ThemeReading $reading $minute.AddMinutes(30)
    Assert-GaugeEqual $q.Stale $true 'stale at 30 minutes'
    Assert-GaugeEqual $q.Detail.StartsWith('非实时') $true 'stale reading label'
    $reading.Windows = @(@{ Minutes = 10080; Used = 32.5; Reset = $null })
    $q = Get-ThemeReading $reading $minute
    Assert-GaugeEqual $q.Caption '7D 已用' 'single weekly quota'
    Assert-GaugeEqual $q.Next '剩余 67%' 'complement of the rounded percentage'
    Assert-GaugeEqual $q.Timer '' 'unknown reset does not fabricate a timer'
    Assert-GaugeEqual $q.Clock '重置未知' 'unknown reset label'
    Assert-GaugeEqual ($null -eq $q.Pace) $true 'unknown pace'
    Assert-GaugeEqual ($null -eq (Get-ThemeReading $null $minute)) $true 'no data'
    $reading.Windows[0].Used = 100
    Assert-GaugeEqual (Get-ThemeReading $reading $minute).Detail '额度已用完' 'full usage'

    # Exercise the native GDI+ overloads on Windows without opening a window or reading user data.
    if ([System.Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        Add-Type -AssemblyName System.Drawing
        $script:ThemeStyles = $styles
        $clock = [DateTimeOffset]::Now
        $dual = @{ At = $clock; Windows = @(
            @{ Minutes = 300; Used = 61; Reset = $clock.AddHours(2) },
            @{ Minutes = 10080; Used = 32; Reset = $clock.AddDays(4) }
        ) }
        $script:ArtFiles = @{}
        $script:ArtImages = @{}
        foreach ($key in $styles.Keys) {
            $script:ArtFiles[$key] = Join-Path $art ($key + '.jpg')
            $script:ArtFiles[$key + '-frame'] = Join-Path $art ($key + '-frame.png')
            try {
                $frameImage = Get-ArtImage ($key + '-frame')
                Assert-GaugeEqual $frameImage.Width 528 "frame loaded for $key"
                Assert-GaugeEqual $frameImage.GetPixel(264, 264).A 0 "transparent center for $key"
                foreach ($side in @(236, 300, 360, 72)) {
                    $bitmap = [System.Drawing.Bitmap]::new($side, $side)
                    $canvas = [System.Drawing.Graphics]::FromImage($bitmap)
                    try {
                        foreach ($data in @($null, $reading, $dual)) {
                            $canvas.Clear([System.Drawing.Color]::Transparent)
                            $script:GaugeState = @{ Skin = $key; Reading = $data; Dock = ($side -eq 72); Expanded = $false }
                            Draw-Gauge $canvas $side $side
                            Assert-GaugeEqual $bitmap.GetPixel(($side / 2), ($side / 2)).A 255 "opaque $key at $side"
                        }
                    } finally { $canvas.Dispose(); $bitmap.Dispose() }
                }
            } finally {
                foreach ($image in $script:ArtImages.Values) { if ($null -ne $image) { $image.Dispose() } }
                $script:ArtImages.Clear()
            }
        }
        Write-Output 'Native GDI+ theme smoke tests passed.'
    }

    $output = & $entry -CodexHome $homeDir -Once
    if (($output -join ' ') -notmatch 'test-two.*68%') { throw 'CLI output did not match the fixture' }
    Write-Output 'CodexGauge reader, cache, countdown, redraw, validation, themed readings, assets and -Once tests passed.'
}
finally {
    if ([System.IO.Directory]::Exists($homeDir)) { [System.IO.Directory]::Delete($homeDir, $true) }
}
