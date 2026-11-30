# PotatoGuard

**A self-healing bodyguard for slow Windows PCs. Version 1.1.1.**

It predicts memory and processor pressure before the PC stalls, and it rescues a PC that has already stalled, so you never have to restart it. Pure PowerShell, nothing to compile, no background service of its own.

Works on Windows 10 and 11 (Home or Pro) with the PowerShell that ships with Windows.

## What it does

**Live guardian** (runs as you, never needs administrator rights)

- **Acts in seconds, not minutes.** Reacts at 88% processor, 90% commit or 600 MB free, with an emergency path below 350 MB free that trims hard every 4 seconds.
- **One scan per tick.** Every check shares a single process list, and the guardian runs itself at BelowNormal priority with a small working set, so the guard never becomes the lag. It steps up only while the PC is in trouble, so it cannot be starved when it is needed.
- **Releases memory** held by background programs before it runs out, biggest first, never touching the program you are using or any part of it.
- **Learns which programs take their memory straight back** and leaves them alone for 10 minutes, with a 20-second cooldown per program so trimming itself never causes hard-fault stutter.
- **Lowers the priority of background processor hogs** and puts them in Windows efficiency mode (EcoQoS, low-power cores). A program that *keeps* saturating after that is dropped to the lowest CPU and disk priority and kept in efficiency mode. All of it is undone when the load passes.
- **Raises the program in front** above the others and keeps it out of efficiency mode.
- **Throttles a background program** that keeps a core busy for four minutes.
- **Sees a freeze coming.** The window in front is asked to answer every tick; slow twice in a row, it gets relief seconds before Windows calls it "not responding".
- **Rescues a frozen window without closing it.** It finds out why the window stopped answering (waiting for another program, busy, waiting for disk or memory, deadlocked) and removes what stands in its way, including its own limits. The reason is in the notice, and a *Restart* item appears in the tray menu for you to click only if you choose to.
- **Protects your memory instead of emptying it.** Under pressure, background programs get a lower memory priority so Windows reuses theirs first; only programs doing nothing are emptied while memory is merely tight.
- **Keeps a core clear** for the program in front when a background program will not calm down, and remembers repeat offenders so they are stepped down earlier next time.
- **Lifts every limit the moment you switch to a program.**
- **Closes leftover helpers** (crash reporters and tray helpers whose program is closed) once they have sat idle for a minute. One that is working or has a window is never closed.
- **Detects a system stall** by noticing the guardian woke up late, then trims immediately.
- **Predicts the freeze:** a least-squares trend of free memory and commit projects when the PC would run out and starts relief 75 seconds before that point.
- **Catches a ballooning program** that grows by 200 MB or 3% of RAM in a minute, before it eats the PC.
- **Heals the desktop:** if `explorer.exe` stops responding for 20 seconds, the shell is restarted, so a frozen taskbar does not mean a reboot.
- **Escalates a rescue ladder** on critical pressure, persistent emergency and stalls: hard release, background calm, shell rescue, and a notice naming the biggest consumers.
- **Watches itself:** it writes a heartbeat, and a separate watchdog task restarts it within minutes if it ever hangs or dies.
- **Keeps a recovery journal** in `%ProgramData%\PCGuardian\recovery.log` (JSON lines), so every stall and rescue can be traced.
- **Sits in the notification area** from logon, under its own hand-drawn mark (`potatoguard.ico`, rebuilt by `tools\make-icon.ps1`), with free memory and commit in its tooltip; right-click for *Rescue now*, the log and the recovery journal.
- **Stays out of the way:** hang detection asks the window directly (`IsHungAppWindow`) instead of blocking, and every trim pass is time-bounded, so the guardian can never freeze the PC it is guarding.
- Keeps start-up entries you blocked from adding themselves back, and tells you when a new one appears.
- Does a thorough memory release after eight idle minutes.
- Switches Bluetooth off after 30 minutes with nothing connected.
- Warns when memory or the system drive is nearly full.

It never ends a program you are using.

**Admin part** (optional, runs as SYSTEM at start-up and every 3 hours)

- Stops and disables Microsoft services most people never use: telemetry, error reporting, diagnostic policy hosts, Xbox, Insider, retail demo, maps, wallet, mixed reality, device setup, sensors, imaging, the search indexer and SysMain. The full list is at the top of `src\guardian-admin.ps1`.
- Disables the telemetry and error-reporting scheduled tasks that eat the processor.
- Turns Widgets off and telemetry off.
- Sets `Win32PrioritySeparation` to the classic "Programs" value so the window in front keeps its time slices when a background job is busy.
- Pauses Windows Update until 2051 and re-applies the pause if Windows lifts it.
- Refreshes Microsoft Defender definitions once a day, so the antivirus stays current while updates are paused.

It never touches networking, Wi-Fi, hotspot, Defender, audio or certificate services, and it does not disable the update services themselves, so the Microsoft Store keeps working.

