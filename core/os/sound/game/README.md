# Game sound and Studio DAW

## Listen to the score offline

Build the standalone DAW from the repository root and use an unused prefix
in an existing directory. The command writes a 10-second stereo preview and
five aligned PCM16 WAVs at 48 kHz. It requires no sound device.

```sh
build/release/ny-full -O2 --run=none -o build/audio-daw.bin core/os/render/viewer/apps/daw/app.ny
NY_AUDIO_BACKEND=none PULSE_SERVER=no-audio NY_MUSIC_SEED=723 build/audio-daw.bin --score build/dive
```

The preview spends beats 1–3 exploring, 4–5 in tension, 6–8 in conflict,
9–11 underwater, 12–14 in victory and 15–16 returning to calm. The raw
layers use the suffixes `-felt`, `-pulse`, `-drums`, `-bells` and `-deep`.
They share a four-bar, 96 BPM clock. Import them at the same origin.
The ordinary DAW `--stems FILE.wav [song.nydaw]` command exports project tracks.

In the game, set `NY_MUSIC_PROCEDURAL=1` to opt in. A supplied
`NY_MUSIC_BASE` takes precedence and keeps the existing optional
`NY_MUSIC_ACTION` and `NY_MUSIC_DIVE` files. Set `NY_MUSIC_GAIN` in percent
(default 22) and `NY_MUSIC_SEED` from 0 to 65535 (default 371).
`game.stems.control(part,gain,mute,solo)` addresses generated layers 0–4
with linear gain from 0 to 2. Mute wins over solo. The conductor follows
the first voice's PCM cursor, holds short combat accents to the next beat,
and fades for one beat. Shots duck the score immediately. The state
adapter also reads driving, alert, conflict, victory, won and calm flags.
Submersion takes priority. Call `stems.close()` before device shutdown.

## Supply the listener and world

Pass the listener's query result, including **inside** and **depth** in
metres, at the end of the existing environment call. The game owns the
volume list and samples the ear position once per frame.

```ny
use core.os.render.viewer.graphics.environment.liquid as liquid
use core.os.sound.game as game

def water=liquid.query(volumes,x,y,z)
game.environment(x,y,z,outdoors,false,shore,wind,clouds,gain,dt,0.0,hour,biome,water)
```

An explicit outside result overrides stale depth. Without a result the
legacy submerged flag and ear depth still work. For offline simulation
call `acoustics.liquid(water,dt)` directly and inspect `acoustics.response()`
for low, mid and high decay times in seconds and wet gain. The audio
module never imports the renderer. Use only one depth update per frame.

Supply `coast`, `forest`, `quarry`, `desert`, `urban`, `alpine`, `snow`,
`lab` or `bare` from the scene. The underwater bed follows membership.
An empty biome uses only the existing shoreline observation and weather.
Shore data is [proximity, direction X, direction Z]. Use an empty list
when no shoreline exists. Forest allows daytime birds. Gulls require a
nearby coast. Calls stop at night, in heavy cloud and underwater.
Feed measured rain (0–1), roof cover and a single [angle, power] per
lightning event to `game.storm`, including dry frames to drain thunder.
The storm input also wets footsteps. Use the existing action counters
and reload cues, with optional `radio_on` for sustained receiver noise.

## Routing

Call `mixer.dynamics(limiter,duck)` at session start, then configure
`buses.level(bus,gain,send)` before starting the device. Gain is 0–4 and
the reflection send is 0–1. Both backend play calls accept a trailing bus.
Effects (0) drive the music (1) sidechain. The world bus (2) carries
weather and habitats. Music and submerged sources (3) bypass surface
transmission. Early reflections use a six-tap sparse stereo impulse
response. Spatial sources also excite the longer room delay network.
`mixer.status()` exposes gains, sends, filter, ducking, RMS trim and
limiter state. Meter overloads count samples before limiting.

| Game setting | Default | Range |
| --- | ---: | --- |
| NY_AUDIO_EVENTS, NY_AUDIO_STEPS, NY_AUDIO_WORLD, NY_AUDIO_DIVE | 100 | 0–150 percent |
| NY_AUDIO_DUCK | 60 | 0–100 percent |
| NY_AUDIO_REFLECTIONS | 9 | 0–100 percent |
| NY_AUDIO_RMS | 0 | 0 disables leveling, 1–50 percent of full scale |

The leveler measures 300 ms stereo RMS and gates silence. It allows up
to 2× makeup. The linked sample limiter caps both channels at 32440.
These are RMS and sample-peak measurements, without LUFS weighting or
intersample peak estimation.

## Studio editing

Select notes across two or more onsets. **Ctrl R** applies a crescendo
and **Ctrl Shift R** a decrescendo. **Ctrl L** joins successive onsets.
The wide piano inspector exposes all three actions. **Ctrl Z** undoes
the phrase edit. Arrangement recording in Studio retains simultaneous
MIDI notes. The older step tracker keeps its single-note recording mode.

Use **Reverse** on gain, voice envelope or warp curves. **Swell** and
**Pluck** replace the selected gain or envelope curve. Look for
**Submerged** and **Radio booth** in the effects browser. A microphone
take keeps its peak, RMS and full-scale sample count in the status
tooltip. **Stop and keep** saves the take beside the project and imports
it on the armed sampler lane. Undo restores the previous instrument.
