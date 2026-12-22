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
        })
    }

    return @($windows | Sort-Object Minutes -Unique)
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
        try {
            $tail = @(Get-Content -LiteralPath $file.FullName -Tail 2000 -ErrorAction Stop)
        }
        catch {
            continue
        }

        for ($index = $tail.Count - 1; $index -ge 0; $index--) {
            $event = ConvertFrom-JsonLine ([string]$tail[$index])
            if ($null -eq $event -or $event.type -ne 'event_msg') {
                continue
            }

            $kind = [string]$event.payload.type
            if ($kind -notin @('token_count', 'codex.rate_limits')) {
                continue
            }

            $rateLimits = $event.payload.rate_limits
            if ($null -eq $rateLimits) {
                continue
            }

            $windows = @(Get-RateLimitWindows $rateLimits)
            if ($windows.Count -eq 0) {
                continue
            }

            $at = Get-EventTime ([string]$event.timestamp)
            if ($null -eq $at) {
                continue
            }

            $reading = [pscustomobject]@{
                Provider = $provider
                At = $at
                Windows = $windows
            }
            if (-not $latestByProvider.ContainsKey($provider) -or
                $at -gt $latestByProvider[$provider].At) {
                $latestByProvider[$provider] = $reading
            }
            break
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

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Codex Gauge'
$form.ClientSize = New-Object System.Drawing.Size(360, 188)
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedToolWindow
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.TopMost = $true
$form.MinimizeBox = $false
$form.MaximizeBox = $false

$title = New-Object System.Windows.Forms.Label
$title.Text = 'CODEX USAGE'
$title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(14, 12)
$form.Controls.Add($title)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.AutoSize = $false
$statusLabel.Width = 330
$statusLabel.Height = 32
$statusLabel.Location = New-Object System.Drawing.Point(14, 38)
$statusLabel.ForeColor = [System.Drawing.Color]::DimGray
$form.Controls.Add($statusLabel)

function New-QuotaRow {
    param([int]$Top)

    $name = New-Object System.Windows.Forms.Label
    $name.AutoSize = $false
    $name.Width = 38
    $name.Location = New-Object System.Drawing.Point(14, $Top + 3)
    $form.Controls.Add($name)

    $bar = New-Object System.Windows.Forms.ProgressBar
    $bar.Width = 190
    $bar.Height = 18
    $bar.Minimum = 0
    $bar.Maximum = 100
    $bar.Location = New-Object System.Drawing.Point(58, $Top)
    $form.Controls.Add($bar)

    $value = New-Object System.Windows.Forms.Label
    $value.AutoSize = $false
    $value.Width = 92
    $value.Location = New-Object System.Drawing.Point(256, $Top + 1)
    $form.Controls.Add($value)

    $reset = New-Object System.Windows.Forms.Label
    $reset.AutoSize = $false
    $reset.Width = 330
    $reset.Location = New-Object System.Drawing.Point(58, $Top + 20)
    $reset.ForeColor = [System.Drawing.Color]::DimGray
    $form.Controls.Add($reset)

    return [pscustomobject]@{
        Name = $name
        Bar = $bar
        Value = $value
        Reset = $reset
    }
}

$primaryRow = New-QuotaRow 78
$secondaryRow = New-QuotaRow 124

function Set-QuotaRow {
    param($Row, $Window)

    if ($null -eq $Window) {
        $Row.Name.Text = '--'
        $Row.Bar.Value = 0
        $Row.Value.Text = '--'
        $Row.Reset.Text = ''
        return
    }

    $Row.Name.Text = Format-WindowName $Window.Minutes
    $Row.Bar.Value = [Math]::Min(100, [Math]::Max(0, [int][Math]::Round($Window.Used)))
    $Row.Value.Text = "{0:N0}% used" -f $Window.Used
    $Row.Reset.Text = Format-Reset $Window.Reset
}

function Refresh-Gauge {
    $result = Get-CodexSnapshot
    if ($null -eq $result.Reading) {
        $statusLabel.Text = $result.Error
        Set-QuotaRow $primaryRow $null
        Set-QuotaRow $secondaryRow $null
        return
    }

    $statusLabel.Text = "sampled $($result.Reading.At.ToLocalTime().ToString('g'))"
    $ordered = @($result.Reading.Windows | Sort-Object Minutes)
    Set-QuotaRow $primaryRow $(if ($ordered.Count -gt 0) { $ordered[0] } else { $null })
    Set-QuotaRow $secondaryRow $(if ($ordered.Count -gt 1) { $ordered[1] } else { $null })
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = [Math]::Max(1, $RefreshSeconds) * 1000
$timer.Add_Tick({ Refresh-Gauge })
$form.Add_FormClosed({ $timer.Stop() })

Refresh-Gauge
$timer.Start()
[System.Windows.Forms.Application]::Run($form)
