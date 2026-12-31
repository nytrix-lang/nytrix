# Windows and macOS verification

Run the following on an actual target from the repository root, using an
already-built target-native Nytrix release compiler. These are opt-in tests;
they do not install dependencies, change the default output device, or load
arbitrary installed plug-ins. Use only the bundled, locally compiled fixtures.
The audio smoke test submits silence; it proves API progress, not an audible
signal, physical latency, or independent capture.

## Windows (64-bit PowerShell, existing MinGW toolchain)

Set `$ny` to the actual compiler executable and `$cc` to the target-native
C compiler. The example uses an x86-64 Windows compiler and fresh paths.

```powershell
$ny = '.\build\release\ny-full.exe'
$cc = 'gcc'
$p = 'src/code/test/lang/sound/native'
$d = "build/win-accept-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force "$d/Portable.vst3/Contents/x86_64-win" | Out-Null
& $cc -shared -O2 "$p/gain.c" -o "$d/Gain.clap"
if ($LASTEXITCODE) { throw 'CLAP fixture build failed' }
& $cc -shared -O2 "$p/platform_vst3.c" -o "$d/Portable.vst3/Contents/x86_64-win/Portable.vst3"
if ($LASTEXITCODE) { throw 'VST3 fixture build failed' }
& $ny --run=jit --no-progress -O0 "$p/platform_audio.ny"
if ($LASTEXITCODE) { throw 'Audio probe failed' }
& $ny --run=jit --no-progress -O0 "$p/platform_vst3.ny" -- "--file=$d/Portable.vst3"
if ($LASTEXITCODE) { throw 'VST3 probe failed' }
& $ny --run=jit --no-progress -O0 "$p/platform_clap.ny" -- "--file=$d/Gain.clap" "--state=$d/gain.bin"
if ($LASTEXITCODE) { throw 'CLAP probe failed' }
```

CLAP activation needs a compatible native libffi (`libffi-8.dll`,
`libffi-7.dll`, or `libffi.dll` on the DLL search path). If it is unavailable,
the expected result is descriptor success, `CLAP-OPEN-FAILED`, exit 1;
this is not a processing pass. Use only an already available trusted DLL;
do not download one solely to turn the test green. Windows ARM64 bundle
directory is `arm64-win` rather than `x86_64-win`; use a matching compiler.

For the independent Win32 drop payload test, extract the existing `.nshape`
body without editing the shape itself, then execute it:

```powershell
$shape = Get-Content -Raw 'etc/labs/tests/code/probes/ui/win32-ole-uri.nshape'
$body = [regex]::Match($shape, "(?ms)^  source ny <<'NY'\r?\n(.*?)^NY\r?$").Groups[1].Value
[IO.File]::WriteAllText((Join-Path (Get-Location) "$d/ole.ny"), $body)
& $ny --run=jit --no-progress -O0 "$d/ole.ny"
if ($LASTEXITCODE) { throw 'Win32 drop payload probe failed' }
```

Require `WIN32-OLE-URI-OK` and exit 0. This verifies `CF_HDROP` creation and
`DragQueryFileW`, not Explorer event delivery.

## macOS (Intel or Apple Silicon, existing Xcode/Clang)

Use the native compiler for the machine architecture. The Core Audio output
device must be available. The fixture bundles use `CFBundleExecutable` so the
test also exercises native bundle resolution and VST3 module lifecycle.

```sh
set -eu
ny=build/release/ny-full
p=src/code/test/lang/sound/native
d=$(mktemp -d "${TMPDIR:-/tmp}/mac-accept.XXXXXX")
for spec in Gain.clap Portable.vst3; do
  name=${spec%.*}
  mkdir -p "$d/$spec/Contents/MacOS"
  cat > "$d/$spec/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>org.nytrix.$name</string>
<key>CFBundlePackageType</key><string>BNDL</string>
</dict></plist>
EOF
done
cc -bundle -O2 "$p/gain.c" -o "$d/Gain.clap/Contents/MacOS/Gain"
cc -bundle -O2 "$p/platform_vst3.c" -o "$d/Portable.vst3/Contents/MacOS/Portable"
"$ny" --run=jit --no-progress -O0 "$p/platform_audio.ny"
"$ny" --run=jit --no-progress -O0 "$p/platform_vst3.ny" -- --file="$d/Portable.vst3"
"$ny" --run=jit --no-progress -O0 "$p/platform_clap.ny" -- --file="$d/Gain.clap" --state="$d/gain.bin"
```

