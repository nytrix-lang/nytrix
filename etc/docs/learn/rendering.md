<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":435,"summary":"Use the rendering, Engine, Museum, navigation and browser/WebAssembly APIs; edit scenes and verify player and world behavior with captures and native diagnostics."} -->
# Rendering

The Engine opens models, edits scenes and runs the Museum game. The Museum is
an authored island and exhibition hall built with the same viewer, character
and physics APIs available to other programs. Most models, props, characters
and all terrain are generated in Ny code rather than imported asset files.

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
./make ny etc/labs/editor.ny -- --engine -vk --museum --studio --camera "Museum / East concourse"
./make ny etc/labs/editor.ny -- --engine -vk --museum --studio --camera Contacts --physics "step 120"
```

For a shorter edit and play cycle, run the Museum's own module. This excludes
the editor workspace and uses the same scene startup, renderer and game hooks
as the scripted Engine. `./make web` takes the same file for the browser. To
start in Studio, run `./make ny etc/labs/demo/game.ny -- --edit`.

```bash
build/release/ny-full -O2 --run=none -o build/museum core/os/render/viewer/play/museum/game.ny
build/museum --engine -vk --museum
NY_PLAY=1 build/museum --engine -vk --museum
```

The first invocation opens the overview. The second enters the walk camera
and runs the player, physics and HUD. Compare frame rates in the same camera
with the same backend, resolution, lighting and anti-aliasing. For a repeatable
first-person test, set `NY_SAVE=0 NY_HELD=2 NY_PLAY=1` and use the same station.

On Linux, open **Options → Display → Renderer** in the game menu to switch
between Vulkan and OpenGL. Confirm to restart on the other backend. The
editor also has a restart button in **Display and renderer**. Save open
documents and Studio changes first. The backend switch applies to this
launch. Start with `-vk` or `-gl` to choose a backend explicitly.

Play uses Smooth FXAA on supported Vulkan devices and FXAA on hardware
OpenGL. TAA is optional. Use **Options → Graphics** to choose anti-aliasing, MSAA samples
and the texture filter (MSAA and filter changes restart the renderer), or
copy every setting as JSON from **Display**. Hardware OpenGL offers FXAA and
Vulkan also offers TAA on supported targets. The HUD is drawn after edge
smoothing. Set `NY_UI_FXAA=0 NY_UI_TAA=0` to opt out of the play default.
Saved settings take precedence. **Display** includes limits through 360 FPS,
and **Gameplay** lets you resize the crosshair and hit markers from 65% to
160%.

`./make run` is an alias for `./make ny`. With the normal repository defaults,
both build and launch `build/release/ny`, whose compiler is the adjacent
`ny-full`. The launcher rebuilds changed compiler targets and refreshes the
core source bundle when needed. An explicit debug build or `BUILD_DIR`
override selects that build instead; these commands do not depend on a
compiler found elsewhere on `PATH`.

The Engine starts in `museum:lab`, the practice scene. Use `--museum-terrain`
or `NY_MUSEUM_SCENE=terrain` to open the endless terrain, or
`--museum-park` for the island alone.
An explicit model, `--empty`, and the ordinary code workspace keep their own
startup paths. The Museum is generated in memory and needs neither Blender
nor a saved Museum GLB.

Try the narrow beam and swing bar in the Lab. Start at the approach
with `NY_LAB_STATION=balance` or at the takeoff deck with
`NY_LAB_STATION=swing`.

```bash
NY_LAB_STATION=balance build/release/apps/ny-editor --engine --museum-lab
```

Walk forward along the stripe. The player slows down, balances with both
arms and slings the weapon. A deliberate sideways step can still take you
off the edge. Jump near the end of the next deck and hold **Space** to
catch the bar, and keep holding it to hang on. Stay still to rest on one
hand. Moving brings the other hand back. Use **W** and **S** in time with
the swing, then let go of **Space** on the forward arc to launch.
**Ctrl** drops you without a push. The weapon returns automatically when
your hands are free.

Use **Scene** beside the editor tabs or **Ctrl+Shift+G** to open the active
`.glb` or `.gltf`. From a source tab, the same control resumes the viewport;
in Files or Quick Look it opens the selected model. Press it again, click
**Editor**, or use **Ctrl+Shift+M** to return. **Open tab** selects the asset in
the code editor; **Show in Files** reveals it in the sidebar. To keep a source
tab ready while starting in Scene:

```bash
mkdir -p build/props
NY_PROPS_ONLY=Mk23 NY_PROPS_EXPORT=build/props ny core/os/render/viewer/play/props/mod.ny
./make ny etc/labs/editor.ny -- --engine etc/labs/editor.ny build/props/Mk23.glb
```

The Engine console accepts `museum`, `museum lab`, `museum terrain`,
`museum pieces`, `museum motion` and `museum servo`. Motion is part of the
lab; Servo remains an isolated legacy rig scene. The physics fixtures (the
contact bay, the calibrated stair) stand in the lab; `--museum-chamber` is a
deprecated alias for the lab. Scene coordinates use metres and Y up.

## Engine Expo and authoring

From the editor command palette choose **Engine Expo**. In the Scene workspace
use **Window → Engine Expo**, type `window expo`, or press Ctrl+Shift+P to
search the Scene commands. Words match across titles, commands and shortcuts.
Use the arrow keys to select a result and Enter to run it.

- **Modes** opens the mesh, terrain, voxel, material, animation, audio, scene,
  source and profiler tools. Save edits before switching scenes.
- **Labs** groups the graphics, liquid, physics, audio, land, voxel, driving,
  range and shader controls. Load Museum Lab and enter walk mode for station
  jumps. Exit a vehicle first. Graphics A and B store the four displayed
  lighting settings in memory. Sea parameters affect scenes with an ocean.
  **Previous stop** and **Next stop** follow the buttons in order and wrap
  at either end. Stay within four metres of a stop to sample draw counts,
  host begin/end time and available GPU timings. Each jump resets the
  averages and skips the old view’s last frame. A dash means the renderer
  supplied no GPU measurement.
- **Inspector** accepts gamepad input while focused in edit mode. Use the
  D-pad up and down to move between controls, left and right to adjust values,
  A to confirm and B to cancel. Set `NY_UI_LANG=it` for Italian inspector tabs,
  controls, properties and tooltips. Asset names keep their original spelling.
- **Assets** checks the visible Studio preview every second on Linux.
  Editing a glTF sibling buffer refreshes the preview and visible thumbnails
  even when the descriptor stays unchanged.
- **Window → Material graph** opens a 12-node fragment editor. Pick an RGB
  source or connect Mix, Add, Multiply or Check to two earlier outputs.
  The last node supplies the linear color swatch. Undo and redo retain up to
  48 edits. **Apply color** uses the first tile of a checker.

  Select a scene material, choose WGSL, GLSL or SPIR-V, then enable **Live GPU**.
  Each graph edit renders a 64 × 64 RGBA tile on a WebGPU adapter and updates
  the base texture on every mesh using that material. Check alternates inputs
  every eight texels. The tile follows mesh UVs, so its screen size varies
  with distance. **Reload shader** retries the current graph. A rejected
  shader leaves the previous texture visible. Disable the preview to restore
  the original texture, tint and atlas coordinates.

  The optional preview worker uses Python 3.11+ and `wgpu`. Install
  `wgpu==0.33.0` in the Python environment used to launch Studio.
  SPIR-V and **Export** also require `glslc` on PATH. Export writes matching
  `.frag`, `.wgsl` and `.spv` files in `build/materials`.
- **Motion** edits the player’s version 1 JSON libraries. Import the bundled
  `etc/assets/models/kelp.json` or start with the Rest pose. On Curve
  select a track, joint and axis, scrub normalized time and set a value.
  Joint −1 uses metres. Other joints use degrees. **Nearest** selects an
  existing key to replace. **Remove** deletes the nearest key if another
  remains. Save a sampled pose as a new single-key clip. States edits
  ordered transitions. Blend combines leaf clips along one body parameter.
  IK assigns named targets and weights to supported joints.
  **Apply** validates the draft and adds an undo point. **Reset** discards
  uncommitted edits. Import replaces the working library. Export writes a
  fresh file in `build/motion`. Set `NY_PLAYER_MOTION` to that file before
  starting the player. The panel previews the sampled curve only.
- **Binary** runs a separate local `build/release/ny-full --run=jit` worker.
  Give it a trusted binary and a symbol, or use the entry point. Symbol and
  string lists are bounded. The local decode window is 256 bytes. Type guesses
  and pseudocode can be partial. Emulate interprets one instruction with
  zeroed inputs. Branch applies a symbolic `rdi` to the first local x86-64
  branch without executing earlier instructions. SMT reports expression-rule
  checks, including unknowns. These checks cannot establish program equivalence.
- **Frame Profiler** can capture and scrub 120 samples. GPU totals require a
  renderer that supplies them. The CPU intervals may overlap. The allocation
  counters include the profiler itself. This captures measurements only.

### Import and export

Launch from the repository root. The runtime loads glTF/GLB, OBJ, FBX (ASCII
and binary 6100–7500+), STL (ASCII and binary), PLY (ASCII and binary
little-endian) and basic COLLADA DAE natively in Ny modules without external
tools, converting non-glTF formats to GLB in memory through
`core.math.parse.3d.model`. Under **Modes → Import Model**, select a
project-relative FBX, DAE, OBJ, STL or PLY file to convert natively; USD
formats still require Blender on PATH. Only convert trusted models. Conversion
runs locally and source formats may refer to other files. The converter checks
GLB structure, mesh positions and external buffer and texture references.
Native conversion supports mesh geometry, normals, UVs, materials and basic
FBX/DAE node transforms; animation and advanced materials depend on the
format.

```bash
ny core/comp/tools/project/convert.ny art/vehicle.fbx --name vehicle
./make export-game --name my-museum
./make export-game games/race.ny --name race --assets games/art --target native
```

**Modes → Export Game** submits the saved entry point to the same packaging
command in a worker. Targets are `native`, `web` or `both` (default). The
default Museum web build packs models, fonts, themes and the generated Lab.
Native builds also include shaders, vehicles and images. Repeated `--assets`
directories replace the defaults. Source and asset paths must be relative to
the repository and free of symlinks or parent traversal. Each asset may use up
to 256 MiB with a 512 MiB total and 16,384 files. Existing archives are preserved.

Unzip `build/exports/NAME.zip`. Run the executable from the extracted
`native` directory on a compatible host with its system graphics libraries.
Serve `web` over HTTP. The ZIP includes a SHA-256 manifest. The WebGL2 host
supports a subset of native APIs. Inspect the web report and test the actual
game in a browser before distribution.

## Model a surface

Edit `etc/assets/models/lamp.json` and export it without compiling a custom
program. Choose a new output path on each run.

```bash
NY_MESH_INPUT=etc/assets/models/lamp.json NY_MESH_OUTPUT=build/lamp.glb ny core/comp/tools/mesh/meshgen.ny
./make ny etc/labs/editor.ny -- --engine --studio load build/lamp.glb
```

The example combines a turned base, a swept stem and a lofted shade.
`parts` also accepts `grid` rows, a `bezier` net, a convex `extrude` polygon
with a height, or a named primitive. Each optional instance in `frames` is
`[origin,X,Y,Z]` with the three basis vectors expressed in model coordinates.
Use a zero-based glTF material index or omit it for the default finish.

### Build a mesh in Ny

A section stores depth, horizontal radius, vertical radius and the two center
offsets. Order the sections by increasing depth. The following example makes
a flared sleeve with open ends and writes it to a new GLB file.

```ny
use core
use core.math.parse.3d.gltf.loft as loft
use core.math.parse.3d.gltf.builder as gb

