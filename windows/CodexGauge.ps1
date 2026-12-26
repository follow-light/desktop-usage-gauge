<#
.SYNOPSIS
    A small Windows usage gauge for Codex clients.

.DESCRIPTION
    The script reads only local Codex rollout files. It accepts official Codex,
    relay, and custom providers because provider IDs are not used as a whitelist. No token,
    network request, or Codex process is accessed.

    Windows PowerShell 5.1 and PowerShell 7 are supported. WinForms is part of
    Windows, so no extra runtime is required.
#>
param(
    [string]$CodexHome = $env:CODEX_HOME,
    [ValidateRange(1, 3600)]
    [int]$RefreshSeconds = 5,
    [switch]$Once
)

# OpenAI's Windows application documents Windows 10 build 17763 (1809) as the
# minimum supported Windows version. Windows 11 reports major version 10 too.
$minimumWindowsBuild = 17763
$windowsVersion = [Environment]::OSVersion.Version
if (-not $Once -and ($windowsVersion.Major -lt 10 -or
    ($windowsVersion.Major -eq 10 -and $windowsVersion.Build -lt $minimumWindowsBuild))) {
    Write-Error 'Codex Gauge requires Windows 10 version 1809 (build 17763) or newer.'
    exit 1
}

if ([string]::IsNullOrWhiteSpace($CodexHome)) {
    $CodexHome = Join-Path $HOME '.codex'
}
$CodexHome = [Environment]::ExpandEnvironmentVariables($CodexHome)
if ($CodexHome.StartsWith('~')) {
    $CodexHome = Join-Path $HOME ($CodexHome.Substring(1).TrimStart('\', '/'))
}

$SessionsPath = Join-Path $CodexHome 'sessions'
$script:ReadingCache = @{}

function ConvertFrom-JsonLine {
    param([AllowNull()][string]$Line)

    if ([string]::IsNullOrWhiteSpace($Line)) {
        return $null
    }

    try {
        return $Line | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        # Codex can be writing the final line while this refresh is reading it.
        return $null
    }
}

function Get-EventTime {
    param([AllowNull()]$Value)

    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [DateTime]) { return [DateTimeOffset]::new($Value) }
    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }

    try {
        return [DateTimeOffset]::Parse(
            $Value,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeUniversal
        )
    }
    catch {
        return $null
    }
}

function Get-RateLimitWindows {
    param($RateLimits)

    # Codex may include other limit groups in the same event. The macOS reader
    # only consumes the shared Codex group and accepts a missing limit_id for
    # older clients.
    if ($null -ne $RateLimits.limit_id -and [string]$RateLimits.limit_id -ne 'codex') {
        return @()
    }

    $windows = [System.Collections.Generic.List[object]]::new()
    foreach ($slot in @('primary', 'secondary')) {
        $window = $RateLimits.$slot
        if ($null -eq $window -or $window.window_minutes -is [bool] -or $window.used_percent -is [bool]) {
            continue
        }

        $minutes = 0
        $percent = -1.0
        try {
            if ($null -ne $window.window_minutes) {
                $minutes = [int]$window.window_minutes
            }
            if ($null -ne $window.used_percent) {
                $percent = [double]$window.used_percent
            }
        }
        catch {
            continue
        }

        if ($minutes -lt 1 -or $minutes -gt 525600 -or $minutes -ne [double]$window.window_minutes -or
            [double]::IsNaN($percent) -or $percent -lt 0 -or $percent -gt 100) {
            continue
        }

        $reset = $null
        try {
            if ($null -ne $window.resets_at -and $window.resets_at -isnot [bool]) {
                $epoch = [double]$window.resets_at
                if ($epoch -gt 0 -and $epoch -lt 1e11) {
                    $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$epoch).ToLocalTime()
                }
            }
        }
        catch {
            $reset = $null
        }

        $windows.Add([pscustomobject]@{
            Minutes = $minutes
            Used = $percent
            Reset = $reset
            Plan = [string]$RateLimits.plan_type
        })
    }

    return @($windows | Sort-Object Minutes | Group-Object Minutes | ForEach-Object { $_.Group[0] })
}

function Merge-ResetReading {
    param($Recent, $Earlier)
    if ($null -eq $Recent -or $null -eq $Earlier -or $Recent.Plan -ne $Earlier.Plan) { return $null }
    if ($Recent.At -lt $Earlier.At -or ($Recent.At - $Earlier.At).TotalSeconds -gt 1800) { return $null }
    $recentWindows = @($Recent.Windows | Sort-Object Minutes)
    $earlierWindows = @($Earlier.Windows | Sort-Object Minutes)
    if ($recentWindows.Count -ne $earlierWindows.Count) { return $null }
    for ($i = 0; $i -lt $recentWindows.Count; $i++) {
        if ($recentWindows[$i].Minutes -ne $earlierWindows[$i].Minutes -or
            [Math]::Abs($recentWindows[$i].Used - $earlierWindows[$i].Used) -gt 0.0001) { return $null }
    }
    $filled = @()
    for ($i = 0; $i -lt $recentWindows.Count; $i++) {
        $current = $recentWindows[$i]
        $previous = $earlierWindows[$i]
        if ($null -eq $current.Reset -and $null -ne $previous.Reset -and $previous.Reset -gt $Recent.At) {
            $filled += $previous
        } else {
            $filled += $current
        }
    }
    return [pscustomobject]@{
        Provider = $Recent.Provider
        Plan = $Recent.Plan
        At = $Recent.At
        Windows = $filled
    }
}

function Get-LatestFileReading {
    param($File)

    # Read the header and at most the last 4 MiB, matching the desktop reader.
    # A writer can append or rotate its rollout while the gauge is running.
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $stream = [System.IO.File]::Open($File.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $reader = $null
    $events = [System.Collections.Generic.List[object]]::new()
    try {
        $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
        $meta = ConvertFrom-JsonLine $reader.ReadLine()
        if ($null -eq $meta -or $meta.type -ne 'session_meta') { return $null }
        $provider = ([string]$meta.payload.model_provider).Trim()
        if ([string]::IsNullOrWhiteSpace($provider)) { $provider = '<unknown>' }

        if ($stream.Length -gt 4194304) {
            $reader.DiscardBufferedData()
            [void]$stream.Seek(-4194305, [System.IO.SeekOrigin]::End)
            [void]$reader.ReadLine()
        }
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.Length -gt 32768 -or -not $line.Contains('"rate_limits"')) { continue }
            $event = ConvertFrom-JsonLine $line
            if ($null -eq $event -or $event.type -ne 'event_msg') { continue }
            $kind = [string]$event.payload.type
            if ($kind -notin @('token_count', 'codex.rate_limits')) { continue }
            $rateLimits = $event.payload.rate_limits
            if ($null -eq $rateLimits) { continue }
            $windows = @(Get-RateLimitWindows $rateLimits)
            $at = Get-EventTime $event.timestamp
            if ($windows.Count -eq 0 -or $null -eq $at) { continue }
            $events.Add([pscustomobject]@{
                Provider = $provider
                Plan = [string]$rateLimits.plan_type
                At = $at
                Windows = $windows
            })
        }
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
        $stream.Dispose()
    }
    if ($events.Count -eq 0) { return $null }
    $ordered = @($events | Sort-Object At -Descending)
    $latest = $ordered[0]
    for ($i = 1; $i -lt $ordered.Count; $i++) {
        $merged = Merge-ResetReading $latest $ordered[$i]
        if ($null -eq $merged) { break }
        $latest = $merged
        if (@($latest.Windows | Where-Object { $null -eq $_.Reset }).Count -eq 0) { break }
    }
    return $latest
}

function Get-CodexSnapshot {
    if (-not (Test-Path -LiteralPath $SessionsPath -PathType Container)) {
        return [pscustomobject]@{
            Error = "Codex sessions directory not found: $SessionsPath"
            Reading = $null
        }
    }

    # A single sessions directory can contain several Codex providers. Keep
    # each provider separate so one service cannot overwrite another service's
    # quota merely because its event was written later.
    $latestByProvider = @{}
    $nextCache = @{}
    $files = Get-ChildItem -LiteralPath $SessionsPath -Filter 'rollout-*.jsonl' -File -Recurse -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        $cached = $script:ReadingCache[$file.FullName]
        if ($null -eq $cached -or $cached.Created -ne $file.CreationTimeUtc.Ticks -or
            $cached.Modified -ne $file.LastWriteTimeUtc.Ticks -or $cached.Length -ne $file.Length) {
            try { $reading = Get-LatestFileReading $file }
            catch { continue }
            $cached = @{
                Created = $file.CreationTimeUtc.Ticks; Modified = $file.LastWriteTimeUtc.Ticks
                Length = $file.Length; Reading = $reading
            }
        }
        $nextCache[$file.FullName] = $cached
        $reading = $cached.Reading
        if ($null -eq $reading) { continue }
        $provider = $reading.Provider
        if (-not $latestByProvider.ContainsKey($provider) -or $reading.At -gt $latestByProvider[$provider].At) {
            $latestByProvider[$provider] = $reading
        }
    }
    $script:ReadingCache = $nextCache

    if ($latestByProvider.Count -eq 0) {
        return [pscustomobject]@{
            Error = 'No Codex rate-limit event yet. Send one request in Codex and refresh.'
            Reading = $null
        }
    }

    $now = [DateTimeOffset]::Now
    $readings = @($latestByProvider.Values | Where-Object {
        @($_.Windows | Where-Object { $null -eq $_.Reset -or $_.Reset -gt $now }).Count -gt 0
    })
    $reliable = @($readings | Where-Object {
        $reading = $_
        @($reading.Windows | Where-Object {
            $null -ne $_.Reset -and $_.Reset -gt $reading.At -and $_.Reset -gt $now
        }).Count -gt 0
    })
    $candidates = if ($reliable.Count -gt 0) { $reliable } else { $readings }
    $latest = $candidates | Sort-Object At -Descending | Select-Object -First 1
    $activeWindows = @($latest.Windows | Where-Object {
        $null -ne $_ -and ($null -eq $_.Reset -or $_.Reset -gt $now)
    })
    if ($activeWindows.Count -eq 0) {
        return [pscustomobject]@{
            Error = 'Codex window ended. Send a new request and refresh.'
            Reading = $null
        }
    }
    # Keep cached events immutable. Filter windows again on every tick.
    return [pscustomobject]@{
        Error = $null
        Reading = [pscustomobject]@{ Provider = $latest.Provider; Plan = $latest.Plan; At = $latest.At; Windows = $activeWindows }
    }
}

function Format-Reset {
    param($Reset)

    if ($null -eq $Reset) {
        return 'reset time unavailable'
    }

    return "resets $($Reset.ToString('g'))"
}

function Format-WindowName {
    param([int]$Minutes)

    if ($Minutes -eq 300) { return '5h' }
    if ($Minutes -eq 10080) { return '7d' }
    if ($Minutes % 10080 -eq 0) { return "{0}w" -f ($Minutes / 10080) }
    if ($Minutes % 60 -eq 0) { return "{0}h" -f ($Minutes / 60) }
    return "${Minutes}m"
}