On either OS require `PLATFORM-VST3-OK`, `PLATFORM-CLAP-OK` and exit 0
for each plug-in probe. Audio requires both S16 and F32 markers (`1`, `2`)
for every target backend: Windows `WINMM-OK`, `WASAPI-OK`; macOS
`COREAUDIO-OK`. Log the real target OS, architecture, audio interface,
compiler and libffi version. A missing dependency or target compiler failure
is a blocker, not a pass.

## Actual desktop and device acceptance (manual, not Wine)

1. Launch `ny etc/labs/editor.ny -- --files` in a scratch directory with
   `NY_MANAGER_ROOT` set to that directory. Drag copies of disposable files
   from Explorer/Finder into the Editor Files workspace, then from Files into
   Explorer/Finder.
   Include spaces, literal percent signs, UTF-8 filenames, and multiple
   selections. Check actual file bytes, count and destination; cancel one
   drag and confirm it made no changes. Repeat with `ny core/os/render/viewer/apps/daw/app.ny` for
   a supported audio file drop. For `ny etc/labs/editor.ny -- --audio`, select
   a supported mono or stereo file in the asset browser, test playback,
   seeking, volume and returning to the editor with playback stopped.
   Player file-drop support is not part of this acceptance check.
   Record event delivery and screenshots on each
   OS; do not infer it from the payload test.
2. Launch `ny core/os/render/viewer/apps/daw/app.ny -- --legacy-synth` with `NY_AUDIO_BACKEND=winmm` on Windows or
   `NY_AUDIO_BACKEND=coreaudio` on macOS. Play and release a note, change the
   patch, and verify physical output or an independent audio capture. The
   generic Windows mixer defaults to WinMM; WASAPI's apartment-owned stream
   is used by the DAW device worker. A forced WASAPI generic stream is
   synchronous, rather than sharing its COM pointers across threads.
3. In `ny core/os/render/viewer/apps/daw/app.ny`, explicitly trust the locally compiled fixtures,
   start playback, adjust gain, save the project, stop and reopen. Check
   output, state recall, error reporting, and release of device/plug-in
   resources. An actual native editor attachment and non-Linux supervised
   scanning/offline rendering need separate acceptance; the processing
   fixtures do not establish them.

## Linux-host cross-build evidence and boundaries

On the audit host, Wine 11.22 ran real PE32+ x86-64 executables: both audio
backends and sample formats, VST3 processing/parameter queue/lifecycle, CLAP
factory discovery, binary state I/O/no-overwrite, and CF_HDROP payload passed.
CLAP activation failed cleanly because no native Windows libffi was installed.
Linux native CLAP gain/state reload and VST3 processor fixtures passed. The
Windows audio/CLAP/VST3 probes were emitted with:

```sh
NYTRIX_STD_PREBUILT=0 NYTRIX_STD_BC_CACHE=0 NYTRIX_JIT_CACHE=0 \
  build/release/ny-full --native-backend=llvm \
  --target=x86_64-w64-windows-gnu --std=minimal -O0 -emit-only \
  -o probe.obj src/code/test/lang/sound/native/platform_audio.ny
```

The standard cross link had unrelated unconditional `-lcrypto -lz` imports
and missing guarded `#link` libraries; the audit saved the real cross-built
Windows runtime object and used a strict MinGW relink with `-lwinmm -lole32
-lshell32 -lkernel32 -lws2_32` (no unresolved-symbol stubs). The exact saved
link arguments, objects and logs are under `build/platform-worker2/`.
The installed target `libwinpthread-1.dll` was copied alongside the test
executables. Wine ran in a separate prefix, without downloads/installs.

Intel macOS cross-object generation is possible without an SDK:

```sh
build/release/ny-full --native-only --native-backend x86_64 \
  --host-triple x86_64-apple-darwin --nyr-verify -emit-only \
  -o audio-macos.o src/code/test/lang/sound/native/platform_audio.ny
llvm-nm -u audio-macos.o | grep AudioQueue
```

The audit obtained actual Intel Mach-O objects with AudioQueue, CoreFoundation
and Objective-C imports. No macOS SDK or runtime was available to link or run
them. ARM64 owned native object emission is not enabled; its assembly path
also fails on aggregate call arguments. LLVM cross macOS currently aborts on
the ELF-style `ny.std.text` section name. Full Windows audio facade cross
emission still encounters host-selected Linux PipeWire declarations. These
are compiler boundaries, not proof of failure on a native target. A native
Windows/macOS physical interface, actual desktop drag, and native macOS
runtime results remain unverified.
