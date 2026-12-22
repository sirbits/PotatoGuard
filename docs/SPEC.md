# PotatoGuard - Specification

**Version:** 1.9.6
**Status:** implemented
**License:** MIT
**Purpose:** keep a Windows PC responsive, predict and prevent lag and
freezes before they happen, and recover a PC that is already lagging or frozen
so the user never has to restart it.

This is the spec-driven development document. Every requirement below has an
ID, an acceptance criterion, and a traceability entry at the end. Code changes
are made against this document; the verification section records how each
requirement is checked.

---

## 1. Outcomes

1. A user on a slow, low-memory Windows PC never waits for a frozen window.
2. Memory and processor pressure are relieved **before** the PC stalls, not
   after.
3. If the PC does stall, PotatoGuard recovers it automatically: priority,
   memory, scheduling and - when needed - the Windows shell.
4. The user never has to restart the computer to clear lag.
5. PotatoGuard itself is never the cause of a stutter.

## 2. Non-goals

- It does not terminate a user's application. The only process it restarts is
  the Windows shell (`explorer.exe`), and only after that shell has stopped
  responding for at least 20 seconds.
- It does not reboot, shut down, hibernate or reset the PC.
- It does not change settings from the unelevated live guardian.
- It does not collect telemetry. Its only network use is the update check in
  FR-31, which sends nothing but the guardian's own version.
- It does not replace antivirus or Windows Update policy beyond the documented
  admin part.

- **GPU, thermal and network monitoring.** No counter for them is both cheap
  and dependable, and the tick budget is 120 ms (PB-4). Disk saturation, where
  a free counter does exist, is covered by FR-35.

## 3. Definitions

| Term | Meaning |
| --- | --- |
| **Lag** | Input or window response is noticeably delayed but the PC still works. |
| **Freeze / stall** | Windows stops scheduling the guardian on time (it wakes seconds late) or a window stops responding. |
| **Emergency** | Free memory below the emergency floor, or commit at/above 95%. |
| **Rescue** | A bounded sequence of relief actions taken immediately, without user input. |
| **Foreground program** | The process owning the window the user is interacting with, and every process with the same name. |
| **Prediction horizon** | Seconds until memory or commit would reach the emergency floor at the current rate. |

## 4. Architecture

| File | Role | Privilege |
| --- | --- | --- |
| `guardian.ps1` | Always-on guardian: prediction, relief, rescue ladder, shell self-heal. `-Rescue` runs one emergency pass and exits. | Elevated at sign-in (`RunLevel Highest`, FR-58); normal rights in a `-NoAdminPart` install |
| `watchdog.ps1` + `watchdog.vbs` | Restarts the guardian if its heartbeat goes stale (guardian hung or died). | User (scheduled) |
| `start.vbs` | Starts the guardian with no console window. | User |
| `rescue.vbs` | One-shot rescue launcher (no window) for a PC that is lagging now. | User |
| `guardian-admin.ps1` | Applies reversible Windows service/task/setting reductions. | SYSTEM |
| `install.ps1` / `install-admin.ps1` / `uninstall.ps1` | Install, elevate once, undo everything. | User / admin |

## 5. Functional requirements

### FR-1 - Always-on guardian
The guardian runs at every sign-in, single instance, with no console window,
and is restarted by the scheduler if it exits.
**Acceptance:** scheduled task exists at logon with restart-on-failure; a second
launch exits without disturbing the first; an unexpected error during one tick
is logged and the following tick runs normally.

### FR-2 - Predictive memory forecast
The guardian keeps a least-squares trend of free memory and commit over the
last 60 s and predicts the seconds until each hits its emergency floor.
**Acceptance:** with a steadily falling series the predicted horizon is within
Â±20% of the true time to floor; when flat, the horizon is unbounded.

### FR-3 - Adaptive pressure classes
A commit percentage on its own is not pressure: Windows runs at 80-85% commit
in normal use while plenty of memory is free. Commit only raises a class when
free memory is also below 1.6 Ã— the tight floor.


Pressure is classified as emergency / critical / tight / normal using both
absolute MB floors and commit percentage, scaled to installed RAM.
**Acceptance:** on 8 GB, classes trigger at â‰ˆ300 MB / 550 MB / 1000 MB free;
on 16 GB the MB floors scale up while commit thresholds stay fixed.

### FR-4 - Background memory reclamation
Background programs are trimmed largest-first, never the foreground program,
never protected system processes, with a per-program cooldown, a pass cap and
learning: a program that reclaims its memory straight back is skipped for 10
minutes, and the skip doubles on each further re-take (10, 20, 40 minutes ...
capped at 2 hours). One step of the record is forgiven each day, so a program
that was busy once is not treated as a repeat offender for good.
**Acceptance:** no program trimmed twice within the cooldown; â‰¤64 programs per
pass; protected names and the foreground never trimmed; skip time doubles per
re-take up to the cap and is reduced by one step at each day rollover.

### FR-5 - Ballooning process detection
A process growing by at least max(200 MB, 3% of RAM) in 60 s is named in the
journal and trimmed immediately, even before overall pressure is critical.
**Acceptance:** growth is detected from two samples 60 s apart; the journal
records the program, growth in MB and the action.

### FR-6 - Processor relief
At sustained â‰¥80% CPU, background consumers are stepped to BelowNormal and put
in Windows efficiency mode (EcoQoS). A consumer that is still saturating on a
later pass is kept at BelowNormal (never the Idle class, FR-42), kept in
efficiency mode, kept off the first core, and given the lowest disk priority (`ProcessIoPriority`). All of it is restored when the load
passes or the program exits.
**Acceptance:** foreground never lowered; background mode only after a repeat
offence; every change recorded and reversible.

### FR-7 - Foreground protection
The foreground program is raised above the others when CPU is busy and is
always removed from efficiency mode.
**Acceptance:** foreground priority â‰¥ AboveNormal under load, restored when
calm or when focus changes.

### FR-8 - Runaway throttling
A background program holding â‰¥ half a core for 4 consecutive minutes is
dropped to BelowNormal + efficiency mode until it calms (never Idle, FR-42).
**Acceptance:** restored when its use falls below 15 s/minute.

