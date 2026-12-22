# Changelog

## 1.9.6 - 2026-12-22

- **A repeat pointer lag stays with the program that caused it (FR-51).** Naming
  a cause removed it from the held-at table, so the next lag of the same hold
  blamed whichever other program had been held since — a bystander. While the
  named cause is still held back (within 60 s of its last naming), further
  pointer lags are counted against it, the log says the lag came again while it
  is still held back, and once it is released the next lag names the program
  actually held.
- **A damaged `brain.json` no longer stops learning silently (FR-52).** One
  non-numeric value (text, null, a list, NaN) threw inside `Update-Brain` on
  every tick, so the learning step died for good at the next restart. Load now
  drops only the damaged entry, resets damaged sample/weight arrays and `wn`
  to their defaults, keeps the rest of the file, and sets a file that is not a
  JSON object aside as `brain.json.bad`. Saves are written to a temporary file
  and moved into place, so a crash mid-save keeps the last good file.
- **The learning model sees the moment it is in (FR-50).** "Lag in the last
  minute" excluded the tick the lag was felt on, so the model never learned
  from the one moment it most needs; it now includes it.
- **What PotatoGuard learned no longer lists a program twice (FR-49).** A
  favourite is held back gently too, so it appeared under both "Held back
  gently" and "Treated as yours"; the gentle line now excludes favourites,
  both lines are sorted, and the favourites line says it is held back gently
  and never trimmed except in an emergency.
- **The tray's hint about learned causes counts efficiency mode.** A program
  held only in efficiency mode was missing from the "held back" set used when
  a pointer lag is explained; `ecoSet` is now included.
- **Forget what was learned clears the named cause** (and the model's last
  chance) so a fresh brain cannot blame a program from before the reset.
- Comments corrected: the tight-memory trigger needs 8+ samples (not 20+) and
  the culprit blame rate starts at 5 samples (not 10).

## 1.9.5 - 2026-12-22

- **The installer elevates the protected administrator script (FR-58).** It
  used to start `install-admin.ps1` from the setup package under
  `%LOCALAPPDATA%`, which a normal account can change, and that script copied
  `guardian-admin.ps1` from beside itself into the SYSTEM task. Both are now
  installed into the protected folder first, and the installer runs the
  protected `install-admin.ps1`, which copies the protected
  `guardian-admin.ps1`.
- **The start-of-run ACL check covers every protected script.** It checked
  only `guardian.ps1`, `start.vbs` and `system-relief.ps1`; `watchdog.ps1`,
  `rescue.vbs`, `install-admin.ps1` and `guardian-admin.ps1` could have been
  left writable by a normal account and go unnoticed.
- **Forget what was learned clears the queues too.** The tray reset replaced
  the brain but left 30 s model samples, 60 s state samples and pending fix
  scores queued, which then re-populated the fresh brain.
- **A failed tray build clears the cached tooltip text**, so a rebuilt tray
  gets its tooltip again instead of keeping the short default.
- Clean-up: the unused `Add-Count` helper and `$setupDir` variable are gone,
  the installer's "never needs administrator rights" header and its 60 s
  heartbeat message match the code, and stale comments were corrected.

## 1.9.4 - 2026-12-22

- **Learning runs on every tick again.** 1.9.3's 10 s throttle skipped the whole
  learning step between heavy passes: lag felt on a throttled tick was never
  recorded, so fix scores (FR-45), the learning model's 5 s samples and states
  (FR-48, FR-50), time in front (FR-47) and processor/free-memory samples
  (FR-44) missed up to 9 of every 10 ticks. The throttle is gone; the cost it
  was hiding is removed instead (the blame counters are updated in place:
  13 ms -> 0.6 ms a tick).
- **The tray self-test runs again.** `tools\selftest.ps1` now compiles the
  guardian's C# helper and points its data files at a temp folder, instead of
  failing on `[PCG]` and the real ProgramData paths.
- **A failed tray build leaves nothing half-built.** `Initialize-Tray` clears
  the menu item references with the disposed tray, so `Offer-Restart` cannot
  touch an item that is no longer on a menu.
