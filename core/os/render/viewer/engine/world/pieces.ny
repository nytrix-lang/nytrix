;; Stand-alone pieces of a place. A piece is one table of hooks; the world
;; pass runs whatever has been added, in the order it was added, and never
;; names a piece itself. A game adds its own next to its engine hooks:
;;
;;   use core.os.render.viewer.engine.world.pieces as pieces
;;   pieces.install("fountain",{"sheer":_fountain_sheer,"release":_fountain_release})
;;
;; Every hook takes and returns `any`, and all are optional:
;;   solid(d)      draw with the solid world, before anything see-through
;;   far(d)        draw first among what is see-through, behind the rest
;;   sheer(d)      draw see-through parts, after solids and glass
;;   struck(d,at)  a round landed at `at`; true when the piece took it
;;   crisp(step)   particles drawn after antialiasing (see engine/game.ny)
;;   release()     free what the piece holds on the GPU
;; `d` is the state of play (physics state["drill"]).
module core.os.render.viewer.engine.world.pieces(install, solid, far, sheer, struck, crisp, release)
use core

mut list _names=[]
mut list _tables=[]

fn install(str name,dict hooks) {
   "Add a piece. One of the same name is replaced and keeps its place."
   for i in range(_names.len) {
      if to_str(_names[i])==name { _tables[i]=hooks return }
   }
   _names=_names.append(name)
   _tables=_tables.append(hooks)
}

@effects(all)
fn _each(str hook,any d) {
   for i in range(_tables.len) {
      def dict piece=_tables[i]
      if !piece.contains(hook) { continue }
      def fnptr f=piece.get(hook)
      _=f(d)
   }
}

@effects(all)
fn solid(dict d) { _each("solid",d) }

@effects(all)
fn far(dict d) { _each("far",d) }

@effects(all)
fn sheer(dict d) { _each("sheer",d) }

@effects(all)
fn struck(dict d,list at) bool {
   for i in range(_tables.len) {
      def dict piece=_tables[i]
      if !piece.contains("struck") { continue }
      def fnptr f=piece.get("struck")
      if bool(f(d,at)) { return true }
   }
   false
}

@effects(all)
fn crisp(int step) bool {
   "True when a piece has something waiting for that step."
   mut bool any_left=false
   for i in range(_tables.len) {
      def dict piece=_tables[i]
      if !piece.contains("crisp") { continue }
      def fnptr f=piece.get("crisp")
      if bool(f(step)) { any_left=true }
   }
   any_left
}

@effects(all)
fn release() {
   for i in range(_tables.len) {
      def dict piece=_tables[i]
      if !piece.contains("release") { continue }
      def fnptr f=piece.get("release")
      _=f()
   }
}