def shape=loft.shell([[0,1,1,0,0],[1,0.6,0.8,0,0],[2,1.2,1,0.3,0]])
def ctx=gb.document()
def doc=ctx["doc"]
doc["meshes"]=[{"primitives":[gb.primitive(ctx,shape)]}]
doc["nodes"]=[{"mesh":0}]
doc["scenes"]=[{"nodes":[0]}]
assert(gb.write_glb(ctx,"sleeve.glb"),"write mesh")
```

Pass a closed profile such as `[[1,0],[0,1],[-1,0],[0,-1]]` as the second
argument for a diamond cross section. Supply the first vertex once. For a
freeform sheet use `loft.bezier(net,24,16)` with four rows of four XYZ
controls. In `core.math.parse.3d.gltf.surface`, `grid` connects point rows,
`sweep` follows a curved path, `stamp` transforms an instance and `batches`
groups instances by finish.

To fit an imported model, use a fresh output name for each step. The Ny
fitter improves a sampled envelope by moving section depths,
then stores local coordinates for the original detail and checks reconstruction
at float32 precision. The fit keeps the input topology.

```bash
NY_MESH_INPUT=part.glb NY_MESH_OUTPUT=raw.ny NY_MESH_MODULE=project.part ny core/comp/tools/mesh/meshport.ny
ny core/comp/tools/mesh/fit_loft.ny raw.ny part.ny --stations 24
```

Import the resulting module as `part`. Use `part.create()` for the original
streams. To edit, get `def profile=part.sections()`, change a radius or offset
and pass `part.model(profile)` to `gb.write_glb`. Keep the section count fixed.
The builder updates bounds and normals. Skin bindings and animation tracks
stay in their original coordinate system, so check joint alignment after large
edits. The fitter currently accepts meshport patches without explicit tangents.

## Animate a presentation

`core.os.render.viewer.film.presentation` uses seconds and SVG pixels. Cues in the same
`play` run together. Each subsequent group starts when the longest delayed
cue finishes. Sample any timestamp to preview a frame or seek backwards.

```ny
use core
use core.os.render.viewer.film.presentation as anim