> **Pausing Windows Update means no security patches arrive.** If you want updates, install with `-NoUpdatePause`.

## Install

Download **PotatoGuard-Setup.exe** from the release and run it. One small window
(about 400 KB, its own icon, nothing to unzip) asks once, shows live progress,
and finishes. Windows asks for administrator approval once, for the optional
service changes.

- **Silent install:** `PotatoGuard-Setup.exe /S`
- **Check what it would install:** `PotatoGuard-Setup.exe /verify` unpacks the
  payload to `%TEMP%\PotatoGuard-setup` and installs nothing.
- The setup is unsigned, so SmartScreen may say *Windows protected your PC*:
  choose **More info -> Run anyway**.

Prefer to see the code first? Every script is in this repository, and the setup
runs exactly these files. Unzip the release and run, in a normal PowerShell
window inside the folder:

```powershell
powershell -ExecutionPolicy Bypass -File install\install.ps1
```

| Option | Effect |
| --- | --- |
| `-NoUpdatePause` | leave Windows Update alone |
| `-NoAdminPart` | only the live guardian, no service changes |

## Rescue a PC that is lagging right now

Everything is automatic, but you can ask for immediate relief at any time:

- **Start Menu → PotatoGuard Rescue** (the installer adds it), or
- double-click `rescue.vbs` in the install folder, or
- run:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\PCGuardian\guardian.ps1" -Rescue
```

It releases background memory, calms processor hogs for a few seconds, boosts the program you are using, restarts the desktop if it is frozen, puts every priority back, and tells you what it did. It never restarts the PC.

## Spec and changelog

- [docs/SPEC.md](docs/SPEC.md): the requirements, safety rules, performance budget and traceability this code is built against.
- [CHANGELOG.md](CHANGELOG.md).

## Repository layout

| Folder | Holds |
| --- | --- |
| `src\` | what runs on the PC: the guardian, the admin part, the watchdog and their launchers |
| `install\` | `install.ps1`, `install-admin.ps1`, `uninstall.ps1` |
| `tools\` | `make-installer.ps1`, `make-icon.ps1`, `selftest.ps1` |
| `assets\` | the icon and the picture |
| `docs\` | the specification |

## See what it changed

```powershell
& "$env:ProgramFiles\PCGuardian\guardian-admin.ps1" -List
```

Each service, task and setting is shown with its state now and what it was before.

## Make it yours

- **Keep a service running:** put its name on its own line in `%ProgramFiles%\PCGuardian\keep-services.txt`, then set it back to Manual or Automatic in Services.
- **Never touch a program** (a build, a recording, a call): put its name, without `.exe`, on its own line in `%ProgramData%\PCGuardian\protected.txt`.
- **Close a leftover helper:** add a line to `%ProgramData%\PCGuardian\idle-helpers.txt`, either `helper = program, program` (closed while none of those programs is open) or just `helper` (closed whenever it sits idle in the background).
- **Forget what it learned:** delete `%ProgramData%\PCGuardian\learned-hogs.txt`.
- **Block a start-up program:** put its name (wildcards allowed) on its own line in `%ProgramData%\PCGuardian\blocked-autostart.txt`.
- **Logs:** `%ProgramData%\PCGuardian\guardian.log`, `%ProgramData%\PCGuardian\recovery.log` and `%ProgramFiles%\PCGuardian\admin.log`.

## Self-test (from the repository)

`tools\selftest.ps1` re-runs the tray "Restart (not responding)" path on demand, in
two cases. First a window whose UI thread is blocked for good: the click must
replace it and record that in the log and recovery journal. Then a window that
reports as not responding but answers a normal close request: the click must let
it close on its own and must not start a second copy. It only ever touches its
own probe processes, and it is not part of the guardian loop or of the installed
payload.

    powershell -NoProfile -ExecutionPolicy Bypass -File tools\selftest.ps1

It prints one PASS/FAIL line per check and exits 0 or 1.

## Uninstall

The setup keeps a readable copy of every script in
`%LOCALAPPDATA%\PotatoGuard\setup`, so this works long after the download:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\PotatoGuard\setup\uninstall.ps1"
```

Every service, task and setting goes back to what it was before, from the record PotatoGuard kept when it first ran.

## Antivirus and SmartScreen

The setup is unsigned, and nothing in it is packed, encrypted or obfuscated: the
scripts are embedded as plain text (the same files as in this repository) and
unpacked to `%LOCALAPPDATA%\PotatoGuard\setup`, not to a temp folder that gets
deleted. A fresh build scans clean in Windows Defender on the machine that
builds it.

- SmartScreen may still ask the first time, because the file is new and
  unsigned: choose **More info -> Run anyway**.
- If another antivirus quarantines it, that is a false positive. Report the file
  to the vendor, or rebuild it yourself from this repository with
  `tools\make-installer.ps1`.
- Only a real code-signing certificate removes the warning for everyone; that is
  a purchase, not a code change.

## License

MIT
