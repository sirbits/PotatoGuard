<p align="center">
  <img src="assets/potatoguard.png" alt="PotatoGuard" width="128">
</p>

<h1 align="center">PotatoGuard</h1>

<p align="center">
  <strong>A self-healing bodyguard for slow Windows PCs.</strong><br>
  It sees a freeze coming, prevents it, and rescues the PC when one happens anyway, without closing your work.
</p>

<p align="center">
  <a href="https://github.com/sirbits/PotatoGuard/releases/latest"><img src="https://img.shields.io/github/v/release/sirbits/PotatoGuard?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/Windows-10%20%7C%2011-blue" alt="Windows 10 and 11">
  <img src="https://img.shields.io/badge/PowerShell-5.1-blue" alt="PowerShell 5.1">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT license"></a>
</p>

---

## Contents

- [Why](#why)
- [Install](#install)
- [What it does](#what-it-does)
- [How a freeze is handled](#how-a-freeze-is-handled)
- [Rescue on demand](#rescue-on-demand)
- [Make it yours](#make-it-yours)
- [Logs](#logs)
- [The admin part](#the-admin-part)
- [Uninstall](#uninstall)
- [Antivirus and SmartScreen](#antivirus-and-smartscreen)
- [Repository layout](#repository-layout)
- [Building and testing](#building-and-testing)
- [License](#license)

## Why

A PC with a slow processor and little memory does not fail all at once. It
hesitates, then stutters, then a window turns white and says *not responding*.
Most tools react at that last step, and the usual reaction is to close the
program, which loses whatever was not saved.

PotatoGuard works the other way round:

1. **Prevent.** Keep the program you are using supplied with processor time and
   memory, so the hesitation never becomes a freeze.
2. **Rescue.** When a window does stop answering, find out why and remove what
   stands in its way.
3. **Never destroy.** No program is closed without your click.

It is plain PowerShell that ships with Windows. Nothing to compile, no service
of its own, no network access, no telemetry.

## Install

Download **PotatoGuard-Setup.exe** from the
[latest release](https://github.com/sirbits/PotatoGuard/releases/latest) and run
it. One small window asks once and shows live progress. Windows asks for
administrator approval once, for the optional service changes.

| Command | Effect |
| --- | --- |
| `PotatoGuard-Setup.exe` | normal install with a progress window |
| `PotatoGuard-Setup.exe /S` | silent install |
| `PotatoGuard-Setup.exe /verify` | unpack the payload to `%TEMP%\PotatoGuard-setup` and install nothing |

Prefer to read the code first? The setup runs exactly the files in this
repository. Clone it and run, in a normal PowerShell window:

```powershell
powershell -ExecutionPolicy Bypass -File install\install.ps1
```

| Option | Effect |
| --- | --- |
| `-NoUpdatePause` | leave Windows Update alone |
| `-NoAdminPart` | install only the live guardian, with no service changes and no administrator prompt |

**Requirements:** Windows 10 or 11 (Home or Pro) with the built-in Windows
PowerShell 5.1.

## What it does

The live guardian runs as you, from sign-in, and never needs administrator
rights.

### Before a freeze

| Measure | What happens |
| --- | --- |
| Early warning | Every tick, the window in front is asked to answer within 150 ms. Slow twice in a row, it gets priority and the background is stepped down, seconds before Windows would call it *not responding*. |
| Memory forecast | A least-squares trend of free memory and commit projects when the PC would run out. Relief starts 75 seconds before that point. |
| Memory priority | Under pressure, background programs get a lower memory priority, so Windows reuses their memory first and the program in front keeps its own. |
| Careful release | While memory is only tight, only programs doing nothing are emptied. A working program would read everything straight back, which is a stutter caused by the cure. |
| Ballooning programs | A program that grows by 200 MB or 3% of RAM in a minute is caught before it eats the PC. |
| Processor relief | At sustained 88% processor, background consumers are stepped down and put in Windows efficiency mode. One that keeps saturating drops to the lowest processor and disk priority. |
| A core kept clear | A background program that will not calm down is kept off the first core, so the program in front always has somewhere to run. |
| Learning | A program stepped down three times is remembered and stepped down from 70% in future. A program that takes its memory straight back is left alone for 10 minutes. |
| Focus follows you | The moment you switch to a program, every limit on it is lifted. |
| Leftover helpers | Crash reporters and tray helpers whose program is closed are ended once they have sat idle for a minute. |

### When something is already wrong

| Situation | Response |
| --- | --- |
| A window stops answering | Diagnosed and helped, never closed. See [How a freeze is handled](#how-a-freeze-is-handled). |
| The desktop or taskbar freezes | `explorer.exe` is restarted after 20 seconds, so a frozen taskbar does not mean a reboot. |
| The whole PC stalls | Detected when the guardian itself wakes late. A rescue ladder releases memory, calms the background and repairs the shell. |
| Memory nearly exhausted | An emergency path below the floor releases hard every few seconds and names the biggest consumers. |

### Housekeeping

- Start-up entries you blocked cannot add themselves back, and a new one is reported.
- A thorough memory release runs after eight idle minutes.
- Bluetooth is switched off after 30 minutes with nothing connected.
- You are warned when the system drive is nearly full.
- A heartbeat and a separate watchdog task restart the guardian if it ever hangs or dies.

### Its own cost

One process scan per tick is shared by every check, every pass is time-bounded,
and hang checks never block. The guardian runs at low priority and steps up only
while the PC is in trouble, so it can neither cause a stutter nor be starved
when it is needed. It only ever shows tray notifications, never a window of its
own.

## How a freeze is handled

A window stops answering for a reason, and the reason decides what helps.
PotatoGuard reads the window thread's state and its wait chain, then acts on
what it finds:

| Reason found | What PotatoGuard does |
| --- | --- |
| Waiting for another program | Lifts every limit on that other program, and protects both until the hang ends. |
| Busy working, not stuck | Gives it priority and steps down the background from 50% processor. |
| Waiting for memory or a disk | Restores its memory and disk priority, and releases memory from other programs if memory is short. |
| Deadlocked | Nothing outside can help. It is left open and you are told. |

In every case the guardian first lifts its own limits on the stuck program, and
never empties or throttles it while it is in trouble. After 30 seconds a
notification states the reason. After that a **Restart** item appears in the
tray menu. It does nothing unless you click it, and even then it asks the
program to close properly before anything is forced.

## Rescue on demand

Everything is automatic, but you can ask for immediate relief:

- right-click the tray icon and choose **Rescue now**, or
- open **Start Menu > PotatoGuard Rescue**, or
- run:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\PCGuardian\guardian.ps1" -Rescue
```

It releases background memory, calms processor consumers for a few seconds,
boosts the program you are using, repairs the desktop if it is frozen, puts
every priority back, and tells you what it did. It never restarts the PC.

## Make it yours

All of these are plain text files, one entry per line, re-read every 10
minutes. No restart is needed.

| File | Purpose |
| --- | --- |
| `%ProgramData%\PCGuardian\protected.txt` | Programs that are never touched (a build, a recording, a call). Names without `.exe`. |
| `%ProgramData%\PCGuardian\idle-helpers.txt` | Extra helpers to close. `helper = program, program` closes it while none of those programs is open. `helper` alone closes it whenever it sits idle. |
| `%ProgramData%\PCGuardian\blocked-autostart.txt` | Start-up entries to keep out. Wildcards allowed. |
| `%ProgramData%\PCGuardian\learned-hogs.txt` | What it has learned. Delete the file to forget. |
| `%ProgramFiles%\PCGuardian\keep-services.txt` | Services the admin part must leave running. |

## Logs

| File | Contents |
| --- | --- |
| `%ProgramData%\PCGuardian\guardian.log` | Every action, in plain sentences. |
| `%ProgramData%\PCGuardian\recovery.log` | Stalls, hangs and rescues, one JSON object per line. |
| `%ProgramFiles%\PCGuardian\admin.log` | What the admin part changed. |

Each file is capped at 200 KB. Both logs open from the tray menu.

## The admin part

Optional. It runs as SYSTEM at start-up and every 3 hours, and re-applies
whatever Windows turns back on.

- Stops and disables Microsoft services most people never use: telemetry, error
  reporting, diagnostics, Xbox, Insider, retail demo, maps, wallet, mixed
  reality, device setup, sensors, imaging, the search indexer and SysMain. The
  full list is at the top of `src\guardian-admin.ps1`.
- Disables the telemetry and error-reporting scheduled tasks.
- Turns Widgets and telemetry off by policy.
- Sets the foreground time-slice preference so the window in front keeps its
  share when a background job is busy.
- Pauses Windows Update and re-applies the pause if Windows lifts it.
- Refreshes Microsoft Defender definitions once a day while updates are paused.

It never touches networking, Wi-Fi, hotspot, Defender, audio or certificate
services, and it does not disable the update services themselves, so the
Microsoft Store keeps working.

> **Pausing Windows Update means no security patches arrive.** Install with
> `-NoUpdatePause` if you want updates.

See exactly what it changed, with the state before and now:

```powershell
& "$env:ProgramFiles\PCGuardian\guardian-admin.ps1" -List
```

## Uninstall

The setup keeps a readable copy of every script, so this works long after the
download is gone:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\PotatoGuard\setup\uninstall.ps1"
```

Every service, task and setting goes back to what it was, from the record kept
when PotatoGuard first ran.

## Antivirus and SmartScreen

The setup is unsigned. Nothing in it is packed, encrypted or obfuscated: the
scripts are embedded as plain text, the same files as in this repository, and
are unpacked to `%LOCALAPPDATA%\PotatoGuard\setup`.

- SmartScreen may ask the first time, because the file is new and unsigned.
  Choose **More info > Run anyway**.
- If an antivirus quarantines it, that is a false positive. Report the file to
  the vendor, or build it yourself with `tools\make-installer.ps1`.
- Only a code-signing certificate removes the warning for everyone.

## Repository layout

| Folder | Holds |
| --- | --- |
| `src\` | What runs on the PC: the guardian, the admin part, the watchdog and their launchers |
| `install\` | `install.ps1`, `install-admin.ps1`, `uninstall.ps1` |
| `tools\` | `make-installer.ps1`, `make-icon.ps1`, `selftest.ps1` |
| `assets\` | The icon and the picture |
| `docs\` | [SPEC.md](docs/SPEC.md): requirements, safety rules, performance budget and traceability |

Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Building and testing

Build the setup program with the C# compiler that ships with Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-installer.ps1
```

The result is `dist\PotatoGuard-Setup.exe`. Redraw the icon with
`tools\make-icon.ps1`.

Run the self-test:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\selftest.ps1
```

It re-runs the tray **Restart** path against its own probe windows: one that is
blocked for good, and one that answers a normal close request and must be
allowed to close by itself. It prints one PASS or FAIL line per check and exits
0 or 1.

## License

[MIT](LICENSE)
