;; The engine's side of the engine/game boundary.
;;
;; The engine runs scenes, the player body, cameras, rendering and the
;; editor. A game adds what makes a place playable: its scene recipes, the
;; rules that run each frame, its world pieces and its HUD. A game is one
;; file that registers a hook table here before the engine starts:
;;
;;   use core.os.render.viewer.engine.game as game
;;   game.register({"name":"My game","is_scene":my_is_scene,...})
;;
;; Every hook takes and returns `any` (a typed fnptr parameter does not
;; survive the dynamic call; cast inside the hook). A missing hook falls
;; back to the neutral default below, so a game provides only what it uses
;; and the engine with no game registered is a plain scene viewer.
;;
;; Plain values in the table: name (shown in the editor), play (true: a host
;; with no file to open walks straight into the startup scene's entry).
;; The game keeps its per-play state in physics state["drill"], which its
;; update hook creates; the engine's HUD and world passes run while it exists.
;;
;; Hooks, grouped by who calls them:
;;   Scenes   is_scene(spec) title(spec) prepare(spec,live_ground) startup()
;;            info(spec) previews() console(cmd,parts) scene_key(spec,live_ground)
;;   World    water(x,y,z) ground(x,z) outside(x,z) indoors(x,y,z) underground(x,y,z)
;;            surface(x,y,z)
;;   Play     start() update(state,body,eye,q,tree,sim,dt) background(d,body,dt,fallen)
;;            punch(d,dt) resolve_shot(state,body,q,tree) recall(d,body,sim)
;;            cross(d,body,sim,q,tree,dt) traversal(spec) optic(d,slot)
;;            platforms(state,body,nodes,q,dt) platforms_after(state,body)
;;            mine_context(state,body,sim,eye,forward) frame(state,body,practice,dt)
;;            drift(eye,dt) keypad(d,code)
;;   Draw     draw_world(state,world) draw_held(state,world) view_link(state,eye) straddle(state)
;;            subview(state) subview_done(state,req)
;;            hud(state,font,big,w,h,free,vp)
;;            inspect_pick(state) inspect_step(state,sx,sy) wheel_pick(state)
;;            backdrop_prepare() backdrop_ready(scene) sky_frame(x,y,z)
;;            backdrop_draw(args) release_play() release_gpu()
;;   Editor   panel(scene)
module core.os.render.viewer.engine.game(register, registered, name, hook_has, autoplay,
   is_scene, title, prepare, scene_key, startup, info, previews, console,
   water, ground, outside, indoors, underground, surface,
   start, update, background, punch, resolve_shot, recall, cross, traversal, optic,
   vehicle, platforms, platforms_after, mine_context, frame, drift, keypad,
   draw_ground, draw_water, draw_world, draw_crisp, draw_held, held_apart, set_held_apart, view_link, straddle, draw_shadow, apertures, subview, subview_done, in_subview, set_subview, hud, inspect_pick, inspect_step, wheel_pick,
   backdrop_prepare, backdrop_ready, sky_frame, backdrop_draw, release_play, release_gpu, release_destination, communication,
   panel, NO_WATER)
use core
use core.os.render.viewer.interface.toolkit.gui as gui

;; Water level when the game has no sea: far below any floor.
def f64 NO_WATER = -1.0e9
mut dict _hooks = {}

fn register(dict hooks) {
   "Install a game's hook table. Call before the engine or editor starts; a later call replaces it."
   _hooks = hooks
}

fn registered() bool { _hooks.len > 0 }

fn name() str { to_str(_hooks.get("name", "")) }

fn hook_has(str key) bool { _hooks.contains(key) }

fn autoplay() bool { bool(_hooks.get("play",false)) }

@effects(all)
fn _c0(str k) any { def fnptr f=_hooks.get(k) f() }

@effects(all)
fn _c1(str k,any a) any { def fnptr f=_hooks.get(k) f(a) }

@effects(all)
fn _c2(str k,any a,any b) any { def fnptr f=_hooks.get(k) f(a,b) }

@effects(all)
fn _c3(str k,any a,any b,any c) any { def fnptr f=_hooks.get(k) f(a,b,c) }

@effects(all)
fn _c4(str k,any a,any b,any c,any d) any { def fnptr f=_hooks.get(k) f(a,b,c,d) }

@effects(all)
fn _c5(str k,any a,any b,any c,any d,any e) any { def fnptr f=_hooks.get(k) f(a,b,c,d,e) }

@effects(all)
fn _c6(str k,any a,any b,any c,any d,any e,any g) any { def fnptr f=_hooks.get(k) f(a,b,c,d,e,g) }

@effects(all)
fn _c7(str k,any a,any b,any c,any d,any e,any g,any h) any { def fnptr f=_hooks.get(k) f(a,b,c,d,e,g,h) }

;; ---- Scenes ---------------------------------------------------------------
@effects(all)
fn is_scene(str spec) bool {
   "True when the spec names a scene the game builds itself (no file on disk)."
   if spec.len==0 || !hook_has("is_scene") { return false }
   bool(_c1("is_scene", spec))
}

@effects(all)
fn title(str spec) str {
   if !hook_has("title") { return spec }
   to_str(_c1("title", spec))
}

@effects(all)
fn prepare(str spec,bool live_ground) dict {
   "Build a game scene: {path} of a glTF the engine then loads, or {error}. Runs on a loader thread."
   if !hook_has("prepare") { return {"error":"No game builds "+spec} }
   def r=_c2("prepare", spec, live_ground)
   is_dict(r) ? r : {"error":"The game returned no scene for "+spec}
}

@effects(all)
fn scene_key(str spec,bool live_ground) str {
   "Digest of everything a game scene is built from (its generator code included), or empty. After a live code swap the engine rebuilds the scene in place when this changed."
   if !hook_has("scene_key") { return "" }
   to_str(_c2("scene_key", spec, live_ground))
}

fn startup() str {
   "The scene to open when nothing was asked for, or empty."
   if !hook_has("startup") { return "" }
   to_str(_c0("startup"))
}

@effects(all)
fn info(str spec) dict {
   "What the engine needs to know about a game scene: playable (F2/F5 walk), practice (game rules run), entries (camera names that start play), backdrop (the game draws sky, terrain and water)."
   if spec.len==0 || !hook_has("info") { return {} }
   def r=_c1("info", spec)
   is_dict(r) ? r : {}
}

@effects(all)
fn previews() list {
   if !hook_has("previews") { return [] }
   def r=_c0("previews")
   is_list(r) ? r : []
}

@effects(all)
fn console(str cmd,list parts) dict {
   "A console command the game owns: {} when not its own, else {log:[..], load:spec}."
   if !hook_has("console") { return {} }
   def r=_c2("console", cmd, parts)
   is_dict(r) ? r : {}
}

;; ---- World queries ----------------------------------------------------------
@effects(all)
fn water(f64 x,f64 y,f64 z) f64 {
   if !hook_has("water") { return NO_WATER }
   float(_c3("water", x, y, z))
}

@effects(all)
fn ground(f64 x,f64 z) f64 {
   if !hook_has("ground") { return NO_WATER }
   float(_c2("ground", x, z))
}

@effects(all)
fn outside(f64 x,f64 z) f64 {
   "How far the point lies outside the game's built area (0 inside)."
   if !hook_has("outside") { return 0.0 }
   float(_c2("outside", x, z))
}

@effects(all)
fn indoors(f64 x,f64 y,f64 z) bool {
   "True where no sunlight reaches (the renderer may drop the sun there)."
   if !hook_has("indoors") { return false }
   bool(_c3("indoors", x, y, z))
}

@effects(all)
fn underground(f64 x,f64 y,f64 z) bool {
   "True where the game's live halls are (exhibits there move every frame)."
   if !hook_has("underground") { return false }
   bool(_c3("underground", x, y, z))
}

@effects(all)
fn surface(f64 x,f64 y,f64 z) str {
   "Footstep material outdoors, e.g. grass, sand, rock."
   if !hook_has("surface") { return "grass" }
   to_str(_c3("surface", x, y, z))
}

;; ---- Play -------------------------------------------------------------------
@effects(all)
fn start() { if hook_has("start") { _=_c0("start") } }

@effects(all)
fn update(dict state,dict body,list eye,ptr q,ptr tree,dict sim,f64 dt) {
   "The game's rules for one player frame (shots, pickups, enemies, doors)."
   if hook_has("update") { _=_c7("update", state, body, eye, q, tree, sim, dt) }
}

@effects(all)
fn background(dict d,dict body,f64 dt,bool fallen) {
   if hook_has("background") { _=_c4("background", d, body, dt, fallen) }
}

@effects(all)
fn punch(dict d,f64 dt) list {
   "View kick [pitch, yaw] in degrees for this frame."
   if !hook_has("punch") { return [0.0,0.0] }
   def r=_c2("punch", d, dt)
   is_list(r) && r.len==2 ? r : [0.0,0.0]
}

@effects(all)
fn resolve_shot(dict state,dict body,ptr q,ptr tree) {
   if hook_has("resolve_shot") { _=_c4("resolve_shot", state, body, q, tree) }
}

@effects(all)
fn recall(dict d,dict body,dict sim) bool {
   "Move the player to the current checkpoint."
   if !hook_has("recall") { return false }
   bool(_c3("recall", d, body, sim))
}

@effects(all)
fn cross(dict d,dict body,dict sim,ptr q,ptr tree,f64 dt) bool {
   "Teleport-style crossings (gates); true when the player moved."
   if !hook_has("cross") { return false }
   bool(_c6("cross", d, body, sim, q, tree, dt))
}

@effects(all)
fn traversal(str spec) dict {
   "Ropes, ladders, zips and poles the controller can use in the scene `spec`."
   if !hook_has("traversal") { return {} }
   def r=_c1("traversal", spec)
   is_dict(r) ? r : {}
}

@effects(all)
fn optic(dict d,int slot) int {
   "Sight on the held weapon: 0 none, 2 scope, 3 long scope."
   if !hook_has("optic") { return 0 }
   int(_c2("optic", d, slot))
}

@effects(all)
fn vehicle(dict state,dict body,dict sim,ptr q,ptr tree,f64 dt) bool {
   hook_has("vehicle") && bool(_c6("vehicle",state,body,sim,q,tree,dt))
}

@effects(all)
fn platforms(dict state,dict body,list nodes,ptr q,f64 dt) {
   if hook_has("platforms") { _=_c5("platforms", state, body, nodes, q, dt) }
}

@effects(all)
fn platforms_after(dict state,dict body) {
   if hook_has("platforms_after") { _=_c2("platforms_after", state, body) }
}

@effects(all)
fn mine_context(dict state,dict body,dict sim,list eye,list forward) {
   if hook_has("mine_context") { _=_c5("mine_context", state, body, sim, eye, forward) }
}

@effects(all)
fn frame(dict state,dict body,bool practice,f64 dt) {
   "Per-frame sound and feel of play (weapons, surroundings)."
   if hook_has("frame") { _=_c4("frame", state, body, practice, dt) }
}

@effects(all)
fn drift(list eye,f64 dt) {
   "The free camera moves through a running game."
   if hook_has("drift") { _=_c2("drift", eye, dt) }
}

@effects(all)
fn keypad(dict d,str code) bool {
   "A code typed on an in-world keypad; true when it opened something."
   if !hook_has("keypad") { return false }
   bool(_c2("keypad", d, code))
}

;; ---- Draw -------------------------------------------------------------------
@effects(all)
fn draw_ground(dict state,list world) {
   "Depth-writing terrain, before the deferred sky."
   if hook_has("draw_ground") { _=_c2("draw_ground",state,world) }
}

@effects(all)
fn draw_water(dict state,any world) bool {
   "Water over the finished picture. Without a transform, true if any is in view."
   hook_has("draw_water") && int(_c2("draw_water",state,world))>0
}

@effects(all)
fn draw_crisp(int step) bool {
   "Small moving particles after the antialiasing. 1: keep them back, 0: stop, 2: any waiting? 3: draw them."
   hook_has("draw_crisp") && int(_c1("draw_crisp",step))>0
}

@effects(all)
fn draw_world(dict state,list world) {
   "Unlit game pieces drawn after the scene (targets, platforms, effects)."
   if hook_has("draw_world") { _=_c2("draw_world", state, world) }
}

mut bool _held_apart=false

fn held_apart() bool { _held_apart }

fn set_held_apart(bool on) {
   "While on, draw_world leaves out the player's weapon; the engine draws it cut at a gate through draw_held."
   _held_apart=on
}

@effects(all)
fn draw_held(dict state,list world) {
   if hook_has("draw_held") { _=_c2("draw_held", state, world) }
}

@effects(all)
fn view_link(dict state,list eye) list {
   "The world link [ring here, ring there, scene] the eye is beyond, or empty."
   if !hook_has("view_link") { return [] }
   def value=_c2("view_link",state,eye)
   is_list(value) ? value : []
}

@effects(all)
fn straddle(dict state) list {
   "[link, side] while the body reaches through a world gate, or empty."
   if !hook_has("straddle") { return [] }
   def value=_c1("straddle",state)
   is_list(value) ? value : []
}

@effects(all)
fn draw_shadow(dict scene,list world) {
   "Submit additional game casters to the sun pass."
   if hook_has("draw_shadow") { _=_c2("draw_shadow",scene,world) }
}

@effects(all)
fn apertures(dict state) list {
   if !hook_has("apertures") { return [] }
   def value=_c1("apertures",state)
   is_list(value) ? value : []
}

;; A second camera inside the frame (a rifle scope): subview(state) returns
;; {} or {"from","dir","up" (source space), "power", "rect":[x,y,w,h] px}.
;; The engine redraws the world from there, magnified by power about the
;; point on screen that `dir` projects to, into rect only; draw_world runs
;; again with in_subview() true. subview_done(state,req) then draws over it
;; (the lens mask and reticle) with the frame from before the pass captured.
mut bool _pip_on=false

fn in_subview() bool { _pip_on }

fn set_subview(bool on) { _pip_on=on }

@effects(all)
fn subview(dict state) dict {
   if !hook_has("subview") { return {} }
   def r=_c1("subview", state)
   is_dict(r) ? r : {}
}

@effects(all)
fn subview_done(dict state,dict req) {
   if hook_has("subview_done") { _=_c2("subview_done", state, req) }
}

@effects(all)
fn hud(dict state,any font,any big,f64 w,f64 h,bool free,list vp) {
   if hook_has("hud") { _=_c7("hud", state, font, big, w, h, free, vp) }
}

@effects(all)
fn inspect_pick(dict state) list {
   if !hook_has("inspect_pick") { return [] }
   def r=_c1("inspect_pick", state)
   is_list(r) ? r : []
}

@effects(all)
fn inspect_step(dict state,int sx,int sy) list {
   if !hook_has("inspect_step") { return [] }
   def r=_c3("inspect_step", state, sx, sy)
   is_list(r) ? r : []
}

@effects(all)
fn wheel_pick(dict state) int {
   "Weapon wheel choice: slot index, -1 hands, -3 wings, < -3 none."
   if !hook_has("wheel_pick") { return -9 }
   int(_c1("wheel_pick", state))
}

@effects(all)
fn backdrop_prepare() { if hook_has("backdrop_prepare") { _=_c0("backdrop_prepare") } }

@effects(all)
fn backdrop_ready(dict scene) bool {
   "True when the game draws this scene's terrain, water and sky frame."
   if !hook_has("backdrop_ready") || !bool(info(to_str(scene.get("procedural_spec",""))).get("backdrop",false)) { return false }
   bool(_c1("backdrop_ready", scene))
}

@effects(all)
fn sky_frame(f64 x,f64 y,f64 z) list {
   if !hook_has("sky_frame") { return [] }
   def r=_c3("sky_frame", x, y, z)
   is_list(r) ? r : []
}

@effects(all)
fn backdrop_draw(list args) bool {
   "args: [projection, eye x, y, z, forward x, y, z, scale, tx, ty, tz, phase]."
   if !hook_has("backdrop_draw") { return false }
   bool(_c1("backdrop_draw", args))
}

@effects(all)
fn release_play() { if hook_has("release_play") { _=_c0("release_play") } }

@effects(all)
fn communication(any scene,bool held,f64 dt) {
   if hook_has("communication") { _=_c3("communication",scene,held,dt) }
}

@effects(all)
fn release_destination(str spec) { if hook_has("release_destination") { _=_c1("release_destination",spec) } }

@effects(all)
fn release_gpu() { if hook_has("release_gpu") { _=_c0("release_gpu") } }

;; ---- Editor -----------------------------------------------------------------
@effects(all)
fn panel(any scene) {
   "The editor's Game section."
   if hook_has("panel") { _=_c1("panel", scene) return }
   gui.text_colored("No game registered. A game registers its hooks with engine.game.","text_dim")
}
