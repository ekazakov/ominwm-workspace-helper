# Visible Quake focus

The helper restores keyboard focus when you enter a monitor that contains a visible OmniWM Quake panel.
It supports the embedded Ghostty terminal in OmniWM 0.8.0.
It responds to monitor focus changes, including the existing Focus Next Monitor in Order command.
It leaves the panel on its current monitor when you switch away.

The helper never opens, reveals, moves, or resizes Quake.
Disable Auto-hide on Focus Loss in OmniWM before use.
If several unidentified OmniWM floating windows exist, the helper skips the focus attempt.
When OmniWM exposes Quake's accessibility identifier, the helper uses that identifier to distinguish the panel.

## Installation

The installer copies the helper and preserves existing Hammerspoon configuration.
The Quake integration requires the explicit `--with-quake-focus` flag.
The installer does not reload Hammerspoon.

From the project directory, run:

```sh
./setup.sh --with-quake-focus
```

In Hammerspoon, select Reload Config.
The loader uses `~/.hammerspoon/omniwm-quake-focus-config.lua`.
Set `enabled = false` in that file to disable the helper on the next reload.
The existing monitor shortcut requires no changes.

For a temporary stop, run this command in the Hammerspoon Console:

```lua
omniwmQuakeFocus:stop()
```

For a temporary restart, run:

```lua
omniwmQuakeFocus:start()
```

## Operation

A subscription is a persistent connection that receives state changes.
The helper keeps one `omniwmctl subscribe focused-monitor,display-changed --format ndjson` process connected.
It accepts partial lines and several messages in one output chunk.
It maps OmniWM displays to Hammerspoon screens through their UUIDs.

For ordinary switches, the helper schedules one attempt when Hammerspoon processes its next queued callback.
For switches less than 150 ms apart, it waits for a 50 ms quiet interval before attempting focus.
A later switch cancels that pending attempt.
The helper performs no continuous polling.
It retains the OmniWM process handle until a lifecycle or connection change invalidates it.
It searches only OmniWM accessibility elements and obtains a fresh window reference for every attempt.
It requires both accessibility visibility and presence in the macOS on-screen window list.

Typing, clicking, scrolling, and subsequent monitor changes cancel pending work.
An intervening focus change on the destination monitor also cancels the attempt.
The helper observes focus immediately after the attempt.
If focus remains unconfirmed, the helper observes it once on the next event-loop turn.
The helper never retries a focus attempt.
This prevents a retry from overriding subsequent user input.

The helper controls reconnection instead of passing `--reconnect` to the CLI.
The CLI does not print a new successful subscription response after its internal reconnect.
A new process gives the helper an explicit connection boundary.
Retry delays start at 0.5 seconds and stop increasing at 5 seconds.
Startup and reconnect snapshots establish the baseline without changing focus.
Screen changes, OmniWM restarts, sleep, and desktop session changes invalidate pending work.

## Diagnostics

Set `debug = true` in the Quake configuration file before reloading Hammerspoon.
Debug messages appear under `omniwm-quake` in the Hammerspoon Console.
The helper retains the latest 64 trace entries in memory.

To inspect the helper, run this command in the Hammerspoon Console:

```lua
hs.inspect(omniwmQuakeFocus:diagnostics())
```

The result includes connection state, input observation state, counters, and the latest measured focus latency.
Latency starts when the helper handles a monitor event.
It ends when the helper observes the expected focused window.
It excludes the time between your shortcut and event delivery.
Debug logging defaults to off.

## Tests

Offline tests passed on November 18, 2026, with LuaJIT and Python 3.
The results include 35 Quake tests, 103 existing Lua tests, and three installer tests.
The subprocess capture suite, Lua compilation, shell syntax, and tracked diff whitespace also passed.
The hidden-panel live test passed in Hammerspoon 1.1.1 across 12 switches between two monitors.
The helper made no focus attempts, and Quake remained hidden.
The automated visible-panel test observed the expected accessibility window state across 100 switches.
It observed Quake on all 50 returns and no Quake focus attempts on all 50 departures.
An extended manual session then recorded 20 monitor transitions and 10 Quake focus attempts.
The user confirmed that the physical Hyper+P shortcut returned real keyboard input to Quake.
The temporary helper stopped after testing, and the saved Hammerspoon configuration remained unchanged.
Same-monitor selection and rapid bursts of 10 and 11 switches also passed.
Median added latency was 55.62 ms, with a 78.58 ms 95th percentile and a 165.63 ms maximum.
The provisional 50 ms target remains unmet.
See [the live test report](QUAKE_FOCUS_TESTING.md) for measurement limits.
The standalone suite uses simulated Hammerspoon services and does not control the desktop.
Run it from the project directory:

```sh
luajit tests/test_quake_focus.lua
```

Run the regression and installer suites from the project directory:

```sh
luajit tests/run.lua
python3 tests/test_task_output.py
python3 tests/test_quake_install.py
```

Use a temporary Hammerspoon directory to test installer behavior before changing the live installation.
Make sure that repeated installation preserves both configuration files and adds each loader only once.
Make sure that default installation does not activate Quake focus.

Live tests require a separate approval because they activate the helper and change keyboard focus.
Test visible, hidden, minimized, closed, and reopened Quake panels.
Test ordinary same-monitor focus changes and rapid monitor reversals.
Test empty destination monitors, monitor reconnection, OmniWM restart, and Hammerspoon reload.
Perform at least 100 monitor switches and require no incorrect focus changes or hidden-panel reveals.

The provisional target is under 50 ms of added latency at the 95th percentile.
The 95th percentile is the value below which 95 percent of samples fall.
Record shortcut-to-focus time separately from event-to-focus time.
If OmniWM overrides focus after the attempt, inspect event ordering before adding a delay or retry.

## Limits

External focus control cannot eliminate every race with simultaneous user input.
The on-screen window list can include a panel that another window covers.
The helper treats that panel as visible.
Missing permissions, disabled input observation, inaccessible windows, and unknown display identities cause the helper to skip focus.
Live tests must establish focus reliability and latency on the actual displays.
