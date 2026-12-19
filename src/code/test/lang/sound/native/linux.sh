#!/bin/sh
# Real Linux audio-server/plug-in acceptance. No physical MIDI or speakers
# are required. The private sink is removed on exit; the default is unchanged.
set -eu
cd "$(git rev-parse --show-toplevel)"
ny=${NYTRIX_TEST_NY:-build/release/ny-full}
base=src/code/test/lang/sound/native
mkdir -p build
out=$(mktemp -d build/native.XXXXXX)
arch=$(uname -m)
case "$arch" in x86_64|aarch64) ;; *) echo "Unsupported fixture architecture: $arch"; exit 2;; esac
sink="nytrix_$$"
module=$(pactl load-module module-null-sink sink_name="$sink" rate=48000 channels=2)
recorder=
cleanup() {
  if [ -n "$recorder" ]; then kill "$recorder" 2>/dev/null || true; wait "$recorder" 2>/dev/null || true; fi
  pactl unload-module "$module" || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
printf 'Evidence directory: %s\n' "$out"
for backend in pulse pipewire; do
  dir="$out/$backend"
  mkdir -p "$dir" "$dir/synth"
  cc -std=c11 -O2 -Wall -Wextra -fPIC -shared "$base/gain.c" -o "$dir/gain.clap"
  export NY_AUDIO_BACKEND="$backend" NY_AUDIO_PULSE_DEVICE="$sink" NY_AUDIO_PIPEWIRE_TARGET="$sink" NY_AUDIO_PULSE_TUNE=1
  "$ny" --run=jit --no-progress -O2 "$base/playback.ny" -- --dir="$dir" --backend="$backend" --mode=daw >"$dir/daw.log" 2>&1
  grep DAW-NATIVE-LIVE-OK "$dir/daw.log"
  parec --device="$sink.monitor" --raw --format=s16le --rate=48000 --channels=2 --latency-msec=20 >"$dir/synth.pcm" & recorder=$!
  "$ny" --run=jit --no-progress -O2 "$base/playback.ny" -- --dir="$dir/synth" --backend="$backend" --mode=synth >"$dir/synth.log" 2>&1
  sleep 1
  kill "$recorder"; wait "$recorder" 2>/dev/null || true; recorder=
  grep SYNTH-LIVE-OK "$dir/synth.log"
  python3 - "$dir/synth.pcm" >"$dir/synth-pcm.log" <<'PY'
import array, sys
p = array.array('h'); p.frombytes(open(sys.argv[1], 'rb').read())
if sys.byteorder != 'little': p.byteswap()
peaks = [max(map(abs, p[i:i+9600])) for i in range(0, len(p)-9599, 9600)]
active = sum(x > 20 for x in peaks)
print('PCM frames', len(p)//2, 'peak', max(peaks, default=0), 'active 100ms windows', active, 'trailing peaks', peaks[-8:])
assert active >= 8 and len(peaks) >= 3 and max(peaks[-3:]) < 5
PY
  cat "$dir/synth-pcm.log"
done
# Test actual X11 native editor embedding in an isolated virtual X server.
vst="$out/vst3"
mkdir -p "$vst/Native.vst3/Contents/$arch-linux"
cc -std=c11 -O2 -Wall -Wextra -fPIC -shared "$base/vst3.c" -o "$vst/Native.vst3/Contents/$arch-linux/Native.so" -lX11
cc -std=c11 -O2 -Wall -Wextra "$base/vst3_click.c" -o "$vst/click" -lX11 -lXtst
export NY_AUDIO_BACKEND=pulse
xvfb-run -a "$ny" --run=jit --no-progress -O2 "$base/vst3.ny" -- --dir="$vst" >"$vst/run.log" 2>&1
grep VST3-NATIVE-OK "$vst/run.log"
grep VST3-STATE-REJECTION-OK "$vst/run.log"
xvfb-run -a -s '-screen 0 1280x1024x24' "$base/daw_ui.sh" "$ny" "$out/daw-ui" "$vst" >"$out/daw-ui.log" 2>&1
grep -E 'DAW PCM frames|DAW-UI-LIVE-OK' "$out/daw-ui.log"
xvfb-run -a -s '-screen 0 1280x1024x24' "$base/synth_ui.sh" "$ny" "$out/synth-ui" "$out/pulse/synth/instrument.nysynth" >"$out/synth-ui.log" 2>&1
grep 'SYNTH-UI-' "$out/synth-ui.log"
"$ny" --run=jit --no-progress -O2 etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --list >"$out/midi-list.log" 2>&1
if grep -q '^alsa:14:0  Midi Through:' "$out/midi-list.log"; then
  "$ny" --run=jit --no-progress -O2 etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --input=alsa:14:0 --output=alsa:14:0 --mode=loopback --software-test >"$out/midi-loopback.log" 2>&1
  grep 'SOFTWARE MIDI LOOPBACK PASS' "$out/midi-loopback.log"
  if "$ny" --run=jit --no-progress -O2 etc/labs/tests/code/probes/sound/midi-hardware-verify.ny -- --input=alsa:14:0 --output=alsa:14:0 --mode=loopback >"$out/midi-physical-reject.log" 2>&1; then
    echo 'FAIL: software endpoint accepted as physical MIDI'; exit 1
  else
    [ "$?" -eq 2 ]
  fi
  grep 'SOFTWARE PORT' "$out/midi-physical-reject.log"
else
  echo 'SKIP: ALSA Midi Through port not available; no hardware claim.'
fi
printf 'LINUX-NATIVE-OK (%s)\n' "$out"
