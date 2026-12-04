<#
.SYNOPSIS
    Centers the Windows 11 taskbar when an external monitor is active and
    left-aligns it when the built-in screen is the only display. Optionally
    shows all system tray icons, either always or only while docked.

.DESCRIPTION
    Runs as a small tray app. It listens for Windows display-change events and
    checks whether any active monitor is connected through an external output
    (HDMI, DisplayPort, USB-C, dock...). If so, the taskbar is centered;
    otherwise it is left-aligned. A manual alignment change is respected until
    the next dock/undock.

    Tray icon modes:
      Off     - leave tray icons alone (default)
      Docked  - show all tray icons while an external monitor is connected,
                and re-hide the ones it unhid when you undock
      Always  - always show all tray icons

    The script only ever re-hides icons that it unhid itself. The list is kept
    in %LOCALAPPDATA%\TaskbarAutoAlign\promoted.json so it survives a reboot.

    Settings are kept in %LOCALAPPDATA%\TaskbarAutoAlign\settings.json and can
    be changed from the tray icon's right-click menu. Parameters given on the
    command line override them and are saved.

.PARAMETER TrayMode
    Off, Docked or Always.

.PARAMETER TrayExclude
    Programs whose tray icons are left alone, by executable name without .exe
    (e.g. OneDrive, ms-teams). Wildcards allowed. A list or a comma-separated string.

.PARAMETER NoTrayIcon
    Run without the script's own tray icon.

.PARAMETER SafetyPollSeconds
    Fallback re-check interval, and how quickly new tray icons are handled. Default 30.

.PARAMETER Log
    Writes a log to %LOCALAPPDATA%\TaskbarAutoAlign\TaskbarAutoAlign.log

.NOTES
    Version: 1.1.0
    Author:  Osvaldo de Sousa - https://www.osousa.com
    License: MIT
    Requires Windows 11 and Windows PowerShell 5.1.
#>

[CmdletBinding()]
param(
    [ValidateSet('Off', 'Docked', 'Always')]
    [string]$TrayMode,
    [string[]]$TrayExclude,
    [switch]$NoTrayIcon,
    [int]$SafetyPollSeconds = 30,
    [switch]$Log
)

$Version      = '1.1.0'
$ProjectUrl   = 'https://github.com/TiPuco/taskbar-auto-align'
$AlignPath    = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$TrayPath     = 'HKCU:\Control Panel\NotifyIconSettings'
$ThemePath    = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$AppDir       = Join-Path $env:LOCALAPPDATA 'TaskbarAutoAlign'
$SettingsFile = Join-Path $AppDir 'settings.json'
$StateFile    = Join-Path $AppDir 'promoted.json'
$LogFile      = Join-Path $AppDir 'TaskbarAutoAlign.log'

# --- Single instance: exit if another copy is already running in this session
$Mutex = New-Object System.Threading.Mutex($false, 'Local\TaskbarAutoAlign')
if (-not $Mutex.WaitOne(0)) { exit }

if (-not (Test-Path $AppDir)) { New-Item -ItemType Directory -Path $AppDir -Force | Out-Null }

# ================================================================= Settings