- **Docs match 1.9.2:** the live guardian runs elevated (FR-58) in the README
  and the spec's architecture table, the administrator part carries the current
  version, and the favourite-programme comment says 15+ minutes as FR-47 does.

## 1.9.3 - 2026-12-17

- **Performance optimizations for low-end systems (4 cores, 8 GB RAM).** Per-tick CPU overhead reduced to meet PB-1 (≤120 ms) and PB-4 (idle CPU <1%): Front-Name and Top-Users now cached once per tick (saves 10+ native calls + repeated sorts); Update-Brain learning work throttled to every ~10 s instead of every tick; modelQueue and sigQueue switched from ArrayList to Queue<T> for O(1) Dequeue; Fade-Brain uses single-pass running sum; auto-vivification bug fixed in pointer-rescue fix table. All functionality preserved (FR-1–58, SR-1–14).

## 1.9.2 - 2026-12-14

- **Nothing a normal account can change runs as administrator.** The guardian
  runs elevated, but its scripts, launchers and backups sat in a folder any
  program running as you could change, updates were downloaded to your own
  folder before being run elevated, and two tray items ran scripts from your
  folder elevated without a prompt. Any program could have used that to become
  administrator silently. The folder now belongs to Administrators, the
  installer asks for approval itself, updates download into the protected
  folder, the tray runs only protected copies, and the guardian loads system
  modules only. An elevated guardian closes an existing install's folder at
  its next start (FR-58, SR-14).

## 1.9.1 - 2026-12-14

- **No more release that only comes back.** A program that takes back most of
  what was released from it is now left alone, however small the amount. 1.9.0
  only noticed this from 150 MB, so on a full 8 GB PC it released 40 MB from
  Firefox every few seconds for an hour (12.8 GB in all), and every release was
  read straight back from the disk. That churn made the pointer lag (FR-53).
- **A real shortage is named, not churned.** When three minutes of releases do
  not raise free memory, the programs need more than the PC has. PotatoGuard
  then stops releasing from working programs, closes idle helpers, and tells
  you once per 15 minutes which program to close and how much that gives back.
  It still never closes one itself (FR-54).
- **Your list never outranks the pointer.** A program on your protected list
  is still never emptied or throttled, but when it holds half the processor
  from the background while the PC is saturated, it steps to BelowNormal so
  the pointer and the window in front go first (FR-56).
- **The pointer is no longer slowed by PotatoGuard's own watcher.** The mouse
  hook that measured pointer lag sat in the path of every move, inside a busy
  PowerShell process. It is now off unless a `pointer-watch` file is present
  (FR-43, BL-11).
- **Touchpad revive.** When the touchpad keeps sending but the pointer stays
  put, or holds movement back and delivers it in one jump, PotatoGuard restarts
  the touchpad device, at most three times an hour, and then tells you if it
  still freezes. It watches through raw input, which is never in the pointer's
  path (FR-57).
- **The rollback backup is always refreshed.** A `previous` folder left by an
  elevated install could not be replaced by a normal install. The backup now
  goes to a fresh folder of its own, and a rollback uses the newest one.
- **Upgrades really replace the running copy.** The guardian runs elevated, so
  a normal installer could not stop it and took the old copy's heartbeat for
  the new one. The installer now asks it to hand over, checks the version that
  answers, and stops an older copy with one consent prompt (FR-55).

## 1.9.0 - 2026-12-12

- **Learns several times faster.** A lesson now needs 8 moments, not 20. A
  frozen pointer or a stall counts double. Time with you at the PC is counted
  properly: on real use, 1.8 took only 70 samples in several hours and saw
  3 minutes of Firefox (FR-44..48).
- **A small learning model.** An 8-number model, trained as you work, learns
  which mixes of processor, memory, held-back programs and hour lead to lag. It
  starts making room once it has seen 150 moments and gives lag a 60% or higher
  chance in the next 30 s (FR-50).
- **Names the program behind pointer lag.** When the pointer lags within a
  minute of a program being held back, the log names that program. From the
  second time it is held back gently. Other programs held back at the same time
  are not blamed (FR-51).
