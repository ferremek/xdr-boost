# xdr-boost

A personal menu bar agent that makes normal (SDR) content on the built-in
Liquid Retina XDR display brighter than the macOS limit of 500 nits. The user
selects a target, for example 1000 nits.

Machine: MacBook Pro 16-inch 2021 (`MacBookPro18,1`, M1 Pro). The constants in
`main.swift` (`peakNits` 1600, `sdrMaxNits` 500) are for this model. Models
from M3 and later have an SDR maximum of 600 nits.

## Files

- `main.swift`: the full program (agent, menu, command line). The header
  comment explains the method.
- `install.sh`: builds, copies the binary to `~/.local/bin/xdr-boost`, writes
  `~/Library/LaunchAgents/local.xdr-boost.plist` and restarts the agent.
- Log: `~/Library/Logs/xdr-boost.log`.
- Setting: `targetNits` in the defaults domain `local.xdr-boost` (0 is off,
  not set is 1000).

## Change and verify

After each change to `main.swift`, run `sh install.sh`. Then:

- `xdr-boost status` must show a "gamma table maximum" of 1.353 for a target
  of 1000 at the maximum brightness setting (HDR headroom 3.20).
- `xdr-boost set off` must put the maximum back to 1.000.
- The log must not show "gamma table was replaced" again and again.

No light meter is available, thus the nits values are calculated estimates.
Do not tell the user that a value was measured.

## Known conflict: programs that write the gamma table

Two programs cannot share the display gamma table. If a second program writes
it, the screen flickers each two seconds and the log shows "gamma table was
replaced (maximum 1.000, expected 1.353)".

f.lux caused this on 2026-12-18. Proof: no replacements while f.lux was paused
(`kill -STOP`), replacements again after `kill -CONT`. The user quit f.lux.
Night Shift does not use the gamma table and is a safe replacement. Other
probable conflicts: Lunar, BetterDisplay, Vivid, BrightIntosh, MonitorControl.

If flicker comes back, look at the log first, then at the running programs.
Do not try to solve it with a faster reapply: the flicker becomes shorter but
stays.

## Behaviour that is intentional

- The boost is full only at the maximum brightness setting and decreases to
  zero at approximately 100 nits, so that low brightness stays low.
- The factor is never more than the HDR headroom, or white areas clip.
- The baseline gamma table is captured one time, and only when its maximum is
  between 0.9 and 1.001. This prevents a capture while macOS fades the display
  (sleep, lock) and prevents a capture of a table that is already boosted.
- `KeepAlive` uses `SuccessfulExit: false`, thus Quit in the menu stays quit
  until the next login.
- macOS restores the gamma table when the process stops, also after a crash.

## Not tested

Sleep and wake, a closed lid, external monitors, and long use at high
temperature.

## Reference

The method comes from BrightIntosh (https://github.com/niklasr22/BrightIntosh,
GPL). This program was written from zero and contains no code from it. Read
`GammaTechnique.swift` there for the edge cases that it handles (HDR recovery,
fades, cooldown).