function ConvertTo-NameList {
    param($Value)
    @(@($Value) | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Read-Settings {
    $s = [ordered]@{ AutoAlign = $true; TrayMode = 'Off'; TrayExclude = @(); ShowTrayIcon = $true; Log = $false }
    if (Test-Path $SettingsFile) {
        try {
            $saved = Get-Content $SettingsFile -Raw | ConvertFrom-Json
            foreach ($k in @($s.Keys)) {
                if ($null -ne $saved.$k) { $s[$k] = $saved.$k }
            }
        } catch { }
    }
    $s.TrayExclude = ConvertTo-NameList $s.TrayExclude
    if ($s.TrayMode -notin 'Off', 'Docked', 'Always') { $s.TrayMode = 'Off' }
    return $s
}

function Save-Settings {
    [pscustomobject]$script:Settings | ConvertTo-Json | Set-Content -Path $SettingsFile -Encoding UTF8
}

$script:Settings = Read-Settings
if ($PSBoundParameters.ContainsKey('TrayMode'))    { $Settings.TrayMode = $TrayMode }
if ($PSBoundParameters.ContainsKey('TrayExclude')) { $Settings.TrayExclude = ConvertTo-NameList $TrayExclude }
if ($NoTrayIcon) { $Settings.ShowTrayIcon = $false }
if ($Log)        { $Settings.Log = $true }
Save-Settings

function Write-Log {
    param([string]$Message)
    if (-not $script:Settings.Log) { return }
    Add-Content -Path $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message)
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ShellNotify {
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessageTimeout(
        IntPtr hWnd, uint Msg, IntPtr wParam, string lParam,
        uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool DestroyIcon(IntPtr hIcon);
}
'@

# ================================================================= Alignment

# DISPLAYCONFIG_VIDEO_OUTPUT_TECHNOLOGY values that mean "built-in panel":
# INTERNAL (0x80000000), DISPLAYPORT_EMBEDDED (11), UDI_EMBEDDED (13)
$InternalTech = [uint32[]](2147483648, 11, 13)

function Test-ExternalDisplayActive {
    $monitors = Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorConnectionParams -ErrorAction SilentlyContinue
    foreach ($m in $monitors) {
        if ($m.Active -and ([uint32]$m.VideoOutputTechnology -notin $InternalTech)) { return $true }
    }
    return $false
}

function Get-TaskbarAlignment {
    (Get-ItemProperty -Path $AlignPath -Name TaskbarAl -ErrorAction SilentlyContinue).TaskbarAl
}

function Set-TaskbarAlignment {
    param([int]$Value)   # 0 = Left, 1 = Center
    if ((Get-TaskbarAlignment) -eq $Value) { return }
    Set-ItemProperty -Path $AlignPath -Name TaskbarAl -Value $Value -Type DWord -Force
    $result = [IntPtr]::Zero
    [void][ShellNotify]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [IntPtr]::Zero, 'TraySettings', 2, 250, [ref]$result)
    (New-Object -ComObject Shell.Application).RefreshMenu()
    Write-Log "TaskbarAl set to $Value"
}

$script:External  = $false
$script:LastState = $null

function Update-Alignment {
    $script:External = Test-ExternalDisplayActive
    if (-not $script:Settings.AutoAlign) { $script:LastState = $null; return }
    if ($script:External -ne $script:LastState) {
        $script:LastState = $script:External
        Write-Log "External display active: $($script:External)"
        Set-TaskbarAlignment -Value $(if ($script:External) { 1 } else { 0 })
    }
}

# ================================================================= Tray icons

# Windows 11 keeps one key per tray icon under NotifyIconSettings. IsPromoted = 1
# is what Windows sets when you drag an icon out of the hidden area.
$script:Promoted = New-Object 'System.Collections.Generic.HashSet[string]'
if (Test-Path $StateFile) {
    try {
        foreach ($k in @(Get-Content $StateFile -Raw | ConvertFrom-Json)) {
            if ($k) { [void]$script:Promoted.Add([string]$k) }
        }
    } catch { }
}

function Save-Promoted {
    ConvertTo-Json -InputObject @($script:Promoted) | Set-Content -Path $StateFile -Encoding UTF8
}

function Get-TrayProgramName {
    param($Props)
    (([string]$Props.ExecutablePath -split '\\')[-1]) -replace '\.exe$', ''
}

function Test-OwnIcon {
    param([string]$Name)
    $Name -in 'powershell', 'pwsh'
}

function Show-AllTrayIcons {
    if (-not (Test-Path $TrayPath)) { return }
    $changed = $false
    foreach ($key in Get-ChildItem -Path $TrayPath -ErrorAction SilentlyContinue) {
        $props = Get-ItemProperty -Path $key.PSPath -ErrorAction SilentlyContinue
        if (-not $props -or $props.IsPromoted -eq 1) { continue }
        $name = Get-TrayProgramName $props
        if (Test-OwnIcon $name) { continue }
        $skip = $false
        foreach ($pattern in $script:Settings.TrayExclude) { if ($name -like $pattern) { $skip = $true; break } }
        if ($skip) { continue }

        Set-ItemProperty -Path $key.PSPath -Name IsPromoted -Value 1 -Type DWord -Force
        [void]$script:Promoted.Add($key.PSChildName)
        $changed = $true
        Write-Log "Tray icon shown: $name"
    }
    if ($changed) { Save-Promoted }
}

function Restore-HiddenTrayIcons {
    if ($script:Promoted.Count -eq 0) { return }
    foreach ($id in @($script:Promoted)) {
        $path = Join-Path $TrayPath $id
        if (Test-Path $path) {
            Set-ItemProperty -Path $path -Name IsPromoted -Value 0 -Type DWord -Force
            Write-Log "Tray icon hidden again: $(Get-TrayProgramName (Get-ItemProperty $path))"
        }
    }
    $script:Promoted.Clear()
    Save-Promoted
}

# Our own icon is new to Windows, so it would start hidden: always show it
function Show-OwnTrayIcon {
    if (-not $script:Settings.ShowTrayIcon -or -not (Test-Path $TrayPath)) { return }
    foreach ($key in Get-ChildItem -Path $TrayPath -ErrorAction SilentlyContinue) {
        $props = Get-ItemProperty -Path $key.PSPath -ErrorAction SilentlyContinue
        if ($props -and $props.IsPromoted -ne 1 -and (Test-OwnIcon (Get-TrayProgramName $props))) {
            Set-ItemProperty -Path $key.PSPath -Name IsPromoted -Value 1 -Type DWord -Force
        }
    }
}

function Update-TrayIcons {
    $showAll = ($script:Settings.TrayMode -eq 'Always') -or
               ($script:Settings.TrayMode -eq 'Docked' -and $script:External)
    if ($showAll) { Show-AllTrayIcons } else { Restore-HiddenTrayIcons }
    Show-OwnTrayIcon
}

# ================================================================= Own tray icon

$script:IconKey = ''
$script:Notify  = $null

function New-StateIcon {
    param([bool]$Centered, [bool]$LightTaskbar)
    $fg     = if ($LightTaskbar) { [System.Drawing.Color]::FromArgb(40, 40, 40) } else { [System.Drawing.Color]::FromArgb(235, 235, 235) }
    $accent = [System.Drawing.Color]::FromArgb(232, 160, 32)
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $pen = New-Object System.Drawing.Pen $fg, 2.5
    $g.DrawRectangle($pen, 2, 5, 27, 22)        # screen
    $g.DrawLine($pen, 2, 20, 29, 20)            # taskbar
    $brush = New-Object System.Drawing.SolidBrush $accent
    $x0 = if ($Centered) { 9 } else { 5 }
    for ($i = 0; $i -lt 3; $i++) { $g.FillRectangle($brush, $x0 + $i * 5, 22, 4, 4) }
    $g.Dispose(); $pen.Dispose(); $brush.Dispose()
    $h = $bmp.GetHicon()
    $icon = ([System.Drawing.Icon]::FromHandle($h)).Clone()
    [void][ShellNotify]::DestroyIcon($h)
    $bmp.Dispose()
    return $icon
}

function Update-TrayUI {
    if (-not $script:Notify) { return }
    $centered = (Get-TaskbarAlignment) -ne 0
    $light    = (Get-ItemProperty -Path $ThemePath -Name SystemUsesLightTheme -ErrorAction SilentlyContinue).SystemUsesLightTheme -eq 1
    $key = "$centered|$light"
    if ($key -ne $script:IconKey) {
        $old = $script:Notify.Icon
        $script:Notify.Icon = New-StateIcon -Centered $centered -LightTaskbar $light
        if ($old) { $old.Dispose() }
        $script:IconKey = $key
    }
    $where = if ($script:External) { 'Docked' } else { 'Laptop screen only' }
    $align = if ($centered) { 'centered' } else { 'left' }
    $script:MiStatus.Text   = "$where, taskbar $align"
    $script:Notify.Text     = "Taskbar Auto-Align: $where"     # tooltip, under 64 characters
    $script:MiAlign.Checked = [bool]$script:Settings.AutoAlign
    $script:MiLog.Checked   = [bool]$script:Settings.Log
    foreach ($item in $script:MiTray.DropDownItems) { $item.Checked = ($item.Tag -eq $script:Settings.TrayMode) }
}

# ================================================================= Cycle

function Invoke-Cycle {
    try { Update-Alignment } catch { Write-Log "Alignment error: $($_.Exception.Message)" }
    try { Update-TrayIcons } catch { Write-Log "Tray error: $($_.Exception.Message)" }
    try { Update-TrayUI }    catch { Write-Log "UI error: $($_.Exception.Message)" }
}

function Stop-App {
    try { Restore-HiddenTrayIcons } catch { }
    $script:Timer.Stop()
    Unregister-Event -SourceIdentifier 'TaskbarAutoAlign.DisplayChanged' -ErrorAction SilentlyContinue
    if ($script:Notify) { $script:Notify.Visible = $false; $script:Notify.Dispose() }
    Write-Log 'Exited from tray menu'
    [System.Windows.Forms.Application]::Exit()
}

# ================================================================= Menu

[System.Windows.Forms.Application]::EnableVisualStyles()
$menu = New-Object System.Windows.Forms.ContextMenuStrip

$miTitle = New-Object System.Windows.Forms.ToolStripMenuItem "Taskbar Auto-Align $Version"
$miTitle.Enabled = $false
$script:MiStatus = New-Object System.Windows.Forms.ToolStripMenuItem 'Starting...'
$script:MiStatus.Enabled = $false

$script:MiAlign = New-Object System.Windows.Forms.ToolStripMenuItem 'Auto-align taskbar'
$script:MiAlign.add_Click({
    $script:Settings.AutoAlign = -not $script:Settings.AutoAlign
    $script:LastState = $null
    Save-Settings; Invoke-Cycle
})

$script:MiTray = New-Object System.Windows.Forms.ToolStripMenuItem 'Tray icons'
foreach ($mode in @(@('Docked', 'Show all while docked'), @('Always', 'Always show all'), @('Off', "Don't manage"))) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem $mode[1]
    $item.Tag = $mode[0]
    $item.add_Click({
        $script:Settings.TrayMode = $this.Tag
        Save-Settings; Invoke-Cycle
    })
    [void]$script:MiTray.DropDownItems.Add($item)
}

$miReload = New-Object System.Windows.Forms.ToolStripMenuItem 'Reload settings and re-apply'
$miReload.add_Click({
    $script:Settings = Read-Settings
    $script:LastState = $null
    Invoke-Cycle
})

$miEdit = New-Object System.Windows.Forms.ToolStripMenuItem 'Edit settings file...'
$miEdit.add_Click({ Start-Process notepad.exe -ArgumentList "`"$SettingsFile`"" })

$script:MiLog = New-Object System.Windows.Forms.ToolStripMenuItem 'Write log'
$script:MiLog.add_Click({
    $script:Settings.Log = -not $script:Settings.Log
    Save-Settings; Update-TrayUI
})

$miFolder = New-Object System.Windows.Forms.ToolStripMenuItem 'Open log folder'
$miFolder.add_Click({ Start-Process explorer.exe -ArgumentList "`"$AppDir`"" })

$miProject = New-Object System.Windows.Forms.ToolStripMenuItem 'Project page'
$miProject.add_Click({ Start-Process $ProjectUrl })

$miExit = New-Object System.Windows.Forms.ToolStripMenuItem 'Exit until next sign-in'
$miExit.add_Click({ Stop-App })

foreach ($i in @($miTitle, $script:MiStatus, '-', $script:MiAlign, $script:MiTray, '-',
                 $miReload, $miEdit, $script:MiLog, $miFolder, '-', $miProject, $miExit)) {
    if ($i -is [string]) { [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) }
    else { [void]$menu.Items.Add($i) }
}

if ($script:Settings.ShowTrayIcon) {
    $script:Notify = New-Object System.Windows.Forms.NotifyIcon
    $script:Notify.ContextMenuStrip = $menu
    $script:Notify.Visible = $true
}

# ================================================================= Main loop

# Display changes (dock/undock, lid close, resolution change) are queued as
# events; a 1-second UI timer picks them up, waits 1.5 s for the handshake to
# settle, and also runs the fallback re-check every SafetyPollSeconds.
Register-ObjectEvent -InputObject ([Microsoft.Win32.SystemEvents]) `
    -EventName DisplaySettingsChanged -SourceIdentifier 'TaskbarAutoAlign.DisplayChanged' | Out-Null

$script:NextCycle      = [DateTime]::Now.AddSeconds($SafetyPollSeconds)
$script:PendingDisplay = $null

$script:Timer = New-Object System.Windows.Forms.Timer
$script:Timer.Interval = 1000
$script:Timer.add_Tick({
    try {
        $evts = Get-Event -SourceIdentifier 'TaskbarAutoAlign.DisplayChanged' -ErrorAction SilentlyContinue
        if ($evts) {
            $evts | Remove-Event
            $script:PendingDisplay = [DateTime]::Now.AddMilliseconds(1500)
        }
        $now = [DateTime]::Now
        if (($script:PendingDisplay -and $now -ge $script:PendingDisplay) -or $now -ge $script:NextCycle) {
            $script:PendingDisplay = $null
            $script:NextCycle = $now.AddSeconds($SafetyPollSeconds)
            Invoke-Cycle
        }
    } catch { Write-Log "Timer error: $($_.Exception.Message)" }
})

Write-Log ("Started {0} (AutoAlign: {1}; TrayMode: {2}; TrayExclude: {3})" -f $Version,
    $Settings.AutoAlign, $Settings.TrayMode, ($Settings.TrayExclude -join ', '))
Invoke-Cycle
$script:Timer.Start()
[System.Windows.Forms.Application]::Run()