### FR-9 - Hung window rescue
A window that stops responding is diagnosed on its second sighting (about
4 s): the guardian reads its window thread's state and its wait chain and
classes the hang as *waiting for another program*, *busy*, *waiting for memory
or a disk*, *deadlocked* or *not visible from outside*. It then removes what
stands in the way and nothing else:

- its own limits on the stuck program, and on the program it waits for, are
  lifted, and neither is trimmed or throttled while the hang lasts;
- the stuck program gets priority, normal memory and disk priority, and is
  taken out of efficiency mode;
- background programs are calmed from 50% processor when it is busy;
- memory is released from other programs only when free memory is below the
  tight floor.

The user is told the reason after 30 s and the program is then **left alone**.

- **No program is ever closed automatically**, not even Task Manager: ending any
  program can lose unsaved work, and a rescued-but-restarted program is a
  failure, not a rescue. The rescue is to relieve the machine and wait.
- After 60 s still hung, a one-click "Restart <name> (not responding)" appears
  in the tray menu. It asks the program to close properly first and only forces
  it if the program does not answer that.
- If it runs with more rights than the guardian, the close is refused; the user
  is told to end it themselves. A program that cannot be closed is announced at
  most once per 5 minutes, and one hang produces one notice, not one per tick.

Windows draws a **Ghost** placeholder window, owned by `dwm.exe`, in place of
any program that stops responding. Those windows are not hung programs: they
are ignored, and `dwm` itself is never reported as hung or restarted.
**Acceptance:** `dwm` never appears in the log as not responding; no program is
closed without a click; a thread blocked on a mutex held by another process is
reported as waiting for that process; every hang is journalled as `hang` with
its reason, and a clicked restart as `hang-restart` (or `hang-blocked`).

### FR-10 - Shell self-heal
If `explorer.exe` stops responding for 20 s, the shell is restarted so the
taskbar and desktop recover without a reboot. If the shell is missing entirely,
a rescue pass starts it.
**Acceptance:** restart happens once per hang; a notice and journal entry are
written; the shell returns within 10 s.

### FR-11 - Stall detection and rescue ladder
A wake-up more than 6 s later than scheduled means the PC stalled. The guardian
then runs rescue levels:
- **L1** (tight/forecast): trim + calm + foreground boost.
- **L2** (critical/emergency): hard trim ignoring cooldown, all background
  consumers calmed, foreground boosted, hung windows helped.
- **L3** (repeated stall within 10 min, or emergency persisting 60 s): L2 plus
  shell self-heal, a user notice naming the biggest consumers, and a journal
  entry. The level decays after 10 quiet minutes.
A rescue releases memory only when memory is short (tight, critical,
emergency or heading); a stall with memory to spare gets processor relief,
not a release, because emptying a working program makes it read everything
back from the disk and lengthens the stall. The L3 deep pass, which also
releases the program in front, runs only while the user has been away 60 s.
The stall detector itself releases nothing; the ladder decides.
**Acceptance:** level never decreases without 10 calm minutes; no rescue
releases memory while memory is not short; no deep pass while the user is
present (`Get-RescuePlan`, under test); every escalation
is journaled with free/commit and top consumers.
A late tick within 2 minutes of waking from sleep (a gap over 2 minutes) is
Windows settling, not a stall: it is logged and nothing is run (`Test-WakeSettling`).

### FR-12 - One-shot rescue
`guardian.ps1 -Rescue` (via `rescue.vbs`) performs immediate relief - a
background memory release that leaves the program in front alone, CPU calms,
foreground boost, hung-window and shell rescue - then reports what it did in a
notification and exits. It works whether or not the guardian is already
running.
**Acceptance:** completes in under 10 s, reports freed MB and programs calmed,
never runs forever, uses its own single-instance lock, and never empties the
foreground program (a one-shot rescue runs while the user is working).

### FR-13 - Recovery journal
Every prediction event, rescue, shell restart and throttling action is appended
to a machine-readable, size-bounded journal.
**Acceptance:** one JSON object per line with timestamp, kind, free MB, commit %
and offenders; the file is trimmed when it exceeds 200 KB.

### FR-14 - Heartbeat and external watchdog
The guardian writes a heartbeat at least every 15 s. A separate scheduled task
checks it every 10 minutes and restarts the guardian when it is more than 3
minutes stale, at most once per 10 minutes.
**Acceptance:** killing the guardian is followed by an automatic restart; a
healthy guardian is never restarted.

### FR-15 - Idle reclamation
After 8 idle minutes with commit â‰¥55%, one thorough release runs.
**Acceptance:** at most once per absence; reset when input resumes.

### FR-16 - Start-up guard
Start-up entries the user blocked cannot re-add themselves; new entries are
reported.
**Acceptance:** blocked name removed each pass; new name produces one notice.

### FR-17 - Disk guard
Free space below 6 GB on the system drive produces a notice at most every 30
minutes.
**Acceptance:** one notice per 30 minutes while low.

### FR-18 - Bluetooth idle-off
Bluetooth is switched off after 30 minutes with no connected device. The
query runs only after a minute of idleness and when the PC is not under
pressure, because the WinRT radio call can block for seconds.
**Acceptance:** no action when a device is connected, a radio is absent, the
user is active, or memory/CPU pressure is high.

### FR-19 - Adaptive pacing
Tick interval: 1 s emergency, 2 s critical/forecast, 4 s tight, 8 s normal,
20 s while idle â‰¥5 minutes.
**Acceptance:** measured intervals match the class within one tick.

### FR-20 - Low self-cost
One process enumeration per tick shared by all checks; the guardian runs at
BelowNormal, trims its own working set every 5 minutes, and bounds its maps.
**Acceptance:** performance budget PB-1â€¦PB-5 below.

### FR-21 - Reversible administration
`guardian-admin.ps1` records every service, task and registry value before
changing it; `-List` is read-only; `-Undo` restores everything.
**Acceptance:** `-List` exits 0 without admin and changes nothing; `-Undo`
restores recorded values and removes its task.

