# IK Foot System

Real-time inverse kinematics foot placement for Garry's Mod: feet stand on what is really under them,
stairs are walked one tread at a time, the body follows the terrain.

**Version 0.51** · [Changelog](CHANGELOG.md) · [License: GPL-3.0](LICENSE)

## What it does

- Analytical two-bone leg IK (law of cosines) that hits the exact foot target, rig-axis independent
- Procedural stair gait: one tread per step, alternating feet, toe-clearance arcs up and down
- Smooth body height on stairs: Source's per-step origin pops are absorbed in world space
- Body height from the real reach of the supporting feet, knee-fold limit, landing absorption
- Per-foot ground sampling with edge clustering, foot lock against height flicker, slope alignment
- Automatic bone detection (body root from the hierarchy, only skinned extra roots follow the body) and a
  per-model mesh analysis (sole height, shoes on odd bones, bodygroups), cached on disk
- Zero-latency pose (computed in PrePlayerDraw, once per frame), PAC3 compatible (additive bone blending)
- Other players get the IK with their own settings; distance limit and LOD for full servers
- Settings menu with styles and presets, debug overlay, reports and recordings for bug reports

## Installation

1. Give me your soul
2. Subscribe on the Steam Workshop (servers need the addon too: they relay everyone's settings)
3. Walk around on uneven ground. The defaults work out of the box; `ik_foot_menu` if you want to tune

## Settings menu

`ik_foot_menu`, `!ikfoot` / `/ikfoot` in chat, or Spawn menu > Utilities > User > IK Foot.

- **Quick setup** - the main switches, the debug overlay level, four style presets (Default, Subtle,
  Responsive, Grounded; they change tuning values only, never your switches) and a live status.
- **Ground / Legs & feet / Stairs / Body / Automation** - every setting with a plain-language
  explanation; hover for the default and the console name. A blue bar marks changed values, the
  arrow button next to them restores the default.
- **Search** above the pages finds settings by name, explanation or console name.
- **Performance** - client-only: `ik_foot_others 0/1` (IK on other players),
  `ik_foot_max_distance` (how far away other players still get it, default 3000) and
  `ik_foot_lod_distance` (beyond it other players are solved every 2nd frame, every 3rd at twice the
  distance, at most every 4th; default 1000, 0 = always every frame).
- **Presets** - save, load and delete your own setups (`data/ik_foot_presets.txt`).
- **Diagnostics** - live status, the overlay, buttons for the report, dump and recordings.

## Console variables

Values marked *(ref)* are in reference-skeleton units (45 unit leg) and scale with the model automatically.

### General

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot` | 1 | 0-1 | The whole system on or off for your character |
| `ik_foot_lean` | 0 | 0-1 | Lean the upper body into turns, acceleration and up stairs |
| `ik_foot_debug` | 0 | 0-2 | Debug overlay: off / basic / detailed |
| `ik_foot_smoothing` | 17 | 1-50 | How fast body and feet follow the ground (higher = snappier) |

### Ground

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot_ground_distance` | 70 | 20-100 | How far down the feet look for ground *(ref)* |
| `ik_foot_trace_start_offset` | 30 | 20-40 | Where above the feet the ground search starts *(ref)* |
| `ik_foot_sole_offset` | 0 | -3-5 | Extra height between foot bone and ground, on top of the automatic value |
| `ik_foot_anti_clip` | 1 | 0-1 | A foot over an edge rests on top of it instead of sinking in |
| `ik_foot_moving_surface_max_speed` | 45 | 5-180 | Ground faster than this (lifts, vehicles) gets no stair steps or foot locks |

### Legs & feet

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot_leg_length` | 0 | 0-80 | Leg length override; 0 = measured from the model (recommended) |
| `ik_foot_rotation_scale` | 0.8 | 0-1 | How much feet turn to lie flat on a slope |
| `ik_foot_rotation_smoothing` | 20 | 1-60 | How fast the feet turn to match the ground |
| `ik_foot_lock_strength` | 0.85 | 0.1-2 | How firmly a planted foot stays where it landed |
| `ik_foot_release_speed` | 65 | 5-200 | How fast the animation must move a planted foot to let it go |

### Stairs

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot_stair_stepper` | 1 | 0-1 | Put every foot on a real tread instead of the animation's stride |
| `ik_foot_stair_treads_per_step` | 1 | 1-3 | Minimum treads per step |
| `ik_foot_stair_max_cadence` | 8 | 3-16 | Steps per second before more treads per step are taken |
| `ik_foot_stair_step_lift` | 3 | 0-10 | Clearance over the next tread's edge *(ref)* |
| `ik_foot_stair_step_min_height` | 3 | 1-12 | Smaller height differences are not stair steps *(ref)* |
| `ik_foot_stair_step_max_height` | 20 | 8-36 | Larger height differences are ledges, not stair steps *(ref)* |

### Body

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot_max_body_drop` | 24 | 5-40 | Deepest crouch to keep both feet on the ground *(ref)* |
| `ik_foot_uneven_drop_scale` | 0.15 | 0-1 | Extra crouch when the feet stand at different heights |
| `ik_foot_extra_body_drop` | 0.3 | 0-5 | A little knee bend on flat ground |
| `ik_foot_extra_body_drop_uneven` | 1.2 | 0-10 | Extra knee bend on uneven ground and stairs |
| `ik_foot_stabilize_idle` | 1 | 0-1 | Keep the feet firmly planted while standing |
| `ik_foot_idle_velocity` | 5 | 1-20 | Below this speed you count as standing |

### Automation

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot_auto_model_detect` | 1 | 0-1 | Measure every new player model and apply matching settings |
| `ik_foot_dynamic_sole` | 1 | 0-1 | Learn how high the ankle sits on a planted foot, per model |

### Client only (performance, diagnostics)

| ConVar | Default | Range | Description |
| --- | --- | --- | --- |
| `ik_foot_others` | 1 | 0-1 | IK on other players |
| `ik_foot_max_distance` | 3000 | 300-10000 | Other players further away than this get no IK |
| `ik_foot_lod_distance` | 1000 | 0-5000 | Other players further away are solved every 2nd frame (3rd at 2x, 4th at 3x, never more than 0.1 s apart); 0 = every frame |
| `ik_foot_diag_history` | 1 | 0-1 | Keep a cheap rolling history for reports |
| `ik_foot_diag_print` | 1 | 0-1 | Print event lines while the overlay or a recording is on |

## Commands

| Command | What it does |
| --- | --- |
| `ik_foot_menu` | Open the settings menu (also `!ikfoot` / `/ikfoot` in chat) |
| `ik_foot_hard_reset` | Remove all of the IK's bone changes and state, forget the model's cached analysis (memory and disk), then start over |
| `ik_foot_profile_model [lod\|all]` | Time the first look at your model (mesh read, scan, bind pose) without changing anything; shows your bodygroups and compares their mesh with the default one; with a lod or `all` the lower detail meshes are timed and compared too |
| `ik_foot_perf [seconds]` | Time the IK on every player for a few seconds (default 10) and print where the time goes: offsets, bone setup, solve, apply, LOD skips, the most expensive players |
| `ik_foot_diag` | Short report in the console: model, measurements, limits, recent events, likely causes |
| `ik_foot_dump` | Full state to `garrysmod/data/ik_foot/dump_<date>.json` |
| `ik_foot_capture [seconds] [detail]` | Record up to 60 s at 30 Hz to `data/ik_foot/capture_<date>.json` |
| `ik_foot_capture_stop` | Stop a recording early and save it |

## Diagnostics

All commands only observe; running them does not change the IK state.

- `ik_foot_diag` - short console report: model, REST H vs expected, drop limiter, per-leg state, followers
  with their engine error, rejected candidates near the feet, recent events, and a list of likely causes.
- `ik_foot_dump` - full state to `garrysmod/data/ik_foot/dump_<date>.json` (config, bone set, follower
  verdicts, current detailed sample, ~10 s history, events).
- `ik_foot_capture [seconds] [detail]` - record samples at 30 Hz (max 60 s) to `data/ik_foot/capture_<date>.json`;
  `ik_foot_capture_stop` saves early.
- `ik_foot_debug 0/1/2` - overlay off / basic / detailed. Colours: gray = animated foot, yellow = target,
  green = IK result (leg lines), magenta = engine read back, cyan = ground contact, orange = knee direction.
- `ik_foot_diag_history 0/1` (default 1) - cheap always-on history for the local player.
- `ik_foot_diag_print 0/1` (default 1) - rate-limited event lines in the console while debugging or capturing.

Data is recorded in three stages: `anim` (clean pose without IK), `solver` (what was computed) and
`engine` (bones read back after the model was drawn). A solver/engine difference means something between
our manipulation and the final bones did not behave as assumed. Events (`foreign_write`, `engine_mismatch`,
`follower_error`, `rest_jump`, `contact_lost`, `solver_miss`, `restep_loop`, `replant`, `teleport`, `nan`,
`process_error`) carry time, frame, leg, a count when repeated, and the relevant values.

## Troubleshooting

**Something looks wrong.** Turn on the overlay (`ik_foot_debug 2`) and run `ik_foot_diag`; its
"likely causes" list covers most problems. Overlay colours: gray = animation's foot, yellow = target,
green = IK result, magenta = what the engine drew, cyan = ground contact, orange = knee direction.

**Feet float or sink a little.** Adjust `ik_foot_sole_offset` (up if they sink, down if they float).
On an unusual model set `ik_foot_leg_length` to its real leg length.

**Feet ignore tall steps or low ground.** Raise `ik_foot_trace_start_offset` or `ik_foot_ground_distance`.

**Jitter while standing.** Raise `ik_foot_idle_velocity`, keep `ik_foot_stabilize_idle 1`, or try the
*Subtle* style.

**Stuck or broken after a model change or another addon.** `ik_foot_hard_reset`. If that is not enough:
`ik_foot 0`, change the player model and back, `ik_foot 1`.

**Reporting a bug.** Run `ik_foot_dump` right after it happens and attach the file. Serious events keep
~10 s of history before them (`incidents`), so the dump still shows what went wrong. A short
`ik_foot_capture 10` while reproducing helps even more.

## Known limitations

- Running fast up very steep stairs (a tread barely longer than the foot) can still leave a foot short
  of its tread for a moment.
- Maps with broken collision or unusual geometry can confuse the stair scan; it falls back to the
  animation when it cannot find a believable gait.

## For developers

```
lua/autorun/ik_foot.lua                    loader (server and client)
lua/autorun/client/cl_ik_foot_gui.lua      settings menu: the window, ik_foot_menu, spawn menu entry
lua/ik_foot/client/gui/
  cl_gui_base.lua          look, every setting shown, styles, presets, live status
  cl_gui_controls.lua      toggle, slider, setting row, cards, buttons
  cl_gui_pages.lua         one builder per menu page
lua/ik_foot/shared/sh_ik_foot_config.lua   settings: defaults, ranges, labels
lua/ik_foot/server/sv_ik_foot_sync.lua     relays player settings
lua/ik_foot/client/cl_ik_foot_sync.lua     sends your settings
lua/ik_foot/client/runtime/
  cl_ik_foot_context.lua   runtime table, per-player data (RT.Data), cvars, params
  ik_blend.lua             bone blend layer: adds / removes only our share (PAC aware)
  ik_profile.lua           model analysis: mesh, bind pose, bodygroups, disk cache
  ik_bones.lua             bone detection, bone set per player, model measuring, resets
  ik_ground.lua            ground traces, contact, stair scan
  ik_solver.lua            analytical two-bone leg IK
  ik_state.lua             per-player state, foot locks, springs, ankle height learning
  ik_stairs.lua            stair scan scheduling and the stair stepper
  ik_frame.lua             controller 1: helpers, start of the frame, ankle height
  ik_feet.lua              controller 2: ground under each foot, stepper, per-foot drop
  ik_body.lua              controller 3: body height, leg solve, followers, lean
  ik_controller.lua        controller: Calculate, the phases in order
  ik_apply.lua             writes the result to the bones
  ik_diag.lua              diagnostics: events, history, samples, engine read back
  ik_diag_report.lua       ik_foot_diag, ik_foot_dump, ik_foot_capture
  ik_diag_overlay.lua      debug overlay and hud
  ik_perf.lua              ik_foot_perf: per-stage timing on a live server
  cl_ik_foot_hooks.lua     per-frame pipeline (strip, read pose, solve, apply)
```

The runtime can be tested without the game: `pip install lupa`, then `python3 tests/run.py`.
It runs the solver against forward kinematics, bone detection on synthetic rigs, the PAC bone layer,
the menu on a Derma mock, simulated walks (stairs up and down, steep stairs, flat, curb, ramp, ledge,
player clips, stops, turns, strafing, drifting, teleports, 10 fps, pauses) and the full per-frame
pipeline on a fake engine. It exits non-zero on any failed check.

## Credits

Created by nikt_ani_nic
Inspired by https://steamcommunity.com/sharedfiles/filedetails/?id=1605334558

## License

Copyright (C) 2026 nikt_ani_nic

This program is free software: you can redistribute it and/or modify it under the terms of the GNU
General Public License as published by the Free Software Foundation, either version 3 of the License,
or (at your option) any later version. It is distributed WITHOUT ANY WARRANTY; see [LICENSE](LICENSE)
for the full text.

The Steam Workshop description is kept in [`workshop_description.txt`](workshop_description.txt).
