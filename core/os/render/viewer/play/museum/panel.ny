;; The editor's Game section: the live play state next to the scene tools.
;; Hierarchy edits the level; this edits the game running in it: the
;; player, progress, doors and the traversal pieces, with a jump to each.
;; Every change goes through the same state the game reads (the pause
;; menu's recall and reset flags, the drill dict, the vitals), so nothing
;; here needs its own save path.
module core.os.render.viewer.play.museum.panel(draw)
use core
use core.os.render.viewer.play.museum.guide as guide
use core.math (abs)
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.play.museum.voxel as voxel
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.play.museum.looks as looks
use core.os.render.viewer.engine.world.parts.doors as doors
use core.os.render.viewer.engine.world.parts.ropes as ropes
use core.os.render.viewer.engine.world.player.vitals as vitals

fn _f1(any v) str {
   def f64 x=float(v)
   def int k=int(x*10.0+(x<0.0 ? -0.5 : 0.5))
   def str s=to_str(k/10)+"."+to_str(abs(k%10))
   k<0 && k> -10 ? "-"+s : s
}

fn _xyz(f64 x,f64 y,f64 z) str { _f1(x)+", "+_f1(y)+", "+_f1(z) }

;; Put the player at a point, at rest, and let the walker find the floor.
fn _teleport(dict b,f64 x,f64 y,f64 z) {
   b["x"]=x b["y"]=y b["z"]=z
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0
   b["ground"]=false
   b["placed"]=false
}

fn _go(str id,dict b,f64 x,f64 y,f64 z) {
   gui.same_line()
   if gui.button(id,"Go",44.0*gui.scale()) { _teleport(b,x,y,z) }
}

fn _player(dict state,dict b) {
   if !gui.collapsing_header("game_player","Player",true) { return }
   gui.text_colored("At "+_xyz(float(b["x"]),float(b["y"]),float(b["z"]))+(b.get("ground",false) ? "  ground" : "  air"),"text_dim")
   def v=vitals.of(state)
   gui.text_colored("Health "+to_str(int(float(v.get("health",1.0))*100.0))+"%  shield "+to_str(int(float(v.get("shield",0.0))*100.0))+"%","text_dim")
   if gui.button("game_heal","Heal") { v["health"]=1.0 v["hurt"]=0.0 }
   gui.same_line()
   if gui.button("game_shield","Shield") { v["shield"]=1.0 }
   gui.same_line()
   if gui.button("game_recall","Checkpoint") { state["pause_recall"]=true }
   def bool wings=state.get("wings",false)
   def bool now=gui.checkbox("game_wings","Wings",wings)
   if now!=wings { state["wings"]=now if !now && b.get("gliding",false) { b["gliding"]=false } }
}

fn _progress(dict state,dict d) {
   if !gui.collapsing_header("game_progress","Progress",true) { return }
   gui.text_colored("Credits "+to_str(int(d.get("credits",0)))+"  XP "+to_str(int(d.get("xp",0)))+"  checkpoint "+to_str(int(d.get("checkpoint",-1))),"text_dim")
   if gui.button("game_credits","+100 credits") { d["credits"]=int(d.get("credits",0))+100 }
   gui.same_line()
   if gui.button("game_xp","+100 XP") { d["xp"]=int(d.get("xp",0))+100 }
   def bool key=d.get("vault_key",false)
   def bool key2=gui.checkbox("game_key","Vault key",key)
   if key2!=key { d["vault_key"]=key2 }
   def bool code=d.get("door_code",false)
   def bool code2=gui.checkbox("game_code","Keypad code entered",code)
   if code2!=code { d["door_code"]=code2 }
   def f64 scale=float(d.get("time_scale",1.0))
   def f64 s2=gui.slider_float("game_time","Time scale",scale,0.1,2.0)
   if s2!=scale { d["time_scale"]=s2 }
   if gui.button("game_reset","Reset progress") { state["pause_reset"]=true }
}

fn _doors(dict d,dict b) {
   if !gui.collapsing_header("game_doors","Doors",false) { return }
   def list all=doors.all()
   def list open=d.get("door_open",[])
   for i in range(all.len) {
      def c=all[i]
      def bool ax=float(c[6])>0.5
      def f64 x=ax ? float(c[1]) : float(c[0]),z=ax ? float(c[0]) : float(c[1])
      def f64 lock=float(c[7])
      def str kind=lock>1.5 ? "keypad "+doors.CODE : (lock>0.5 ? "vault key" : "open")
      def int pct=open.len>i ? int(float(open[i])*100.0) : 0
      gui.text("Door "+to_str(i)+"  "+kind+"  "+to_str(pct)+"% open")
      ;; Stand 1.6 m in front of the door, on its open side.
      _go("game_door_"+to_str(i),b,ax ? x : x-1.6,float(c[3])+0.2,ax ? z-1.6 : z)
   }
}

fn _traversal(dict b) {
   if !gui.collapsing_header("game_traversal","Traversal",false) { return }
   def list ladders=ropes.ladders()
   for i in range(ladders.len) {
      def l=ladders[i]
      gui.text("Ladder "+to_str(i)+"  "+_f1(float(l[3])-float(l[2]))+" m")
      _go("game_ladder_"+to_str(i),b,float(l[0])+float(l[4])*0.8,float(l[2])+0.2,float(l[1])+float(l[5])*0.8)
   }
   def list rope=ropes.anchors()
   for i in range(rope.len) {
      def r=rope[i]
      gui.text("Rope "+to_str(i))
      _go("game_rope_"+to_str(i),b,float(r[0]),float(r[3]),float(r[2])+0.2)
   }
   def list zip=ropes.zips()
   for i in range(zip.len) {
      def z=zip[i]
      gui.text("Zipline "+to_str(i)+"  top")
      _go("game_zip_"+to_str(i),b,float(z[0])-0.7,float(z[1])-2.0,float(z[2]))
   }
   def list pole=ropes.poles()
   for i in range(pole.len) {
      def p=pole[i]
      gui.text("Pole "+to_str(i))
      _go("game_pole_"+to_str(i),b,float(p[0])+0.6,float(p[2])+0.2,float(p[1]))
   }
}

fn draw(any scene) {
   "Draw the Game section for the active scene's play state."
   looks.draw()
   def state=is_dict(scene) ? scene.get("physics",0) : 0
   if !is_dict(state) || !is_dict(state.get("player",0)) || !state["player"].contains("x") {
      gui.text_colored("No game running. Open museum:park or museum:lab and walk in to edit play.","text_dim")
      return
   }
   def dict b=state["player"]
   ;; The first game step makes the state of play, and everything else takes
   ;; its presence to mean that play has begun: never create it here.
   def dict d=is_dict(state.get("drill",0)) ? state["drill"] : {}
   def here=scene.get("procedural_spec","")
   if here==route.lab || here==route.park || here==route.quarry {
      gui.text_colored(route.title(here)+"  ·  Esc to change world","text_dim")
      if here==route.quarry {
         def stats=voxel.stats()
         gui.text_colored(to_str(stats[0])+" / "+to_str(stats[1])+" chunks   "+to_str(stats[2]/1000)+"k triangles","text_dim")
      }
   }
   if here==route.lab { guide.draw(state,b,d) }
   _player(state,b)
   _progress(state,d)
   if here==route.quarry { return }
   _doors(d,b)
   _traversal(b)
}
