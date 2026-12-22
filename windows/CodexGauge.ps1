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
if ($windowsVersion.Major -lt 10 -or
    ($windowsVersion.Major -eq 10 -and $windowsVersion.Build -lt $minimumWindowsBuild)) {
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
    param([AllowNull()][string]$Value)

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
        if ($null -eq $window) {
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

        if ($minutes -lt 1 -or $minutes -gt 525600 -or $percent -lt 0 -or $percent -gt 100) {
            continue
        }

        $reset = $null
        try {
            if ($null -ne $window.resets_at) {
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
    param($File, [string]$Provider)
    try { $tail = @(Get-Content -LiteralPath $File.FullName -Tail 4000 -ErrorAction Stop) }
    catch { return $null }
    $events = @()
    foreach ($line in $tail) {
        $event = ConvertFrom-JsonLine ([string]$line)
        if ($null -eq $event -or $event.type -ne 'event_msg') { continue }
        $kind = [string]$event.payload.type
        if ($kind -notin @('token_count', 'codex.rate_limits')) { continue }
        $rateLimits = $event.payload.rate_limits
        if ($null -eq $rateLimits) { continue }
        $windows = @(Get-RateLimitWindows $rateLimits)
        $at = Get-EventTime ([string]$event.timestamp)
        if ($windows.Count -eq 0 -or $null -eq $at) { continue }
        $events += [pscustomobject]@{
            Provider = $Provider
            Plan = [string]$rateLimits.plan_type
            At = $at
            Windows = $windows
        }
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
    $files = @(Get-ChildItem -LiteralPath $SessionsPath -Filter 'rollout-*.jsonl' -File -Recurse -ErrorAction SilentlyContinue)
    foreach ($file in $files) {
        try {
            $metaLine = @(Get-Content -LiteralPath $file.FullName -TotalCount 1 -ErrorAction Stop | Select-Object -First 1)
        }
        catch {
            continue
        }

        $meta = ConvertFrom-JsonLine ([string]$metaLine)
        if ($null -eq $meta -or $meta.type -ne 'session_meta') {
            continue
        }

        $provider = ([string]$meta.payload.model_provider).Trim()
        if ([string]::IsNullOrWhiteSpace($provider)) {
            $provider = '<unknown>'
        }

        # The latest rate-limit event is normally near the end. A bounded tail
        # keeps refreshes cheap and avoids retaining conversation content.
        $reading = Get-LatestFileReading $file $provider
        if ($null -ne $reading -and (-not $latestByProvider.ContainsKey($provider) -or
            $reading.At -gt $latestByProvider[$provider].At)) {
            $latestByProvider[$provider] = $reading
        }
    }

    if ($latestByProvider.Count -eq 0) {
        return [pscustomobject]@{
            Error = 'No Codex rate-limit event yet. Send one request in Codex and refresh.'
            Reading = $null
        }
    }

    $readings = @($latestByProvider.Values)
    $reliable = @($readings | Where-Object {
        $reading = $_
        @($reading.Windows | Where-Object {
            $null -ne $_.Reset -and $_.Reset -gt $reading.At
        }).Count -gt 0
    })
    $candidates = if ($reliable.Count -gt 0) { $reliable } else { $readings }
    $latest = @($candidates | Sort-Object At -Descending | Select-Object -First 1)[0]
    $activeWindows = @($latest.Windows | Where-Object {
        $null -eq $_.Reset -or $_.Reset -gt [DateTimeOffset]::Now
    })
    if ($activeWindows.Count -eq 0) {
        return [pscustomobject]@{
            Error = 'Codex window ended. Send a new request and refresh.'
            Reading = $null
        }
    }
    $latest.Windows = $activeWindows

    return [pscustomobject]@{
        Error = $null
        Reading = $latest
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
    $minutes = [int][Math]::Ceiling($seconds / 60)
    $days = [int]($minutes / 1440)
    $hours = [int](($minutes % 1440) / 60)
    $rest = [int]($minutes % 60)
    if ($days -gt 0) { return "${days}d ${hours}h" }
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
    $pen = [System.Drawing.Pen]::new($Palette.ArmorEdge, 1.5)
    $Graphics.DrawPath($pen, $graphicsPath)
    $pen.Dispose(); $graphicsPath.Dispose()
    if ($null -eq $Reading -or @($Reading.Windows).Count -eq 0) { return }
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

function Draw-Gauge {
    param($Graphics, [float]$Width, [float]$Height)
    $side = [Math]::Min($Width, $Height)
    $scale = $side / 320.0
    $palette = Get-SkinPalette $script:GaugeState.Skin
    $Graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $Graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $Graphics.Clear((Html-Color '#101018'))
    if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) {
        $ballReading = $script:GaugeState.Reading
        $ballStale = $false
        if ($null -ne $ballReading) {
            $ballStale = (([DateTimeOffset]::Now - $ballReading.At).TotalSeconds -gt 1800)
        }
        Draw-Ball $Graphics $side $palette $ballReading $ballStale
        return
    }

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
        $readingStale = (([DateTimeOffset]::Now - $reading.At).TotalSeconds -gt 1800)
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
        $Graphics.DrawLine($needlePen, $cx, $cy, $needle.X, $needle.Y); $needlePen.Dispose()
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
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $path.AddPolygon([System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new(48 * $s / 320, 2 * $s / 320),
        [System.Drawing.PointF]::new(272 * $s / 320, 2 * $s / 320),
        [System.Drawing.PointF]::new(318 * $s / 320, 48 * $s / 320),
        [System.Drawing.PointF]::new(318 * $s / 320, 272 * $s / 320),
        [System.Drawing.PointF]::new(272 * $s / 320, 318 * $s / 320),
        [System.Drawing.PointF]::new(48 * $s / 320, 318 * $s / 320),
        [System.Drawing.PointF]::new(2 * $s / 320, 272 * $s / 320),
        [System.Drawing.PointF]::new(2 * $s / 320, 48 * $s / 320)))
    $form.Region = [System.Drawing.Region]::new($path)
    $path.Dispose()
}

function Apply-WindowSize {
    if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) { return }
    $old = $form.ClientSize
    $size = Get-SizePixels
    $form.ClientSize = [System.Drawing.Size]::new($size, $size)
    if ($old.Width -gt 0) {
        $form.Location = [System.Drawing.Point]::new(($form.Location.X - ($size - $old.Width) / 2), ($form.Location.Y - ($size - $old.Height) / 2))
    }
    Update-WindowRegion
    $canvas.Invalidate()
}

function Collapse-ToEdge {
    param([string]$Edge)
    $work = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $script:GaugeState.Dock = $Edge
    $script:GaugeState.Expanded = $false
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
    $size = Get-SizePixels
    $x = if ($edge -eq 'left') { $work.Left + 2 } else { $work.Right - $size - 2 }
    $form.ClientSize = [System.Drawing.Size]::new($size, $size)
    $form.Location = [System.Drawing.Point]::new($x, [Math]::Min([Math]::Max($form.Location.Y, $work.Top + 2), $work.Bottom - $size - 2))
    Update-WindowRegion; $canvas.Invalidate()
}

function Refresh-Gauge {
    $result = Get-CodexSnapshot
    $script:GaugeState.Reading = $result.Reading
    $script:GaugeState.Error = $result.Error
    $canvas.Invalidate()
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
foreach ($skinName in @('mecha', 'eva', 'bujin', 'huolin', 'sakura', 'lavender', 'mint')) {
    $skinLabels = @{ mecha = '白色机甲'; eva = 'EVA 紫绿'; bujin = '漆黑武士'; huolin = '火麟飞 赤金'; sakura = '樱花粉'; lavender = '薰衣草紫'; mint = '薄荷青' }
    Add-MenuItem $skinMenu $skinLabels[$skinName] $skinName { param($sender, $event); $script:GaugeState.Skin = [string]$sender.Tag; Save-GaugeSettings; $canvas.Invalidate() } | Out-Null
}
$refreshItem = [System.Windows.Forms.ToolStripMenuItem]::new('立即刷新')
$refreshItem.Add_Click({ Refresh-Gauge })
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
        else { $script:GaugeState.Dock = ''; $script:GaugeState.Expanded = $false; Save-GaugeSettings; Update-WindowRegion }
    }
})
$canvas.Add_MouseEnter({ Expand-FromEdge })

$hoverTimer = [System.Windows.Forms.Timer]::new()
$hoverTimer.Interval = 250
$hoverTimer.Add_Tick({
    if ($script:GaugeState.Dock -and $script:GaugeState.Expanded -and -not $drag.Active) {
        if (-not $form.Bounds.Contains([System.Windows.Forms.Cursor]::Position)) { Collapse-ToEdge $script:GaugeState.Dock }
    }
})

$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = [Math]::Max(1, $RefreshSeconds) * 1000
$timer.Add_Tick({ Refresh-Gauge })
$form.Add_FormClosed({
    $timer.Stop()
    $hoverTimer.Stop()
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
if ($script:GaugeState.Dock) { Collapse-ToEdge $script:GaugeState.Dock } else { Update-WindowRegion }

$canvas.Add_Paint({ param($sender, $event); Draw-Gauge $event.Graphics $sender.ClientSize.Width $sender.ClientSize.Height })
Refresh-Gauge
$timer.Start(); $hoverTimer.Start()
[System.Windows.Forms.Application]::Run($form)
