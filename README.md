<div align="center">

<img src="assets/potatoguard.png" alt="PotatoGuard" width="120">

# PotatoGuard

**A self-healing bodyguard for slow Windows PCs.**

It sees a freeze coming, prevents it, and rescues the PC when one happens anyway,<br>
without ever closing your work.

<a href="https://github.com/sirbits/PotatoGuard/releases/latest"><img src="https://img.shields.io/github/v/release/sirbits/PotatoGuard?label=release&color=2ea44f" alt="Latest release"></a>
<img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078d4" alt="Windows 10 and 11">
<img src="https://img.shields.io/badge/PowerShell-5.1-5391fe" alt="PowerShell 5.1">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="MIT license"></a>

<br>

**[Download](https://github.com/sirbits/PotatoGuard/releases/latest)** &nbsp;·&nbsp;
**[Install](#install)** &nbsp;·&nbsp;
**[What it does](#what-it-does)** &nbsp;·&nbsp;
**[Updates](#updates)** &nbsp;·&nbsp;
**[Settings](#settings)** &nbsp;·&nbsp;
**[Specification](docs/SPEC.md)** &nbsp;·&nbsp;
**[Changelog](CHANGELOG.md)**

</div>

<br>

<table width="100%">
  <tr valign="top">
    <td width="33%" align="center">
      <h3>Prevent</h3>
      The program you are using is kept supplied with processor time and memory, so a hesitation never becomes a freeze.
    </td>
    <td width="33%" align="center">
      <h3>Rescue</h3>
      When a window stops answering, PotatoGuard finds out why and removes what stands in its way.
    </td>
    <td width="33%" align="center">
      <h3>Never destroy</h3>
      No program is closed without your click. Unsaved work stays where it is.
    </td>
  </tr>
</table>

<br>

## Install

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Step</th>
    <th align="left">What to do</th>
  </tr>
  <tr valign="top">
    <td><strong>1. Download</strong></td>
    <td>Get <code>PotatoGuard-Setup.exe</code> from the <a href="https://github.com/sirbits/PotatoGuard/releases/latest">latest release</a>. It is one small file; there is nothing to unzip.</td>
  </tr>
  <tr valign="top">
    <td><strong>2. Run it</strong></td>
    <td>Double-click the file. If Windows shows <em>Windows protected your PC</em>, choose <strong>More info</strong>, then <strong>Run anyway</strong>.</td>
  </tr>
  <tr valign="top">
    <td><strong>3. Click Next</strong></td>
    <td>The first screen says what PotatoGuard does.</td>
  </tr>
  <tr valign="top">
    <td><strong>4. Choose Windows Update</strong></td>
    <td>Pick one: <strong>Saturday and Sunday only</strong>, <strong>Off (paused)</strong> or <strong>Leave Windows Update alone</strong>. The line underneath says what your choice means. See <a href="#windows-update">Windows Update</a>.</td>
  </tr>
  <tr valign="top">
    <td><strong>5. Click Install</strong></td>
    <td>A progress bar runs for a few seconds. Windows asks for administrator approval once, for the service changes. Choose <strong>Yes</strong>.</td>
  </tr>
  <tr valign="top">
    <td><strong>6. Click Close</strong></td>
    <td>PotatoGuard is now running and starts by itself at every sign-in. There is nothing to open and nothing to configure.</td>
  </tr>
</table>

### Using it

After installing, PotatoGuard works on its own. It lives in the notification area, next to the clock (click the small arrow there if the icon is hidden).

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Action</th>
    <th align="left">Result</th>
  </tr>
  <tr valign="top">
    <td><strong>Hover over the icon</strong></td>
    <td>Shows the state, free memory, processor use, how many programs are held back and the biggest memory user.</td>
  </tr>
  <tr valign="top">
    <td><strong>Right-click, Rescue now</strong></td>
    <td>Relieves a PC that is lagging at this moment.</td>
  </tr>
  <tr valign="top">
    <td><strong>Right-click, Restart</strong></td>
    <td>Appears only while a program is not responding. It is the only way a program gets closed, and only when you click it.</td>
  </tr>
  <tr valign="top">
    <td><strong>Right-click, Open log</strong></td>
    <td>Shows everything it has done, in plain sentences.</td>
  </tr>
  <tr valign="top">
    <td><strong>Notifications</strong></td>
    <td>It tells you when memory is almost full, a program is not responding, or the drive is nearly full. It never opens a window of its own.</td>
  </tr>
</table>

### Setup options

The setup can also be run from a command line.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Command</th>
    <th align="left">Effect</th>
  </tr>
  <tr valign="top">
    <td><code>PotatoGuard-Setup.exe</code></td>
    <td>Normal install, with the steps above</td>
  </tr>
  <tr valign="top">
    <td><code>PotatoGuard-Setup.exe /S</code></td>
    <td>Silent install. Windows Update is paused unless one of the next two options is added.</td>
  </tr>
  <tr valign="top">
    <td><code>... /S -WeekendUpdates</code></td>
    <td>Silent install, updates on Saturday and Sunday only</td>
  </tr>
  <tr valign="top">
    <td><code>... /S -NoUpdatePause</code></td>
    <td>Silent install, Windows Update left alone</td>
  </tr>
  <tr valign="top">
    <td><code>PotatoGuard-Setup.exe /verify</code></td>
    <td>Unpack the payload to <code>%TEMP%\PotatoGuard-setup</code> and install nothing</td>
  </tr>
</table>

**Requirements:** Windows 10 or 11, Home or Pro, with the built-in Windows PowerShell 5.1. Nothing else to install.

<details>
<summary><strong>Install from source instead</strong></summary>

<br>

The setup runs exactly the files in this repository. Clone it and run, in a normal PowerShell window:

```powershell
powershell -ExecutionPolicy Bypass -File install\install.ps1
```

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Option</th>
    <th align="left">Effect</th>
  </tr>
  <tr valign="top">
    <td><code>-WeekendUpdates</code></td>
    <td>Updates on Saturday and Sunday only</td>
  </tr>
  <tr valign="top">
    <td><code>-NoUpdatePause</code></td>
    <td>Leave Windows Update alone</td>
  </tr>
  <tr valign="top">
    <td><code>-NoAdminPart</code></td>
    <td>Install only the live guardian: no service changes, no administrator prompt</td>
  </tr>
</table>

</details>

## What it does

The live guardian starts at sign-in with administrator rights, so it can also release memory held by Windows' own services. It is plain PowerShell: no service of its own, no telemetry, and nothing about your PC leaves it. Its only contact with the internet is the update check described under <a href="#updates">Updates</a>.

### Before a freeze

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Measure</th>
    <th align="left">What happens</th>
  </tr>
  <tr valign="top">
    <td><strong>Early warning</strong></td>
    <td>Every tick, the window in front is asked to answer within 150 ms. One miss and it gets priority and the background is stepped down, seconds before Windows would call it <em>not responding</em>.</td>
  </tr>
  <tr valign="top">
    <td><strong>Memory forecast</strong></td>
    <td>A trend of free memory and commit projects when the PC would run out. Relief starts 120 seconds before that point.</td>
  </tr>
  <tr valign="top">
    <td><strong>Memory priority</strong></td>
    <td>Under pressure, background programs get a lower memory priority, so Windows reuses their memory first and the program in front keeps its own.</td>
  </tr>
  <tr valign="top">
    <td><strong>Careful release</strong></td>
    <td>While memory is only tight, only programs doing nothing are emptied. A working program would read everything straight back, which is a stutter caused by the cure.</td>
  </tr>
  <tr valign="top">
    <td><strong>Ballooning programs</strong></td>
    <td>A program that grows by 200 MB or 3% of RAM in a minute is caught before it eats the PC.</td>
  </tr>
  <tr valign="top">
    <td><strong>Processor relief</strong></td>
    <td>At sustained 80% processor, background consumers are stepped down and put in Windows efficiency mode. One that keeps saturating drops to the lowest processor and disk priority.</td>
  </tr>
  <tr valign="top">
    <td><strong>A core kept clear</strong></td>
    <td>A background program that will not calm down is kept off the first core, so the program in front always has somewhere to run.</td>
  </tr>
  <tr valign="top">
    <td><strong>Learning</strong></td>
    <td>A program stepped down three times is remembered and stepped down from 60% in future. A program that takes its memory straight back is left alone for longer each time (10 minutes, then 20, 40, up to 2 hours), and the record fades by one step a day.</td>
  </tr>
  <tr valign="top">
    <td><strong>Focus follows you</strong></td>
    <td>The moment you switch to a program, every limit on it is lifted.</td>
  </tr>
  <tr valign="top">
    <td><strong>Leftover helpers</strong></td>
    <td>Crash reporters and tray helpers whose program is closed are ended once they have sat idle for a minute.</td>
  </tr>
</table>

### When a window stops answering

A window freezes for a reason, and the reason decides what helps. PotatoGuard reads the window thread's state and its wait chain, then acts on what it finds.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Reason found</th>
    <th align="left">What PotatoGuard does</th>
  </tr>
  <tr valign="top">
    <td><strong>Waiting for another program</strong></td>
    <td>Lifts every limit on that other program, and protects both until the hang ends.</td>
  </tr>
  <tr valign="top">
    <td><strong>Busy working, not stuck</strong></td>
    <td>Gives it priority and steps down the background from 50% processor.</td>
  </tr>
  <tr valign="top">
    <td><strong>Waiting for memory or a disk</strong></td>
    <td>Restores its memory and disk priority, and releases memory from other programs if memory is short.</td>
  </tr>
  <tr valign="top">
    <td><strong>Deadlocked</strong></td>
    <td>Nothing outside can help. It is left open and you are told.</td>
  </tr>
</table>

In every case the guardian first lifts its own limits on the stuck program, and never empties or throttles it while it is in trouble. After 30 seconds a notification states the reason, and a **Restart** item appears in the tray menu. It does nothing unless you click it, and even then it asks the program to close properly before anything is forced.

### When the whole PC is in trouble

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Situation</th>
    <th align="left">Response</th>
  </tr>
  <tr valign="top">
    <td><strong>Desktop or taskbar frozen</strong></td>
    <td><code>explorer.exe</code> is restarted after 20 seconds, so a frozen taskbar does not mean a reboot.</td>
  </tr>
  <tr valign="top">
    <td><strong>The PC stalls</strong></td>
    <td>Detected when the guardian itself wakes late. A rescue ladder releases memory, calms the background and repairs the shell.</td>
  </tr>
  <tr valign="top">
    <td><strong>Memory nearly exhausted</strong></td>
    <td>An emergency path releases hard every few seconds and names the biggest consumers.</td>
  </tr>
  <tr valign="top">
    <td><strong>The guardian itself fails</strong></td>
    <td>A heartbeat and a separate watchdog task restart it within minutes.</td>
  </tr>
</table>

### Housekeeping

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Area</th>
    <th align="left">What happens</th>
  </tr>
  <tr valign="top">
    <td><strong>Start-up</strong></td>
    <td>Entries you blocked cannot add themselves back, and a new one is reported.</td>
  </tr>
  <tr valign="top">
    <td><strong>Idle time</strong></td>
    <td>A thorough memory release runs after eight idle minutes.</td>
  </tr>
  <tr valign="top">
    <td><strong>Bluetooth</strong></td>
    <td>Switched off after 30 minutes with nothing connected.</td>
  </tr>
  <tr valign="top">
    <td><strong>Drive space</strong></td>
    <td>You are warned when the system drive is nearly full.</td>
  </tr>
</table>

### When the disk is busy instead

Disk use is measured every ten seconds. When it stays above 90%, memory releases
pause: emptying programs while the disk is already saturated only makes every
read and write queue behind them. A real memory emergency still acts. While you
are away, the program using the disk is named in the log.

### Memory Windows holds

Defender, Office ClickToRun and the system services run as SYSTEM, where the live
guardian can never reach. Their total is measured every 30 seconds, and from
350 MB the tray menu shows **Free X MB held by Windows (admin)**. Choosing it asks
Windows for permission once and releases the working sets of the largest of them.
Nothing is closed, no setting changes, and declining changes nothing.

### A report instead of a promise

Once a week the guardian writes a few plain lines to the log and to `report.txt`:
how many memory releases ran, how much they freed, how often a program was left
alone after taking its memory back, and how long a tick takes. **Weekly report**
in the tray menu opens it. Nothing is sent anywhere.

### Its own cost

One process scan per tick is shared by every check, every pass is time-bounded, and hang checks never block. The guardian runs at low priority and steps up only while the PC is in trouble, so it can neither cause a stutter nor be starved when it is needed. It only ever shows tray notifications, never a window of its own.

## Rescue on demand

Everything is automatic, but you can ask for immediate relief in three ways:

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">From</th>
    <th align="left">How</th>
  </tr>
  <tr valign="top">
    <td><strong>Tray icon</strong></td>
    <td>Right-click and choose <strong>Rescue now</strong></td>
  </tr>
  <tr valign="top">
    <td><strong>Start Menu</strong></td>
    <td>Open <strong>PotatoGuard Rescue</strong></td>
  </tr>
  <tr valign="top">
    <td><strong>PowerShell</strong></td>
    <td><code>powershell -ExecutionPolicy Bypass -File "$env:ProgramData\PCGuardian\guardian.ps1" -Rescue</code></td>
  </tr>
</table>

It releases background memory, calms processor consumers for a few seconds, boosts the program you are using, repairs the desktop if it is frozen, puts every priority back, and tells you what it did. It never restarts the PC.

## Updates

PotatoGuard keeps itself current, so you never have to watch the download page.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Step</th>
    <th align="left">What happens</th>
  </tr>
  <tr valign="top">
    <td><strong>It looks</strong></td>
    <td>While the PC is idle, and never while memory is tight, it asks GitHub once every six hours whether a newer version has been published.</td>
  </tr>
  <tr valign="top">
    <td><strong>It tells you once</strong></td>
    <td>A notification names the new version and the tray menu gains <strong>Update to X now</strong>. One announcement per version, even across restarts.</td>
  </tr>
  <tr valign="top">
    <td><strong>You click</strong></td>
    <td>It downloads that release's setup file and checks it against the byte size and SHA-256 GitHub publishes for it.</td>
  </tr>
  <tr valign="top">
    <td><strong>It installs</strong></td>
    <td>Only a matching file runs, silently, and the guardian returns on the new version: no window, no administrator prompt, no reboot. Your protected list, log and settings are kept.</td>
  </tr>
  <tr valign="top">
    <td><strong>If it does not match</strong></td>
    <td>Nothing is run. The file is deleted and the release page opens, so the decision stays yours.</td>
  </tr>
  <tr valign="top">
    <td><strong>If it will not start</strong></td>
    <td>The installer keeps the version you have and puts it back if the new one does not report in within a minute.</td>
  </tr>
  <tr valign="top">
    <td><strong>Signed releases</strong></td>
    <td>A release can be signed. Once its certificate is pinned, any setup not signed by it is refused before it is run, not after.</td>
  </tr>
</table>

Nothing installs without your click, and the check sends nothing but the guardian's own version number.

> Updates arrive by themselves from **1.3.0** onwards. A 1.2.0 or older copy has no updater yet, so install 1.3.0 once by hand.

## Settings

Plain text files, one entry per line, re-read every 10 minutes. No restart is needed. All of them are in `%ProgramData%\PCGuardian` unless stated.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">File</th>
    <th align="left">Purpose</th>
  </tr>
  <tr valign="top">
    <td><code>protected.txt</code></td>
    <td>Programs that are never touched: a build, a recording, a call. Names without <code>.exe</code>.</td>
  </tr>
  <tr valign="top">
    <td><code>idle-helpers.txt</code></td>
    <td>Extra helpers to close. <code>helper = program, program</code> closes it while none of those programs is open. <code>helper</code> alone closes it whenever it sits idle.</td>
  </tr>
  <tr valign="top">
    <td><code>blocked-autostart.txt</code></td>
    <td>Start-up entries to keep out. Wildcards allowed.</td>
  </tr>
  <tr valign="top">
    <td><code>learned-hogs.txt</code></td>
    <td>What it has learned. Delete the file to forget.</td>
  </tr>
  <tr valign="top">
    <td><code>keep-services.txt</code></td>
    <td>Services the admin part must leave running. This one is in <code>%ProgramFiles%\PCGuardian</code>.</td>
  </tr>
</table>

## Logs

Each file is capped at 200 KB. The first two open from the tray menu.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">File</th>
    <th align="left">Contents</th>
  </tr>
  <tr valign="top">
    <td><code>guardian.log</code></td>
    <td>Every action, in plain sentences. In <code>%ProgramData%\PCGuardian</code>.</td>
  </tr>
  <tr valign="top">
    <td><code>recovery.log</code></td>
    <td>Stalls, hangs and rescues, one JSON object per line. In <code>%ProgramData%\PCGuardian</code>.</td>
  </tr>
  <tr valign="top">
    <td><code>admin.log</code></td>
    <td>What the admin part changed. In <code>%ProgramFiles%\PCGuardian</code>.</td>
  </tr>
</table>

## The admin part

Optional. It runs as SYSTEM at start-up and every 3 hours, and re-applies whatever Windows turns back on.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Area</th>
    <th align="left">Change</th>
  </tr>
  <tr valign="top">
    <td><strong>Services</strong></td>
    <td>Stops and disables Microsoft services most people never use: telemetry, error reporting, diagnostics, Xbox, Insider, retail demo, maps, wallet, mixed reality, device setup, sensors, imaging, the search indexer and SysMain. The full list is at the top of <code>src\guardian-admin.ps1</code>.</td>
  </tr>
  <tr valign="top">
    <td><strong>Scheduled tasks</strong></td>
    <td>Disables the telemetry and error-reporting tasks.</td>
  </tr>
  <tr valign="top">
    <td><strong>Policies</strong></td>
    <td>Turns Widgets and telemetry off, and sets the foreground time-slice preference so the window in front keeps its share.</td>
  </tr>
  <tr valign="top">
    <td><strong>Windows Update</strong></td>
    <td>Handled the way you chose at install. Defender definitions are refreshed once a day in every case.</td>
  </tr>
  <tr valign="top">
    <td><strong>Never touched</strong></td>
    <td>Networking, Wi-Fi, hotspot, Defender, audio and certificate services. The update services themselves stay enabled, so the Microsoft Store keeps working.</td>
  </tr>
</table>

### Windows Update

You choose one of three modes on the second setup screen. Run the setup again to change it.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Choice</th>
    <th align="left">What it means</th>
  </tr>
  <tr valign="top">
    <td><strong>Saturday and Sunday only</strong></td>
    <td>Updates are paused from Monday to Friday, so they never interrupt a working day. At the weekend the pause is lifted and Windows is asked to check for updates. The switch follows the calendar within 3 hours.</td>
  </tr>
  <tr valign="top">
    <td><strong>Off (paused)</strong></td>
    <td>Updates stay paused, and are paused again if Windows lifts the pause.</td>
  </tr>
  <tr valign="top">
    <td><strong>Leave Windows Update alone</strong></td>
    <td>PotatoGuard does not touch Windows Update at all.</td>
  </tr>
</table>

> [!WARNING]
> With **Off (paused)**, no security patches arrive. Choose one of the other two if you want updates.

See exactly what the admin part changed, with the state before and now:

```powershell
& "$env:ProgramFiles\PCGuardian\guardian-admin.ps1" -List
```

## Uninstall

The setup keeps a readable copy of every script, so this works long after the download is gone:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\PotatoGuard\setup\uninstall.ps1"
```

Every service, task, registry value and radio state goes back to what it was, from the record kept when PotatoGuard first ran, and the services that were running before are started again. It then removes its scheduled tasks, its shortcut, the downloaded update and all three of its folders, so nothing by PotatoGuard is left on the PC. At the end it checks each of those places and lists anything still there instead of claiming success.

```powershell
powershell -ExecutionPolicy Bypass -File uninstall.ps1 -DryRun     # print the plan, change nothing
powershell -ExecutionPolicy Bypass -File uninstall.ps1 -KeepData   # keep the log and lists for a bug report
```

The setup asks for administrator approval once, for the service and registry part. If you decline it, the uninstall says so plainly and names what is still in place; run the script again from an administrator PowerShell to finish.

## Antivirus and SmartScreen

The setup is unsigned. Nothing in it is packed, encrypted or obfuscated: the scripts are embedded as plain text, the same files as in this repository, and are unpacked to `%LOCALAPPDATA%\PotatoGuard\setup`.

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">If you see</th>
    <th align="left">What to do</th>
  </tr>
  <tr valign="top">
    <td><strong>Windows protected your PC</strong></td>
    <td>Choose <strong>More info</strong>, then <strong>Run anyway</strong>. SmartScreen asks because the file is new and unsigned.</td>
  </tr>
  <tr valign="top">
    <td><strong>An antivirus quarantine</strong></td>
    <td>It is a false positive. Report the file to the vendor, or build it yourself with <code>tools\make-installer.ps1</code>.</td>
  </tr>
</table>

Only a code-signing certificate removes the warning for everyone.

## For developers

<table width="100%">
  <tr valign="top">
    <th width="260" align="left">Folder</th>
    <th align="left">Holds</th>
  </tr>
  <tr valign="top">
    <td><code>src\</code></td>
    <td>What runs on the PC: the guardian, the admin part, the watchdog and their launchers</td>
  </tr>
  <tr valign="top">
    <td><code>install\</code></td>
    <td><code>install.ps1</code>, <code>install-admin.ps1</code>, <code>uninstall.ps1</code></td>
  </tr>
  <tr valign="top">
    <td><code>tools\</code></td>
    <td><code>make-installer.ps1</code>, <code>make-icon.ps1</code>, <code>selftest.ps1</code></td>
  </tr>
  <tr valign="top">
    <td><code>assets\</code></td>
    <td>The icon and the picture</td>
  </tr>
  <tr valign="top">
    <td><code>docs\</code></td>
    <td><a href="docs/SPEC.md">SPEC.md</a>: requirements, safety rules, performance budget and traceability</td>
  </tr>
  <tr valign="top">
    <td><code>tests\</code></td>
    <td>The test suite: the guardian's own rules, the installer's rollback, and version and specification consistency</td>
  </tr>
</table>

Build the setup program with the C# compiler that ships with Windows. The result is `dist\PotatoGuard-Setup.exe`.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-installer.ps1
```

Run the self-test. It re-runs the tray **Restart** path against its own probe windows, prints one PASS or FAIL line per check, and exits 0 or 1.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\selftest.ps1
```

Run the test suite. It needs no framework: it pulls the rules out of the real
scripts, checks them against fixed cases, and prints one PASS or FAIL line per
check. CI runs it, and builds the setup, on every push.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\guardian.tests.ps1
```

## License

[MIT](LICENSE)
