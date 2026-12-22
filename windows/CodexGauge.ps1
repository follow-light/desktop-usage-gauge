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

    $windows = New-Object System.Collections.Generic.List[object]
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
                $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$window.resets_at).ToLocalTime()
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

    return @($windows | Sort-Object Minutes -Unique)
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

function Get-PointOnDial {
    param([double]$CenterX, [double]$CenterY, [double]$Radius, [double]$Turn)
    $angle = ($Turn * 2 * [Math]::PI) - ([Math]::PI / 2)
    return [System.Drawing.PointF]::new(
        [float]($CenterX + [Math]::Cos($angle) * $Radius),
        [float]($CenterY + [Math]::Sin($angle) * $Radius))
}

function New-RoundedPath {
    param([System.Drawing.RectangleF]$Rect, [float]$Radius)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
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
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $Graphics.DrawString($Text, $Font, $Brush, [System.Drawing.RectangleF]::new($X, $Y, $Width, $Height), $format)
    $format.Dispose()
}

function Draw-Badge {
    param($Graphics, [string]$Text, $Palette, [float]$X, [float]$Y, [float]$Width, [float]$Height)
    $rect = [System.Drawing.RectangleF]::new($X, $Y, $Width, $Height)
    $path = New-RoundedPath $rect 4
    $pen = New-Object System.Drawing.Pen($Palette.Accent, 2)
    $Graphics.DrawPath($pen, $path)
    $font = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(8, $Height * 0.54), [System.Drawing.FontStyle]::Bold)
    $brush = New-Object System.Drawing.SolidBrush($Palette.Accent)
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
    $brush = New-Object System.Drawing.SolidBrush($Color)
    $Graphics.FillPolygon($brush, $points)
    $brush.Dispose()
}

function Draw-QuotaRow {
    param($Graphics, $Window, [float]$Y, [float]$Scale, $Palette, [bool]$Stale)
    if ($null -eq $Window) { return }
    $color = Get-UsageColor $Window.Used $Stale
    $font = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(8, 8 * $Scale), [System.Drawing.FontStyle]::Bold)
    $badgeFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(7, 7 * $Scale), [System.Drawing.FontStyle]::Bold)
    $badgePen = New-Object System.Drawing.Pen($Palette.Accent, [Math]::Max(1, 1 * $Scale))
    $badge = [System.Drawing.RectangleF]::new(16 * $Scale, $Y, 30 * $Scale, 16 * $Scale)
    $Graphics.DrawRectangle($badgePen, $badge.X, $badge.Y, $badge.Width, $badge.Height)
    $accentBrush = New-Object System.Drawing.SolidBrush($Palette.Accent)
    Draw-CenteredText $Graphics (Get-WindowTag $Window.Minutes) $badgeFont $accentBrush $badge.X $badge.Y $badge.Width $badge.Height
    $barX = 52 * $Scale; $barW = 112 * $Scale; $barH = 7 * $Scale
    $segments = if ($Window.Minutes -ge 10080) { 7 } elseif ($Window.Minutes -ge 300) { 5 } else { 6 }
    $cellW = ($barW - (($segments - 1) * 2 * $Scale)) / $segments
    $usedCells = [Math]::Round(($Window.Used / 100) * $segments)
    for ($i = 0; $i -lt $segments; $i++) {
        $cell = [System.Drawing.RectangleF]::new($barX + $i * ($cellW + 2 * $Scale), $Y + 4 * $Scale, $cellW, $barH)
        $fill = if ($i -lt $usedCells) { $color } else { With-Alpha $Palette.Text 35 }
        $brush = New-Object System.Drawing.SolidBrush($fill)
        $Graphics.FillRectangle($brush, $cell)
        $brush.Dispose()
    }
    $valueBrush = New-Object System.Drawing.SolidBrush($color)
    Draw-CenteredText $Graphics ("{0:N0}%" -f $Window.Used) $font $valueBrush (172 * $Scale) $Y (44 * $Scale) (16 * $Scale)
    $badgePen.Dispose(); $accentBrush.Dispose(); $font.Dispose(); $badgeFont.Dispose(); $valueBrush.Dispose()
}