- **Tested on real data.** The learning was replayed on this PC's own learning
  file. That replay found and fixed a program being wrongly blamed. A damaged
  learning file is now kept aside and learning starts again (FR-52).

## 1.8.1 - 2026-12-12

- **No false stall after sleep.** In the first 2 minutes after the PC wakes,
  Windows is still settling, and one slow tick was taken for a stall: a full
  rescue ran that freed nothing, and the learning counted it as lag. Such a
  tick is now only logged (FR-11).

## 1.8.0 - 2026-12-11

PotatoGuard now learns from what you feel on this PC.

- **Its own triggers.** It notes the processor and memory levels where you feel
  lag here, and starts protecting you from there (FR-44).
- **Fixes scored by results.** Every fix is checked 10 s later; the one that
  works best on this PC is used first (FR-45).
- **Learned culprits.** Programs that are followed by lag whenever they are
  held back hard are held back gently from then on (FR-46).
- **Your programs.** The programs you use most are never released from memory
  except in an emergency and never held back hard (FR-47).
- **Acting before lag.** States that usually come before lag are remembered;
  when one returns, room is made first (FR-48).
- **Explains itself.** Tray: *What PotatoGuard learned* and *Forget what was
  learned*; the weekly report says the same. Lessons fade 10% a day (FR-49).
- **Automatic updates.** The setup has a tick box, *Install PotatoGuard updates
  automatically* (on). New versions then install while you are away, after the
  same checks, and it tells you when you are back. Switch it in the tray
  (FR-31).

## 1.7.0 - 2026-12-11

- **PotatoGuard now measures pointer lag itself.** A tiny mouse sensor on a
  top-priority thread times how late each mouse and touchpad move reaches
  Windows. When moves arrive 100 ms or more late, the pointer rescue runs at
  once; if the lag continues, every background limit is lifted. The guardian
  wakes early instead of waiting for its next check. Touch and pen input are
  not counted. Turn it off with a file named `no-pointer-watch` beside the log
  (FR-43).

## 1.6.3 - 2026-12-11

- **The mouse and touchpad pointer no longer lags, jumps or disappears.** Under
  heavy load PotatoGuard dropped busy background programs to the Idle priority
  class, efficiency mode and off the first core. A program holding a low-level
  mouse hook then answered late, and Windows waits on it for every pointer
  move, while the touch screen (which skips those hooks) still worked. Now no
  program is ever put at Idle priority, touchpad and HID driver hosts
  (`WUDFHost`, Synaptics, ELAN, Alps, Dell) are never touched, and a new pointer
  rescue lifts efficiency mode and core limits at once whenever you are using
  the PC while it strains (FR-42).
- **One click to update.** When a new version is out, the pop-up now says
  *click to update*; clicking it downloads, verifies and installs the new
  version by itself (FR-31).

## 1.6.2 - 2026-12-08

Same behaviour as 1.6.1, under a version number of its own.

- **The fixed setup can now be told apart by version.** The 1.6.1 setup was
  rebuilt and uploaded over the releases already published, so a download could
  not be distinguished from the earlier, broken build except by its hash. 1.6.2
  is that same guardian and installer re-issued, and the version it reports
  identifies it: the setup asks for administrator once, the guardian's sign-in
  task runs at `RunLevel Highest`, and the aggressive memory and processor
  thresholds from 1.6.1 are unchanged.
- **The older release downloads carry the fixed setup too.** The asset on the
  1.5.0 release page was replaced, so a link to an old release no longer serves
  the build that failed to start.

## 1.6.1 - 2026-12-08

Memory and processor pressure are answered earlier and harder, and the guardian
runs elevated so it can do the work that needs administrator rights.

- **Memory is trimmed sooner and deeper.** The free-memory floors now scale to
  the PC's RAM at 2.5% (emergency), 7% (critical) and 12% (tight), so a small
  PC starts trimming while there is still room instead of after it is out of
  it. Trimming runs every 4 s in tight memory (was 8) and every 10 s normally
  (was 15), programs as small as 24 MB are trimmed in critical memory (was
  32), and up to 200 programs are handled per pass (was 64). No program name is
  hard-coded: everything is chosen from live process data.