def scene=anim.scene()
anim.play(scene,[["edge",1,"linear"],["title",0.5,"out",0.25]])
anim.pause(scene,0.5)
def line=anim.trace([[40,90],[260,90],[320,45]],anim.progress(scene,"edge",0.6))
def title=anim.label("A new edge",0.0,0.0,28)
def alpha=anim.progress(scene,"title",0.6)
print(anim.frame(line+anim.group(title,40.0,65.0,1.0,0.0,alpha)))
```

Run the six-second torus study from the repository root. The overview uses
a 30 fps clock. `init.ny` writes its SVG sequences to `build/presentation`.
Set `NY_SLIDES` to choose another folder.

```bash
ny core/comp/tools/film/init.ny
ny core/comp/tools/film/render_slides.ny build/presentation/knot build/knot.webm
```

The first animation reads [signals.ny](../../assets/website/rendering/source/signals.ny.txt).
The two sine waves complete two and three cycles in the same interval.
Each pair of samples gives the horizontal and vertical position of a point.
Change either frequency and regenerate the frames to see how the path changes.

Capture the modular systems example with
`NY_TAS_CHAPTER=world ny core/comp/tools/film/tas.ny` after building
`etc/labs/editor.ny` as `build/agentplay/tas-editor`. The capture runs at
60 simulation steps per second and writes 462 frames to
`/dev/shm/ny30-orbit`. The edit uses the 300 frames starting at frame 162.
The surface capture below supplies the other native sequence.

Use `ny core/comp/tools/film/showcase.ny` after the lossless edit in
`cut.ny`. For local viewing, open `build/exports/nytrix-playback.mp4`
or `nytrix-playback.webm`. The two `nytrix-overview` files are large
lossless masters for editing. The site plays AV1 with a VP9 fallback.
All versions use the same 2060 × 980 frame at 30 fps. The edit trims
50 pixels from the top and bottom of the native plates.

### Nytrix in code

[Watch the film](../../assets/website/overview.webm) or start with
[From waves to curves](../../assets/website/rendering/clips/functions.webm).
The `sample` function takes an integer and returns a pair of coordinates.
Inside `comptime`, `map` applies it to 512 indices at build time.
The film traces that table, then switches to a three-dimensional torus knot.

Drag the timeline to seek. Left and Right switch clips in the gallery or
jump between chapters in the full film. When the timeline has keyboard focus,
the arrow keys move the playhead instead.

<div class="render-slideshow" data-video="../../assets/website/overview.webm">
  <figure data-clip="../../assets/website/rendering/clips/intro.webm" data-start="0" data-end="4"><a href="../../assets/website/rendering/clips/intro.webm"><img src="../../assets/website/rendering/clips/intro.png" alt="Nytrix"></a><figcaption><b>Nytrix</b><span>A language for native software.</span></figcaption></figure>
  <figure data-clip="../../assets/website/rendering/clips/functions.webm" data-start="4" data-end="43"><a href="../../assets/website/rendering/clips/functions.webm"><img src="../../assets/website/rendering/clips/functions.png" alt="From waves to curves"></a><figcaption><b>From waves to curves</b><span>Sample two waves at compile time, trace a curve and draw a knot in three dimensions.</span></figcaption></figure>
  <figure data-clip="../../assets/website/rendering/clips/world.webm" data-start="43" data-end="53"><a href="../../assets/website/rendering/clips/world.webm"><img src="../../assets/website/rendering/clips/world.png" alt="Modular systems"></a><figcaption><b>Modular systems</b><span>Combine modules to fit the task. The renderer and Studio share the same terrain data.</span></figcaption></figure>
  <figure data-clip="../../assets/website/rendering/clips/toolchain.webm" data-start="53" data-end="61"><a href="../../assets/website/rendering/clips/toolchain.webm"><img src="../../assets/website/rendering/clips/toolchain.png" alt="A rich standard library"></a><figcaption><b>A rich standard library</b><span>The core libraries are written in Nytrix. They cover text processing, data analysis, file handling and graphics.</span></figcaption></figure>
</div>

### Inside the film

The [torus study](../../assets/website/knot.webm) and the Vulkan capture
use the same function in `core/os/render/viewer/film/knot.ny`. Each of
384 rings contributes 48 vertices. Joining consecutive rings closes the
surface with 36,864 triangles. In the normal view, RGB shows the direction
of the surface at each pixel. Lighting uses the same geometry and camera.

Run `ny -O2 core/comp/tools/film/frame.ny` with a Vulkan device and a
fresh `/dev/shm/ny30-frame` directory name. The recorder creates that
directory and writes 450 raw RGBA frames. It checks the submitted index
count and draw count on every frame. The final draw uses 18,432 vertices
and 110,592 indices. Allow 4 GiB for this take.

The modular systems example combines terrain generation, rendering and
editing. Studio uses the same terrain data as the renderer. The terrain
module divides the landscape into chunks of 32 cells per side.
At the ninth level a cell spans 128 metres, so 12 chunks reach 49,152
metres in each direction. The renderer bends the terrain onto a globe
with a 42 km radius. The camera reaches about 40 km as Studio opens.

The core libraries are written in Nytrix. Each layer of the stack shows
one use of the standard library. Use `core.str` to process text,
`core.math.stat` to analyse data, `core.os.fs` to work with files
and `core.os.render` to draw 2D and 3D graphics. Some modules call
native libraries and system APIs. Vulkan draws the 3D surface and FFmpeg
encodes the film.

The separate compiler study multiplies 32 by 18. The front end reports a `BinaryExpr` with operator `*`. Native
NYIR emits `v2=mul v0 v1` with raw i64 operands and `ret v2`. AOT and JIT
both print 576. These linked ELF sizes were measured on Linux x86-64.
They vary with the compiler and libraries.

| Build | -O0 | -O1 | -O2 | -O3 | -Os | -Oz |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bytes | 94,872 | 64,752 | 64,752 | 61,696 | 64,752 | 94,872 |

| Graphics preset | Shadow resolution | AA | Effects scale |
| --- | --- | --- | ---: |
| Low | Window | Off | 0.5 |
| Medium | 2K | FXAA | 1.0 |
| High | 3K | FXAA | 1.0 |
| Ultra | 4K | FXAA | 1.5 |

Custom keeps individual settings. Depending on the backend, choose
1, 2, 4 or 8 samples, FXAA (Crisp, Balanced or Smooth) or TAA
(Responsive, Balanced or Stable). Indirect light starts off in all four
presets. Its strength options are Off (0), Low (0.45) and High (0.90).

## Generate and edit terrain

Open **Scene → Generate terrain** (in the compact menu, **Edit → Scene
tools → Generate terrain**) or launch a reproducible view from the
repository root. Add a source path before `load` to open a companion tab.

```bash
./make ny etc/labs/editor.ny -- --engine -vk --hot load terrain:42:alpine
```

Choose a valley, alpine ridges, sandstone mesas, fjords, a crater lake or
badlands. Try `terrain 42 alpine`, then toggle **Hydraulic erosion** with
`terrain erode`. Rain carries sediment down slopes and leaves it where the
flow slows. This runs once when generating the field, before Studio builds
the patches. Use `load terrain:42:eroded-alpine` to reproduce the result.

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

### Sculpt the meadow

Aim at the island meadow with empty hands. Middle-click cycles brushes.
**T** changes the radius and **R** resets the selected layer inside the circle.
Hold a mouse button to repeat a stroke.

| Brush | What changes |
| --- | --- |
| Sculpt | Lower with the left button or raise with the right. |
| Cliff | Cut or lift a flat shelf with a steep lip. |
| Road | Level a track to the centre height with soft shoulders. |
| River | Carve a channel on the left or fill it on the right. This changes the bed height only. |
| Flatten | Move the whole footprint toward its centre height. |
| Smooth | Average neighbouring heights. |
| Terrace | Pull elevations toward whole metres. |
| Erode | Move material down steep slopes. |

In **Engine Expo → Labs → Terrain**, choose **Ground** for broad shapes or
**Detail** for local height changes. **Foliage** controls vegetation density.
Left-click to clear growth or right-click to add it. Each layer keeps its own
32 strokes of undo and redo history. Choose a radius from 2 to 12 metres or
mirror across X = 0 or Z = 0. Both halves of a mirrored stroke move together. **Save**
writes the changes beside the Museum save with the suffix `.meadow.json`.
**Load** replaces the current edits and clears undo history. Set
`NY_SAVE_FILE` to choose a base path or `NY_SAVE=0` to disable these files.
Shared building sessions use the original Sculpt controls.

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

**Ctrl+click** or **Shift+click** a part in the viewport or hierarchy to add or
remove it from the selection. The last part you select drives the inspector.
The group moves together. Each part rotates and scales around its own pivot.
Undo restores the whole drag, even after switching tools. Save or revert
applies to the selection.

**G/R/S** transform the selection. **W/E/T** choose its gizmo, and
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
| `Miniatures / River Crossing` | Timber spans, support removal and small fragments. |
| `Miniatures / Construction Yard` | Block placement, unsupported clusters and reset. |

Use the current camera and clip lists in the inspector for material,
nonuniform-transform, UV, morph, skin, visibility and lighting studies;
their numeric positions are not an API. The mannequin and shoulder views
share the generated [player](#the-player) and its nine movement clips.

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
| W / S in an airborne car | Press again after takeoff to pitch forward or back. Release to level out. |
| A / D after a rollover | Hold either direction at low speed to roll onto the wheels. |
| Mouse wheel while driving | Scroll up to move closer and enter first person. Scroll down to return to chase view and pull back. |
| Space on a rope | Hold to grip. E climbs and Q slides down. W/S pump the swing and A/D steer sideways. Release Space to jump off. |
| V | Throw a grenade. |
| Comma / period | Step back or forward through recent offline play. Hold to repeat. |
| Enter / Backspace | Resume from this point and discard later checkpoints, or return to the newest one. |

On a controller, hold the left stick button and press left on the D-pad to
start rewinding. Use left and right to seek, A or Cross to resume here,
and B or Circle to return to the latest checkpoint.

The offline timeline samples about five times a second and holds up to
120 checkpoints, subject to the physics memory budget. It restores the
player, view, equipment and vehicle state. Scenery edits and particle effects
stay in the present. Seeking ends a timed trial. Recover from an active
ragdoll first. LAN sessions keep their own shared clock.

### Driving and riding

Approach a vehicle in the Lab pit row and press **F** to get in or out.
Use **W/S** to accelerate and brake, **A/D** to steer, **Shift** for nitro
and **Space** for the handbrake. Press **C** to cycle cameras. Move the
mouse or right stick to look around. Chase view recentres while moving.
Free orbit holds its angle. Press **R** to right an overturned vehicle.

Hold the same pedal pressure through takeoff to keep the nose steady.
On an analogue trigger, squeeze further for pitch. With a keyboard,
release the accelerator you held on the ramp. Press **W** to
pitch forward or **S** to pitch back. **A/D** rolls the vehicle. Hold
**Space** with **A/D** to turn the nose left or right. Release the controls
to level out. Chase view keeps its side of the vehicle through reverse
launches and flips, then settles behind the vehicle on landing.

With an analogue handbrake, moving from released to fully pressed
blends roll into yaw. Pitch, roll and yaw share the available input
range, so holding a diagonal does not double the turn rate. The circuit
pilot releases driving inputs in free flight and resumes steering on
wheel contact.

For a **V8 Rock Hopper** wheelie, launch straight with **W + Shift**.
Ease off the boost or steer to bring the front tyres back down.

Select **Trail moto** in the garage or start in the saddle with
`NY_RALLY=1 NY_RALLY_PRESET=8 ./make ny etc/labs/editor.ny --engine`.
Hold **W + left Ctrl** at speed to lift the front wheel. Release Ctrl to
bring it down. In the air, hold **left Ctrl** to rotate backwards or
**left Ctrl + S** to rotate forwards. On a controller, pull back or push
forward on the left stick. Release before landing to level the bike.

### Range equipment

Pulse fires once per press. Relay and the 30-round AK-12 fire while held.
Fan fires a central pellet surrounded by seven more. Empty magazines reload
automatically. With a firearm in hand, press **T** to inspect it, buy parts
and select a finish. Hands, pending pickups and the katana have no fitting menu. Gravity and Grapple fit on the muzzle. When you target a miniature,
**T** opens construction materials instead.

Select **Wings** on the Tab wheel and triple-jump to glide: press **Space** to
jump, press **Space** in the air to double-jump, and tap **Space** a third time
in the air to open the wings.
Bank with **A/D**, boost with **Space**, roll with **Z** or loop with **S+Z**.
Tap **Space** repeatedly within 0.38 seconds of each press to build speed.
Hold the last press to sustain thrust. The speed limit rises with altitude.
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
[`museum/miniatures.ny`](../../../core/os/render/viewer/play/museum/miniatures.ny),
using [`voxel/diorama.ny`](../../../core/os/render/viewer/graphics/voxel/diorama.ny).
[`voxel/construction.ny`](../../../core/os/render/viewer/graphics/voxel/construction.ny)
owns occupancy, support, fragments, collision and snapshots. The
[`engine/world/parts/blocks.ny`](../../../core/os/render/viewer/engine/world/parts/blocks.ny)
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

[`museum/session.ny`](../../../core/os/render/viewer/play/museum/session.ny)
owns the generated GLB cache in the configured cache directory's `museum/`
child. Its key follows generator source dependencies and scene options.
Use `NY_MUSEUM_CACHE=0` to exercise regeneration and `NY_MUSEUM_MERGE=0` to
preserve individual authored pieces for editing.

## Shared viewer APIs

The character APIs live under `core.os.render.viewer.play.player`.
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
use core.os.render.viewer.play.player.rig as rig
use core.os.render.viewer.graphics.geometry.quaternion as quat
use core.math.parse.3d.gltf.builder as builder

def player=rig.create("motion")
assert(player.len>0,"player scene")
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

## Navigation

`core.math.nav` finds paths for game agents and tools. Every module keeps its
tables in raw untagged buffers, so a query allocates only its result list. Each
module has a `#main` self-test (`ny core/math/nav/grid.ny`).