function Write-SnapshotOnce {
    $result = Get-CodexSnapshot
    if ($null -eq $result.Reading) {
        Write-Output $result.Error
        return
    }

    Write-Output ("Codex · {0} · sampled {1}" -f $result.Reading.Provider, $result.Reading.At.ToLocalTime().ToString('g'))
    foreach ($window in $result.Reading.Windows) {
        Write-Output ("{0} · {1:N0}% used · {2}" -f `
            (Format-WindowName $window.Minutes), $window.Used, (Format-Reset $window.Reset))
    }
}

if ($Once) {
    Write-SnapshotOnce
    exit 0
}

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:GaugeMutex = [System.Threading.Mutex]::new($false, 'Local\CodexGauge')
$mutexOwned = $false
try { $mutexOwned = $script:GaugeMutex.WaitOne(0) }
catch [System.Threading.AbandonedMutexException] { $mutexOwned = $true }
if (-not $mutexOwned) {
    Write-Error 'Codex Gauge is already running.'
    exit 1
}
$script:GaugeSettingsDir = Join-Path $env:APPDATA 'CodexGauge'
$script:GaugeSettingsPath = Join-Path $script:GaugeSettingsDir 'settings.json'
$script:GaugeState = @{
    Reading = $null
    Error = '正在读取 Codex 额度…'
    Skin = 'mecha'
    Size = 'medium'
    Dock = ''
    Expanded = $false
    X = $null
    Y = $null
}

function Html-Color {
    param([string]$Value)
    return [System.Drawing.ColorTranslator]::FromHtml($Value)
}

function With-Alpha {
    param([System.Drawing.Color]$Color, [int]$Alpha)
    return [System.Drawing.Color]::FromArgb($Alpha, $Color.R, $Color.G, $Color.B)
}

function Get-SkinPalette {
    param([string]$Name)

    switch ($Name) {
        'eva' {
            return [pscustomobject]@{
                Accent = (Html-Color '#FF8C1A'); Tick = (Html-Color '#FF8C1A');
                Over = (Html-Color '#FF4D40'); Roomy = (Html-Color '#9EFF3D'); Text = (Html-Color '#FFF3E6');
                ArmorTop = (Html-Color '#8052B8'); ArmorBottom = (Html-Color '#3D2066');
                ArmorEdge = (Html-Color '#D9BFFF'); DisplayTop = (Html-Color '#180E26'); DisplayBottom = (Html-Color '#050208');
                Vent = (Html-Color '#10071A'); Trim = (Html-Color '#9EFF3D'); Flank = (Html-Color '#B2FF4A');
                Stripe = (Html-Color '#FF8014')
            }
        }
        'bujin' {
            return [pscustomobject]@{
                Accent = (Html-Color '#D0E828'); Tick = (Html-Color '#D0E828');
                Over = (Html-Color '#E8E8EA'); Roomy = (Html-Color '#73D9EB'); Text = (Html-Color '#F0F2F5');
                ArmorTop = (Html-Color '#303034'); ArmorBottom = (Html-Color '#0D0D0F');
                ArmorEdge = (Html-Color '#DDE0E5'); DisplayTop = (Html-Color '#141A14'); DisplayBottom = (Html-Color '#030403');
                Vent = (Html-Color '#030303'); Trim = (Html-Color '#D0E828'); Flank = (Html-Color '#A9C316');
                Stripe = (Html-Color '#D0E828')
            }
        }
        'huolin' {
            return [pscustomobject]@{
                Accent = (Html-Color '#F9C33D'); Tick = (Html-Color '#F9C33D');
                Over = (Html-Color '#FF6A3D'); Roomy = (Html-Color '#62E0FA'); Text = (Html-Color '#FFF5E5');
                ArmorTop = (Html-Color '#D62B2B'); ArmorBottom = (Html-Color '#680A14');
                ArmorEdge = (Html-Color '#F9C33D'); DisplayTop = (Html-Color '#24090D'); DisplayBottom = (Html-Color '#070103');
                Vent = (Html-Color '#180306'); Trim = (Html-Color '#F9C33D'); Flank = (Html-Color '#E5E8EE');
                Stripe = (Html-Color '#F9C33D')
            }
        }
        'sakura' {
            return [pscustomobject]@{
                Accent = (Html-Color '#FFD07A'); Tick = (Html-Color '#FFD07A');
                Over = (Html-Color '#FF6178'); Roomy = (Html-Color '#4DE0D0'); Text = (Html-Color '#FFF4F7');
                ArmorTop = (Html-Color '#FFD7E0'); ArmorBottom = (Html-Color '#B35C7A');
                ArmorEdge = (Html-Color '#FFFFFF'); DisplayTop = (Html-Color '#350A1F'); DisplayBottom = (Html-Color '#100209');
                Vent = (Html-Color '#4C1028'); Trim = (Html-Color '#FF6B91'); Flank = (Html-Color '#FF9FB7');
                Stripe = (Html-Color '#FFD07A')
            }
        }
        'lavender' {
            return [pscustomobject]@{
                Accent = (Html-Color '#E0BDFF'); Tick = (Html-Color '#E0BDFF');
                Over = (Html-Color '#FF7EAA'); Roomy = (Html-Color '#74F0D1'); Text = (Html-Color '#F7F0FF');
                ArmorTop = (Html-Color '#D4B9FC'); ArmorBottom = (Html-Color '#6644A5');
                ArmorEdge = (Html-Color '#FFFFFF'); DisplayTop = (Html-Color '#220F43'); DisplayBottom = (Html-Color '#070215');
                Vent = (Html-Color '#210B3D'); Trim = (Html-Color '#8CFFD2'); Flank = (Html-Color '#B38DFF');
                Stripe = (Html-Color '#E0BDFF')
            }
        }
        'mint' {
            return [pscustomobject]@{
                Accent = (Html-Color '#F9CC52'); Tick = (Html-Color '#F9CC52');
                Over = (Html-Color '#FF6B67'); Roomy = (Html-Color '#54E8B7'); Text = (Html-Color '#EFFFF8');
                ArmorTop = (Html-Color '#C6FFE9'); ArmorBottom = (Html-Color '#4D9D91');
                ArmorEdge = (Html-Color '#FFFFFF'); DisplayTop = (Html-Color '#082E31'); DisplayBottom = (Html-Color '#021015');
                Vent = (Html-Color '#063033'); Trim = (Html-Color '#FF7884'); Flank = (Html-Color '#73FFD6');
                Stripe = (Html-Color '#F9CC52')
            }
        }
        default {
            return [pscustomobject]@{
                Accent = (Html-Color '#FFD04A'); Tick = (Html-Color '#FFD04A');
                Over = (Html-Color '#FF9A32'); Roomy = (Html-Color '#49DDE8'); Text = (Html-Color '#FFFFFF');
                ArmorTop = (Html-Color '#F7F8FB'); ArmorBottom = (Html-Color '#BFC5D0');
                ArmorEdge = (Html-Color '#FFFFFF'); DisplayTop = (Html-Color '#101A33'); DisplayBottom = (Html-Color '#030713');
                Vent = (Html-Color '#080D19'); Trim = (Html-Color '#E52738'); Flank = (Html-Color '#3167D7');
                Stripe = (Html-Color '#FFBF1C')
            }
        }
    }
}

function Read-GaugeSettings {
    if (-not (Test-Path -LiteralPath $script:GaugeSettingsPath -PathType Leaf)) { return }
    try {
        $saved = Get-Content -LiteralPath $script:GaugeSettingsPath -Raw -ErrorAction Stop | ConvertFrom-Json
        foreach ($key in @('Skin', 'Size', 'Dock', 'X', 'Y')) {
            if ($null -ne $saved.$key) { $script:GaugeState[$key] = $saved.$key }
        }
    }
    catch {
        # A damaged preference file must not prevent the gauge from starting.
    }
}

function Save-GaugeSettings {
    try {
        New-Item -ItemType Directory -Path $script:GaugeSettingsDir -Force | Out-Null
        if ($null -ne $form) {
            $script:GaugeState.X = $form.Left
            $script:GaugeState.Y = $form.Top
        }
        [pscustomobject]@{
            Skin = $script:GaugeState.Skin; Size = $script:GaugeState.Size; Dock = $script:GaugeState.Dock;
            X = $script:GaugeState.X; Y = $script:GaugeState.Y
        } | ConvertTo-Json | Set-Content -LiteralPath $script:GaugeSettingsPath -Encoding UTF8
    }
    catch {
        # Preferences are optional. Keep the live gauge usable if the file cannot be written.
    }
}

function Clamp-Double {
    param([double]$Value, [double]$Minimum, [double]$Maximum)
    return [Math]::Min($Maximum, [Math]::Max($Minimum, $Value))
}

function Get-UsageColor {
    param([double]$UsedPercent, [bool]$Stale = $false)
    if ($Stale) { return (Html-Color '#6C707A') }
    if ($UsedPercent -ge 95) { return (Html-Color '#FF5757') }
    if ($UsedPercent -ge 80) { return (Html-Color '#FF9A32') }
    return (Html-Color '#35E878')
}

function Get-WindowTag {
    param([int]$Minutes)
    if ($Minutes -eq 300) { return '5H' }
    if ($Minutes -eq 10080) { return '7D' }
    if ($Minutes % 10080 -eq 0) { return "{0}W" -f ($Minutes / 10080) }
    if ($Minutes % 60 -eq 0) { return "{0}H" -f ($Minutes / 60) }
    return "{0}M" -f $Minutes
}

function Get-ResetLabel {
    param($Reset, [DateTimeOffset]$Now)
    if ($null -eq $Reset) { return '重置时间不可用' }
    $local = $Reset.ToLocalTime()
    $culture = [System.Globalization.CultureInfo]::GetCultureInfo('zh-CN')
    $today = $Now.ToLocalTime().Date
    if ($local.Date -eq $today) { return "今天 $($local.ToString('HH:mm'))" }
    if ($local.Date -eq $today.AddDays(1)) { return "明天 $($local.ToString('HH:mm'))" }
    if (($local.Date - $today).TotalDays -le 6 -and ($local.Date - $today).TotalDays -ge 0) {
        return "$($local.ToString('ddd', $culture)) $($local.ToString('HH:mm'))"
    }
    return "$($local.ToString('M-d')) $($local.ToString('HH:mm'))"
}

function Get-Countdown {
    param($Reset, [DateTimeOffset]$Now)
    if ($null -eq $Reset) { return '待同步' }
    $seconds = ($Reset - $Now).TotalSeconds
    if ($seconds -le 0) { return '窗口已结束' }
    if ($seconds -lt 60) { return '<1m' }
    $minutes = [int][Math]::Ceiling($seconds / 60)
    $days = [int][Math]::Floor($seconds / 86400)
    $hours = [int][Math]::Floor(($minutes % 1440) / 60)
    $rest = [int]($minutes % 60)
    if ($days -gt 0) {
        $hours = [int][Math]::Floor(($seconds % 86400) / 3600)
        return "${days}d ${hours}h"
    }
    if ($minutes -eq 1440) { return '24h 0m' }
    if ($hours -gt 0) { return "${hours}h ${rest}m" }
    return "${rest}m"
}

function Get-PaceDeviation {
    param($Window, [DateTimeOffset]$Now)
    if ($null -eq $Window.Reset -or $Window.Minutes -le 0) { return $null }
    $length = $Window.Minutes * 60.0
    $elapsed = Clamp-Double (($Now - $Window.Reset.AddMinutes(-$Window.Minutes)).TotalSeconds / $length) 0 1
    return ($Window.Used / 100.0) - $elapsed
}

function Get-DryDate {
    param($Window, [DateTimeOffset]$Now)
    if ($null -eq $Window -or $null -eq $Window.Reset -or $Window.Used -le 0 -or $Window.Used -ge 100) {
        return $null
    }
    $elapsed = ($Now - $Window.Reset.AddMinutes(-$Window.Minutes)).TotalSeconds
    if ($elapsed -le 60) { return $null }
    $rate = ($Window.Used / 100.0) / $elapsed
    if ($rate -le 0) { return $null }
    $dry = $Now.AddSeconds((1.0 - ($Window.Used / 100.0)) / $rate)
    if ($dry -lt $Window.Reset) { return $dry }
    return $null
}

function Get-PointOnDial {
    param([double]$CenterX, [double]$CenterY, [double]$Radius, [double]$Turn)
    $angle = ($Turn * 2 * [Math]::PI) - ([Math]::PI / 2)
    return [System.Drawing.PointF]::new(
        [float]($CenterX + [Math]::Cos($angle) * $Radius),
        [float]($CenterY + [Math]::Sin($angle) * $Radius))
}

function New-RoundedPath {
    param([System.Drawing.RectangleF]$Rect, [float]$Radius)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $diameter = $Radius * 2
    $path.AddArc($Rect.X, $Rect.Y, $diameter, $diameter, 180, 90)
    $path.AddArc($Rect.Right - $diameter, $Rect.Y, $diameter, $diameter, 270, 90)
    $path.AddArc($Rect.Right - $diameter, $Rect.Bottom - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc($Rect.X, $Rect.Bottom - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

function Draw-CenteredText {
    param($Graphics, [string]$Text, $Font, $Brush, [float]$X, [float]$Y, [float]$Width, [float]$Height)
    $format = [System.Drawing.StringFormat]::new()
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $Graphics.DrawString($Text, $Font, $Brush, [System.Drawing.RectangleF]::new($X, $Y, $Width, $Height), $format)
    $format.Dispose()
}

function Draw-Badge {
    param($Graphics, [string]$Text, $Palette, [float]$X, [float]$Y, [float]$Width, [float]$Height)
    $rect = [System.Drawing.RectangleF]::new($X, $Y, $Width, $Height)
    $path = New-RoundedPath $rect 4
    $pen = [System.Drawing.Pen]::new($Palette.Accent, 2)
    $Graphics.DrawPath($pen, $path)
    $font = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(8, $Height * 0.54), [System.Drawing.FontStyle]::Bold)
    $brush = [System.Drawing.SolidBrush]::new($Palette.Accent)
    Draw-CenteredText $Graphics $Text $font $brush $X $Y $Width $Height
    $pen.Dispose(); $path.Dispose(); $font.Dispose(); $brush.Dispose()
}

function Draw-ArcBlock {
    param($Graphics, [float]$CenterX, [float]$CenterY, [float]$Radius, [float]$Thickness,
          [int]$Index, [int]$Count, $Color)
    $gap = 0.012
    $step = 0.75 / $Count
    $start = 0.625 + $Index * $step + $gap / 2
    $end = 0.625 + ($Index + 1) * $step - $gap / 2
    $outer = $Radius + $Thickness / 2
    $inner = $Radius - $Thickness / 2
    $points = [System.Drawing.PointF[]]@(
        (Get-PointOnDial $CenterX $CenterY $outer $start),
        (Get-PointOnDial $CenterX $CenterY $outer (($start + $end) / 2)),
        (Get-PointOnDial $CenterX $CenterY $outer $end),
        (Get-PointOnDial $CenterX $CenterY $inner $end),
        (Get-PointOnDial $CenterX $CenterY $inner (($start + $end) / 2)),
        (Get-PointOnDial $CenterX $CenterY $inner $start))
    $brush = [System.Drawing.SolidBrush]::new($Color)
    $Graphics.FillPolygon($brush, $points)
    $brush.Dispose()
}

function Draw-QuotaRow {
    param($Graphics, $Window, [float]$Y, [float]$Scale, $Palette, [bool]$Stale)
    if ($null -eq $Window) { return }
    $color = Get-UsageColor $Window.Used $Stale
    $font = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(8, 8 * $Scale), [System.Drawing.FontStyle]::Bold)
    $badgeFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(7, 7 * $Scale), [System.Drawing.FontStyle]::Bold)
    $badgePen = [System.Drawing.Pen]::new($Palette.Accent, [Math]::Max(1, 1 * $Scale))
    $badge = [System.Drawing.RectangleF]::new(16 * $Scale, $Y, 30 * $Scale, 16 * $Scale)
    $Graphics.DrawRectangle($badgePen, $badge.X, $badge.Y, $badge.Width, $badge.Height)
    $accentBrush = [System.Drawing.SolidBrush]::new($Palette.Accent)
    Draw-CenteredText $Graphics (Get-WindowTag $Window.Minutes) $badgeFont $accentBrush $badge.X $badge.Y $badge.Width $badge.Height
    $barX = 52 * $Scale; $barW = 112 * $Scale; $barH = 7 * $Scale
    $segments = if ($Window.Minutes -ge 10080) { 7 } elseif ($Window.Minutes -ge 300) { 5 } else { 6 }
    $cellW = ($barW - (($segments - 1) * 2 * $Scale)) / $segments
    $usedCells = [Math]::Round(($Window.Used / 100) * $segments)
    for ($i = 0; $i -lt $segments; $i++) {
        $cell = [System.Drawing.RectangleF]::new($barX + $i * ($cellW + 2 * $Scale), $Y + 4 * $Scale, $cellW, $barH)
        $fill = if ($i -lt $usedCells) { $color } else { With-Alpha $Palette.Text 35 }
        $brush = [System.Drawing.SolidBrush]::new($fill)
        $Graphics.FillRectangle($brush, $cell)
        $brush.Dispose()
    }
    $valueBrush = [System.Drawing.SolidBrush]::new($color)
    Draw-CenteredText $Graphics ("{0:N0}%" -f $Window.Used) $font $valueBrush (172 * $Scale) $Y (44 * $Scale) (16 * $Scale)
    $badgePen.Dispose(); $accentBrush.Dispose(); $font.Dispose(); $badgeFont.Dispose(); $valueBrush.Dispose()
}

function Draw-Ball {
    param($Graphics, [float]$Side, $Palette, $Reading, [bool]$Stale)
    $graphicsPath = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $graphicsPath.AddEllipse(4, 4, $Side - 8, $Side - 8)
    $armor = [System.Drawing.Drawing2D.LinearGradientBrush]::new([System.Drawing.RectangleF]::new(0, 0, $Side, $Side), $Palette.ArmorTop, $Palette.ArmorBottom, 90)
    $Graphics.FillPath($armor, $graphicsPath)
    $armor.Dispose()
    $inner = [System.Drawing.SolidBrush]::new($Palette.DisplayBottom)
    $Graphics.FillEllipse($inner, 7, 7, $Side - 14, $Side - 14)
    $inner.Dispose()
    $pen = [System.Drawing.Pen]::new($Palette.ArmorEdge, 1.5)
    $Graphics.DrawPath($pen, $graphicsPath)
    $pen.Dispose(); $graphicsPath.Dispose()
    if ($null -eq $Reading -or @($Reading.Windows).Count -eq 0) {
        Write-FaceText $Graphics '等待' $Palette.Text 12 0 25 $Side Center
        return
    }
    $primary = @($Reading.Windows | Sort-Object Minutes)[0]
    $color = Get-UsageColor $primary.Used $Stale
    $cx = $Side / 2; $cy = $Side / 2
    for ($i = 0; $i -lt 20; $i++) {
        $active = $i -lt [Math]::Round(($primary.Used / 100) * 20)
        $ledColor = if ($active) { $color } else { With-Alpha $Palette.Text 30 }
        Draw-ArcBlock $Graphics $cx $cy ($Side * 0.34) 4 $i 20 $ledColor
    }
    $font = [System.Drawing.Font]::new('Segoe UI', 5.5, [System.Drawing.FontStyle]::Bold)
    $big = [System.Drawing.Font]::new('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $textBrush = [System.Drawing.SolidBrush]::new($Palette.Text)
    $colorBrush = [System.Drawing.SolidBrush]::new($color)
    Draw-CenteredText $Graphics ("{0:N0}%" -f $primary.Used) $big $colorBrush 0 ($Side * 0.22) $Side ($Side * 0.25)
    if ($null -ne $primary.Reset) {
        Draw-CenteredText $Graphics $primary.Reset.ToLocalTime().ToString('HH:mm') $font $textBrush 0 ($Side * 0.49) $Side ($Side * 0.14)
        Draw-CenteredText $Graphics (Get-Countdown $primary.Reset ([DateTimeOffset]::Now)) $font $colorBrush 0 ($Side * 0.61) $Side ($Side * 0.14)
    }
    Draw-CenteredText $Graphics 'CODEX' $font $textBrush 0 ($Side * 0.78) $Side ($Side * 0.12)
    $font.Dispose(); $big.Dispose(); $textBrush.Dispose(); $colorBrush.Dispose()
}

# Illustration files are optional so the original standalone script still works.
function Get-ArtFolder {
    param([string]$ScriptDirectory)
    $local = Join-Path $ScriptDirectory 'Artwork'
    if (Test-Path -LiteralPath $local -PathType Container) { return $local }
    return Join-Path $ScriptDirectory '../Sources/ReclaudeGauge/Artwork'
}

# These seven illustrations use the same 176-point coordinate system as the Mac widget.
# Crops keep the subject above the parked ball's reading. The previous vector faces
# remain available when only CodexGauge.ps1 is copied to another computer.
function Get-ThemeStyles {
    return @{
        mecha    = @{ Paper = '#041534'; Ink = '#FFFFFF'; Accent = '#FFD252'; Source = @(125, 14); Crop = @(83, 49, 31) }
        eva      = @{ Paper = '#06070A'; Ink = '#FFFFFF'; Accent = '#B5FB42'; Source = @(34, 14); Crop = @(82, 12, 24) }
        bujin    = @{ Paper = '#06070A'; Ink = '#FFFFFF'; Accent = '#C1FF37'; Source = @(29, 14); Crop = @(84, 30, 42) }
        huolin   = @{ Paper = '#320308'; Ink = '#FFFFFF'; Accent = '#FFD982'; Source = @(33, 14); Crop = @(83, 26, 41) }
        sakura   = @{ Paper = '#FFF3F8'; Ink = '#653043'; Accent = '#9E3358'; Source = @(35, 15); Crop = @(68, 14, 23) }
        lavender = @{ Paper = '#120733'; Ink = '#FAF4FF'; Accent = '#D2B6FF'; Source = @(130, 15); Crop = @(72, 43, 25) }
        mint     = @{ Paper = '#C3F6C8'; Ink = '#103E38'; Accent = '#146453'; Source = @(46, 25); Crop = @(66, 30, -6) }
    }
}

# Keep interpretation of single-window, missing-reset and expired readings out of the artwork.
function Get-ThemeReading {
    param($Reading, [DateTimeOffset]$Now)
    if ($null -eq $Reading -or $Reading.Windows.Count -eq 0) { return $null }
    $first = $Reading.Windows[0]
    $second = if ($Reading.Windows.Count -gt 1) { $Reading.Windows[1] } else { $null }
    $stale = ($Now - $Reading.At).TotalSeconds -ge 1800
    $used = [int][Math]::Round($first.Used, [MidpointRounding]::AwayFromZero)
    $tag = Get-WindowTag $first.Minutes
    $status = if ($stale) { '上次' } elseif ($first.Used -ge 100) { '用完' } elseif ($first.Used -ge 95) { '告急' } else { '已用' }
    $reset = if ($first.Reset) { Get-ResetLabel $first.Reset $Now } else { '重置未知' }
    $clock = if ($first.Reset) { $first.Reset.ToLocalTime().ToString('HH:mm') } else { $reset }
    $day = if ($first.Reset) { $reset.Split(' ')[0] } else { '' }
    $timer = if ($first.Reset) { (Get-Countdown $first.Reset $Now).Replace(' ', '') } else { '' }
    $nextTag = if ($second) { Get-WindowTag $second.Minutes } else { '剩余' }
    $next = if ($second) { [Math]::Round($second.Used, [MidpointRounding]::AwayFromZero) } else { 100 - $used }
    $nextReset = if ($second -and $second.Reset) { Get-ResetLabel $second.Reset $Now } elseif ($second) { '重置未知' } else { '' }
    $nextClock = if ($second -and $second.Reset) { $second.Reset.ToLocalTime().ToString('HH:mm') } else { $nextReset }
    $nextTimer = if ($second -and $second.Reset) {
        $nextReset.Split(' ')[0] + ' ' + (Get-Countdown $second.Reset $Now).Replace(' ', '')
    } else { '' }
    $pace = Get-PaceDeviation $first $Now
    $dry = if (-not $stale -and $pace -gt 0.10) { Get-DryDate $first $Now } else { $null }
    $detail = if ($stale) { '非实时 · ' + $Reading.At.ToLocalTime().ToString('HH:mm') }
              elseif ($first.Used -ge 100) { '额度已用完' }
              elseif ($dry) { '约 ' + (Get-ResetLabel $dry $Now) + ' 用完' }
              elseif ($second) { $tag + ' 剩余 ' + (100 - $used) + '%' }
              else { '' }
    return @{
        First = $first; Second = $second; Stale = $stale; Used = $first.Used / 100.0; Pace = $pace
        Tag = $tag; Caption = "$tag $status"; Value = "$used%"; Reset = $reset; Clock = $clock; Day = $day; Timer = $timer
        NextTag = $nextTag; NextValue = "$next%"; Next = "$nextTag $next%"; NextReset = $nextReset
        NextClock = $nextClock; NextTimer = $nextTimer; Detail = $detail
        SecondaryLine = ("$nextTag $next%   $nextReset").TrimEnd()
        ShowDetail = ($stale -or $null -ne $dry -or $first.Used -ge 100)
    }
}

function Write-ThemeText {
    param($Graphics, [string]$Text, $Color, [float]$Size, [float]$X, [float]$Y,
          [float]$Width, [string]$Align = 'Center', [string]$Family = 'Segoe UI')
    if (-not $Text) { return }
    $font = [System.Drawing.Font]::new($Family, $Size, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $format = [System.Drawing.StringFormat]::new()
    $brush = [System.Drawing.SolidBrush]::new($Color)
    try {
        $format.Alignment = [System.Drawing.StringAlignment]$Align
        $format.LineAlignment = [System.Drawing.StringAlignment]::Center
        $format.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap
        $measured = $Graphics.MeasureString($Text, $font).Width
        if ($measured -gt $Width) {
            $fit = [float]($Size * $Width / $measured)
            $font.Dispose()
            $font = [System.Drawing.Font]::new($Family, $fit, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
        }
        $rect = [System.Drawing.RectangleF]::new(($X - $Width / 2), ($Y - $Size * 0.75), $Width, ($Size * 1.5))
        $Graphics.DrawString($Text, $font, $brush, $rect, $format)
    }
    finally { $font.Dispose(); $brush.Dispose(); $format.Dispose() }
}

function Draw-ThemeShade {
    param($Graphics, $Paper, [float]$From, [float]$To, [float]$Side = 176)
    $rect = [System.Drawing.RectangleF]::new(0, $From, $Side, ($To - $From))
    $shade = [System.Drawing.Drawing2D.LinearGradientBrush]::new($rect, (With-Alpha $Paper 0), $Paper, [float]90)
    $solid = [System.Drawing.SolidBrush]::new($Paper)
    try {
        $Graphics.FillRectangle($shade, $rect)
        $Graphics.FillRectangle($solid, [float]0, $To, $Side, [float]($Side - $To))
    }
    finally { $shade.Dispose(); $solid.Dispose() }
}

function Draw-ThemeBall {
    param($Graphics, [float]$Side, $Style, $Image, $Reading)
    $state = $Graphics.Save()
    $ink = Html-Color $Style.Ink
    $accent = Html-Color $Style.Accent
    $paper = Html-Color $Style.Paper
    $q = Get-ThemeReading $Reading ([DateTimeOffset]::Now)
    $pen = [System.Drawing.Pen]::new((With-Alpha $ink 56), 2.5)
    try {
        $Graphics.ScaleTransform(($Side / 60), ($Side / 60))
        $Graphics.Clear($paper)
        $size = $Style.Crop[0]
        $Graphics.DrawImage($Image, [float]($Style.Crop[1] - $size / 2), [float]($Style.Crop[2] - $size / 2), [float]$size, [float]$size)
        Draw-ThemeShade $Graphics $paper 18 33 60
        $Graphics.DrawEllipse($pen, 3, 3, 54, 54)
        if ($null -eq $q) {
            Write-ThemeText $Graphics '等待用量' $ink 10 30 37 43
            return
        }
        if ($q.First.Used -ge 80 -or $q.Stale) { $accent = Get-UsageColor $q.First.Used $q.Stale }
        if ($q.Used -gt 0) {
            $pen.Color = $accent
            $Graphics.DrawArc($pen, 3, 3, 54, 54, -90, [float]($q.Used * 360))
        }
        $caption = if ($q.Stale) { '非实时' } elseif ($q.Timer) { 'CODEX ' + $q.Timer } else { 'CODEX ' + $q.Tag }
        Write-ThemeText $Graphics $q.Value $ink 17 30 34 45
        Write-ThemeText $Graphics $caption $ink 8 30 46 36
    }
    finally { $pen.Dispose(); $Graphics.Restore($state) }
}

function Draw-ThemePolygon {
    param($Graphics, $Brush, [float[]]$XY, $Pen = $null)
    $points = [System.Drawing.PointF[]]::new($XY.Count / 2)
    for ($index = 0; $index -lt $XY.Count; $index += 2) {
        $points[$index / 2] = [System.Drawing.PointF]::new($XY[$index], $XY[$index + 1])
    }
    $Graphics.FillPolygon($Brush, $points)
    if ($null -ne $Pen) { $Graphics.DrawPolygon($Pen, $points) }
}

function Draw-PixelReading {
    param($Graphics, $Brush, [string]$Value)
    $glyphs = @{
        '0' = @(14,17,19,21,25,17,14); '1' = @(4,12,4,4,4,4,14); '2' = @(14,17,1,2,4,8,31)
        '3' = @(30,1,1,14,1,1,30); '4' = @(2,6,10,18,31,2,2); '5' = @(31,16,16,30,1,1,30)
        '6' = @(14,16,16,30,17,17,14); '7' = @(31,1,2,4,8,8,8); '8' = @(14,17,17,14,17,17,14)
        '9' = @(14,17,17,15,1,1,14); '%' = @(25,25,2,4,8,19,19)
    }
    $unit = [float][Math]::Min(4.25, 84.0 / ($Value.Length * 6 - 1))
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $rows = $glyphs[[string]$Value[$i]]
        for ($row = 0; $row -lt 7; $row++) {
            for ($col = 0; $col -lt 5; $col++) {
                if ($rows[$row] -band (16 -shr $col)) {
                    $Graphics.FillRectangle($Brush, [float](21 + ($i * 6 + $col) * $unit), [float](51 + ($row - 3.5) * $unit), $unit, $unit)
                }
            }
        }
    }
}

function Draw-SegmentClock {
    param($Graphics, $Pen, [string]$Clock)
    $masks = @(63,6,91,79,102,109,125,7,127,111)
    $lines = @(@(1,0,11,0), @(12,1,12,10), @(12,13,12,22), @(1,23,11,23), @(0,13,0,22), @(0,1,0,10), @(1,11.5,11,11.5))
    $x = 15
    foreach ($c in $Clock.ToCharArray()) {
        if ($c -eq ':') {
            $Graphics.DrawLine($Pen, $x, 91, $x, 94)
            $Graphics.DrawLine($Pen, $x, 100, $x, 103)
            $x += 8
            continue
        }
        $bits = $masks[[int]::Parse($c)]
        for ($i = 0; $i -lt 7; $i++) {
            if ($bits -band (1 -shl $i)) {
                $line = $lines[$i]
                $Graphics.DrawLine($Pen, [float]($x + $line[0]), [float](85 + $line[1]), [float]($x + $line[2]), [float](85 + $line[3]))
            }
        }
        $x += 18
    }
}

function Draw-ThemeFace {
    param($Graphics, [float]$Side, [string]$Name, $Image, $Reading)
    $state = $Graphics.Save()
    $style = $script:ThemeStyles[$Name]
    $ink = Html-Color $style.Ink
    $accent = Html-Color $style.Accent
    $paper = Html-Color $style.Paper
    $q = Get-ThemeReading $Reading ([DateTimeOffset]::Now)
    $brush = [System.Drawing.SolidBrush]::new($paper)
    $pen = [System.Drawing.Pen]::new($ink, 1)
    try {
        $Graphics.ScaleTransform(($Side / 176), ($Side / 176))
        $Graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $Graphics.DrawImage($Image, 0, 0, 176, 176)
        $sx = $style.Source[0]
        $sy = $style.Source[1]
        if ($Name -eq 'sakura') {
            $sky = [System.Drawing.Drawing2D.LinearGradientBrush]::new([System.Drawing.RectangleF]::new(57,0,42,131), (With-Alpha $paper 215), (With-Alpha $paper 0), [float]0)
            try { $Graphics.FillRectangle($sky, 57, 0, 42, 131) } finally { $sky.Dispose() }
        }
        $brush.Color = With-Alpha $paper 184
        $Graphics.FillRectangle($brush, ($sx - 25), ($sy - 7), 50, 14)
        Write-ThemeText $Graphics 'CODEX' $ink 10.5 ($sx + 3) $sy 42
        $brush.Color = if ($null -eq $q -or $q.Stale) { With-Alpha $ink 124 } else { Html-Color '#28CE92' }
        $Graphics.FillEllipse($brush, ($sx - 21), ($sy - 2), 4, 4)
        if ($null -eq $q) {
            $middle = if ($Name -eq 'mint') { 66 } else { 137 }
            if ($Name -ne 'mint') { Draw-ThemeShade $Graphics $paper 81 122 }
            Write-ThemeText $Graphics '等待用量' $ink 18 88 ($middle - 10) 133
            Write-ThemeText $Graphics '发送一次请求后右键刷新' $ink 11 88 ($middle + 12) 139
            return
        }
        $light = $Name -in @('sakura','mint')
        $lamp = $accent
        $number = $ink
        if ($q.Stale -or $q.First.Used -ge 80) {
            $lamp = Get-UsageColor $q.First.Used $q.Stale
            if ($light) {
                $lamp = if ($q.Stale) { Html-Color '#47505D' } elseif ($q.First.Used -ge 95) { Html-Color '#AF142F' } else { Html-Color '#97420A' }
            }
            $number = $lamp
        }
        $other = if ($q.Second -and $q.Second.Used -ge 80) {
            if (-not $light) { Get-UsageColor $q.Second.Used $q.Stale }
            elseif ($q.Second.Used -ge 95) { Html-Color '#AF142F' } else { Html-Color '#97420A' }
        } else { $ink }

        switch ($Name) {
            'mecha' {
                $tone = Get-UsageColor $q.First.Used $q.Stale
                $lit = [int][Math]::Round($q.Used * 20, [MidpointRounding]::AwayFromZero)
                for ($i = 0; $i -lt 20; $i++) {
                    $color = if ($i -lt $lit) { $tone } else { With-Alpha $ink 42 }
                    Draw-ArcBlock $Graphics 124 69 35 6 $i 20 $color
                }
                if ($null -ne $q.Pace) {
                    $turn = 0.625 + 0.75 * ($q.Used - $q.Pace)
                    $pen.Width = 1.4
                    $Graphics.DrawLine($pen, (Get-PointOnDial 124 69 30 $turn), (Get-PointOnDial 124 69 41 $turn))
                }
                Write-ThemeText $Graphics $q.Tag $accent 11 124 51 55
                Write-ThemeText $Graphics $q.Value $number 23 124 70 58
                $time = if ($q.Second -and $q.Day -ne '今天') { $q.Reset } else { $q.Clock }
                Write-ThemeText $Graphics $time $ink 14 124 91 62
                Write-ThemeText $Graphics $q.Timer $accent 12 124 107 73
                $brush.Color = With-Alpha $paper 238
                Draw-ThemePolygon $Graphics $brush @(0,108,57,108,69,119,176,119,176,176,0,176)
                $pen.Width = 1.9
                $Graphics.DrawLine($pen,0,108,57,108)
                $Graphics.DrawLine($pen,57,108,69,119)
                $Graphics.DrawLine($pen,69,119,176,119)
                $brush.Color = $accent
                for ($i = 0; $i -lt 6; $i++) {
                    $x = 8 + $i * 7
                    Draw-ThemePolygon $Graphics $brush @($x,119,($x + 3),113,($x + 8),113,($x + 5),119)
                }
                $nextReset = if ($q.Second) { $q.NextReset } elseif ($q.Day) { $q.Day + '重置' } else { '' }
                $fraction = if ($q.Second) { $q.Second.Used / 100.0 } else { 1 - $q.Used }
                $y = if ($q.Detail) { 133 } else { 140 }
                Write-ThemeText $Graphics $q.Next $other 14 42 $y 65 Near
                Write-ThemeText $Graphics $nextReset $ink 11 121 $y 87 Far
                $brush.Color = With-Alpha $ink 45
                $Graphics.FillRectangle($brush,11,($y + 11),154,5)
                $brush.Color = if ($q.Second) { Get-UsageColor $q.Second.Used $q.Stale } else { Html-Color '#72D9FF' }
                $Graphics.FillRectangle($brush,11,($y + 11),[float](154 * $fraction),5)
                $brush.Color = $paper
                for ($i = 1; $i -lt 7; $i++) { $Graphics.FillRectangle($brush,(11 + $i * 22),($y + 11),2,5) }
                Write-ThemeText $Graphics $q.Detail $ink 11 88 161 154 Near
            }
            'eva' {
                Draw-ThemeShade $Graphics $paper 104 143
                $orange = Html-Color '#FF843C'
                Write-ThemeText $Graphics $q.Caption $accent 12 51 37 82 Near
                Write-ThemeText $Graphics $q.Value $lamp 33 51 61 84 Near
                if ($q.First.Reset) {
                    $pen.Color = $orange; $pen.Width = 3
                    Draw-SegmentClock $Graphics $pen $q.Clock
                    Write-ThemeText $Graphics ($q.Day + '重置  ' + $q.Timer) $orange 11.5 66 120 113 Near
                } else { Write-ThemeText $Graphics $q.Reset $orange 14 52 100 82 Near }
                for ($i = 0; $i -lt 22; $i++) {
                    $x = 10 + $i * 6.9
                    $brush.Color = if ($i -lt [Math]::Round($q.Used * 22)) { $lamp } else { Html-Color '#542B78' }
                    Draw-ThemePolygon $Graphics $brush @($x,139,($x + 4),130,($x + 9),130,($x + 5),139)
                }
                if ($null -ne $q.Pace) {
                    $x = 12 + 152 * ($q.Used - $q.Pace)
                    $brush.Color = $ink
                    Draw-ThemePolygon $Graphics $brush @(($x - 3),125,($x + 3),125,$x,130)
                }
                Write-ThemeText $Graphics $q.Next $other 14 42 150 65 Near
                Write-ThemeText $Graphics $q.NextReset $ink 11 122 150 86 Far
                Write-ThemeText $Graphics $q.Detail (Html-Color '#E3C6FF') 11 88 162 142 Near
            }
            'bujin' {
                $brush.Color = With-Alpha $paper 176
                $Graphics.FillRectangle($brush,0,67,64,42)
                $Graphics.FillRectangle($brush,112,67,64,42)
                Write-ThemeText $Graphics $q.Caption $accent 11 33 75 56
                Write-ThemeText $Graphics $q.Value $number 24 35 94 54
                Write-ThemeText $Graphics $q.NextTag $accent 11 143 75 56
                Write-ThemeText $Graphics $q.NextValue $other 23 141 94 54
                $blade = @(44,112,105,112,165,108,155,115,105,118,44,118)
                $brush.Color = Html-Color '#414953'
                Draw-ThemePolygon $Graphics $brush $blade $pen
                $brush.Color = $lamp
                $clip = $Graphics.Save()
                try {
                    $Graphics.SetClip([System.Drawing.RectangleF]::new(44,107,(121 * $q.Used),12))
                    Draw-ThemePolygon $Graphics $brush $blade $pen
                } finally { $Graphics.Restore($clip) }
                $Graphics.DrawRectangle($pen,11,113,29,4)
                $Graphics.DrawLine($pen,42,108,42,122)
                for ($i = 0; $i -lt 5; $i++) { $Graphics.FillEllipse($brush,(14 + 5 * $i),114,3,3) }
                if ($q.Second) {
                    Write-ThemeText $Graphics $q.Clock $ink 17 45 133 75
                    Write-ThemeText $Graphics $q.NextClock $ink 17 131 133 75
                    Write-ThemeText $Graphics ($q.Day + ' ' + $q.Timer) $accent 11 45 148 78
                    Write-ThemeText $Graphics $q.NextTimer $accent 11 131 148 78
                    $pen.Color = With-Alpha $ink 70
                    $Graphics.DrawLine($pen,88,129,88,149)
                } else {
                    Write-ThemeText $Graphics $q.Reset $ink 18 88 133 151
                    Write-ThemeText $Graphics $q.Timer $accent 12 88 150 142
                }
                Write-ThemeText $Graphics $q.Detail (Html-Color '#CDD2DC') 10.5 88 162 150
            }
            'huolin' {
                Draw-ThemeShade $Graphics $paper 76 108
                $brush.Color = With-Alpha $paper 214
                $Graphics.FillRectangle($brush,56,86,64,15)
                Write-ThemeText $Graphics $q.Caption (Html-Color '#9BEAFF') 11.5 88 94 66
                $pen.Color = $accent
                foreach ($direction in @(-1,1)) {
                    $wing = @((88 + $direction * 84),104,(88 + $direction * 33),109,(88 + $direction * 42),121,
                              (88 + $direction * 71),117,(88 + $direction * 48),116,(88 + $direction * 77),112)
                    $brush.Color = Html-Color '#771212'
                    Draw-ThemePolygon $Graphics $brush $wing $pen
                    $brush.Color = $lamp
                    $clip = $Graphics.Save()
                    try {
                        $x = if ($direction -gt 0) { 121 } else { 55 - 51 * $q.Used }
                        $Graphics.SetClip([System.Drawing.RectangleF]::new($x,103,(51 * $q.Used),19))
                        Draw-ThemePolygon $Graphics $brush $wing
                    } finally { $Graphics.Restore($clip) }
                }
                Write-ThemeText $Graphics $q.Value $number 26 88 114 67 Center Georgia
                Write-ThemeText $Graphics ($q.Reset + '  ' + $q.Timer) $ink 14 88 134 154
                $gold = if ($q.Second -and $q.Second.Used -ge 80) { $other } else { $accent }
                Write-ThemeText $Graphics $q.SecondaryLine $gold 12 88 150 154
                Write-ThemeText $Graphics $q.Detail (Html-Color '#FFD7C7') 10 88 162 150
            }
            'sakura' {
                Draw-ThemeShade $Graphics $paper 112 150
                Write-ThemeText $Graphics $q.Caption $accent 13 50 39 77 Near
                Write-ThemeText $Graphics $q.Value $number 34 47 64 73 Near
                $pen.Width = 2.5
                $pen.Color = With-Alpha $accent 54
                $Graphics.DrawLine($pen,14,91,79,91)
                $pen.Color = $lamp
                $x = [float](14 + 65 * $q.Used)
                $Graphics.DrawLine($pen,14,91,$x,91)
                $n = if ($q.First.Minutes -gt 1440) { 7 } else { 5 }
                for ($i = 0; $i -le $n; $i++) {
                    $brush.Color = if (($i / $n) -le $q.Used) { $lamp } else { Html-Color '#E8B7C6' }
                    $Graphics.FillEllipse($brush, [float](11.5 + 65 * $i / $n), 88.5, 5, 5)
                }
                $brush.Color = $paper
                $Graphics.FillEllipse($brush,($x - 3),88,6,6)
                $Graphics.DrawEllipse($pen,($x - 3),88,6,6)
                Write-ThemeText $Graphics $q.Clock $ink 21 52 111 81 Near
                if ($q.Day) { Write-ThemeText $Graphics ($q.Day + '重置  ' + $q.Timer) $accent 11.5 62 130 101 Near }
                $y = if ($q.ShowDetail) { 147 } else { 153 }
                Write-ThemeText $Graphics $q.Next $other 14 44 $y 65 Near
                Write-ThemeText $Graphics $q.NextReset $ink 12 121 $y 85 Far
                if ($q.ShowDetail) { Write-ThemeText $Graphics $q.Detail $accent 10.5 88 162 151 Near }
            }
            'lavender' {
                $pen.Color = With-Alpha $accent 67
                $pen.Width = 2.8
                $Graphics.DrawArc($pen,97,32,66,66,135,270)
                $pen.Color = $lamp
                if ($q.Used -gt 0) {
                    $Graphics.DrawArc($pen,97,32,66,66,135,[float]($q.Used * 270))
                    $end = Get-PointOnDial 130 65 33 (0.625 + $q.Used * 0.75)
                    $x = $end.X; $y = $end.Y
                    $brush.Color = $ink
                    Draw-ThemePolygon $Graphics $brush @(($x + 3),($y - 6),($x - 4),($y + 1),$x,($y + 1),
                                                        ($x - 2),($y + 6),($x + 4),($y - 1),$x,($y - 1))
                }
                $brush.Color = Html-Color '#F3D69D'
                foreach ($f in @(0.25,0.5,0.75)) {
                    if ([Math]::Abs($f - $q.Used) -lt 0.06) { continue }
                    $tip = Get-PointOnDial 130 65 33 (0.625 + $f * 0.75)
                    Draw-ThemePolygon $Graphics $brush @($tip.X,($tip.Y - 2.5),($tip.X + 2.5),$tip.Y,
                                                        $tip.X,($tip.Y + 2.5),($tip.X - 2.5),$tip.Y)
                }
                Write-ThemeText $Graphics $q.Caption $lamp 11.5 130 52 52
                Write-ThemeText $Graphics $q.Value $number 24 130 72 60 Center Georgia
                Write-ThemeText $Graphics $q.Clock $ink 20 130 102 76 Center Georgia
                Write-ThemeText $Graphics ($q.Day + '  ' + $q.Timer) $accent 11.5 130 119 78
                $brush.Color = With-Alpha $paper 179
                $Graphics.FillRectangle($brush,0,133,176,36)
                Write-ThemeText $Graphics $q.Next $other 15 44 145 65 Near
                Write-ThemeText $Graphics $q.NextReset $ink 12 121 145 85 Far
                if ($q.ShowDetail) { Write-ThemeText $Graphics $q.Detail $accent 10.5 88 162 151 Near }
            }
            'mint' {
                Write-ThemeText $Graphics $q.Caption $ink 12 121 26 68 Far
                $brush.Color = $number
                Draw-PixelReading $Graphics $brush $q.Value
                $pen.Width = 1.6
                $Graphics.DrawRectangle($pen,110,42,39,18)
                $Graphics.FillRectangle($brush,149,48,3,7)
                for ($i = 0; $i -lt 6; $i++) {
                    $brush.Color = if ($i -lt [Math]::Round($q.Used * 6)) { $number } else { With-Alpha $ink 42 }
                    $Graphics.FillRectangle($brush,(113 + 6 * $i),45,4,12)
                }
                $y = if ($q.ShowDetail) { 73 } else { 77 }
                Write-ThemeText $Graphics ($q.Reset + '  ' + $q.Timer) $ink 12.5 88 $y 135
                if ($q.ShowDetail) {
                    Write-ThemeText $Graphics $q.SecondaryLine $other 12 88 87 135
                    Write-ThemeText $Graphics $q.Detail $accent 10 88 101 133
                } else {
                    $pen.Color = With-Alpha $ink 74
                    $Graphics.DrawLine($pen,21,86,155,86)
                    Write-ThemeText $Graphics $q.SecondaryLine $other 12 88 96 135
                }
            }
        }
    }
    finally { $pen.Dispose(); $brush.Dispose(); $Graphics.Restore($state) }
}

$script:ThemeStyles = Get-ThemeStyles
$script:ArtFolder = Get-ArtFolder $PSScriptRoot
$script:ArtFiles = @{}
$script:ArtImages = @{}
foreach ($key in (@('orbit', 'coast', 'crane') + @($script:ThemeStyles.Keys))) {
    $path = Join-Path $script:ArtFolder ($key + '.jpg')
    if (Test-Path -LiteralPath $path -PathType Leaf) { $script:ArtFiles[$key] = $path }
    $frame = Join-Path $script:ArtFolder ($key + '-frame.png')
    if ($script:ThemeStyles.ContainsKey($key) -and (Test-Path -LiteralPath $frame -PathType Leaf)) {
        $script:ArtFiles[$key + '-frame'] = $frame
    }
}

function Get-ArtImage {
    param([string]$Name)
    if (-not $script:ArtFiles.ContainsKey($Name)) { return $null }
    if (-not $script:ArtImages.ContainsKey($Name)) {
        try {
            $image = [System.Drawing.Image]::FromFile($script:ArtFiles[$Name])
            try { $script:ArtImages[$Name] = $image.Clone() }
            finally { $image.Dispose() }
        }
        catch { $script:ArtImages[$Name] = $null }
    }
    return $script:ArtImages[$Name]
}

function Write-FaceText {
    param($Graphics, [string]$Text, $Color, [float]$Size, [float]$X, [float]$Y, [float]$Width, [string]$Align = 'Near')
    $font = [System.Drawing.Font]::new('Segoe UI', $Size, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $format = [System.Drawing.StringFormat]::new()
    $brush = [System.Drawing.SolidBrush]::new($Color)
    try {
        $format.Alignment = [System.Drawing.StringAlignment]$Align
        $format.LineAlignment = [System.Drawing.StringAlignment]::Center
        $format.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap
        $format.Trimming = [System.Drawing.StringTrimming]::EllipsisCharacter
        $rect = [System.Drawing.RectangleF]::new($X, $Y, $Width, $Size * 1.45)
        $Graphics.DrawString($Text, $font, $brush, $rect, $format)
    }
    finally { $font.Dispose(); $brush.Dispose(); $format.Dispose() }
}

function Draw-FaceRing {
    param($Graphics, $Window, $Ink, $Color, [float]$Diameter, [float]$Weight)
    $offset = (320 - $Diameter) / 2
    $pen = [System.Drawing.Pen]::new((With-Alpha $Ink 45), $Weight)
    try {
        $pen.StartCap = $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $Graphics.DrawArc($pen, $offset, $offset, $Diameter, $Diameter, 135, 270)
        if ($Window.Used -gt 0) {
            $pen.Color = $Color
            $Graphics.DrawArc($pen, $offset, $offset, $Diameter, $Diameter, 135, [float]($Window.Used * 2.7))
        }
    }
    finally { $pen.Dispose() }
}

function Draw-ArtBall {
    param($Graphics, [float]$Side, [string]$Name, $Reading, [bool]$Stale)
    $colors = switch ($Name) {
        'coast' { '#FAFCF7', '#10344B', '#006775' }
        'crane' { '#FFF0D6', '#192F33', '#125756' }
        'orbit' { '#080E1C', '#FFFFFF', '#76DCFF' }
        default { '#101920', '#FFFFFF', '#86EAD0' }
    }
    $paper = Html-Color $colors[0]
    $ink = Html-Color $colors[1]
    $accent = Html-Color $colors[2]
    $Graphics.Clear($paper)
    $pen = [System.Drawing.Pen]::new((With-Alpha $ink 42), 3)
    try {
        $pen.StartCap = $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $Graphics.DrawEllipse($pen, 4, 4, $Side - 8, $Side - 8)
        if ($null -eq $Reading) {
            Write-FaceText $Graphics '等待' $ink 13 0 25 $Side Center
            return
        }
        $primary = $Reading.Windows[0]
        $title = if ($Stale) { '非实时' } else { 'CODEX' }
        if ($Stale -or $primary.Used -ge 80) { $accent = Get-UsageColor $primary.Used $Stale }
        if ($primary.Used -gt 0) {
            $pen.Color = $accent
            $Graphics.DrawArc($pen, 4, 4, $Side - 8, $Side - 8, -90, [float]($primary.Used * 3.6))
        }
        $used = [int][Math]::Round($primary.Used, [MidpointRounding]::AwayFromZero)
        $left = if ($null -eq $primary.Reset) { Get-WindowTag $primary.Minutes }
                else { (Get-Countdown $primary.Reset ([DateTimeOffset]::Now)).Replace(' ', '') }
        Write-FaceText $Graphics $title $ink 9 0 12 $Side Center
        Write-FaceText $Graphics "$used%" $ink 17 0 22 $Side Center
        Write-FaceText $Graphics $left $accent 9 0 44 $Side Center
    }
    finally { $pen.Dispose() }
}

function Draw-ArtFace {
    param($Graphics, [float]$Scale, [string]$Name, $Reading)

    $state = $Graphics.Save()
    try {
        $Graphics.ScaleTransform($Scale, $Scale)
        $Graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $ink = Html-Color '#F8FAFF'
        $accent = Html-Color '#86EAD0'
        $Graphics.Clear((Html-Color '#101920'))
        $image = Get-ArtImage $Name
        if ($null -ne $image) { $Graphics.DrawImage($image, 0, 0, 320, 320) }
        elseif ($Name -ne 'focus') { $Name = 'focus' }
        if ($Name -eq 'coast') {
            $ink = Html-Color '#10344B'
            $accent = Html-Color '#006775'
            $paper = [System.Drawing.SolidBrush]::new((Html-Color '#FAFCF7'))
            $Graphics.FillRectangle($paper, 0, 171, 320, 149)
            $paper.Dispose()
        } elseif ($Name -eq 'crane') {
            $ink = Html-Color '#192F33'
            $accent = Html-Color '#A42618'
        } elseif ($Name -eq 'orbit') {
            $accent = Html-Color '#76DCFF'
            $shade = [System.Drawing.Drawing2D.LinearGradientBrush]::new([System.Drawing.RectangleF]::new(0, 100, 320, 220), (With-Alpha (Html-Color '#03081B') 0), (Html-Color '#03081B'), 90)
            $Graphics.FillRectangle($shade, 0, 100, 320, 220)
            $shade.Dispose()
        }

        $now = [DateTimeOffset]::Now
        $stale = $null -ne $Reading -and ($now - $Reading.At).TotalSeconds -ge 1800
        $title = if ($stale) { 'CODEX  ·  非实时' } else { 'CODEX' }
        $titleColor = if ($Name -eq 'coast') { [System.Drawing.Color]::White } else { $ink }
        if ($Name -ne 'focus') { Write-FaceText $Graphics $title $titleColor 19 19 10 175 }
        if ($null -eq $Reading) {
            Write-FaceText $Graphics '等待用量' $ink 26 10 189 300 Center
            Write-FaceText $Graphics '发送一次请求后右键刷新' $ink 17 10 232 300 Center
            return
        }

        $primary = $Reading.Windows[0]
        $second = if ($Reading.Windows.Count -gt 1) { $Reading.Windows[1] } else { $null }
        $used = [int][Math]::Round($primary.Used, [MidpointRounding]::AwayFromZero)
        $tag = (Get-WindowTag $primary.Minutes) + '  已用'
        $color = $accent
        if ($stale) { $color = Html-Color '#89949F' }
        elseif ($primary.Used -ge 95) { $color = Html-Color '#E3443B'; $tag = (Get-WindowTag $primary.Minutes) + '  告急' }
        elseif ($primary.Used -ge 80) { $color = Html-Color '#ED8326' }
        $reset = if ($null -eq $primary.Reset) { '重置时间未知' } else { Get-ResetLabel $primary.Reset $now }
        $left = if ($null -eq $primary.Reset) { '' } else { Get-Countdown $primary.Reset $now }
        $other = if ($second) { (Get-WindowTag $second.Minutes) + ('  {0}%' -f [Math]::Round($second.Used, [MidpointRounding]::AwayFromZero)) } else { '剩余 ' + (100 - $used) + '%' }
        $when = if ($second -and $second.Reset) { (Get-ResetLabel $second.Reset $now) + ' 重置' } else { '' }

        if ($Name -eq 'focus') {
            Draw-FaceRing $Graphics $primary $ink $color 272 14
            if ($second) {
                $secondaryColor = if ($second.Used -ge 80) { Get-UsageColor $second.Used $stale } else { Html-Color '#8BB9FF' }
                Draw-FaceRing $Graphics $second $ink $secondaryColor 230 8
            }
            Write-FaceText $Graphics $title $ink 16 64 62 192 Center
            Write-FaceText $Graphics $tag $color 17 64 88 192 Center
            Write-FaceText $Graphics "$used%" $ink 57 62 100 196 Center
            Write-FaceText $Graphics $reset $ink 17 64 183 192 Center
            Write-FaceText $Graphics $left $accent 18 64 209 192 Center
            Write-FaceText $Graphics $other $ink 22 65 253 190 Center
            return
        }

        if ($Name -eq 'coast') {
            Write-FaceText $Graphics $tag $color 18 19 176 135
            Write-FaceText $Graphics "$used%" $ink 44 16 195 148
            Write-FaceText $Graphics $reset $ink 18 150 182 150 Far
            Write-FaceText $Graphics $left $accent 19 150 210 150 Far
            $barY = 256
        } else {
            Write-FaceText $Graphics $tag $color 18 19 54 141
            $size = if ($used -ge 100) { 47 } else { 58 }
            Write-FaceText $Graphics "$used%" $ink $size 15 77 151
            Write-FaceText $Graphics $reset $ink 18 19 165 158
            Write-FaceText $Graphics $left $ink 19 178 165 122 Far
            $barY = 207
        }
        $brush = [System.Drawing.SolidBrush]::new((With-Alpha $ink 43))
        $Graphics.FillRectangle($brush, 21, $barY, 278, 7)
        $brush.Color = $color
        $Graphics.FillRectangle($brush, 21, $barY, [float](278 * $primary.Used / 100), 7)
        $brush.Dispose()
        Write-FaceText $Graphics $other $ink 20 19 ($barY + 12) 130
        Write-FaceText $Graphics $when $ink 17 141 ($barY + 15) 159 Far
    }
    finally { $Graphics.Restore($state) }
}

function Draw-Gauge {
    param($Graphics, [float]$Width, [float]$Height)
    $side = [Math]::Min($Width, $Height)
    $scale = $side / 320.0
    $name = $script:GaugeState.Skin
    $theme = $script:ThemeStyles[$name]
    $image = if ($theme) { Get-ArtImage $name } else { $null }
    $art = $name -eq 'focus' -or (-not $theme -and $script:ArtFiles.ContainsKey($name))
    $Graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $Graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $Graphics.Clear((Html-Color '#101018'))
    if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) {
        $ballReading = $script:GaugeState.Reading
        $ballStale = $false
        if ($null -ne $ballReading) {
            $ballStale = (([DateTimeOffset]::Now - $ballReading.At).TotalSeconds -ge 1800)
        }
        if ($null -ne $image) { Draw-ThemeBall $Graphics $side $theme $image $ballReading }
        elseif ($art) { Draw-ArtBall $Graphics $side $script:GaugeState.Skin $ballReading $ballStale }
        else { Draw-Ball $Graphics $side (Get-SkinPalette $script:GaugeState.Skin) $ballReading $ballStale }
        return
    }

    if ($null -ne $image) {
        Draw-ThemeFace $Graphics $side $name $image $script:GaugeState.Reading
        $frame = Get-ArtImage ($name + '-frame')
        if ($null -ne $frame) { $Graphics.DrawImage($frame, 0, 0, $side, $side) }
        return
    }
    if ($art) {
        Draw-ArtFace $Graphics $scale $script:GaugeState.Skin $script:GaugeState.Reading
        return
    }

    $palette = Get-SkinPalette $script:GaugeState.Skin
    $armor = [System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new(48 * $scale, 2 * $scale),
        [System.Drawing.PointF]::new(272 * $scale, 2 * $scale),
        [System.Drawing.PointF]::new(318 * $scale, 48 * $scale),
        [System.Drawing.PointF]::new(318 * $scale, 272 * $scale),
        [System.Drawing.PointF]::new(272 * $scale, 318 * $scale),
        [System.Drawing.PointF]::new(48 * $scale, 318 * $scale),
        [System.Drawing.PointF]::new(2 * $scale, 272 * $scale),
        [System.Drawing.PointF]::new(2 * $scale, 48 * $scale))
    $armorBrush = [System.Drawing.Drawing2D.LinearGradientBrush]::new([System.Drawing.RectangleF]::new(0, 0, $side, $side), $palette.ArmorTop, $palette.ArmorBottom, 90)
    $Graphics.FillPolygon($armorBrush, $armor); $armorBrush.Dispose()
    $armorPen = [System.Drawing.Pen]::new($palette.ArmorEdge, [Math]::Max(1, 2 * $scale))
    $Graphics.DrawPolygon($armorPen, $armor); $armorPen.Dispose()

    # The extra plate details keep the WinForms rendering close to the SwiftUI
    # armour instead of falling back to a generic rounded rectangle.
    $groovePen = [System.Drawing.Pen]::new((With-Alpha ([System.Drawing.Color]::Black) 90), [Math]::Max(1, 1 * $scale))
    $edgePen = [System.Drawing.Pen]::new((With-Alpha $palette.ArmorEdge 150), [Math]::Max(1, 1 * $scale))
    $panelLines = @(
        @([float](112 * $scale), [float](2 * $scale), [float](112 * $scale), [float](14 * $scale)),
        @([float](2 * $scale), [float](150 * $scale), [float](14 * $scale), [float](146 * $scale)),
        @([float](306 * $scale), [float](70 * $scale), [float](318 * $scale), [float](76 * $scale)),
        @([float](56 * $scale), [float](306 * $scale), [float](52 * $scale), [float](318 * $scale)),
        @([float](264 * $scale), [float](306 * $scale), [float](268 * $scale), [float](318 * $scale))
    )
    foreach ($line in $panelLines) {
        $Graphics.DrawLine($edgePen, $line[0], $line[1], $line[2], $line[3])
        $Graphics.DrawLine($groovePen, $line[0] - $scale, $line[1] - $scale, $line[2] - $scale, $line[3] - $scale)
    }
    $groovePen.Dispose(); $edgePen.Dispose()

    $trim = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $trim.AddPolygon([System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new(226 * $scale, 4 * $scale),
        [System.Drawing.PointF]::new(310 * $scale, 4 * $scale),
        [System.Drawing.PointF]::new(298 * $scale, 15 * $scale),
        [System.Drawing.PointF]::new(214 * $scale, 15 * $scale)))
    $trimBrush = [System.Drawing.SolidBrush]::new($palette.Trim)
    $Graphics.FillPath($trimBrush, $trim)
    $trimBrush.Dispose(); $trim.Dispose()

    $flankRect = [System.Drawing.RectangleF]::new(3 * $scale, 92 * $scale, 12 * $scale, 116 * $scale)
    $flankBrush = [System.Drawing.SolidBrush]::new($palette.Flank)
    $Graphics.FillRectangle($flankBrush, $flankRect)
    $flankBrush.Dispose()

    $boltBrush = [System.Drawing.SolidBrush]::new((With-Alpha $palette.ArmorEdge 210))
    $boltPen = [System.Drawing.Pen]::new((With-Alpha ([System.Drawing.Color]::Black) 100), [Math]::Max(1, 1 * $scale))
    foreach ($bolt in @(
        @([float](12 * $scale), [float](104 * $scale)), @([float](308 * $scale), [float](104 * $scale)),
        @([float](12 * $scale), [float](264 * $scale)), @([float](308 * $scale), [float](264 * $scale)),
        @([float](54 * $scale), [float](308 * $scale)), @([float](268 * $scale), [float](12 * $scale))
    )) {
        $Graphics.FillEllipse($boltBrush, $bolt[0] - 4 * $scale, $bolt[1] - 4 * $scale, 8 * $scale, 8 * $scale)
        $Graphics.DrawEllipse($boltPen, $bolt[0] - 4 * $scale, $bolt[1] - 4 * $scale, 8 * $scale, 8 * $scale)
        $Graphics.DrawLine($boltPen, $bolt[0] - 2 * $scale, $bolt[1] + $scale, $bolt[0] + 2 * $scale, $bolt[1] - $scale)
    }
    $boltBrush.Dispose(); $boltPen.Dispose()

    $displayRect = [System.Drawing.RectangleF]::new(22 * $scale, 30 * $scale, 276 * $scale, 260 * $scale)
    $displayBrush = [System.Drawing.Drawing2D.LinearGradientBrush]::new($displayRect, $palette.DisplayTop, $palette.DisplayBottom, 90)
    $Graphics.FillRectangle($displayBrush, $displayRect); $displayBrush.Dispose()
    $displayPen = [System.Drawing.Pen]::new((With-Alpha $palette.ArmorEdge 100), [Math]::Max(1, 2 * $scale))
    $Graphics.DrawRectangle($displayPen, $displayRect.X, $displayRect.Y, $displayRect.Width, $displayRect.Height); $displayPen.Dispose()
    $linePen = [System.Drawing.Pen]::new((With-Alpha $palette.Text 12), 1)
    for ($y = $displayRect.Y + 6; $y -lt $displayRect.Bottom; $y += 4 * $scale) {
        $Graphics.DrawLine($linePen, $displayRect.X, $y, $displayRect.Right, $y)
    }
    $linePen.Dispose()

    $topFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(8, 10 * $scale), [System.Drawing.FontStyle]::Bold)
    $topBrush = [System.Drawing.SolidBrush]::new($palette.Accent)
    $topRect = New-RoundedPath ([System.Drawing.RectangleF]::new(82 * $scale, 5 * $scale, 116 * $scale, 22 * $scale)) 4
    $ventBrush = [System.Drawing.SolidBrush]::new($palette.Vent)
    $Graphics.FillPath($ventBrush, $topRect); $ventBrush.Dispose()
    Draw-CenteredText $Graphics 'CODEX' $topFont $topBrush (82 * $scale) (5 * $scale) (116 * $scale) (22 * $scale)
    $topRect.Dispose(); $topFont.Dispose(); $topBrush.Dispose()

    $reading = $script:GaugeState.Reading
    $readingStale = $false
    if ($null -ne $reading) {
        $readingStale = (([DateTimeOffset]::Now - $reading.At).TotalSeconds -ge 1800)
    }
    $ledColor = if ($null -ne $reading -and -not $readingStale) { Html-Color '#51FF9B' } else { With-Alpha $palette.Text 45 }
    $led = [System.Drawing.SolidBrush]::new($ledColor)
    $Graphics.FillEllipse($led, 72 * $scale, 10 * $scale, 9 * $scale, 9 * $scale); $led.Dispose()

    if ($null -eq $reading) {
        $font = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(13, 17 * $scale), [System.Drawing.FontStyle]::Bold)
        $brush = [System.Drawing.SolidBrush]::new($palette.Text)
        Draw-CenteredText $Graphics '等待用量' $font $brush 0 (120 * $scale) $side (42 * $scale)
        $font.Dispose(); $brush.Dispose()
        $errFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(7, 8 * $scale))
        $errBrush = [System.Drawing.SolidBrush]::new((With-Alpha $palette.Text 160))
        Draw-CenteredText $Graphics $script:GaugeState.Error $errFont $errBrush (30 * $scale) (166 * $scale) (260 * $scale) (42 * $scale)
        $errFont.Dispose(); $errBrush.Dispose()
        return
    }

    $ordered = @($reading.Windows | Sort-Object Minutes)
    if ($ordered.Count -eq 0) {
        $script:GaugeState.Error = 'Codex 额度窗口为空，请重新刷新。'
        return
    }
    $primary = $ordered[0]
    $secondary = if ($ordered.Count -gt 1) { $ordered[1] } else { $null }
    $stale = $readingStale
    $usageColor = Get-UsageColor $primary.Used $stale
    $cx = 160 * $scale; $cy = if ($null -eq $secondary) { 150 * $scale } else { 132 * $scale }
    $tickPen = [System.Drawing.Pen]::new((With-Alpha $palette.Tick 150), [Math]::Max(1, 1.5 * $scale))
    $redPen = [System.Drawing.Pen]::new((Html-Color '#FF5757'), [Math]::Max(1, 2 * $scale))
    for ($i = 0; $i -le 40; $i++) {
        $turn = $i / 40.0
        $from = Get-PointOnDial $cx $cy (112 * $scale) (0.625 + 0.75 * $turn)
        $tickLength = if ($i % 10 -eq 0) { 101 } else { 105 }
        $to = Get-PointOnDial $cx $cy ($tickLength * $scale) (0.625 + 0.75 * $turn)
        $tickBrush = if ($turn -ge .95) { $redPen } else { $tickPen }
        $Graphics.DrawLine($tickBrush, $from, $to)
    }
    $tickPen.Dispose(); $redPen.Dispose()
    for ($i = 0; $i -lt 20; $i++) {
        $active = $i -lt [Math]::Round(($primary.Used / 100) * 20)
        $ledColor = if ($stale) { With-Alpha $palette.Text 40 } elseif ($active) { $usageColor } else { With-Alpha $palette.Text 35 }
        Draw-ArcBlock $Graphics $cx $cy (87 * $scale) (17 * $scale) $i 20 $ledColor
    }

    if ($null -ne $primary.Reset) {
        $resetTurn = Clamp-Double (([DateTimeOffset]::Now - $primary.Reset.AddMinutes(-$primary.Minutes)).TotalSeconds / ($primary.Minutes * 60.0)) 0 1
        $needlePen = [System.Drawing.Pen]::new($palette.Text, [Math]::Max(1, 2 * $scale))
        $needle = Get-PointOnDial $cx $cy (106 * $scale) (0.625 + 0.75 * $resetTurn)
        $base = Get-PointOnDial $cx $cy (76 * $scale) (0.625 + 0.75 * $resetTurn)
        $Graphics.DrawLine($needlePen, $base.X, $base.Y, $needle.X, $needle.Y); $needlePen.Dispose()
        $bugBrush = [System.Drawing.SolidBrush]::new($palette.Text)
        $bug = Get-PointOnDial $cx $cy (112 * $scale) (0.625 + 0.75 * $resetTurn)
        $Graphics.FillEllipse($bugBrush, $bug.X - 5 * $scale, $bug.Y - 5 * $scale, 10 * $scale, 10 * $scale); $bugBrush.Dispose()
    }

    Draw-Badge $Graphics (Get-WindowTag $primary.Minutes) $palette (102 * $scale) (82 * $scale) (42 * $scale) (28 * $scale)
    $fontSmall = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(9, 12 * $scale), [System.Drawing.FontStyle]::Bold)
    $fontPercent = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(23, 37 * $scale), [System.Drawing.FontStyle]::Bold)
    $fontBody = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(10, 16 * $scale), [System.Drawing.FontStyle]::Bold)
    $textBrush = [System.Drawing.SolidBrush]::new($palette.Text)
    $usageBrush = [System.Drawing.SolidBrush]::new($usageColor)
    Draw-CenteredText $Graphics '已用' $fontSmall $textBrush (150 * $scale) (85 * $scale) (48 * $scale) (22 * $scale)
    Draw-CenteredText $Graphics ("{0:N0}%" -f $primary.Used) $fontPercent $usageBrush 0 (108 * $scale) $side (55 * $scale)
    Draw-CenteredText $Graphics ("剩余 {0:N0}%" -f (100 - [Math]::Round($primary.Used))) $fontBody $textBrush (78 * $scale) (166 * $scale) (115 * $scale) (28 * $scale)
    $deviation = Get-PaceDeviation $primary ([DateTimeOffset]::Now)
    if ($null -ne $deviation) {
        $pace = [int][Math]::Round($deviation * 100)
        $paceText = if ($pace -gt 3) { "+$pace" } elseif ($pace -lt -10) { "−$(-$pace)" } else { '✓' }
        $paceColor = if ($pace -gt 3) { $palette.Over } elseif ($pace -lt -10) { $palette.Roomy } else { Html-Color '#35E878' }
        $paceFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(8, 11 * $scale), [System.Drawing.FontStyle]::Bold)
        $paceBrush = [System.Drawing.SolidBrush]::new($paceColor)
        $pacePath = New-RoundedPath ([System.Drawing.RectangleF]::new(198 * $scale, 170 * $scale, 40 * $scale, 23 * $scale)) (4 * $scale)
        $Graphics.FillPath($paceBrush, $pacePath)
        $paceTextBrush = [System.Drawing.SolidBrush]::new((Html-Color '#17171E'))
        Draw-CenteredText $Graphics $paceText $paceFont $paceTextBrush (198 * $scale) (170 * $scale) (40 * $scale) (23 * $scale)
        $paceBrush.Dispose(); $paceTextBrush.Dispose(); $pacePath.Dispose(); $paceFont.Dispose()
    }
    $dryDate = if ($null -ne $deviation -and $deviation -gt 0.03) {
        Get-DryDate $primary ([DateTimeOffset]::Now)
    } else { $null }
    if ($null -ne $dryDate) {
        $dryFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(8, 9 * $scale), [System.Drawing.FontStyle]::Bold)
        $dryBrush = [System.Drawing.SolidBrush]::new($palette.Over)
        Draw-CenteredText $Graphics ("≈$($dryDate.ToLocalTime().ToString('HH:mm')) 用完") $dryFont $dryBrush (88 * $scale) (194 * $scale) (144 * $scale) (16 * $scale)
        $dryFont.Dispose(); $dryBrush.Dispose()
    }
    if ($null -ne $primary.Reset) {
        $resetY = if ($null -ne $dryDate) { 211 } else { 205 }
        $resetFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(9, 12 * $scale), [System.Drawing.FontStyle]::Bold)
        $countFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(10, 15 * $scale), [System.Drawing.FontStyle]::Bold)
        Draw-CenteredText $Graphics ("↻  $(Get-ResetLabel $primary.Reset ([DateTimeOffset]::Now))") $resetFont $textBrush (38 * $scale) ($resetY * $scale) (244 * $scale) (24 * $scale)
        $countBrush = [System.Drawing.SolidBrush]::new($palette.Accent)
        Draw-CenteredText $Graphics (Get-Countdown $primary.Reset ([DateTimeOffset]::Now)) $countFont $countBrush 0 (($resetY + 25) * $scale) $side (24 * $scale)
        $countBrush.Dispose()
        $resetFont.Dispose(); $countFont.Dispose()
    }
    $fontSmall.Dispose(); $fontPercent.Dispose(); $fontBody.Dispose(); $textBrush.Dispose(); $usageBrush.Dispose()

    if ($null -ne $secondary) {
        Draw-QuotaRow $Graphics $secondary (274 * $scale) $scale $palette $stale
    }
    $stripeBase = [System.Drawing.SolidBrush]::new((With-Alpha $palette.Stripe 220))
    $Graphics.FillRectangle($stripeBase, 88 * $scale, 303 * $scale, 126 * $scale, 8 * $scale)
    $stripeBase.Dispose()
    $stripePen = [System.Drawing.Pen]::new($palette.Stripe, [Math]::Max(2, 5 * $scale))
    for ($i = 0; $i -lt 9; $i++) {
        $x = (88 + $i * 14) * $scale
        $Graphics.DrawLine($stripePen, $x, 305 * $scale, $x + 8 * $scale, 297 * $scale)
    }
    $stripePen.Dispose()
    if ($stale) {
        $overlay = [System.Drawing.SolidBrush]::new((With-Alpha ([System.Drawing.Color]::Black) 105))
        $Graphics.FillRectangle($overlay, 0, 0, $side, $side); $overlay.Dispose()
        $staleFont = [System.Drawing.Font]::new('Segoe UI', [Math]::Max(8, 11 * $scale), [System.Drawing.FontStyle]::Bold)
        $staleBrush = [System.Drawing.SolidBrush]::new($palette.Text)
        Draw-CenteredText $Graphics '数据已过期' $staleFont $staleBrush 0 (130 * $scale) $side (28 * $scale)
        $staleFont.Dispose(); $staleBrush.Dispose()
    }
}

Read-GaugeSettings
$form = [System.Windows.Forms.Form]::new()
$form.Text = 'Codex Gauge'
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = (Html-Color '#101018')
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
$form.MinimizeBox = $false
$form.MaximizeBox = $false

$canvas = [System.Windows.Forms.Panel]::new()
$canvas.Dock = [System.Windows.Forms.DockStyle]::Fill
$canvas.BackColor = (Html-Color '#101018')
$canvas.ContextMenuStrip = $null
$form.Controls.Add($canvas)
$doubleBuffered = $canvas.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic')
if ($null -ne $doubleBuffered) { $doubleBuffered.SetValue($canvas, $true, $null) }

function Get-SizePixels {
    switch ($script:GaugeState.Size) {
        'small' { return 236 }
        'large' { return 360 }
        default { return 300 }
    }
}

function Update-WindowRegion {
    if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) {
        $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
        $path.AddEllipse(2, 2, $form.ClientSize.Width - 4, $form.ClientSize.Height - 4)
        $form.Region = [System.Drawing.Region]::new($path)
        $path.Dispose()
        return
    }
    $s = [Math]::Min($form.ClientSize.Width, $form.ClientSize.Height)
    $skin = $script:GaugeState.Skin
    $cut = $script:ArtFiles.ContainsKey($skin) -and $script:ArtFiles.ContainsKey($skin + '-frame') -and $skin -in @('mecha', 'eva', 'bujin', 'huolin')
    if ($skin -eq 'focus' -or ($script:ArtFiles.ContainsKey($skin) -and -not $cut)) {
        $round = if ($skin -eq 'focus') { $s * 0.21 } elseif ($script:ThemeStyles.ContainsKey($skin)) { $s * 0.125 } else { $s * 0.11 }
        $path = New-RoundedPath ([System.Drawing.RectangleF]::new(0, 0, $s, $s)) $round
        $form.Region = [System.Drawing.Region]::new($path)
        $path.Dispose()
        return
    }
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $inset = if ($cut) { 0 } else { 2 * $s / 320 }
    $d = if ($cut) { 11 * $s / 176 } else { 48 * $s / 320 }
    $path.AddPolygon([System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new($d, $inset),
        [System.Drawing.PointF]::new($s - $d, $inset),
        [System.Drawing.PointF]::new($s - $inset, $d),
        [System.Drawing.PointF]::new($s - $inset, $s - $d),
        [System.Drawing.PointF]::new($s - $d, $s - $inset),
        [System.Drawing.PointF]::new($d, $s - $inset),
        [System.Drawing.PointF]::new($inset, $s - $d),
        [System.Drawing.PointF]::new($inset, $d)))
    $form.Region = [System.Drawing.Region]::new($path)
    $path.Dispose()
}

function Fit-WindowToDisplay {
    $work = [System.Windows.Forms.Screen]::FromRectangle($form.Bounds).WorkingArea
    $x = Clamp-Double $form.Left $work.Left ($work.Right - $form.Width)
    $y = Clamp-Double $form.Top $work.Top ($work.Bottom - $form.Height)
    if ($script:GaugeState.Dock -eq 'left') { $x = $work.Left + 2 }
    if ($script:GaugeState.Dock -eq 'right') { $x = $work.Right - $form.Width - 2 }
    $form.Location = [System.Drawing.Point]::new($x, $y)
}

function Apply-WindowSize {
    if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) { return }
    $old = $form.ClientSize
    $size = Get-SizePixels
    $form.ClientSize = [System.Drawing.Size]::new($size, $size)
    if ($old.Width -gt 0) {
        $form.Location = [System.Drawing.Point]::new(($form.Location.X - ($size - $old.Width) / 2), ($form.Location.Y - ($size - $old.Height) / 2))
    }
    Fit-WindowToDisplay
    Update-WindowRegion
    $canvas.Invalidate()
}

function Collapse-ToEdge {
    param([string]$Edge)
    $work = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $script:GaugeState.Dock = $Edge
    $script:GaugeState.Expanded = $false
    $hoverTimer.Stop()
    $form.ClientSize = [System.Drawing.Size]::new(70, 70)
    $x = if ($Edge -eq 'left') { $work.Left + 2 } else { $work.Right - 72 }
    $y = [Math]::Min([Math]::Max($form.Location.Y, $work.Top + 2), $work.Bottom - 72)
    $form.Location = [System.Drawing.Point]::new($x, $y)
    Update-WindowRegion; Save-GaugeSettings; $canvas.Invalidate()
}

function Expand-FromEdge {
    if (-not $script:GaugeState.Dock -or $script:GaugeState.Expanded) { return }
    $edge = $script:GaugeState.Dock
    $work = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $script:GaugeState.Expanded = $true
    $hoverTimer.Start()
    $size = Get-SizePixels
    $x = if ($edge -eq 'left') { $work.Left + 2 } else { $work.Right - $size - 2 }
    $form.ClientSize = [System.Drawing.Size]::new($size, $size)
    $form.Location = [System.Drawing.Point]::new($x, [Math]::Min([Math]::Max($form.Location.Y, $work.Top + 2), $work.Bottom - $size - 2))
    Update-WindowRegion; $canvas.Invalidate()
}

# File polling and painting have different deadlines. Include minute boundaries for
# the pace marker as well as the actual countdown boundary (it may have a seconds offset).
function Get-GaugeDisplayKey {
    param($Snapshot, [DateTimeOffset]$Now)
    $reading = $Snapshot.Reading
    if ($null -eq $reading) { return 'empty/' + $Snapshot.Error }
    $stale = ($Now - $reading.At).TotalSeconds -ge 1800
    $parts = @($stale)
    if ($stale) { $parts += $reading.At.ToLocalTime().ToString('HH:mm') }
    foreach ($window in $reading.Windows) {
        $parts += $window.Minutes, $window.Used
        if ($null -ne $window.Reset) {
            $parts += $window.Reset.UtcTicks, $Now.ToString('yyyyMMddHHmmzzz'), (Get-Countdown $window.Reset $Now)
        }
    }
    return $parts -join '/'
}

function Refresh-Gauge {
    $result = Get-CodexSnapshot
    $script:GaugeState.Reading = $result.Reading
    $script:GaugeState.Error = $result.Error
    $key = Get-GaugeDisplayKey $result ([DateTimeOffset]::Now)
    if ($key -ne $script:GaugeState.DisplayKey) {
        $script:GaugeState.DisplayKey = $key
        $canvas.Invalidate()
    }
}

function Add-MenuItem {
    param($Menu, [string]$Title, [string]$Tag, [scriptblock]$Action)
    $item = [System.Windows.Forms.ToolStripMenuItem]::new($Title)
    $item.Tag = $Tag
    $item.Add_Click($Action)
    [void]$Menu.DropDownItems.Add($item)
    return $item
}

$context = [System.Windows.Forms.ContextMenuStrip]::new()
$sourceItem = [System.Windows.Forms.ToolStripMenuItem]::new('用量来源：Codex')
$sourceItem.Enabled = $false
[void]$context.Items.Add($sourceItem)
[void]$context.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
$sizeMenu = [System.Windows.Forms.ToolStripMenuItem]::new('仪表大小')
[void]$context.Items.Add($sizeMenu)
foreach ($sizeName in @('small', 'medium', 'large')) {
    $sizeLabel = @{ small = '小'; medium = '中'; large = '大' }[$sizeName]
    Add-MenuItem $sizeMenu $sizeLabel $sizeName { param($sender, $event); $script:GaugeState.Size = [string]$sender.Tag; Save-GaugeSettings; Apply-WindowSize } | Out-Null
}
$skinMenu = [System.Windows.Forms.ToolStripMenuItem]::new('皮肤')
[void]$context.Items.Add($skinMenu)
$skinLabels = [ordered]@{
    orbit = '星轨夜航'; coast = '海风车站'; crane = '丹鹤听松'; focus = '静夜光环'
    mecha = '白色机甲'; eva = 'EVA 紫绿'; bujin = '漆黑武士'; huolin = '火麟飞 赤金'
    sakura = '樱花粉'; lavender = '雷电将军'; mint = '薄荷青'
}
if (-not $script:ArtFiles.ContainsKey('lavender')) { $skinLabels.lavender = '薰衣草紫' }
foreach ($skinName in $skinLabels.Keys) {
    if ($skinName -in @('orbit', 'coast', 'crane') -and -not $script:ArtFiles.ContainsKey($skinName)) { continue }
    Add-MenuItem $skinMenu $skinLabels[$skinName] $skinName {
        param($sender, $event)
        $script:GaugeState.Skin = [string]$sender.Tag
        Save-GaugeSettings
        Update-WindowRegion
        $canvas.Invalidate()
    } | Out-Null
}
if (-not $skinLabels.Contains($script:GaugeState.Skin) -or
    ($script:GaugeState.Skin -in @('orbit', 'coast', 'crane') -and -not $script:ArtFiles.ContainsKey($script:GaugeState.Skin))) {
    $script:GaugeState.Skin = 'mecha'
}
$context.Add_Opening({
    foreach ($item in $skinMenu.DropDownItems) { $item.Checked = $item.Tag -eq $script:GaugeState.Skin }
    foreach ($item in $sizeMenu.DropDownItems) { $item.Checked = $item.Tag -eq $script:GaugeState.Size }
})
$refreshItem = [System.Windows.Forms.ToolStripMenuItem]::new('立即刷新')
$refreshItem.Add_Click({ $script:ReadingCache = @{}; $script:GaugeState.DisplayKey = $null; Refresh-Gauge })
[void]$context.Items.Add($refreshItem)
$openItem = [System.Windows.Forms.ToolStripMenuItem]::new('打开 Codex 数据目录')
$openItem.Add_Click({ if (Test-Path -LiteralPath $SessionsPath) { Start-Process explorer.exe -ArgumentList @($SessionsPath) } })
[void]$context.Items.Add($openItem)
[void]$context.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
$exitItem = [System.Windows.Forms.ToolStripMenuItem]::new('退出')
$exitItem.Add_Click({ $form.Close() })
[void]$context.Items.Add($exitItem)
$canvas.ContextMenuStrip = $context

$drag = @{ Active = $false; OffsetX = 0; OffsetY = 0 }
$canvas.Add_MouseDown({ param($sender, $event)
    if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) { Expand-FromEdge }
        $drag.Active = $true
        $drag.OffsetX = [System.Windows.Forms.Cursor]::Position.X - $form.Left
        $drag.OffsetY = [System.Windows.Forms.Cursor]::Position.Y - $form.Top
    }
})
$canvas.Add_MouseMove({ param($sender, $event)
    if ($drag.Active) {
        $cursor = [System.Windows.Forms.Cursor]::Position
        $form.Location = [System.Drawing.Point]::new(($cursor.X - $drag.OffsetX), ($cursor.Y - $drag.OffsetY))
    }
})
$canvas.Add_MouseUp({ param($sender, $event)
    if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Left -and $drag.Active) {
        $drag.Active = $false
        $work = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
        if ($form.Left -le $work.Left + 18) { Collapse-ToEdge 'left' }
        elseif ($form.Right -ge $work.Right - 18) { Collapse-ToEdge 'right' }
        else { $hoverTimer.Stop(); $script:GaugeState.Dock = ''; $script:GaugeState.Expanded = $false; Save-GaugeSettings; Update-WindowRegion }
    }
})
$canvas.Add_MouseEnter({ Expand-FromEdge })

$hoverTimer = [System.Windows.Forms.Timer]::new()
$hoverTimer.Interval = 250
$hoverTimer.Add_Tick({
    if ($script:GaugeState.Dock -and $script:GaugeState.Expanded -and -not $drag.Active -and -not $context.Visible) {
        if (-not $form.Bounds.Contains([System.Windows.Forms.Cursor]::Position)) { Collapse-ToEdge $script:GaugeState.Dock }
    }
})

$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = [Math]::Max(1, $RefreshSeconds) * 1000
$timer.Add_Tick({ Refresh-Gauge })
$form.Add_FormClosed({
    $timer.Stop()
    $hoverTimer.Stop()
    $timer.Dispose()
    $hoverTimer.Dispose()
    foreach ($image in $script:ArtImages.Values) { if ($null -ne $image) { $image.Dispose() } }
    Save-GaugeSettings
    if ($null -ne $script:GaugeMutex) {
        try { $script:GaugeMutex.ReleaseMutex() } catch { }
        $script:GaugeMutex.Dispose()
        $script:GaugeMutex = $null
    }
})

$initialSize = Get-SizePixels
$form.ClientSize = [System.Drawing.Size]::new($initialSize, $initialSize)
$workArea = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
if ($null -ne $script:GaugeState.X -and $null -ne $script:GaugeState.Y -and
    -not [string]::IsNullOrWhiteSpace([string]$script:GaugeState.X) -and
    -not [string]::IsNullOrWhiteSpace([string]$script:GaugeState.Y)) {
    $form.Location = [System.Drawing.Point]::new([int]$script:GaugeState.X, [int]$script:GaugeState.Y)
} else {
    $form.Location = [System.Drawing.Point]::new(($workArea.Right - $initialSize - 28), ($workArea.Top + 28))
}
if ($script:GaugeState.Dock -notin @('left', 'right')) { $script:GaugeState.Dock = '' }
if ($script:GaugeState.Dock) { Collapse-ToEdge $script:GaugeState.Dock } else { Fit-WindowToDisplay; Update-WindowRegion }

$canvas.Add_Paint({ param($sender, $event); Draw-Gauge $event.Graphics $sender.ClientSize.Width $sender.ClientSize.Height })
Refresh-Gauge
$timer.Start()
[System.Windows.Forms.Application]::Run($form)
