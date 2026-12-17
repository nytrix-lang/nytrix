<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":430,"summary":"Build a windowed program and check rendering or input support on its target."} -->
# UI

Use `core.os.ui.window` for window and input state and
`core.os.ui.render` for drawing. Native and browser targets have different host
capabilities; a matching function name is not proof of matching behavior.

Prerequisites: a supported display or browser host for the UI path being used.

## Start from a working project

The repository has focused programs under [`etc/labs/`](../../../etc/labs/):

- `engine.ny` exercises the renderer and asset viewer.
- `input.ny` displays keyboard and gamepad input.
- [`manager.ny`](../../../etc/labs/manager.ny) combines Files, Monitor, Framebuffer,
  Windows and System. Set `NY_MANAGER_ROOT` to choose the initial folder.
  Use Ctrl+plus or Ctrl+minus to zoom all pages and Ctrl+0 to reset to the
  display density. Set `NY_UI_SCALE` for the initial zoom and `NY_UI_WIDTH`
  and `NY_UI_HEIGHT` for the initial window size.
  - **Browse** with Ctrl+L and Tab completion, Ctrl+F to filter and Ctrl+H for
    hidden files. Ctrl+T opens a folder tab, Ctrl+Tab cycles tabs and Ctrl+W
    closes one. Expand branches in the folder tree independently of the active
    pane. Ctrl+N creates a folder and F2 starts a rename. On Linux, F7
    opens a terminal in the current folder. Right-click a folder to launch
    there instead. Set `TERMINAL` to an executable name or absolute path.
  - **Drop files from another application** onto a file pane to copy them to
    its current folder on Linux. Existing names use the usual conflict prompt.
    Drop a file onto an open Quick Look viewer to switch previews without copying.
  - **Rename several items** with F2 on Linux x86-64 or AArch64. Review
    the current and proposed names before pressing Enter. Esc cancels.
    Pattern accepts `{name}`, `{ext}` (including the dot) and `{n}` through
    `{nnnn}` for numbering in display order. Insert counts Unicode characters.
    Case changes ASCII letters. Regex replaces the first POSIX extended
    match in each stem and accepts `\1` through `\9` for capture groups.
    Duplicate and occupied names stop the batch.
  - **Trash and restore** on those Linux targets with Delete or a drop on
    Trash in Places. Select items in Trash and press Ctrl+R to restore.
    This uses the desktop home Trash on the same filesystem and keeps
    recovery information across launches. Ctrl+Z undoes renames, Trash,
    restores and same-filesystem moves. Undoing a copy, link, compression
    or extraction moves the outputs to Trash. Ctrl+Shift+Z or Ctrl+Y
    redoes the operation. History holds 32 batches in this session.
    Batches with replacements or cross-device moves have no undo entry.
  - **Select** with Ctrl+click, Shift+click, Ctrl+A, the arrow keys or a drag
    rectangle. Right-click a file for Quick Look, View as hex and file actions.
    Ctrl+C copies the selected paths. On X11 it also offers a URI list and
    GNOME copied files for pasting into a desktop file manager.
    On Linux x86-64 and AArch64, Alt+Enter or **Properties** shows the type,
    location, modification time, access bits and numeric owner and group.
    For regular files, choose **Calculate SHA-256** and then **Copy SHA-256**.
    Escape cancels the read.
  - **Preview pane** follows the selection. Press F4 in single-pane mode
    at 740 logical pixels or wider. At 880 pixels the toolbar also has a
    Preview button. The pane highlights supported source files, displays
    binary data in hex and shows images with SVGs rendered up to 1024 pixels
    on the long edge. It reuses up to four previews after checking the file
    contents, with a 16 MiB budget for input bytes and decoded pixels.
  - **Quick Look** opens the selected file with Space or Enter. Space or Esc
    closes the viewer.
    Images open with the effects panel alongside the picture. Keys 1–8 toggle
    tint, glow, invert, fade, grain, scanlines, vignette and letterbox.
    Adjust the strength and the RGB sliders for tint, glow and fade. Choose
    **Original** to compare without losing the edits. Use 0 to clear all effects
    and Tab to hide or show the panel. Effects only change the preview.
    Switch to ASCII or Hex to inspect the same image.
    PNG, JPEG and SVG previews accept files up to 8 MiB. PNG and JPEG frames
    have a 16,777,216-pixel limit. Text previews show up to 16 KiB or 512 lines.
    FreeType renders scalable TTF and OTF specimens up to 8 MiB. Choose Hex
    to inspect the header. Unsupported fonts open as binary files.
    Audio shows a waveform for the first 15 seconds or 1,440,000 frames,
    whichever is shorter. Play starts a quiet preview. Stop, close the
    viewer or select another item to end it. Mono and stereo WAV, FLAC,
    Ogg, Opus, MP3, AIFF and AU support depends on libsndfile.
    In the pane or Quick Look, drag a GLB, glTF, OBJ or STL preview to
    rotate it. **Left** and **Right** turn the model, **−** and **+** zoom,
    and **Fit** restores the starting view. The preview shades up to 100,000
    static triangles without materials or animation. The input limit is 8 MiB
    for GLB, glTF and binary STL, or 2 MiB for OBJ and ASCII STL. glTF accepts
    embedded buffers and, on Linux, local buffers in the same folder.
    The Contents tab lists up to 512 entries from classic ZIP and plain TAR
    archives up to 8 MiB. It shows names and uncompressed sizes without
    extracting files. Larger archives and unsupported formats such as ZIP64
    or TAR with extended headers fall back to Hex.
    Binary files open as 4 KiB pages with absolute offsets and printable ASCII.
    Choose **View as hex** for paged access to any regular file.
  - **Transfer** with F3 for split panes and Tab to change panes. On Linux
    x86-64 and AArch64, F5 copies files and folders and F6 moves them.
    Folder moves stay on one filesystem. Regular files can cross devices.
    Keep both, Skip or Cancel on conflicts. Replace is available only for
    regular files. Apply to all sets the policy for the rest of the batch.
    Drag selected items to a folder, the tree, a breadcrumb, a tab, Places
    or a pane. Hold over a folder or tab to open it. Release to copy, hold
    Shift to move or Alt to make symbolic links. Links never replace existing
    files. Escape cancels the drag. Folder copies and filesystems without
    unnamed temporary files use GNU cp in a private staging directory.
  - **Archives** use bsdtar on Linux. Ctrl+Shift+A creates a ZIP from the
    selection. Ctrl+Shift+E extracts one archive to a new sibling folder.
    Right-click an archive for the same actions. When Linux exposes helper
    I/O counters, the progress bar shows bytes written, including diagnostics.
    This count can differ from the final size. Cancel stops the helper and
    Manager removes its unpublished output before starting another operation.
  - **System** on Linux includes processes (F1), CPU and memory (F2), disks
    (F3), network (F4), sensors (F6), pressure (F7), disk usage (F9), system
    information and sockets (F10), and overview (F11). F5 refreshes and F8
    pauses sampling. Right-click a folder in Files and choose **Analyze disk
    usage** to open its breakdown directly. Monitor, Framebuffer and Windows
    contain the display diagnostics.
  - **Launch** with `ny etc/labs/manager.ny -- view FILE` for Quick Look,
    `-- system` for system monitoring or `-- postfx` for the effects test scene.
    Set `NY_POSTFX_MASK` to choose initial effects by bit in shortcut order.
    `ny etc/labs/manager.ny -- img --help` lists terminal image modes.
    `ny etc/labs/manager.ny -- hexdump -s 256 -n 64 -w 16 FILE` prints four
    hex rows starting at byte 256. Both terminal commands run without a display.
