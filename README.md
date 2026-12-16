# IK Foot System

**Version 0.51** - in-game diagnostics, follower/PAC/REST H fixes (0.50: real stair stepping, analytical leg IK, robust bone detection)

**Version 0.51** · [Changelog](CHANGELOG.md)

## What it does

- Analytical two-bone leg IK (law of cosines) that hits the exact foot target, rig-axis independent
- Procedural stair gait: one stair per step, alternating feet, toe-clearance arcs (up and down)
- Smooth body height on stairs: Source's per-step origin pops are absorbed in world space
- Body height derived from real leg reach (supporting feet only), knee-fold limit, landing absorption
- Per-foot ground sampling with edge clustering, foot lock against height flicker
- Foot alignment to slopes, only while the foot is actually planted
- Automatic bone detection: body root from the hierarchy (not "bone 0"), only skinned extra roots follow the body
- Per-model mesh analysis (sole height, skinned bones) used automatically for every player
- Zero-latency pose (computed in PrePlayerDraw, once per frame)
- PAC3 compatibility (additive bone blending)
- Debug visualization (contacts, IK targets, knee lines, stair profile)
- Preset system for quick configuration switching

## What's New in 0.51

Fixes found in a full review of the per-frame pipeline. "Verified" below means the offline tests
(`tests/run.py`, fake engine).

- Bone layer composed rotations per euler component. With any other rotation on the same bone
  (another addon, a PAC bone part on a leg) the drawn foot ended up away from the solver's result
  (2.2 units for a 25/30/-20 deg foreign rotation in the test). Rotations are now composed; with PAC
  parts on our bones the parts' share is recovered every frame so PAC's next reset reproduces the drawn pose.
- Foot followers parented to the thigh or calf (not only to the pelvis) now get the foot's transform.
  Detection records a verdict for every candidate and rejects bones that sit between both feet (skirt hem),
  are tall (coat tail), belong to the other leg, sit under the spine/lean bone, are helpers, or already
  inherit the foot. The foot centre falls back to toe vertices, then to the lowest mesh region, instead of
  the current (possibly stale) bone matrix.
- REST H has an expected value from the model's bind pose ankle height (scaled with the model) and rejects
  reads outside it. Independently, a sudden deviation is only learned if it persists for 1 s.
- Stepper: feet on turned/diagonal stairs no longer straddle an edge (heel, centre and toe must share one
  surface); low frame rates run the stepper in sub-steps (10 fps used to skip four stairs); a trailing foot
  that is about to fall out of reach lifts early instead of being teleported; a settle step started while
  standing finishes with the body when walking off.
- Teleports reset the smoothed state; stair-pop detection includes the ground entity's velocity (lifts);
  the foot lock uses the same ground height as the unlocked path (no 2 unit pop when it engages);
  leg length is cached per model scale; NaN angles from bone matrices are rejected; frame time is no
  longer capped at 1/20 s.
- Ground traces ignore player clip brushes (invisible ramps many maps put over stairs). The feet stood on
  the ramp, up to a step above the treads, and the stair stepper never saw steps there.
- A foot over a ledge or a gap no longer reaches for the ground below it. Ground more than a step below
  the player only counts when it can be reached in walkable steps (stairs); otherwise the body crouched to
  its limit (25 units at a 30 unit ledge in the test) with the leg still dangling.
- After a pause in drawing the player (first person, out of view, IK switched off) the IK starts fresh
  instead of resuming from the old locks and springs (the body was 10 units off after 0.3 s on stairs).
- Settings received over the network are range-checked on every client and NaN falls back to the default;
  presets can only set the addon's own cvars.
- Slopes: planted feet floated up to 6 units above a 27 deg ramp walking up and sank 2.4 units into it
  walking down. Three causes: anti-clip compared the five ground samples flat (the toe sample on an upslope
  is higher only because of the slope), the foot lock held a fixed height while the animation slid the
  foot along the slope, and the per-foot smoothing lagged behind the origin climbing the slope. Samples
  are now compared along the plane the sole will be turned to, the lock holds the ground plane, and only
  what that plane does not explain (edges, seams) is smoothed. Now 0 to 1.3 units on the same ramp
  (the default 80 % foot alignment leaves about 0.8 by geometry).
