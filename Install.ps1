<#
.SYNOPSIS
    Installs or removes TaskbarAutoAlign as a hidden logon task for the current user.

.EXAMPLE
    .\Install.ps1                                   # install (tray icons not managed)
    .\Install.ps1 -TrayMode Docked                  # show all tray icons while docked
    .\Install.ps1 -TrayMode Always -TrayExclude OneDrive,ms-teams
    .\Install.ps1 -NoTrayIcon                       # run without its own tray icon
    .\Install.ps1 -Uninstall                        # stop, restore tray icons and remove

    Options are saved to %LOCALAPPDATA%\TaskbarAutoAlign\settings.json and can
    be changed later from the tray icon's right-click menu.

.NOTES
    Version: 1.1.0
    Author:  Osvaldo de Sousa - https://www.osousa.com
    License: MIT
#>

[CmdletBinding()]
param(
    [switch]$Uninstall,
    [ValidateSet('Off', 'Docked', 'Always')]
    [string]$TrayMode,
    [string[]]$TrayExclude,
    [switch]$NoTrayIcon,
    [switch]$Log
)

$TaskName     = 'TaskbarAutoAlign'
$User         = "$env:USERDOMAIN\$env:USERNAME"
$AppDir       = Join-Path $env:LOCALAPPDATA 'TaskbarAutoAlign'
$SettingsFile = Join-Path $AppDir 'settings.json'
$StateFile    = Join-Path $AppDir 'promoted.json'
$TrayPath     = 'HKCU:\Control Panel\NotifyIconSettings'

function Stop-RunningCopy {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    # Also end any copy started by hand, so new settings take effect now
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*TaskbarAutoAlign.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

if ($Uninstall) {
    Stop-RunningCopy
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

    # Hide again the tray icons the script had unhidden
    if (Test-Path $StateFile) {
        try {
            foreach ($id in @(Get-Content $StateFile -Raw | ConvertFrom-Json)) {
                $path = Join-Path $TrayPath $id
                if ($id -and (Test-Path $path)) { Set-ItemProperty -Path $path -Name IsPromoted -Value 0 -Type DWord -Force }
            }
        } catch { }
    }
    Remove-Item -Path $AppDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host "Removed '$TaskName'. Taskbar alignment is back under manual control,"
    Write-Host "and tray icons the script had unhidden are hidden again."
    return
}

$Script = Join-Path $PSScriptRoot 'TaskbarAutoAlign.ps1'
if (-not (Test-Path $Script)) { throw "TaskbarAutoAlign.ps1 not found next to Install.ps1" }

# Merge the options given here into the saved settings
if (-not (Test-Path $AppDir)) { New-Item -ItemType Directory -Path $AppDir -Force | Out-Null }
$settings = [ordered]@{ AutoAlign = $true; TrayMode = 'Off'; TrayExclude = @(); ShowTrayIcon = $true; Log = $false }
if (Test-Path $SettingsFile) {
    try {
        $saved = Get-Content $SettingsFile -Raw | ConvertFrom-Json
        foreach ($k in @($settings.Keys)) { if ($null -ne $saved.$k) { $settings[$k] = $saved.$k } }
    } catch { }
}
if ($PSBoundParameters.ContainsKey('TrayMode')) { $settings.TrayMode = $TrayMode }
if ($PSBoundParameters.ContainsKey('TrayExclude')) {
    $settings.TrayExclude = @($TrayExclude | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
if ($PSBoundParameters.ContainsKey('NoTrayIcon')) { $settings.ShowTrayIcon = -not $NoTrayIcon }
if ($PSBoundParameters.ContainsKey('Log'))        { $settings.Log = [bool]$Log }
[pscustomobject]$settings | ConvertTo-Json | Set-Content -Path $SettingsFile -Encoding UTF8

Stop-RunningCopy

# conhost --headless runs PowerShell with no console window; -STA is required for the tray icon
$Action    = New-ScheduledTaskAction -Execute 'conhost.exe' `
               -Argument "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File `"$Script`""
$Trigger   = New-ScheduledTaskTrigger -AtLogOn -User $User
$Principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
$TaskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
               -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger `
    -Principal $Principal -Settings $TaskSettings -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName

$modeText = @{ Off = 'not managed'; Docked = 'all shown while docked'; Always = 'always all shown' }[$settings.TrayMode]
Write-Host "Installed '$TaskName'. It starts at every logon and is running now."
Write-Host "Tray icons: $modeText$(if ($settings.TrayExclude.Count) { " (except: $($settings.TrayExclude -join ', '))" })."
if ($settings.ShowTrayIcon) { Write-Host "Right-click its tray icon to change settings." }