- `term.ny` demonstrates terminal rendering.

Run a project only on a host with its required display, graphics backend, and
assets. For browser builds, use [Browser and WebAssembly](browser.md).

## Frame responsibilities

| Stage | Work |
| --- | --- |
| Initialize | Create the window and graphics context; check the returned result. |
| Poll | Process close requests and input once per frame. |
| Update | Change application state from input and elapsed time. |
| Draw | Begin a frame, draw the current state, and present it. |
| Release | Destroy loaded textures, fonts, meshes, and the window/context. |

Keep resources outside the per-frame loop when they do not change. Release
owned resources when the application exits.

## Coordinates and input

Choose one coordinate model for the whole frame. Pixel coordinates track the
live framebuffer; an aspect-fit design space preserves a chosen logical size
when the window changes. Query the renderer docs for the exact setup and
resize behavior.

Poll input from the same live window that owns the event queue. For held state,
use the documented down-state API; use edge-triggered state for one-shot actions
such as confirming a menu choice.

## Check a target capability

The renderer exposes capability information for portable and backend-specific
features. Check it before requesting a Vulkan-only, compute, or other
backend-specific operation. Do not silently substitute a different rendering
path when a requested capability is absent.

Find current signatures in the checked-out standard library:

```bash
ny doc get core.os.ui.window
ny doc get core.os.ui.render
ny doc search --symbols draw_rect
ny doc search --symbols key_pressed
```

