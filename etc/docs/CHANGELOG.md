<!-- nytrix-doc: {"audience":"user","featured":true,"group":"project","order":530,"summary":"Release highlights and notable changes for each version."} -->
# Changelog

Major features, capabilities and performance improvements across Nytrix releases.
Expanded release notes cover the underlying engineering and correctness work.
Versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Performance figures are recorded release measurements, not fresh benchmarks.

## [0.15.0] - 2026-12-29

- **Worlds and physics:** expanded terrain, water, weather, vehicles and
  movement.
- **Studio and audio:** added exhibits and editing tools, DAW improvements and
  richer game sound.
- **Compiler and platform:** improved builds, Wasm controls and runtime safety.
- **Rendering:** expanded Vulkan effects, lighting and world rendering.
- **Verification:** added capture tours and benchmark comparison checks.

<details>
<summary>Details</summary>

### Added

- **Kelp Trench Drowned Garden:** mint and rose grass, coral fans, swaying
  kelp, bubble vents, a shark, schools of fish, rippled sand and sky visible
  through the waves.
- **Water controls:** `Environment › Water` selects Off, Screen-space or
  Volumetric; fog density, caustics, shafts, distortion, blur and overlapping
  volume blend are adjustable; inspection views cover waterline, caustics,
  flow and depth; each camera crosses the surface and sheds droplets
  independently.
- **Liquid queries:** gameplay and audio query depth, current and water
  properties at a point in rivers, waterfalls and voxel pools; queries remain
  available with visual effects off.
- **Smoke grenades and explosions:** smoke clouds (`L`, or `LT + D-pad up`)
  march against scene depth, with at most eight clouds and the pass built
  while loading. A cloud fills the room it lands in, takes sun and sky, hides
  the player from sentries, opens where a shot passes and tears on a blast;
  first blast build cost was 405 ms and the worst frame is now 43 ms.
  Explosions march a cooling fireball into a cap over a dust ring and light
  nearby surfaces; smoke, sparks and air streaks draw after scene solids;
  solid explosion pieces write depth and transparent pieces sort far to near.
- **Floating bodies:** box buoyancy lift acts on four columns, so light crates
  tip, right themselves and ride swell; a light crate floats 42% deep and
  heavy crates sink; crates and a plank sit in the lab pool.
- **Terrain generation:** distant coasts form bays and sounds, plains end
  before beaches with cliffs on one coast in three, interiors are drier,
  ranges end in spurs and rare craters appear; new Craters landscape.
- **TAA and world entry:** temporal anti-aliasing uses sixteen sample
  positions, longer rest memory and down-weighted bright single samples, with
  no 8-bit residue; entering a world closes the menu first, shows a loading
  card while building and no longer prompts for settings a second time on
  arrival.
- **Game audio:** seeded five-stem score, beat-aligned transitions, habitat
  and weather layers, wet footsteps, rubble and varied reloads. The listener
  accepts Liquid query results for depth filtering and room decay; four buses
  provide post-fader reflection sends, effects-driven music ducking, optional
  RMS leveling and linked stereo limiting.
- **Studio DAW:** retains chords during arrangement recording, adds phrase
  velocity ramps, reversible automation and warp curves, Swell and Pluck
  envelopes, two effects chains and take-level peak, RMS and overload
  diagnostics; `--score PREFIX` writes a preview and five aligned WAVs.
- **Studio tools:** Engine Expo, Scene command search, color node editor,
  motion library editor, binary inspection worker and 120-frame profiler
  history; project tools convert trusted FBX, USD and DAE assets and package
  native and web games.
- **Compiler and platform:** local incremental build service, Wasm shared
  memory and configurable growth limits, bounded NyP2 profile loading and
  indexed edge queries, and Ny worker IR blocker classification.
- **Verification:** native Studio capture tour with optional browser playback
  and an opt-in comparison gate for saved benchmark reports.
- **Car destruction:** bullets dent panels, break glass and flatten tyres;
  enough damage or a blast ignites a car and throws the wreck. Parked cars
  answer a blast one per frame, nearest first, and part uploads share one
  submission (`upload_begin`/`upload_end`). Effects add lit, wind-blown tyre
  smoke, dust and exhaust puffs sorted by distance, fire and tail-lamp trails,
  and continuous slip-dependent rubber marks that fade oldest first.
- **Car bodies and wheels:** all eight bodies were reworked from matching
  angles; front and rear panels meet the wings, arches have folded lips and
  closed liners, bonnets clear the struts, and doors, lids and tailgates have
  inner skins. Inward-facing spare-body faces are reversed, and the triangle
  buffer no longer fills up and drops wheels and hubs from larger shells.
  Seven wheel sets replace two (Beadlock, Five spoke, Ten spoke, Mesh,
  Turbine, Rally six and Steel), with a rally tyre, open shoulders, vented
  discs and shaped calipers; each car has its own set in the garage.
- **Halls and doorway culling:** the rendering gallery, Spaces and live
  simulations stand in walled halls with named doors; `plan.rooms()` places
  walls and tells the renderer what they hide. Parts behind walls are skipped
  unless a doorway shows them, sealed roofed halls exclude outside geometry
  from shadow maps, and a hidden live bench rests. Probe `ui/visibility-rooms`.
- **Effects hall:** a dark Lab hall south of Spaces shows 32 labelled effects
  in four rows, from hologram through eleven materials from iridescent film to
  parallax relief. Each stands inside its own booth with row colours; each has
  a `NY_LAB_STATION=blackhole`-style station and a Game panel Go button.
  Effects run on Vulkan and OpenGL with two fixed vertex buffers and at most
  two draws, leave the game particle pool alone and freeze when paused;
  walking up wakes a piece and shooting sets it off. Fire, storm and cloud are
  traced volumes; the campfire burns as moving gas over logs and coals, and
  the fountain is carved stone with water that thins and tears as it falls.
- **Studio windows:** Environment, Effects, Debug, Render, Camera, Physics,
  Time, Engine and Game are dock windows with drag, float, close and reopen
  via Window or `window <name> [off]`. The Inspector keeps only the selected
  object as plain groups; tabs match title width; saved v3 layouts are read
  once and gain new windows beside their hosts with splits and front tabs
  preserved. Environment exposes 15 atmospheres, the clock, 10 weathers, air,
  manual sun, water, light and shadow. Effects exposes `effects/style.ny`
  looks and knobs with search, per-knob reset, comparison, random mix and copy
  as `NY_STYLE`. Debug exposes cards and letters for debug pictures, live
  meters, slow motion, single steps and frozen streaming (F4 and the letter in
  play, F4 twice returns). Weather can be forced to rain or snow, sea swell
  and daylight strength are settings, and Graphics lists them.
- **Editor menus and source opening:** four short Edit, View, Tools and Window
  menus without duplicates; moving between open menu titles switches, and the
  following click keeps the menu open. Style, Layout and Game are real
  windows; the Hierarchy is hierarchy-only; Undo/Redo in the toolbar and Edit
  follow mesh history while modeling. Hovering a studio control and pressing
  F12, or using Open file in Code View, opens its source at the matching line
  (Scene returns); Code View now also finds controls in Environment, Debug,
  Render, asset and timeline panels. `G` on a picked part moves the scene root
  again when the part cannot be placed alone.
- **Pause menu and HUD:** pause menu tabs are evenly spaced, panels squarer,
  and a position counter appears only when a list scrolls. HUD mouse, pad and
  block icons are solid shapes with the active button lit, rasterised at draw
  size instead of downscaled from 48 pixels, and keys show as small caps;
  build, sculpt, katana, launcher and tool cards use these icons instead of
  LMB and RMB.
- **Low-poly hand sculpting:** with empty hands on the meadow, left click
  lowers the ground, right click raises it, `R` restores it and `T` changes
  brush size (pad RT, LT, Y and Back); grass, collision and both renderers
  follow, ground raised under the player lifts them, sculpted ridges are
  solid, and pits below sea level fill with shapeable water.
- **Controller on foot:** clicking L3 just before or while pushing the stick
  starts a sprint, and a brief slip to centre no longer ends it; pad sprints
  spend stamina; RB throws a frag (`LT + RB` a stun grenade); the grapple fires
  from its muzzle only; virtual Xbox pads reporting triggers as buttons no
  longer open the menu with R2 or lose L3 and R3.
- **Block world to the horizon:** near ground, trees and distant mountains
  read as cubes. Sixty full tree models are built once and shrunk block by
  block so a far spruce matches the near one; levels cross-fade and distant
  slopes draw as the stairs they stand for. The sun casts height-map shadows
  from land and crowns up to 1 km; beyond the first kilometres come
  continents, oceans, deserts and ice. Streaming builds toward the heading,
  leaves out blocks too small to see and waits for ground only near it.
- **Endless Quarry:** procedural terrain without an edge, with mountains,
  mesas, rivers, forests, tunnels and floating islands; seven nested LODs show
  about 4 km around you from 700 chunks built on four threads. In a headless
  benchmark, entry took 66 ms, the full view was ready in 3.4 s, and streaming
  cost 0.01 ms/frame on foot and 0.11 ms/frame at 40 m/s.
- **Sky, planets and wings:** clouds, storms and fog agree in every direction;
  climbing curves the land into a globe with an atmosphere rim under a
  coloured-star sky, with a ringed giant and three smaller worlds with seas,
  ice and air. Wings settle level with damped turns upright or inverted,
  including nose straight up or down; held Shift builds speed for six seconds
  to about 320 m/s at 300 m and 950 m/s above 1 km along the nose; speed lines
  fade in thin air.
- **Museum standalone and Spaces:** `museum/game.ny` runs or builds the Museum
  without the editor, including the browser, replacing the `museum.ny` and
  `web.ny` demos; player, mannequin, props and physics stations run as
  preview/measurement modules. Spaces adds a sliced tesseract, hyperbolic
  floor and anamorphic square with `engine/space.ny` helpers `box4`,
  `slice4`, `ball_walk` and `anamorph`.
- **Model studio:** empty plane with a measured grid for building with blocks,
  mirrored strokes, per-stroke undo/redo (`Ctrl+Z`, `Ctrl+Y`) and GLB export
  that never overwrites a file.
- **Range, effects and exhibit details:** sentry gun posts and walkers get
  faceted armour, one-eye visors, jointed legs and braked barrels; lights are
  teal on watch, red on sight and blue while stunned, and armour darkens with
  damage. Wooden crates are chamfered planks in a beam frame that break into
  those boards; dark boxes and loot chests share one ribbed hard-case design
  with raised lid panels, rubber corners, latches, handles and gold trim for
  key and vault chests. Breakable walls damage as geometry: plaster throws off
  in ragged patches, cores bore out, cracks taper, fork and stop, openings
  expose torn edges and steel and pass rounds, and walls collapse into mixed
  rubble. Bullet holes have raised torn lips and view-shifted craters for
  stone, wood, metal and soil. The field lab's three particle jets stand in
  the gallery beside the effects bench. Contacts bench rings, balls and stack
  draw again with the 12 mm plate in a frame; range distance labels clear the
  posts. Four pickups that hung in the air stand on the climbing course, and
  the power pickup leaves the range wall. A full-lock hair exhibit replaces
  the separate ribbons and the ball face.

### Changed

- **World styles and weather:** Voxel and open terrain are one scene;
  Options › World sets style (Voxel or Natural), landscape (Mixed, Highlands,
  Canyons, Archipelago, Stone towers, Meadows, Flat), seed, mountain height,
  trees, floating islands and caves. The page opens before entry, the land
  changes while the old one stays on screen, and each world keeps its own
  blocks for the session. Low poly and Realistic merge into Natural beside
  Voxel (saved Realistic opens as Natural; OpenGL keeps older tree meshes);
  near trees use painted island trees with limbs, bark, green/gold/orange/red
  leaf clumps and a round shade. Voxel showers build cloud towers, sky and
  haze share one smooth average, falling snow is small round flakes in six
  depths, sunlight is warmer, shade bluer, and "Living light" adds sun rays
  and glow to open worlds (Style 0–1.5). Voxel land uses broad worn stone
  towers instead of thin pillars, mountain walls break into ledges, steep far
  faces lose black slits and keep visible shade in openings; Voxel water adds
  gust patches, rain rings, storm whitecaps, fall spray and cascades on
  mountain stream steps.
- **Water, land and clouds:** each stream leaves its island as one clear
  ribbon, rolls over the edge, narrows, splits into two strands and lands in a
  ringed pool at every distance; streams have smooth banks and flow streaks.
  Smooth land uses rounded ground, caves and diggings in one skin,
  light-through leaves and longer cliff skirts that close LOD gaps. Blocks use
  one quiet 16-pixel material pattern instead of speckle and wavy lines; both
  terrains share grass blades whose roots take ground colour, with wind bands
  across near and far meadows. Rivers and seas mirror banks, trees and falls,
  show fine caustic beds and torn land foam; falls streak, break into froth
  and fade into haze; a floating island with a fall stands 300 m west of the
  gate and falls wear a pool where they land. Clouds get banks and clearings
  tens of kilometres wide, bent lobes in place of round balls, darker creases
  and a faded far edge at the same frame rate; clouds seen from above lose
  stacked rings, grass and far woods lose wavy stripes, the waterline loses
  its teal lens band, and ripple tank and wind cloth are reworked. The Lab
  floor runs on for 6 km each way as a walkable and drivable surface that
  fades into day, dusk and night sky.
- **Debug, gallery and resize:** the surface shows from below with moving
  light and planets keep a lit side at night; every engine frame follows live
  window size, so a tiling desktop widening the window during loading no
  longer smears the picture; gallery relief and sampler panels clear their
  backing and stop flickering across the hall; debug Distance, Facing and
  Height lines and World grid draw even-width surface-following lines, level
  ground stops flashing, the camera stops sub-pixel shift while a view is
  active, Lost detail uses fixed stripes and Four at once is smoothed. Debug
  view switching covers the world with a drawn-grid light ring, changes view
  or wireframe underneath and uncovers with a second ring; Sonar no longer
  pulses. Effects hall materials give stone, charred logs with ember cracks,
  coals and cast iron real grain; snow falls as tumbling six-armed flakes;
  close snow, rain and fountain water draw after temporal antialiasing and
  stay sharp in motion; the fountain pours twelve clear ribbons, one per
  scallop, into foam and its upper bowl rests on its stem.
- **Lab layout and museum walls:** four lab areas replace seven. Basics holds
  all movement: move course, pool, climbing course, vault and climb rows,
  gaps, wall jump, slopes, window jumps and slide lane. Training holds the
  firing range, drill yard hazards, sentries, capture point, vault and field
  lab. The pool is sunk into the floor with steps; material studies and live
  benches form one gallery row facing the walk; the Lab is 54 m narrower;
  repeated material studies are removed or merged; coat normals hang on the
  microstructure wing; camera bookmarks to removed places and the wide gallery
  behind `NY_MUSEUM_COMPACT=0` are gone. Museum end piers no longer share a
  face with the wall foot.
- **Player, weapons and animation:** a near target turns the gun about the
  shoulder so the muzzle meets the aim point; leaning rolls the view with the
  head (previously opposite), including scope picture and reticle. Steps up to
  0.68 m are taken at any pace; stairs carry view and hips on one spring; pole
  up and down are no longer swapped. Fall recovery looks for room up to 0.9 m
  around the hips, accepts steeper ground and slow slides after a while, and
  always ends within standing reach. The left arm cocks, throws and follows
  through for grenades, stuns and charges; punches snap out, hold on contact
  and return slower with more hip and chest turn; shots push loose bodies
  harder and spent cases tumble, bounce and settle with one sound. A fall gets
  a leading side so legs step apart, one arm catches and the head turns away;
  fast falls tuck a shoulder and roll speed out; rest poses fit front and
  back; muscles add no momentum or spin. The player finish is pale shell over
  blue-grey polymer with charcoal joints and orange marks, painted bare-metal
  parts and a duller remainder; boot jet trails start blue and hot, thin to
  mist, and narrower ribbons no longer draw as solid slabs; a slowly turning
  wire icosphere replaces the diamond grapple mark.
- **Vehicles:** driving feel—crashes kick the chase view, the view leans up to
  2.5 degrees with load in a bend, entering and exiting is about a quarter
  faster, and pad Triangle/Y enters and leaves while Square/X resets. Handling—
  a handbrake slide holds the steered angle (about 25 to 60 degrees by car)
  and straightens within a second of release; it previously swung past 75
  degrees and died. Bodies lean more in corners, pedals and steering tip the
  car in a jump, and the chase camera answers landings, rough ground and
  acceleration. Gentler controller feedback halves rumble, caps it at 20% of
  the motor and 60 ms per pulse, and rests motors at least four fifths of the
  time; triggers firm lightly without vibration, also under ABS, and Rumble 0
  disables triggers too. Roads and guard rails add rolled W-beam rails with
  posts and reflectors, rounded kerb blocks, worn wheel bands, road studs,
  bridge coping, bevelled piers and gate, a clean pit-road mouth and rounder
  cones and drums. The Handling panel (`H`) has 47 settings in ten sections,
  from springs and slip angle to camera shake and engine loudness, each with a
  description; a dot marks changes, Backspace resets one, Delete resets all,
  and per-car changes persist in `car-setup.txt`; the garage (`U`) uses the
  same grouping. Car sound cuts engine inter-note noise by 2 to 6 dB at steady
  revs, shortens the exhaust tail, steadies cylinders, clarifies tyre howl and
  lowers road, wind and gear-change noise.
- **Grapple swing:** a tight line turns a fall into swing instead of eating
  it, reeling speeds the arc and releasing carries speed on; a pumped swing
  reaches 29 m/s (was 20), a reeled one 28 (was 15), speed is retained in the
  air, and an idle hang still comes to rest.
- **Sun shadows and rendering:** each shadow tile keeps its texel size and
  grid while turning (previously changed about 30 times in a slow 240-frame
  turn) and no longer slides as the sun moves; a wider contact filter removes
  movement teeth, wide penumbrae reach their full width, neighbouring tiles
  blend over a longer distance and shadows fade before 160 m instead of
  stopping on a line. Finest tiles are 4096×4096 in the same atlas memory,
  about 2.9 mm/texel near, 1.7 cm to 24 m and 8.6 cm beyond, at the same
  12.7–12.9 ms in the Lab; the meadow uses smooth kernels too. Editor play
  opens Vulkan at one sample instead of 4x MSAA, which had cut sun maps to
  window size, averaged depths across edges and disabled TAA; play now gets
  standalone maps and TAA, Studio uses FXAA, and `NY_UI_MSAA=4` still forces
  multisampling. OpenGL casts sun shadows by default, as does Vulkan with
  custom anti-aliasing; OpenGL tiles no longer follow window size, casters
  cull per tile, middle and far tiles take turns, and processor skinning walks
  each vertex's bones once instead of twelve times; OpenGL shadows cost about
  4 ms/frame. The block world OpenGL haze, water and underwater view were
  computed 6.9 times too far and now match Vulkan distances.
