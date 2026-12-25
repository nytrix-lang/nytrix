#!/bin/sh
# Run only inside isolated Xvfb with a private Pulse/PipeWire null sink.
set -eu
ny=$1
out=$2
vst=$3
base=src/code/test/lang/sound/native
unset WAYLAND_DISPLAY WAYLAND_SOCKET
export NY_UI_BACKEND=x11 NY_UI_RENDER_BACKEND=gl LIBGL_ALWAYS_SOFTWARE=1 NYTRIX_FIXTURE_READY=1 NYTRIX_FIXTURE_TIMEOUT_MS=40000
export NY_AUDIO_BACKEND=pulse NY_WINDOW_NAME='Nytrix Studio   /   DAW'
: "${NY_AUDIO_PULSE_DEVICE:?private sink required}"
mkdir -p "$out"
cc -O2 -Wall -Wextra "$base/synth_input.c" -o "$out/input" -lX11 -lXtst
"$ny" --run=jit --no-progress -O2 core/os/render/viewer/daw/app.ny -- --plugin "$vst/Native.vst3" 2A112233445566778899AABBCCDDEEFF "$vst/vst-song.nydaw" --state "$vst/gain.nyvst3state" >"$out/app.log" 2>&1 & app=$!
recorder=
cleanup() {
  if [ -n "$recorder" ]; then kill "$recorder" 2>/dev/null || true; wait "$recorder" 2>/dev/null || true; fi
  kill "$app" 2>/dev/null || true
}
trap cleanup EXIT
for i in $(seq 1 300); do
  if grep -q 'NYTRIX_FIXTURE_READY daw' "$out/app.log"; then break; fi
  kill -0 "$app"; sleep 0.1
done
grep 'NYTRIX_FIXTURE_READY daw' "$out/app.log"
sleep 0.8
parec --device="$NY_AUDIO_PULSE_DEVICE.monitor" --raw --format=s16le --rate=48000 --channels=2 --latency-msec=20 >"$out/live.pcm" & recorder=$!
sleep 0.25
"$out/input" key space 150
sleep 1.6
"$out/input" key Escape 150
sleep 0.8
kill "$recorder"; wait "$recorder" 2>/dev/null || true; recorder=
"$out/input" close
wait "$app"
trap - EXIT
grep 'VST3-COMPONENT-RESTORED 0.25' "$out/app.log"
grep 'VST3-CONTROLLER-RESTORED' "$out/app.log"
python3 - "$out/live.pcm" <<'PYPCM'
import array,sys
p=array.array('h');p.frombytes(open(sys.argv[1],'rb').read())
if sys.byteorder!='little':p.byteswap()
peaks=[max(map(abs,p[i:i+9600])) for i in range(0,len(p)-9599,9600)]
print("DAW PCM frames",len(p)//2,"peak",max(peaks,default=0),"active windows",sum(x>20 for x in peaks),"trailing peaks",peaks[-5:])
assert sum(x>20 for x in peaks)>=7 and len(peaks)>=10 and max(peaks[-3:])<5
PYPCM
printf 'DAW-UI-LIVE-OK\n'