- When a supporting foot lifted off, its reach limit vanished within a frame or two and the body shot up
  (3 units in one frame walking up a ramp, 0.9 stepping onto a curb). The limit is now released over
  0.2 s (tightening still applies at once), for the animation's own feet; the stair stepper is unchanged.
- Stairs: the body height now follows the staircase instead of the feet. The per-foot requirements change
  in jumps whenever a foot lifts off or lands, so the body went down stairs in bursts and the landing foot
  was left up to 2.6 units short of its tread. The scanned profile under the hips, averaged over one tread
  depth, is a straight ramp through the tread centres; the body rides it, aimed ahead by the walking speed,
  crouched as much as the feet turned out to need (learned within a step or two). The foot requirements
  remain a floor. Going down (test): landing foot short 1.9 -> 0 units, body jerk 2.7 -> 1.8 (walk) and
  6.7 -> 1.9 (run). `ik_foot_dump` shows the learned `stair_crouch`; the drop limiter reads `stair_line`.
- Stair entry: the stepper seeded feet on the floor before the stairs at the start of the scan window
  (20 units behind the body, which then crouched on flat ground), let the animation's planted foot step
  first while its lifted one waited (left 25 units behind at a run) and sent the first foot straight
  onto the first step from far away. Feet now start where they stand, the animation's lifted foot steps
  first, and the floor is walked up to the stairs. The stair crouch is a peak hold seeded from the
  rise, so the first steps are covered too. Body jerk (test, previous -> now): walk down 2.7 -> 0.4,
  run down 6.7 -> 1.1, walk up 0.63 -> 0.42, run up 4.3 -> 3.2; feet reach their treads in every case.
- Standing on stairs while being moved sideways slower than walking (pushed, sliding): the stair
  stepper only measured along the stairs and placed feet relative to where the stairs were scanned, so
  both feet stayed behind (18 units after 4 s in the test, a teleport later). Feet now follow with
  steps, measured and placed relative to the body; moving off the scanned line rescans.
- Diagnostics: `restep_loop` counted the last steps of a walk after every stop (thousands of false
  alarms); it now counts only steps started while standing. Serious events (big solver misses,
  replants, re-step loops, engine mismatches, NaN, errors) keep ~10 s of history before and 2 s after
  them as `incidents` in `ik_foot_dump`, so a later dump still shows what happened.
- Cost: the stair scan (41 traces) ran every 0.12 s even standing still or on flat ground. It now
  follows motion and, over smooth ground, only looks as often as it must to find stairs in time, ahead
  of the player only. Hot trace code reuses its vectors. Test: traces per frame walking on flat ground
  20 -> 14, standing 15 -> 10.5, on stairs 17 -> 13; Vector allocations per frame about -25 %.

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
- **Presets** - save, load and delete your own setups (`data/ik_foot_presets.txt`, same format as before).
- **Diagnostics** - live status, the overlay, buttons for the report, dump and recordings.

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

## What's New in 0.50

### Stairs ("climbs several steps at once" - fixed)
- Root cause: the old procedural stepper only moved the point where the ground was traced. The visible foot
  still followed the walk animation, whose stride covers 2-4 treads, so the character visibly skipped stairs.
- New stair stepper: a ground profile is scanned along the movement direction and split into treads. Each
  foot is placed on a real tread, alternating, `ik_foot_stair_treads_per_step` treads ahead of the other foot.
  The foot rises first and moves forward late when climbing (and the reverse when descending), so it clears the
  step edge.