- **A busy processor is calmed sooner.** Background programs are stepped down
  at 70% sustained (was 80%), and the program in front is raised from 45% (was
  55%), so mouse and typing lag is answered before the queue builds up.
- **The setup asks for administrator once.** The setup EXE now requires
  administrator, and the guardian's sign-in task is registered with
  `RunLevel Highest`. The elevated guardian can release memory Windows holds
  for its own processes and trim programs running as SYSTEM; a standard user
  falls back to a normal per-user task. One UAC acceptance, then it is
  automatic.
- **An install no longer aborts on the backup folder.** A `previous` folder
  left by an earlier elevated install can be owned by Administrators, which a
  normal install cannot delete. Refreshing the backup is now best effort: the
  live files still install and the version check still rolls back.

## 1.6.0 - 2026-12-07

Lag inside a program's windows is caught, temp files are cleaned, and a rescue
no longer makes a stall worse.

- **Slow windows, not only frozen ones.** The window in front and the one under
  the pointer are timed every tick; an answer slower than 100 ms gets relief at
  once. A slow panel or popup under the pointer has its limits lifted and its
  priority raised until it answers again.
- **Temp files are cleaned.** Once a day, while you are away, files in your temp
  folder older than 3 days are deleted. Files in use, links, and anything
  outside that folder are never touched.
- **Restarting a stuck program no longer stalls the guardian**: it now uses the
  instant hang check instead of one that can block for seconds.
 Found in a log of a PC whose mouse
crawled while 1.2 GB of memory was free.

- **A stall with memory to spare releases nothing.** The rescue used to empty
  the biggest program on every stall, even the one you were using, and that
  program then read 800 MB back from the disk: an 8 s stall became a 24 s
  one. Memory is now released only when memory is short, and the program in
  front is released only while you are away.
- **The guardian sees a stall sooner.** It no longer runs below normal
  priority, and runs above normal while the processor is busy and for ten
  minutes after a stall, so a sudden 100% spike cannot starve it.

## 1.5.0 - 2026-12-05

Foresight: the guardian now uses the past to act on what is about to happen,
instead of only on what is happening.

- **It learns what each program grows to.** Once a minute the memory each
  program holds is added up and its high point remembered in
  `footprints.txt`. When a known program starts or comes to the front and its
  usual size would leave memory short, idle programs are released at once,
  before it asks. The log says which program and how much it usually takes.
- **It learns the busy hours of your week.** Each hour of the week remembers
  how often it brought memory pressure (`rhythm.txt`). In an hour that usually
  does, the guardian looks four minutes ahead instead of two, with more room,
  and checks every 4 s.
- **A sudden fall is seen within seconds.** A 15 s trend sits beside the
  minute trend, and the worse of the two decides; a calm minute no longer
  hides a sharp drop.
- **Update notices are no longer lost.** The check used to be skipped whenever
  memory was merely tight, which on a 4 GB PC is most of the time, so it could
  never run. It now only waits out critical memory. The notice used to be shown
  while you were away (that is when the check runs) and then never again; it
  now waits until you are back at the PC. Downloads no longer draw an invisible
  progress bar, which made PowerShell 5.1 many times slower, and the check
  allows 10 s instead of 4 on a slow connection.
- **A failed update can no longer leave the guardian off.** If copying the new
  files fails half way, the installer puts the previous files back and
  re-enables both scheduled tasks; before, both stayed disabled until the
  next install.
- Both files are written whole or not at all, are bounded, and an unreadable
  one simply starts empty. Tests cover every new rule.

## 1.4.0 - 2026-12-05

Seven weaknesses found in a review of 1.3.0 are addressed. Nothing is done for
you that you did not ask for: every administrator action is a menu item, and
every action ends in a Windows consent prompt you can refuse.