### FR-22 - Administrators' reductions
Only the documented, reversible set is reduced: telemetry, diagnostics, error
reporting, Xbox, mixed reality, maps, wallet, retail demo, search indexer,
SysMain, selected setup/sensor services, selected telemetry tasks, Widgets,
telemetry policy, foreground time-slice preference, and Windows Update in one
of three modes chosen at install: paused (default on the command line),
weekends only (`-WeekendUpdates`: paused Monday to Friday, lifted on Saturday
and Sunday with a daily update check), or left alone (`-NoUpdatePause`, which
also hands back a pause set by an earlier install). The setup window asks on a
screen of its own and preselects weekends only.
**Acceptance:** networking, Wi-Fi, hotspot, Defender, audio, certificate and
update services are never in the list.

### FR-23 - Tray presence
A permanent notification icon is created at logon and kept for the life of the
guardian. Its tooltip shows free memory and commit. Its context menu offers
*Rescue now*, *Open log*, *Open recovery journal* and the version. The menu and
balloons stay responsive without a second process or a busy loop.
The icon is the program's own mark (`potatoguard.ico`, generated per size by
`make-icon.ps1`) loaded at the tray's small-icon size; the system shield is
only a fallback.
**Acceptance:** the icon exists immediately after start and after a rescue;
*Rescue now* runs one rescue pass inline; no extra process is launched; the
icon is the 16 px frame of the program's own file.

### FR-24 - Early warning
Every tick the foreground window is asked to answer an empty message within
150 ms. One miss is a freeze in the making: the foreground is
boosted, background programs are calmed from 50% processor, and the tick drops
to 1 s until it answers again.
**Acceptance:** the probe never waits longer than 150 ms; a window that cannot
be asked counts as answering; relief is logged at most once a minute.

### FR-25 - Memory priority
Under any memory pressure class, the largest background programs of 60 MB or
more get a low memory priority so Windows reuses their pages first (largest
first, up to 32 per pass, so the cap never falls on the small ones; under
critical or emergency pressure every background program of that size is
lowered). It is restored after two minutes without pressure, and at once for a
program that comes to the front. While pressure is only *tight*, working sets are emptied only for
programs that used under 2% of a core since the previous pass.
**Acceptance:** the foreground program and spared programs are never lowered;
a refusal is remembered, not retried; no priority outlives the pressure.

### FR-26 - Core reserve and learned offenders
On a PC with 3 to 32 cores, a background program that keeps saturating after
being stepped down is kept off the first core until the load passes. A program
stepped down three times is recorded by name in `learned-hogs.txt` and is
stepped down from 60% processor from then on.
**Acceptance:** the original affinity is restored with the other limits; the
file holds names only, at most 40.

### FR-27 - Limits never follow a program to the front
On every tick, any limit the guardian holds on the foreground program (and
programs of the same name) is lifted.
**Acceptance:** within one tick of a focus change the program has its original
priority, affinity, disk and memory priority, and is out of efficiency mode.

### FR-28 - User protected list
Names in `%ProgramData%\PCGuardian\protected.txt` (one per line, re-read every
10 minutes) are never trimmed, lowered or throttled.
**Acceptance:** a listed program never appears in a trim or calm log line.

### FR-29 - The guardian cannot be starved
The guardian runs at Normal while the PC is calm, and at AboveNormal while
processor use is 75% or more, memory is critical, the foreground is slow, a
window is hung, or for 10 minutes after a stall. (BelowNormal let a sudden
100% spike starve it for 8-24 s, so a stall was only seen once it was over.)
**Acceptance:** the priority follows the state within one tick.

### FR-30 - Idle helpers
A helper process on the built-in list or in `idle-helpers.txt` is ended when its
program is not open, it has no window, it is not spared, and it used under
0.5 s of processor time since the look a minute earlier.
**Acceptance:** a helper whose program is open, or that is working, is never
ended; ending needs two looks a minute apart.

### FR-31 - Update notice and installation
When the PC has been idle for a minute, memory is neither critical nor in an
emergency, and the last check was at least six hours ago, the guardian asks
GitHub's public release feed for the newest published release. (Tight memory
does not block the check: on a 4 GB PC it is the normal state, and blocking on
it meant the check could never run.) If that release is newer than the running
version, the tray menu shows *Update to X now* at once, and the user is told
once, as soon as they are back at the PC (input within the last 30 s): the check
runs while they are away, and a notice shown to an empty room is a notice lost.
The notice is a pop-up that says *click to update*: one click on it starts
the same download, check and install as the menu item.

Automatic updates (BL-1) are the default. The setup's welcome page has a tick
box, *Install PotatoGuard updates automatically* (on), passed to `install.ps1`
as `-AutoUpdates` or `-ManualUpdates`; off leaves a `manual-updates` marker
beside the log, and a silent update passes neither and keeps the choice. The
tray item *Install updates automatically* switches it. While it is on, a newer
release is installed with no click, once per session, only while the user has
been away 5 minutes, memory is not critical or in an emergency and no program
is hung, through the same download and checks. The pop-ups are left out; the
new guardian says *PotatoGuard updated to X* when the user is back. A failed
step runs nothing and falls back to the click-to-update notice; the release
page is never opened on its own.
Requests carry a 10 s timeout and no progress display, which in PowerShell 5.1
slows a download many times over.

Choosing that item downloads the release's `PotatoGuard-Setup.exe` from this
repository into `%LOCALAPPDATA%\PotatoGuard\update`, checks it against the byte
size and the SHA-256 that the release reports for that asset, and only then runs
it silently as `/S -NoAdminPart`. The setup replaces the guardian, restarts the
scheduled task, and the new version takes over without a reboot and without an
administrator prompt. If the download fails, or the size or the hash is wrong,
nothing is run: the file is deleted, the user is told, and the release page
opens so the decision stays theirs.
**Acceptance:** no request is made while memory is critical or the process
scan was slow; the notice is shown only while the user is present; an offline PC, a rate limit, a refusal or a tag that cannot be read is
silent and retried later; each new version is announced once, and the notice
survives a restart; a downloaded file is never executed unless size and SHA-256
both match the release; no installation happens without the user's click unless
automatic updates are on; the
update never requests elevation; the files under `%ProgramData%\PCGuardian`,
`protected.txt` and the user's log and journal survive the update; the only
addresses ever contacted are this repository's release feed and its release
asset, and the only data sent is the guardian's own version.

