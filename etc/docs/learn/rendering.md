<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":435,"summary":"Use the rendering, Engine and Museum APIs, edit scenes, and verify player and world behavior with captures and native diagnostics."} -->
# Rendering

The Engine opens models, edits scenes and runs the Museum game. The Museum is
an authored island and exhibition hall built with the same viewer, character
and physics APIs available to other programs.

Prerequisites: a working [native build](build.md), the repository assets, and
a supported display/backend for interactive rendering. See the [UI guide](ui.md)
for window, input and toolkit APIs, and [UI verification](ui.md#verification)
for host/backend checks.

## Launch the Engine

Run these commands from the repository root:

```bash
./make ny etc/labs/editor.ny -- --engine -vk
./make run etc/labs/editor.ny -- --engine -vk --museum-terrain
./make ny etc/labs/editor.ny -- --engine -vk --empty
./make ny etc/labs/editor.ny -- --engine -vk --studio load etc/assets/models/Suzanne.glb
./make ny etc/labs/editor.ny -- --engine -vk --museum --studio --camera "Museum / East concourse"
./make ny etc/labs/editor.ny -- --engine -vk --museum --studio --camera Contacts --physics "step 120"
```

For a shorter edit and play cycle, compile just the Museum and its scene
host. This excludes the editor workspace and uses the same scene startup,
renderer and game hooks as the scripted Engine.

```bash
build/release/ny-full -O2 --run=none -o build/museum etc/labs/demo/museum.ny
build/museum --engine -vk --museum
NY_PLAY=1 build/museum --engine -vk --museum
```

The first invocation opens the overview. The second enters the walk camera
and runs the player, physics and HUD. Compare frame rates in the same camera
with the same backend, resolution, lighting and anti-aliasing. For a repeatable
first-person test, set `NY_SAVE=0 NY_HELD=2 NY_PLAY=1` and use the same station.

Play defaults to FXAA on compatible GPUs. Use **Options → Graphics** to
choose anti-aliasing. Hardware OpenGL offers FXAA and Vulkan also offers TAA
on supported targets. The HUD is drawn after edge smoothing. Set
`NY_UI_FXAA=0 NY_UI_TAA=0` to opt out of the play default. Saved settings
take precedence. **Display** includes limits through 360 FPS, and
**Gameplay** lets you resize the crosshair and hit markers from 65% to 160%.

`./make run` is an alias for `./make ny`. With the normal repository defaults,
both build and launch `build/release/ny`, whose compiler is the adjacent
`ny-full`. The launcher rebuilds changed compiler targets and refreshes the
core source bundle when needed. An explicit debug build or `BUILD_DIR`
override selects that build instead; these commands do not depend on a
compiler found elsewhere on `PATH`.

The Engine starts in `museum:lab`, the practice scene. Use `--museum-terrain`
or `NY_MUSEUM_SCENE=terrain` to open the island and meadow.
An explicit model, `--empty`, and the ordinary code workspace keep their own
startup paths. The Museum is generated in memory and needs neither Blender
nor a saved Museum GLB.

Use **Scene** beside the editor tabs or **Ctrl+Shift+G** to open the active
`.glb` or `.gltf`. From a source tab, the same control resumes the viewport;
in Files or Quick Look it opens the selected model. Press it again, click
**Editor**, or use **Ctrl+Shift+M** to return. **Open tab** selects the asset in
the code editor; **Show in Files** reveals it in the sidebar. To keep a source
tab ready while starting in Scene:

```bash
./make ny etc/labs/editor.ny -- --engine etc/labs/editor.ny etc/assets/models/Suzanne.glb
```

The Engine console accepts `museum`, `museum lab`, `museum terrain`,
`museum pieces`, `museum motion` and `museum servo`. Motion is part of the
lab; Servo remains an isolated legacy rig scene. The physics fixtures (the
contact bay, the calibrated stair) stand in the lab; `--museum-chamber` is a
deprecated alias for the lab. Scene coordinates use metres and Y up.

## Generate and edit terrain

Open **Scene → Generate terrain** (in the compact menu, **Edit → Scene
tools → Generate terrain**) or launch a reproducible view from the
repository root. Add a source path before `load` to open a companion tab.

```bash
./make ny etc/labs/editor.ny -- --engine -vk --hot load terrain:42:alpine
```

Choose **River valley**, **Alpine ridges** or **Sandstone mesas**. The
terminal accepts `terrain 42 valley`, `terrain 42 alpine` and `terrain 42 mesa`.
Seeds range from 0 to 4294967295. The short form `load terrain:42` opens
the valley. Use `terrain prev` and `terrain next` to step through seeds.
`terrain copy` copies a reusable load command. Use `terrain regenerate` to
rebuild from the current seed and preset.
Regenerating keeps the camera and scene transform in place.

Automatic detail adapts each of the 16 patches to the camera. Toggle
**Full detail** or enter `terrain detail fine` to inspect all 8,192
triangles. Use `terrain detail auto` to resume adaptive selection,
`terrain info` to see the current recipe and triangle count, and
`terrain off` to unload the terrain.

With `--hot`, saving the terrain generator or its scene adapter rebuilds
the current field after a successful code swap. Shader saves are grouped
so one edit can update several includes. If a replacement shader fails
the Vulkan compile check, correct the source and save again. The active
pipelines stay available during that failure. Use `--no-hot` to disable
live editing.

## Inspect and edit a scene

Drop a local GLB or glTF onto Studio, or use **Ctrl+O**. A selection opens its
first supported model; a folder opens in Files. **Alt+Left** returns to the
previous folder. Bundled models live in
[`etc/assets/models/`](../../assets/models/); importer regression
assets, including the minimal replay triangle, live in its
[`tests/`](../../assets/models/tests/) directory.

**Alt+1** through **Alt+7** focus Scene, View, Render, Cam, Phys, Pose and Mesh
in the Studio inspector. A narrow inspector uses a section picker. Close a
popup or the terminal before using these shortcuts. **F10** opens the Studio
menu bar: arrows choose a heading or enabled command, Enter accepts, and
Escape closes the menu. The text editor uses **Shift+F10** for its context
menu.

**G/R/S** transform the selected scene root; **W/E/T** choose its gizmo, and
**Shift+Tab** toggles snapping. In Pose, select a joint and drag its ring;
**R** starts rotation and **X/Y/Z** choose the local axis. Escape cancels.
Double-click an XYZ component or press Enter to edit it; invalid or
out-of-range values preserve the previous transform. Middle drag pans;
Alt+left or Alt+middle drag orbits. Hold the right button to fly, then release
it to resume editing.

Choose a saved view in **Cam → Browse**. **Set A** and **Set B** remember two
views for the scene; **A** and **B** recall them. Recalling a camera exits walk
mode. Command-line camera numbers are one-based, but named views remain more
useful when the exhibition order changes.

| Named view | Inspection |
| --- | --- |
| `Museum / East concourse` | Hall scale, materials and exhibit lighting. |
| `Museum / Silhouette` | The vessel contour against its backdrop. |
| `Motion Lab` | Shoulder rotation, hand contacts and foot support. |
| `Hill climb`, `Ridge outlook` | Ascending and descending the graded paths. |
| `Miniatures / River Crossing` | Timber spans, support removal and small fragments. |
| `Miniatures / Construction Yard` | Block placement, unsupported clusters and reset. |

Use the current camera and clip lists in the inspector for material,
nonuniform-transform, UV, morph, skin, visibility and lighting studies;
their numeric positions are not an API. The mannequin and shoulder views
share `etc/assets/models/Player.glb` and its controller clips.

## Play controls

Starting with `--engine` enters first person with the editor closed. These
are the default game controls; the editor's transform keys have their own
context.

| Control | Action |
| --- | --- |
| Mouse, W/A/S/D | Look and move. |
| Shift, Space | Sprint; jump or mantle while moving toward a suitable ledge. |
| Ctrl, C | Ctrl crouches or starts a slide while sprinting. C goes prone. |
| X | Bash with a firearm. |
| Q/E, Z | Lean; tap Z to roll in the movement direction or forward. Holding it does not repeat the roll. |
| B | Release the current pose into physics, or recover from a fall. |
| F5 | Cycle first person, behind, front, free camera, then first person. |
| F2 | Switch directly between the player and free camera; Space rises and Ctrl descends in free camera. |
| F1, F3 | Toggle the editor and the performance HUD. Shift+F3 changes HUD detail. The controls guide is in the pause menu (Controls). |
| Escape | Release the captured pointer or close the current overlay. |
| Hold Tab | Open the equipment wheel and select on release. A short tap toggles Hands. |
| 0, 1–4 | Select Hands, Pulse, Relay, Fan or Ridge. |
| 5, 6 | Select the Katana or the AK-12 rifle. |
| F, G | Contextual pickup/use or swap; drop or throw the held object where supported. |
| LMB, RMB, R | Fire/use, aim/secondary action, and reload for ordinary weapons. A targeted miniature supplies the construction actions below. |
| V | Throw a grenade. |

Pulse fires once per press. Relay and the 30-round AK-12 fire while held.
Fan fires a central pellet surrounded by seven more. Empty magazines reload
automatically. Press **T** to inspect your weapon, buy parts and select a
finish. Gravity and Grapple fit on the muzzle. When you target a miniature,
**T** opens construction materials instead.

Select **Wings** on the Tab wheel and press **Space** in the air to glide.
Bank with **A/D**, boost with **Space**, roll with **Z** or loop with **S+Z**.
The wings hold their bank, upside down included, until you roll back. Holding
**S** or pulling the mouse carries you over the top.
Press **Ctrl** to fold the wings. At the water surface, press **Space** twice
to launch.

In **Phys → Display & navigation**, enable **Walk camera** and choose a first
person or shoulder view. Console commands include `physics follow`,
`physics walk`, `physics fly`, `physics left` and `physics kick`. A camera
return from free flight uses a walkable surface below it, or the previous
character position when no safe floor is available. The camera sweeps against
static geometry and the arms retract near walls. A dropped ragdoll keeps its
pose until recovery or reset.

For traversal checks, inspect foot contacts from the behind camera on stairs,
slopes and ledges. Sprint beside a suitable wall and jump; release Space and
press again to jump away. Release crouch to brake a slide. A Z tap just before
landing can queue a roll. The shared player modules own these poses, rather
than an exhibit-specific animation path.

## Construction at the hall miniatures

Point at a visible block or foundation in the River Crossing or Construction
Yard miniature to use its construction controls. These are real, editable
voxel scenes mounted on hall tables, with their own named cameras.
Construction is contextual; it does not occupy a weapon-wheel or numbered
inventory slot.

| Miniature control | Action |
| --- | --- |
| LMB / controller RT | Break the aimed editable block. |
| RMB / controller LT | Place the selected material on the adjacent face of an anchored block. |
| T / hold Back | Cycle the construction materials shown by the HUD. |
| R / controller Y | Reset the aimed miniature to its recipe. |

Targeting uses a six-metre reach and the nearest visible exhibit surface.
Hall geometry occludes the ray. Placement checks occupied cells, build
bounds, support, capacity and player overlap before changing the scene.
Reset applies only to the aimed exhibit and rejects a reset that would trap
the player. The HUD explains rejected actions.

Breaking support splits detached components into moving compound bodies.
Anchored blocks and falling fragments participate in player collision; the
miniatures continue to simulate and draw when another item is selected.
The equipped item remains selected when aiming at or away from a miniature.
The construction HUD identifies the target, and a held block appears once
the controls are ready; outside that context, the item keeps its ordinary
controls. Release the mouse buttons or controller triggers and any held
reset/material control after entering or leaving construction, or after a
wheel, modal or other blocked-input transition, before taking the next
action. Holding a trigger across that boundary must not edit a block or fire
the weapon. Construction requires active walking/play input; swimming,
gliding, climbing, rolling, mantling, ragdoll and recovery states block it.

The scene recipe lives in
[`museum/miniatures.ny`](../../../core/os/render/viewer/museum/miniatures.ny),
using [`voxel/diorama.ny`](../../../core/os/render/viewer/voxel/diorama.ny).
[`voxel/construction.ny`](../../../core/os/render/viewer/voxel/construction.ny)
owns occupancy, support, fragments, collision and snapshots. The
[`engine/world/blocks.ny`](../../../core/os/render/viewer/engine/world/blocks.ny)
adapter supplies world occlusion, player checks, target state and UI notices;
training and the HUD connect it to contextual input.

## Play state, saves and generated scenes

Entering play clones the authored world and its owned auxiliary resources.
Ending play releases the play copy and reactivates the edit world's collision
attachments. Construction snapshots and fragments belong to that play copy;
resetting an exhibit or ending play must not mutate the authored recipe or
leak its resource owners into the editor.

The gameplay save is `<config>/nytrix/museum-save.txt`. It records progression,
checkpoint and fitted equipment, not miniature voxel occupancy. Set
`NY_SAVE=0` for diagnostic runs, or use `NY_SAVE_FILE` to select an isolated
save file. A stored checkpoint is used by checkpoint/respawn behavior rather
than silently changing every startup position. Automated captures should not
read or overwrite the user's ordinary save.

[`museum/session.ny`](../../../core/os/render/viewer/museum/session.ny)
owns the generated GLB cache in the configured cache directory's `museum/`
child. Its key follows generator source dependencies and scene options.
Use `NY_MUSEUM_CACHE=0` to exercise regeneration and `NY_MUSEUM_MERGE=0` to
preserve individual authored pieces for editing.

## Shared viewer APIs

The character APIs live under `core.os.render.viewer.player`.
`core.math.physics.controller` owns movement and collision; player modules
turn its state into joint poses. The Engine connects those APIs to the active
scene. Museum owns authored recipes and exhibit policy.

| Module under `core.os.render.viewer` | Responsibility |
| --- | --- |
| `engine.runtime`, `engine.world` | Scene input, rendering, play state and owned world-resource integration. |
| `player.rig` | Open the player or Servo model, generate clips, and bake sampled poses into glTF. |
| `player.rig.gait` | Bind a matching skeleton and evaluate its controller pose. |
| `player.rig.geometry` | Joint names, hierarchy, pivots, and parametric rig shells. |
| `player.locomotion`, `player.traversal`, `player.layers` | Foot and hand support, traversal poses, and reaction layers. |
| `player.diagnostics.posecheck`, `player.diagnostics.holdsheet` | Audit recorded poses and inspect solved hand contacts. |
| `player.diagnostics.animdump` | Player capture scenarios, including their Museum spawn locations. |
| `geometry.vector`, `geometry.quaternion` | Shared list-based vector and quaternion operations used by characters and world objects. |
| `geometry.ladder`, `geometry.lettering` | Reusable ladder and extruded text meshes. |
| `diagnostics.sheet` | Render contact sheets on the CPU without opening a window. |
| `diagnostics.gltf.probes`, `diagnostics.gltf.stress` | Generate standalone importer and stress fixtures. |
| `texture.prototype` | Generate the twelve procedural prototype grid textures. |
| `environment.weather`, `environment.daylight` | Shared cloud settings, sky clock, and sun/moon lighting. |

Import the leaf module that owns the operation. Shared geometry and environment modules do not import the player or Museum. Player diagnostics can inspect Engine assets, but the live rig does not depend on those tools.

Read shared cloud state through `weather.coverage()`, `weather.speed()`, `weather.evolving()` and `weather.noise_texture()`. Change coverage, wind speed and evolution together with `weather.configure(cover, wind, evolve)`; it accepts coverage from 0 to 1 and wind speed from 0 to 4, and returns whether the settings changed. The renderer registers its cloud sheet with `weather.use_noise(texture)`. These typed functions keep every importer on the same state without exporting mutable fields.

To bake an animation from local joint poses, pass a sequence of frame
dictionaries to `rig.bake`. Keys are glTF node IDs; `T` is a local translation
and `R` is an `[x,y,z,w]` quaternion. Each bound body joint needs its rotation,
and the hips also need a translation. This example turns the player's head
twenty degrees and returns to rest in one second:

```ny
use core
use core.os.render.viewer.player.rig as rig
use core.os.render.viewer.geometry.quaternion as quat
use core.math.parse.3d.gltf.builder as builder

def player=rig.create("motion")
assert(player.len>0,"Player.glb is available")
def doc=builder.json_doc(player)
mut dict rest={},turn={}
mut int heads=0
for id in range(doc["nodes"].len) {
   def node=doc["nodes"][id]
   def position=node.get("translation",[0.0,0.0,0.0])
   def rotation=node.get("rotation",[0.0,0.0,0.0,1.0])
   def bool head=node.get("name","")=="Head"
   if head { heads+=1 }
   rest[id]={"T":position,"R":rotation}
   turn[id]={"T":position,"R":head ? quat.qmul(rotation,quat.qaxis(1,20.0)) : rotation}
}
assert(heads==1,"named player head")
def clip=rig.bake(player,"Look aside",[rest,turn,rest],2.0)
assert(clip>=0,"generated clip")
assert(builder.write_glb(player,"Look-aside.glb"),"choose a new output file")
```

The frames share unchanged pose values, but the turned head receives a new
quaternion; the original scene nodes remain unchanged. `qaxis(1,20.0)` uses
axis 1 (Y) and degrees. Sample recorded movement from the same rig you plan to
export, then use `rig.bake(player,name,frames,fps)`. The clip keeps local hip
motion; the controller owns travel through the world.

For timed controller intent, `rig.animate(player,name,keys,fps)` samples
`gait.player_pose` and bakes the resulting frames. Keys begin at `time:0.0`
and increase in seconds; omitted controls keep their previous values.
Speed is signed metres per second, pitch is degrees, and lean runs from −1
to 1. Aim, kick, prone and mantle run from 0 to 1. Both animation APIs return the
new clip index, or −1 when input is rejected.

## Author and generate scenes

The Museum sources are in
[`core/os/render/viewer/museum/`](../../../core/os/render/viewer/museum/).

- `design.ny` builds the editable recipe. `author.create` options include
  `spacing`, `aisle`, `pedestal_height` and `exhibit_size`. Keep camera and node names
  stable because scene selection, clips and tests use them.
- `prototype.ny` assigns Museum materials and projects procedural grid
  textures in metres. The reusable image generator is
  `core.os.render.viewer.texture.prototype`; tints share images and both
  positive and negative UV coordinates repeat. Collision positions keep
  their original coordinate frame.
- `labs.ny`, `collection.ny`, `comparators.ny`, `kinetics.ny` and `studies.ny`
  author gallery studies. `bay.ny` builds the lab's contact bay (rings on a
  peg, an open vessel, a box stack, a CCD barrier); `miniatures.ny` places the
  voxel exhibits.