| Module | What it does |
| --- | --- |
| `core.math.nav.grid` | Weighted occupancy grids: A*, weighted A*, Jump Point Search, line of sight, string pulling, flow fields |
| `core.math.nav.hpa` | Hierarchical A* (HPA*) over a grid's clusters, for large maps |
| `core.math.nav.graph` | Directed weighted graphs: A*, Dijkstra, bidirectional Dijkstra, greedy, callback search |
| `core.math.nav.mesh` | Navigation meshes: locate, nearest point, A* + funnel paths, raycast, blocking, area costs |
| `core.math.nav.build` | Navmeshes from collision triangles or a physics BVH (radius, height, step, slope), dynamic obstacles |
| `core.math.nav.steer` | Arrive and path following, crowds with local avoidance that slide along navmesh walls |
| `core.math.nav.heap`, `core.math.nav.vec` | Min-heap and growable raw vectors used by the others |

### Grids

Cells hold a weight byte: 0 blocks, 1..255 scales the cost of crossing the
cell. A step from `a` to `b` costs `len * (w(a) + w(b)) / 2`. The corner rule
decides diagonal moves: `DIAG_NONE` (4-connected), `DIAG_SAFE` (default; both
orthogonal neighbours free), `DIAG_ONE` or `DIAG_ALWAYS`.

```ny
use core.math.nav.grid as G
def g = G.grid_new(128, 128)
G.grid_fill(g, 40, 0, 41, 100, 0)          ; a wall, half-open rectangle
def path = G.astar(g, 2, 2, 120, 5)        ; cell indices y*width+x, [] if unreachable
def cost = G.last_cost(g)
def ways = G.smooth(g, path)               ; waypoints with clear line of sight
def fast = G.jps(g, 2, 2, 120, 5)          ; same cost on uniform grids
def ff = G.flow_new(g)
G.flow_build(ff, [G.grid_index(g, 120, 5)])
def step = G.flow_next(ff, 7, 9)           ; next cell toward the goal, for any agent
```

`astar(g, ..., hw)` with `hw > 1` is weighted A* (cost at most `hw` times the
optimum). `jps` treats every walkable cell as cost 1 and needs `DIAG_SAFE`;
otherwise it falls back to `astar`. `astar_in` and `dijkstra_in` search inside
a rectangle.

For large maps, `hpa_new(g, 16)` builds an abstract graph of cluster
entrances; `hpa_path` returns a legal cell path, usually within a few percent
of optimal. Call `hpa_rebuild` after editing cells.

### Graphs

