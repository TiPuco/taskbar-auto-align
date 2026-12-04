# Taskbar Auto-Align

Automatically centers the Windows 11 taskbar when an external monitor is connected, and moves it back to the left when the laptop's built-in screen is the only display. Optionally, it also shows all system tray icons, either always or only while you're docked.

Docked at a desk, a centered taskbar sits naturally in the middle of a large monitor, and there's room for every tray icon. On the laptop alone, left-aligned icons are quicker to reach and a tidy tray saves space. Windows only offers one fixed setting for each, so this tool switches them for you.

## Features

- **Works with any external monitor.** It detects how each screen is connected (HDMI, DisplayPort, USB-C, dock), not its brand or model.
- **Event-driven.** It reacts to Windows display-change events instead of constantly polling, so the CPU and battery cost is negligible.
- **Respects manual changes.** It only switches alignment when your display setup changes. If you set the alignment yourself, it stays that way until the next dock, undock or restart.
- **Tray icons, your way (optional).** Windows 11 dropped the "always show all icons" option and hides every new tray icon behind the `^` arrow. Choose:
  - **Show all while docked:** every icon is visible on the big screen; on undock, the icons the tool unhid are hidden again.
  - **Always show all:** every icon stays visible.
  - **Don't manage** (default): tray icons are left alone.

  Icons you showed yourself are never hidden, and an exclusion list keeps chosen programs untouched.
- **Its own tray icon.** A small screen icon that shows the current alignment. Right-click it to change settings.
- **Single instance, clean uninstall.** A second copy exits immediately, and one command removes everything and restores your tray icons.

## Requirements

- Windows 11
- Windows PowerShell 5.1 (built into Windows)
- Works on both x64 and ARM64. Tested on an ARM64 Surface with a Dell monitor over USB-C (DisplayPort).

## Installation

1. Download `TaskbarAutoAlign.ps1` and `Install.ps1` into a permanent folder, for example `C:\Tools\TaskbarAutoAlign`. The scheduled task points at this folder, so don't move the files afterwards.
2. Unblock the downloaded files:
   ```powershell
   cd C:\Tools\TaskbarAutoAlign
   Get-ChildItem *.ps1 | Unblock-File
   ```
3. Install, choosing a tray mode (`Off`, `Docked` or `Always`; you can change it later from the tray menu):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Install.ps1 -TrayMode Docked
   ```
   To keep some programs' icons out of it, list them by their `.exe` name without the extension (wildcards allowed):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Install.ps1 -TrayMode Docked -TrayExclude OneDrive,ms-teams
   ```
   If you get an access-denied error, run the same command from an elevated (Run as administrator) PowerShell window.

The tool starts immediately and then at every sign-in. Running `Install.ps1` again with new options replaces the running copy.

## The tray menu

Right-click the tool's icon in the system tray:

| Item | What it does |
|---|---|
| *Status line* | Shows whether you're docked and how the taskbar is aligned |
| **Auto-align taskbar** | Turn automatic alignment on or off |
| **Tray icons ›** | Show all while docked · Always show all · Don't manage |
| **Reload settings and re-apply** | Re-read `settings.json` and apply everything now |
| **Edit settings file...** | Open `settings.json` in Notepad (e.g. to edit the exclusion list) |
| **Write log** | Turn logging on or off |
| **Open log folder** | Open `%LOCALAPPDATA%\TaskbarAutoAlign` |
| **Project page** | Open this repository |
| **Exit until next sign-in** | Stop the tool and hide again the tray icons it had unhidden |

Menu changes are saved and survive a restart.