- `author.ny` assembles geometry and source models. `session.ny` registers
  transient GLB bytes for the normal loader. Executing
  [`museum/mod.ny`](../../../core/os/render/viewer/museum/mod.ny) writes that
  binary stream to stdout; importing it does not write or start an application.

The native studies draw on Prism revision
`b48a466d70df93e2d6de913664291681321597c9`, reinterpreted with native geometry.
Camera order and clips differ from the archive. Keep reusable behavior in its
owning library, Engine state in the Engine, and scene recipes in Museum. See
[Contributing](../CONTRIBUTE.md) for change, measurement and changelog practice.

Use `museum tests` for individual importer and stress previews, such as
`load museum:probe/morph-targets-12` and
`load museum:stress/Hierarchy-depth-384`. Text glTF data/relative-URI cases
run in the file suite. Required-extension probes can deliberately exercise
an unsupported decoder. Stress scenes are optional and can allocate much
more memory than an ordinary exhibit.

The dynamics clip uses sampled trajectories for scrubbing, including friction
sliders, rebounds, convex/concave contacts and delayed edge pivots. For live
collisions use `physics step 120` or `physics ragdoll` (the lab's Motion Lab
stage rig).
`physics bvh` and `physics colliders` display the query world, which is built
on demand.

## Capture and replay