```ny
use core.math.nav.graph as GR
def g = GR.graph_new(n)
GR.graph_link(g, a, b, cost)               ; or graph_edge for one direction
GR.graph_pos(g, a, x, y, z)                ; optional: enables the A* heuristic
def route = GR.graph_astar(g, s, t)        ; graph_bidirectional, graph_greedy
GR.graph_dijkstra(g, s)  GR.graph_dist(g, t)
```

`graph_search(n, s, t, neighbors, heuristic)` searches implicit graphs:
`neighbors(node)` returns `[next, cost, next, cost, ...]`.

### Navigation meshes

A mesh is a set of convex polygons joined by portals. Edges that overlap in
the xz plane, fully or partly (T-junctions), and whose heights differ by at
most `step` become portals, so the input needs no welded vertices.

```ny
use core.math.nav.build as B
use core.math.nav.mesh as M
mut m = B.nav_from_bvh(static_tree, 0.25, 0.35, 1.8, 0.4, 45.0)  ; cell, radius, height, step, slope
def path = M.mesh_find_path(m, ax, ay, az, bx, by, bz)          ; [x,y,z, ...] corners
def hit = M.mesh_raycast(m, x, y, z, tx, tz)                    ; [hit, t, x, y, z, nx, nz, poly]
def id = B.nav_obstacle_add(m, cx, cz, 1.2)
m = B.nav_rebuild(m)                                             ; new mesh; the old one is freed
```

`nav_from_bvh` and `nav_from_triangles` rasterise the geometry into a
heightfield, keep floors with headroom, erode them by the agent radius, and
merge the cells into rectangles. Floors must face +y (counter-clockwise from
above); steep and downward faces only block. The mesh keeps the heightfield,
so `nav_rebuild` re-applies obstacles without the collision geometry.

`mesh_from_triangles` (either winding) and `mesh_from_polys` take authored
walkable polygons. For these, pass the agent radius to `mesh_find_path`: it
skips narrower portals and keeps the path that far from portal ends. Meshes
from `build` are already eroded, so pass 0.

`mesh_block_circle(m, x, z, r, +1/-1)` blocks polygons immediately, without a
rebuild. `mesh_set_cost` makes polygons more expensive to cross.

Polygon A* enters each polygon where the straight line to the goal crosses the
portal. This is the usual navmesh approximation, so a corridor can be slightly
longer than the true shortest path. The funnel then pulls the path taut.

### Steering

```ny
use core.math.nav.steer as S
def c = S.crowd_new(64)
def id = S.crowd_add(c, x, z, 0.35, 1.6)
mut i = 0
; each frame:
i = S.path_next(path, i, S.crowd_x(c, id), S.crowd_z(c, id), 0.8)
S.crowd_target(c, id, path[3*i], path[3*i+2])
S.crowd_step(c, dt, m)                     ; m may be 0
```

Each step, every agent tries candidate velocities and picks the one closest to
its preferred velocity that avoids a collision soon. It assumes each neighbour
takes half of the avoidance. A separation push resolves overlaps.

### Tests and measurements

Probes under `etc/labs/tests/code/probes/nav/` run at `-O0` and `-O2`:
`./make test --pattern probes/nav`. They check optimal costs against
brute-force relaxation on random weighted grids for every corner rule, JPS
against A*, flow-field descent, HPA* reachability and cost. They also check
that funnel paths stay on random meshes, T-junction and step portals, agent
radius, the voxel builder (ramps, islands, erosion, obstacles), graph search
against Bellman-Ford, crowd avoidance, and a navmesh of the lab plan.

## Author and generate scenes

The Museum sources are in
[`core/os/render/viewer/play/museum/`](../../../core/os/render/viewer/play/museum/).

- `design.ny` builds the editable recipe. `author.create` options include
  `spacing`, `aisle`, `pedestal_height` and `exhibit_size`. Keep camera and node names
  stable because scene selection, clips and tests use them.
- `prototype.ny` assigns Museum materials and projects procedural grid
  textures in metres. The reusable image generator is
  `core.os.render.viewer.graphics.texture.prototype`; tints share images and both
  positive and negative UV coordinates repeat. Collision positions keep
  their original coordinate frame.
- `labs.ny`, `collection.ny`, `comparators.ny`, `kinetics.ny` and `studies.ny`
  author gallery studies. `bay.ny` builds the lab's contact bay (rings on a
  peg, an open vessel, a box stack, a CCD barrier); `miniatures.ny` places the
  voxel exhibits.
- `author.ny` assembles geometry and source models. `session.ny` registers
  transient GLB bytes for the normal loader. Executing
  [`museum/mod.ny`](../../../core/os/render/viewer/play/museum/mod.ny) writes that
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

### Checking contact stability

Run `./make test --pattern probes/physics --cold` to check friction, impacts,
sleep, replay and vehicle handling. The `solver-contact` probe checks an
off-centre load, a turning contact normal and the same simulation with
and without a worker. For a numerical check of the Lab stations, run
`build/release/ny -O2 core/math/physics/stations.ny`. Each station reports
its physical result and the first tick where replay diverged. Zero means
the replay matched.

Use `core.math.physics.storage.describe(w)` to measure a world. Each
live contact uses 103 doubles for the solver. The next step retains
19 doubles per contact to match pairs and reuse impulses. After matching,
the optional solver worker reuses that space to divide independent groups
of bodies. Use `snapshot_bytes(w)` for the total checkpoint cost including
the moving collision tree.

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
./make ny -O2 -o build/diagnostics/museum/drive core/os/render/viewer/base/diagnostics/drive.ny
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
NY_SCENE_STAGE_TRACE=1 NY_BENCH=1 \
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
`tile OUT.png [--cols N] [--width PX] [--scale S] [--crop X,Y,W,H] [--labels a,b] [--header TEXT] IN...`.
Keep original captures alongside the labelled comparison sheets.

## Player animation diagnostics

The scenario catalog is
[`player/diagnostics/animdump.ny`](../../../core/os/render/viewer/play/player/diagnostics/animdump.ny).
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
./make ny core/os/render/viewer/play/player/diagnostics/posesheet.ny \
  build/diagnostics/museum/poses.jsonl \
  --marks build/diagnostics/museum/marks.txt \
  --out build/diagnostics/museum/poses.png --frames 6 --mesh
./make ny core/os/render/viewer/play/player/diagnostics/posesheet.ny \
  --holds --out build/diagnostics/museum/holds.png
