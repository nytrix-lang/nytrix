<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":430,"summary":"Build a windowed program and check rendering or input support on its target."} -->
# UI

Use `core.os.render.window` for window and input state and
`core.os.render` for drawing. Native and browser targets have different host
capabilities; a matching function name is not proof of matching behavior.

Prerequisites: a supported display or browser host for the UI path being used.

## Start from a working project

The repository has focused programs under [`etc/labs/`](../../../etc/labs/):

- Use **Scene** beside the editor tabs or press **Ctrl+Shift+G** to open the
  active `.glb` or `.gltf` model. From a source tab, the same control resumes
  the viewport. In Files or Quick Look the shortcut opens the selected model.
  Press it again, click **Editor**, or use Ctrl+Shift+M to return.
  In the Scene asset browser, **Open tab** opens or selects the file in the
  editor. **Show in Files** reveals it in the sidebar without opening a tab.
  Start in Scene with a source tab ready for the return trip using
  `./make ny etc/labs/editor.ny -- --engine etc/labs/editor.ny etc/assets/models/Suzanne.glb`.
  Scripted commands and capture flags still use the engine startup path.
  Set `NY_VK_QUEUE_TIMESTAMPS=1` before launch to include the last completed
  graphics interval in F3 on Vulkan devices with timestamp support.
- In Vulkan fragment previews, use `mainImage` and declare up to two float
  controls on their own lines, for example `uniform float gain;`. They share
  the two 0–1 sliders with `iControls.xy` in declaration order. The preview
  compiles edits in the background and keeps the last successful image and
  slider names during compile errors. Click an error with a line number to
  move the editor cursor to that line.
- Use **Input settings** from Alt+X (or Ctrl+Shift+P) to open the dedicated
  keyboard, pointer and gamepad monitor. It is not a sidebar tab.
  Tab switches device view; Esc, Ctrl+Shift+M or **Editor** returns to the
  same buffer. `editor.ny --input` opens the tool directly.
- Markdown and compatible fragment shaders open in live split view. Use the
  source, split, or preview icons in the tab bar to choose a view for the
  current buffer. `--source` and `--preview` select the initial view.
  Click Markdown preview text to edit its source line in place; click a
  checkbox to toggle it and Ctrl+Z to undo. Ctrl+Shift+V toggles source and
  split view. Fenced code uses the editor highlighter (`ny` or `nytrix` for
  Nytrix examples). Local Markdown images resolve relative to the document;
  remote images retain their alternate text without network requests. The
  preview recognizes nested emphasis, indented lists, wiki-link labels and
  local wiki-image embeds. Paste browser content to convert supported HTML
  into editable Markdown.
- In the Quick Look audio preview, use **In**, **Out** and **Gain** to choose a clip.
  On Linux x86-64 and AArch64, **Export WAV** writes the selected clip with
  the same gain and edge fades as playback. It saves a new file beside
  the source and adds a number if the name is already in use.