Use an isolated X11/Xwayland session for automated window input and captures,
with one game instance at a time. The harness requires that display to exist
already. Set `NY_SAVE=0` and `PULSE_SERVER=no-audio`, and keep generated
binaries, drives, logs, pose dumps and images under
`build/diagnostics/museum/`. Capture the launched window rather than the
user's desktop.

Build the real editor and the command-line driver through the normal launcher:

```bash
mkdir -p build/diagnostics/museum
./make ny -O2 -o build/diagnostics/museum/drive core/os/render/viewer/diagnostics/drive.ny
./make ny -O2 -o build/diagnostics/museum/editor etc/labs/editor.ny
```

Save the following as `build/diagnostics/museum/mine.drive`:

```text
wait:4 look:0,100,10 wait:0.5 shot:miniature
down:3 wait:0.1 up:3 wait:0.5 shot:placed
down:1 wait:0.1 up:1 wait:0.5 shot:broken
tap:t wait:0.3 shot:material tap:r wait:0.6 shot:reset
```

Choose a standing capture position beside the current Construction Yard
display, facing it, and set `MINIATURE_SPAWN` to its `x,y,z,yaw` values. Read
the current recipe or record a suitable position; the display's dimensions
and placement may change. Adjust the drive's downward look for that position.
Then, inside the isolated display:

```bash
NY_SAVE=0 PULSE_SERVER=no-audio NY_EDITOR_BOOT=0 NY_MUSEUM_SCENE=park \
NY_MUSEUM_COMPACT=1 NY_SCENE_STAGE_TRACE=1 NY_BENCH=1 \
NY_SPAWN="${MINIATURE_SPAWN:?set a current x,y,z,yaw capture position}" \
build/diagnostics/museum/drive run mine build/diagnostics/museum \
  build/diagnostics/museum/mine.drive build/diagnostics/museum/editor --engine -vk
build/diagnostics/museum/drive stat build/diagnostics/museum/mine.txt
```

The harness waits for `presented Museum`, replays input, captures its window,
and stops its own process. The log is `mine.txt`; images are
`mine-<shot-name>.png`. Inspect both the captures and the log. A completed
wrapper alone does not establish that the scene loaded or an interaction
occurred. Use the named miniature cameras and current recipe placements when
adapting this drive to another scene layout.

`NY_SPAWN=x,y,z[,yaw]` specifies the player's lower capsule centre in scene
metres. Yaw zero faces negative Z; yaw 90 faces positive X. Hall placements
include their burial beneath the island. `NY_SIDE_CAM=1` puts the front
camera boom on the character's right for pose comparisons.

Drive tokens are whitespace separated; `#` starts a comment line.