```

`posecheck.ny` audits TORSO, BACK, STRETCH, SINK, FLOAT, KNEE, CROSS, GRIP,
WEAPON, WRIST and POP. Confirm the recorded motion and camera actually match
the intended scenario before interpreting a flag. `anim sheet MOVE PREFIX OUT.png`
tiles the scenario's captured camera rows. The driver and pose-sheet
commands expose `main` and are inert when imported.

| Diagnostic layer | Source |
| --- | --- |
| Capture, replay and frame statistics | [`harness.ny`](../../../core/os/render/viewer/base/harness.ny) |
| Command-line driver | [`diagnostics/drive.ny`](../../../core/os/render/viewer/base/diagnostics/drive.ny) |
| Pose analysis and solved hand sheets | [`posecheck.ny`](../../../core/os/render/viewer/play/player/diagnostics/posecheck.ny), [`holdsheet.ny`](../../../core/os/render/viewer/play/player/diagnostics/holdsheet.ny) |
| Pose-sheet command | [`posesheet.ny`](../../../core/os/render/viewer/play/player/diagnostics/posesheet.ny) |
| CPU contact-sheet renderer | [`diagnostics/sheet.ny`](../../../core/os/render/viewer/base/diagnostics/sheet.ny) |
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

Use **Render** in Studio or pass `--shading MODE` to inspect a scene.
Return to `--shading lit` to see the finished frame.

| Mode | What to look for |
| --- | --- |
| `ao` | Contact shading from the visible depth buffer. |
| `gi` | Diffuse bounce from the screen, plus voxel and surfel lighting when those sources are available on Vulkan. |
| `shadow` | Sun visibility. White receives direct light and dark areas are in shadow. |
| `refraction` | Light transmitted through optical surfaces. The compatibility shader shows the material tint. |
| `culling` | Front faces in teal and surviving back faces in coral. Culled faces produce no pixels. See F4 for part counts on the hybrid GPU path. |

Set sampling radius and bounce independently of reflections in **View →
Lighting and shading**. Only the screen-space contribution is limited to
visible surfaces.

In the Environment inspector, choose **Snow** and let the scene run.
Snow settles on exposed meadow and voxel surfaces. Rain melts it faster
than clear weather. To compare captures at the same weather phase, set
`NY_WIND_TIME=40` before launch. The pinned preview assumes the selected
weather has held since time zero.

**Options → Graphics** and the editor’s **Shading & exposure → Light transport**
include ray-traced contacts. Short screen-space rays trace toward the sun
using visible depth. All presets start with contacts off. Choose 8 or 16 steps to enable them. Enable sun shadows and use a perspective camera to see the effect.
For captures set `NY_UI_CONTACT_RAYS=8` or `16`. Crisp shadow edges use
four depth comparisons. A nonzero sun diameter enables soft penumbrae.

Open **Ray tracing & geometry → Ray tracing**. Live tracing, GPU tracing
and denoising start off. **Use Vulkan compute** adds one sample per pixel
per update and reuses the triangle hierarchy that Studio builds for the
CPU. Camera edits restart accumulation. Posed meshes replace their previous
geometry before tracing resumes. The preview can report hardware ray-query
support, but the compute shader traverses the hierarchy itself.

The CPU handles emissive sampling, adaptive screen radiance, unavailable
devices and outputs larger than 2,097,152 pixels. Both paths use the same
linear output and optional depth, normal and material guided filter.
The live viewport lets you set still width, samples per pixel,
diffuse bounces and denoising. Set zero bounces for direct lighting.
**Sun diameter** ranges from a point source to a 6° studio light. A wider
source softens cast shadows and benefits from more samples. Navigation
uses a 96-pixel preview with a point source. Live
tracing supports up to 100,000 visible triangles. Turn off the live mode
to render a larger authored scene and export PNG or EXR.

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

Hardware OpenGL uses the shared lit shader when supported. Mesa llvmpipe
and softpipe default to the lighter compatibility shaders to reduce
startup time. Set `NY_GL_LIT=1` to opt into the full shader on these
software drivers or `NY_GL_LIT=0` to request compatibility shading.

Use **F3** for frame statistics. `NY_VK_QUEUE_TIMESTAMPS=1` includes the last
completed graphics interval on Vulkan devices with timestamp support.
Add `NY_VK_GRAPHICS_STAGE_TRACE=1` to pair CPU command recording time with
GPU time in the Renderer page and expanded panel. Each row ends at the named
marker. Skipped markers leave a longer interval, and only the first occurrence
of each marker counts. Rows appear after the frame fence completes. CPU and
GPU work can overlap. The CPU page also measures game audio updates on the
main thread, excluding the mixer thread.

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

### Deterministic captures and recording

`core.os.render.viewer.film.recorder` turns the real renderer into a headless
frame-dump and fixed-step recording surface. `rec.open()` creates the hidden
surface, `rec.begin_frame(rec, i)`/`rec.end_frame(rec, i)` lock the renderer
clock to frame `i` at the session's fps and write numbered PNGs, and
`rec.capture_index(rec, i)` or `rec.capture_at(rec, seconds)` can snapshot a
frame already drawn through the packet or immediate path.

While the clock is locked, `gfx.get_time()`, `gfx.get_frame_time()` and
`gfx.get_delta_time()` return the requested timeline values instead of wall
time. Any frame can therefore be captured forwards, backwards, held, or jumped
to the end of an animation immediately; `rec.steps(start, duration, dt)`
returns fixed simulation timestamps without waiting for real-time playback.

```bash
env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET \
  NY_UI_BACKEND=none NY_UI_HEADLESS=1 NYTRIX_VK_ALLOW_HEADLESS=1 \
  NY_UI_RENDER_FALLBACK=0 NY_BOOT_FRAMES=build/boot-frames \
  build/agentplay/boot_frames.bin
```

`core/comp/tools/film/boot_frames.ny` uses this path to dump the real startup
lockup from the native Vulkan renderer with no display server.

Enable traces only for the subsystem being checked: `NY_SENTRY_TRACE`,
`NY_GLASS_TRACE`, `NY_PICKUP_TRACE`, `NY_RAIL_TRACE`, `NY_TREAD_TRACE`,
`NY_FOOT_TRACE`, `NY_HAND_DEBUG`, `NY_GRIP_TRACE` and `NY_FOLEY_TRACE`.
`NY_TIME_SCALE_PCT=25` slows a movement capture. `NY_HALL_SKY_FILL` controls
the sheltered sky contribution (0–100, default 35); `NY_SIGN_STROKE=1` selects
the stroke-lettering path. Check a switch's owning source before relying on
its range or default in a reproducible run.

## Rehearse a continuous player route

Run a front flip down the Lab aisle, turn around and backflip on the way
back. The player moves through the regular collision controller. Each
destination starts the next leg as soon as the player comes within 50 cm.

```bash
NY_MUSEUM_SCENE=lab NY_SPAWN='0,0.3,29,0,8' \
  NY_TAS='0,19:front;0,29:back' NY_TAS_STEPS=4 \
  ./make ny etc/labs/editor.ny -- --engine -vk --museum --physics walk --physics play