function Draw-Ball {
    param($Graphics, [float]$Side, $Palette, $Reading, [bool]$Stale)
    $graphicsPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    $graphicsPath.AddEllipse(4, 4, $Side - 8, $Side - 8)
    $armor = New-Object System.Drawing.Drawing2D.LinearGradientBrush([System.Drawing.RectangleF]::new(0, 0, $Side, $Side), $Palette.ArmorTop, $Palette.ArmorBottom, 90)
    $Graphics.FillPath($armor, $graphicsPath)
    $armor.Dispose()
    $pen = New-Object System.Drawing.Pen($Palette.ArmorEdge, 1.5)
    $Graphics.DrawPath($pen, $graphicsPath)
    $pen.Dispose(); $graphicsPath.Dispose()
    if ($null -eq $Reading) { return }
    $primary = @($Reading.Windows | Sort-Object Minutes)[0]
    $color = Get-UsageColor $primary.Used $Stale
    $cx = $Side / 2; $cy = $Side / 2
    for ($i = 0; $i -lt 20; $i++) {
        $active = $i -lt [Math]::Round(($primary.Used / 100) * 20)
        $ledColor = if ($active) { $color } else { With-Alpha $Palette.Text 30 }
        Draw-ArcBlock $Graphics $cx $cy ($Side * 0.34) 4 $i 20 $ledColor
    }
    $font = New-Object System.Drawing.Font('Segoe UI', 7, [System.Drawing.FontStyle]::Bold)
    $big = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $textBrush = New-Object System.Drawing.SolidBrush($Palette.Text)
    $colorBrush = New-Object System.Drawing.SolidBrush($color)
    Draw-CenteredText $Graphics 'CODEX' $font $textBrush 0 ($Side * 0.65) $Side ($Side * 0.16)
    Draw-CenteredText $Graphics ("{0:N0}%" -f $primary.Used) $big $colorBrush 0 ($Side * 0.30) $Side ($Side * 0.25)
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
        Draw-Ball $Graphics $side $palette $script:GaugeState.Reading $false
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
    $armorBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush([System.Drawing.RectangleF]::new(0, 0, $side, $side), $palette.ArmorTop, $palette.ArmorBottom, 90)
    $Graphics.FillPolygon($armorBrush, $armor); $armorBrush.Dispose()
    $armorPen = New-Object System.Drawing.Pen($palette.ArmorEdge, [Math]::Max(1, 2 * $scale))
    $Graphics.DrawPolygon($armorPen, $armor); $armorPen.Dispose()

    $displayRect = [System.Drawing.RectangleF]::new(22 * $scale, 30 * $scale, 276 * $scale, 260 * $scale)
    $displayBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($displayRect, $palette.DisplayTop, $palette.DisplayBottom, 90)
    $Graphics.FillRectangle($displayBrush, $displayRect); $displayBrush.Dispose()
    $displayPen = New-Object System.Drawing.Pen((With-Alpha $palette.ArmorEdge 100), [Math]::Max(1, 2 * $scale))
    $Graphics.DrawRectangle($displayPen, $displayRect.X, $displayRect.Y, $displayRect.Width, $displayRect.Height); $displayPen.Dispose()
    $linePen = New-Object System.Drawing.Pen((With-Alpha $palette.Text 12), 1)
    for ($y = $displayRect.Y + 6; $y -lt $displayRect.Bottom; $y += 4 * $scale) {
        $Graphics.DrawLine($linePen, $displayRect.X, $y, $displayRect.Right, $y)
    }
    $linePen.Dispose()

    $topFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(8, 10 * $scale), [System.Drawing.FontStyle]::Bold)
    $topBrush = New-Object System.Drawing.SolidBrush($palette.Accent)
    $topRect = New-RoundedPath ([System.Drawing.RectangleF]::new(82 * $scale, 5 * $scale, 116 * $scale, 22 * $scale)) 4
    $ventBrush = New-Object System.Drawing.SolidBrush($palette.Vent)
    $Graphics.FillPath($ventBrush, $topRect); $ventBrush.Dispose()
    Draw-CenteredText $Graphics 'CODEX  ↔' $topFont $topBrush (82 * $scale) (5 * $scale) (116 * $scale) (22 * $scale)
    $topRect.Dispose(); $topFont.Dispose(); $topBrush.Dispose()

    $led = New-Object System.Drawing.SolidBrush((Html-Color '#51FF9B'))
    $Graphics.FillEllipse($led, 244 * $scale, 10 * $scale, 9 * $scale, 9 * $scale); $led.Dispose()
    $statusFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(7, 8 * $scale), [System.Drawing.FontStyle]::Bold)
    $statusBrush = New-Object System.Drawing.SolidBrush((With-Alpha $palette.Text 160))
    Draw-CenteredText $Graphics 'LOCAL CODEX' $statusFont $statusBrush (205 * $scale) (29 * $scale) (87 * $scale) (14 * $scale)
    $statusFont.Dispose(); $statusBrush.Dispose()

    $reading = $script:GaugeState.Reading
    if ($null -eq $reading) {
        $font = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(13, 17 * $scale), [System.Drawing.FontStyle]::Bold)
        $brush = New-Object System.Drawing.SolidBrush($palette.Text)
        Draw-CenteredText $Graphics '等待用量' $font $brush 0 (120 * $scale) $side (42 * $scale)
        $font.Dispose(); $brush.Dispose()
        $errFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(7, 8 * $scale))
        $errBrush = New-Object System.Drawing.SolidBrush((With-Alpha $palette.Text 160))
        Draw-CenteredText $Graphics $script:GaugeState.Error $errFont $errBrush (30 * $scale) (166 * $scale) (260 * $scale) (42 * $scale)
        $errFont.Dispose(); $errBrush.Dispose()
        return
    }

    $ordered = @($reading.Windows | Sort-Object Minutes)
    $primary = $ordered[0]
    $secondary = if ($ordered.Count -gt 1) { $ordered[1] } else { $null }
    $stale = (([DateTimeOffset]::Now - $reading.At).TotalSeconds -gt 1800)
    $usageColor = Get-UsageColor $primary.Used $stale
    $cx = 160 * $scale; $cy = if ($null -eq $secondary) { 150 * $scale } else { 132 * $scale }
    $tickPen = New-Object System.Drawing.Pen((With-Alpha $palette.Tick 150), [Math]::Max(1, 1.5 * $scale))
    $redPen = New-Object System.Drawing.Pen((Html-Color '#FF5757'), [Math]::Max(1, 2 * $scale))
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
        $needlePen = New-Object System.Drawing.Pen($palette.Text, [Math]::Max(1, 2 * $scale))
        $needle = Get-PointOnDial $cx $cy (106 * $scale) (0.625 + 0.75 * $resetTurn)
        $Graphics.DrawLine($needlePen, $cx, $cy, $needle.X, $needle.Y); $needlePen.Dispose()
        $bugBrush = New-Object System.Drawing.SolidBrush($palette.Text)
        $bug = Get-PointOnDial $cx $cy (112 * $scale) (0.625 + 0.75 * $resetTurn)
        $Graphics.FillEllipse($bugBrush, $bug.X - 5 * $scale, $bug.Y - 5 * $scale, 10 * $scale, 10 * $scale); $bugBrush.Dispose()
    }

    Draw-Badge $Graphics (Get-WindowTag $primary.Minutes) $palette (102 * $scale) (82 * $scale) (42 * $scale) (28 * $scale)
    $fontSmall = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(9, 12 * $scale), [System.Drawing.FontStyle]::Bold)
    $fontPercent = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(23, 37 * $scale), [System.Drawing.FontStyle]::Bold)
    $fontBody = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(10, 16 * $scale), [System.Drawing.FontStyle]::Bold)
    $textBrush = New-Object System.Drawing.SolidBrush($palette.Text)
    $usageBrush = New-Object System.Drawing.SolidBrush($usageColor)
    Draw-CenteredText $Graphics '已用' $fontSmall $textBrush (150 * $scale) (85 * $scale) (48 * $scale) (22 * $scale)
    Draw-CenteredText $Graphics ("{0:N0}%" -f $primary.Used) $fontPercent $usageBrush 0 (108 * $scale) $side (55 * $scale)
    Draw-CenteredText $Graphics ("剩余 {0:N0}%" -f (100 - [Math]::Round($primary.Used))) $fontBody $textBrush (78 * $scale) (166 * $scale) (115 * $scale) (28 * $scale)
    $deviation = Get-PaceDeviation $primary ([DateTimeOffset]::Now)
    if ($null -ne $deviation) {
        $pace = [int][Math]::Round($deviation * 100)
        $paceText = if ($pace -gt 3) { "+$pace" } elseif ($pace -lt -10) { "−$(-$pace)" } else { '✓' }
        $paceColor = if ($pace -gt 3) { $palette.Over } elseif ($pace -lt -10) { $palette.Roomy } else { Html-Color '#35E878' }
        $paceFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(8, 11 * $scale), [System.Drawing.FontStyle]::Bold)
        $paceBrush = New-Object System.Drawing.SolidBrush($paceColor)
        $pacePath = New-RoundedPath ([System.Drawing.RectangleF]::new(198 * $scale, 170 * $scale, 40 * $scale, 23 * $scale)) (4 * $scale)
        $Graphics.FillPath($paceBrush, $pacePath)
        $paceTextBrush = New-Object System.Drawing.SolidBrush((Html-Color '#17171E'))
        Draw-CenteredText $Graphics $paceText $paceFont $paceTextBrush (198 * $scale) (170 * $scale) (40 * $scale) (23 * $scale)
        $paceBrush.Dispose(); $paceTextBrush.Dispose(); $pacePath.Dispose(); $paceFont.Dispose()
    }
    if ($null -ne $primary.Reset) {
        $resetFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(9, 12 * $scale), [System.Drawing.FontStyle]::Bold)
        $countFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(10, 15 * $scale), [System.Drawing.FontStyle]::Bold)
        Draw-CenteredText $Graphics ("↻  $(Get-ResetLabel $primary.Reset ([DateTimeOffset]::Now))") $resetFont $textBrush (38 * $scale) (205 * $scale) (244 * $scale) (24 * $scale)
        $countBrush = New-Object System.Drawing.SolidBrush($palette.Accent)
        Draw-CenteredText $Graphics (Get-Countdown $primary.Reset ([DateTimeOffset]::Now)) $countFont $countBrush 0 (230 * $scale) $side (24 * $scale)
        $countBrush.Dispose()
        $resetFont.Dispose(); $countFont.Dispose()
    }
    $fontSmall.Dispose(); $fontPercent.Dispose(); $fontBody.Dispose(); $textBrush.Dispose(); $usageBrush.Dispose()

    if ($null -ne $secondary) {
        Draw-QuotaRow $Graphics $secondary (274 * $scale) $scale $palette $stale
    }
    $stripePen = New-Object System.Drawing.Pen($palette.Stripe, [Math]::Max(2, 5 * $scale))
    for ($i = 0; $i -lt 9; $i++) {
        $x = (88 + $i * 14) * $scale
        $Graphics.DrawLine($stripePen, $x, 305 * $scale, $x + 8 * $scale, 297 * $scale)
    }
    $stripePen.Dispose()
    if ($stale) {
        $overlay = New-Object System.Drawing.SolidBrush((With-Alpha ([System.Drawing.Color]::Black) 105))
        $Graphics.FillRectangle($overlay, 0, 0, $side, $side); $overlay.Dispose()
        $staleFont = New-Object System.Drawing.Font('Segoe UI', [Math]::Max(8, 11 * $scale), [System.Drawing.FontStyle]::Bold)
        $staleBrush = New-Object System.Drawing.SolidBrush($palette.Text)
        Draw-CenteredText $Graphics '数据已过期' $staleFont $staleBrush 0 (130 * $scale) $side (28 * $scale)
        $staleFont.Dispose(); $staleBrush.Dispose()
    }
}