Use `./make web-test` for the browser runner. For route-specific support, see
[Implementation status](status.md) and [execution routes](status.md#execution-routes).

## Verification

A successful compile or window creation does not prove drawing. Verify a real
frame, input response, resize, and clean exit on the selected backend before
profiling it. Browser execution has a separate [host contract](browser.md).

### Select a backend and host

The `input.ny` project reads `NY_UI_RENDER_BACKEND` through
`render.apply_backend_env()`:

```bash
NY_UI_RENDER_BACKEND=gl build/release/ny-full --no-progress etc/labs/input.ny
NY_UI_RENDER_BACKEND=vk build/release/ny-full --no-progress etc/labs/input.ny
```

These commands open interactive windows and require a usable display plus the
selected backend. Run them only when desktop interaction is intended.

`NY_UI_RENDER_BACKEND=tty` (also `terminal`, `ansi`, or `tui`, or the same names
in `NY_UI_BACKEND`) draws on the CPU renderer and presents every frame to the
controlling terminal as true-color cells sized to the terminal. The automatic
backend makes the same choice when neither `WAYLAND_DISPLAY` nor `DISPLAY` is
set and both stdin and stdout are terminals; `NY_UI_TTY=0` turns that off and
`NY_UI_TTY=1` forces it. The terminal runs on the alternate screen in raw mode
and is restored on `close_window`. Typed keys arrive as window key events:
arrows, Home, End, Enter, Tab, Backspace, Escape, and printable keys, pressed
for one frame. Ctrl+C closes the window. There is no mouse input.
For automated Linux checks, use an isolated X11 display, not the user's desktop.
Xvfb with `GALLIUM_DRIVER=softpipe` can exercise OpenGL software rendering; it
is not a GPU frame-rate measurement. Xvfb may lack the DRI3 presentation surface
needed for Vulkan. A no-surface or simulated mode cannot prove swapchain
presentation.

Bound automated runs and stop their process groups on failure. A timeout or
forced termination is not a clean application exit. Create test inputs and
state explicitly rather than depending on a saved desktop session.

### Observable checks

| Check | Required observation |
| --- | --- |
| Startup | The intended window becomes viewable; an unmapped window is a startup failure, not yet a blank-frame diagnosis. |
| Drawing | Expected text, primitives, and colors appear, not only the clear color or a few unrepresentative pixels. |
| Input | The event reaches the application's event pump and produces the intended visible state change. |
| Held input | Capture while the key/button is held; a screenshot after release cannot establish held-state behavior. |
| Resize | Drawable dimensions change and layout/content remain valid on a later completed frame. |
| Close | The application handles its close request, releases resources, and exits successfully without forced cleanup. |

Capture screenshots and matching logs at known frame points. A synthetic input
tool's keymap reports X-server state, not delivery to the application. A key
such as `w` is not an input oracle unless the application assigns it a visible
action. An image taken before first draw or after a probe's draw lifetime
cannot establish a rendering regression.

Slow first frames can include font discovery, shader setup, atlas uploads, and
software rasterization. Choose startup/settle limits from measured frame cost;
do not turn a timeout into a pass by waiting indefinitely.

### Wayland compositor support

Measured on 2026-11-17 against a private headless sway 1.12 (wlroots), with
`etc/labs/tests/code/probes/ui/wayland-compositor-input.nshape`. Every cell is the
whole probe: a virtual-pointer click on a button, virtual-keyboard typing into a
field, an input-method composition (preedit, commit, cancel, and a
delete-surrounding edit of a CJK commit), and the clipboard both ways.

| Output scale (logical size) | Vulkan | OpenGL (EGL) |
| --- | --- | --- |
| 1 (1280x720) | supported | supported |
| 1.25 fractional (1000x640, 800x560) | supported | supported |
| 1.5 fractional (1000x600) | supported | supported |
| 2 (800x500) | supported | supported |

Both the JIT route (`--native-only`) and compiled executables (`--native
--run`) pass, and grim captures of the widgets demo from both routes and both
backends at scales 1, 1.25, and 1.5 show the same frame (text, widgets,
popups). Compiled executables also detect gamepads (`core.os.ui.window`
joystick probing) like the JIT route. Fractional scales present through `wp_viewport` with a buffer of
window size times scale; pointer positions arrive in surface units and the
toolkit maps them to framebuffer pixels. Headless Weston has no seat or input
method: there the probe reports a skip, and
`wayland-seat-input.nshape` covers pointer and keyboard by calling the
backend's own listeners. Software OpenGL (Mesa llvmpipe) also runs on the JIT
route: the compiler loads a copy of its LLVM whose GNU-unique symbols are
rebound as weak (`build/<dir>/llvm-local`, made by `ny-elf-unique`), so the
LLVM that Mesa loads no longer shares them.

Input methods go through `zwp_text_input_v3`. A text field enables it while
focused; other code can do the same:

```ny
window.text_input_start(win, [caret_x, caret_y, 2, line_h])   ;; surface units
;; EVENT_TEXT_PREEDIT {text, cursor}: composition to show at the caret
;; EVENT_KEY_CHAR: committed characters, like typed ones
;; EVENT_TEXT_DELETE_SURROUNDING {before, after}: bytes to remove first
window.text_input_stop(win)
```

`window.set_clipboard`/`get_clipboard` use `wl_data_device`; the selection is
served from the application's event loop, so a client reading it must not be
waited on synchronously from the same loop.

To reproduce, start a private compositor (never the desktop session's) and run
the probes serially (the runner already serializes `probes/ui/wayland-*`):

```bash
printf 'output HEADLESS-1 resolution 1500x900 scale 1.5\ndefault_border none\n' > /tmp/sway.cfg
WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 sway -c /tmp/sway.cfg &
# WAYLAND_DISPLAY = the new wayland-N socket in $XDG_RUNTIME_DIR
ny-test --bin build/release/ny etc/labs/tests/code/probes/ui/wayland-compositor-input.nshape
```

`NY_WAYLAND_SEAT_DRIVER` names the seat driver: a dependency-free Wayland
client that binds `zwp_virtual_keyboard_v1`, `zwlr_virtual_pointer_v1`, and
`zwp_input_method_v2`, and replays a step script. Without it the probe skips.
The repository driver is [`etc/labs/ytool.ny`](../../../etc/labs/ytool.ny),
which merges the Wayland seat driver with the X11 automation command set in one
file and picks a backend at runtime. When the driver name ends in `.ny` the
probe runs it with the test compiler named by `NYTRIX_TEST_NY_FULL_BIN` (or
`ny` on `PATH`); other names are executed directly. The former Python helper
has been retired. `ytool probe` reports both backends, `ytool env` shows the
session, `ytool selftest` checks the wire encoding without a compositor,
`ytool run SCRIPT` replays a step script, and
`ytool x11 drop FILE WINDOW [X Y]` drives an XDND file drop. Pointer and keyboard commands
(`type`, `key`, `move`, `click`) use the X11 backend when a display is
reachable and otherwise replay through the virtual seat; prefix a command with
`x11` or `wayland` to force a backend.

### Backend parity

Use the same source, assets, input sequence, window dimensions, and observed
state for OpenGL and Vulkan. Compare primitives, batches, glyph runs, colors,
resize, and startup/cleanup. Exact pixels can differ with antialiasing,
rasterization, and driver coverage.

Reduce discrepancies to one drawing API; retain the backend, image, log, frame
count, and exit status. Shared contracts live in
[`core/os/ui/render/mod.ny`](../../../core/os/ui/render/mod.ny); backend implementations
live under [`gl/`](../../../core/os/ui/render/gl/) and
[`vk/`](../../../core/os/ui/render/vk/).

### Stalls and performance

A debugger stack locates a stall; repeated frame times or a profiler establish
cost. Attach CPU profiling to the actual runtime process, not a compiler wrapper
that may have spawned it:

```bash
perf record --call-graph dwarf -p <runtime-pid> \
  -o build/ui-runtime.data -- sleep 10
perf report --stdio --input build/ui-runtime.data
```

Keep renderer/device, driver, window size, vsync, optimization, binary, cache
state, input sequence, and frame interval fixed. Separate compilation, startup,
first-frame setup, vsync waits, and steady-state work; report sample count and
spread. Software OpenGL and hardware Vulkan timings are not a before/after
comparison.

`NY_UI_FPS_LOG=1` enables frame-rate logging where supported. Other trace
variables belong to the demo or backend; use the narrowest relevant control.
Diagnostic output perturbs timing, so repeat the quiet comparison after
attribution. See [Performance](performance.md) for address validation, counters,
and interpretation limits.

### Headless Wayland checks

Headless rendering checks should use a private compositor, a unique socket, and
an owner-only runtime directory. Keep renderer selection explicit and confirm
the log reports the backend you intended. A compositor that lacks Vulkan
surface support can route the application to a mock renderer; a requested GL
backend falling back to Vulkan is not a GL measurement. Do not silently change
the renderer to make a failed setup appear successful.

For a Vulkan rendering check, set `NYTRIX_GPU_BACKEND=vulkan` and confirm the
log says `[gfx] Using Native Vulkan Backend`; this catches compositor fallbacks
to the mock renderer. `NYTRIX_PONG_FRAME_TIMES=1` and
`NYTRIX_PONG_MAX_FRAMES=N` make the pong demo emit a fixed number of frame
samples.

For a real virtual-seat input probe, set `NY_WAYLAND_SEAT_DRIVER` to the
repository driver and run the dedicated fixture:

```bash
NY_WAYLAND_SEAT_DRIVER=$PWD/etc/labs/ytool.ny \
  ny-test --bin build/release/ny \
  etc/labs/tests/code/probes/ui/wayland-compositor-input.nshape
```

The test skips without a seat driver. Headless Weston can test rendering and
protocol behavior but has no seat or input method by itself. Keep its runtime
directory private, use a unique socket, and stop the compositor after the
probe. Never capture or reuse the user's desktop session for these checks.

## Native code editor

Run `./make ny etc/labs/editor.ny -- core/alloc.ny` from the repository root.
Right-click the code, a project entry, an outline symbol or a terminal to see
commands for that area. **Shift+F10** and the **Menu** key open the code menu.

Use **Up** and **Down** to move one command, **Page Up** and **Page Down** to
move one visible page, or **Home** and **End** to jump to either end. **Enter**
runs the highlighted command and **Esc** dismisses the menu. In a short window,
the wheel scrolls the open menu while the code and terminal stay in place.

For a rendering check, open a Nytrix file and a C file. Look for the two
different file symbols, the underline on the active tab and the solid background
behind menu commands. Set `NY_EDITOR_PERF_MONITOR=1` to see frame pacing and CPU
timings, or `NY_EDITOR_PERF_LOG=1` for a summary on exit.

## Audio workstation

Open [DAW](../../labs/daw.ny) with the built-in two-bar song or pass a saved project. The render commands work without opening a window or an audio device.

```sh
build/release/ny-full --run=jit etc/labs/daw.ny
build/release/ny-full --run=jit etc/labs/daw.ny -- Song.nydaw
build/release/ny-full --run=jit etc/labs/daw.ny -- --render demo.wav
build/release/ny-full --run=jit etc/labs/daw.ny -- --stems mix.flac Song.nydaw
```

**Space** starts or pauses playback. **Esc** stops and rewinds. Play the selected instrument with **A W S E D F T G Y H U J K** and change octaves with **Z** and **X**. Choose a bar, then click a step to set or clear its note. The piano roll edits the same cells. Bars can share patterns while keeping their own tempo and meter. The project holds six tracks, four patterns, up to eight bars and four simultaneous voices per track.

Use **Ctrl+O** to browse projects and samples. **Ctrl+L** edits the path, **Ctrl+F** focuses the filter, and **Alt+Left** returns to the previous folder. Drop a sample on a track or use Load selected. The project references local sample files by absolute path. **Ctrl+S** saves, **Ctrl+Z** undoes and **Ctrl+Y** redoes. Save changes before switching songs. The default name is `Untitled.nydaw`. The app refuses to overwrite an unopened project.

The instrument panel moves to **Sound** on narrow screens. Use **Routing** to choose a group, invert polarity or change the delay send to pre-fader. **Delay return** sets the shared ping-pong time from 1 to 1000 ms and feedback up to 96%. In **Insert rack**, choose a track, group, delay return or master. Add up to four serial processors, adjust the wet mix and use Earlier to change order. Try **FDN reverb** with a low wet mix, then raise damping to soften high frequencies in the tail. **Transient shaper** cuts attacks below 0.5 and boosts them above 0.5. **MIDI** scans available ports on request. Choose a parameter, enable Learn CC and move the controller. Clock follow uses 24 pulses per beat and leaves the saved tempo map intact.

Use **Tracker** to set velocity, gate length or transposition on a step. In **Arrange**, name a bar with **Marker**, assign a pattern and set its tempo and meter. **Launch** queues a pattern change for one track at the next bar. Select **Song** to return that track to the arrangement. Arm a track before playback to capture notes from the keyboard or MIDI input.

For sample instruments, assign up to five zones with distinct root notes. The closest root plays. **Stretch** ranges from 0.25× to 4×. Put related sounds such as open and closed hi-hats in the same **Choke group** to fade the previous voice over 3 ms.

In the mixer, use **Sidechain** to choose a separate detector input for a compressor. At 48 kHz the master monitor shows momentary loudness over 400 ms. MIDI device discovery and operating-system dispatch run on the UI thread. Saved port names reconnect only when the match is unique.

**Ctrl+E** renders using the Export settings. Choose 44.1, 48 or 96 kHz, a tail up to 10 seconds, optional peak normalization and TPDF dither. WAV uses the native writer. FLAC and Ogg Vorbis need libsndfile. Separate stems render each track in isolation through its own send and the shared mix processing. Nonlinear master effects and per-file normalization can change the sum of those stems.

## Museum and test models

Drop a local GLB or glTF onto Studio to open it. Studio uses the first supported
model in a selection. Drop a folder to browse it in Files. Ctrl+O opens the same
panel. Use Alt+Left to return to the previous folder.

**Alt+1** through **Alt+7** focus Scene, View, Render, Cam, Phys, Pose and Mesh in the Studio inspector. A narrow inspector shows a section picker in place of the tab row. Close any popup or the terminal before using these shortcuts.

[`etc/assets/models/test/Museum.glb`](../../../etc/assets/models/test/Museum.glb) contains the sculpture park, material galleries, and Motion Lab in one file. Use scene 23 for the isolated Motion Lab with seven authored cameras. The camera, traversal, rig, and collision integration probes require this local park file. The smaller `.glb` files under [`etc/assets/models/test/`](../../../etc/assets/models/test/) are standalone test cases with their own cameras, and [`Triangle.gltf`](../../../etc/assets/models/test/Triangle.gltf) is the minimal engine replay fixture.

Run the viewer from the repository root with `--run=jit`:

```bash
build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --studio --museum --camera "Museum / East concourse"
build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --studio --museum-motion --camera 2 --pose --blender
build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --studio load etc/assets/models/test/Chess.glb --camera 1
```

For headless GPU FPS profiling (Vulkan offscreen hardware rendering without a display server):

```bash
env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET \
  NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_HEADLESS_GUI=1 NY_UI_OFFSCREEN_CAPTURE=1 \
  NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_RENDER_FALLBACK=0 NY_UI_FULLSCREEN=0 \
  NY_UI_WIDTH=1600 NY_UI_HEIGHT=900 NY_UI_WINDOW_W=1600 NY_UI_WINDOW_H=900 \
  NY_UI_FPS_LOG=1 NY_UI_STATS=1 \
  build/release/ny-full --run=jit --no-progress etc/labs/engine.ny -- -vk --museum --ms-profile --timeout 4
```

Open the editor with **F1** and the performance HUD with **F3**. Press **F10** to open the Studio menu bar. Left and Right switch headings, Up and Down select enabled commands, Enter accepts and Escape closes the current menu. The standalone text editor uses **Shift+F10** for the context menu. To edit an XYZ component, double-click or press Enter, type a number and press Enter again. Invalid and out-of-range values keep the previous transform and stay selected for correction.

On Vulkan, use **Render → Ambient occlusion** or **Render → Indirect light** to inspect contact and diffuse bounce separately. The matching command line options are `--shading ao` and `--shading gi`. In **View → Lighting and shading**, adjust the sampling radius and bounce independently of reflections. These effects use the visible perspective depth buffer. Surfaces outside the viewport cannot contribute.

The Camera tab lists 71 views in the park. Choose **Museum / Campus** for a plan view, **Museum / From the lab** for the directory, or **Museum / Silhouette** for geometry resolution. Scene 23 isolates the Motion Lab. The white Motion mannequin with an orange visor is the only humanoid in the file.

| Saved camera | What to check |
| --- | --- |
| Cam_02_Humanoid_Full | Switch between the reach and step clips. Check shoulder rotation and foot contact. |
| Museum / Silhouette | Compare 12, 24 and 48 line pairs. The center of each target shows where thin geometry breaks up. |
| Normal matrix | Each column compares a nonuniform node scale with the equivalent baked mesh. Check highlight direction. |
| Orrery | Play the nested transforms clip. The moon should orbit the moving planet. |
| Cascade | Play the dynamics clip. Ten tiles tip on fixed edges in sequence. |
| Cam_06_Physics_Bay | Test the stack, hollow vessel and rings with live physics. |

In the Pose tab, click a joint and drag its ring. **R** starts rotation and **X**, **Y**, **Z** set the local axis. **Esc** cancels. **Shift+Tab** toggles snapping. The optional `--blender` controls enable **G**, **R**, **S** on the selected scene, middle drag for orbit, and Shift+middle drag for pan.

### Test model provenance

These are local engine fixtures. The catalog combines original work with third-party models, including material and texture variants. Museum preparation includes mesh cleanup, texture packing, transforms, and camera bookmarks. Review the upstream terms before redistributing either the combined scene or the individual studies. In particular, the [Damaged Helmet source metadata](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DamagedHelmet/metadata.json) lists a noncommercial contribution, and the Cow source table gives no clear license.

| File | Source and credits |
| --- | --- |
| [Abalone](../../../etc/assets/models/test/Abalone.glb) | Abby Crawford · CC-BY-4.0, Eric Chadwick · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/IridescenceAbalone/LICENSE.md) |
| [Armadillo](../../../etc/assets/models/test/Armadillo.glb) | [Stanford Computer Graphics Laboratory](https://graphics.stanford.edu/data/3Dscanrep/) |
| [Avocado](../../../etc/assets/models/test/Avocado.glb) | Microsoft (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Avocado/LICENSE.md) |
| [Bunny](../../../etc/assets/models/test/Bunny.glb) | [Stanford Computer Graphics Laboratory](https://graphics.stanford.edu/data/3Dscanrep/) |
| [CarbonFibre](../../../etc/assets/models/test/CarbonFibre.glb) | Eric Chadwick (Wayfair) · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/CarbonFibre/LICENSE.md) |
| [Chair](../../../etc/assets/models/test/Chair.glb) | Eric Chadwick (Wayfair, LLC) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/SheenChair/LICENSE.md) |
| [Chess](../../../etc/assets/models/test/Chess.glb) | MaterialX Project (ASWF) · CC-BY-4.0, Ed Mackey · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/ABeautifulGame/LICENSE.md) |
| [Cow](../../../etc/assets/models/test/Cow.glb) | [Viewpoint Animation Engineering / Sun Microsystems, via Alec Jacobson](https://github.com/alecjacobson/common-3d-test-models) |
| [Dragon](../../../etc/assets/models/test/Dragon.glb) | Stanford University Computer Graphics Laboratory · LicenseRef-Stanford-Graphics, Morgan McGuire's Computer Graphics Archive (Morgan McGuire) · LicenseRef-Stanford-Graphics, Adobe (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DragonAttenuation/LICENSE.md) |
| [Duck](../../../etc/assets/models/test/Duck.glb) | Sony · SCEA · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Duck/LICENSE.md) |
| [Helmet](../../../etc/assets/models/test/Helmet.glb) | ctxwing · CC-BY-4.0, theblueturtle_ · CC-BY-NC-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DamagedHelmet/LICENSE.md) |
| [Lamp](../../../etc/assets/models/test/Lamp.glb) | Eric Chadwick (Wayfair) · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/StainedGlassLamp/LICENSE.md) |
| [Lantern](../../../etc/assets/models/test/Lantern.glb) | sbtron (Microsoft) · CC0-1.0, Frank Galligan · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Lantern/LICENSE.md) |
| [Mannequin](../../../etc/assets/models/test/Mannequin.glb) | Prism museum project |
| [Milky](../../../etc/assets/models/test/Milky.glb) | [Keenan Crane](https://www.cs.cmu.edu/~kmcrane/Projects/ModelRepository/), CC0 |
| [Sofa](../../../etc/assets/models/test/Sofa.glb) | Eric Chadwick (Wayfair, LLC) · CC-BY-4.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/GlamVelvetSofa/LICENSE.md) |
| [Suzanne](../../../etc/assets/models/test/Suzanne.glb) | Blender Suzanne mesh |
| [Teapot](../../../etc/assets/models/test/Teapot.glb) | [Martin Newell, University of Utah, 1975](https://graphics.cs.utah.edu/teapot/) |
| [Watch](../../../etc/assets/models/test/Watch.glb) | Eric Chadwick (Darmstadt Graphics Group GmbH) · CC-BY-4.0, Non-copyrightable logo (Khronos Group) · LicenseRef-LegalMark-Khronos, Copyrightable logo (Darmstadt Graphics Group GmbH) · LicenseRef-LegalMark-DGG · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/ChronographWatch/LICENSE.md) |

Next:

- [Browser](browser.md) — use the browser rendering route.
- [Networking](networking.md) — inspect network and host APIs.
- [Performance](performance.md) — measure frame cost.