```

For short takes, set the starting pose with `NY_SPAWN` and the route with
`NY_TAS`. Use the follow camera for the movement course and the walk camera
for the physics stations. Named stops follow the map when it reloads.

| Take | Starting pose | Route |
| --- | --- | --- |
| Obstacle run | `61,0.3,-36.5,0,-9` | `61,-48:jump;61,-58:dash;61,-37:roll` |
| Movement course | `2,0.3,-57,0,-10` | `1,-65:dash;1,-76:jump;2,-57:roll` |
| Physics | `-17.9,0.3,13.6,0,-8` | `pendulum:look;sparring:look;ragdoll:look` |

For the filmed route, run `NY_TAS_CHAPTER=controller build/agentplay/tas.bin`
after building the recorder from `core/comp/tools/film/tas.ny`.
The capture sets `NY_TAS_COURSE=1` for one additional breakable wall and
three sentries. The drill uses the range’s weapon, fracture and tracking
systems. Ordinary Lab visits retain their original layout.

For a route you can reshape in Studio, save cameras along a walkable path.
Name them `Entry`, `Arch` and `Exit` and set
`NY_TAS='Entry;Arch:front;Exit:dash'`. Move the cameras to change the route,
save the scene and reload it. The player follows their world X and Z
coordinates. A camera name takes precedence over a Lab station name.
You can mix either with literal `x,z` points. Separate destinations with
semicolons. The optional action on a leg is `run`, `jump`, `front`, `back`,
`roll`, `dash`, `look`, `burst`, `kick`, `climb` or `fly`. Use `kick` on
the leg leaving a wall run, `climb` for a head-on scramble and `fly` as
a final heading for a triple jump and four seconds of powered flight.
Leave room for a run-up and landing.

For a firing drill, start the Lab with `NY_SPAWN=61.5,0.3,4,0,-5`,
`NY_HELD=5` and `NY_TAS='61.5,-4:burst;67,-4.5:burst'`. Each burst
turns the player toward a point and fires twice from a stationary position. Set `NY_TAS_STRAFE=1` for moving fire.
Set `NY_TAS_RAW=1` with `NY_TAS_FRAMES` to write uncompressed RGBA frames
at the capture resolution.

The player checks the current collision map for obstacles and plans short
detours on level ground. Add waypoints around long walls or changes of floor.
A blocked leg times out and logs its destination. The camera screenshot
tour (`NY_TOUR`) takes precedence when enabled.

`NY_TAS_STEPS` sets the number of 60 Hz player steps per rendered frame
(1–600). Use 1 for full motion at 60 fps, 2 at 30 fps or 4 for a quick
preview. Values such as 120–600 — or 0, which selects 600 — fast-forward the
tour in a few frames for quick screenshot and dump iteration. Fast forward
affects the player only. Moving scenery, audio and other simulations keep
their own clocks.

## Browser and WebAssembly

### Playable examples

**Breakout** demonstrates collision response. Press Space to launch and
steer with A and D. Try hitting the ball near the edge of the paddle.
In [breakout.ny](https://github.com/nytrix-lang/nytrix/blob/main/etc/labs/demo/breakout.ny),
follow `step` to see how the ball changes direction and `burst_at` emits
particles at the point of contact.

**Pong** demonstrates a fixed simulation step. Move with W and S and watch
how the ball leaves a moving paddle. In [pong.ny](https://github.com/nytrix-lang/nytrix/blob/main/etc/labs/demo/pong.ny),
`update` accumulates elapsed time and calls `step` at fixed intervals.
The `bounce` function combines paddle speed and impact position to set
the return angle.

Press R to reset either game or Escape to close the player. The manual
downloads each WebGL2 application when you launch it. For the 3D example,
click the Nytrix logo and choose **Explore Museum**. In the Lab, press Space to jump,
then Z for a front flip or S + Z for a backflip.

### Browser target

Use a compile-time guard for browser-only declarations. When cross-compiling,
`os()` in this guard follows the compilation target. A Linux host building for
WebAssembly selects the web branch.

```ny
#if comptime { os() == "web" } {
   def bool IS_WEB = true
} #else {
   def bool IS_WEB = false
} #endif
```

The browser target has its own host API. It does not inherit native filesystem,
process, thread, audio, or Vulkan support merely because similarly named APIs
exist on native targets. Check the capability used by the program on the exact
browser route.

Prerequisites: a compiler checkout with browser tooling and a WebAssembly-capable browser.

### Build and test

Run `./make docs serve` to open the manual on port 8080. Existing playable
exports stay available while changed games rebuild in the background.
Install Binaryen for `wasm-opt` to export games. Use `./make docs serve --no-games`
to skip them or `./make docs --games` for a complete static build that waits
for every export. Set `NYTRIX_WEB_CACHE=0` to force fresh exports.

```bash
./make web etc/labs/demo/pong.ny --out build/web/pong
./make web-check etc/labs/demo/pong.ny
./make web-test
./make wasm path/to/program.ny --out build/program.wasm
./make bench-wasm
./make web-demos
```

`web` builds a deployable browser app; `wasm` emits a Wasm artifact; `bench-wasm`
builds the freestanding Nytrix and C duel modules under `<build>/bench-wasm/`
and runs all 10 anti-cheat gates against the pinned fixtures in
`etc/assets/dict/corpus/wasm/`. Use the project command's help for options and
prerequisites:

```bash
./make help web
./make help wasm
./make help web-test
```

### Standalone and freestanding Wasm flags

For zero-import freestanding `wasm32-unknown-unknown` modules (no browser host
imports, no `--allow-undefined`, stripped symbol/`name` sections, `--stack-first`
linear memory layout, `--gc-sections`, `--merge-data-segments`, and LTO):

```bash
ny --wasm --wasm-freestanding -no-std \
   --opt-level=z \
   --wasm-stack-size=1048576 \
   --wasm-export=ny_alloc,ny_free,my_kernel \
   --emit-wasm=out.wasm kernel.ny
```

Flags:

- `--wasm-freestanding`: disallow unresolved imports (drops `--allow-undefined`),
  omits implicit `_ny_top_entry`/`main`/`ny_web_*` exports, emits
  `--export-table` only when indirect function values are rewritten, and lowers
  default initial linear memory to `2 MiB` (vs `16 MiB` browser default).
- `--opt-level=z` / `-Oz` (size) vs `-Os` vs `--opt-level=3` (speed): forwarded
  through `clang`, `wasm-ld --lto-O*`, and `wasm-opt`.
- `--no-wasm-opt`: skip the post-link Binaryen `wasm-opt` pass so the exact
  `clang`/`wasm-ld` output is emitted.
- `--wasm-simd` / `--no-wasm-simd`: toggle `simd128` (`-msimd128` /
  `-mno-simd128`, mirrored to `wasm-opt`).
- `--wasm-stack-size=<bytes>`: explicit `--stack-first -z stack-size=<bytes>`
  (default `1048576` = `1 MiB`).
- `--wasm-initial-memory=<bytes>`: override `--initial-memory` (rounded up to
  64 KiB pages, always >= stack + 64 KiB).
- `--wasm-export=<sym1,sym2,...>`: preserve and emit `ExternalLinkage` C-ABI
  wrappers (`u32`/`i32`/`i64`/`u64`/`f32`/`f64`/`void`) for the listed
  functions and pass `--export=<sym>` to `wasm-ld`.

Freestanding `-no-std` modules can declare the built-in compiler prelude
intrinsics `rt_wasm_heap_base() i64`, `rt_wasm_memory_size() i64`,
`rt_wasm_memory_grow(i64) i64`, and `rt_wasm_black_box(i64) i64` with zero
host imports.

### Host boundary

Browser code runs through explicit imports and browser capabilities. APIs that
need a user gesture, permission, secure context, WebSocket server, or live
browser lifecycle can fail or be unavailable even when the program compiles.
Handle those results rather than assuming desktop behavior.

The maintained browser path includes a WebGL2 runner and a minimal Wasm
runtime. The separate Emscripten adapter has its own build and import contract;
use it only when the project requires that toolchain. See [UI](ui.md) for
application code and [Networking](networking.md) for browser networking.

### Diagnose a failure

Record the full command, target, browser, host capability, and first failing
observable result. Separate a compile/link failure from a denied browser API or
and a missing service. See [Execution routes](status.md#execution-routes) for route differences and
[Testing](debugging.md#testing) for repository checks.

## The player

The player is a 52-joint robot made entirely in Ny: shapes, skeleton, skin,
materials and movement. There is no model file. It is built in memory when a
scene needs it.

```sh
NY_PLAYER_PREVIEW=build/player.png ny core/os/render/viewer/play/player/rig/player.ny
```

This draws the T-pose, idle, rear, run, swing and grip views in software. Set
`NY_PLAYER_EXPORT` to a new path ending in `.glb` for an inspection copy; an
existing file is never overwritten. In Ny, `rig.create("motion")` returns the
editable scene and `player.load()` the loaded glTF data.

| Module | What to edit there |
| --- | --- |
| `core/os/render/viewer/graphics/geometry/kit.ny` | Shape kit: shells, plates, blocks, turned parts, rods, axles, cables and slats, with mirroring and one skinned mesh per finish. Reusable for other models. |
| `core/os/render/viewer/play/player/rig/skeleton.ny` | Body proportions in millimetres, joint order, straight fingers and the skin. |
| `core/os/render/viewer/play/player/rig/player.ny` | The robot: finishes, head, chest, waist, arms, hands, legs and feet. |
| `core/os/render/viewer/play/player/rig/motion.ny` | The nine clips. Foot paths and arm swing are short tables; knees and elbows follow from the limb lengths. |
| `core/os/render/viewer/play/player/rig/hinge.ny` | Keeps elbows and knees folding about their drawn axles after contacts and reach. |

`player.create({"thigh":430.0,"shin":430.0,"hip_y":962.0,"hips":1015.0})`
builds a variant with other proportions. Raise `EDITION` in `player.ny` after
changing the body so cached grips and rooms are rebuilt. Keep the toe axle at
34 mm and the pads 8 mm above the origin. The checks are in
`etc/labs/tests/code/probes/physics/player-model.nshape`.

## Custom cameras and render passes

A game can register named callbacks before starting the standalone host or editor.
Each callback takes a single `any` argument, updates the supplied values or
issues draw calls, and returns `0`. Keep GPU resources owned by the game and
detach the callback before releasing them.

```ny
use core.os.render.viewer.engine.pipeline as pipeline
use core.os.render as gfx