Read-GaugeSettings
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Codex Gauge'
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = (Html-Color '#101018')
$form.MinimizeBox = $false
$form.MaximizeBox = $false

$canvas = New-Object System.Windows.Forms.Panel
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
        $path = New-Object System.Drawing.Drawing2D.GraphicsPath
        $path.AddEllipse(2, 2, $form.ClientSize.Width - 4, $form.ClientSize.Height - 4)
        $form.Region = New-Object System.Drawing.Region($path)
        $path.Dispose()
        return
    }
    $s = [Math]::Min($form.ClientSize.Width, $form.ClientSize.Height)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddPolygon([System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new(48 * $s / 320, 2 * $s / 320),
        [System.Drawing.PointF]::new(272 * $s / 320, 2 * $s / 320),
        [System.Drawing.PointF]::new(318 * $s / 320, 48 * $s / 320),
        [System.Drawing.PointF]::new(318 * $s / 320, 272 * $s / 320),
        [System.Drawing.PointF]::new(272 * $s / 320, 318 * $s / 320),
        [System.Drawing.PointF]::new(48 * $s / 320, 318 * $s / 320),
        [System.Drawing.PointF]::new(2 * $s / 320, 272 * $s / 320),
        [System.Drawing.PointF]::new(2 * $s / 320, 48 * $s / 320)))
    $form.Region = New-Object System.Drawing.Region($path)
    $path.Dispose()
}

