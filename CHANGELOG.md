# Changelog

## 2.0.4 — a mark of its own

A stock Windows shield said nothing about this program.

- **Hand-drawn potato mark.** `make-icon.ps1` draws `potatoguard.ico`: an
  organic, oblong potato body in warm browns with real potato eyes, a speckle
  texture and a soft sheen - a potato, not a generic shield.
- **A small green shield badge** with a cream check sits on its shoulder from
  28 px up, so the potato still says "guard" at icon sizes.
- **Drawn per size, not downscaled.** 16, 20, 24, 32, 48, 64 and 256 px each
  get their own frame, so the 16 px tray icon stays crisp instead of turning
  to mush.
- **Used everywhere:** the notification-area icon, the *PotatoGuard Rescue*
  Start Menu shortcut, and the repository. The system shield remains only as a
  fallback if the file is missing.
- Eyes and check are dropped below 24 px, where they would only smear.

## 2.0.3 — the tray icon stays

The 1.x guardian created its notification icon inside `Show-Notice` and never
hid it, so once a balloon had fired it stayed for the life of the process. On a
busy PC that looked permanent; every guardian restart removed it.

- **Permanent tray icon** with a live `free MB / commit %` tooltip, created at
  logon and kept for the life of the guardian.
- **Right-click menu:** *Rescue now (release memory and CPU)*, *Open log*,
  *Open recovery journal*, and the running version.
- **Responsive without a second process.** The guardian pumps its own message
  queue in 200 ms steps while it sleeps, so the menu and balloons work; there
  is no extra tray process and no busy loop.
- A tray rescue runs inline and its own pause is not reported as a system
  stall.

## 2.0.2 — a repeat offender is starved, not just stepped down

100% processor use is not itself a freeze: a legitimate build or game may use
it all. What makes a PC unusable is the foreground losing the CPU to background
work, so this release makes that harder to happen.

- **Escalation for repeat offenders (FR-6).** A background program that was
  already stepped to BelowNormal + efficiency mode and is *still* saturating
  on a later pass is dropped to the lowest CPU priority, kept in efficiency
  mode, and given the lowest disk priority (`ProcessIoPriority`). One program
  can no longer hold the processor while you work.
- **Rejected API, measured.** `PROCESS_MODE_BACKGROUND_BEGIN` answers
  ERROR_INVALID_PARAMETER (87) on Windows 11 22H2, so the escalation uses the
  documented Idle priority + efficiency mode + I/O priority instead.
- **Fully reversible.** Disk priority returns to normal and the original CPU
  priority is restored when the load passes or the program exits; a reboot
  clears anything left behind.
- **Quieter startup (PB-4).** The runaway sweep, growth baseline, autostart
  audit, helper sweep, disk check and Bluetooth query are staggered from
  logon instead of all firing on the first tick.
- **Bluetooth only while idle (FR-18).** The WinRT radio query can wait on the
  driver for seconds, so it now runs only when you have been away for a minute
  and the PC is not under pressure.
- **Honest limit:** idle-time usage is still allowed to reach 100%, which is
  normal and desirable for a real workload. The guarantee is that background
  work cannot starve the program in front of you.

## 2.0.1 — the guardian can no longer stall the PC

Found during installation on a live system, where one guardian tick took
5,861 ms.

- **Non-blocking hang detection (FR-9, FR-10).** `Process.Responding` uses
  `SendMessageTimeout` with a 5 s wait, so checking a busy window could stall
  the guardian for seconds. It now uses `IsHungAppWindow`, which only reads the
  window's queue state. The shell check asks the taskbar (`Shell_TrayWnd`)
  directly, because `explorer.exe` usually has no main window handle.
- **Time-bounded trims (PB-6).** `Trim-Background` stops after a budget
  (150 ms per pass, 300 ms in a rescue ladder step, 1.2 s in a one-shot
  rescue) and resumes next pass, instead of holding the tick while
  `EmptyWorkingSet` flushes gigabytes.
- **Bounded CPU sampling (PB-8).** Reading `TotalProcessorTime` costs ~28 ms
  per process on a paged-out PC, so a full sweep took 6.4 s; that was the
  remaining freeze. `Calm-Background` and `Check-Runaways` now sample only the
  40 largest background programs, stop at a 400 ms budget, and calm at most
  once every 10 s. Throttled programs are released explicitly even when they
  leave the sampled set.
- **Phase timings in the log.** A slow tick now reports where the time went
  (scan / hung / shell / cpu / mem), so this class of bug is visible.
