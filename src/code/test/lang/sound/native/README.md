# Native DAW, NySynth and MIDI acceptance

## Linux software/native host

From the repository root, build the release compiler, then run:

```sh
build/release/ny src/code/test/lang/sound/native/linux.ny
build/release/ny-test --cold --jobs 2 etc/labs/tests/code/probes/sound/*.nshape
```

Dependencies: a running PulseAudio or PipeWire-Pulse server, native PipeWire,
`pactl`, `parec`, C compiler, libffi, X11/XTest development libraries,
`xvfb-run`. This script deliberately creates a temporary null sink; it does not
select or change the desktop default or play into speakers. It tests a real
audio server, not a mock backend. Artifacts and logs are kept in a fresh
`build/native.*` directory. The native fixtures are independent C-ABI test
plug-ins, not commercial plug-ins or SDK certification.

The CLAP fixture exercises live loading, parameter ID/range rejection, gain,
post-plugin PCM, state save immediately after parameter submission, binary
state reload, explicit project trust, project reopen, unmute, and transport
stop. VST3 tests gain and a real X11 IPlugView control clicked using XTest;
the host IRunLoop dispatches the event, the component handler queues the
parameter, and the processor output becomes silent. It also checks live
controller values, unknown ID/range rejection, host-to-controller edits, and
component and controller binary state recall after project reopen. VST3 state
uses the host-owned, class-ID-bound .nyvst3state format (not interchangeable
with Steinberg .vstpreset); each opaque payload is bounded to 16 MiB. The test
checks IBStream seek/tell, malformed/truncated/foreign-class rejection and
no-overwrite behavior. Native editor embedding in this test is Linux/X11 only.
The runner also launches the actual standalone DAW with explicit
`--plugin ... --state ...` trust, reopens the saved project, uses XTest
Space/Escape transport, captures its real audio-server PCM and closes the
window normally. The monitor must report active audio followed by silence.

NySynth tests all 13 effect parameters, master, FX enable, octave and stock
preset identity; a sustained source reaches a separately recording sink
monitor and release returns to silence. Use `ny core/os/render/viewer/apps/daw/app.ny --
--legacy-synth --preset=MyPatch.nysynth` to open an existing preset, or
`NY_SYNTH_PRESET=MyPatch.nysynth ny core/os/render/viewer/apps/daw/app.ny -- --legacy-synth` to select the Save/Load
file. The default is `NySynth.nysynth`. Save/Load in the effects panel operates
on that file; Save refuses to overwrite an unrelated/invalid preset. Custom
patch files are versioned JSON, not third-party plug-in state. The preset
regression tests malformed input and safe replacement. The native runner also
opens the actual legacy NySynth instrument through the DAW launcher under isolated Xvfb with software OpenGL,
changes its stock patch using the keyboard, clicks Save/Load, verifies the
saved preset values, plays a note and closes the window normally.

The same launcher exposes the DAW's Instrument workspace (`--synth`), plug-in
discovery (`--scan-plugins` and `--describe-plugin`), and the WAV diagnostic
(`--sound-test`). For an offline diagnostic without audio-device playback, use
`ny core/os/render/viewer/apps/daw/app.ny -- --sound-test --no-play --output build/tone.wav`.

## Physical MIDI acceptance (not covered by the software loopback)

**Prerequisites:** a real MIDI interface/controller, its USB connection, a
5-pin MIDI cable (or the applicable physical hardware routing) and an
independent hardware clock source with known BPM. Do not select `Midi Through`,
PipeWire virtual ports, software sequencers or the software-test option for a
physical result. Verify the cable and power, and disable any unintended soft
MIDI-thru feedback routing. Capture device model, connection, OS/kernel, ALSA
and firmware versions, exact device IDs and a photo/diagram of the physical
connection. Keep the unedited output and exit statuses in the evidence directory.

1. Enumerate with the following command and identify unique input/output IDs.
   `alsa:14:0` is the kernel software loopback, not a hardware interface.

   ```sh
   build/release/ny-full --run=jit --no-progress -O2 etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --list
   ```

2. Physical note/CC roundtrip: connect interface OUT to interface IN, then
   substitute the real endpoint IDs below (input and output may be on different
   interfaces). Pass requires actual receipt of note-on on channel 5/note 97
   and controller 102/value 83; the tool drains old input and sends note-off
   on cleanup. For a native ALSA UMP device, specify the matching `--group`.

   ```sh
   build/release/ny-full --run=jit --no-progress -O2 etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --input=IN_ID --output=OUT_ID --mode=loopback
   ```

   Require `PHYSICAL MIDI LOOPBACK PASS` and exit 0. For the explicitly separate
   software regression use `--input=alsa:14:0 --output=alsa:14:0 --mode=loopback
   --software-test`; its success marker is `SOFTWARE MIDI LOOPBACK PASS`.

3. External clock: connect a hardware clock generator/keyboard MIDI OUT to
   the actual input, set 120 BPM and enable MIDI clock (24 pulses per quarter).
   Start the tool before enabling clock. Run at least 30 s; optionally repeat
   at 60 and 180 BPM. For a native UMP input specify its group.

   ```sh
   build/release/ny-full --run=jit --no-progress -O2 etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --input=IN_ID --mode=clock --bpm=120 --seconds=30 --max-ppm=2000
   ```

   At 120 BPM/30 s require 1441 clock pulses including the initial timestamp,
   monotonic kernel receive timestamps (not host-read timestamps), no long gaps,
   clock-rate error at most 2000 ppm, exit 0 and `EXTERNAL CLOCK DRIFT PASS`.
   The program reports min/max arrival spacing. This checks receive clock rate,
   not end-to-end hardware audio latency or oscillator accuracy beyond the
   clock source specification.

4. Physical musician check: in NySynth, connect the actual controller, select
   a patch, play notes, hold/release sustain, retrigger, octave shift, and panic;
   verify audible note-on/off with no stuck notes. In DAW, load an explicitly
   trusted plug-in, exercise playback, record a note/CC and transport clock;
   verify the intended physical interface carries events. Keep hardware model,
   exact device IDs, observed behavior and separate audio capture if available.
   Repeat on an actual MIDI 2.0 endpoint where available; legacy MIDI 1.0
   loopback does not establish physical UMP or MPE interoperability.

The present development machine exposed only kernel Midi Through as an
eligible input/output. **Physical MIDI, external hardware clock, and
physical-interface listening/latency acceptance remain unverified.**