| Token | Effect |
| --- | --- |
| `wait:SECONDS` | Wait before the next action. |
| `tap:KEY`, `+:KEY`, `-:KEY` | Tap, hold or release an X keysym. |
| `down:1`, `up:1` | Press or release the primary mouse button. |
| `down:3`, `up:3` | Press or release the secondary mouse button. |
| `look:DX,DY[,STEPS]` | Relative mouse motion; positive DY looks down. |
| `at:X,Y` | Move to a window coordinate for UI interaction. |
| `shot:NAME` | Capture the launched window. |
| `mark:NAME` | Write a timestamped pose marker. |

Useful driver subcommands are `stat LOG`, `pace LOG LABEL`,
`cut SUITE OUT.jsonl OUT.marks GROUP/MOVE...` and
`tile OUT.png [--cols N] [--width PX] [--scale S] [--crop X,Y,W,H]
[--labels a,b] [--header TEXT] IN...`. Keep original captures alongside the
labelled comparison sheets.

## Player animation diagnostics

The scenario catalog is
[`player/diagnostics/animdump.ny`](../../../core/os/render/viewer/player/diagnostics/animdump.ny).
Query it instead of maintaining a numbered list:

```bash
build/diagnostics/museum/drive anim list
build/diagnostics/museum/drive anim drive flight_gun 25
build/diagnostics/museum/drive anim drive katana 25
build/diagnostics/museum/drive anim drive grapple 25
```

