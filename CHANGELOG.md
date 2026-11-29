# Changelog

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