- **Memory Windows holds is now visible and reachable.** The programs Windows
  runs as SYSTEM (Defender, Office ClickToRun, services) hold a large part of
  the memory of a busy PC, and an unelevated guardian can never release it. That
  total is now measured every 30 s and, from 350 MB, the tray shows *Free X MB
  held by Windows (admin)*. Choosing it asks for approval once and releases the
  working sets of the largest such programs. Nothing is closed, no setting
  changes, and declining changes nothing.
- **Learning is per process, not per name.** One busy browser tab used to put
  every process of that browser off-limits for up to two hours. Each process now
  earns its own backoff, and records for processes that have exited are dropped.
- **A saturated disk is respected.** Disk busy is sampled every 10 s; at 90% for
  two samples in a row, memory releases, idle reclamation and rescue-ladder
  trims pause, because each of them queues behind the disk it is meant to
  relieve. A memory emergency still acts, and the busiest program is named in
  the log while you are away.
- **Updates can be rolled back and signed.** The installer stages and checks
  every file before it stops the running guardian, keeps the previous version,
  and puts it back if the new one reports no heartbeat within 60 s. Releases can
  be signed with a certificate; once its thumbprint is pinned, any other setup
  is refused like a bad digest.
- **The admin part catches up after an update.** When a release changes the
  service settings, the updater - which still never asks for approval by itself
  - leaves a marker, and the tray menu offers to apply them on a click.
- **A weekly report.** Once every seven days the counters kept anyway become a
  few plain sentences in the log and in `report.txt`: release passes, MB, times
  a program was left alone, tick cost. The tray menu opens it.
- **Uninstall leaves nothing behind.** It now removes all three of its folders
  (data, unpacked setup, administrator part), the SYSTEM task, the shortcut and
  any downloaded update, and it starts the services that were running before
  instead of leaving them stopped. The guardian records the one change it makes
  to the machine itself - switching Bluetooth off - so uninstall can switch it
  back on. At the end it checks each place and lists anything still there rather
  than claiming success. `-DryRun` prints the plan; `-KeepData` keeps the log.
- **Tests, and CI.** `tests\guardian.tests.ps1` checks the rules the guardian
  enforces (backoff, pressure classes, trend, update trust, weekly report,
  installer rollback) plus version and spec consistency, with no framework to
  install. `.github/workflows/ci.yml` runs it and builds the setup on every push.

## 1.3.0 - 2026-12-05

It now tells you when there is a newer version.

- **Update notice.** While you are away and the PC is calm, the guardian asks
  GitHub for the newest published release (at most every six hours). If it is
  newer than the one running, you are told once and the tray menu gains
  *Update to X now*. Each version is announced once, including across restarts.
- **The update installs itself when you ask.** *Update now* downloads the
  release's setup file, checks it against the byte size and SHA-256 the release
  publishes, and only then runs it silently: no window, no administrator
  prompt, no reboot, and the guardian comes back on the new version by itself.
  If the download does not match exactly, nothing is run and the release page
  opens instead. Its only outbound requests are that release feed and that
  download, and every failure is silence rather than a complaint about the
  update check.

## 1.2.0 - 2026-12-05

Maximum aggression: trouble is declared earlier, relief follows sooner, and a
bad pass no longer ends the session.

- **Pressure classes start much earlier.** Tight is now 9% of RAM free (was
  8%), critical 5% (was 4%), emergency 1.8% (was 1.5%), and commit raises a
  class at 78 / 86 / 94% instead of 82 / 90 / 96% - on 8 GB that is 1000, 550
  and 300 MB free.
- **The forecast looks twice as far ahead:** 120 s instead of 75 s, and its
  window follows this PC's own tight floor instead of a fixed 2.8 GB.
- **Releases follow each other much sooner:** 2 s between emergency passes,
  4 s critical, 8 s tight (was 4 / 6 / 12), from programs of 32 MB instead of
  40, up to 64 per pass, with a 15 s cooldown instead of 20 s.
- **The processor is calmed earlier:** background from 80% (was 88%), the
  program in front lifted from 55% (was 65%), a learned offender from 60% (was
  70%), and saturation believed on one 92% sample.