`anim drive` prints a drive line followed by the environment entries required
for that scenario; apply both when preparing the run. Katana selects key 5.
Grapple and Gravity select Pulse with key 1 and request
`NY_FIT=0:Muzzle:Grapple` or `NY_FIT=0:Muzzle:Gravity` respectively. The
attachment slot is zero-based, whereas the keyboard selection is one-based.
Other catalog entries include `walk_run`, `prone_rifle`, `wallrun_gun`,
`swim`, `fall_getup`, `pistol`, `relay`, `fan` and `ridge`.

Use `NY_POSE_DUMP` for a JSONL pose log, `NY_POSE_DUMP_FULL=1` for the skinned
mesh matrices, and `POSE_MARKS` for the file receiving `mark:NAME` tokens.
Store all three beside the captures. `NY_HAND_DEBUG=1` records the solved
hand targets needed by grip-contact checks.

```bash
./make ny core/os/render/viewer/player/diagnostics/posesheet.ny \
  build/diagnostics/museum/poses.jsonl \
  --marks build/diagnostics/museum/marks.txt \
  --out build/diagnostics/museum/poses.png --frames 6 --mesh
./make ny core/os/render/viewer/player/diagnostics/posesheet.ny \
  --holds --out build/diagnostics/museum/holds.png
```

`posecheck.ny` audits TORSO, BACK, STRETCH, SINK, FLOAT, KNEE, CROSS, GRIP,
WEAPON, WRIST and POP. Confirm the recorded motion and camera actually match
the intended scenario before interpreting a flag. `anim sheet MOVE PREFIX
OUT.png` tiles the scenario's captured camera rows. The driver and pose-sheet
commands expose `main` and are inert when imported.