function Apply-WindowSize {
    if ($script:GaugeState.Dock -and -not $script:GaugeState.Expanded) { return }
    $old = $form.ClientSize
    $size = Get-SizePixels
    $form.ClientSize = New-Object System.Drawing.Size($size, $size)
    if ($old.Width -gt 0) {
        $form.Location = New-Object System.Drawing.Point(($form.Location.X - ($size - $old.Width) / 2), ($form.Location.Y - ($size - $old.Height) / 2))
    }
    Update-WindowRegion
    $canvas.Invalidate()
}

function Collapse-ToEdge {
    param([string]$Edge)
    $work = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $script:GaugeState.Dock = $Edge
    $script:GaugeState.Expanded = $false
    $form.ClientSize = New-Object System.Drawing.Size(70, 70)
    $x = if ($Edge -eq 'left') { $work.Left + 2 } else { $work.Right - 72 }
    $y = [Math]::Min([Math]::Max($form.Location.Y, $work.Top + 2), $work.Bottom - 72)
    $form.Location = New-Object System.Drawing.Point($x, $y)
    Update-WindowRegion; Save-GaugeSettings; $canvas.Invalidate()
}

function Expand-FromEdge {
    if (-not $script:GaugeState.Dock -or $script:GaugeState.Expanded) { return }
    $edge = $script:GaugeState.Dock
    $work = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $script:GaugeState.Expanded = $true
    $size = Get-SizePixels
    $x = if ($edge -eq 'left') { $work.Left + 2 } else { $work.Right - $size - 2 }
    $form.ClientSize = New-Object System.Drawing.Size($size, $size)
    $form.Location = New-Object System.Drawing.Point($x, [Math]::Min([Math]::Max($form.Location.Y, $work.Top + 2), $work.Bottom - $size - 2))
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
    $item = New-Object System.Windows.Forms.ToolStripMenuItem($Title)
    $item.Tag = $Tag
    $item.Add_Click($Action)
    [void]$Menu.DropDownItems.Add($item)
    return $item
}