fn lens(any frame) any {
   frame["projection"][10]+=0.12
   0
}

fn marker(any frame) any {
   gfx.set_model_matrix(frame["world"])
   _=gfx.draw_cube([0.0,1.1,-3.0],0.25,[0.3,0.8,1.0,1.0])
   0
}

_=pipeline.attach("projection","lens",lens)
_=pipeline.attach("opaque","marker",marker)
```

The projection callback receives a copy of the column-major 4×4 matrix with
the two dimension fields at the front. Invalid shapes or nonfinite elements
fall back to the original lens. The other stages receive `scene`, `world`,
`view`, `view_projection`, `width`, `height` and `stage`. The scene is borrowed.
Each stage runs up to 32 callbacks in registration order. Restore custom
graphics state before returning. Registry changes during a pass are rejected.

| Stage | When it runs |
| --- | --- |
| `projection` | On camera rebuild, before the editor applies its dock offset |
| `portal` | Inside a destination view before capture. Registering a callback disables dormant image reuse |
| `opaque` | After the main world geometry, before portal compositing |
| `before_post` | Before scene anti-aliasing |
| `after_post` | After scene anti-aliasing, before the editor overlays |

The editor's Game panel lists registered render callbacks, their most recent
CPU cost and a toggle for each. `pipeline.inspect()` returns the same
snapshot in nanoseconds. `pipeline.enable("opaque","marker",false)` pauses a
callback without changing its order. Use `pipeline.detach("opaque","marker")`
to remove it. The benchmark
fast path skips the world draw callbacks.

## Experimental spaces and the voxel quarry

`core.os.render.viewer.engine.space` provides geometry operations independent
of a particular game. `through` composes paired aperture frames along a path.
`repeat_frames` produces breadth-first placements with a depth and count
limit. `apparent_size` moves and scales an object about the eye, preserving its
projected silhouette. `rotate4` rotates a four-coordinate point in any plane.
`project4` rejects points at or behind the 4D camera. `ball_shift` translates
points inside the open unit Poincaré ball. Check for an empty list on invalid
input. Games supply the corresponding rules for collision and traversal.

| Function | Use |
| --- | --- |
| `box4`, `slice4` | Build a 4D box, then cut it at one W into the faces a player sees |
| `ball_walk` | Move a hyperbolic position by a step in the walker's own units |
| `anamorph` | Push parts of a figure along the sight lines from one eye position |

A single branch of `repeat_frames` can be at most 32 levels deep.

```ny
use core.os.render.viewer.engine.space as space
use core.os.render.viewer.graphics.geometry.matrix as m

def stair=m.mat4_translate(0.0,1.0,-2.0)
def rooms=space.repeat_frames(m.mat4_identity(),[stair],12,13)
def point=space.project4(space.rotate4([1.0,0.0,0.0,0.5],0,3,0.35))
```

In **Engine Expo → Labs → Voxel**, choose **Blueprint** to copy a build.
Left-click copies placed blocks inside the brush without cutting them.
Right-click sets the bottom of the copy on the target face. The preview
disappears if a block or the player would obstruct the paste. Materials
are preserved and one undo removes the entire copy. Blueprints ignore
mirror mode.

In local play, **Save** records placed blocks and excavations in a separate
file for each shape, seed and relief setting. **Load** replaces the edits
for the current world and clears its undo history. These files use the
Museum save path plus `.quarry-<shape>-<seed>-<relief>.json`. A blueprint
is held in memory and can be pasted into another world during the session.

The Quarry stands in an endless block world, `viewer/graphics/voxel/terrain.ny`. Nine
nested grids follow the player. Each level doubles the cell size, from
0.5 m to 128 m. Each chunk spans 32 cells. Set `NY_VOXEL_VIEW` from 3 to
16 to choose the number of chunks on each side of the camera. At 10 the
outer grid extends about 41 km from its center; at 16 about 65 km. Proper
hardware defaults to 10 and uses more worker threads. Set
`NY_VOXEL_PRELOAD=1` to finish the whole streaming window before drawing,
so captures and distant views do not show coarse fallback chunks; large
views take a while to preload. Fog and terrain limit
what you see. Mountains, stepped mesas, rivers, lakes,
forests, tunnels and floating islands are pure functions of the seed and the
position. Worker threads build chunks nearest first and merge equal faces.
A coarse chunk stays visible until all four finer ones over it are ready.

| Function | Use |
| --- | --- |
| `step(tree,x,z)` | Stream around the player and hang the nine nearest chunks on `tree` as collision |
| `draw(world,x,z,yaw,pitch)` | Draw the chunks ahead of the player |
| `height(x,z)`, `sea_level(x,z)` | Ask for the ground or the water over a point |
| `settle(x,z)` | Finish every window now, for tests and pictures |
| `release()` | Join the workers and free every chunk |

`step` builds the ground under the player before it returns, so a teleport
never falls through. Vertices are relative to their chunk, but the camera
matrix is single precision, so far beyond 100 km from the origin the picture
starts to jitter.

In build mode, left click breaks a block and right click places one. Middle
click picks the targeted material and selects the single-block brush. Press
**T** or **D-pad Up** to open the palette. With a compatible weapon equipped,
the same shortcut opens attachments. Near a car, press **F**, **Triangle**
or **Y** to enter. The HUD follows the last device used. Choose the controller
icon style in Settings if automatic detection misses your pad.

`core.os.render.viewer.engine.world.parts.effects.burst` emits a cone of `dust`,
`chip` or `streak` particles into the shared 512-particle pool. Pass the
kind, origin, normal, count and RGBA, then optional speed, lifetime, size,
spread and growth. The return value counts accepted particles. `draw` already
advances the simulation. Use `advance` separately only for a no-draw step.
Call `release` when unloading.

The renderer checks sustained memory growth every 60 frames. The default
limit is 512 MiB. The viewer scales it to one third of its memory budget,
clamped to 128–512 MiB. `NY_RENDER_GC_GROWTH_MB` overrides the limit, and
zero disables the automatic trigger. Temporary gate loads start tracking before
the importer allocates, unless the trigger or collector is disabled. `NY_RENDER_GC=0` disables the renderer
collector. For a CPU-only simulation with collection enabled, call
`core.os.render.viewer.base.shared.frameheap.finish()` once per simulated frame.

## Game audio

Import `core.os.sound.game` to run a game mix independently of the renderer.
Warm the action and outdoor sounds with `prepare()` and the footstep bank
with `prepare_steps()`. Call `listen` with the collision tree and listener
orientation, `events` with per-character counters, `step` with the ground
material and `environment` with weather and shoreline observations. The
scene owns the borrowed collision tree. Call `close()` when leaving the
game to stop the shared mixer before freeing its sound banks.

Next:

- [UI](ui.md) — build windows, editors and toolkit interactions.
- [Testing](debugging.md#testing) — run and maintain native fixtures.
- [Performance](performance.md) — measure startup and frame cost.