- **One slow answer is enough.** The foreground probe now reacts to the first
  miss instead of the second, so relief arrives up to 8 s sooner.
- **Memory priority reaches every program under critical or emergency
  pressure**, not only the largest 32.
- **A bad pass no longer ends the session.** An unexpected error inside the
  tick loop is logged (three in a row, then once a minute) and the next tick
  runs normally; only the process itself ending hands over to the watchdog.
- Hung windows are checked every 3 s (was 4), and the normal tick is 8 s (was
  10).

## 1.1.3 - 2026-12-05

Learning that adapts, and a rescue that keeps its hands off what you are using.

- **Repeat offenders are left alone for longer each time.** A program that takes
  its memory straight back after a release used to be skipped for a fixed 10
  minutes. The skip now doubles on every further re-take (10, 20, 40 minutes,
  up to 2 hours), so a program that keeps thrashing costs fewer passes, while a
  first offender still gets a quick second chance.
- **The record fades.** One step is forgiven at each daily rollover, so a
  program that was busy on one afternoon is not treated as a hog for good.
- **One-shot rescue no longer empties the program in front.** *Rescue now* ran
  a deep release while you were working, which could empty the very program you
  were using and make it read everything back from disk. It now releases
  background memory only, as the README always described; the deep trim stays
  with the idle-time rescue ladder, when nothing is in front.
- **Memory priority reaches the real memory holders.** The pass lowered the
  priority of whichever 24 programs the process order reached. It now picks the
  24 largest background programs, which are the pages worth reusing.

## 1.1.2 - 2026-11-30

- **Windows Update has its own setup screen.** The setup now has a Next button
  and a second screen with three choices: Saturday and Sunday only, Off
  (paused), or leave Windows Update alone. What the choice means is shown
  underneath, and the paused one is marked as a warning.
- **Weekend updates.** New mode (`-WeekendUpdates`): paused from Monday to
  Friday, lifted on Saturday and Sunday, when Windows is also asked to check
  for updates.
- **Choosing "leave alone" after an earlier install** now hands the update
  settings back exactly as they were found, instead of leaving the old pause.
- **Undo** restores the update settings whatever mode is active that day.
- Setup window is 420 px wide; its buttons are drawn over the window gradient
  instead of on a flat box.

- **Tray hover text** now shows the state, free memory and commit, processor
  use, how many programs are held back and the biggest memory user, one per
  line.
- README rewritten: icon, aligned tables, quick links.

## 1.1.1 - 2026-11-30