$context = New-Object System.Windows.Forms.ContextMenuStrip
$sourceItem = New-Object System.Windows.Forms.ToolStripMenuItem('用量来源：Codex')
$sourceItem.Enabled = $false
[void]$context.Items.Add($sourceItem)
[void]$context.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$sizeMenu = New-Object System.Windows.Forms.ToolStripMenuItem('仪表大小')
[void]$context.Items.Add($sizeMenu)
foreach ($sizeName in @('small', 'medium', 'large')) {
    $sizeLabel = @{ small = '小'; medium = '中'; large = '大' }[$sizeName]
    Add-MenuItem $sizeMenu $sizeLabel $sizeName { param($sender, $event); $script:GaugeState.Size = [string]$sender.Tag; Save-GaugeSettings; Apply-WindowSize } | Out-Null
}
$skinMenu = New-Object System.Windows.Forms.ToolStripMenuItem('皮肤')
[void]$context.Items.Add($skinMenu)
foreach ($skinName in @('mecha', 'eva', 'bujin', 'huolin', 'sakura', 'lavender', 'mint')) {
    $skinLabels = @{ mecha = '白色机甲'; eva = 'EVA 紫绿'; bujin = '漆黑武士'; huolin = '火麟飞 赤金'; sakura = '樱花粉'; lavender = '薰衣草紫'; mint = '薄荷青' }
    Add-MenuItem $skinMenu $skinLabels[$skinName] $skinName { param($sender, $event); $script:GaugeState.Skin = [string]$sender.Tag; Save-GaugeSettings; $canvas.Invalidate() } | Out-Null
}
$refreshItem = New-Object System.Windows.Forms.ToolStripMenuItem('立即刷新')
$refreshItem.Add_Click({ Refresh-Gauge })
[void]$context.Items.Add($refreshItem)
$openItem = New-Object System.Windows.Forms.ToolStripMenuItem('打开 Codex 数据目录')
$openItem.Add_Click({ if (Test-Path -LiteralPath $SessionsPath) { Start-Process explorer.exe -ArgumentList @($SessionsPath) } })
[void]$context.Items.Add($openItem)
[void]$context.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$exitItem = New-Object System.Windows.Forms.ToolStripMenuItem('退出')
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
        $form.Location = New-Object System.Drawing.Point(($cursor.X - $drag.OffsetX), ($cursor.Y - $drag.OffsetY))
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

