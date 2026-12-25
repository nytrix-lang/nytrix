<!-- nytrix-doc: {"audience":"user","featured":true,"group":"project","order":530,"summary":"Release highlights and notable changes for each version."} -->
# Changelog

Major features, capabilities and performance improvements across Nytrix releases.
Expanded release notes cover the underlying engineering and correctness work.
Versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Performance figures are recorded release measurements, not fresh benchmarks.

## [0.13.0] - 2026-12-24

- **Museum and construction:** explore redesigned halls and training areas, with
  two tabletop exhibits where blocks can be placed, broken and rebuilt.
- **World appearance:** clearer water, refined terrain, fuller vegetation and
  improved shadows give the island more natural detail.
- **Player movement:** swimming, flight, climbing and equipment handling share
  more consistent character poses and keyboard or controller behaviour.
- **Program reliability:** native execution handles complex values, script
  entrypoints and module boundaries more consistently.
- **Decompiler:** added ARM32 support and cleaner recovered control flow make more
  native programs readable.
- **Performance:** scene loading, rendering and memory management have
  improvements backed by recorded measurements.
- **Tools and documentation:** applications, examples and guides have clearer
  locations, updated workflows and more reliable links.

<details>
<summary>Details</summary>

### Engine and games

- The engine no longer imports Museum code. `engine/game.ny` is a hook registry
  for scenes, world queries, play rules, world drawing, HUD, editor panel and
  keypad; `museum/game.ny` registers the Museum, and `etc/labs/editor.ny` does
  so by default. `etc/labs/demo/game.ny` runs the Museum as one game file and
  `etc/labs/demo/beacons.ny` is a second, self-contained game built from its own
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
- The player rig is bound in a true T-pose. Weapon holds are solved from each
  mesh at first use and cached; no finger bone ends inside a weapon.
- The ragdoll has hinged elbows and elliptical hip and shoulder limits. Running
  out of health leaves the body down for 3 s before respawning at the current
  checkpoint.

### Weapons and gameplay

- The belt holds pistols, rifles, a shotgun and a katana.
  Attachments cover Muzzle, Rail, Optic, Magazine and Stock mounts; utility
  muzzles turn any gun into the Gravity, Gates, Grapple or Launcher tool. Rifles
  offer their own stock positions, magazines change size on the gun, and
  credits unlock attachments once.
- Magnifying scopes zoom inside the lens while the rest of the view takes only
  part of the power (`NY_SCOPE_LENS=0` restores the whole-view zoom).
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


This section was cut from a working tree that held roughly 1,850 uncommitted
paths from several sessions; the bullets above describe the parts that were
inspected. Figures from `changelog_audit.py --from HEAD --worktree`: 1660 files
changed, +33228 / -93378 lines, 1055 test fixture paths removed (reorganised),
28 stdlib modules removed from their old paths (moved), largest areas: tests,
stdlib os, frontend lowering, backend optimizer passes, math/crypto/parsers.
Several items listed here were not individually verified by a full test run;
the commit body records the gate state.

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

- Development period: 2026-12-06–2026-12-13 (`4ae28c6a..24351b78`), 172 commits,
  84 fixture files and 66 standard-library modules added.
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

- Development period: 2026-09-09–2026-12-06.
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