- Measured after the fixes: realistic tick 75–210 ms on a PC at 100% CPU and
  84% commit, with no multi-second ticks from the guardian.

## 2.0.0 — self-healing: predict the freeze, then rescue the PC

Spec-driven release: every behaviour below is a numbered requirement in
[SPEC.md](SPEC.md).

### Predict and prevent

- **Forecast instead of reaction (FR-2).** A least-squares trend of free memory
  and commit predicts when each would reach its emergency floor; relief starts
  at a 75-second horizon instead of a 45-second fallback estimate.
- **Adaptive pressure classes (FR-3).** MB floors scale to installed RAM
  (1.5% / 4% / 8%), so the same guardian is aggressive on 4 GB and 32 GB.
- **Ballooning program detection (FR-5).** A program that grows by at least
  max(200 MB, 3% of RAM) in 60 seconds is named, trimmed and journaled before
  it causes a freeze.

### Recover without a restart

- **Rescue ladder L1–L3 (FR-11).** Critical pressure, an emergency lasting a
  minute, or a detected stall escalates from hard release to processor relief
  to shell rescue and a notice naming the biggest consumers. The level decays
  after 10 quiet minutes.
- **Desktop self-heal (FR-10).** A shell that stops responding for 20 seconds
  is restarted; a missing shell is started. A notice explains what happened.
- **One-shot rescue (FR-12).** `guardian.ps1 -Rescue`, `rescue.vbs` and a
  Start Menu shortcut release memory, calm hogs, boost the foreground, restore
  every priority, and report the result. Works with the guardian running.
- **Watchdog (FR-14).** The guardian writes a heartbeat; `watchdog.ps1` runs
  every 10 minutes and restarts it when the heartbeat is more than 3 minutes
  stale, at most once per 10 minutes. The guardian task also has
  restart-on-failure.
- **Recovery journal (FR-13).** Every stall, forecast event, rescue and growth
  catch is appended as one JSON line to `recovery.log`, bounded at 200 KB.

### Cost

- One process enumeration per tick is still the rule; the ladder and growth
  check reuse it. Tick cost over 250 ms is logged once an hour (PB-4).

## 1.1.0 — high-aggression mode

The release that makes PotatoGuard act in seconds and stops the guard itself
from being a cost.

### Live guardian

- **Much faster reaction.** Reacts at 88% processor, 90% commit or 600 MB free
  (was 92%, 93% and 450 MB), with a new emergency path below 350 MB free or
  96% commit that trims every 4 seconds.
- **Emergency floor below 350 MB free** with a hard trim, immediate priority
  relief for background hogs and an instant foreground boost.
- **Tick rate**: 1 s in emergency, 2 s under pressure, 5 s when tight, 10 s
  normally and 20 s while you are away (was 5 / 10 / 15 / 30 s).
- **One process enumeration per tick**, shared by the memory, processor,
  frozen-window and runaway checks. This removes five full process scans per
  pass and is the main reason the guardian no longer competes with the PC.
- **The guardian runs itself at BelowNormal priority** and trims its own
  working set every five minutes.
- **EcoQoS / Windows efficiency mode** for background processor hogs, with
  priority lowering. Both are restored when the load passes, and the program
  in front is always taken back out of efficiency mode.
- **Per-program trim cooldown** (20 s, 8 s under pressure) and a cap of 48
  programs per pass, biggest first. Trimming can no longer become the cause
  of hard-fault stutter.
- **Stall detection**: if Windows wakes the guardian far later than expected,
  the PC stalled, and memory is released immediately.
- **Frozen windows** are helped after 8 s instead of 12 s and you are told
  after 30 s instead of 45 s.
- **Runaway background programs** are caught after 4 minutes instead of 5,
  at half a core instead of 70%.
- **Idle deep release** after 8 minutes instead of 10, and a lighter
  threshold so it actually runs.
- Explicit cleanup of stale pid maps, so a long-running guardian cannot grow.
- Logs its version and aggression level at start-up.

### Admin part

- Added services: Device Setup Manager, Diagnostic Policy Service hosts,
  sensor monitoring, Windows Image Acquisition, Remote Registry, Fax.
- Added scheduled tasks: ProgramDataUpdater, Autochk Proxy, SIUF feedback
  clients and Windows Error Reporting queue.
- Added `Win32PrioritySeparation = 38` (the classic "Programs" scheduling
  setting) to keep the foreground responsive while a background job is busy.
  Restored by `-Undo`.

### Notes

- Every change is still recorded before it is made, so `-Undo` and
  `uninstall.ps1` put the machine back exactly as it was.
- No new dependencies. Still pure PowerShell 5.1.