### FR-32 - What Windows itself holds
The programs in session 0 (Defender, Office ClickToRun, services) hold a large
part of the memory of a busy PC, and an unelevated program cannot release it.
The guardian measures that total from the tick's own process snapshot once a
minute. From 350 MB the tray menu shows *Free X MB held by Windows (admin)*.
Choosing it starts `system-relief.ps1` with `Verb RunAs`, which empties the
working sets of at most twelve session-0 programs of 40 MB or more and never
touches a system-critical name. It closes nothing and changes no setting.
Declining the Windows prompt changes nothing and is logged once.
**Acceptance:** nothing is ever started without a click; no elevation prompt
appears on its own; the critical list is never trimmed; the item appears and
disappears with the measurement.

### FR-33 - Rollback and signature
The installer stages and checks every file before it stops the running guardian,
keeps the previous files in `previous\`, and, after starting the new version,
waits up to 120 s (a slow PC can take a minute to start it) for a heartbeat later than the start.
When `previous\` was left by an elevated install and is owned by Administrators,
a normal install cannot replace it; the backup then goes to a fresh
`previous-<yyyyMMddHHmmss>\` of its own, older backups it owns are removed, and
a rollback uses the newest backup that holds a guardian (`Get-PreviousDir`). If none arrives it
restores the previous files, starts them, logs the rollback and reports failure.
Releases may be signed: `make-installer.ps1 -CertThumbprint` signs the setup, and
`$PINNED_THUMBPRINT` in the guardian makes a setup that is not validly signed by
that certificate a rejection, exactly like a size or hash mismatch.
**Acceptance:** a failed copy leaves the old install running and registered; a
new version that reports no heartbeat is replaced by the previous one; while a
thumbprint is pinned, an unsigned or differently signed setup is never executed;
with no thumbprint the published size and SHA-256 remain the whole test.

### FR-34 - Weekly self-report
Counters the loop already keeps (release passes, MB released, times background
programs were stepped down, times a program was left alone after taking its
memory back) and the cost of the last 240 ticks become a plain-text report every
seven days, written to the log and appended to `report.txt`. The tray menu opens
it.
**Acceptance:** the report appears once a week and at no other time; it is
built from existing counters and sends nothing; the counters reset after it; a
quiet week still produces a readable report.

### FR-35 - Disk storm
Disk busy is sampled every 10 s from the LogicalDisk `% Idle Time` performance
counter, never on a tick that already ran long. The counter is built on a
background thread, because starting the performance provider costs seconds
(measured 5.4 s) and the CIM equivalent cost 300 ms on every call; a sample
costs nothing once it exists, and returns nothing at all until it does. Two consecutive samples at 90% or more suspend
memory releases, idle reclamation and the rescue ladder's trims, because each
queues behind the disk it is meant to relieve; an emergency still acts. While
suspended, the busiest program is named at most once every ten minutes and only
while the user is away.
**Acceptance:** no release, idle pass or update check runs while suspended; the
diagnostic costs at most one WMI query per ten minutes; a missing counter
disables the feature silently and is not retried; an emergency overrides the
suspension.

### FR-36 - Complete removal
`uninstall.ps1` stops every process of the program, unregisters its scheduled
tasks, removes its shortcuts, restores the administrator part's changes (service
start types, disabled tasks, registry values) and starts the services that were
running before, switches Bluetooth back on if the guardian switched it off, and
deletes `%ProgramData%\PCGuardian`, `%LOCALAPPDATA%\PotatoGuard` and
`%ProgramFiles%\PCGuardian`. It then checks each of those places and reports
anything left instead of claiming success.
**Acceptance:** after a normal uninstall none of the three folders, either user
task or the shortcut exists; the administrator changes are undone and services
that were running before are running again; a refused approval is reported as
residue, never passed over; `-DryRun` prints the plan and changes nothing;
`-KeepData` keeps only the data folder.

### FR-37 - Foresight: learned program footprints
Once a minute the guardian adds up the memory each program name holds and
learns its footprint: a new high is taken at once, an old high fades by 0.5%
per minute the program is seen below it. Names that reach 150 MB are kept (at
most 300, largest first) in `footprints.txt`, written atomically every 10
minutes. When a known program starts a new process or comes to the front, the
memory it is still expected to take is its footprint minus what it holds now.
If free memory minus that need would fall below the tight floor, the guardian
treats the next 60 s as *heading for a shortage* and releases idle programs
at once, before the program has asked for the memory.
**Acceptance:** footprint rule and need rule are pure functions under test; a
foreseen shortage is logged once per program per 2 minutes with the program,
its footprint and free memory; an unreadable file starts empty.

### FR-38 - Foresight: daily rhythm
Each hour of the week (168 slots) learns the share of its minutes spent under
memory pressure (tight, critical, emergency or a stall; not *heading*, which
expectation itself widens), smoothed as
0.7 old + 0.3 new, once the hour had at least 20 observed minutes. The table
lives in `rhythm.txt`. When the current slot or the slot 15 minutes ahead
holds 0.15 or more, the guardian *expects pressure*: it looks 240 s ahead
instead of 120 s, counts free memory below 2.8 x the tight floor as heading
instead of 2.2 x, and ticks at most every 4 s (8 s while idle).
**Acceptance:** slot, smoothing and busy rules are pure functions under test;
entering and leaving expectation is logged once each.

### FR-39 - Foresight: fast trend
Next to the 60 s trend of FR-2, a 15 s trend is taken from the same samples;
the worse of the two decides the horizon, so a sudden fall is seen within
seconds instead of being averaged away.
**Acceptance:** with a flat minute followed by a steep 15 s fall, the fast
trend reads the steep fall and the 60 s trend reads a smaller one.

### FR-40 - Lag inside a program's windows
Every tick the guardian times the message round trip of the window in front
and of the window under the pointer when that is another window (a panel, a
popup, another program). 100 ms or a timeout is lag. Lag in front gives the
FR-24 relief at once; lag under the pointer lifts that program's limits
(FR-27) and raises it to AboveNormal until its window answers again.
**Acceptance:** `Test-UiSlow` under test; a raised program is put back when the
window under the pointer answers in time.

### FR-41 - Temporary files
Once a day, while the user has been away 5 minutes and the disk is calm, files
in the user's temp folder last written 3 or more days ago are deleted, then
empty folders of that age. Links and junctions are never followed or deleted,
nothing outside that folder is touched, a file in use is skipped, and a pass
stops after 2 s. The count and size are logged.
**Acceptance:** `Test-TempDeletable` under test; no path outside
`GetTempPath()` is ever deleted.

### FR-42 - The pointer always answers
A touchpad or mouse move passes every low-level mouse hook before the pointer
moves; touch input does not. A starved background program holding such a hook
made the pointer lag, jump or vanish while touch still worked (1.6.2). So:
no program is ever put in the Idle priority class; the touchpad, pen and HID
driver hosts (`WUDFHost`, Synaptics, ELAN, Alps, Dell helpers) are never
trimmed, lowered or throttled; and while the user has used the PC within 5 s
and the processor is at 95%+ or the guardian woke 1.5 s+ late, efficiency mode
and core limits are lifted from every background program at once and none are
set for the next 2 minutes (logged at most once a minute).
**Acceptance:** `Test-PointerAtRisk` under test; no `PriorityClass = 'Idle'`
in the guardian; `WUDFHost` on the never-touch list.

### FR-43 - Pointer lag, measured
The guardian keeps a low-level mouse hook on a thread of its own at the top
priority. Windows stamps each mouse and touchpad move with the time it
happened; the hook, installed last and so called first, counts the moves and
those that reached it 100 ms or more late, and the worst wait. Touch, pen and
injected moves are not counted. Each tick the counts are judged: under 5 moves
is no verdict; 3+ late moves that are 10%+ of all, or 2+ late with one of
500 ms+, is lag. Lag runs the FR-42 pointer rescue at once; lag on the next tick
as well lifts every background limit. Three late moves end the guardian's sleep
early. The hook never blocks, is re-installed every minute in case Windows
dropped it, its code is touched after the guardian trims itself, and a file
named `no-pointer-watch` beside the log turns it off.

**Off by default since 1.9.1 (BL-11).** Every mouse and touchpad move waits for
every low-level hook before the pointer moves, and this hook lives in a busy
.NET process that pauses for garbage collection, runs multi-second ticks and
trims its own memory. On 2026-12-14 the pointer lagged with the processor at
30% and no paging, while touch still worked: the measuring hook was itself a
cause of the lag it measured. The hook now runs only when a file named
`pointer-watch` is beside the log; without it the FR-42 rescue is driven by
processor load and late wake-ups (`Test-PointerAtRisk`), which add nothing to
the pointer's path.
**Acceptance:** `Get-PointerVerdict` under test; a live check with a slow hook
counts the late moves and with no hook counts none.

### FR-44 - Learned triggers
While the user is present (input within 10 s), each tick adds one sample
(two for a strong lag: a pointer wait of 500 ms+ or a stall) to a
processor bucket (5% steps) and a free-memory bucket (100 MB steps), marked if
lag was felt: the measured pointer (FR-43), the window in front (FR-40) or a
stall. The pointer-rescue processor level becomes the lowest bucket from 60%
with 8+ samples and a quarter or more felt as lag, kept within 75..95%. The
"tight" memory level becomes the highest bucket with the same proof, kept
within the default and 1.5 times it.
**Acceptance:** `Get-LearnedCpuTrigger`, `Get-LearnedFreeTrigger` under test.

### FR-45 - Fixes scored by results
Every fix taken while lag is fresh (pointer rescue, lifting every limit,
releasing memory, stepping background down) is judged 10 s later: it worked if
no lag was felt after its first 2 s. Score = (worked + 1) / (tries + 2). Once
lifting every limit has 3+ tries and scores 0.15 above the pointer rescue, it
is used first.
**Acceptance:** `Get-FixScore`, `Test-PreferLiftAll` under test.

### FR-46 - Learned culprits
For each program held back while the user is present, the guardian counts the
ticks and those with lag. A program whose lag rate is 0.2 or more above the
average, over 5+ samples, is held back gently from then on: priority and disk
priority only, never efficiency mode or off a core.
**Acceptance:** `Get-Blame` under test.

### FR-47 - The user's programs
Time in front is counted per program. Time counts while input came within 60 s. The five with 15+ minutes (fading) are
treated as the user's: held back gently (FR-46) and never released from memory
except by a deep (emergency) pass.
**Acceptance:** `Get-Favourites` under test.

### FR-48 - Acting before lag
Every 10 s while present the state (processor in 20% steps, free memory in
250 MB steps, program in front) is noted, and marked if lag follows within a
minute. A state with 5+ samples, half or more followed by lag, starts the
memory relief (when free memory is under 1.5 times the tight level) and steps
background programs down (at 50%+ processor) for 30 s, logged at most every
5 minutes.
**Acceptance:** `Get-StateKey`, `Test-StateRisky` under test.

### FR-49 - What was learned, in plain words
The tray item *What PotatoGuard learned* writes `learned.txt` and opens it; the
weekly report (FR-34) carries the same lines. *Forget what was learned* starts
from nothing. All counts live in `brain.json` beside the log, are saved every
5 minutes and fade 10% a day; uninstall removes them with the folder.
**Acceptance:** `Get-BrainSummary` names the triggers and the default they
replaced.

### FR-50 - A small learning model
A logistic regression of 8 weights, trained online without any library: from
the processor, free memory share, commit, programs held back (up to 5), the
hour (as a circle) and lag in the last minute (including a lag felt on the
current tick), it gives the chance of lag in
the next 30 s. Every 5 s while present a moment is noted; 30 s later it is
labelled (lag or not) and one gradient step is taken (rate 0.05, lag weighted
4 times, light L2). After 150 moments, a 60%+ chance starts the FR-48 early
relief. Weights live in `brain.json` and are kept across restarts.
**Acceptance:** `Get-LagFeatures`, `Get-LagProbability`, `Step-Model`,
`Test-ModelWarns` under test; trained on busy versus calm moments it gives
the first over 80% and the second under 20%.

### FR-51 - Naming the program behind pointer lag
The guardian notes when each program starts being held back. Measured pointer
lag (FR-43) within 60 s of that names the newest such program in the log as
the likely cause, adds three lag samples to its blame, and from its second
naming holds it back gently at once (FR-46). While that named cause is still
held back and no more than 60 s has passed since it was last named, a further
pointer lag stays with it instead of blaming whichever other program was held
next; the log then says the lag came again while it is still held back. Once
the cause is released, the next lag names the newest program held before it.
A lag with a named cause is not counted against the other programs held back
at the time.
**Acceptance:** `Get-LikelyCause` under test; a replay on a real `brain.json`
names only the program held back just before the lag; a repeat lag while that
program is still held names it again and clears nothing.

### FR-52 - The learning file is safe
`brain.json` is written to a temporary file and moved into place in one step,
so a crash mid-save leaves the last good file. On load, a value that is not a
finite number (text, null, true/false, a list, NaN) is dropped: the entry it
belongs to (`fix`, `blame`, `sig`, `fav`, `cause`) is discarded, a damaged
weight, sample, `wn` or `day` falls back to its default, and the rest of the
file still loads. A file that cannot be parsed or is not a JSON object at all
is moved to `brain.json.bad`, logged, and learning starts again from nothing.

### FR-53 - No release that only comes back
A program that takes back most of what was released from it is in use, however
small the amount: regaining at least 75% of the release (and at least 16 MB)
by the next look counts as taking it back, as does regaining 150 MB. Releasing
it again would only make it read the same pages back from the disk, which is
the stall the guardian exists to prevent.
**Acceptance:** `Test-TookBack` under test: 40 MB released and 35 MB regained
is taken back; 40 MB released and 10 MB regained is not; 150 MB regrowth always is.

### FR-54 - A real shortage is named, not churned
When memory has been critical or emergency for 3 minutes and the releases in
that time have not raised free memory by at least a quarter of what they
released (and 150 MB), the programs simply need more memory than the PC has.
The guardian then knows that its release is futile and, until free memory has
been above the critical floor for 2 minutes:
- releases only from programs that are doing nothing, at a quarter of the pace;
- the rescue ladder releases nothing while the user is present;
- closes idle helpers at once (FR-30) and keeps background memory priority low;
- tells the user once per 15 minutes, in plain words, that the PC needs more
  memory than it has and which program to close, biggest first, with how many
  MB that would give back;
- journals `shortage` once when it starts, with the programs that hold most.
No program is closed automatically (SR-1).
**Acceptance:** `Get-ShortageVerdict` under test: 3 minutes of 40 MB releases
with no gain is a shortage; releases that raise free memory are not; under
3 minutes is not.

### FR-55 - Clean hand-over on upgrade
(The guardian also checks for the stop request every second while it sleeps,
so a hand-over takes about a second, not a whole tick.)

The live guardian runs elevated, so a normal installer can neither read its
command line nor stop it. The hand-over therefore does not depend on either:
- the guardian writes `running.txt` (its process id and version) when it starts,
  and leaves at its next tick, tray icon removed, when `stop.request` is newer
  than its own start;
- the installer and the uninstaller write `stop.request` and wait up to 20 s
  for the single-instance lock to be free; a guardian older than 1.9.1, which
  does not read the request, is then stopped by an elevated step (one Windows
  consent prompt);
- the installer counts the new version as started only when the heartbeat is
  fresh **and** `running.txt` names the new version, so the old guardian's
  heartbeat can never pass for the new one;
- an installer without administrator rights keeps an elevated sign-in task as
  it is instead of replacing it with a limited one.
**Acceptance:** `Test-GuardianBeat` under test: a fresh heartbeat with the old
version in `running.txt` is not the new version; with the new version it is.
Found on 2026-12-14: a normal-rights upgrade to 1.9.1 reported success while
1.9.0 kept running.

### FR-56 - Your list never outranks the pointer
A program on the user's protected list (FR-28) is still never trimmed, put in
efficiency mode, kept off a core or throttled. But when it is in the
background, holds half the processor or more for two looks 5 s apart, and the
processor is at 85% or more, it is lowered to BelowNormal so the pointer and
the program in front go first. It keeps every idle cycle, so a long build or
test run still finishes. Its priority is restored as soon as it comes to the
front, falls below a quarter of the processor, or the processor falls to 60%.
The system never-touch list (FR-42) is never lowered.
Found on 2026-12-14: a protected `python` test run held 73% of a 4-core PC for
over 20 minutes and the pointer lagged throughout.
**Acceptance:** `Test-KeptYields` under test: 0.73 of the processor at 90% in
the background yields; in front it does not; at 70% processor it does not;
0.3 of the processor does not.

### FR-57 - Touchpad revive
A touchpad whose driver gets stuck makes the pointer hang in one place and then
jump, while the touch screen and the rest of the PC work normally. Restarting
the touchpad device cured it on 2026-12-14. The guardian watches for this
without standing in the pointer's path: it reads the pointing devices' raw
input (a copy Windows posts on the side, not a hook) on a thread of its own and
compares it with where the pointer is. Two signs count:
- **stall:** the touchpad keeps sending movement for 1.5 s or more while the
  pointer does not move (not counted while the pointer is hidden, confined to
  part of the screen, or against a screen edge);
- **burst:** after 0.5 s or more of silence, 12 or more movement reports arrive
  within 50 ms: movement the touchpad held back and then delivered at once.
Two stalls, or three bursts, within a minute from the touchpad (not an external
mouse) restart the touchpad device (its I2C or USB parent) with `pnputil
/restart-device`. At most once per 10 minutes and three times an hour; if it
still freezes after that, the user is told once per 6 hours that the touchpad
keeps freezing and to update its driver or clean and dry the pad. Every restart
is journalled as `touchpad`. A guardian without administrator rights cannot
restart a device: it says so once. A file named `no-touchpad-revive` beside the
log turns this off.
**Acceptance:** `Test-TouchpadRestart` and `ConvertFrom-RawDeviceName` under
test: two stalls in a minute restart; one does not; three bursts restart; a
restart 5 minutes ago means wait; three restarts in the hour means give up.

### FR-58 - Nothing a normal account can change runs as administrator
The live guardian runs elevated. Until 1.9.2 its scripts, launchers and
rollback backups sat in `%ProgramData%\PCGuardian`, where any normal account
could create and change files; updates were downloaded to the user's own
folder before being run elevated; two tray items ran scripts from the user's
folder elevated, with no prompt because the guardian was already elevated; and
its PowerShell loaded modules from the user's Documents first. Any program
running as the user could therefore become administrator silently. Now:
- the folder and everything in it belong to Administrators, with no inherited
  rights; Users may read and run, and may write only `watchdog.log` and
  `watchdog-restart.txt`, which the normal-rights watchdog keeps
  (`Protect-GuardianDir`). The installer does this after the copy, and an
  elevated guardian checks it at every start and repairs it (`Test-GuardianDirOpen`),
  so an existing install is closed without a reinstall;
- the installer asks for administrator approval itself; if it is refused and
  the installed guardian runs elevated, nothing is changed. On a PC without an
  elevated guardian it goes on and installs one that runs with normal rights;
- updates are downloaded to `update\` inside the protected folder;
- the installer and the tray's administrator items run only the copies in the
  protected folder (`install-admin.ps1` and `guardian-admin.ps1` are installed
  there; the installer elevates the protected `install-admin.ps1`, not the one
  in the user-writable setup package); the start check covers every protected
  script, not just the guardian;
- the guardian sets its module path to the system folders only.
**Acceptance:** `Test-AclOpen` under test: Users with Modify is open, Users with
ReadAndExecute is not, a non-admin owner is open; live, a normal account cannot
write `guardian.ps1` after install or after an elevated guardian start.

## 6. Safety requirements

- **SR-1** Never terminate a user application, except the shell per FR-10 and a
  program confirmed hung per FR-9, and that one only on the user's click.
  Idle helper processes per FR-30 are not user applications.
- **SR-2** The live guardian never changes a system setting or registry value.
- **SR-3** Every admin change is recorded first and is reversible.
- **SR-4** The live guardian never requests elevation on its own. The two tray
  items that need an administrator (FR-32) end in a Windows consent prompt the
  user can refuse, and a refusal changes nothing.
- **SR-5** Protected processes are never trimmed, lowered or throttled.
- **SR-6** All actions are idempotent, so repeated passes are harmless.
- **SR-7** No telemetry, and no personal data leaves the PC. The only outbound
  requests are the public release feed of FR-31 and, on the user's click, that
  release's setup file from this repository. They carry nothing but the
  guardian's own version, and nothing is ever executed that has not first been
  matched against the size and SHA-256 the release publishes, and, where a
  certificate thumbprint is pinned, against that certificate (FR-33).
- **SR-8** Internal maps are pruned when processes exit; memory cannot grow.
- **SR-9** Logs and journal rotate at 200 KB.
- **SR-10** Processes with the same name as the foreground program are
  protected along with it.
- **SR-11** The installer never leaves the guardian stopped: a failed copy
  puts the previous files back and re-enables both scheduled tasks, and a new version that reports no heartbeat is rolled back.
- **SR-12** No administrator action is taken without a click and a Windows
  consent prompt; a refusal changes nothing and is logged once.
- **SR-13** Removing the program restores the PC: no folder, task, shortcut,
  service start type or running state, registry value or radio state that
  PotatoGuard changed is left behind, and the uninstaller checks that instead
  of assuming it.
- **SR-14** Nothing a normal account can change runs as administrator (FR-58).

## 7. Performance budget

| ID | Budget |
| --- | --- |
| PB-1 | Idle CPU below 1% of one core |
| PB-2 | One `Get-Process` enumeration per tick |
| PB-3 | Guardian working set below 90 MB |
| PB-4 | Tick work below 120 ms with 250 processes |
| PB-5 | No work at all between idle ticks except memory/CPU sampling, and the six-hourly update check while idle |
| PB-6 | Trim work per pass is time-bounded (150 ms; 300 ms ladder; 1.2 s rescue) |
| PB-7 | Hang checks never block: `IsHungAppWindow`, never `Process.Responding` |
| PB-8 | Per-process CPU sampling is limited to the 40 largest background programs and bounded at 400 ms per pass |
| PB-9 | Disk sampling at most every 10 s, skipped on a tick that already took 250 ms, and free once the counter exists: it is built on a background thread, never on the loop |
| PB-10 | The busiest-program query at most once per 10 minutes, only during a storm and only while the user is away |
| PB-11 | The weekly report is built from counters already kept; one integer per tick is the whole added cost |
| PB-12 | The session-0 measurement runs at most once a minute, from the snapshot the tick already has |
| PB-13 | Foresight adds one pass over the snapshot's ids per tick, one per-name sum per minute (skipped on a slow tick), and one small file write per 10 minutes and per hour |

## 8. Verification plan

| ID | Check | Method |
| --- | --- | --- |
| V-1 | Every script parses | `[Parser]::ParseFile` on all `.ps1` |
| V-2 | Embedded C# compiles | `Add-Type` in a smoke harness |
| V-3 | Functions and maths | harness loads the guardian preamble, runs `Get-Trend`, `Check-Growth`, `Trim-Background` on synthetic data, measures tick cost |
| V-4 | One-shot rescue works | run `guardian.ps1 -Rescue`, inspect notice path, journal and exit |
| V-5 | Install state | task states, running process, fresh heartbeat, installed file hashes |
| V-6 | Journal format | every line parses as JSON with required fields |
| V-7 | Rules and maths (backoff, pressure classes, trend, fast trend, footprints, rhythm, update trust, report) | `tests/guardian.tests.ps1` |
| V-8 | Installer safety (heartbeat check, rollback copy) | `tests/guardian.tests.ps1` |
| V-9 | Version and spec consistency | `tests/guardian.tests.ps1` |
| V-10 | Build and tests on a clean machine | `.github/workflows/ci.yml` |
| V-11 | Uninstall removes everything and changes nothing in a dry run | `tests/guardian.tests.ps1`, `uninstall.ps1 -DryRun` |

## 9. Traceability

| Requirement | Implementation |
| --- | --- |
| FR-1 | `install.ps1` task settings (`-RestartCount`), mutex in `guardian.ps1` |
| FR-2 | `Get-Trend`, `Get-CommitTrend`, forecast block in main loop |
| FR-3 | threshold block at startup |
| FR-4 | `Trim-Background` |
| FR-5 | `Check-Growth` |
| FR-6 | `Calm-Background` (largest 40, 400 ms budget, 10 s cooldown), `PCG.Eco` |
| FR-7 | `Boost-Front`, `Unboost-Front`, `Clear-Eco` |
| FR-8 | `Check-Runaways` (largest 40, 400 ms budget) |
| FR-9 | `Check-Hung` |
| FR-10 | `Check-Shell` |
| FR-11 | stall detector + `Invoke-RescueLevel`, `Get-RescuePlan` |
| FR-40 | `PCG.UiProbe`, `Test-UiSlow`, `$script:uiBoost`, early-warning block |
| FR-41 | `Clean-Temp`, `Test-TempDeletable`, temp block in main loop, `temp-clean.txt` |
| FR-43 | `PointerWatch` (hook thread), `Get-PointerVerdict`, pointer block and sleep break in main loop, `no-pointer-watch` |
| FR-44..49 | learning block (`Load-Brain`, `Update-Brain`, `Apply-Brain`, `Fade-Brain`, `Save-Brain`, `Get-BrainSummary`, `Test-Gentle`), `brain.json`, `learned.txt` |
| FR-58 | `Test-AclOpen`, `Get-AclRules`, `Test-GuardianDirOpen`, `Protect-GuardianDir`, installer self-elevation |
| FR-57 | `TouchWatch` (raw input thread), `Test-TouchpadRestart`, `ConvertFrom-RawDeviceName`, `Restart-Touchpad` |
| FR-56 | `Test-KeptYields`, `Step-KeptYield`, `$script:keptLow` |
| FR-55 | `Test-GuardianBeat`, `Stop-Guardian`, `stop.request`, `running.txt` |
| FR-53..54 | `Test-TookBack`, `Get-ShortageVerdict`, `$script:shortage` |
| FR-50..52 | `Get-LagFeatures`, `Get-LagProbability`, `Step-Model`, `Test-ModelWarns`, `Get-LikelyCause`, `$script:heldAt`, `$script:lastCause`, `Get-BrainCount`, `Load-Brain`/`Save-Brain` recovery |
| FR-42 | `$never` pointer path, `Test-PointerSafe`, `Test-PointerAtRisk`, `Rescue-Pointer`, pointer block in main loop |
| FR-12 | `param(-Rescue)`, `Invoke-Rescue`, `rescue.vbs` |
| FR-13 | `Write-Journal` |
| FR-14 | heartbeat block, `watchdog.ps1`, `watchdog.vbs` |
| FR-15 | idle block |
| FR-16 | `Check-Autostart` |
| FR-17 | disk block |
| FR-18 | Bluetooth block |
| FR-19 | pace block |
| FR-20 | `Get-ProcessList` reuse, self priority/trim |
| FR-21 | `guardian-admin.ps1` state file, `-List`, `-Undo` |
| FR-22 | `$services`, `$tasks`, `$reg` lists |
| FR-23 | `Initialize-Tray`, `$script:rescueRequested`, `DoEvents` sleep, `make-icon.ps1` |
| FR-9 (diagnosis) | `PCG.HungPairs`, `PCG.WaitsOn`, `Help-Stuck`, `$script:troubled` |
| FR-24 | `PCG.FrontAnswers`, early-warning block in main loop |
| FR-25 | `PCG.MemPriority`, `Lower-MemPriority`, `Restore-MemPriority`, `Trim-Background -coldOnly` |
| FR-26 | `Limit-Cores`, `Restore-Cores`, `Note-Offence`, `$hogs` |
| FR-27 | `Release-Program`, front block in main loop |
| FR-28 | `Update-Spare`, `$spare` |
| FR-29 | self-priority block in main loop |
| FR-30 | `Close-IdleHelpers`, `Load-Helpers`, `$idleHelpers` |
| FR-31 | `Get-NewestRelease`, `Test-UpdateNewer`, update block in main loop |
| FR-32 | `Get-SystemLoad`, tray relief item, `Start-SystemRelief`, `system-relief.ps1` |
| FR-33 | `Test-GuardianBeat`, `Restore-Previous` in `install.ps1`; `PINNED_THUMBPRINT`, `Test-PackageTrust`; `-CertThumbprint` in `make-installer.ps1` |
| FR-34 | `$stats`, `$script:tickMs`, `Format-Report`, `Roll-Week`, `report.txt` |
| FR-35 | `Get-DiskBusy`, `Get-TopIo`, disk block in main loop, `$script:ioStorm` |
| FR-37 | `Get-Footprint`, `Get-ForeseenNeed`, `Load-Footprints`, `Save-Footprints`, foresight block in main loop, `footprints.txt` |
| FR-38 | `Get-RhythmSlot`, `Get-RhythmValue`, `Test-RhythmBusy`, rhythm block in main loop, `rhythm.txt` |
| FR-39 | `Get-Trend -window`, trend block in main loop |
| FR-36 | `uninstall.ps1` (processes, tasks, shortcuts, folders, verification), `guardian-admin.ps1 -Undo` (start types, running services, registry), `bt-off.txt` |

## 9a. Repository layout

| Folder | Holds |
| --- | --- |
| `src\` | what runs on the PC: `guardian.ps1`, `guardian-admin.ps1`, `watchdog.ps1`, `system-relief.ps1` and the three `.vbs` launchers |
| `install\` | `install.ps1`, `install-admin.ps1`, `uninstall.ps1` |
| `tools\` | `make-installer.ps1`, `make-icon.ps1`, `selftest.ps1` |
| `assets\` | `potatoguard.ico`, `potatoguard.png` |
| `docs\` | this specification |
| `tests\` | the test suite, run by CI and by hand |
| `.github\` | the CI workflow |
| `dist\` | build output, not tracked |

The setup package is flat: every file is unpacked side by side.

## 10. Versioning

Spec and code move together. A change in behaviour requires a spec change and
a changelog entry. Current: **1.9.6**.

## 11. Backlog

Done in 1.8.0: BL-1 (FR-31 automatic updates), BL-2 (FR-44), BL-3 (FR-45),
BL-4 (FR-46), BL-5 (FR-47), BL-6 (FR-48), BL-7 (FR-49).

Done in 1.9.1: BL-8 (FR-53, FR-54), BL-9 (FR-55), BL-10 (FR-56), BL-11 (FR-43 hook off by default), BL-12 (FR-57), BL-13 (FR-33 backup when previous\ is not ours).

Done in 1.9.2: BL-14 (FR-58, SR-14). Found on a real 8 GB PC on 2026-12-14:
an hour at critical, 12.8 GB "released" 40 MB at a time and taken straight
back, pointer lagging throughout. Nothing is open.