## Uninstallation

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1 -Uninstall
```

This stops and removes the scheduled task, hides again any tray icons the tool had unhidden, and deletes its settings folder. The taskbar keeps its current alignment, and you can change it by hand in **Settings → Personalization → Taskbar → Taskbar behaviors**.

## How it works

1. **Detection.** The script reads `WmiMonitorConnectionParams` (namespace `root\wmi`), which lists every monitor, whether it is active, and how it is connected. A built-in panel reports as internal (`2147483648`) or embedded DisplayPort (`11`). Any other active connection counts as an external monitor.
2. **Trigger.** It subscribes to `Microsoft.Win32.SystemEvents.DisplaySettingsChanged`. After an event it waits 1.5 seconds for the cable or dock handshake to settle, then re-checks. A fallback re-check runs every 30 seconds in case an event is missed.
3. **Alignment.** When the external-monitor state changes, it sets `TaskbarAl` under `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced` (`0` = left, `1` = center) and notifies the shell so the taskbar updates immediately.
4. **Tray icons.** Windows 11 keeps one registry key per tray icon under `HKCU\Control Panel\NotifyIconSettings`. Its `IsPromoted` value is what Windows sets to `1` when you drag an icon out of the hidden area. When all icons should be shown, the script sets any hidden one to `1` and records it in `promoted.json`. When they shouldn't, it sets only the recorded ones back to `0`. New and updated programs get a fresh hidden key, so this check runs on every cycle.
5. **Tray app.** The script runs a Windows Forms message loop for its own tray icon and menu. `Install.ps1` registers a per-user scheduled task that starts it at sign-in through `conhost.exe --headless`, so no console window appears.

## Options

These can be passed to `Install.ps1` (saved for future sign-ins) or to the script directly.

| Parameter | Default | Description |
|---|---|---|
| `-TrayMode` | `Off` | `Off`, `Docked` (show all while docked) or `Always` |
| `-TrayExclude` | none | Programs whose tray icons are left alone, e.g. `OneDrive,ms-teams` |
| `-NoTrayIcon` | off | Run without the tool's own tray icon |
| `-Log` | off | Write a log to `%LOCALAPPDATA%\TaskbarAutoAlign\TaskbarAutoAlign.log` |
| `-SafetyPollSeconds` | `30` | Script only: interval for the fallback re-check, and how quickly new tray icons are handled |

Settings live in `%LOCALAPPDATA%\TaskbarAutoAlign\settings.json`.

## Troubleshooting

**The taskbar never changes, or stays centered when undocked.**

Check what your display driver reports:

```powershell
Get-CimInstance -Namespace root\wmi WmiMonitorConnectionParams |
    Select-Object InstanceName, Active, VideoOutputTechnology
```

Your built-in screen should show `2147483648` or `11`. If it shows another value, add that value to the `$InternalTech` list near the top of `TaskbarAutoAlign.ps1`, then sign out and back in.

**How do I find a program's name for `-TrayExclude`?**

List the programs Windows knows tray icons for, and whether each is shown:

```powershell
Get-ChildItem 'HKCU:\Control Panel\NotifyIconSettings' | ForEach-Object {
    $p = Get-ItemProperty $_.PSPath
    [pscustomobject]@{ Program = ($p.ExecutablePath -split '\\')[-1]; Shown = $p.IsPromoted }
}
```

Use the name in the `Program` column, without `.exe`.

**An icon I hide keeps coming back while docked.**

That's the "show all" mode doing its job. Add the program to the exclusion list with **Edit settings file...**, then **Reload settings and re-apply**.

**How do I check it's running only once?**

```powershell
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object CommandLine -like '*TaskbarAutoAlign*' |
    Select-Object ProcessId, CommandLine
```

This should return exactly one line.

## About execution policy

The scheduled task runs the script with `-ExecutionPolicy Bypass`. This applies only to that single process and does not change your system's execution policy. As with any script from the internet, read it before you run it. It is short, and it is commented throughout.

## Changelog

- **1.1.0:** optional tray icon management (`Off`, `Docked`, `Always`) with an exclusion list, remembering and re-hiding the icons it unhid; its own tray icon and right-click menu; settings saved in `settings.json`; `Install.ps1` replaces a running copy and restores tray icons on uninstall.
- **1.0.0:** initial release.

## License

[MIT](LICENSE) © Osvaldo de Sousa

## Author

Osvaldo de Sousa · [osousa.com](https://www.osousa.com)