- Use `ny etc/labs/editor.ny -- --audio [FILE|DIRECTORY]` to open the Editor's
  sound player and asset browser. Navigate folders or filter filenames,
  select a local sound, and use **Play**, **Stop**, **Rewind**, **Position (s)**
  and **Volume**. The browser lists WAV, FLAC, MPEG audio, Ogg, Opus,
  AIFF/AIFC and AU/SND filenames; playback requires a decodable mono or stereo
  file at 8–192 kHz and an available default audio output. The waveform shows
  at most the first 15 seconds or 1,440,000 frames, whichever is shorter;
  playback and the position slider cover the full file. This player does not
  trim or export clips. Choose **Editor**, press Esc or Ctrl+Shift+M to return
  to the editor session; leaving the player stops playback. For song projects,
  instruments, mixing, plug-ins and offline rendering, launch the
  [standalone DAW](#audio-workstation).
- [`editor.ny`](../../../etc/labs/editor.ny) combines the code editor with a
  shared Files browser and Display and System tools.
  Open it with `ny etc/labs/editor.ny -- --files [DIRECTORY]` (or
  `ny etc/labs/editor.ny -- files`). The `NY_MANAGER_ROOT` environment variable
  also selects the initial folder.
  Use Ctrl+plus or Ctrl+minus to zoom all pages and Ctrl+0 to reset to the
  default logical zoom (85% unless overridden). Editor, Scene and the DAW
  share the zoom preference across launches. Display density is applied
  separately. Set `NY_UI_SCALE` to override the zoom for the current process
  without changing the saved preference; set `NY_UI_WIDTH` and `NY_UI_HEIGHT`
  for the initial window size.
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
  - **Open in editor** with Enter or double-click on a text file. Ctrl+Enter
    also opens supported images in an editor tab. The editor and buffer icons
    return to the current or another open buffer without losing unsaved edits.
  - **Quick Look** opens the selected file with Space, or Enter on a file
    that is not opened as editable text. Space or Esc closes the viewer.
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
    The Contents tab lists up to 512 entries from single-disk ZIP, including
    ZIP64, and TAR. For ZIP files over 8 MiB it reads only a bounded tail
    containing the central directory. TAR listing understands PAX path
    and size records and GNU long names. Neither route extracts members.
    Split ZIP, ZIP directories outside the 8 MiB tail budget, TAR archives
    over 8 MiB, and sparse TAR extensions fall back to Hex.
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
    the Files workspace removes its unpublished output before starting another operation.
  - **Storage** is part of Files. Click the disk icon or press F9 to
    analyze the current folder; right-click a folder to analyze that folder.
    Drive capacities, mounted filesystems and device activity share the same
    view. Select a result and choose Open in Files to return to its folder.
    Escape or F9 returns to the previous browser.
  - **Display** combines monitor layout, framebuffer statistics, pointer
    coordinates, renderer diagnostics and window controls.
  - **System** on Linux has four directly accessible sections: Processes
    (F1), Performance (F2), Network (F4) and Info (F10). Performance includes
    CPU, memory, graphics, sensors and pressure; Network includes connections.
    F5 refreshes and F8 pauses sampling. F3 and F9 open Storage in Files.
  - **Launch** with `ny etc/labs/editor.ny -- view FILE` for Quick Look,
    `-- display` for display diagnostics, `-- storage DIRECTORY` for disk
    analysis or `-- system` for system monitoring. Image effects are
    available inside the image preview.
    `ny etc/labs/editor.ny -- img --help` lists terminal image modes.
    `ny etc/labs/editor.ny -- hexdump -s 256 -n 64 -w 16 FILE` prints four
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
ny doc get core.os.render.window
ny doc get core.os.render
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

The `editor.ny --input` project reads `NY_UI_RENDER_BACKEND` through
`render.apply_backend_env()`:

```bash
NY_UI_RENDER_BACKEND=gl build/release/ny-full --no-progress etc/labs/editor.ny --input
NY_UI_RENDER_BACKEND=vk build/release/ny-full --no-progress etc/labs/editor.ny --input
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
popups). Compiled executables also detect gamepads (`core.os.render.window`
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
[`core/os/render/mod.ny`](../../../core/os/render/mod.ny); backend implementations
live under [`backend/gl/`](../../../core/os/render/backend/gl/) and
[`backend/vk/`](../../../core/os/render/backend/vk/).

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

For application-level frame diagnostics, set `NY_UI_FRAME_LOG=1` and
`NY_UI_FRAME_LOG_STATS=1` to emit frame intervals and renderer counters.
Also set `NY_UI_FRAME_LOG_INPUT=1` to emit `NYTRIX_UI_INPUTFRAME` samples:
the interval from the first observed input event for a window to its next
successful frame completion. Multiple events before one frame share one
sample; resize events do not start a sample. This diagnostic measures host
observation-to-frame time, not hardware input-to-photon latency or scanout.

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

Launch [`daw.ny`](../../../etc/labs/daw.ny) as its own application, with an
empty project or a saved `.nydaw` project. The Editor's Audio workspace is a
sound player and asset browser; the DAW owns song editing and rendering. The
render commands work without opening a window or an audio device.
Opening a `.nydaw` file in the Editor launches the DAW in a separate window.
The legacy Editor `--daw` option forwards its arguments to the separate
application. Set `NY_DAW_EXECUTABLE` if the Editor should launch a particular
compiled DAW executable instead of running the repository source.

```sh
build/release/ny-full --run=jit etc/labs/daw.ny
build/release/ny-full --run=jit etc/labs/daw.ny -- Song.nydaw
build/release/ny-full --run=jit etc/labs/daw.ny -- --render demo.wav
build/release/ny-full --run=jit etc/labs/daw.ny -- --stems mix.flac Song.nydaw
```

The DAW opens in Arrangement. Choose **Notes** for the piano roll or tracker
and **Instrument** to edit the selected instrument. Pass `--synth` to open
the Instrument workspace directly. Use `--legacy-synth --preset MyPatch.nysynth`
for the standalone preset instrument, or `--sound-test --no-play --output
build/tone.wav` for a WAV diagnostic without an audio device. Pass
`--no-startup-sound` to suppress the DAW's startup audio.

**Space** starts or pauses playback. **Esc** stops playback. Close the window to leave the DAW. Play the selected instrument with **A W S E D F T G Y H U J K** and change octaves with **Z** and **X**. Choose a bar, then click a step to set or clear its note. In the piano roll, click an empty cell to add a note, drag an existing note to move it, and right-click to remove it. Octave and time controls navigate the grid. Bars can share patterns while keeping their own tempo and meter. The project holds six tracks, four pattern banks and up to eight arrangement bars. Additive notes support polyphonic chords independently of the original step-note grid.

Open **Generate → Arpeggiate** to transform the selected clip. **Chord changes** spreads simultaneous notes in their original chord spans while retaining unrelated onsets. **Pitch pool** repeats the pitches from the visible clip range. Choose upward, downward, up/down, as-played or seeded random order, one to four octaves, a sixteenth-, eighth- or quarter-note rate, and a gate measured in whole grid steps. Preview the resulting notes, confirm the replacement and apply it as one undoable edit. This is a clip editor, not a live MIDI arpeggiator; editing a shared pattern also changes the bars that reference it.

In **Arrangement**, use **Ctrl+Left/Right** to select a bar and **Ctrl+Up/Down** to select a track. The wide transport shows a miniature score for the selected track. In Session it switches to track selection without launching clips. Click a pitch in the step editor to open Notes, or click a pad to toggle that pitch at the start of a step. **First row** changes which pitches are shown. **Velocity** applies to new notes. Shared banks show how many bars will change. Use **Actions → Make independent bar** before editing a variation. In the piano roll, the wide toolbar transposes a selection by one semitone or one octave.

Open **Instrument → Panel → Sound** on a pitched instrument (Sub through Bell). Choose a waveform for oscillator A or keep the original instrument. Add oscillator B, tune it up or down by up to 36 semitones, and use **Crossfade**, **Ring multiply** or **Clipped sum**. The four tuning buttons set the octave below, unison, fifth or octave above. Use **Mix LFO**, **Vibrato** or **Pulse motion** to open a modulation route. Selecting the same source and destination again opens its existing cable. Both pulse oscillators share the width control. The graph and panel edit the same instrument.

Try **Fifth horizon**, **Glass mallet**, **Folded reed** or **Slow orbit** in **Presets** to hear layering, ring modulation, folding or grains. The 20 factory voices use built-in sources. A saved preset can include sample references. Older projects open with oscillator B off.

Open **Instrument → Panel → FX** and choose Track, Per voice or Delay send. An empty strip offers four starter chains. Click a processor to append it to the current strip. The 39 processors include high-pass, band-pass and notch filters, tilt EQ, wavefolding, auto wah, rotary stereo and octave doubling. Each card exposes the wet mix, bypass, processing order and a link to routing. Half-time, beat repeat and rhythmic gate use the song clock and are available on mixer strips.

For a reproducible view, set `NY_DAW_TRACK=1` through `6` and start the demo with `NY_DAW_VIEW=arrange`, `session`, `piano`, `tracker`, `steps`, `instrument`, `envelope`, `motion`, `fx`, `mixer` or `generate`.

```sh
NY_DAW_VIEW=fx NY_DAW_TRACK=3 build/release/ny-full --run=jit etc/labs/daw.ny -- --demo --no-startup-sound
```

Use **Ctrl+O** to browse projects and samples. **Ctrl+L** edits the path, **Ctrl+F** focuses the filter, and **Alt+Left** returns to the previous folder. Drop a sample on a track or use Load selected. The project references local sample files by absolute path. **Ctrl+S** saves, **Ctrl+Z** undoes and **Ctrl+Y** redoes. Save changes before switching songs. The default name is `Untitled.nydaw`. The app refuses to overwrite an unopened project.

Use **Ctrl+I** to open or close the contextual inspector. It docks on wide screens and becomes a separate panel on compact screens. Use **Routing** to choose a group, invert polarity or change the delay send to pre-fader. **Delay return** sets the shared ping-pong time from 1 to 1000 ms and feedback up to 96%. In **Insert rack**, choose a track, group, delay return or master. Add up to four serial processors, adjust the wet mix and use Earlier to change order. Try **FDN reverb** with a low wet mix, then raise damping to soften high frequencies in the tail. **Transient shaper** cuts attacks below 0.5 and boosts them above 0.5. **MIDI** scans available ports on request. Choose a parameter, enable Learn CC and move the controller. Clock follow uses 24 pulses per beat and leaves the saved tempo map intact.

Use **Tracker** to set velocity, gate length or transposition on a step. In **Arrangement**, expand **Bar properties** to name a bar with **Marker**, assign a pattern and set its tempo and meter. **Launch** queues a pattern change for one track at the next bar. Select **Song** to return that track to the arrangement. Arm a track before playback to capture notes from the keyboard or MIDI input.

For sample instruments, assign up to five zones with distinct root notes. The closest root plays. Turn off **One shot** for gated playback, then select **Play once**, **Loop selection** or **Ping pong**. Loops use the selected zone and release when the key is lifted. Granular playback and time stretching support grains from 8 to 240 ms. With a linked granular source, set **Scan speed** to zero to hold the grain position or increase it to move through the sample. **Stretch** ranges from 0.25× to 4×. Put related sounds such as open and closed hi-hats in the same **Choke group** to fade the previous voice over 3 ms.

In the mixer, use **Sidechain** to choose a separate detector input for a compressor. Open **Master analysis** to view the spectrum and master monitor; at 48 kHz it shows momentary loudness over 400 ms. Spectrum analysis is not performed while the channel editing page is active. MIDI device discovery and operating-system dispatch run on the UI thread. Saved port names reconnect only when the match is unique.

**Ctrl+E** renders using the Export settings. Choose 44.1, 48 or 96 kHz, a tail up to 10 seconds, optional peak normalization and TPDF dither. WAV uses the native writer. FLAC and Ogg Vorbis need libsndfile. Separate stems render each track in isolation through its own send and the shared mix processing. Nonlinear master effects and per-file normalization can change the sum of those stems.

## Models and the native museum

Drop a local GLB or glTF onto Studio to open it. Studio uses the first supported
model in a selection. Drop a folder to browse it in Files. Ctrl+O opens the same
panel. Use Alt+Left to return to the previous folder.

**Alt+1** through **Alt+7** focus Scene, View, Render, Cam, Phys, Pose and Mesh in the Studio inspector. A narrow inspector shows a section picker in place of the tab row. Close any popup or the terminal before using these shortcuts.

The bundled models live directly under [`etc/assets/models/`](../../../etc/assets/models/). The [`models/tests/`](../../../etc/assets/models/tests/) subdirectory is reserved for importer regression cases, including the minimal [`triangle.gltf`](../../../etc/assets/models/tests/triangle.gltf) engine replay fixture.

The [Nytrix museum module](../../../core/os/render/viewer/museum/) builds the island in memory. Open it with `--engine --museum`. The park runs without Blender or a saved Museum GLB. Use `museum tests` in the engine console for isolated import and stress previews. OpenGL with `--studio` supports directional shadows. Vulkan offers cascades, screen-space occlusion and indirect lighting.

Run the viewer from the repository root with `--run=jit`:

```bash
build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -vk --studio --museum --camera "Museum / East concourse"
build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -vk --studio --museum --camera 41 --pose
build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -vk --studio load etc/assets/models/Suzanne.glb
```

For headless GPU FPS profiling of the museum (Vulkan offscreen hardware rendering without a display server):

```bash
env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET \
  NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_HEADLESS_GUI=1 NY_UI_OFFSCREEN_CAPTURE=1 \
  NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_RENDER_FALLBACK=0 NY_UI_FULLSCREEN=0 \
  NY_UI_WIDTH=1600 NY_UI_HEIGHT=900 NY_UI_WINDOW_W=1600 NY_UI_WINDOW_H=900 \
  NY_UI_FPS_LOG=1 NY_UI_STATS=1 \
  build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -vk --museum --ms-profile --timeout 4
```

Open the editor with **F1** and the performance HUD with **F3**. Press **F10** to open the Studio menu bar. Left and Right switch headings, Up and Down select enabled commands, Enter accepts and Escape closes the current menu. The standalone text editor uses **Shift+F10** for the context menu. To edit an XYZ component, double-click or press Enter, type a number and press Enter again. Invalid and out-of-range values keep the previous transform and stay selected for correction.

On Vulkan, use **Render → Ambient occlusion** or **Render → Indirect light** to inspect contact and diffuse bounce separately. The matching command line options are `--shading ao` and `--shading gi`. In **View → Lighting and shading**, adjust the sampling radius and bounce independently of reflections. These effects use the visible perspective depth buffer. Surfaces outside the viewport cannot contribute.

The Camera tab lists 85 views. Select a clip to recall its camera. The island has 14 animation clips. For live contacts, start at camera 54 and run `physics step 120`.

| Saved camera | What to check |
| --- | --- |
| Motion Lab | Inspect the mannequin’s shoulder rotation and foot contact. |
| Museum / Silhouette | Inspect the vessel contour against the backdrop. |
| Orrery | Watch the moon follow the moving planet. |
| Cascade | Scrub the tiles as they tip around their hinges. |
| Hill climb and Ridge outlook | Walk up all three grades and descend along the same route. |
| 78–81 | Compare morph weights, primitives, nested skin instances and visibility. |
| 82–85 | Check shadow spacing, oblique exhibit lighting, the bronze sculpture and concrete joint scale. |

In the Pose tab, click a joint and drag its ring. **R** starts rotation and **X**, **Y**, **Z** set the local axis. **Esc** cancels. The same keymap is always active: **G/R/S** directly transform the selected scene root, **W/E/T** choose its gizmo, and **Shift+Tab** toggles snapping. Middle drag pans; Alt+left or Alt+middle drag orbits. Hold the right button to fly, and release to resume normal editing.

### Native Museum

Engine also generates its own Museum island natively, with no Prism file. These commands open Engine with it. Code mode, an explicit model and an intentionally empty viewport (`--empty`) keep their own startup paths.

```sh
build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -vk
build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -gl --museum --studio --camera 41
build/release/ny-full --run=jit --no-progress etc/labs/editor.ny -- --engine -vk --museum-chamber --physics "step 120"
```

The Engine terminal accepts `museum`, `museum motion`, `museum chamber` and `museum servo`. Only Motion appears in the park. Servo stays isolated for the legacy rig tests. The scene uses metres and Y up. Camera numbers are one-based.

| Views | What to inspect |
| --- | --- |
| 1–4 | Overview, promenade, east concourse and material wall |
| 5–12 | Avocado, Bunny, Cow, Dragon, Duck, Milky, Suzanne and Teapot |
| 13–30 | Six wings with two detail views each, from surface response to interpolation |
| 31–42 | Nested orbits, bronze arcs, rebound, ramps, arrival and Motion |
| 43–53 | Nonuniform transforms, UVs, thickness, lobes, radiance, tessellation, cascade, dynamics and park walk |
| 54–61 | Contact fixtures, stairs, colour chart, library, skylight, convex and concave shapes, hill and outlook |
| 62–69 | Relief normals, shell, carbon fibre, dense and sparse morphs, lamp, channel pairs, helmet and sampler wrapping |
| 70–74 | Orthographic transfer chart, thickness atlas, infinite perspective transmission archive, animated UV pointer and point emitters |
| 75–78 | Seven primitive modes, banded bronze Armadillo, Lantern and paired sampling controls |
| 79–82 | Twelve morph targets, two primitives, nested skin instances and animated visibility |

There are 14 clips. In the web viewer, selecting one recalls its camera. At 43, compare the nonuniformly scaled top row with the baked inverse-transpose normals below. At 44 the colour and normal maps use separate UV sets. The five columns at 67 isolate occlusion, roughness, metallic, specular and normal map inputs. At 73 the right panel animates UV offset, tint and roughness while a light and the emissive strip pulse; the left panel stays fixed.

The dynamics clip uses sampled trajectories for scrubbing. It covers both friction sliders, three rebounds, the convex and concave contacts, and ten delayed edge pivots. For live collisions, try `physics step 120` at 54 or `physics ragdoll` in the chamber. `physics bvh` and `physics colliders` show the world used for collision queries. The physics world is built on demand.

Use `museum tests` for the individual import and stress previews, for example `load museum:probe/morph-targets-12` and `load museum:stress/Hierarchy-depth-384`. The two text glTF cases for data and relative URIs run in the file suite. Required extension probes can deliberately exercise an unsupported decoder. The stress scenes are optional and allocate substantially more memory than a normal bookmark.

**Edit and build.** The sources live in [`core/os/render/viewer/museum/`](../../../core/os/render/viewer/museum/).

- `design.ny` builds the editable recipe. Change `spacing`, `aisle`, `pedestal_height` and `exhibit_size` through the options passed to `author.create`. Keep camera and node names stable because tests, animation and scene selection refer to them.
- `landscape.ny` builds the limestone contour rings. `prototype.ny` projects the six original Prism PNGs in metres and shares images between tints. Positive and negative UV coordinates both repeat. Collision positions stay in the original coordinate frame.
- `labs.ny`, `collection.ny`, `comparators.ny`, `kinetics.ny` and `studies.ny` author the gallery studies. `chamber.ny` shares the old physics fixtures between the workshop and the isolated chamber.
- `author.ny` assembles geometry and the eight source models. `session.ny` registers transient GLB bytes for the normal loader. [`etc/labs/demos/museum.ny`](../../../etc/labs/demos/museum.ny) sends the same data to stdout for tools that consume a binary stream.
- The port draws on Prism revision `b48a466d70df93e2d6de913664291681321597c9` and reinterprets the historical studies with native geometry. Camera order and animation clips differ from the archive.

**Regression checks.** One native runner, [`museum.ny`](../../../etc/labs/tests/bench/graphics/museum.ny), covers both the probe suite and the visual captures.

```sh
# Probes: compiles and runs the embedded Ny probes at O0 and O2 in throw-away profiles.
build/release/ny-full --run=jit --no-progress etc/labs/tests/bench/graphics/museum.ny -- suite --throughput --jobs 2
build/release/ny-full --run=jit --no-progress etc/labs/tests/bench/graphics/museum.ny -- suite --only museum-native museum-island museum-replay
```

Add `--engine` for the wider Engine set. Results and case logs go under `build/museum-tests`. The island probe steps an isolated ragdoll world, verifies the original world remains unchanged, checks contact pairs, traverses the island and climbs and descends the graded path.

With a compiled editor and an isolated X11 display, capture and check the views. Put the binary and output directory first. Split the captures with `--cameras` if needed.

```sh
build/release/ny-full --run=jit --no-progress etc/labs/tests/bench/graphics/museum.ny -- views build/editor build/views-vk --backend vk --extras --diagnostics
build/release/ny-full --run=jit --no-progress etc/labs/tests/bench/graphics/museum.ny -- views build/editor build/views-gl --backend gl --cameras 2 14 26 38 41 43 44 54 67 70 73 74 75 76 77 78 79 80 81 82 --extras --compare build/views-vk
```

Linux compatibility OpenGL loads `etc/assets/shaders/compat.vert.glsl` and `compat.frag.glsl` from the asset tree. It uses the fitted scene lights, normal and occlusion maps, material factors and an approximate sky response. The GI view isolates ambient lighting. Vulkan adds screen-space GI, shadows and more complete transmission. The visual run checks for repeated frames, missing detail geometry and the three colour pairs at 78, and writes `contact.png` for reviewing framing and shading differences.

### Bundled model provenance

The bundled model catalog combines original work with third-party assets. Review the upstream terms before redistributing the individual models. The Cow source table gives no clear license. Optional Prism assets have their own project provenance and are not included here.

| File | Source and credits |
| --- | --- |
| [Avocado](../../../etc/assets/models/Avocado.glb) | Microsoft (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Avocado/LICENSE.md) |
| [Bunny](../../../etc/assets/models/Bunny.glb) | [Stanford Computer Graphics Laboratory](https://graphics.stanford.edu/data/3Dscanrep/) |
| [Cow](../../../etc/assets/models/Cow.glb) | [Viewpoint Animation Engineering / Sun Microsystems, via Alec Jacobson](https://github.com/alecjacobson/common-3d-test-models) |
| [Dragon](../../../etc/assets/models/Dragon.glb) | Stanford University Computer Graphics Laboratory · LicenseRef-Stanford-Graphics, Morgan McGuire's Computer Graphics Archive (Morgan McGuire) · LicenseRef-Stanford-Graphics, Adobe (Public) · CC0-1.0 · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/DragonAttenuation/LICENSE.md) |
| [Duck](../../../etc/assets/models/Duck.glb) | Sony · SCEA · [Source terms](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/Models/Duck/LICENSE.md) |
| [Milky](../../../etc/assets/models/Milky.glb) | [Keenan Crane](https://www.cs.cmu.edu/~kmcrane/Projects/ModelRepository/), CC0 |
| [Suzanne](../../../etc/assets/models/Suzanne.glb) | Blender Suzanne mesh |
| [Teapot](../../../etc/assets/models/Teapot.glb) | [Martin Newell, University of Utah, 1975](https://graphics.cs.utah.edu/teapot/) |

Next:

- [Browser](browser.md) — use the browser rendering route.
- [Networking](networking.md) — inspect network and host APIs.
- [Performance](performance.md) — measure frame cost.

The editor shows a short, skippable boot animation using the viewer boot library. Set `NY_EDITOR_BOOT=0` to disable it. Its logo is shared with the documentation portal: the canonical image assets are [`logo.svg`](../../../etc/assets/images/logo.svg) and [`logo.png`](../../../etc/assets/images/logo.png) under `etc/assets/images/`. Input is available in the sidebar and command palette.