| Diagnostic layer | Source |
| --- | --- |
| Capture, replay and frame statistics | [`harness.ny`](../../../core/os/render/viewer/harness.ny) |
| Command-line driver | [`diagnostics/drive.ny`](../../../core/os/render/viewer/diagnostics/drive.ny) |
| Pose analysis and solved hand sheets | [`posecheck.ny`](../../../core/os/render/viewer/player/diagnostics/posecheck.ny), [`holdsheet.ny`](../../../core/os/render/viewer/player/diagnostics/holdsheet.ny) |
| Pose-sheet command | [`posesheet.ny`](../../../core/os/render/viewer/player/diagnostics/posesheet.ny) |
| CPU contact-sheet renderer | [`diagnostics/sheet.ny`](../../../core/os/render/viewer/diagnostics/sheet.ny) |
| Low-level X11 window input/capture | [`xtest.ny`](../../../core/os/render/window/platform/linux/x11/xtest.ny) |

## Regression checks

The maintained `.nshape` cases live under
[`etc/labs/tests/code/probes/`](../../labs/tests/code/probes/). Use the
normal test runner so their declared flags, markers and timeouts are applied:

```bash
NY_SAVE=0 PULSE_SERVER=no-audio ./make ny test --pattern museum-native
NY_SAVE=0 PULSE_SERVER=no-audio ./make ny test --pattern player-mine
NY_SAVE=0 PULSE_SERVER=no-audio ./make ny test --pattern voxel-construction
```

| Area | Focused fixtures |
| --- | --- |
| Player and item UI | `player-rig`, `player-locomotion`, `museum-bindings`, `museum-controls`, `player-mine`, `museum-crate-material`, `sentry-tripod`, `wall-debris`, `weapon-mounts`. |
| Movement and world state | `museum-island`, `museum-character`, `museum-stack`, `museum-replay`, `player-flight-pose`, `museum-play-owners`, `world-resources`. |
| Miniatures and collision | `museum-miniatures`, `voxel-construction`, `voxel-static-support`, `collision-attachments`. |
| Generation and caching | `museum-native`, `museum-cache`, `gltf-import-probes`, `gltf-stress`. |

Keep the tracked fixture aligned when a scene or API moves. Record failures
separately from assertions that executed and passed. A native test of physics
or authoring does not replace a real frame/input check.

The optional
[`graphics/museum.ny`](../../labs/tests/bench/graphics/museum.ny)
runner provides a selected native suite and view captures:

```bash
./make ny etc/labs/tests/bench/graphics/museum.ny -- suite --throughput --jobs 2
./make ny etc/labs/tests/bench/graphics/museum.ny -- suite --only museum-native museum-island museum-replay museum-character player-rig
./make ny etc/labs/tests/bench/graphics/museum.ny -- views build/diagnostics/museum/editor build/diagnostics/museum/views-vk --backend vk --extras --diagnostics
./make ny etc/labs/tests/bench/graphics/museum.ny -- views build/diagnostics/museum/editor build/diagnostics/museum/views-gl --backend gl --extras --compare build/diagnostics/museum/views-vk
```

Add `--engine` to the suite for its wider Engine selection. Suite logs default
to `build/museum-tests`; each views command uses the output directory passed
to it and needs the isolated display. `--cameras` can restrict a capture to
current one-based camera numbers. The generated `contact.png` helps compare
framing and shading; retain the individual images and logs.

## Rendering and targeted traces

Vulkan uses the procedural atmosphere by default, with time-dependent clouds,
sun and moon, and a generated daylight lighting probe. Console commands
`skybox off`, `skybox auto` and `skybox PATH` hide it, restore the atmosphere,
or select an explicit environment image. OpenGL uses the compatibility
renderer and its environment/background path.

In Vulkan Studio, **Render → Ambient occlusion** and **Render → Indirect
light** isolate contact shading and diffuse bounce; the equivalent options
are `--shading ao` and `--shading gi`. Sampling radius and bounce are separate
from reflections in **View → Lighting and shading**. These effects use the
visible perspective depth buffer, so off-screen surfaces cannot contribute.

Vulkan play mode uses cascaded sun shadows on integrated and discrete GPUs.
The first split reaches up to 4.5 metres in first person. It moves in to
2.5 metres when you look straight down to give the player's shadow more
detail. The chase camera keeps a 5-metre limit. Set `NY_UI_SHADOW_MODE=single`
to use one map or `NY_UI_SHADOW_MODE=vsm` to use variance filtering.

The play preset uses short-range contact shading and gathers reflected
colour over a wider area. Set `NY_GAME_AO=0` or `NY_GAME_GI=0` to compare
their contributions separately. The optional surfel pass has its own
switch, `NY_UI_GIBS=1`. Software rendering keeps the lighter preset unless
you set `NY_GAME_LOOK=1`.