- **Source and tools:** `core/os/render/viewer` is sorted into apps, play,
  graphics, interface, base and engine; the museum asset builder is
  `core/comp/tools/project/museum.ny`; no Python remains under `core` or
  `src`. Project tools are Ny modules in `core/comp/tools`: `project/serve.ny`
  (build service), `project/pack.ny` (`./make export-game`),
  `project/convert.ny` (FBX, USD and DAE to GLB), `gate.ny` (benchmark
  reports) and `inspect.ny` (binary analysis). Formatter and reader workers
  moved there too; `src/cmd` has no Ny files; four Python tools and four
  Python tests are gone. The build service refuses links inside a project
  path and never reuses a build from a compiler without input reports. New
  `bench/graphics/shaders.ny` compiles live shaders and
  `bench/graphics/frametime.ny` reads per-frame graphics and main-thread time.
  Engine `world`'s sixty files are sorted into `car`, `weapons`, `range`,
  `player`, `ground`, `parts`, `exhibits` and `light`; `training.ny` drops from
  3,296 to 1,134 lines as targets, explosives, muzzle geometry, holding, melee
  and digging become modules. Stand-alone place pieces register drawing
  through `engine/world/pieces.ny`, so the engine no longer imports the
  Museum's Effects hall or sand bed; `relief` moves to `viewer/geometry` and
  `frameheap` to `viewer/shared`. Vehicle JSONs move from `etc/assets/vehicles`
  to `etc/assets/models/vehicles`. Web export cache lives in `make` with no
  separate Python module.

### Fixed

- **Runtime and renderer crashes:** fixed a crash when a chip of wood or stone
  shrank to nothing, taps shorter than a slow frame being lost, and a terrain
  crash when editing many chunks at once because its rebuild list held a
  broken entry. `draw_painted_trees` was exported without a body on Vulkan, so
  some builds failed with an undefined symbol. Runtime address validation of
  values that only look like pointers no longer reads unmapped memory.
- **Museum start-up:** the lab panel no longer stops the game; a module's own
  `clear` ran the dictionary built-in and emptied the play state.
- **Sun and sky:** surface light follows the running clock instead of keeping
  the first frame's sun while shadows moved, which drew dawn stripes on floors.
  Speed lines start at higher speed, stay near screen edges and are fainter;
  the lens star hides behind cloud.
- **Optimizer memory safety:** compiling the Museum read freed compiler
  memory. Two arithmetic rewrites and the guarded-scan vectorizer kept a
  pointer to an instruction after an insertion moved it, and the vectorizer
  wrote through an index read from it; inlined small functions and split
  vector sums kept source paths owned by a freed function. Museum, editor and
  bench compiles are clean under AddressSanitizer with every insertion forced
  to move, `passes/value/moved_storage` guards it, and repeated builds no
  longer differ.
- **Memory and runtime:** the background heap collector no longer writes past
  its job table after large writes, which could crash the game on a quick
  return to the Quarry; large strings are no longer kept alive by runtime
  address tables; file and GLB reads make fewer copies; over nine Lab and
  Quarry round trips, resident memory levels off after the third at about
  10 MB/trip.
- **Compiler:** indexed stores into `def q=p.clone()` are no longer lost when
  the type of `p` is dynamic, so `space.rotate4` turns; a module call is built
  when a local of the same name appears later in the function, so `beacons.ny`
  links again.

### Performance

- **Halls and doorway culling:** median frame at 960×600, before and after:
  Effects hall 15.6 to 12.7 ms, spawn 20.0 to 15.0, gallery 25.0 to 18.6,
  Spaces 18.5 to 17.7; probe `ui/visibility-rooms`.
- **Frame collector hitch:** after about half a minute of play the frame
  collector fell into blocking collections and stopped the game for 0.2 s
  every second because `frameheap.finish` forced one at 48 MB before the
  background collector could restart. The threshold is now 192 MB, keeping
  collections in the background with usual pauses of 10 to 20 ms.
- **Car park blast:** parked cars answer a blast one per frame, nearest first,
  and part uploads share one submission (`upload_begin`/`upload_end`), cutting
  a car-park explosion worst frame from 6.0 s to about 0.35 s cold and under
  0.15 s warm.
- **Water and portals:** water chunks missing draw records are looked up
  again, keeping the one-pass route; at the island falls the main thread went
  from 11.8 to 9.4 ms/frame (one paired run, 960×600). Facing the Lab portal
  no longer rebuilds the whole Lab mesh for its preview; the preview holds its
  last pose, from 172 to 8.9 ms/frame at the terrain spawn.



### Recent updates

- The Linux execution and process parity probes now use Nytrix for their
  child processes. They check argument forwarding, signal handling, worker
  cancellation and file limits without generating shell scripts.
- The language film draws two sine waves, then traces 512 coordinate pairs
  evaluated at compile time. The player links to the source for each shot.
- Use the vertical stick for airborne pitch on every vehicle. Reapply the
  throttle after a partial release, or hold the handbrake to steer in yaw.
- Keep the daylight direction and colour when headlights turn on. Invert
  the crosshair against the scene and keep a thin rim on the aiming marks.
- Recover players spawned under the city pavement. Use the dimensions of
  stacked blocks and barrels for contacts and preserve sliding along floors.
- Fix the undefined surface title font and type the training wall list so
  the shared core bitcode builds.

</details>

## [0.14.0] - 2026-12-27

- **Studio and controls:** made the editor the default Lab view and added saved
  options, smoother input and a refreshed practice range.
- **Gameplay:** refined character animation, climbing, vaulting and weapon use.
- **Rendering and worlds:** improved OpenGL parity, portals, water, vegetation,
  shadows and pathfinding.
- **Compiler and performance:** improved native builds, WebAssembly, startup,
  frame updates and runtime reliability.
- **Tools and audio:** expanded Ny workers and DAW workflows, with new game
  sounds and cleaner replay handling.

<details>
<summary>Details</summary>

### Added

- **The player is generated.** The robot's skeleton, armour, hands and nine
  movement clips now come from code (`player/rig/{skeleton,player,motion}.ny`
  on the shape kit `geometry/kit.ny`), about 57,000 triangles in roughly
  0.2 s, with no model file. Every joint is square in the T-pose and folds
  about its own axle; `hinge.ny` keeps elbows and knees on that axle after
  IK. `ny core/os/render/viewer/player/rig/player.ny` previews it or exports a GLB. The bundled
  `Player.glb` is gone. Probe `physics/player-model.nshape`.