$hoverTimer = New-Object System.Windows.Forms.Timer
$hoverTimer.Interval = 250
$hoverTimer.Add_Tick({
    if ($script:GaugeState.Dock -and $script:GaugeState.Expanded -and -not $drag.Active) {
        if (-not $form.Bounds.Contains([System.Windows.Forms.Cursor]::Position)) { Collapse-ToEdge $script:GaugeState.Dock }
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = [Math]::Max(1, $RefreshSeconds) * 1000
$timer.Add_Tick({ Refresh-Gauge })
$form.Add_FormClosed({ $timer.Stop(); $hoverTimer.Stop(); Save-GaugeSettings })

$initialSize = Get-SizePixels
$form.ClientSize = New-Object System.Drawing.Size($initialSize, $initialSize)
$workArea = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
if ($script:GaugeState.X -is [int] -and $script:GaugeState.Y -is [int]) {
    $form.Location = New-Object System.Drawing.Point($script:GaugeState.X, $script:GaugeState.Y)
} else {
    $form.Location = New-Object System.Drawing.Point(($workArea.Right - $initialSize - 28), ($workArea.Top + 28))
}
if ($script:GaugeState.Dock -notin @('left', 'right')) { $script:GaugeState.Dock = '' }
if ($script:GaugeState.Dock) { Collapse-ToEdge $script:GaugeState.Dock } else { Update-WindowRegion }

$canvas.Add_Paint({ param($sender, $event); Draw-Gauge $event.Graphics $sender.ClientSize.Width $sender.ClientSize.Height })
Refresh-Gauge
$timer.Start(); $hoverTimer.Start()
[System.Windows.Forms.Application]::Run($form)
