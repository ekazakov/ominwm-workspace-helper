# Quake focus test results

Automated window-state tests and the extended manual keyboard test passed on November 18, 2026.
The user confirmed that Hyper+P returns keyboard input to Quake during the extended test.
The manual session recorded 20 monitor transitions and 10 Quake focus attempts.
All 10 attempts produced matching window-focus observations.
Focused input elements also belonged to OmniWM during Quake observations.
The live environment used OmniWM 0.8.0, Hammerspoon 1.1.1, and two displays.
Quake used embedded Ghostty and exposed the accessibility identifier `com.omniwm.quakeTerminal`.
The tests did not edit the saved Hammerspoon configuration.

## Results

| Test | Result |
| --- | --- |
| Quake unit suite | 35 tests passed |
| Existing Lua regression suite | 103 tests passed |
| Installer suite | Three tests passed in temporary directories |
| Subprocess capture suite | Passed |
| Hidden Quake | No focus attempts or panel reveals across 12 monitor switches |
| Visible Quake, final run | 100 switches passed, with 50 successful returns and 50 unaffected departures |
| Same-monitor window selection | The selected ordinary window retained focus |
| Rapid monitor switching | Bursts of 10 and 11 commands ended with focus on the latest destination |
| Physical Hyper+P shortcut | User confirmed real keyboard input in Quake during an extended session |

## Latency

The latest 100-switch run measured 50 Quake window-focus observations with debug logging disabled.
That run preceded the startup warming change, which the extended manual session exercised afterward.
The measurements start when the helper handles an OmniWM monitor event.
They end when the helper observes Quake as the focused window.
They include the initial native focus lookup and the on-screen visibility test.

| Measurement | Added latency |
| --- | ---: |
| Median | 55.62 ms |
| 95th percentile | 78.58 ms |
| Maximum | 165.63 ms |

The provisional target was below 50 ms at the 95th percentile.
This implementation does not meet that target on the tested system.
These measurements exclude shortcut processing and event delivery before the helper receives the event.
The harness observes each command again after a settling interval, so its command-to-observation field does not measure shortcut latency.

## Reliability and limits

Rapid switching requires a quiet interval because macOS cannot cancel an application activation after dispatch.
The helper uses that interval only when successive monitor transitions occur less than 150 ms apart.
The final rapid-switch tests passed with this behavior.
Ordinary switches retain the immediate scheduling path.

Lifecycle tests use simulated Hammerspoon services.
The live tests did not restart OmniWM or Hammerspoon, disconnect displays, or close terminal sessions.
The temporary helper stops after each automated run.
The installer remains an explicit separate step.

The initial one-transition manual probe stopped the helper after its first observation.
That probe did not support repeated manual checks.
The replacement session kept the helper active for multiple switches and sampled input ownership without reading terminal text.
The helper, input observers, subscription, diagnostic timers, and CLI tasks stopped after testing.