- **Opt-in Ny command workers** now handle bounded duplicate detection,
  formatter checks and previews, constant analysis, static Markdown bodies,
  fixture routing and timing profiles, saved benchmark comparisons and
  varargs test generation. C remains the default and handles file writes,
  process control and regression gates. See the [tooling guide](learn/tooling.md#try-the-native-ny-workers)
  for selectors and parity tests. Windows builds can compare saved reports
  with `ny-perf bench-compare`.

- **New game sounds:** suppressed shots, an AK-12 report, outdoor tails, a
  low-magazine rattle, rockets, stun, sentries, doors, controls, damage,
  shield, heartbeat, water, ladders, ropes, slides, gliding and rushing air.
  `NY_FOLEY_TRACE=1` prints each one. One late audio buffer no longer mutes
  the mixer for half a second; it takes four within a second.

- **Renderer switch in Options:** Options > Display > Renderer (Vulkan /
  OpenGL) reopens the game on the other backend with the current settings
  (`ui/relaunch.ny` re-executes the same program with `-gl` or `-vk`).
  Probe `ui/renderer-relaunch.nshape`.

- **GL/VK parity harness tour:** `NY_TOUR="station;label=x,y,z,yaw,pitch"`
  (`engine/world/tour.ny`) pins the player at each lab station or position,
  freezes the clouds, snapshots `NY_TOUR_DIR/<label>.png` and exits; it
  refuses an OpenGL context that is not llvmpipe.

- **Freestanding WebAssembly flags, size discipline & duel benchmark (adapted
  from Blood, MIT):** added `--wasm-freestanding`, `--no-wasm-opt`,
  `--wasm-simd`/`--no-wasm-simd`, `--wasm-stack-size=<bytes>`,
  `--wasm-initial-memory=<bytes>`, and `--wasm-export=<syms>` (`options.h`,
  `options.c`, `stmt.h`, `init.c`, `main.c`). Fixed Wasm target-triple leakage
  into host JIT (`options.c` sets `emit_only` on `--emit=wasm`; `init.c` sets
  `wasm32-unknown-unknown` only on the dumped IR clone and guards
  `ny_llvm_apply_host_attrs`), added `ExternalLinkage` C-ABI export wrappers
  (`ny_wasm_emit_export_wrappers`), added Wasm dead-stripping, and added
  freestanding prelude intrinsics (`rt_wasm_heap_base`, `rt_wasm_memory_size`,
  `rt_wasm_memory_grow`, `rt_wasm_black_box`). Added the 6-workload freestanding
  Nytrix-vs-C duel benchmark (`etc/labs/tests/bench/wasm/{ny/bench.ny,c/bench.c,run.mjs,expected.tsv}`)
  with pinned fixtures in `etc/assets/dict/corpus/wasm/` (matching Blood's
  `SHA256SUMS` and `csv_parse`/`csv_count`/`blake3_4mb`/`sha256_4mb` digests),
  all 10 anti-cheat gates, and `./make bench-wasm`. On the 6 workloads (5
  warmups, 21 ABBA pairs, `>= 25 ms/sample`, `node v26.13.1`), all 10 gates
  pass (liveness `10.00–10.12`), with `ny_o3` at `1.11×` geomean of Clang `-O3`
  (faster on `csv_parse` `0.91×`, `csv_count` `0.94×`, `blake3_4mb` `0.91×`;
  `json_ndjson` `1.03×`, `regex_multi` `1.33×`, `sha256_4mb` `1.75×`). Sizes:
  `ny_o3` `15,333 B` raw / `7,131 B` gzip (0 imports, 0 `name`/custom sections);
  `ny_oz` `12,245 B` / `5,848 B`; `ny_oz_wopt` `11,345 B` / `5,645 B` (vs
  non-freestanding `-O2 -g` `15,278 B` / `7,166 B` with `name`/`producers`/
  `target_features`, `_ny_top_entry`, `__indirect_function_table`, and
  `c_o3` `10,386 B` / `5,043 B`, `c_oz` `6,180 B` / `3,478 B`). Regression test:
  `etc/labs/tests/code/formats/wasm32/freestanding-flags.nshape`.

- **Navigation library (`core.math.nav`):** grid A* (four corner rules, weighted
  cells), Jump Point Search, line-of-sight smoothing, flow fields, HPA* for
  large maps, generic graph A*/Dijkstra/bidirectional search, navmeshes built
  from collision geometry (agent radius, height, step, slope; obstacles rebuilt
  from the kept heightfield) with funnel paths, nearest-point queries and
  raycasts, and crowd steering with sampled reciprocal avoidance. See
  [Navigation](learn/rendering.md#navigation).

- **AK-12 replaces the Kestrel SMG** in the sixth weapon slot: "AK-12 (2017)
  (Low-Poly)" by GoldbergR (Sketchfab, CC-BY-4.0), baked into `Ak12.glb` in
  the weapon convention (muzzle -Z, origin 45 mm above the trigger face). Its
  bolt carrier cycles on every shot with the charging handle riding on it
  (`service.parts` now moves the parts below the bolt), the magazine changes
  by hand and an empty reload racks the handle. It fires at about 700 rounds
  a minute with rifle damage, recoil and range, takes the reflex sights on
  its dust-cover rail and the laser or light under the handguard. Credits are
  in [Rendering](learn/rendering.md#bundled-model-provenance).

- **Browser games:** `./make web game.ny` builds now load and play: the
  exported Pong runs at 60 fps in headless software Chromium with fonts,
  keyboard input and a full-page canvas. `ny --wasm` caps Binaryen's
  one-caller inlining, so Asyncify no longer exceeds V8's local limit
  ("local count too large"), and modules shrink by about a third. The
  browser runtime returns raw lengths from `rt_len`, which fixes blank
  rectangles and transparent text. The CPU surface follows the canvas size,
  so rotated or resized mobile views no longer stretch. Wasm memory can grow
  to 1 GiB. `./make web-test` now plays the packaged game (frames, pixels,
  keys) through `etc/labs/tests/lang/interop/ny/web/play.ny`.

### Changed

- **Range props and gun parts are made in Ny:** the first-aid case, silhouette
  target, oil drum, ten gun attachments and optics, six cartridges and two
  grenades are drawn from code in `viewer/props` when they are first needed.
  21 GLB files are gone. Sizes, origins and colours match the earlier models: bounding boxes agree within 0.2 mm, except the
  first-aid case, which now stands straight and is 1 mm lower. Building one
  takes 0.8 to 19 ms (all 21: about 100 ms), once per session. The reflex
  sights' panes are found by finish name instead of a palette texel. Inspect
  them with `NY_PROPS_PREVIEW=build/props.png ny core/os/render/viewer/props/mod.ny`. Probe
  `ui/props.nshape`.

- **WebAssembly 3D rendering and runtime correctness:** `core/os/render/mod.ny`
  replaces all runtime `os() == "web"` checks with `@inline fn _is_web() bool`,
  adds a flat `_web_draw` mesh cache checked first in `draw_mesh` (one dict
  lookup instead of ~12 per draw), and routes `_set_model_matrix_owned` through
  the new zero-unpack `ny_web_3d_matrix_f32` import in
  `etc/assets/website/wasm/wasm.js`. Fixed `ny_wasm_apply_prelude` prefix
  matching for LLVM 21 intrinsic attributes, added null-pointer guards to
  `rt_memcpy_raw`/`rt_memmove_raw`/`rt_memset_raw`, exported `__heap_base` for
  browser Wasm (with Data-section fallback in `wasm.js`), fixed missing odd-tag
  untagging in JS `rt_ffi_untag_ptr`, and enabled alpha blending on the
  background quad when `webgl3d.clearColor` is set so `ny_web_set_clear_color`
  shows through transparent framebuffers. Rebuilt Museum `app.wasm` shrinks to
  `8,762,266 B` raw / `2,617,828 B` gzip9 (`-237 KB` / `-119 KB` vs baseline)
  and renders with zero errors in headless SwiftShader Chromium (desktop
  `first_frame_ms` `6202.6 → 691.0 ms`; mobile `390×844` dpr2 cpu/4
  `23196.0 → 1684.3 ms`, `frame_ms` `mean 959.1 ms`, `p50 1199.9 ms`).
  `./make bench-wasm` passes 10/10 anti-cheat gates at `0.86×` geomean `ny/c`
  (`13,853 B` raw / `6,634 B` gzip9, 0 imports, 0 name sections;
  `ny_oz_wopt.wasm` `13,621 B` raw / `6,209 B` gzip9).

- **Coastal water, seagrass/seaweed, and vegetation polish:** updated
  `etc/assets/shaders/meadow.glsl` and
  `core/os/render/viewer/engine/world/meadow.ny` for clustered two-blade shallow
  seagrass beds (`KELP_N=64`, `KELP_BLADES=2`, `KELP_SEG=4`, `200,448` vertices)
  tapering to backlit emerald-chartreuse tips into deeper olive-amber kelp;
  clearer shallow emerald-teal `waterTint`/`waterTransmittance`, crisper
  concentric shoreline wash and boulder foam collars, brighter shallow caustics
  (`0.32 → 0.42`), a taller golden-straw coastal reed fringe kept dry above
  `SEA + 0.10`, richer wildflower clusters, and subtle waterline algal patina
  on boulders. Validated with `glslangValidator -V` (vertex +
  `NY_PASS=0,1,2,3,5,8`), `gl-meadow.nshape` (18/18 pass groups), and
  `--bundle-core`.

- **Non-blocking world portals & shimmering veil fallback:** added one-per-frame
  meadow pipeline/program warm-up in `core/os/render/backend/vk/pipeline/mod.ny`
  (`meadow_pipelines_ready`, `warm_meadow_pipeline_step`),
  `core/os/render/backend/vk/renderer.ny` (`meadow_ready`, `warm_meadow_step`),
  and `core/os/render/backend/gl/meadow.ny` (`warm_ready`, `warm_step`, caching
  the shader source); wired background warm-up and cached `gateview.create` veil
  rendering in `core/os/render/viewer/engine/runtime.ny` with parallax
  shimmering veil shading in `etc/assets/shaders/lit.frag.glsl` (bands 8/9)
  until the destination is ready. Added fast portal-LOD `phase==3` in
  `core/os/render/viewer/engine/world/meadow.ny` (skipping heavy compute blade
  culling and micro-detail passes inside non-straddling portal captures),
  unjittered `stable_vp` cache matching (`old[6] < 6`), GL sub-rect
  `glCopyTexSubImage2D` in `core/os/render/backend/gl/lit.ny`, and enabled
  `gate_stand_in.set_live` on Vulkan. Validated with `glslangValidator -V`
  (`lit.frag.glsl` full + `NY_LIT_FAST`), `--bundle-core`, and `6/6` probes
  (`museum-portals.nshape`, `gl-lit-program.nshape`, `gl-meadow.nshape`,
  `scene.test.ny`).

- **Lab floor and layout:** paths, floor slabs and kerbs line up again. Strips
  of sky showed beside the street and paths flickered against the ground
  because each tile's position was miscomputed (next entry). The street now
  meets the slabs on both sides, the north-east corner is closed, the yard
  slab reaches under the whole slide lane, and parts of the vault, tunnels,
  roll bars, window ledges and gallery stands no longer share a face. The
  `museum-plan` probe checks that the floor covers the lab exactly once.

- **`--debug-locals`:** builds with several functions no longer crash the
  compiler; variable names and scopes now survive parallel compilation.
- **Katana and rifle wrists:** the katana's guard and all three cuts were
  searched again for straight wrists, bent elbows and palms that stay on the
  hilt. In third person the left wrist passed 60 degrees in 293 recorded
  frames outside cuts, now in none; a cut turns that hand at most 31 mm off
  the hilt (was 98) and moves an elbow at most 49 mm per frame (was 78). An
  aimed rifle sits 5 cm lower and further out: the FAL's firing wrist passed
  50 degrees in 132 frames, now in none.
- **Sword at a wall:** in first person the hands stood 16 cm inside a wall and
  the blade went through it. The hilt now comes in to the room there is and
  the blade tips upright.
- **Slides and landings:** the hips drop into and rise out of a slide at a
  limited speed (largest hand step 145 to about 100 mm per frame), and the view
  dips after a landing instead of 5 cm in the frame of the blow.
- **Splash screen:** only a game being played opens on the boot artwork; the
  editor and its scenes start at once. `NY_EDITOR_BOOT=1` or `0` overrides it.
- **Negative zero:** `__flt_unbox_val` returns raw bits for a value typed at
  run time as well, so the bits of `-0.0` compare equal.
- **WebAssembly strings:** programs that build a string at run time compile
  again; releasing a local string is a no-op on the module's bump allocator.
- **Wayland clipboard probe:** it waits until the pointer is over the window
  before it clicks. It failed 9 of 16 runs under load, now none of 16.
- **Hands and arms:** they carry their motion across every change of movement
  and weapon. Switching lowers the old weapon before the new one rises, and
  the largest single-frame hand or arm step, outside climbs, fell from 70 cm
  to 15 cm. At a wall, weapons fold into a two-handed hold in front of the
  body. Climbing slings the weapon on the hip or back, uses both hands and
  draws it again at the top. Crouch-walking feet stay on the floor, and
  punches start from the guard. New probe: `weapon-wall-climb`.

- **Editor interface:** toolkit labels are cut only when they really do not
  fit (proportional fonts were measured against a fixed estimate), and
  shortcuts end on one shared edge in menus and the palette. The Ctrl+Space
  guide is opaque, its columns line up, and groups show how many commands
  they hold. The Git and Time tabs show the file name first, then the
  nearest folders. Palette commands have their own icons. Markdown preview
  shows GitHub alerts as a heading. `-vk --files DIR` opens the file manager
  on that folder. Storage, Studio, Sound player, Input and Inspector labels
  no longer overlap or end in dots at 1440x900.

- **Long game sessions:** the game runs without garbage collection, so what it
  allocates each frame stays. Animation poses, shaped text, world lines,
  resting props, distant turrets and HUD colours now reuse their storage;
  distance fields and sound clips load without a second copy. If private
  memory keeps growing, the viewer turns collection on after a third of
  the memory guard's limit, clamped to 128–512 MiB. Isolated loading spikes
  are excluded. Set `NY_RENDER_GC_GROWTH_MB=0` to disable this trigger.
  `NY_RENDER_GC=1` now really turns collection on from the start.

- **Weapon holds and arms:** the support hand sits on the left of the long
  guns (palm 12-15 mm left of centre; it was 4 mm to the right) and no finger
  rises over the sights (highest fingertip 24 mm above the guard
  centre, was 55 mm). The firing elbow may hang under the shoulder line and
  keeps its side through a turn, so the firing finger stays on its seat:
  third-person frames more than 5 mm off fell from 117 to 1 on the Relay, 73
  to 0 on the FAL and 48 to 4 on the AK-12. Probe `weapon_motion` checks the
  palm side, fingertip height and trigger finger.

- **Weapon postures:** the pistol's support hand comes in from its own
  shoulder, so the aimed first-person arms form a triangle (left elbow 21 cm
  left of the eye; it was 4 cm to the right, under the gun). Support elbows
  hang lower. Seen from outside, a rested pistol is held close with bent
  elbows, a rested rifle keeps its stock at the shoulder with the muzzle
  low, and the head leans to an aimed stock. A rested rifle stays at low
  ready when the view drops to the floor.

- **Arms on a weapon:** each elbow now scores its whole circle around the
  shoulder-to-wrist line and walks to the best place, instead of picking afresh
  every frame. The aimed Relay and AK-12 support forearms no longer fold under
  the gun in first person (elbow 20 cm outside the hand; it was 17 and
  16 cm across it). Over 276 look-down sweeps (five weapons, both views, lean,
  crouch, cuts) the largest elbow step fell from 456 to 126 mm a frame, and on
  guns to about 6 cm; the deepest third-person torso contact from 102 to 38 mm;
  the largest palm slip from 34 to 4 mm. Aimed third-person support elbows hang
  26, 13 and 17 degrees under the shoulder (Relay, FAL, AK-12; they were
  11-14). A left lean carries the weapon 16 cm instead of 34 cm, clear of the
  ribs. Probe `weapon_motion` checks the elbow side and step.

- **Free flight without auto-levelling:** the wings keep any bank, upside
  down included, until you roll back. Held **S** or a steady mouse pull goes
  over the top, and the view follows the nose through vertical instead of
  stopping at 85 degrees. Probe `surface-flight` flies held banks and both
  loops. The held gun or sword turns with the body; it was placed from the
  world's up and swung up to 0.5 m across the first-person view. Probe
  `player-flight-pose` checks the gun and both arms at six attitudes.

- **Moving crawl:** the planted palm stays on the floor again through a full
  stroke; the longer resting reach had put it past the arm's length.

- **Weapon grips:** all five weapons use authored hand poses instead of the
  finger solver, which had bent every thumb back to its limit. The pistol is
  held with both wrists slanted behind the grip and both thumbs forward on the
  left. A hand spec may carry a `"pose"` (place, turn, finger bends). Probe
  `weapon_grip_clear` finds no finger in the metal on any weapon, and checks
  that the same fingers closed 25 degrees further are caught.

- **OpenGL runs Vulkan's own shaders:** surfaces are lit by `lit.frag.glsl`
  and the island by `meadow.glsl`, adapted when they load
  (`backend/gl/lit.ny`, `backend/gl/meadow.ny`). `NY_GL_LIT=0` brings back the
  smaller `compat.frag.glsl` described below.

- **OpenGL island light:** ground, grass and tree crowns near the player had
  no probe light on OpenGL: 4,760 of the 8,000 probes stayed empty because `%`
  of a negative column is undefined in GLSL. The columns wrap by floor now
  and all 8,000 fill. The island also uses the scene's own sun direction.
  Mean difference to Vulkan over the eight island test views, software
  renderers, 0-255 scale: 13.99 before, 3.85 after. The rest is edge
  smoothing: with FXAA on both, three of those views differ by 0.47 to 1.15.

- **Black specks in the grass:** on both backends the blade kind, 1.0 after
  interpolation, could round down to 0 and leave a black pixel. In the
  looking-down test view they fell from 4.8% of the image to 0 on Vulkan and
  from 8.0% to under 0.01% on OpenGL. Probe `ui/gl-meadow`.

- **Seamless world gates:** you can stop inside the Lab/Terrain gate without
  bouncing between worlds. Your body and weapon are cut at the plane and the
  other half comes out of the paired gate, in first and third person, on
  Vulkan and OpenGL. Crossing no longer flashes the wrong world, drops the
  ground or resets the weapon hold and sway.

- **Portals on OpenGL:** a view through a portal keeps the main view's lights
  and no longer moves the arch's shadow. The `worlds` station differs from
  Vulkan by 0.51 (was 6.25). Over all 30 lab stations the mean is 1.27, from
  4.92 at the first full lap.

- **Repeatable captures:** `NY_WIND_TIME` pins the clouds along with the wind
  and the swell, and the OpenGL sky counts pixel rows from the top like
  Vulkan, so the cloud grain matches.

- **Water tank:** the museum pool's water no longer flickers against the
  deck; its underside lay in the same plane.

- **OpenGL lit shading, sky and exposure match Vulkan:** the GL lit shader
  (`etc/assets/shaders/compat.frag.glsl`) now runs `lit.frag`'s model:
  GGX with height-correlated Smith, Schlick Fresnel, the split-sum
  environment BRDF with energy compensation, the lat-long environment probe
  (`set_env_tex` / `set_env_spec_tex` now reach GL, same mip choice), the
  one-bounce sun fill, overcast and buried-hall sky fill, AO on indirect
  light only, Vulkan point/spot falloff and the default key light. Both
  backends grade through the shared `display.glsl` (exposure stops, PBR
  Neutral / ACES / AgX, dither; the scene block is skipped under
  `NY_GL_COMPAT`). New `postfx.sun_key` gives GL the same daylight key,
  sky fill and exposure lift as the Vulkan pass. The GL sky runs Vulkan's
  `heavens()` (ray-marched clouds from the same noise sheet, sun disc, moon)
  through the same display transform, and the opt-in `NYTRIX_VK_FOG_*` fog
  applies on GL too. Probe `ui/gl-lit-parity.nshape`.

- **OpenGL bloom, screen GI, screen reflections, FXAA and DOF match Vulkan:**
  new `core/os/render/backend/gl/screen.ny` is the GL twin of Vulkan geometry
  pass 2: one view prepass (emissive bloom energy, mipmapped, plus window
  depth) per lit frame, also read by GL contact AO. New
  `etc/assets/shaders/glscreen.glsl` (in `compat.frag.glsl`) ports
  `glowRadiance`, the `screenLight` colour gather and `reflectSceneLinear`,
  reading last frame's scene through an exact PBR Neutral inverse, with radii
  in the viewer unit scale as `scene.params.x`. New `gl/post.ny` ports
  `effects/fxaa.ny` (also the TAA fallback) and `effects/dof.ny` (autofocus,
  32-tap gather) as fragment passes, run from `_finish_scene_aa`. GL now takes
  64 lights (was 16) with the Vulkan peak-128 light exposure. Radiance ladder
  (`--studio --museum --camera 44`) vs Vulkan: pixels off by more than 8 drop
  from 12.3% to 6.2%. `NY_GL_VIEW_PREPASS/BLOOM/BOUNCE/SSR=0` isolate terms.
  Probe `ui/glvk-gi-parity.nshape` checks bloom energy, depth to clip W,
  screen rays, the Neutral inverse and y-up FXAA against Vulkan on the CPU.

- **OpenGL sun cascades and contact AO match Vulkan:** the GL backend
  (`core/os/render/backend/gl/shadow.ny`) now draws the same three
  `cascades.plan` tiles as Vulkan (new shared `cascades.fit_sun`, square
  texels, 1/16-octave snapping, 160 m far tile, first-person near split) into
  one depth atlas with the Vulkan crack fill, no raster bias, and the player
  and portal casters (`game.draw_shadow`) in the near and middle tiles. The
  cascade shading (normal offset, bias, receiver slope, PCSS filter, split
  blend) moved to the shared `etc/assets/shaders/suncascade.glsl`, used by
  `lit.frag.glsl` and `compat.frag.glsl`. GL also shades SSAO/HBAO/GTAO
  contact AO from the view prepass depth, as `lit.frag` does. New probe
  `ui/glvk-shadow-parity.nshape` rasterises a box over a floor into each
  tile both ways and requires identical shadow masks.

- **Web/Wasm standalone Museum, runtime & Asyncify:** fixed Wasm runtime
  correctness in `etc/assets/website/wasm/wasm.js`: `rt_file_exists_raw`
  (`assetPath` instead of double-decoding JS strings), `virtualBytes` missing
  asset `null` return, raw vs boxed reads in `tbufReadRawValue`, `bytes`/`tuple`
  lengths in `rawLen`/`runtimeCstrLen`, binary-string preservation,
  `rt_any_collection_remove_raw`, dynamic buffer reallocation in
  `ensureTbufCapacity`, in-memory `ephemeralVfs` for cache/large blobs,
  `rt_tbuf_tag`/`rt_tbuf_pop_*`, and full native 32-byte `RT_NATIVE_TBUF_HEADER`
  synchronization (`ny.tbufAlloc`/`tbufWriteHeader`/`tbufSyncCount`) so direct
  Wasm `nyr_emit_native_list_pop_raw` stays coherent with JS. Optimized the
  browser runtime with zero-getter cached Wasm memory views, a flat `Uint8Array`
  bitset replacing the `managedObjects` `Set`, static C-string interning and
  reverse lookup (`ny.text`), persistent WebGL2 VBO/IBO caching (with 4-sample
  hashing; `0 B/frame` re-uploaded on static meshes vs `190.7 MB/frame`), a
  per-draw `normalMatrix` uniform with a minimal depth-only vertex shader
  (`depthVS`, fixing `INVALID_OPERATION` depth-pass warnings), `1024×1024`
  shadow maps on software renderers, and fast `ny_web_3d_matrix` reads. Added
  an Asyncify leaf removelist (`math`/`str`/`mem`/`geometry`) in `./make`
  (`mus/app.wasm`: `8,999,441 B`) and packed `--assets etc/assets/themes
  --preload-all` for `input-touch` in `./make web-test`. With the cached
  `build/cache/museum/lab-046e25714a4ad911.glb` packed into `assets.data`
  (`44 MB`, 131 assets), the full shadow-mapped 3D Museum renders interactively
  with `errors: []` in headless SwiftShader Chromium: desktop
  `first_frame_ms` `33.0 s → 6.1 s`,
  `frame_ms` mean `1056.9 → 495.3 ms` (`p50: 549.9 ms`), JS heap
  `707.8 → 172.1 MB`, `lit: 0.9999`, `colours: 1337`; mobile (`390×844 dpr2
  touch cpu/4`) `first_frame_ms` `>60 s → 23.7 s`, `frame_ms` mean
  `1218.4 ms`, `touch_frames: 11`, JS heap `157.1 MB`, `lit: 0.8215`,
  `colours: 1001`. Every headless `web-test` fixture passes (Pong, audio, VFS,
  time, fetch, clipboard, websocket, `renderer-3d-wasm-bare`, `input-pointer`,
  `input-touch`, `input-gamepad`, `renderer-framebuffer`,
  `renderer-2d-texture`).

- **WebGL2 GPU rendering overhaul (`etc/assets/website/wasm/wasm.js`, `make`):**
  compacted vertex buffers to 36 B (`-44%` VRAM/fetch) with local AABBs, added
  dedicated per-mesh `depthVao`/`colorVao` VAOs, deduplicated identical opaque
  draws between depth prepass and color pass (`2,058 → 1,047` cmds), added
  frustum culling on color and shadow passes (`1,047 → 775` color draws), split
  static vs dynamic shadow FBOs with `gl.blitFramebuffer` (`1` dynamic mesh /
  `0.28%` of casters per frame), added software-renderer 4-tap PCF vs hardware
  PCSS (`fastShadow`), opaque draw sorting with translucent-after-opaque order
  (initializing vertex color attrib 1 to white), and zero-copy `gl.clearColor`
  for solid surfaces. Moved procedural `gateWindow()` inline under
  `#ifdef NY_SCENE` so `make` no longer splices Vulkan-only `portal.glsl`.
  Verified `renderer-3d-wasm-bare` `ok: true` (`first_frame_ms: 570.6`,
  `errors: []`); Museum desktop `frame_ms.mean: 419.63 ms` (`p50: 466.6 ms`,
  `first_frame_ms: 6202.6 ms`, JS heap `150.4 MB`, `colours: 2741`,
  `errors: []`); Museum mobile `first_frame_ms: 23196.0 ms` (`frame_ms.mean:
  1034.8 ms`, `touch_frames: 10`, `errors: []`). *(Visual note: mobile
  `390×844` capture shows a black band above the horizon line in the top ~15%.)*

- **Rendering gallery doorways:** every walkway into the gallery now meets an
  open door. The north walk ran into the back of the Surface backdrop; the
  backdrop and its samples move 6.5 m west, so you now enter between the
  Surface and Motion backdrops. The south walk ran into Wing C's wall, so it
  now enters through the gap between the Thickness and Transmission panels,
  beside the 02 sign. The east walk at z 8 lines up with the gap between the
  plinths (z 7.4). `museum-plan` checks that each door has 1.6 m of clear
  width.

- **Breakable wall rebuild test:** `wall-debris` now checks that the wall
  stays down while the player stands in the opening, then stands again whole
  and stops rounds once the player steps clear.

- **Museum review in play (lavapipe captures):** the wing displays, north-row
  spacing, keypad door prompt, vault door, parkour yard, third-person
  camera, gallery fighters and active ragdoll (skinned, not in T-pose),
  statues, the range wall break and the target silhouette boards behind it,
  and the editor's Map and saved views panel all check out. The Blender
  `.py` asset scripts stay in Python; the agent tools were already ported to
  `drive.ny`.

- **OpenGL parity:** the software GL path samples with Vulkan's
  conventions: texel centres, repeat and mirror wrap across seams. Clears
  replace alpha, cube maps are rejected by 2D updates, and texture handles
  release their pixels exactly once.

### Fixed

- **List length after a call:** a list passed to a compiled function that
  appended to it could keep reporting its old length in the caller. The
  length is now read again after the call. Probe
  `compiler/list-length-after-call.nshape`.
- **Arms on a square rig:** ragdoll and IK elbows that start straight out to
  the side fold about the vertical axis, a zipline rider with short arms is
  lifted to the grip, and the firing elbow rises sooner when a rifle points
  at the floor, so the finger stays on the trigger.

- **Top-level call-initialized container snapshots:** `def x = mod.fn(...)` returning `dict` or `list` (parsed as `NY_E_MEMCALL` or `NY_E_CALL`) now registers a global storage cell when read across functions, preventing re-evaluation against mutated inputs (checked in native `-O0`, native `-O2`, and JIT).
- **Explicit raw-integer global calls (`pidigits`):** `nyr_expr_is_raw_int` (`src/code/lang/ny/lower/lower.c`) now recognizes explicit `"int"` / `"i64"` return types on `e->semantic.canonical_callee_stmt` so `mut n = i64buf_load(p, 8)` stays unboxed across store and load lowering instead of getting tagged by `rt_tag` and triggering an out-of-range loop bound (`pidigits` now prints `checksum= 5028841971` at `-O0` and `-O3`, fixing the `fail` in `./make bench`).
- **Qualified module globals vs attached properties:** guarded `nyr_namespace_function_value` and attached-property dispatch with `nyr_resolve_qualified_module_member_expr` so `z.first`/`z.keys` resolve to module globals instead of `core.any.*`, and checked explicit dict-literal fields before `NY_SEM_CALL_DIRECT_ATTACHED` dispatch so shadowed dicts retain field access while `{"one":1}.keys` keeps its property behavior (`qualified-module-global-attached-name.nshape` passes cold `-O0` and `-O2`, printing `QUALIFIED-MODULE-GLOBAL-ATTACHED-OK`). Note: `core/os/sound/daw/rack.ny` still keeps `_rack_slot_words=8352` because removing it fails `core_bc` with `[E2001] undefined symbol 'stride'` (separate intra-module resolver bug).
- **Files manager sidebar:** `etc/labs/tests/code/probes/ui/files-manager-optimization.nshape` passes cold `-O0`, `-O1`, and `-O2` (`FILES-MANAGER-OPT-OK`).

- **Module variables and names (compiler):** three silent errors are fixed.
  A local initialized from a module variable (`def int n=_count`) became an
  alias of another module's private function of the same name, and the wrong
  number reached lists: the editor recorded about half of the rectangles in
  each draw segment, so menu backgrounds, selection bars and focus outlines
  went missing. Lists, dicts and strings declared in a module-level
  `#linux { ... }` block started empty, in the program and in imported
  modules. `use "./x.ny" as y` inside an imported module did not resolve
  `y.f()`. A module loaded by path no longer reports itself as an unused
  import. Test: `lang/modules/use/module-globals-and-name-clash`.

- **Module variables of type `any` (compiler):** `mut any cache = 0` in an
  imported module, later set to a dict, silently lost every `cache[k] = v`,
  and `cache + 1` calculated with the tagged word. The declaration is now
  found under its qualified name.

- **Global list reads (compiler):** with `def list sizes = [7, 5]`, reading
  `sizes[1]` inside a function gave 2 instead of 5, and every odd integer was
  wrong the same way. Comparing `load8/16/32/64` with a list element had the
  same fault at the top level. Both now use one value format.

- **Floats from untyped lists (compiler):** `min`, `max`, `abs`, `clamp` and
  `lerp` on elements of a plain list dropped the fraction (`max(q[0], 1)` with
  78.5 gave 78), and a computed float inside a list literal, such as
  `[(a + b) * 0.5]`, could be stored as a value near zero. `list<int>`
  literals built from untyped elements and integer `lerp` read back wrong too.

- **Scene grid:** the sky is drawn before the empty scene's grid. The grid was
  black on Vulkan and invisible on OpenGL.

- **Scoped view on OpenGL:** aiming the scoped rifle magnifies only the image
  inside the lens, as on Vulkan. The entire screen was zoomed before.

- **On-screen hints** expire in real time, so the keypad hint no longer stays
  up in slow motion.

- **Silent game sounds:** shots, reloads, jumps, impacts, damage and most
  other action sounds never played, because the per-frame hook received an
  empty player. The same fault hid the ground material from footsteps. The
  hooks have unique names now; a headless run that traced no sounds before
  traces them for the pistol, rifles, katana, reload, jump and grenade.

- Weapon part notices show only for refusals and unlocks, and every notice
  times out whatever is held (one could stay on screen for good).

- **Startup crash fixed:** the native x86-64 backend folded `x << 3` into an
  address after the register holding `x` had been handed to the base pointer.
  The font rasterizer hit it, so the engine died with signal 11 before its
  first frame. The fold now checks that the index is still readable on that
  path. Probe `compiler/scaled-index-dead-path` fails on the old compiler. The
  inline mutex path also sign-extends the 32-bit result of its pthread call.

- **Function values keep their call layout:** a function stored in a dict or
  list was taken for another module's variable when an imported module had one
  of the same name (`_frame`, `_start`), and calls through it received shifted
  arguments. The current file's own function now wins. This was the cause of
  the silent game sounds above. Probe `use/function-value-name-clash`.

- **Imported zero-argument functions:** a call such as `clear()` is no longer
  refused when another function of that name needs arguments.

- **Compiler & runtime fixes (DAW, nav, `core_bc`):** fixed cross-module
  initializer lowering in `src/code/lang/ny/lower/parts/expr.h` to save/restore
  `b->module_name` and `b->current_fn_name` around lowering another module's
  initializer (restoring `def int stride=8352` and `keys=first+stride*slots*channels`
  in `core/os/sound/daw/rack.ny` for `core_bc`), and routed tagged lowered
  values to `rt_tbuf_append_tagged` even when `nyr_expr_is_raw_dynamic_read`
  returns true (restoring `else { route = route.append(nodes[at]) }` in
  `core/math/nav/hpa.ny`). Restored `[0,5,6][i]` in
  `core/os/render/viewer/daw/drops.ny` (`DAW-DEVICES-OK` at `-O0`/`-O2`).
  Verified `daw.nshape` shadowing does not regress (1.02× active), `addr.symbol`
  / `daw_compact_shell` passes, and `core_bc` builds cleanly.

### Performance

- **Cold AOT compilation:** `nyr_debug_fingerprint` caches consecutive
  `debug.file`/`symbol` hashes and restricts call-arg metadata hashing to
  `NYIR_CALL` (`util.c`); DWARF line and `.rela.text` buffers are pre-reserved
  with a relocation symbol cache and direct `Elf64_Rela` writes (`format.c`);
  `color_segments` fuses active scans (`regalloc.c`); largest-first scheduling,
  fast `len`/`next_value` checks, parallel `small_clones`, `skip_prefix`, and
  gated tracing reduce pass overhead; `nyr_get_verify_each_pass()` gates
  `nyr_ir_verify()` in `nyr_mach_lower_nir`; `object64.c` pre-reserves
  `code`/`debug_lines`, batches relocation copies and deduplicates consecutive
  `(file, line)` entries. Cold `editor.ny` (`ny-full -O2`, 16,986 functions /
  5.65M NYIR instructions) builds in 19.886 s; debug line construction 0.109 s
  (−73%), bundle-encode merge 0.435 s (−42%), function-post-inline-opt 1.157 s
  (−15%).
- **Pass pipeline and Vulkan cache:** `timed_pass()` detects pass changes with
  function pointers and 11 `*_with_changes` wrappers report exact changes;
  `devirtualize`, `irce`, SROA, `tbuf_*`, `polyhedral_nest`, `block_layout` and
  `vec_fma_fuse` have early-outs and gating; hot `getenv()` controls are cached
  and `a.vreg_offsets` is reused in `regalloc_verify_mode`. Instrumented
  `editor.ny` shows 52.1% known no-op passes, with `mem2reg` −20.4%,
  `memory_ssa_forward` −13.6%, `tbuf_private_object` −25.5%, duplicate
  `*_sroa`/`store_sink` entries eliminated (~3.45 s CPU). Vulkan raises the
  SPIR-V disk cache cap to 1 MiB, loads/saves a disk-backed `VkPipelineCache`,
  and trims the `NY_LIT_FAST` environment by 10.3%.
- **x86-64 AVX2/FMA:** `vmovapd` replaces fallback `vmovdqa` copies;
  `mach_ymm_vfmadd231_addr()` folds memory operands into FMA and
  `flags_sz_vreg` propagates after `BLSR`/`BLSI`. Full `./make bench`
  (`NYTRIX_STENCIL_CACHE=0`, 109 floor-adjusted fixtures, 10/10 class gates):
  `C ≥ 1 ms` geomean NYR/C 0.38× (LLVM/C 0.41×, NYR/LLVM 0.91×); overall
  floor-adjusted NYR/C 0.52×, NYR/GCC 0.52×, NYR/LLVM 0.90×. `pidigits` and
  `fibonacci` pass. Head-to-head `-O3` spot checks: `records` 20.65 ms,
  `graph-bfs` 9.55 ms, `sieve` 3.31–3.37 ms, `linpack` 0.113 ms, `dgemm`
  0.025 ms, `fhourstones` 1.152 ms, `nqueens` 20.586 ms.
- **Viewer and renderer frame path:** O(1) `_matrices_ready` guard in
  `ensure_matrices()`; reusable `__gallery_overrides`, cached exhibit metadata
  and in-place `drill["wrist"]` in `update_player_skin()`; skinned GPU mesh
  tasks in the depth prepass; hoisted foot trig; reused HUD RGBA lists, cached
  `_empty_d`/`NY_SHOW_FPS`, removed redundant matrix multiply; `postfx.ny`
  uses a full-cascade static shadow cache with movement and idle refresh
  controls. Added the zero-allocation SoA `ultra-fps-demo.ny` render-loop
  benchmark (64 dynamic objects, frustum culling, distance-LOD buckets):
  0.000859 ms/frame (~1.16M FPS, 0 allocations).
- **`fork-lower`, list append and rendering batches:** `fork-lower` threshold
  lowered to 128 with worker tiers (4/8/16/32 workers), loop-weighted work
  estimates, adaptive tail stealing and smaller shared state;
  `museum-throughput.ny` (2,108 functions) compiles in 3.944 s vs 5.322 s
  serial. Safe inline scalar list append is enabled by default (live count from
  `list-24`, guards for `list != 0` and `elem_size == 8`, opt-out
  `NYTRIX_DISABLE_NATIVE_LIST_APPEND_FAST=1`); benchmark results: `list`
  3.931→0.881 ms, `list-any-append` 3.976→1.76 ms, `radix-tree` 4.763→1.97 ms,
  `records` 21.56→13.3 ms. Full 109-fixture `./make bench`: `C ≥ 1 ms` NYR/C
  0.37×, NYR/GCC 0.43×, LLVM/C 0.42×, NYR/LLVM 0.88×; floor-adjusted
  0.50×/0.51×/0.89×. `museum-throughput.ny` drops from 1974.66 to 298.89 ms
  build time with 0 allocations across 4 cycles. Added LCD glyph batching,
  streaming/text fast paths, zero-alloc `M_VP` reuse, sky-only hoist, static
  depth prepass caching, and default Meadow GPU compute blade/tree/boulder
  culling; batched 2D rect draws in `breakout.ny` and `pong.ny`.
- **x86-64 backend and strength reduction:** `strength_reduce.c` folds nested
  modulo, extends bounded unsigned magic div/mod, and adds cycle-safe signed
  magic div/mod with `sr_recover_signed_abs_max`; `object64.c`/`machine.c`
  extend frame-base SIB folding and rotate read-only loop loads, lower modulo
  by constants to `imul`, and add `mach_emit_chained_early_exit`;
  `fp_color_limit = 4` removes YMM spills in mixed scalar-FP/AVX2 functions.
  Results: `knucleotide` 0.680→0.417 ms, `havlak` folds `next_[cur]` and `%`
  constants, `spectral` 0.081→0.048 ms, `nqueens` 20.1 ms. Full 110-fixture
  `-O3` sweep: 110/110 checksums pass, NYR/C 0.53× overall, NYR/LLVM 0.92×.
- **Compile time, pruning and Wasm:** `nyr_fork_lower_functions` pre-warms lazy
  lowering indexes before fork; `nyr_prune_keep_all` allows dead-function
  pruning on standalone executables while preserving symbols for
  libraries/objects; lazy hash-set caching and O(L) private-global grouping
  reduce early lowering and cold build time (`read.ny` 0.94→0.673 s).
  `clean_pass_mask` skips unchanged passes across 28 `*_with_changes` passes
  (kill switch `NYTRIX_NO_CLEAN_PASS_SKIP=1`), and `if_convert.c` has a fast
  exit: cold `read.ny` −23% wall, `web.ny` −7.5% wall. Exact change tracking in
  `dce`/`copy_prop` raises known no-ops (`copy_prop` 6.17×) and reduces pass
  calls. Wasm prelude leaves replace six env imports; the Asyncify removal list
  matches 574 pure functions; Vulkan/EGL/GLX externs get web stubs, removing
  `vk*`, `egl*`, `glX*` and `wl_*` imports. Rebuilt Museum `app.wasm` is
  10,567,858 B raw / 2,951,803 B gzip9; headless SwiftShader desktop
  `frame_ms` mean improves from 558 to 302.6 ms, and mobile `first_frame_ms`
  from 23,196 to 1,032.4 ms.
- **Wasm duel and native gaps:** `sha256_block` uses a 16-slot ring buffer with
  4× round unrolling and streamlined bitwise ops; geomean NYR/C improves to
  0.87× (faster than Clang -O3 on four workloads; `sha256_4mb` 21.016 ms),
  `ny_o3.wasm` is 13,853 B raw / 6,634 B gzip, and a 2-function freestanding
  build is 79 B. Lexer/parser fast paths, stdlib module skips, pointer-equality
  fast paths and cached hot `getenv()` improve parse time (`fib` Core parse
  149–152→82.8 ms, cold total 292–314→194 ms). Native x86-64 adds guarded
  `pthread_mutex_lock`/`unlock` emission and `CMP+SELECT` fusion; live
  benchmarks: `thread-ring` 1.55×→1.07× vs Clang, `omnetpp` 1.12×, `havlak`
  0.97×, `knucleotide` 0.92×, `json-parser` 0.93×, `linpack` 114.3 µs.
- **SMT solver, decompiler and final tuning:** proof solver uses a 1024-entry
  4-way set-associative cache, doubled Presburger limits, cached env lookups
  and multi-variable Z3 counterexamples; decompiler proof building uses
  `str.Builder` and expanded summary categories. `pipeline.c` skips
  `devirtualize` when no candidate exists and adds a streamlined `-O2` tier
  for loop-free functions ≤48 instructions (`editor.ny` instrumented wall
  27.667→23.718 s, −14.3%; pass CPU −12.9%). Fixed cross-module `mut bool`
  loads, trailing `{}` dict hints, empty `lettering._solid` contours/metrics
  and `wasm.parent.mkdir` before `--emit-wasm`. Native dead-compare elision
  skips fused compares before zero-byte `BR_IF` fallthrough (110/110 checksums,
  `-O2` NYR/C 0.80× overall / 0.69× ≥1 ms).

### Additional changes

- Native indexing into a direct integer-list literal preserves the raw
  integer scalar ABI in typed call arguments and equality comparisons.
- JIT implicit `main` dispatch only uses a function actually defined in the
  generated module, preventing nested AOT/JIT UI replays from invoking the
  compiler driver's host C `main`.
- Weapon pickup ownership now commits when the hand's lift animation ends,
  after contact with the floor weapon. A pending lift renders the weapon in
  the hand while blocking firing, dropping, switching and another pickup;
  interrupted movement pauses and resumes the lift. The katana uses the same
  timing. Until completion the HUD shows Hands and a "Picking up" progress
  card instead of prematurely displaying owned ammo and a weapon reticle.
  Progress saves do not persist a half-complete pickup.
- The gallery image inspector keeps its exact CPU pixel preview on the mock
  renderer; mock texture handles no longer masquerade as uploaded textures
  and leave the pixel sample path unused.
- Mouse-wheel input reaches the correct scrollable child on the first frame
  after pointer movement; popup windows stop background scrolling. Replayed
  native wheel counters no longer duplicate an idle-frame delta.
- Hi-Z group certificates now snapshot their scalar signature. Mutating a
  caller's scene-signature list after certification can no longer make stale
  occlusion depth appear valid; unchanged independent signatures still reuse
  the same certificate.
- Native calls to user-defined `items` and `dict_items` preserve their module
  functions even when the argument is a dictionary. The dictionary intrinsic
  no longer steals a same-named source call, restoring qualified DAW selection
  counts without changing the standard library operation.
- Physics settling skips convex-mesh triangles that cannot intersect a body's
  swept bounds, and a sphere cast with a definite solid start returns once
  the earliest hit is known. Focused checksum and allocation tests preserve
  contact results and keep the step allocation-free.
- Museum gallery animation now reuses the stable changed-node list for
  unchanged skeletal IDs, reducing synthetic CPU pose preparation work while
  retaining the indexed depth/shadow deformation path.
- Scene loading tags its scene-owned drawable parts in place without building
  a second list of the same dictionaries. On a 1,011-part CPU fixture this
  cuts the `post_parts` stage by roughly 0.3 ms; total scene-entry latency
  remains dominated by other preparation and upload stages.
- The meadow shader rejects complete off-range grass cells before terrain,
  flower and lighting evaluations.
- The editor's DAW browser now calls its imported browser module in native
  AOT builds; a local picker-state variable previously shadowed that module
  and produced an undefined draw symbol at link time.

- The pause menu has an Options page with Display, Graphics, Controls,
  Audio and Gameplay tabs. Q/E, Page Up/Down, Tab, LB/RB or a click
  switch tabs. Every setting applies at once and is saved to
  `museum-options.txt` as `opt.<id>` lines, but only when it differs
  from its default. A dot marks a setting you have changed, and
  "Reset to defaults" (with a confirmation) restores the current tab.
  Display: window mode, VSync (the swapchain is rebuilt while running),
  frame-rate limit, field of view, frame-rate counter, F3 overlay and
  menu animation. Graphics: a Low/Medium/High/Ultra quality preset,
  shadows (off, single map, cascaded, cascaded VSM), shadow softness,
  ambient occlusion, global illumination, reflections, FXAA or TAA,
  bloom, depth of field, effects density, tone mapping, brightness, time
  of day and day-cycle speed. Controls: mouse sensitivity, vertical
  sensitivity, invert mouse Y, controller look speed, stick dead zone,
  invert controller Y, vibration, adaptive triggers, key bindings and
  the controls guide. Audio: master, ambience and effects volume.
  Gameplay: starting camera (first or third person), camera shake (the
  recoil kick), the speed widening of the view, HUD sway, speed lines,
  crosshair, compass and whether sentries fire. Each row shows a short
  description. Older options files still load.
- Game keys: F1 now opens the editor (it was F4), and F4 is unbound. The
  controls guide no longer has a hotkey; open it from the pause menu
  (Controls). Escape closes it.
- The player's sun shadow follows the animated body again. The body is
  skinned by the mesh task shader in the colour pass, which the shadow
  cascades cannot use; they drew the CPU vertex stream, which stopped
  updating once the task path took over, so the shadow stayed behind at an
  old pose and place while the rifle and head shadows moved with the
  player. Such passes now deform this frame's pose themselves, once.
- Sun shadows are sharper and no longer stair-stepped. Every cascade
  texel is square (a square crop stretched over a 16:9 tile made one axis
  1.8 times coarser), the texel size changes in 1/16-octave steps so turning
  the camera no longer makes edges crawl, the far cascade is full size and
  covers the view out to 160 m instead of the whole island (one texel was
  over a metre), and the filter is a 4x4 cubic B-spline instead of a 3x3
  quadratic. The first cascade ends at 4.5 m in first person (was 3.25 m,
  which left a row of props a few steps away in the 4 cm middle tile) and
  at 5 m for the chase camera (was 6 m).
- Shadow artefacts on the lab's dominoes and bowl are gone. Receivers look
  their shadow up a texel or two off the surface, more at grazing light,
  which removes the acne bands on curved surfaces and dotted lines on slab
  faces. The cascade copy closes one-texel cracks between separately built
  faces of a caster, which drew dashed light lines across floor shadows.
  Ambient occlusion ignores taps within about 8 degrees of the receiver's
  own plane, which drew dark dots along flat faces.
- Shadow edges no longer trace the shadow map's texel staircase. The
  filter is a 6x6 Gaussian (sigma 0.85 texel) instead of the 4x4 cubic
  B-spline, which still stepped along shallow edges such as the player's
  shoulders on the bowl. Receivers are lifted less off their surface under
  steep light (0.35 instead of 0.6 texel), which kept leaning slabs from
  looking detached from the floor.
- The rifle support hand wraps the handguard. The Mk18 and FAL palms sat
  beside it with the fingers straight along the barrel; they now sit under
  it with the fingers round the far side (hold sheet: no clips). A hold spec
  can give its own `frame` for a handguard the default key does not fit.
  The support thumb now lies along the near side instead of sticking out
  (a spec's `thumb` aims it, weighed above the default thumb aim).
- Seen from outside, a weapon at rest stops following the view 30 degrees
  above the horizon. Looking straight up (the front camera raised over the
  head) held the pistol at arm's length pointing at the sky, which read as
  a knot of arms from above. Aiming or firing still raises the muzzle.

- DAW clips edit like Ableton in Session and Arrangement. Click selects,
  Shift+click selects a rectangle, Ctrl+click adds or removes a clip, and
  dragging from an empty cell draws a selection box. Ctrl+C/X/V copy, cut
  and paste the selection with its layout. Ctrl+D duplicates clips into the
  next free slot (Session) or repeats the selected bars (Arrangement).
  Delete clears, Ctrl+A selects all clips, Escape deselects, the arrow keys
  move the focus, Shift+arrows extend and Alt+arrows nudge clips. Dragging
  a clip moves it (or the whole selection); Ctrl or Alt while dragging
  copies. Each action is one undo step. In the Arrangement, Delete now
  clears the clip and Ctrl+Delete removes the bar.
- The Arrangement has a clip launcher docked beside the timeline (Clips
  toggle). It launches patterns and scenes at the next bar, and patterns
  drag between the launcher and the timeline.
- The Arrangement has a docked editor below the timeline: Notes (the piano
  roll for the selected clip), Devices (the track's chain) or Generate
  (patterns and arpeggios in one panel). Hide gives the room back to the
  timeline. The note editor takes the keyboard after a click in it; a clip
  click gives it back to the clips.
- The piano roll plays the note you draw, select, move or transpose, and
  the key you click (Listen toggle). Clicking a key selects every note in
  its row, Ctrl+click adds or removes a note, and Ctrl/Alt+drag copies
  the selected notes.
- GUI pointer gestures now see the keyboard modifiers of the latest key or
  mouse event (`gui.input_mods()`).
- DAW: five new inserts. Shaper draws or picks a tempo-synced or
  audio-triggered curve (pump, gate, trance gate, half speed, stutter, tape
  stop, ramps, sine, chop or 16 painted steps) and sends it to volume,
  filter, pan, width, crush, drive, time (playhead drag) or noise, on the
  full signal or one band. Spectral duck carves nine octave bands of a
  track by the level of the same bands on a chosen track. Also Pitch shift
  (±12 semitones), Retro sampler (8-bit, aliasing hold rate, dark output
  filter) and Clipper. Existing effect IDs are unchanged.
- DAW: 27 more drag-and-drop chains in preset banks: Tracker, Breakcore
  (amen mangle, tape stop, glitch stretch...), Lush (shimmer wash, cloud
  pad, endless...) and Pump & space (sidechain pump, trance gate, make
  space, kick duck...). Chains may now hold one to four tuned processors.

- The editor's Markdown preview shows a README's standalone `<img>` tag
  (for example the SVG logo) as the image, at the tag's `width`
  (`![alt|150](src)` also works). Blank lines around hidden HTML comments
  no longer leave a tall empty band.
- Nytrix code blocks (```` ```ny ````) in the Markdown preview have a Run
  button. It runs the block as a file next to the document, so relative
  `use` works, and shows the output in the run buffer.
- A function that ended in a loop returned the value of the statement
  before the loop. When that was a float, a bare `return` elsewhere in
  the function failed native verification ("function return ABI
  differs"). A loop now leaves no value.
- DAW: arrangement cells copy their pattern by drag, like the launch
  grid, and dropping a device on the Voice tab copies it there.
- `editor --engine --studio --museum` stays a scripted engine launch
  instead of opening an empty editor scene.
- The lab’s stone gate leads to Terrain. The separate Physics Chamber
  scene (`museum:chamber`, `museum chamber`) is removed: the lab holds
  every station. Its calibrated stair now stands in the lab east of the
  spawn grid (station `treads`), the contact bay's box stack collides as
  true boxes, and the physics probes (ragdoll drop, IK grounding, thin
  wall, hollow shapes, replay) run against `museum:lab`.
  `--museum-chamber` is deprecated and opens the lab. Walk
  through or press Use when facing a gate. The return trip places you
  beside the gate you left through. A pulsing rim and a compass rose
  mark each opening. Pause-menu Travel also brings you back to the lab.
- The renderer refreshes cached shadow maps when a pose, scene, surface
  or model transform changes. A moving actor can keep the same mesh
  count while changing the shadow it casts.
- Tap Jump facing the pool rim to climb out. The controller checks for
  room to stand on the lip and keeps the swim transition smooth.
- Rifle sights now use the scope model’s mounting surface and rear
  glass for alignment. Reloading guides the support hand through the
  magazine change and back to the weapon.
- Standard library settings initialized from literal constants now
  start with the declared value. This restores the initial terminal
  font size, OpenGL winding order and audio sample format.

- Threads spawned by programs run in-process (`ny --native-only`, the
  default bench route) start faster. `ny-full` carried 2.5 MB of static
  thread-local storage, which glibc zeroes on every `pthread_create`: the
  1.4 MB runtime-symbol memo in the lowering and the 128 KiB AArch64
  disassembly buffer are now allocated per thread on first use, cutting it
  to 0.9 MB. `thread-ring` under `--native-only`: 3.87 ms to 2.81 ms median
  (21 interleaved runs); AOT binaries are unchanged.
- Gallery and Museum mannequins are drawn in Ny (`geometry/mannequin.ny`,
  15 rigid parts, 3,304 triangles) instead of loading `Mannequin.glb`:
  segmented parts with a satin finish instead of matte, and they take their station paint again through
  per-figure material slabs (`mannequin.draw` `paint`): orange and blue
  sparring partners, the balance ragdoll orange while limp. `NY_GALLERY_KNOCK=1` shoves the ragdoll once for
  headless fall captures.
- Fixed an x86-64 native backend miscompile at `-O2`. An int-to-float
  conversion whose result had no register was computed in XMM0, which is
  also float color 0. It overwrote live floats, so the triangle BSP read
  `float(n)` as its split epsilon and built 3 nodes instead of 129. The
  `engine_spatial_acceleration` and `engine_world_spatial` probes failed as
  a result. The conversion now uses scratch XMM15, as float-to-int already
  did. Its legacy-SSE REX bit now follows the register actually used
  (`mach/arch/x86/object64.c`).
- Voxel scene meshing allocates nothing again. The ray grid's cell walk
  called `core.math.floor(number)`, and boxing the f64 cost one allocation
  on the first traced ray (`voxel/rays.ny`, `engine_voxel_persistence`).
- `ny-test ui-replay --apps engine` runs again. It still opened the removed
  `etc/labs/engine.ny`. It now replays a bare engine host fixture
  (`probes/ui/fixtures/engine-replay.ny`), because `etc/labs/editor.ny
  --engine` also links the editor and the Museum.
- The lab's pendulum wave shows its pendulums again. The hybrid renderer
  copies each clip-driven rigid part's model matrix into its GPU slab, and
  read any 18-entry list at offset 2 (the renderer `[4,4,m00..m15]` layout).
  Animated node matrices use the glTF layout `[m00..m15,"mat4",400]`, so the
  copy came out shifted by two columns and drew the rods and bobs off screen.
  The shadow pass used the right matrices, so only their soft shadows
  reached the backboard, as dark smears with no casters (`render/mod.ny`,
  hybrid rigid sync). The plumb lines on the backboard are now thinner and
  stop at each bob's rest height, so they read as rest marks and not as
  detached wires (`museum/labs.ny`).
- Mouse look works again after the saved options load. A standard library
  global initialized with a negative number (`mut f64 x = -1.0`) read as
  0.0: the startup initializer skipped unary minus as "not cheap". The play
  look multiplier's "unset" base therefore latched 0, so loading
  `museum-options.txt` set look sensitivity to zero. The same bug left the
  default sun azimuth, pitch limit, DOF and scroll sentinels and other
  negative defaults at zero. The look multiplier is now also applied at
  input time instead of rewriting the camera's base sensitivity. Tests
  `stdlib_module_global_init`, `museum_saved_look`.
- Lab walkways no longer flicker against the floor. Play kept the clip
  planes of the last authored bookmark (`compose.add_camera` derives near
  from distance/500 and far from distance*30), so the lab's "Lab Entry"
  lens left the walk camera with a 1 cm near and a 151 m far plane, and
  depth resolution at 40 m fell to about a centimetre, as thin as the walk
  slabs. In play the projection now uses its own 4 cm near and at least a
  1.5 km far plane (`runtime._ui_update_projection`). The overlays also got
  real height: walks are 2.5 cm slabs with tops 1.5 cm over the floor (were
  1 cm), the course and proving pads are 8 mm (tops were 4 mm over their
  slabs, bottoms coplanar), the spawn grid's cross lines sit 12 mm over the
  lines they cross (were 6 mm) and the axis marks 13 mm over those, and the
  range firing line is lifted clear of the lane dividers it crossed.
- Ziplines are faster and smoother (`controller.ny` `_zip`, `traversal.zipline`,
  `ropes.ny`). The hands take the cable on their own when a jump or fall brings
  them within 0.8 m across it, or up to 1.05 m under it while rising (Space
  no longer has to be held); the body then eases in under the bar over 0.22 s
  instead of snapping (largest per-frame camera jump past the ride speed:
  1.2 cm). The ride is gravity along the cable (x1.4) with a fading push-off,
  W to lean in and S to brake, capped at 16 m/s: 11.2 m/s top and 3.5 s over
  a 30 m, 10 degree line (was about 8 m/s, letting go of Space dropped off).
  Riding on after releasing Space; a fresh Space press jumps off (+4.2 m/s up,
  the ride's speed kept), Ctrl drops; the end brakes over 6.5 m to a 4.5 m/s
  let-go with a small hop. Each cable has a drawn trolley with a hand bar
  that stays where it was let go; both hands hold the bar (wrist error under
  1.3 cm), the body hangs under it as a damped pendulum driven by the ride's
  acceleration (tips with it in the shoulder view), and the legs swing, tuck
  forward with speed and flutter; letting go the hands come down over 0.1 s.
  The lab end post now stands beside the line with its arm over it, and the
  low end sits at 3.0 m, so a rider flies on past it instead of hitting it.
  New probe `physics/zipline.nshape`.
- Lab layout: the Basics, Move course, Pool, Grapple and Sand zones are one
  Basics zone (x -20..30.5, z -84..-20, `plan.ny`). The sand bed (a 10 m
  kerbed bed at pad height, `design._lab_sand`) and the grapple gantry now
  stand on the west half of the spawn grid (`plan.SAND_X/Z`, `HOOK_X/Z`,
  read by `sandpit.ny` and the `sand`/`grapple` stations) instead of on two
  outlying pads; the pool and move course keep their geometry. The west
  sand branch and the grapple spur are gone, the west edge walk starts at
  the boulevard, the approach signs are renumbered 01-06 (one per zone),
  and the bronze strip on the move course slab edge is removed.
- `use core.dict`, `use core.math` and every other `use core.X` in the REPL
  crashed. A stdlib global initializer `dict(n)` lowered inside `core.dict`
  called the module's own `fn dict`, which nothing had made reachable; it
  now uses the builtin constructor the initializer check assumed. The REPL
  also binds declarations before handing a module to MCJIT, since mappings
  added later stayed null (`rt_tag`).
- A module whose global initializer calls a private function that nothing
  else uses now links: the initializer runs in the module's `__init__`, but
  its callee was never compiled (`undefined symbol: ny_fn_mm._mk`). Test
  `module_unreferenced_global_initializer_callee`.
- `mut start = ticks()` read back as a pointer or as half its value once a
  function also read `start`. The inlined call produced a raw integer while
  the checker typed it dynamic, so the cell was stored raw and loaded
  tagged; the declaration now boxes it. Test
  `global_inline_raw_intrinsic_initializer`.
- Assigning an integer to a float global (`mut float y = 1.0`, `y = 2`)
  stored integer bits, read back as 9.9e-324. The store now converts to the
  declaration's float type. Test `global_reassign_keeps_float_cell`.
- Reassigning a typed variable checks the declared type: `mut int n = 10`
  then `n = "text"` is now error E1003 instead of storing the string handle
  as an integer (tests in `typed-global-reassign.nshape`). The REPL's
  rejected-submission test expectations were corrected to 11/12.
- GUI windows opened with a dict of options (`{"pinned": true}`) started
  collapsed at `-O1`/`-O2`, so the calendar picker drew nothing. A bool
  local typed `any` can hold tagged words (`a, b = opts.get("x", false),
  ...` stores tagged false), but its loads were marked as range [0, 1], and
  the peephole pass then dropped the tagged-false check. Only raw bool
  slots get that range now (test `widget-calendar`).
- The JPEG decoder rejects a scan that leaves frame components undecoded
  (a truncated file) instead of returning a half-blank image. The truncation
  test now cuts bytes, not UTF-8 code points.
- `app_preferred_zoom` cached its first answer even after the zoom override
  or preference file changed; the cache is now keyed by both.
- Fixed stale UI tests: `render-camera-contract` imports `fitcam`, and the
  sentry and wall-debris tests turn on the halls they stand in.
- A script global could change how a library module's same-named global
  compiled: `mut f64 width` in a script made `def width = 1200` inside the
  files preview specimen module multiply as f64, and the font specimen
  failed to compile (`files_picture_panel`). Float checks on a global now
  use the declaration from the reference's own module first.
- The Win32 drag-and-drop and UI Automation tables referenced their COM
  callbacks through module names left over from the C headers
  (`ole_file_drag._data_qi`, `uia_provider._qi_simple`). The callbacks were
  never compiled, so the COFF builds failed with undefined symbols. They now
  use the local function names (all 8 win32 tests pass).
- Removed the decorative bronze strips from the map (they were merged into
  the `Merged / bronze` batches): the orange borders along the plaza walks,
  the bronze edge on blocks and the yard hazard edges. Functional bronze
  parts (hook rails, rope beam, ledges, slide bars) remain.
- `files_properties` no longer requires a preview cache hit after
  rewriting identical bytes. With multigrain timestamps every rewrite gets
  a new ctime, so the conservative miss is correct; changed bytes still
  never hit.

- Fixed random editor and game crashes from memory corruption. An
  unqualified call to a module's own function could bind to a same-named
  `extern` declared in another module: the files panel's `_poll(s)` called
  the C `poll` from the DAW plugin run loop, which wrote poll results into
  the panel's state. A resolved function now wins unless the extern is
  declared in the caller's own file (test `extern-leaf-private-fn`).
- The native x86-64 backend no longer links a call to a C function against a
  root global with the same name (`fn _c_dup(i32) i32 as "dup"` beside
  `mut dup`). The call targeted the global's data cell.
- Fixed `n /= len` on an f32 local after a call (`mut n = f32le(p)`,
  `to_str(n)`, `n /= len`): the native backend divided the raw f32 bits as
  an f64, so normalized vectors came out slightly off.
- Fixed reads of another module's untyped integer global through an aliased
  import (`use state_a as sa`, then bare `zq_mode`): the boxed value was
  labelled raw, so `0` read back as `1` and arithmetic boxed it twice.
- `__flt_unbox_val(x)` returns its IEEE bits as a raw word in native builds,
  matching `__complex_re_bits`/`__complex_im_bits`; comparing them no longer
  overflows the tag for values such as `2.0`.
- Fixed a use-after-free at `-O2`: the local-free pass dropped a list held
  in a record once the record was last used, even when a list read out of
  it (`rec().get("items", 0)`) was still in use. Only scalar reads of a
  record's elements now let its owned children be freed with it.
- `__list_len` on a typed list now resolves the list handle in native builds;
  after `__list_reserve` moved the storage it read a stale header word.
- `--ny-desugar=ny` no longer fails with "x86-64 ELF object pool allocation
  failed": its worker's address-space cap rose from 2 to 4 GiB, since the
  object writer reserves its whole relocation table up front.
- A top-level `def items = [3, 5, 8]` followed by `items[0] += 7` gave 8
  without the stdlib: the raw slot was decoded as a tagged word. `def`
  integer lists now get the same raw-slot proof as `mut` ones.
- Passing a nested list element to an `any` parameter
  (`assert_eq(m[1][0], 3)` with `def Nested<int> m = [[1, 2], [3, 4]]`)
  no longer relabels its raw value as tagged (it arrived as 1).
- `store64_i(p, 4615063718147915776)` (a literal at or beyond 2^62) stores
  the literal's bits again, not the address of its bigint box.
- `memory_ssa_forward` no longer joins a slot's stores of different machine
  classes into one PHI. `editing ? buf : out` (str or f64, passed to an
  `any` argument) put the string in an f64 register; drag fields crashed in
  `rt_cstr_len` at -O1 and above (`gui-toolkit-widgets`).
- An X11 leave now leaves only the buttons its state reports as held; it kept
  released entries, so `ui-native-pointer-order` saw a non-empty button map.
- The test runner runs REPL cases again: it read `repl.nshape:<case>` as a
  file path and reported every case as an empty fixture. Cases driven only
  by `repl_commands` are supported.
- Worker threads get a 16 MiB stack (`NYTRIX_THREAD_STACK_MB` overrides
  it). Under an unlimited stack limit they got 2 MiB, and the file browser's
  folder scan overflowed it.
- Controller look turns at its set speed (230 degrees per second at full
  tilt). The stick ran at 65% of it, and at about 18% while aiming,
  because the mouse look scale and the mouse aim slowdown were applied on
  top of its own.
- Mouse look under X11 and Xwayland counts each movement once. With the
  pointer locked, moves were measured from the window centre even when
  the recentring warp had not landed, so travel added up and a small
  vertical move could snap the view to the floor.
  `NY_LOOK_CAM_TRACE=1` prints the look input and camera angles per frame.
- Pause menus support mouse, keyboard and controller navigation. Long
  binding lists scroll, and resetting progress or bindings requires
  confirmation. The controls guide shows current play keys.
- The pause menu fades and rises in when opened and fades out on resume
  (`NY_UI_MOTION=0` turns both off). Dividers group its rows, Reset
  progress turns red when selected, and the footer names pad buttons
  once a controller drives the menu. Held arrows, the d-pad and the left
  stick repeat, and LB/RB page. Standalone play adds Quit to desktop
  behind a confirmation. Menu actions use item ids rather than row
  numbers.
- Fixed the first viewport click in standalone Studio and kept tone mapping
  and exposure visible in the compact inspector. The performance overlay
  clips text, graphs and borders to its card.
- Lab fighters keep their wrists within reach, plant their feet on the
  mats and recover smoothly between strikes. The mannequin's head turn
  no longer displaces a wrist across the room.
- Native indexing respects the module of a qualified function call when
  another module exports a function with the same name and a different
  return type. This fixes mesh catalog lookups in Studio.
- Fixed a native crash when a worker function was passed through another
  function before spawning. Optional worker allocation warnings now
  identify dynamic callbacks and opaque foreign calls.
- Font shaping reuses the no-match result across substitution lookups.
  This removed 48 native buffer clone sites in the shaping probe.
- The lab consoles resolve gravity, wind and time settings when they
  change, saving repeated lookups during physics updates.
- Fixed a crash when the lab released cached geometry on shutdown.
  Dictionary lookups now handle alternating names and numeric IDs safely.
  The viewer waits for the last submitted frame before releasing weapon
  and platform meshes. Hosted scenes also respect `NY_UI_STATS=0`.
- Fixed the long-session lab panic when the rewind history filled up.
  The timeline now recycles checkpoint storage and captures every 30th
  physics tick even when one display frame advances several ticks.
- Native list slices such as `xs[1:xs.len]` keep their list type and
  element values. Appending to the result works across buffer growth.
  Comparing an odd integer read from a tuple now preserves its value.
- Gun grips now have separate resting, aiming and firing poses for the
  index finger. Each shot moves the finger with the muzzle flash. The
  elbow can swivel to relieve wrist strain while keeping the hand on
  the grip and the forearm clear of the torso.
- At the lab entrance, half-metre marks and arrows show the height and
  direction of the climb. Contrasting bands mark the vault and step edges.
  The markings leave the collision surfaces unchanged.
- The lab now skips offscreen controls and mannequin parts before building
  their geometry. Spheres, rings and smooth surfaces share packed vertices
  across adjacent triangles and preserve their material seams.
- Foot placement now limits toe pitch at contact and samples stair treads
  under the current stride. Pose recordings follow the player skin even
  when a gallery exhibit appears first in the scene.
- Physics reuses hinge angles during each velocity solve and keeps field
  contact scratch in the simulation's own arena. Voxel face contacts now
  use the supporting plane to distinguish edge and face contacts.
- Fixed an engine startup panic when generating terrain without the
  gallery. The island has its own playable rig. The lab has a separate
  walker and motion exhibit, including distinct clip names and cameras.
- Vulkan now draws the meadow directly by default. Set `NY_MEADOW=0`
  for static ground. Compute culling remains experimental because of
  reported RDNA4 resets. The sky, water and swimmer share a wave sample.
- Use `--engine --museum-lab` for the ten numbered lab zones and
  `--engine --museum-terrain` for the island. `NY_LAB_STATION=stairs`
  starts on the stair approach. The station plan also defines the pool,
  climbing fixtures, paths and gaps in the kerbs.
- Grounded leg IK preserves bone lengths on the calibration stairs.
  Ragdolls dissipate sliding motion without spinning their joint proxies.
  A braced character uses whole-body velocity to recover balance.
- The sword rests farther forward and the rifle leaves more room for
  the firing arm when looking down. The performance overlay leaves room
  for the compass on narrow windows.

</details>

## [0.13.0] - 2026-12-24

- **Museum and world:** refreshed exhibits, terrain, water and shadows.
- **Player and physics:** improved movement and poses, with new physical
  interactions and opt-in GPU sand.
- **Compiler and decompiler:** improved native execution, module boundaries,
  script entrypoints and ARM32 analysis.
- **Performance:** improved scene loading, rendering, inlining and memory use.
- **Tools and docs:** updated workflows, locations and links.

<details>
<summary>Details</summary>

### Lab, physics and updates

- **Lab frame time:** unchanged props (supply crates, resting exhibit
  bodies, prop boxes, doors, crates at rest) replay last frame's vertices,
  CPU-skinned meshes upload once per frame for all passes, and off-screen
  bullet marks are skipped: the gallery pad went from about 11.6 to 8.3 ms
  and the spine from 15 to 7.2 ms at 1440x920, with the same images.
- **Autumn woods:** the terrain scene's broadleaf stands now turn in
  patches of gold, orange and crimson among the green ones, with trees at a
  patch edge green inside and coloured at the tips; birches go gold, and
  conifers, palms and umbrella pines stay green. Distant and voxel trees,
  stand-ins and the fallen leaves under each tree take the same colours.
  Some broadleaves fork into two leaders, trunks vary from dark umber to
  red-brown, fir boughs gather in tiers and droop at their tips, low shrubs
  (some dried tan) and ferns grow near the trunks, and meadows can bloom
  blue.
- **Boxes tip and topple:** boxes and other non-sphere bodies now tip over
  their edges and topple. Friction acts at the contact patch with torque,
  a resting face holds its box square, and a body already touching no longer
  loses its spin every tick. The `domino` lab station (ten tiles chaining
  over) is now one of the listed stations.
- **Two scenes:** the lab is now the one testing scene: one open, sunlit
  floor with no halls, where the rendering gallery, firing range, proving
  ground, parkour yard, climbing course, basics, move course and pool each
  stand on a pad joined by walkways (`engine/world/plan.ny`). The terrain
  scene (`NY_MUSEUM_SCENE=terrain`) is the island alone.
- **Lab test bench:** named stations (`NY_LAB_STATION=stack`, `pendulum`,
  `float`, ...) start play where one behaviour can be watched; `,` and `.`
  scrub the physics back and forward through half-second checkpoints; `P`
  shows a contact probe for whatever is under the crosshair
  (`NY_PROBE=1` also logs it). `ny core/math/physics/stations.ny take` replays 13
  physics stations and checks fingerprints in `etc/assets/dict/takes/`.
  Use `bench` to time each station.
- **Sand station:** the lab's sand pad runs GPU grains in a compute shader:
  two nozzles pour sand onto a sphere and a box (`NY_SAND=pour`), or a
  column collapses into a heap (`NY_SAND=column`); `NY_GRAINS` sets the
  budget (default 32768). Opt-in for now: it is off unless `NY_SAND` is set.
- **Physics:** balls now roll: contact friction turns spheres, with a little
  rolling resistance so they come to rest; crates thrown into the lab pool
  float or sink by their weight.
- **Lab walls:** the Surface / Motion / Contacts workshop, the north
  gallery friezes and the west statue bays got their walls back, so the
  signs, beams, cornices and sample spheres no longer float in the open lab.
- **Hinges:** a body on a hinge joint no longer builds up hidden velocity
  along the hinge axis (a door on a vertical hinge carried -24 m/s it never
  showed), so hinged doors and plates settle and sleep. New headless
  stations `seesaw` (lever balance) and `motor` (a hinge motor holds a door
  at 90 degrees) check it.
- **Kinetic gallery:** the active ragdoll and the martial-arts fighters
  draw again in the lab (their off-screen test checked game-space parts
  against world-space view planes, so most limbs or the whole figure were
  dropped), and the ragdoll no longer walks off its stand on rolling feet.
- **Floor flicker:** lab grid lines and floor decals no longer share a plane
  with the floor, so they stop z-fighting at a distance.
- **Nested list reads:** reading an integer from a nested list literal
  held in a `def list` global (`t[i][j]`) no longer returns half the
  value through `int()`, `float()` or `print()`.
- **Inlining in large programs:** `@inline` now holds in programs with
  thousands of functions: it was read from the wrong declarations, and
  helpers past the first 512 functions kept leaf calls. The lab's world
  update is about 10% faster.

### Engine and games

- The engine no longer imports Museum code. `engine/game.ny` is a hook registry
  for scenes, world queries, play rules, world drawing, HUD, editor panel and
  keypad; `museum/game.ny` registers the Museum, and `etc/labs/editor.ny` does
  so by default. `etc/labs/demo/game.ny` runs the Museum as one game file,
  `museum/game.ny` runs it without the editor (desktop or browser), and
  `etc/labs/demo/spaces.ny` is a second, self-contained game built from its own
  scene recipe (`author.create` accepts `options["recipe"]`).
- The editor gains a Game section next to Scene (View > Game, Ctrl+5) that edits
  the running game: player position, health, shield and checkpoint, credits, XP,
  vault key and keypad code, time scale, doors, and traversal pieces with Go
  buttons that move the player there.
- `museum:pieces` builds the Museum with unmerged architecture for per-piece
  editing; `museum:lab` is a near-empty debug floor with a grid, step blocks and
  the full belt.

### Museum and exhibits

- The Museum and training halls sit 12.6 m under the meadow, entered by a ladder
  through a bare 2 m hatch in the grass. The museum hall is one compact box with
  rounded corners and an open plan: room lines are free-standing screens with
  hanging name boards (`NY_MUSEUM_ROOMS=0` removes the dividers). A route grid on
  a 2 m module reaches every exhibit group, and portals join the museum,
  training hall and course hall in loops on one floor height.
- The training areas include a proving ground, a parkour yard (wall-run
  gauntlet, slope fan from 10 to 60 degrees, window jumps, slide lane,
  switchback stairs with a balustrade, zipline and climbing poles), a firing range
  with timed lane drills, a course hall with moving platforms and a lift that
  answers calls, a Field Lab, and a locked vault opened with a key from a loot
  crate. A keypad door takes a code found inside the vault.
- River Crossing and Construction Yard are contextual construction exhibits:
  aiming at one within reach lets the player break and place blocks, cycle five
  materials and reset the exhibit. Unsupported pieces become rigid fragments
  that can crumble on impact. Edits belong to the play session and are restored
  on Stop.
- Exhibit consoles change gravity, wind, friction, mass, bounce and time scale on
  the live bodies; a shot or punch also presses a button. Exhibit bodies are
  drawn from their physics state, and the walker pushes them by mass.
- A simulation gallery shows procedural martial arts, an active ragdoll that
  recovers from pushes and rises after a knock-down, physics melee, particles
  and an SDF metaball morph. Gallery figures use a segmented capsule dummy.
- Idle exhibits replay from a snapshot once every body has slept for 4 s.
  Duck and Avocado are removed from the exhibits and assets.

### World rendering

- One terrain system covers the island and three swimmable neighbouring
  islands with a camera-centred clipmap (1 m cells near the eye). Distant cells
  draw trees, boulders and simplified far trees captured from the real
  generator; collision tiles stream around the player.
- Five tree species (broadleaf, birch, fir, palm and umbrella pine) have
  branching skeletons, curved trunks, buttress roots, painted leaf clumps and
  plate bark. Fallen logs, leaf litter, wildflower meadows, ground props and
  gravel clearings fill the ground; the dense grass band reaches 80 m and distant
  grass 320 m.
- Island probe GI traces terrain-following irradiance probes through tree
  crowns, terrain and sky, replacing painted sky fill and fake bounce
  (`NY_MEADOW_GI=0` restores the painted lighting). The meadow samples the sun
  shadow map, and buried halls drop the sun and its cascades.
- The sea is a separate depth-tested transparent pass with depth absorption,
  a refracted sky window from below, crossing swells, shoreline foam, darker deep
  water, kelp and fish schools. A 30 km far plane removes the dark horizon strip.
- A day and night cycle moves a limb-darkened sun and a phased moon textured
  from NASA's LROC map (`NY_DAY`, `NY_DAY_HOUR`, `NY_DAY_MINUTES`).
- Depth of field with autofocus is on in the Museum walk (`NY_UI_DOF=0` turns it
  off). The game look (cascaded shadows, AO, bloom) is on by default on discrete
  and virtual GPUs (`NY_GAME_LOOK=0` turns it off).
- Hall lighting uses wall lamps plus downlights, a warm floor bounce and
  bilinear surfel GI upsampling. Signs use extruded TrueType outlines.
- Large static meshes get automatic LOD from `meshopt.simplify_sloppy`
  (`NY_UI_LOD_PIXELS`, `NY_UI_NO_LOD=1`), and every view culls static GPU parts
  against its own frustum.
- Barrel blasts use a stylised cel-shaded explosion; glass panes and a
  breakable wall shatter into radial fragments that settle on the floor.

### Movement and animation

- Movement adds dash (double-tap or pad L3), wall bounce, air flips, bunny hops,
  curb step-ups, downhill slides that keep momentum, rope and pole climbing,
  ladders, ziplines, swimming with a surface launch into flight, and a glider
  with eased pitch, rocket boost, rolls and loops.
- The worn wings power-up shows as a rim glow on the player instead of wing
  membranes.
- Procedural layers place feet on stair treads, rest a hand on stair rails,
  keep elbows out of the torso, soften wrist bends, and pose prone, ladder,
  wall-run and get-up limbs without crossing or sinking. In flight, first
  person uses the same body pose as the third-person model.
- A prone rifle rides the chest bone on the elbows, clear of the ribs.
- Hanging from the grapple line the legs hang down the line and stream
  behind the swing as it speeds up.
- Flying with a weapon keeps it eased onto a mount ahead of the chest that
  follows the body at speed; firing no longer lifts it into the chest.
- Swimming strokes (surface crawl, breaststroke under water, sculling) were
  reviewed on the pose matrix with no flags.
- Ladders: the hands stay within reach on the rails (no locked arms or
  single-frame elbow flips from the wall sweep) and the top is a step off
  onto the deck with the hands on the rail ends, not a sit on the edge.
  Lab ropes, ladders and ziplines sit where the map builds them (their
  positions were truncated to whole metres).
- Wall climbing hands over to the ledge without the arms dropping for a
  frame, and the knees no longer flip back as a wall run lets go.
- Going prone, rolling and getting up rest the body on the real heel and
  ball of each shoe, so the soles no longer sink into the floor.
- Rope climbing hangs the rope straight under the hands (no L-sit on a
  swing), and letting go no longer swings an arm out at the rope top.
- Walking down stairs takes one tread a step at a slower pace instead of a
  two-tread lunge per stride.
- The player rig is bound in a true T-pose. Weapon holds are solved from each
  mesh at first use and cached; no finger bone ends inside a weapon.
- Every weapon and tool is held from one hold spec format (grips
  `hold_specs`, grasp `spec_hold`); the katana's pommel hand now closes round
  the handle. Elbows clear the chest against the shoulder line rather than a
  zero-length clavicle axis, and held tools keep both hands out of the torso
  in every view (weapon-hold TORSO flags 619 -> 224).
- The elbow clearance keeps each elbow on its own side of the chest, so the
  katana middle guard no longer crosses the upper arms in an X. Looking down,
  a cut's finish keeps the hands in front of the chest instead of sweeping
  them back beside the hip (katana_down TORSO 69 -> 11 of 138).
- A held weapon's final placement is tested against the posed torso, after
  the stow and the reach fit, so a rifle folded against a wall no longer sinks
  into a chest pitched over it on landing (wall-run TORSO 9 -> 4, WEAPON
  8 -> 1).
- Planted feet stay on one stair tread: a foot left across an edge by the
  stance blend or a stop on the flight slides onto the step that holds most of
  it, so toes no longer sit inside the riser above (stairs_up SINK 16 -> 5,
  stairs_gun_up 15 -> 1).
- Looking down in first person, the pistol and katana stay in both hands.
  Past about 53 degrees a gun settles half a metre under the lens with its
  muzzle at most 40 degrees below the horizon, instead of rising to eye
  height with the hands open and the forearms filling the screen; the
  pistol's support forearm comes up from below rather than across. The body
  stands 0.24 m back of the lens rather than 0.30 m, so the hands reach the
  hold in view, and the katana guard stays within arm's reach of the chest
  (hands 10 cm short -> 0 at -75 and -85 degrees; pistol hands turned
  52-66 -> 0 degrees off the grip).
- The arm clearance no longer folds a wrist to clear a graze: an arm may keep
  the pose check's 1 cm of contact with the torso, and a wrist bent past 45
  degrees now costs as much as the contact it would save. In first person
  the katana's wrists stay near 45 degrees and the rifle firing hand's worst
  bends drop from 121 to 85 degrees (move-and-look suite, median of 3: WRIST
  frames 1081 -> 592, forearm crossings 63 -> 20, GRIP 22 -> 18, TORSO 43
  -> 46, hands turned off the grip still 0). The katana guard sits 5 cm further from the chest. Seen
  from outside the arms keep the old balance between wrist and contact,
  and still gain from the 1 cm allowance (third-person suite: WRIST 548 ->
  249, TORSO 82 -> 30).
- The ragdoll has hinged elbows and elliptical hip and shoulder limits. Running
  out of health leaves the body down for 3 s before respawning at the current
  checkpoint.

### Weapons and gameplay

- The belt holds pistols, rifles, a shotgun and a katana.
  Attachments cover Muzzle, Rail, Optic, Magazine and Stock mounts; utility
  muzzles turn any gun into the Gravity, Gates, Grapple or Launcher tool. Rifles
  offer their own stock positions, magazines change size on the gun, and
  credits unlock attachments once.
- Scopes are real optics: aiming draws the world a second time from the
  scope's objective along its tube, at its true power (2.8x, 5x), into the
  ocular's place on screen, while the rest of the view keeps its field. The
  picture follows the rifle's sway and recoil, carries a duplex reticle with
  a lit centre, and darkens from the side when the eye leaves the exit pupil
  or the eye relief. Reflex sights (Mini reflex, Holo) have clear, faintly
  tinted glass with a lit collimated dot (the Holo adds its ring), visible
  when looking through. Scopes now sit on their rails instead of sinking into
  the receiver, the FAL gets a rail for its optics, and lasers and lights sit
  flush under the frame or handguard. The scope's pass draws only the scene
  parts inside its own narrow frustum. `NY_SCOPE_PIP=0` restores the
  whole-view zoom.
- Gameplay adds per-gun spread patterns and damage falloff, AP rounds through
  walls, frag, stun and remote charges, quick and charged melee, explosive and
  physics barrels, breakable crates, stacking props, sentries (fixed posts and
  three-legged walkers), point capture, pickups and power-ups, checkpoints, XP
  and credits, resupply, and a save file in `<config>/nytrix/museum-save.txt`
  (`NY_SAVE=0` turns it off).
- Gates (paired portals) work on walls, floors and ceilings and carry loose
  boxes. The grapple is a rope pendulum that reels in, hooks items and has aim
  assist.
- The HUD has a compass, kill feed, damage numbers, weapon wheel, stamina and
  shield, low-health warning, frame-rate counter, and an F3 card with System
  and memory pages. Weapon icons are rasterised from the models at run time.
- A pause menu offers options and key bindings for 18 keyboard actions and eight
  pad buttons; HUD prompts follow remapped controls.
- Gamepad support covers full play bindings, look tuning, rumble on every
  backend, and DualSense adaptive triggers. Linux writes trigger reports to
  hidraw; Windows and macOS send DualSense reports but have not been tested on
  hardware.

### Audio

- `core/os/sound/spatial.ny` and `engine/world/acoustics.ny` add Steam
  Audio-style spatial sound: three bands, interaural delay and head shadow, air
  absorption, occlusion, per-band transmission and a room estimate from
  listener rays feeding a shared reverb network.
- Footsteps and bullet impacts follow the surface (metal, wood, stone, soil).
  Reload, impact, explosion, shell, chime, crate and door sounds are
  resynthesised as mechanical noise rather than pure tones, and ambience is
  quieter.

### Compiler and runtime

- Shared type-query caches resolve expressions in the calling module's scope;
  nested indexing keeps intermediate containers inside float arithmetic.
- Static integer tables, value equality after nested lookups, untyped list
  ordering, float and bool list elements, `nil` in lists, integer assignment to
  float locals in branches, ternaries over module `ptr` globals, untyped
  parameters in loops and `??` over dynamic text all produce correct values.
- Inactive `#main` bindings from other files are no longer visible; unnamed
  native script globals stay writable; launching a registered core source runs
  its own `#main` while importing it does not.
- `bytes_new_raw` maps to the raw-length runtime call, so odd lengths are no
  longer halved and the SPIR-V cache hits again.
- `range()` objects and boxed floats are collected, and capturing `defer`
  closures release their environments. A 10-minute play session now holds a
  steady frame time instead of slowing to multi-second frames.
- At -O2, `passes/mem/local_free.c` frees lists, dictionaries and concatenated
  strings that never escape, including append chains, borrowed arguments and
  merges (`NYTRIX_NO_LOCAL_FREE=1` turns it off).
- `__heap_collect(3)` starts a full collection in the background; heap modes
  17-25 report young, promoted, resident and driver-mapped memory, and
  `NYTRIX_HEAP_SITES` samples allocation sites.
- Under MSan, raw allocations go to libc so uninitialised reads are reported.

### Decompiler and native libraries

- A new ARM32 (A32) front-end lowers into the shared IR, including conditional
  execution, literal pools and jump tables; it matches native results on the C
  corpus at O0-O3. ARM32 and AArch64 carry chains lift exactly, with 128-bit
  results returned as `pair128`.
- Switch tables are recovered on AArch64 and RISC-V. Output uses field access
  on pointer parameters, named globals, short-circuit conditions and labelled
  `continue`/`break`; stripped helpers get descriptive names. On libz, 11 of 82
  functions still need a `goto` and none jump to a missing label.
- `packers.ny` identifies packers and unpacks UPX ELF images without running
  them (byte-exact on ten samples).
- X25519 uses a fixed-workspace Montgomery ladder; X.509 rejects malformed IP
  SANs, non-IA5 names and MD5/SHA-1 signatures; ECDSA DER, HTTP/1 limits and
  QPACK Huffman decoding enforce input caps.
- The cloud noise, logo, Prototype Grid textures and moon texture are generated
  by native Nytrix sources with exact pixel parity. The bundled 4K HDRI is
  removed in favour of the procedural atmosphere.

### Tools and documentation

- The Rendering guide documents the viewer engine, Museum, player APIs,
  contextual construction, captures and regression workflows. Docs links
  resolve relative to each Markdown file.
- Viewer modules are reorganised under `viewer.player`, `viewer.geometry`,
  `viewer.environment` and `viewer.diagnostics`. DAW, Atelier and terminal
  launchers live beside their modules, demos move to `etc/labs/demo/`, and
  Zoomer moves to `etc/labs/zoomer.ny`.
- `etc/labs/drive.ny` and new XTest and harness modules replace the Python
  capture tools (drive replay, frame statistics, pacing, pose cuts and contact
  sheets).
- Capture switches include `NY_SPAWN`, `NY_TIME_SCALE_PCT`, `NY_POSE_DUMP`,
  `NY_SIDE_CAM`, `NY_STUDY_ZOOM`, `NY_HOOK` and `NY_PAD_FAKE`.
- TLS server and signing fixtures generate fresh keys and certificates per run
  instead of storing private keys in source.
- The splash keeps the logo's soft shadow, and X11 framebuffer queries keep the
  native pixel size.

### Performance

- Museum entry is faster: SDF grids, synthesised sounds and generated scenes are
  cached on disk (`NYTRIX_SDF_CACHE=0`, `NY_SYNTH_CACHE=0`, `NY_MUSEUM_CACHE=0`),
  shader cache hits cut skin attaches from 1099 to 23 ms, and the warm physics
  build drops from 2335 to 560 ms. Old cache entries are pruned.
- JSON decoding is 3.8x faster; the worker glTF parse at entry drops from 288 to
  81 ms. The park mesh load falls from 1767 to 836 ms through parallel texture
  decoding, typed copy loops and an allocator ownership fix.
- Rendering wins include the hybrid draw path with physics (38 to 54 fps on the
  park shot), default GPU skinning, buried halls rendering 2.3x faster with the
  sun blocked, per-pass meadow shaders, compute grass culling, and allocation-free
  exhibit drawing.
- Idle engine frame garbage falls by two thirds through shaper memoisation and
  fewer per-glyph allocations.
- Register allocation and loop peeling compile the decompiler test program
  about 6% faster with byte-identical output.

</details>

## [0.12.0] - 2026-12-20

- **Decompiler:** several processor families share one analysis pipeline, with
  broader binary-format support.
- **Standard library:** networking, rendering and asset handling receive new
  capabilities and fixes.
- **Development tools:** compiler sources and the test collection are reorganised.

<details>
<summary>Details</summary>

- **Decompiler:** one IR for every architecture. `core/os/dis/decomp/ir.ny` is
  the single middle-end; x86-64, AArch64 (`a64.ny`) and RISC-V RV64GC
  (`rv64.ny`, compressed forms included) are front-ends that lower into it, so
  flag recovery, slot promotion, structuring and Ny emission are written once.
  Container unpacking (`container.ny`), `survey`/`open` front doors, symbolic
  exploration (`symex.ny`) and one-word module names (`elfdefs`, `proofs`,
  `render`, `sets`, `types`) landed in the same pass.
  AArch64 decoding was checked against objdump on 87k instructions. Decompiled
  output of the C corpus matches native results at O0-O3 for 46 functions per
  architecture, except NEON bodies and switch jump tables the checker cannot
  evaluate (RISC-V and AArch64 jump tables still decompile as indirect calls).
  Callee arity now comes from a forward dataflow, unsigned 64-bit compares
  print as `ult(a, b)`, 32-bit wraps around left shifts keep `i32()`, and
  entry-block copy propagation no longer leaks into the block-entry parallel
  copy.
- **Compiler sources:** the Ny-side compiler modules move from `core/compiler`
  to `core/comp`; lowering (`lower.c`, `stmt.h`), SSA, strength reduction, the
  x86 object writer, JIT and the runtime core carry large reworks.
- **Stdlib:** new network `fetch`/`sign` modules, GL `inspect`/`shadow`
  modules, and a split museum and gallery viewer; crypto, GLTF, image and
  archive parsers received fixes.
- **Tests:** fixture layout under `etc/labs/tests` is reorganised (many
  `.nshape` files consolidated), with new decompiler open/symex shapes.
- **Version:** bumped to 0.12.0 across `CMakeLists.txt`, `src/base/version.c`,
  `src/base/common.h` and the README badge.

### Added

- **Decompiler front-ends:** AArch64 (`a64.ny`, integer, FP and AdvSIMD
  decoding verified against objdump on 87k instructions) and RISC-V RV64GC
  (`rv64.ny`, compressed forms included) lower into the same IR as x86-64, so
  structuring, flag recovery and Ny emission are shared. Decompiled output of
  the C corpus matches native results on 46 functions at O0-O3 for each
  architecture (the remaining mismatches are NEON bodies and jump tables the
  checker cannot evaluate). Callee arity now comes from a small forward
  dataflow instead of a linear scan; unsigned 64-bit compares print as
  `ult(a, b)`; 32-bit wraps around left shifts keep `i32()` so right shifts
  stay exact; entry-block copy propagation no longer leaks into the
  parallel copy at block entry.

</details>

## [0.11.0] - 2026-12-13

- **Performance:** native execution and compilation improve across loops,
  arithmetic and memory-heavy workloads.
- **Native tooling:** C compilation, debugging and program analysis cover more
  cases.
- **Program reliability:** language, runtime and memory handling receive
  correctness fixes.
- **Standard library:** networking, media and numerical capabilities expand.
- **Rendering:** the engine, editor and terminal gain more integrated tools and
  rendering improvements.

<details>
<summary>Details</summary>

- **Loop optimization:** pointer induction preserves the original byte offset
  when the latch update also feeds stores, exit tests, or other consumers.

- **Ed25519:** typed limb indexing preserves RFC 8032 signing results in both
  default and LLVM standalone builds.

- **Decompiler (IR engine):** new `core/os/dis/decomp/ir.ny` lifts x86-64 into
  block-local symbolic statements with stack-slot promotion, lazy flags, DCE,
  copy-propagation, dominator-based loop/if structuring, tail duplication,
  switch/jump-table recovery and tail calls, and prints clean Ny (`if`/`while`,
  named args, signed/unsigned compares). `decompile()` defaults to
  `engine: "auto"` (IR first, legacy fallback; `"legacy"`/`"ir"` force one).
  A differential oracle (decompiled text interpreted vs native on input grids)
  matches 31/31 (-O0), 31/31 (-O1), 27/27 (-O2), 26/26 (-O3) corpus functions;
  45/45 decompile at -O0..-O2, -O3 SSE-vectorised ones fall back to legacy.
  The 9 decompiler shapes pass (three legacy-text shapes now pin
  `engine: "legacy"`). Removed 71 stray `DBG` prints from `core.ny`.
- **Symbolic execution:** new `core/os/dis/decomp/symex.ny` runs over the IR CFG
  with forking, SMT path constraints, loop bounds, memory/ELF image reads and
  libc models; `decomp.explore(path, fn, {args, find, avoid})` solves a 4-byte
  crackme at -O0 and -O2 (find a block address, call name, stdout text, or
  `["retval", n]`). `symbolic.ny` `project()` now loads ELF segments.
- **Source extraction:** `decomp.extract(path)` decompiles every `ny_fn_*`
  function of a Nytrix-built executable into one `.ny` file, folding runtime
  helpers (`rt_any_add`, `rt_box_i64`, `rt_print_*`) back to operators and
  `print(...)` (`core/os/dis/decomp/nytrix.ny`).
- **Decompiler coverage:** on `libz.so` (stripped-style optimised code) the IR
  engine now lifts 71 of 82 decodable functions (was 42): one-operand
  `mul`/`imul`, `bt`, carry after `add`, 128-bit `movdqu`/`movaps`/`pxor`
  moves and GOT tail calls (`jmp [rip+got]`). A second entry into a small loop
  repeats the loop instead of emitting `goto` (-O2 corpus gotos 7 -> 3, oracle
  29/29), and stack-protector traffic and dead callee-saved spills are hidden.
  Remaining failures are decoder gaps (`test al, imm8`, 0x66/0xf3 SIMD forms)
  in `src/code/backend/runtime/disasm.c`.
- **Nytrix executables:** `decomp.extract` knows the Nytrix calling convention
  (arg0 `rdi`, arg1 `rcx`, further args at `[entry_rsp+8+24*(k-2)]`), folds
  tagged booleans (`true` is 8), `rt_tbuf_get_any`/`rt_tbuf_len_raw` to `xs[i]`
  and `.len`, `rt_cstr_concat` to `+`, string literals from the image, and
  inlines single-use temps; new shape `rev-decompiler-ir-symex-extract`.
- **Decompiler readability:** compiler division idioms are recovered
  (`x * 0x55555556 >> 32 - (x >> 31)` prints `x / 3`, `x - x / 3 * 3` prints
  `x % 3`, the odd-constant multiply-and-compare divisibility test prints
  `x % 3 == 0`), spilled branch conditions are named `c0`, `c1`, and
  constant-stepped variables become `i`, `j`, `k`, `m`. Oracle unchanged at
  31/31, 31/31, 29/29, 26/26 for -O0..-O3.
- **Native SMT in the decompiler:** `symex.prove_branches` evaluates every
  conditional branch, samples it on concrete inputs first (settles almost all
  branches with no solver call), and only for branches that never went both
  ways asks the native QF_BV solver whether the other side is UNSAT; proven
  opaque predicates are folded before structuring (`decompile(..., {"prove":
  false})` turns it off). Masks and zero-extends are pushed down to their real
  width before bit-blasting, and conditions with wide variable multiply/divide
  are never sent: a 64-bit `x*(x+1)` query had used 6.9 GB and OOM-killed a
  run. Warm decompile of a small function: 0.1 s, 59 MB; 200 repeated
  decompiles 288 MB. Solver state is released after each function.
  Under the JIT route the runtime retains about 0.9 MB per decompile; module
  globals are reset per call, so it is runtime heap retention, not a lingering
  reference in the decompiler.
- **Decoder (C):** `test al/eax, imm`, the 66-prefixed packed-integer family
  (`punpck*`, `pcmpeq*`, `padd*`, ...) and `movq xmm` forms in
  `src/code/backend/runtime/disasm.c`; the IR lifter handles `adc`/`sbb` and
  `movq`. libz.so lifts 78 of 82 functions with the rebuilt decoder.
- **Symbolic execution (angr-style):** `explore` takes `"stdin": N` (N symbolic
  printable bytes) with models for `read`, `fgets`, `gets`, `getchar`, `scanf`
  (`%s`/`%Ns`/`%d`), `strcpy` and `strcspn`; an `fgets`+`strcmp` password
  binary is solved (`s3cr3t`) in the new shape. Division/modulo by a constant
  uses `x = q*d + r, r < d` instead of a divider circuit, long chains are
  named (`t = expr`) so the solver does not walk an exponential tree, and
  every query is priced before it is sent: ones that would exceed about 1 GB
  come back `unknown` (the path is kept and the solution is flagged
  `unsolved`) instead of exhausting RAM (one run reached 50 GB before this).
- **Open anything:** `decomp.open(path_or_bytes)` and `decomp.survey(...)` accept ELF, PE,
  Mach-O (fat too), gzip/zlib/lz4/zip/tar/ar wrapped images (peeled recursively), and
  headerless blobs (architecture guessed by decoder agreement, function recovered). Survey
  reports layers removed, entropy and format-independent packing evidence (high entropy,
  writable+executable sections, almost no imports). New module `decomp.container`; the zlib
  codec gained `decompress_deflate` for bare deflate streams.
- **Bigger real binaries:** `survey` follows `__libc_start_main(main, ...)` and decompiles the program's
  `main` (gzip, xz, tar and sqlite3 all produce output in about 6-9 s, 1.9 GB peak dominated by compiling the decompiler).
  Instructions with no model (`lgdt`, odd SSE) become opaque `asm_<mnemonic>` operations instead of failing the function.
  `endbr64; push rbp` is no longer split into two functions. The C runtime start stub is cleaned.
- **Moddable without code:** JSON profiles in `~/.config/nytrix/decomp/*.json`, `./.decomp/*.json`
  or `opts.profile` add unpackers (`magic`/`skip`/`xor`/`codec`), call arities and renames.
  Function addresses passed as arguments are named (`__libc_start_main(main, ...)`).
- **Readable output:** C strings become literals (`puts("Access denied")`), imported data
  becomes its symbol (`stdin`), address-taken stack buffers become `buf` with `buf[5]`
  element accesses, the stack-protector canary traffic is removed wherever it appears, and
  `v0 = 1; return v0` folds to `return 1`. Auto mode keeps the legacy renderer for bodies the
  IR engine proves empty (pure vector shuffles).
- **Decoder/lift coverage:** x86-64 `pshuflw/pshufhw`, `adc/sbb r,imm`, packed shifts by
  immediate, `prefetch*`, `movlps/movhps/movlpd/movhpd`, short `xchg`, `cmp*sd/ss/ps/pd`,
  `pinsrw/pextrw` decode; the IR lifts `movd`, `bswap`, `bsr/bsf/tzcnt/lzcnt/popcnt`,
  `bts/btr/btc`, `cpuid`, `rep stos/movs`, `lock` forms, `mul`'s overflow flag, float
  compare/convert, generic packed ops, indirect `jmp` as a tail call, and libc call arities
  (so `free(arg0)` keeps its argument). Bulk lift of libz/liblzma/libzstd/libsqlite3 now
  has zero failures (82/114/483/305 functions); self-assignments are dropped from output.
- **Native SAT fix:** learned-clause reduction renumbered clauses through
  `sat__sat_cdcl_compact`, which rebuilt the watch lists from the first two
  literals instead of the current watch positions. Later propagation then
  reported "conflicts" on satisfied clauses and the solver gave up with
  `conflict_analysis_failed` on any query that survived the first restart
  (multiplier chains, hashes). Reduction now only marks clauses deleted
  (propagate drops them lazily), so a 6-byte djb2 + `% 7` password check is
  solved by `explore` in 4 s / 1 GB and the answer opens the binary.
  `sat__sat_grow_watchers` appends in place (building 6000 variables went
  from 4.2 GB to 0.1 GB).
- **Decompiler/symex stack slots:** a byte slot above an address-taken stack
  slot is no longer promoted to a variable (a `char buf[]` filled by `fgets`
  was read back as an unrelated local).
- **Native SMT:** `sat__sat_bool_fresh` no longer clones the whole solver
  per variable (CNF encode of a 32-bit variable multiply 293 ms -> 104 ms).
  Encoding memory still grows about quadratically with gate count
  (~0.5 GB for a 32-bit multiply); that remains open in `core/math/smt.ny`.
- **Renames:** `cfg_sets`, `elf_types`, `render_text`, `smt_proofs`,
  `type_library` in `core/os/dis/decomp/` are now `sets`, `elfdefs`, `render`,
  `proofs`, `types`.
- **Runtime fixes:** `set.len` returned 0 for sets with an odd element count,
  because the managed-length fast path untagged the raw set count (1 became 0).
  `rt_tbuf_index_any` rejected every non-tbuf receiver before reaching its
  string, bytes, list and range cases, so `xs[i]` on a `seq`-typed string
  panicked with `index_read out of range` (`it.map("ab", ...)`).
  `lang/values` is back to 142/142 and `abi` to 146/146.
- **Tests:** restored `no-stdlib-provider.nshape`, which the fixture merge had
  folded into `no-use.nshape`; the no-std qualified-call fixtures import it by
  file name, so they failed with `undefined symbol 'provider.add'`.
- **Optimizer:** the x64 vector register allocator now ties an FMA result to a
  dying addend, so `acc = a*b + acc` chains use `vfmadd231pd` in place. The
  `dgemm` inner loop lost all 8 staging `vmovdqa` copies (hot-loop instructions
  about -9%, 711k to 645k user instructions). Wall time is unchanged. Disable
  with `NYTRIX_NO_FMA_ADDEND_TIE=1`.
- **Optimizer:** new NYIR pass `static_array_fold` constant-folds loads from a
  literal list that is never written and never escapes (`xs[i & 3]` after the
  periodic unroll), so the arithmetic folds and the loop collapses. `intops`
  NYR dropped from about 630 us to about 47 us with an unchanged checksum.
  `--nyr-disable-pass=static_array_fold` or `NYTRIX_NO_STATIC_ARRAY_FOLD=1`
  turns it off.
- **Lowering:** a typed top-level `def list<int> tab = [literal]` that no
  function references and nothing rebinds now reads with its literal length as
  a constant: the per-iteration null test, header count load and slow-path
  branch are gone (`fasta` loop 15 to 7 instructions, 4.02M to 2.23M user
  instructions, checksum unchanged, NYR/LLVM 1.43x to 1.04x).
- **Name resolution:** an explicit `use some.module` now beats a same-named
  symbol that only arrived through the implicit bare-core surface, so
  `use core` plus `use core.math.schedule` binds `lower(S, "gemm")` to the
  schedule function instead of `core.str.lower` (`simd_fuzz` schedule tiles).
  Only symbols the used module defines itself take priority; re-exports keep the
  first-wins rule.
- **Lowering:** enum payload bindings declared `str` (`Code.CodeValue(json, _)`)
  carry the string scalar class, so the native verifier no longer rejects them
  once `mem2reg` forwards the stored value (`comptime` 81/81).
- **Lowering:** `list.get(i, "default")` is classified as a C string again.
  The attached `any.get` declaration used to hide that, so `to_int(parts.get(1,
  ""))` returned a pointer instead of parsing (`compiler-handoff-consumers`).
- **Tests and tools:** `core.os.net.curl` is now `core.os.net.fetch`
  (`fetch_request`, `fetch_get`, `fetch_body`), since it is the native HTTP
  client and never loaded libcurl. The Museum probe runner and visual capture
  checker are one native Nytrix program, `etc/labs/tests/bench/graphics/museum.ny`;
  the Python scripts and their caches are gone. The Museum guide now lives in
  the UI learn page. The Wayland file-clipboard driver and the SoundFont
  generator are native Nytrix as well, so the test tree has no Python left.
  About 880 single-shape `.nshape` files were folded into per-family
  multi-shape files (for example `lang/values/list.nshape`); every shape name
  is preserved. The single-file `lang/parity` and `lang/patterns` directories
  joined `lang/language` and `lang/control-flow`.

- **NYC** carries callback argument counts through array indexing and direct
  calls returning callbacks. The x86-64 encoder checks spill layout and call
  frames and validates physical call placement and return captures. Default
  x86-64 object emission uses the machine encoder for packed aggregate calls
  and returns, and sends units requiring text emission to GNU `as`. The atomic
  fuzzer covers both return conventions for bitwise operations. Calls with
  multiple by-value stack aggregates now copy each argument to its own
  outgoing slot.

- **Compiler:** faster native compilation and execution, with broader AVX2
  vectorization, improved loop optimization and more efficient x86-64 code generation.
- **Language and verification:** typed `f32` pointer access, pure-Nytrix
  cryptography with `@constant_time` verification, and optional verification of
  final register assignments.
- **Runtime:** lower allocation and hashing overhead, faster raw-memory access,
  SHA-NI acceleration and huge-page-backed large typed buffers on Linux.
- **Networking:** pure-Ny HTTPS with connection pooling and redirects,
  bidirectional TLS 1.3 key updates and expanded protocol validation.
- **Engine:** native Studio integration, versioned geometry, progressive diffuse
  rendering with AOV export, expanded glTF animation and physics capabilities.
  The animated museum scene increased from about 0.25 to 20 fps in headless Vulkan.
- **Tooling:** lossless source formatting, native fuzzing and actual machine-code
  bytes and disassembly in `--emit asm`.
- **NYC:** indirect calls through prototyped function pointers now diagnose
  argument-count mismatches, fused indexed stores keep their base pointer, and
  the pristine Linux 7.3 gate builds and boots with no objtool warnings.


### Compiler and code generation

- **Loop optimization:** invariant accumulator folding (`iv_elim`), single-trip loop
  collapse, edge-dominated equality propagation, loop peeling, `loop_packetize`,
  post-vectorization LICM and write-only alloca DSE. Late induction merging and address
  reassociation reduce register pressure in unrolled loops.
- **AVX2:** guarded scans (`argmin` and conditional relaxation), backward-shift loops,
  16-word reductions, packed constant remainders, invariant stores in nested loops and
  two-way unrolling of wide sum reductions. Packed i64 arithmetic shifts and scalarized
  gathers receive improved lowering.
- **x86-64 register allocation:** cross-block SIB address folding, callee-saved GPR
  promotion across calls, a ten-register SysV scalar floating-point loop pool, and up to
  four pinned scalar floats in functions containing vector loops. Scalar floating-point
  values remain register-resident across x87 trigonometric operations.
- **Instruction selection:** fused `FNMADD`, narrower multiply-add LEAs, memory
  read-modify-write folding, flag-preserving compare/select fusion, unsigned
  bounds-check fusion, and removal of redundant `vzeroupper` instructions from VEX
  scalar code.
- **Arithmetic:** quotient/remainder sharing across stores, proven nonnegative dividend
  simplification, demanded-bit analysis through multiplication, and shift/add
  reassociation break long dependency chains. Loop-carried BigInt multiply/divide reuses
  dead accumulator buffers.
- **Call boundaries:** parameters that die before the first call can move directly into
  caller-saved registers; parallel entry moves avoid unnecessary stack homes.
- **Compilation latency:** slab-allocated CFGs, per-function value-numbering tables,
  prefiltered loop clones, shared backend objects (`nyr_core`), lighter native
  preparation and elimination of unnecessary AST cloning in single-shot compilation.
- **Verification:** `NYTRIX_REGALLOC_CERT=1` verifies final x86-64 register assignments,
  live-value interference and loop homes after encoder recoloring.
  `NYTRIX_RUNTIME_FRAME_POINTERS=1` retains AOT runtime frame pointers for profiling
  Nytrix callers.
- **Loop correctness:** prevented loop-last-overwrite from dropping the final header
  evaluation and outer-loop vectorization from hijacking a conditional preheader's
  fallthrough.
- **SSA and range analysis:** corrected PHI copy ordering and invalid range metadata for
  zero-trip polyhedral loops. Cyclic value ranges now widen to prevent nonterminating
  compilation. The fallback entry encoder initializes executable arguments.
- **Vectorization correctness:** preserve array indices that share the induction update,
  final induction values and stores after the update when unrolling; scalar tails with
  unsupported secondary induction remain scalar.
- **Machine-code correctness:** corrected NaN comparisons, x86-64 carried-register
  recoloring and stale home reads, spilled-add clobbering and packed i64 arithmetic
  shifts above 32 bits.
- **Dependence analysis:** corrected overlap tests, span-calculation overflow and
  access-width comparisons used to decide whether loops can vectorize.
- **NYC function-pointer arity:** indirect calls through prototyped function
  pointers (locals, parameters, typedefs, struct fields and file-scope pointers,
  including `(void)` and variadic prototypes) now reject argument counts that
  differ from the prototype, matching GCC and Clang instead of compiling.
  Unprototyped `()` stays unchecked. The registered `callbacks` conformance case
  exercises both accepted and rejected forms across `-O0`/`-O2` and the object,
  direct and assembly routes.
- **NYC stack homes and Linux boot:** exact-occupancy stack-home coloring now
  accounts for every value the emitter reads through an address, mask-test,
  delayed-compare or sign-extension fusion at its consumer, not only the
  instruction's explicit operands. A fused indexed store previously could
  reuse the base pointer's home for the stored value; in the pristine Linux 7.3
  build `net_assign_generic` wrote through `data` instead of `old_ng`, causing a
  boot panic in `netlink_tap_init_net`. With the fix, the pristine v7.3 gate
  builds 3002 units through NYC with no objtool or modpost warnings and boots
  both initramfs variants under QEMU TCG and KVM with one and four CPUs.
  See the [NYC verification evidence](spec/nyc.md#verification-evidence).

### Language, runtime and networking

- Pure-Nytrix cryptographic primitives, an NYIR `@constant_time` verifier and
  `core.checksum.ogg_page_crc`. Standard-library proof solving is opt-in
  (`NYTRIX_PROOF_STDLIB=1`); the sign of integer and BigInt remainder is now specified.
  Inactive imported `#main` self-tests no longer interfere with the importing program.
- Typed `f32` pointer loads and stores lower to four-byte accesses; LLVM now preserves
  the correct access width. Fixed compile-time template assignment, imported-symbol
  shadowing, return-assignment tails, narrow external integer extensions and
  cross-module typed list operations.
- Per-thread raw allocation caches, cheaper atomic allocator initialization, 16-byte
  zeroing, inline SHA-NI and single-pass word hashing. The dictionary registry can grow
  beyond 64k entries.
- On Linux, typed buffers of at least 2 MiB are huge-page aligned and zeroed with
  `MADV_DONTNEED` instead of `calloc` (`NYTRIX_NO_TBUF_HUGEPAGE=1` restores the previous
  behavior).
- Added strided bulk primitives for copying, filling, normalization and multiply-add
  (`axpy_strided3_f32`), used in glTF vertex packing and morph targets.
- Pure-Ny HTTPS connection pooling and redirects; bidirectional TLS 1.3 `KeyUpdate`,
  secret zeroization and stricter X.509 server authentication, HTTP/1.1, HTTP/2, HTTP/3,
  QUIC, QPACK and URI validation.
- Safe-heap fixes for `free(NULL)`, tagged memory-access bounds and GC ownership. Weak
  references are pruned and relocated during collection; bump allocations invalidate the
  negative lookup cache. The fallback PRNG seeds from OS entropy while `rt_srand()`
  remains deterministic.

### Engine and rendering

- Versioned geometry, spatial cuts, progressive diffuse tile rendering with AOV export,
  expanded glTF mesh/animation/camera/scene loading and grounded physics rigs with
  locomotion, gaze and ordered replay.
- Morph targets repack only affected primitives through cached plans and bulk strided
  operations. World transforms, visibility and light poses update only affected nodes;
  static geometry uses GPU part slabs and dynamic geometry keeps its per-part path.
- Restored Vulkan pipeline caching, removed redundant pipeline-bind work, cached draw
  matrices and world boxes, and reduced animation sampling to channel-sized tables.
  ASCII glyph-atlas rendering bypasses shaping only when the text is unchanged by the
  shaper.
- Studio is now integrated into the render framework. Native editor and terminal support
  are expanded, with corrected glyph-advance measurement to prevent syntax-highlighted
  text from overlapping.

### Performance and validation

Selected measurements recorded during the release:

| Workload | Before | After |
| --- | ---: | ---: |
| Animated museum scene (headless Vulkan) | ~0.25 fps | ~20 fps |
| `fft` | 14.6 µs | 9.0 µs |
| `dgemm` | 38.4 µs | 27.0 µs |
| `call-chain` | 630 µs | 338 µs |
| `sssp` | 2.76 ms | 2.14 ms |
| `records` | 44.5 ms | 22.6 ms |
| `list-any-append` | 9.0 ms | 3.1 ms |
| `inline` | 71 µs | 36 µs |
| `sha256` | 596 µs | 525 µs |
| `page-rank` | 6.55 µs | 5.01 µs |
| `graph-bfs` | 18.0 ms | 11.9 ms |
| `towers` (direct parameter moves) | 33.4 ms | 30.2 ms |
| `mont64` | 2.54 ms | 2.28 ms |
| `pidigits` (division sharing across stores) | 8.2 µs | 6.4 µs |
| `currying` | 19.51 µs | 15.67 µs |
| `mixed-static-island` | 30.46 µs | 24.40 µs |
| `memory/bitcount` | 2.26 ms | 2.11 ms |
| `spectral` | 43.4 µs | 36.9 µs |
| `float-cmp-oracle` (shift/add reassociation) | 15.4 µs | 13.0 µs |
| `cd` | 1.216 ms | 1.130 ms |
| `povray` | 1.395 ms | 1.290 ms |
| `licm-math` | 4.38 ms | 4.06 ms |
| `statemate` (compare/select fusion) | 1.255 ms | 1.163 ms |
| `bigint-oracle` | 6.24 ms | 5.92 ms |
| `gcbench` | 16.1 ms | 13.6 ms |

- The vectorizer's recorded geometric-mean speedup was 1.129× across 46 fixtures,
  concentrated in four; individual measurements above come from separate experiments,
  not a single cumulative benchmark run.
- Runtime-opaque benchmark seeds prevent constant folding in `towers`, `call-chain`,
  `knucleotide` and `inline`; results below the 100 ns timer floor remain excluded from gates and geomeans.
- Differential fuzzing compared roughly 1,800 random loop programs across optimization
  levels and execution routes; discovered regressions received dedicated tests.
- Optional register-allocation verification passed on every benchmark source.
- Representative comparisons: `fft` reached 9.0 µs versus 12.2 µs on the LLVM route;
  `sssp` reached 2.14 ms versus 2.28 ms; `towers` reached 30.2 ms versus 31.7 ms.
  The reported `mont64` result is level with LLVM, and `currying` and
  `mixed-static-island` are level with clang.
- The measurements also record negative results: wrapping-counter modulo and
  fallthrough-layout experiments reduced instruction counts without improving
  runtime; they are not counted as performance wins.

See the [runtime measurements](spec/stats.md#native-and-c-runtime-comparison)
for broader benchmark results and remaining optimization gaps.

</details>

## [0.10.0] - 2026-12-06

- **Performance:** faster startup, compilation and native execution across
  measured workloads.
- **Native development:** broader C support, debugging and program analysis.
- **Safety:** stronger ownership, cleanup and runtime checks.
- **Standard library:** networking and media capabilities expand.
- **Interfaces:** richer declarative components, layout and reusable rendering.

<details>
<summary>Details</summary>

- **Compiler:** lower compilation latency through cached native executables,
  demand-driven inference and faster compiler lookups, alongside improved
  vectorization and native code generation.
- **NYC:** broader GNU C compatibility, aggregate calling conventions, inline
  assembly and ELF support, advancing native Linux kernel compilation.
- **Language and safety:** stronger ownership contracts, guard-page heaps and
  emitted-code ASan, TSan, MSan and UBSan support on supported routes.
- **Native analysis and debugging:** SAT/SMT solving through `core.math.smt`,
  expanded decompilation and emulation, and x86-64 DWARF source and local-variable information.
- **Standard library:** native TLS 1.3 and HTTP/2, local QUIC/QPACK coverage,
  faster arbitrary-precision arithmetic and pure-Ny audio decoders.
- **UI framework:** declarative XML components, richer grid/flex layout and
  reusable rendering state.


### NYC and native Linux compilation

- **GNU C semantics:** expanded `typeof`, compound literals, multidimensional arrays,
  function-pointer typedefs, weak aliases, named sections, alignment attributes and
  aggregate initializers. `_Bool` conversions normalize values to 0 or 1 without
  truncating pointers or wide scalars.
- **SysV ABI:** mixed INTEGER/SSE aggregate parameters and returns, register-bank
  rollback for aggregates, stack arguments and variadic extraction; integer-only
  `-mno-sse` variadics preserve the calling convention. i386 variadic definitions
  support mixed widths, aggregate arguments and hidden results across regparm settings.
- **Inline assembly:** improved tied operands, fixed-register inputs, condition outputs,
  FS/GS-qualified accesses, `asm goto`, local labels, stack switches, and preservation
  of live registers. Added lowering and targeted validation for CPUID,
  MSR/control-register access, CRC32, repeated string operations and bit-string
  instructions.
- **ELF and PIC:** correct weak interposition, symbol aliases, section flags, signed
  relocations, GOT/PC-relative addressing and read-only constant storage. Function and
  label address handling now preserves required symbols and control flow.
- **Hardening and debugging:** real SysV stack canaries, branch-protected assembly with
  ENDBR at indirect targets, DWARF subprograms and source-line mappings;
  `--debug-locals` adds frame-relative locals, lexical scopes and location lists.
  Optimized-away locals remain undescribed; unsupported direct-object protection modes
  fail explicitly.
- **Optimization:** required `always_inline` expansion at every optimization level,
  specialization of private functions with constant arguments, pruning of unreachable
  callbacks and static data, improved volatile handling, aggregate-return preservation
  and smaller i386/real-mode encodings.
- **Linux kernel progress:** strict builds of targeted kernel, vDSO, setup and
  decompressor translation units; ring-zero QEMU checks for supported privileged
  instructions. Real-mode setup fits its sector budget, but memory limits and remaining
  link blockers still prevent a full `bzImage`. Physical hardware execution of
  privileged probes was not established.

### Compiler, backends and analysis

- Demand-driven Hindley–Milner standard-library inference (`NYTRIX_HM_EAGER_STD=1`
  restores eager inference), indexed module exports and reachability, cached refinement
  and environment lookups, reusable CFG/RPO buffers and cheaper unification when
  diagnostic tracing is disabled.
- Eligible native runs reuse cached executable images before parsing; incremental
  dependency inventories track removed and ambiguous providers and invalidate affected
  consumers.
- Improved carry-aware vector register assignment, loop tiling, narrowing, select
  conversion, jump threading, tail calls and scalar/vector lowering. Integer-to-double
  reductions preserve floating-point addition order.
- More precise range and alias facts, private stack-field forwarding across unrelated
  calls and memory SSA at joins. Fixed escaping PHI values, instruction-effect metadata
  after inlining and operand initialization during SSA compaction.
- Expanded native instruction and object emission, with targeted ABI and lowering
  improvements across x86, ARM/AArch64, RISC-V, AVR, MIPS, PowerPC and experimental
  Wasm/BPF routes. Unsupported target operations fail explicitly.
- Native SAT/SMT via `core.math.smt`; solver assertions cannot silently drop unsupported
  expressions. Decompiler supports sectionless ELF executable segments, additional x86
  operations and Ny-style lifted statements, with explicit failure for unsupported
  semantic lifts.

### Language and memory safety

- Stronger ownership tracking through aliases, interior pointers, resource-bearing
  fields, owned factories and consuming calls. Borrow-escape checks and resource
  extraction now preserve conservative ownership rules.
- Scoped cleanup runs on normal exits and uncaught panics, including top-level lexical
  defers. Ownership errors fail shared type validation instead of returning success
  after a diagnostic.
- Guard-page heap protection checks the requested allocation size, not the rounded
  capacity. Explicitly bounded stack/FFI accesses validate dynamic byte extents before
  memory operations; unbounded raw APIs retain their compatibility contract.
- ASan, TSan, MSan and UBSan cover emitted code and runtime paths as supported;
  unsupported encoders or failed instrumentation reject compilation. Added checks for
  arithmetic overflow, null accesses, uninitialized bytes, races and allocation
  failures.
- Checked dictionary/set growth, substitution-table recovery after partial allocation
  failures, bump-allocator overflow and exhaustion, and resource cleanup under injected
  failures.
- Corrected currying, callback/effect inference, dynamic indexing, tagged float returns,
  integer conversions of dynamic-list elements and copy-on-write list aliases mutated
  inside loops.

### Standard library, UI and networking

- Native TLS 1.3 and HTTP/2 clients, local QUIC/QPACK coverage, and protocol handling
  fixes for DICT, IMAP, TFTP, FTP, SSH and SFTP.
- Large Linux allocations request transparent huge pages; string repetition uses a
  bounded pattern buffer. BigInt/BigFloat operations, typed buffers, hashing and text
  building receive runtime fast paths.
- Declarative XML components with slots, widgets and typed actions; grid/flex layout
  adds intrinsic tracks, spanning, alignment and dense flow. The raw int64 flex arena
  solves into caller-owned storage without allocation, laying out 111 nodes in about 0.2
  ms.
- Retained canvas draw blocks (`vg.cache_begin` / `vg.cache_end`) reuse vertex and
  render state across frames; per-instance SDF clipping avoids repeated scissor flushes.
- Pure-Ny AU ADPCM (G.721/G.722/G.723), native FLAC/Ogg FLAC and MPEG Layers I–III
  decoding with seeking and frame-range reads without libsndfile for these formats.
- Allocation arithmetic, buffer bounds and failure cleanup hardened across BMP, GIF,
  PNG, JPEG, TGA, zlib, LZ4, audio, filesystem watching and platform rendering backends.

### Performance and validation

Selected measurements recorded during the release:

| Workload | Before | After |
| --- | ---: | ---: |
| Pong cold native `-O3` compile | 14.78 s | 8.50–9.20 s |
| Editor cold native `-O3` compile | 33.92 s | 21.00–28.03 s |
| `xz` | 4.24 ms | 1.84–1.94 ms |
| `fhourstones` | 3.61 ms | 2.29–2.38 ms |
| `mandel` | 335 µs | 137 µs |
| `bigint-oracle` | 32.2 ms | 11.0–17.2 ms |
| `nussinov` | 4.11 ms | 3.82 ms |

- The serial 110-fixture benchmark matched every checksum and passed all recorded
  performance budgets.
- Linux real-mode setup replay fits its sector limit, but the separate setup memory limit
  still prevents generation of a `bzImage`.

See the [runtime measurements](spec/stats.md#native-and-c-runtime-comparison) and
[NYC verification evidence](spec/nyc.md#verification-evidence) for results and limitations.

</details>

## [0.9] - 2026-08-21

- Expanded C integration and optional compilation backends.
- Faster native operations, richer diagnostics and additional execution controls.

<details>
<summary>Details</summary>

- In-tree C header frontend for GNU C declarations, aggregates, macros and
  variadics, with bounded parsing of untrusted headers.
- Optional GMP acceleration, `-Oz`, compile-time `#assert`, `core.report`
  diagnostics, `--zero-init` and native decompilation and symbolic execution.
- Optional LLVM emission and JIT alongside the native backend; system linking
  becomes the default.
- Faster tagged-integer operations, SSA promotion and typed-buffer analysis,
  with expanded compiler and benchmark diagnostics.
- Linux/x86-64 syscall restrictions for process creation and executable-memory
  remapping.

</details>

## [0.8] - 2026-07-13

- Compile-time proof checking and native filesystem watching.
- More efficient compilation, hot reload and stronger cache isolation.

<details>
<summary>Details</summary>

- Compile-time proof witnesses through `prove(condition[, message])`, backed by
  `core.math.logic` rewriting, certificates, bounded solvers and Prolog-style
  unification and backtracking.
- Native filesystem watching and event-driven hot reload on Linux, macOS and
  Windows.
- More efficient NYIR register allocation, copy elimination, immediate
  selection and x86-64 call lowering.
- Stronger JIT/AOT cache integrity, source-bound REPL snapshots and sanitizer isolation.

</details>

## [0.7] - 2026-06-30

- Native compilation expands across processor families and object formats.
- More pointer operations and standalone WebAssembly output.

<details>
<summary>Details</summary>

- LLVM-free native backends for x86-64, i386, ARM, AArch64 and RISC-V;
  experimental paths for WebAssembly, BPF, PowerPC, MIPS and AVR.
- In-process ELF, COFF and Mach-O object emission and a limited internal ELF linker.
- Typed pointer dereferencing, compound assignments through pointers and
  `addr_of(local)`.
- Standalone WebAssembly output for `wasm-emscripten`, with `_ny_top_entry`
  and explicit import aliases.

</details>

## [0.6] - 2026-06-30

- Public testing and benchmarking tools, with expanded standard-library
  capabilities.
- Improved graphics and terminal support, with more control over ownership
  checking.

<details>
<summary>Details</summary>

- Public fuzzing and benchmarking tools, radix helpers, stream and block
  ciphers, public-key cryptography and lattice/factorization modules.
- Expanded SVG rendering and terminal color support, with glTF hot paths
  implemented in Ny.
- Independent `--borrow-check` and `--ownership-strict` controls, Z3 enabled
  by default and elimination of proven-unnecessary floating-point division checks.

</details>

## [0.5] - 2026-06-05

- A native editor and engine viewer add asset browsing and scene tools.
- More rendering backends and updated function declaration syntax.

<details>
<summary>Details</summary>

- Native editor and engine viewer with asset browsing, scene inspection and
  transform tools.
- OpenGL, WebGL and Vulkan viewer paths, initial WebAssembly backend support
  and a standalone rendering framework.
- Function declarations adopt `fn foo(type arg) ret` instead of
  `fn foo(type: arg): ret`; module self-checks use `#main` blocks.

</details>

## [0.4] - 2026-05-30

- Stronger type inference and ownership features.
- Broader platform support and a unified command-line interface.

<details>
<summary>Details</summary>

- Hindley–Milner type inference, monomorphic specialization, ownership
  contracts, borrow syntax and `--safe-mode`.
- `handle`, `fnptr` and `seq` types, layout guards and compile-time reflection.
- Expanded cross-platform windowing and input support.
- Unified CLI through `ny fmt`, `ny test`, `ny doc`, `ny perf`, `ny make`,
  `ny pkg` and `ny new`.
- Standardized raw integer representations and default native optimization at `-O2`.

</details>

## [0.3] - 2026-04-13

- Expanded scene, image, terminal and platform support.
- Improved graphics performance and a more organised platform library.

<details>
<summary>Details</summary>

- glTF and Meshopt support, image parsers, Vulkan scene rendering and shader
  infrastructure.
- Terminal rendering, Win32 windowing, networking and JACK audio support.
- Platform APIs organized under `core.os`, with window backends in
  `core.os.render.window`.
- Default loop register allocation, expanded BigInt support and faster graphics
  workloads.

</details>

## [0.2] - 2026-03-09

- The language gains its compiler, native runtime and interactive development
  tools.
- Core language features and the standard library expand.

<details>
<summary>Details</summary>

- Parser, AST, semantic analysis, lowering, JIT and native runtime bridge.
- Enums, packed layouts, `sizeof`, pointers, `try`, reflection, effects and
  `#main` entry guards.
- Interactive REPL, completion, LSP commands and build/web tooling.
- Standard-library numeric, text, I/O, cryptography, networking, audio and early
  UI/Vulkan capabilities.
- Standard library relocated to `lib/`, with native build and bundle tooling
  replacing Python implementations.

</details>

## [0.1] - 2025-12-24

- The first buildable Nytrix launcher and runtime, with initial build and
  smoke-test tooling.

<details>
<summary>Details</summary>

- First buildable Nytrix launcher and runtime scaffold, with CMake, build tooling
  and smoke tests.

</details>
