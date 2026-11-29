# Changelog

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
