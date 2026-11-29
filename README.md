# PotatoGuard

**A bodyguard for slow Windows PCs. Version 1.1.0 — high-aggression mode.**

It acts *before* the PC runs out of memory or processor time, so the program in front of you stays smooth. Pure PowerShell, nothing to compile, no background service of its own.

Works on Windows 10 and 11 (Home or Pro) with the PowerShell that ships with Windows.

## What it does

**Live guardian** (runs as you, never needs administrator rights)

- **Acts in seconds, not minutes.** Reacts at 88% processor, 90% commit or 600 MB free, with an emergency path below 350 MB free that trims hard every 4 seconds.
- **One scan per tick.** Every check shares a single process list, and the guardian runs itself at BelowNormal priority with a small working set, so the guard never becomes the lag.
- **Releases memory** held by background programs before it runs out, biggest first, never touching the program you are using or any part of it.
- **Learns which programs take their memory straight back** and leaves them alone for 10 minutes, with a 20-second cooldown per program so trimming itself never causes hard-fault stutter.
- **Lowers the priority of background processor hogs** and puts them in Windows efficiency mode (EcoQoS, low-power cores). Both are undone when the load passes.
- **Raises the program in front** above the others and keeps it out of efficiency mode.
- **Throttles a background program** that keeps a core busy for four minutes.
- **Rescues a frozen window** with priority, normal scheduling and memory within 8 seconds, and tells you if it has not recovered after 30 seconds.
- **Detects a system stall** by noticing the guardian woke up late, then trims immediately.
- Keeps start-up entries you blocked from adding themselves back, and tells you when a new one appears.
- Does a thorough memory release after eight idle minutes.
- Switches Bluetooth off after 30 minutes with nothing connected.
- Warns when memory or the system drive is nearly full.

It never ends a program you are using.

**Admin part** (optional, runs as SYSTEM at start-up and every 3 hours)

- Stops and disables Microsoft services most people never use: telemetry, error reporting, diagnostic policy hosts, Xbox, Insider, retail demo, maps, wallet, mixed reality, device setup, sensors, imaging, the search indexer and SysMain. The full list is at the top of `guardian-admin.ps1`.
- Disables the telemetry and error-reporting scheduled tasks that eat the processor.
- Turns Widgets off and telemetry off.
- Sets `Win32PrioritySeparation` to the classic "Programs" value so the window in front keeps its time slices when a background job is busy.
- Pauses Windows Update until 2051 and re-applies the pause if Windows lifts it.
- Refreshes Microsoft Defender definitions once a day, so the antivirus stays current while updates are paused.

It never touches networking, Wi-Fi, hotspot, Defender, audio or certificate services, and it does not disable the update services themselves, so the Microsoft Store keeps working.

> **Pausing Windows Update means no security patches arrive.** If you want updates, install with `-NoUpdatePause`.

## Install

Download the release zip, unpack it, and run in a normal PowerShell window inside the folder:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

| Option | Effect |
| --- | --- |
| `-NoUpdatePause` | leave Windows Update alone |
| `-NoAdminPart` | only the live guardian, no service changes |

## See what it changed

```powershell
& "$env:ProgramFiles\PCGuardian\guardian-admin.ps1" -List
```

Each service, task and setting is shown with its state now and what it was before.

## Make it yours

- **Keep a service running:** put its name on its own line in `%ProgramFiles%\PCGuardian\keep-services.txt`, then set it back to Manual or Automatic in Services.
- **Block a start-up program:** put its name (wildcards allowed) on its own line in `%ProgramData%\PCGuardian\blocked-autostart.txt`.
- **Logs:** `%ProgramData%\PCGuardian\guardian.log` and `%ProgramFiles%\PCGuardian\admin.log`.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File uninstall.ps1
```

Every service, task and setting goes back to what it was before, from the record PotatoGuard kept when it first ran.

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License

MIT
