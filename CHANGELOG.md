# Changelog

Detailed notes per version. "Test" numbers come from the offline simulation in `tests/` (fake engine).

## Unreleased

- Removed `ik_foot_capture` / `ik_foot_capture_stop` and the recording buttons: `ik_foot_dump` already keeps
  ~10 s of history and the seconds around serious events, which covers bug reports.
- Code comments explain why the code is the way it is now; the stories of what it used to do live in
  this changelog and the commit messages.
- Big files split by job: the controller into `ik_frame` / `ik_feet` / `ik_body` / `ik_controller`, the
  stair stepper into `ik_stairs`, diagnostics into `ik_diag` / `ik_diag_report` / `ik_diag_overlay`. No file
  is over ~540 lines now. Same code, identical test output.
- Player settings travel as one `net` message per change instead of ~25 networked variables per player. The
  server keeps everybody's settings, relays a change to the other players only when something changed, and
  hands a new client everybody's settings once its Lua is running. Clients keep them by UserID and forget
  players who leave. Values are range checked on the server and again on use. Sync protocol 4.
- Everything the IK keeps per player is in one table, `ply.IKFoot` (`RT.Data(ply)`), instead of 21 separate
  `ply.IK*` fields on the entity that another addon could collide with.
- Code layout: the settings menu (1140 lines in one file) is split into `lua/ik_foot/client/gui/`
  (base, controls, pages) plus the window; `CreateGUI`, `BuildBoneSet` and `ProcessPlayer` are built from
  named steps. Behaviour unchanged, the test output is identical before and after.
- README: one section per topic; the version history lives only in this file. The stale 0.50 Workshop text
  that was pasted into the README is gone (`workshop_description.txt` is the current one, now also
  mentioning bodygroups, the LOD and the license).
- `ik_foot_perf [seconds]`: times the IK on every player per stage (removing offsets, our bone setup,
  reading the pose and solving, applying), counts solves and LOD skips, worst frame, most expensive players.
  Off it costs one flag check per stage. The draw's own bone setup is the engine's and is reported as about
  the same as ours.
- The debug overlay level is no longer sent to the server and every other client with the rest of the
  config (`localOnly` in the config; sync protocol 3). New `tests/test_sync.lua` covers the round trip.
- Licensed under the GNU GPL v3 (or later), see `LICENSE`.
- An error in the per-frame IK now takes off whatever it had already applied and marks the player
  inactive (like "no skeleton" does). An error half way through applying left offsets on the bones, and a
  far player could be skipped by the LOD for a few frames "keeping" offsets that were not there.
- `cl_ik_foot_context.lua` (1300 lines) split by job: `cl_ik_foot_context.lua` (cvars, params),
  `ik_blend.lua` (bone blend layer), `ik_profile.lua` (model analysis, disk cache), `ik_bones.lua` (bone
  detection, bone sets, resets). Same code, the test output is identical before and after.
- `addon.json` ignores `CHANGELOG.md`, `workshop_description.txt`, `LICENSE` and `.github/` (gmad only packs
  whitelisted files).
- GitHub Actions runs the offline tests on every push and pull request.
- Bodygroups: the model analysis read the mesh with every bodygroup on its first option, so shoes or
  boots that live in a bodygroup (outfit choices) were never found as foot followers and stayed behind
  when the IK moved the feet. The player's own bodygroups are analysed now, cached per model and outfit
  (memory and disk), and an outfit change rebuilds the bone set. The mask uses the Source engine's body
  value encoding. `ik_foot_profile_model` prints your bodygroups, the mask and the vertex counts for mask 0
  vs yours (and the bones only your outfit has). A mask that comes back without bone weights falls back to
  mask 0, the old behaviour.
- "No skeleton" (model still loading, a sit addon moving the player away from its bones) no longer climbs
  to hard resets: it used to zero other addons' bone manipulations every couple of seconds, and with the
  new give-up it would have switched the IK off for good. It now stops at the harmless reset and comes back
  with the skeleton (test: 30 s without a skeleton, 0 hard resets, IK back afterwards).
