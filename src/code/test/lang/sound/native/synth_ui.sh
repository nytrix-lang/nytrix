#!/bin/sh
# Run inside an isolated Xvfb server. The outer runner sets the audio sink.
set -eu
ny=$1
out=$2
base=src/code/test/lang/sound/native
unset WAYLAND_DISPLAY
export NY_UI_BACKEND=x11 NY_UI_RENDER_BACKEND=gl LIBGL_ALWAYS_SOFTWARE=1 NY_SYNTH_MIDI=0 NYTRIX_FIXTURE_TIMEOUT_MS=40000
export NY_AUDIO_BACKEND=pulse
mkdir -p "$out"
cc -O2 -Wall -Wextra "$base/synth_input.c" -o "$out/input" -lX11 -lXtst
cp "$3" "$out/instrument.nysynth"
"$ny" --run=jit --no-progress -O2 core/os/render/viewer/daw/app.ny -- --legacy-synth --preset="$out/instrument.nysynth" >"$out/app.log" 2>&1 & app=$!
trap 'kill "$app" 2>/dev/null || true' EXIT
for i in $(seq 1 300); do
  if grep -q 'audio backend=pulse ok=true' "$out/app.log"; then break; fi
  kill -0 "$app"; sleep 0.1
done
grep 'audio backend=pulse ok=true' "$out/app.log"
"$out/input" key 5 250; sleep 0.3
"$out/input" click 745 490; sleep 0.4
python3 - "$out/instrument.nysynth" <<'PY'
import json,sys
d=json.load(open(sys.argv[1])); print(d)
assert d['preset']=='lofi' and d['octave']==2 and d['master']==0.12
PY
"$out/input" key 1 250; sleep 0.3
"$out/input" click 656 490; sleep 0.3
"$out/input" click 745 490; sleep 0.3
python3 - "$out/instrument.nysynth" <<'PY'
import json,sys
d=json.load(open(sys.argv[1])); assert d['preset']=='lofi' and d['effects']['crush']==0.36
print('SYNTH-UI-ROUNDTRIP-OK')
PY
"$out/input" key a 1200; sleep 0.4
"$out/input" close
wait "$app"
trap - EXIT
printf 'SYNTH-UI-CLOSED-OK\n'