- **Leftover helpers are closed.** Crash reporters and tray helpers that keep
  running after their program is closed (Adobe, Chrome's crash handler) are
  ended once they have sat idle for a minute. A helper that is doing work, has
  a window, or is on a spared list is never closed, so an update in progress
  is not interrupted.
- **`idle-helpers.txt`:** add your own, as `helper = program, program` (closed
  while none of those programs is open) or just `helper` (closed whenever it
  sits idle in the background).

## 1.1.0 - 2026-11-30

Prevention first, and a rescue that closes nothing.

### Before a freeze

- **Early warning.** Every tick the window in front is asked to answer within
  150 ms. Slow twice in a row, it gets priority and the background is stepped
  down at once, seconds before Windows would call it "not responding".
- **Memory priority instead of emptying.** Under pressure, background programs
  get a lower memory priority, so Windows reuses their memory first and the
  program in front keeps its own. Nothing has to be read back from disk.
- **Only idle programs are emptied while memory is merely tight.** A working
  program read everything straight back, which was a stutter caused by the
  cure. Critical and emergency passes still take everything they can.
- **A growing program is left alone while there is room for it.**
- **A core kept clear.** A background program that keeps saturating is kept off
  the first core (on PCs with 3 or more), so the program in front always has
  somewhere to run.
- **Learns repeat offenders.** A program stepped down three times is remembered
  in `learned-hogs.txt` and stepped down from 70% processor instead of 88%.
- **Switching to a program lifts every limit on it at once.** A program stepped
  down in the background used to stay slow after it came to the front.

### Frozen programs

- **The rescue finds the reason.** Using Windows' wait-chain information, a
  stuck window is classed as waiting for another program, busy, waiting for
  disk or memory, or deadlocked, and the log and the notice say which.
- **It removes what is in the way.** The guardian's own limits on the stuck
  program are lifted, and so are the limits on the program it is waiting for.
  Neither is emptied or stepped down while the hang lasts.
- **Memory is released only when memory is the problem**, and never from the
  stuck program itself.
- **Acts on the second sighting** (about 4 s) instead of after 8 s.
- Still true: nothing is ever closed without your click.

### The guardian itself

- **Cannot be starved.** It ran at BelowNormal and woke seconds late at 100%
  processor, exactly when it was needed. It now steps up while the PC is in
  trouble and back down afterwards.
- **`protected.txt`:** programs you never want touched, one name per line.
- **Fixed:** a stale processor sample could mark a light program as a hog.
- **Fixed:** process handles from each scan were left for the collector.
- Spared-program checks are a single hash lookup.

### Repository

- Sources in `src\`, install scripts in `install\`, build and test tools in
  `tools\`, artwork in `assets\`, the specification in `docs\`.
- The setup window is narrower (360 px).
- The build stops if a payload file is missing, instead of skipping it.

## 1.0.0 - 2026-11-29

First public release. One version, one download, everything in it.

PotatoGuard is a self-healing bodyguard for a slow Windows PC. It predicts
memory and processor pressure before the PC stalls, and it rescues a PC that has
already stalled, so you never have to restart it.

### Live guardian

- **Acts in seconds, not minutes.** Reacts at 88% processor, 90% commit or
  600 MB free, with an emergency path below 350 MB free that trims hard every
  4 seconds.
- **One scan per tick.** Every check shares a single process list, and the
  guardian runs itself at BelowNormal priority with a small working set, so the
  guard never becomes the lag.
- **Releases memory** held by background programs before it runs out, biggest
  first, never touching the program in front.
- **Learns which programs take their memory straight back** and leaves them
  alone for 10 minutes, with a 20-second cooldown per program so trimming itself
  never causes hard-fault stutter.
- **Lowers the priority of background processor hogs** and puts them in Windows
  efficiency mode (EcoQoS). A program that *keeps* saturating after that is
  dropped to the lowest CPU and disk priority and kept in efficiency mode. All
  of it is undone when the load passes.
- **Raises the program in front** above the others and keeps it out of
  efficiency mode.
- **Throttles a background program** that keeps a core busy for four minutes.
- **Rescues a frozen window** with priority, normal scheduling and memory within
  8 seconds, and says so if it has not recovered after 30. It is then left
  running: **nothing is ever closed automatically**, even Task Manager, because
  a restart can lose unsaved work. After a minute the tray offers
  "Restart <name> (not responding)" as one click, and that asks the program to
  close properly before forcing anything. If it runs with more rights than the
  guardian, PotatoGuard says so rather than pretending it rescued it.
- **One hang, one notice.** Windows swaps a hung window for a placeholder and
  back; that flicker used to reset the hang state and repeat the balloon every
  20 seconds. A single missed tick no longer counts as a recovery.
- **The tray menu can no longer come up empty.** The menu is now built before
  anything that can fail. Previously an icon path that could not be resolved
  threw out of the tray setup *after* the tray existed, so the menu was never
  built, every later call returned early, and the Restart item silently did not
  exist at all.
- **A recovery entry is no longer lost** when the memory reading fails at the
  moment it is written; the numbers are context, the entry is the record.

### Repository tooling

- `selftest.ps1` runs the tray Restart path end to end on demand, in two cases:
  a window that is forced (close and reopen) and one that answers the close
  request politely (left closed, never relaunched). It is a developer tool, kept
  out of the installed payload and out of the guardian loop.
- **No more phantom "dwm is not responding" alerts.** Windows draws a *Ghost*
  placeholder window, owned by `dwm.exe`, in place of any program that stops
  responding; that was being reported as the compositor itself hanging, which it
  never was. Ghost windows are ignored, and `dwm` is never touched.
- **Commit is no longer treated as pressure on its own.** Windows sits at 80-85%
  commit in normal use; the old rule fired a release pass every 20 seconds that
  freed 0 MB, and the churn was its own kind of lag. Commit now only counts when
  free memory is also short, and a pass that frees nothing backs off (up to 5×)
  instead of repeating.
- **Bounded ticks on a loaded PC:** when the process snapshot alone is slow, the
  optional sweeps are skipped that tick instead of adding to it (one measured
  tick was 3 s).
- **Detects a system stall** by noticing the guardian woke up late, then trims
  immediately. A gap longer than two minutes is treated as sleep/hibernate, not
  a stall, so waking the PC no longer triggers a rescue.
- **Predicts the freeze:** a least-squares trend of free memory and commit
  projects when the PC would run out and starts relief 75 seconds early.
- **Catches a ballooning program** that grows by 200 MB or 3% of RAM in a
  minute, before it eats the PC.
- **Heals the desktop:** an `explorer.exe` that stops responding for 20 seconds
  is restarted, so a frozen taskbar does not mean a reboot.
- **Escalates a rescue ladder** on critical pressure, persistent emergency and
  stalls: hard release, background calm, shell rescue, and a notice naming the
  biggest consumers.
- **Watches itself:** it writes a heartbeat, and a separate watchdog task
  restarts it within minutes if it ever hangs or dies.
- **Keeps a recovery journal** in `%ProgramData%\PCGuardian\recovery.log` (JSON
  lines), so every stall and rescue can be traced.
- **Sits in the notification area** from logon, under its own hand-drawn potato
  (`potatoguard.ico`, rebuilt by `make-icon.ps1`), with free memory and commit
  in its tooltip; right-click for *Rescue now*, the log and the journal.
- **Stays out of the way:** hang detection asks the window directly
  (`IsHungAppWindow`) instead of blocking, and every trim pass is time-bounded.
- Keeps blocked start-up entries from returning and tells you when a new one
  appears.
- Does a thorough memory release after eight idle minutes.
- Switches Bluetooth off after 30 minutes with nothing connected.
- Warns when memory or the system drive is nearly full.

It never ends a program you are using.

### Admin part (optional)

- Stops and disables Microsoft services most people never use: telemetry, error
  reporting, diagnostic policy hosts, Xbox, Insider, retail demo, maps, wallet,
  mixed reality, device setup, sensors, imaging, the search indexer and SysMain.
- Disables the telemetry and error-reporting scheduled tasks that eat the
  processor.
- Turns Widgets off and telemetry off.
- Sets `Win32PrioritySeparation` to the classic "Programs" value so the window
  in front keeps its time slices when a background job is busy.
- Pauses Windows Update until 2051 and re-applies the pause if Windows lifts it.
- Refreshes Microsoft Defender definitions once a day.

It never touches networking, Wi-Fi, hotspot, Defender, audio or certificate
services, and it does not disable the update services themselves.

> **Pausing Windows Update means no security patches arrive.** Install with
> `-NoUpdatePause` if you want updates.

### Notes

- Pure PowerShell 5.1, no compile step, no background service of its own, MIT
  licensed, Windows 10 and 11.
- **Antivirus-friendly packaging.** The scripts are embedded in the setup as
  readable text rather than an encoded blob, and unpack to
  `%LOCALAPPDATA%\PotatoGuard\setup` instead of a temp folder that is deleted.
  A fresh build scans clean in Windows Defender. The file is unsigned, so
  SmartScreen can still ask for confirmation; only a code-signing certificate
  removes that.
- **`PotatoGuard-Setup.exe`** (about 340 KB) is the release download: a single
  window with the potato mark, live progress read from the installer itself,
  and `/S` for a silent install. Every script is embedded, so there is nothing
  to unzip and no runtime to install.
- The installer pauses both scheduled tasks while it replaces the scripts and
  runs them in `wscript //B` batch mode, so a task firing mid-install cannot
  pop a script error dialog.
- `uninstall.ps1` puts every service, task and setting back as it was.