- A player leaving the IK (disabled, out of range) no longer carries LOD-skipped frames into its next run.
- The debug overlay of LOD players no longer flickers on skipped frames.
- The menu says "Stopped after repeated errors" when the IK gave up on your model, instead of "not drawn
  (first person?)". `ik_foot_profile_model` is in the About page's command list.
- Ground height queries for stair placement and the drop-off walk use a light trace (`Ground.TraceZ`)
  instead of a full sample with its table and vectors (up to ~20 in a row per placement).
- Model analysis is kept on disk (`data/ik_foot/models/*.json`, a few KB per model), keyed by the model
  path, the `.mdl` file size and the bone count. A model seen once is not read again next session or after
  a map change; a changed model, another skeleton or a broken file mean a fresh analysis. A model on disk
  also skips the one-new-model-per-0.3 s queue. `ik_foot_hard_reset` forgets the disk copy too.
- Every first look at a model is timed (mesh read / scan / bind pose, vertex count): printed when it takes
  50 ms or more (always with the debug overlay), and in `ik_foot_dump` as `analysis_timing`.
  `ik_foot_profile_model [lod|all]` measures it on demand and compares lower LODs, to see whether a cheaper
  mesh would give the same sole height and foot size.
- A model that breaks the IK every time no longer goes round the reset ladder forever (~9 hard resets per
  10 s at 20 fps in the test, ~19 above, each one zeroing other addons' manipulations on those bones too).
  After 3 hard resets within 30 s the IK switches off for that player, says so once in the console, and
  stays off until the model changes or `ik_foot_hard_reset`.
- Walking on flat ground no longer builds two fresh stair-stepper feet (with their history tables) every
  frame for every player: they are reset once when the stepper has blended out.
- "Reset all settings" now also resets the Performance and Diagnostics settings (others, distance, LOD,
  history, console print), and presets save and load them too.
- First sight of a model: the mesh scan keeps only the vertices near the bottom instead of a copy of
  every vertex, and other players get at most one new model analysed per 0.3 s (the rest keep their plain
  animation a moment longer; your own character never waits). The engine's mesh read is one call that can
  not be spread over frames.
- Distance LOD for other players (`ik_foot_lod_distance`, default 1000, in the Performance page). Beyond it
  a player is solved every 2nd frame, every 3rd at twice the distance, at most every 4th and never more
  than 0.1 s apart. Skipped frames keep the last offsets on the bones and skip both bone setups; the
  next update steps the springs over the whole gap. Your own character is always every frame.
- Errors in the per-frame IK used to print only with `ik_foot_debug` on, so for everyone else the feet
  just stopped working without a word. Every new error message now prints once (repeats quiet for a
  minute, every 5 s with debug on), with a hint to `ik_foot_dump`.
- Failure escalation: `ResetPlayer` wiped the fail counter, so below ~20 fps the reset cooldown ran out
  before the count could climb again and the hard reset never came (soft recover -> reset, forever).
  The count now survives the reset. Covered by a pipeline test at 10 fps.
- `Controller.Calculate` (700 lines) and `State.UpdateStepper` (350 lines) split into named phases, magic
  numbers named, the per-frame closures gone. The stair / pipeline simulation prints the exact same
  numbers before and after.
- Less garbage per frame: bone lists cached on the bone set, blend bookkeeping reuses its tables and
  vectors, stepper argument table reused. Measured in the fake engine: strip + apply ~17 % fewer bytes,
  `Calculate` itself barely changed (~0.5 %, almost everything there is trace and result vectors).

## 0.51

Also in 0.51: a new settings menu (pages, search, style presets, per-setting explanations and reset buttons), client-only performance options for other players (`ik_foot_others`, `ik_foot_max_distance`) and in-game diagnostics (`ik_foot_diag`, `ik_foot_dump`, `ik_foot_capture`). Steep stairs: a foot no longer plants on the edge of the step above when going down.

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

## 0.50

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
- Removed cvars: `ik_foot_high_foot_bend_boost` (compensated the old wrong knee formula),
  `ik_foot_stair_sequence_window`, `ik_foot_stair_release_multiplier`, `ik_foot_stair_adaptive_maxstep`.