Vulkan also provides its transmission path. OpenGL loads
`compat.vert.glsl` and `compat.frag.glsl`, uses scene lights, normal/occlusion
maps and material factors, and supports directional shadows in Studio.

Use **F3** for frame statistics. `NY_VK_QUEUE_TIMESTAMPS=1` includes the last
completed graphics interval on Vulkan devices with timestamp support.
`NY_BENCH=1` and `NY_SCENE_STAGE_TRACE=1` help distinguish startup, first-world
work and steady frames. Compare the same camera, dimensions and backend;
see [Performance](performance.md) for measurement practice.

For an offscreen Vulkan FPS run without a display server:

```bash
env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET \
  NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_HEADLESS_GUI=1 NY_UI_OFFSCREEN_CAPTURE=1 \
  NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_RENDER_FALLBACK=0 NY_UI_FULLSCREEN=0 \
  NY_UI_WIDTH=1600 NY_UI_HEIGHT=900 NY_UI_WINDOW_W=1600 NY_UI_WINDOW_H=900 \
  NY_UI_FPS_LOG=1 NY_UI_STATS=1 NY_SAVE=0 \
  ./make ny etc/labs/editor.ny -- --engine -vk --museum --ms-profile --timeout 4
```

This path measures real offscreen GPU rendering; it does not exercise X11
input replay. For a visual defect, inspect captures from the relevant view
and verify that the expected scene completed its first real frame.

Enable traces only for the subsystem being checked: `NY_SENTRY_TRACE`,
`NY_GLASS_TRACE`, `NY_PICKUP_TRACE`, `NY_RAIL_TRACE`, `NY_TREAD_TRACE`,
`NY_FOOT_TRACE`, `NY_HAND_DEBUG`, `NY_GRIP_TRACE` and `NY_FOLEY_TRACE`.
`NY_TIME_SCALE_PCT=25` slows a movement capture. `NY_HALL_SKY_FILL` controls
the sheltered sky contribution (0–100, default 35); `NY_SIGN_STROKE=1` selects
the stroke-lettering path. Check a switch's owning source before relying on
its range or default in a reproducible run.

## Bundled model provenance

The bundled model catalog combines original work with third-party assets. Review the upstream terms before redistributing the individual models. The Cow source table gives no clear license. Optional Prism assets have their own project provenance and are not included here.

| File | Source and credits |
| --- | --- |
| [Ak12](../../assets/models/Ak12.glb) | "AK-12 (2017) (Low-Poly)" by [GoldbergR](https://sketchfab.com/GoldbergR), [Sketchfab](https://sketchfab.com/3d-models/ak-12-2017-low-poly-9143f5f5692d480dbcc0e6d2d216022d), [CC-BY-4.0](http://creativecommons.org/licenses/by/4.0/). Modified: turned to face -Z with its origin above the trigger, parts merged into one skinned mesh (bolt, charging handle and magazine joints), the chambered round removed and the materials retuned. |
| [Cow](../../assets/models/Cow.glb) | [Viewpoint Animation Engineering / Sun Microsystems, via Alec Jacobson](https://github.com/alecjacobson/common-3d-test-models) |
| [Dragon](../../assets/models/Dragon.glb) | Stanford University Computer Graphics Laboratory · LicenseRef-Stanford-Graphics, Morgan McGuire's Computer Graphics Archive (Morgan McGuire) · LicenseRef-Stanford-Graphics, Adobe (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DragonAttenuation/LICENSE.md) |
| [Milky](../../assets/models/Milky.glb) | [Keenan Crane](https://www.cs.cmu.edu/~kmcrane/Projects/ModelRepository/), CC0 |
| [Suzanne](../../assets/models/Suzanne.glb) | Blender Suzanne mesh |
| [Teapot](../../assets/models/Teapot.glb) | [Martin Newell, University of Utah, 1975](https://graphics.cs.utah.edu/teapot/) |

Next:

- [UI](ui.md) — build windows, editors and toolkit interactions.
- [Testing](testing.md) — run and maintain native fixtures.
- [Performance](performance.md) — measure startup and frame cost.


## Game audio

Import `core.os.sound.game` to run a game mix independently of the renderer.
Warm the action and outdoor sounds with `prepare()` and the footstep bank
with `prepare_steps()`. Call `listen` with the collision tree and listener
orientation, `events` with per-character counters, `step` with the ground
material and `environment` with weather and shoreline observations. The
scene owns the borrowed collision tree. Call `close()` when leaving the
game to stop the shared mixer before freeing its sound banks.