- Treads per step only goes up when one tread per step would exceed `ik_foot_stair_max_cadence`
  (GMod's 200 u/s is ~3.8 m/s, so at that speed it takes two stairs per step, like a person would).
  At sprint speeds where no believable stair gait exists it blends back to the animation.
- Standing still on stairs, a foot left far from under the body takes one calm step onto the tread under the hips.
- Source moves the player origin up a whole step in one tick. The body used to pop by the full step height;
  those discrete jumps are now detected and absorbed, with adaptive smoothing on fast climbs.

### Bone detection ("hair bones were moved too")
- The body offset was always applied to bone 0, and every bone with no parent was moved along with it.
  On models with extra bones (hair/accessory roots, helper/IK/attachment bones, bones merged in by
  `$includemodel`) that moved bones that should never be touched.
- The body root is now the topmost ancestor of the thigh bones. Extra root bones only follow the body when
  mesh vertices are actually skinned to them (or their children) and they are not helper bones by name.
- Leg chains are validated (calf under thigh, foot under calf). Rigs with non-ValveBiped names are detected
  through the hierarchy, skipping twist bones. Broken rigs are rejected instead of half-applied.
- Manipulations are removed from the old bone indices when a model changes.
- Foot followers: geometry skinned around a foot to bones that are not children of the foot (shoes hanging
  off the pelvis on some models) now gets the same transform as the solved foot instead of staying behind.
- PAC3: with pac parts worn, pac defers bone manipulations by a frame; the IK now writes its own delta
  directly and mirrors it into pac's bone table, so it never computes on top of its own previous result.

### Math
- Old knee solve: `asin(lift / (leg/2)) * 1.7` applied as thigh -k / calf +k. That keeps the calf parallel
  to the animation, so the foot moved forward by l*sin(k) and up only l*(1-cos(k)); the 1.7 "boost" hid it.
  Replaced by an exact two-bone solve (verified numerically: 0 error over 400 random poses and rig conventions).
- Cvars that were scaled twice (auto-detect wrote model-sized values that were then multiplied by the model
  scale again) are now reference-skeleton units, scaled once. Old stored values are migrated automatically.
- `ik_foot_sole_offset` now also works on flat ground (it was clamped away before).
- The foot lock actually affects the pose now (it only fed the debug overlay before).
- Body lean rotates around the real body axes (the old roll on Spine1 was a twist) and leans into
  acceleration instead of velocity.

### Performance
- 5 traces per foot instead of 9 hull traces, with a table filter instead of a Lua callback per entity.
- Stair profile scanned at most every 0.12 s, stepper ground traces only when a foot lands.
- Params read once per frame, IK skipped beyond 3000 units, no per-frame resets while disabled.

### Other
- Single loader `lua/autorun/ik_foot.lua` (the generic `lua/autorun/init.lua` could be overridden by any other addon).
- Remote players no longer read 0 for every param before the server has networked them.
- Client re-sends its config periodically so a rate-limited update can't leave the server out of sync.

| Page | What's there |
| --- | --- |
| Quick setup | Main switches, debug overlay, four style presets (Default, Subtle, Responsive, Grounded), live status |
| Ground, Legs & feet, Stairs, Body, Automation | Every setting with a plain explanation; a blue bar marks changed values, the arrow resets one |
| Performance | IK on other players and up to which distance (client only, not sent to the server) |
| Presets | Save, load and delete your own setups (`garrysmod/data/ik_foot_presets.txt`) |
| Diagnostics | Status, overlay, report / dump / recording buttons |
| About | Version, credits, command list |

Version 0.50. Feedback welcome.

## Console variables

Values marked *(ref)* are in units of a reference 45 unit leg and scale with the model automatically.

Values marked *(ref)* are in reference-skeleton units (45 unit leg) and scale with the model automatically.

### General
- `ik_foot` - enable/disable IK foot system (default: 1)
- `ik_foot_lean` - enable/disable body leaning (default: 0)
- `ik_foot_debug` - debug visualization level 0-2 (default: 0)
- `ik_foot_smoothing` - body/foot height smoothing, higher = snappier (default: 17)

### Ground Detection
- `ik_foot_ground_distance` - ground trace distance *(ref)* (default: 70)
- `ik_foot_trace_start_offset` - trace start height above the player origin *(ref)* (default: 30)
- `ik_foot_sole_offset` - extra sole offset on top of the automatic mesh correction (default: 0)

### Leg & Foot
- `ik_foot_leg_length` - leg length override, 0 = measured from bones (default: 0)
- `ik_foot_rotation_scale` - how much planted feet align to the slope (default: 0.8)
- `ik_foot_rotation_smoothing` - slope alignment smoothing (default: 20)
- `ik_foot_lock_strength` - foot planting stickiness (default: 0.85)
- `ik_foot_release_speed` - foot speed that releases a planted foot (default: 65)

### Stairs
- `ik_foot_stair_stepper` - procedural stair stepping (default: 1)
- `ik_foot_stair_treads_per_step` - minimum stairs per step (default: 1)
- `ik_foot_stair_max_cadence` - max steps per second before taking more stairs per step (default: 8)
- `ik_foot_stair_step_lift` - foot clearance over step edges *(ref)* (default: 3)
- `ik_foot_stair_step_min_height` / `ik_foot_stair_step_max_height` - step heights treated as stairs *(ref)* (default: 3 / 20)
- `ik_foot_moving_surface_max_speed` - stairs on surfaces faster than this use the animation (default: 45)

### Body & Stability
- `ik_foot_uneven_drop_scale` - extra body drop per unit of height difference (default: 0.15)
- `ik_foot_extra_body_drop` - extra body drop when a foot is lower than the origin *(ref)* (default: 0.3)
- `ik_foot_extra_body_drop_uneven` - extra body drop on uneven ground *(ref)* (default: 1.2)
- `ik_foot_max_body_drop` - maximum body drop *(ref)* (default: 24)
- `ik_foot_stabilize_idle` - keep feet locked while idle (default: 1)
- `ik_foot_idle_velocity` - idle detection velocity threshold (default: 5)

### Automation & Safety
- `ik_foot_auto_model_detect` - use the per-model mesh analysis and announce it on model change (default: 1)
- `ik_foot_anti_clip` - rest feet on the highest point under them instead of the average (default: 1)
- `ik_foot_dynamic_sole` - calibrate the ankle height from the animation at runtime (default: 1)

Removed: `ik_foot_high_foot_bend_boost` (compensated the old wrong knee formula),
`ik_foot_stair_sequence_window`, `ik_foot_stair_release_multiplier`, `ik_foot_stair_adaptive_maxstep`.

## Running the tests

The runtime can be tested without Garry's Mod: `pip install lupa` then `python3 tests/run.py` (solver, bone detection, PAC bone layer, stair/flat/curb/ramp walks with stops, turns, strafing, teleport and 10 fps, REST H bad reads, and the whole per-frame pipeline on a fake engine incl. dump/capture JSON). It exits non-zero on any failed check.

## Usage

1. Give me your soul
2. Subscribe to the addon on Steam Workshop
3. Start a game
4. Use `ik_foot_menu` command or find it in the spawn menu under Utilities > User > IK Foot Settings
5. Adjust settings to your preference or load a preset
6. Walk around on uneven terrain to see the effects



## Troubleshooting & Fixes (when it inevitably breaks)

### Foot hovering above ground

**what's happening:**
foot floats slightly above terrain, especially on weird slopes or edges

**why:**
trace isn't reaching far enough or sole offset is off

**fix:**
- increase `ik_foot_ground_distance`
- tweak `ik_foot_sole_offset`
- if model is cursed, set `ik_foot_leg_length` to the real leg length (0 = auto)

---

### Feet clipping into the ground

**what's happening:**
foot goes into the floor like it's not solid

**why:**
anti-clip is off or contact detection is garbage

**fix:**
- enable `ik_foot_anti_clip 1`
- adjust `ik_foot_sole_offset`

---

### IK just stops working

**what's happening:**
no movement, feet freeze, or system just gives up

**why:**
state desynced / model changed / something (PAC3, probably) touched bones

**fix (quick version):**
- `ik_foot 0`
- change playermodel to anything else
- change back
- `ik_foot 1`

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
| `ik_foot_diag` | Short report in the console: model, measurements, limits, recent events, likely causes |
| `ik_foot_dump` | Full state to `garrysmod/data/ik_foot/dump_<date>.json` |
| `ik_foot_capture [seconds] [detail]` | Record up to 60 s at 30 Hz to `data/ik_foot/capture_<date>.json` |
| `ik_foot_capture_stop` | Stop a recording early and save it |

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
- 0.51 fixes were verified in the offline simulation; real-game feedback is welcome.

## For developers

```
lua/autorun/ik_foot.lua                    loader (server and client)
lua/autorun/client/cl_ik_foot_gui.lua      settings menu
lua/ik_foot/shared/sh_ik_foot_config.lua   settings: defaults, ranges, labels
lua/ik_foot/server/sv_ik_foot_sync.lua     relays player settings
lua/ik_foot/client/cl_ik_foot_sync.lua     sends your settings
lua/ik_foot/client/runtime/
  cl_ik_foot_context.lua   runtime table, cvars, per-player params
  ik_blend.lua             bone blend layer: adds / removes only our share (PAC aware)
  ik_profile.lua           model analysis: mesh, bind pose, bodygroups, disk cache
  ik_bones.lua             bone detection, bone set per player, model measuring, resets
  cl_ik_foot_hooks.lua     per-frame pipeline (strip, read pose, solve, apply)
  ik_ground.lua            ground traces, contact, stair scan
  ik_state.lua             per-player state, foot locks, stair stepper
  ik_controller.lua        targets, body height, foot alignment
  ik_solver.lua            analytical two-bone leg IK
  ik_apply.lua             writes the result to the bones
  ik_diag.lua              overlay, events, history, report, dump, capture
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

## Steam Workshop Description (BBCode)

```bbcode
[h1]IK Foot System[/h1]
[i]Real-time inverse kinematics foot placement for Garry's Mod[/i]

Player models in vanilla GMod treat the ground like a vague suggestion.
Stairs? Optional. Slopes? Theoretical. Dead bodies? Apparently air.

This addon fixes that.

IK Foot System dynamically adjusts player feet to uneven terrain using inverse kinematics. Your character actually reacts to what they're standing on instead of pretending the map is a perfectly flat showroom.

More grounded. More natural. Less accidental levitation.

[h2]What It Adapts To[/h2]

[list]
[*]Stairs (yes even the cursed uneven ones)
[*]Hills and mountains
[*]Slopes and angled props
[*]Vehicles
[*]Random map geometry
[*]Dead bodies (enemy ones obviously we're civilized)
[/list]

If you can stand on it the system will try to respect it.

[h2]Features[/h2]

[list]
[*]Dynamic foot placement on uneven terrain
[*]Critically damped spring smoothing
[*]Automatic body height adjustment based on ground level
[*]Multi-point per-foot ground sampling
[*]Per-foot world-space locking and swing detection
[*]Configurable foot rotation to match surface angles
[*]Optional body leaning
[*]Idle stabilization to prevent jittering
[*]PAC3 compatibility (additive bone blending)
[*]Debug visualization modes
[*]Preset system for quick configuration switching
[*]Auto model detection and configuration
[*]Anti-clip guard for ground penetration
[*]Dynamic sole correction feedback loop
[/list]

[h2]Console Commands[/h2]

[list]
[*][b]ik_foot_menu[/b] - Opens the configuration menu
[*][b]ik_foot_hard_reset[/b] - Nuclear reset of all IK state
[*][b]!ikfoot[/b] or [b]/ikfoot[/b] - Chat commands to open the menu
[/list]

Menu location:
Spawn Menu > Utilities > User > IK Foot Settings

[h2]Configuration (ConVars)[/h2]

Fully configurable via console variables:

[list]
[*][b]ik_foot[/b] - Enable/disable system (default: 1)
[*][b]ik_foot_lean[/b] - Enable/disable body leaning (default: 0)
[*][b]ik_foot_debug[/b] - Debug visualization level (default: 0)
[*][b]ik_foot_smoothing[/b] - Height smoothing (default: 17)
[*][b]ik_foot_ground_distance[/b] - Ground trace distance (default: 70)
[*][b]ik_foot_trace_start_offset[/b] - Trace starting height offset (default: 30)
[*][b]ik_foot_sole_offset[/b] - Extra sole offset (default: 0)
[*][b]ik_foot_leg_length[/b] - Leg length override, 0 = auto (default: 0)
[*][b]ik_foot_rotation_scale[/b] - Foot slope alignment (default: 0.8)
[*][b]ik_foot_lock_strength[/b] - Foot planting stickiness (default: 0.85)
[*][b]ik_foot_release_speed[/b] - Foot release speed threshold (default: 65)
[*][b]ik_foot_stair_stepper[/b] - Procedural stair stepping (default: 1)
[*][b]ik_foot_stair_treads_per_step[/b] - Minimum stairs per step (default: 1)
[*][b]ik_foot_stair_max_cadence[/b] - Max stair steps per second (default: 8)
[*][b]ik_foot_stair_step_lift[/b] - Foot clearance over step edges (default: 3)
[*][b]ik_foot_uneven_drop_scale[/b] - Body drop scaling on uneven terrain (default: 0.15)
[*][b]ik_foot_extra_body_drop[/b] - Base body drop amount (default: 0.3)
[*][b]ik_foot_extra_body_drop_uneven[/b] - Additional body drop on uneven ground (default: 1.2)
[*][b]ik_foot_max_body_drop[/b] - Maximum body drop (default: 24)
[*][b]ik_foot_stabilize_idle[/b] - Stabilize when idle (default: 1)
[*][b]ik_foot_idle_velocity[/b] - Idle detection threshold (default: 5)
[*][b]ik_foot_auto_model_detect[/b] - Auto-detect model settings (default: 1)
[*][b]ik_foot_anti_clip[/b] - Foot anti-clip guard (default: 1)
[*][b]ik_foot_dynamic_sole[/b] - Runtime ankle height calibration (default: 1)
[/list]

[h2]Usage[/h2]

[list=1]
[*]Offer your soul.
[*]Subscribe to the addon.
[*]Launch Garry's Mod.
[*]Open the configuration menu.
[*]Walk over questionable terrain and admire your character finally understanding gravity.
[/list]

(Soul offering remains optional.)

[h2]Source Code[/h2]

[url=https://github.com/niktaninic/IK-Foot-System]https://github.com/niktaninic/IK-Foot-System[/url]

Fork it. Modify it. Optimize it. Pretend you would have written it cleaner.

[h2]Development Status[/h2]

[b]Version 0.50 - Current Release[/b]

[h2]What's New in 0.50[/h2]

[list]
[*]Fixed the long standing stair bug: the character no longer climbs several stairs per step. A real stair gait places each foot on its own tread, alternating feet, with toe clearance going up and down.
[*]Smooth body height on stairs (Source's per-step origin jumps are absorbed).
[*]Exact two-bone leg IK replaces the old approximate knee formula.
[*]Fixed bone detection: the body root comes from the skeleton hierarchy and only skinned extra roots follow the body, so hair/helper/attachment bones on models with many bones are no longer moved by mistake.
[*]Automatic per-model analysis (sole height, skinned bones) for every player.
[*]No more one-frame pose lag, fewer and cheaper traces.
[/list]

[h2]Troubleshooting (when it inevitably breaks)[/h2]

[b]Foot hovering above ground[/b]
Trace isn't reaching far enough or sole offset is off.
→ Increase [b]ik_foot_ground_distance[/b], tweak [b]ik_foot_sole_offset[/b], or bump [b]ik_foot_leg_length[/b] if your model is cursed.

[b]Feet clipping into the ground[/b]
Anti-clip is off or contact detection is having a bad day.
→ Enable [b]ik_foot_anti_clip 1[/b] and [b]ik_foot_dynamic_sole 1[/b]. Adjust [b]ik_foot_sole_offset[/b].

[b]IK just stops working[/b]
State desynced, model changed, or something (PAC3 probably) touched the bones.
→ Quick fix: [b]ik_foot 0[/b] → change model → change back → [b]ik_foot 1[/b]
→ Nuclear option: [b]ik_foot_hard_reset[/b]
Yes this actually fixes most problems. Don't ask.

[b]Character leaning forward / doing the michael jackson[/b]
Body drop or crouch transition got weird.
→ Lower [b]ik_foot_extra_body_drop[/b], [b]ik_foot_extra_body_drop_uneven[/b], check [b]ik_foot_max_body_drop[/b].

[b]Feet jittering when standing still[/b]
Idle detection too sensitive or smoothing too low.
→ Increase [b]ik_foot_smoothing[/b] and [b]ik_foot_idle_velocity[/b]. Make sure [b]ik_foot_stabilize_idle 1[/b].

[b]IK breaks after changing playermodel[/b]
Cached bone/model data no longer matches reality.
→ [b]ik_foot 0[/b] → switch model → switch back → [b]ik_foot 1[/b]
→ Or just: [b]ik_foot_hard_reset[/b]

[b]Quick recovery (do this before tweaking 50 sliders):[/b]
1. [b]ik_foot 0[/b]
2. Change playermodel
3. Change back
4. [b]ik_foot 1[/b]
5. Still broken? → [b]ik_foot_hard_reset[/b]
This fixes like 90% of issues.

[i]Some maps are just bad. Weird geometry, broken collisions, etc. The system tries its best but it's still Source engine. If something looks cursed, it probably is.[/i]

[h2]Credits[/h2]

Created by [b]nikt_ani_nic[/b]
Inspired by:
[url=https://steamcommunity.com/sharedfiles/filedetails/?id=1605334558]Original inspiration addon[/url]
```
