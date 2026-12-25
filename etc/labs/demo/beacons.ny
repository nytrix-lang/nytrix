#!/usr/bin/env ny
;; Keywords: game engine editor demo beacons
;; Beacons: a second game on the engine, to show that a game is one file.
;;
;; Walk a walled field and light the five beacons by standing at each
;; one. The time from the first step to the last beacon is the score; the
;; editor's Game section (F4, then Game) shows the run and can reset it.
;;
;; Everything game-specific is in this file: the scene recipe, the rules,
;; the world pieces, the HUD and the editor panel. The engine supplies the
;; window, the player body and camera, physics and rendering; the editor
;; hosts it. Nothing here comes from the Museum but its recipe compiler.
;;
;;   ny etc/labs/demo/beacons.ny          play (F4: editor, F2: free camera)
;;   ny etc/labs/demo/beacons.ny --edit   open the editor first
use core
use core.os (exit)
use core.os.args as args
use core.math (sqrt,sin,abs)
use core.str as str
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.source as source
use core.os.render as gfx
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.engine.world.solid as solid
use core.os.render.viewer.museum.author as author
use core.os.render.viewer.engine.game as engine
use core.os.render.viewer.editor.runtime as editor

def str FIELD="beacons:field"
def str ENTRY="Beacons / Start"
;; Beacon spots on the field, in metres; standing within REACH lights one.
def list SPOTS=[[8.0,0.0,-6.0],[-9.0,0.0,-10.0],[-12.0,0.0,6.0],[3.0,0.0,14.0],[14.0,0.0,9.0]]
def f64 REACH=1.4

;; ---- Scene recipe ------------------------------------------------------------

fn _finish(str name,list color,f64 roughness,list glow=[]) dict {
   def dict m={"name":name,"pbrMetallicRoughness":{"baseColorFactor":color,"roughnessFactor":roughness,"metallicFactor":0.0}}
   if glow.len==3 { m["emissiveFactor"]=glow }
   m
}

fn _box(list objects,str name,str finish,list at,list size) list {
   objects.append({"name":name,"primitive":"box","material":finish,"translation":at,"scale":size,
      "extras":{"physics":"static","shape":"box"}})
}

fn _recipe() dict {
   mut list objects=[]
   objects=_box(objects,"Field / Ground","turf",[0.0,-0.17,0.0],[40.0,0.34,40.0])
   for side in [-1.0,1.0] {
      objects=_box(objects,"Field / Wall","stone",[20.0*side,0.8,0.0],[0.4,1.6,40.0])
      objects=_box(objects,"Field / Wall","stone",[0.0,0.8,20.0*side],[40.0,1.6,0.4])
   }
   ;; Cover between the beacons, so the route needs a little thought.
   def list crates=[[3.0,-2.0,2.0],[-4.0,-4.0,1.2],[-6.0,9.0,1.6],[9.0,3.0,1.0],[0.0,8.0,2.4],[10.0,-12.0,1.4]]
   for c in crates {
      def f64 h=float(c[2])
      objects=_box(objects,"Field / Crate","crate",[float(c[0]),h*0.5,float(c[1])],[1.8,h,1.8])
   }
   for i in range(SPOTS.len) {
      def list p=SPOTS[i]
      objects=_box(objects,"Beacon / Plinth "+to_str(i),"plinth",[float(p[0]),0.05,float(p[2])],[1.6,0.1,1.6])
   }
   {"name":"Beacons","version":1,"chamber":true,"objects":objects,"exhibits":[],"details":[],"geometry":{},
    "materials":{"turf":_finish("Field / turf",[0.30,0.42,0.22,1.0],0.92),
       "stone":_finish("Field / stone",[0.58,0.56,0.52,1.0],0.8),
       "crate":_finish("Field / crate",[0.55,0.38,0.20,1.0],0.7),
       "plinth":_finish("Beacon / plinth",[0.20,0.22,0.26,1.0],0.5,[0.05,0.10,0.16])},
    "rigs":[{"variant":"motion","position":[0.0,0.0,0.0]}],
    "cameras":[{"name":ENTRY,"eye":[0.0,1.7,4.0],"target":[4.0,1.2,-6.0],"fov":60.0},
       {"name":"Beacons / Overview","eye":[0.0,30.0,26.0],"target":[0.0,0.0,0.0],"fov":50.0}],
    "lights":[{"name":"Sun","type":"directional","color":[1.0,0.95,0.86],"intensity":3.2,
       "rotation":[-0.46194,-0.331414,-0.191342,0.800103]}]}
}

fn _is_scene(any spec) any { to_str(spec)==FIELD }

fn _title(any spec) any { "Beacons" }

fn _prepare(any spec,any live_ground) any {
   def dict model=author.create("",{"recipe":_recipe()})
   if !bool(model.get("ok",false)) { return {"error":model.get("error","Beacons: generation failed")} }
   def blob=compose.encode_model(model)
   if blob.len==0 { return {"error":"Beacons: encoding failed"} }
   def str file=source.register_memory("Beacons",blob)
   file=="" ? {"error":"Beacons: could not register the scene"} : {"path":file,"name":"Beacons"}
}

fn _startup() any { FIELD }

fn _info(any spec) any {
   to_str(spec)==FIELD ? {"playable":true,"practice":true,"entries":[ENTRY]} : {}
}

;; ---- Rules -------------------------------------------------------------------

fn _fresh() dict { {"lit":[false,false,false,false,false],"count":0,"clock":0.0,"running":false,"best":-1.0,"pulse":0.0} }

;; state["drill"] is the game's play dict (engine/game.ny).
fn _run(dict state) dict {
   if !is_dict(state.get("drill",0)) || !state["drill"].contains("lit") { state["drill"]=_fresh() }
   state["drill"]
}

fn _update(any state,any body,any eye,any q,any tree,any sim,any dt) any {
   def dict d=_run(state)
   def dict b=body
   if !b.contains("x") { return 0 }
   def f64 step=float(dt)
   d["pulse"]=float(d["pulse"])+step
   def int count=int(d["count"])
   if count>=SPOTS.len { return 0 }
   def f64 x=float(b["x"]),z=float(b["z"])
   if !bool(d["running"]) && (abs(float(b.get("vx",0.0)))+abs(float(b.get("vz",0.0)))>0.3) { d["running"]=true }
   if bool(d["running"]) { d["clock"]=float(d["clock"])+step }
   def list lit=d["lit"]
   for i in range(SPOTS.len) {
      if bool(lit[i]) { continue }
      def list p=SPOTS[i]
      def f64 dx=x-float(p[0]),dz=z-float(p[2])
      if sqrt(dx*dx+dz*dz)<REACH {
         lit[i]=true
         d["count"]=count+1
         if count+1==SPOTS.len {
            def f64 t=float(d["clock"])
            if float(d["best"])<0.0 || t<float(d["best"]) { d["best"]=t }
            d["running"]=false
         }
         break
      }
   }
   0
}

fn _seconds(f64 t) str { str.to_fixed(t,1)+" s" }

;; ---- World and HUD -----------------------------------------------------------

fn _draw_world(any state,any world) any {
   def dict s=state
   if !is_dict(s.get("drill",0)) || !s["drill"].contains("lit") { return 0 }
   def dict d=s["drill"]
   def list lit=d["lit"]
   def f64 pulse=float(d["pulse"])
   for i in range(SPOTS.len) {
      def list p=SPOTS[i]
      def bool on=bool(lit[i])
      def f64 h=on ? 3.2 : 1.2+0.15*sin(pulse*3.0+float(i))
      def list tint=on ? [1.0,0.78,0.28] : [0.32,0.62,1.0]
      solid.box([float(p[0]),0.1+h*0.5,float(p[2])],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],0.28,h,0.28,tint)
   }
   solid.flush()
   0
}

fn _hud(any state,any font,any big,any w,any h,any free,any vp) any {
   def dict s=state
   if !is_dict(s.get("drill",0)) || !s["drill"].contains("lit") { return 0 }
   def dict d=s["drill"]
   def int f=int(font),g=int(big)
   def f64 u=gfx.font_line_height(f)/18.0
   def int count=int(d["count"])
   def str title=count>=SPOTS.len ? "All beacons lit" : "Beacons "+to_str(count)+" / "+to_str(SPOTS.len)
   mut str line=_seconds(float(d["clock"]))
   if float(d["best"])>=0.0 { line=line+"   best "+_seconds(float(d["best"])) }
   def f64 tall=gfx.font_line_height(g),x=24.0*u,y=22.0*u
   def f64 wide=float(gfx.measure_text_fast(g,title)[0])
   _=gfx.draw_rect_sharp(x-12.0*u,y-8.0*u,wide+24.0*u,tall+gfx.font_line_height(f)+22.0*u,gui.theme_color_alpha("popup",0.82),6.0*u)
   _=gfx.draw_text(g,title,x,y,count>=SPOTS.len ? gui.accent() : gui.theme_color("text"))
   _=gfx.draw_text(f,line,x,y+tall+6.0*u,gui.theme_color("text_dim"))
   0
}

;; ---- Editor panel ------------------------------------------------------------

fn _panel(any scene) any {
   def physics=is_dict(scene) ? scene.get("physics",0) : 0
   if !is_dict(physics) || !is_dict(physics.get("drill",0)) || !physics["drill"].contains("lit") {
      gui.text_colored("Walk into the field to start a run.","text_dim")
      return 0
   }
   def dict d=physics["drill"]
   gui.text("Lit "+to_str(int(d["count"]))+" of "+to_str(SPOTS.len)+"   "+_seconds(float(d["clock"])))
   if float(d["best"])>=0.0 { gui.text_colored("Best "+_seconds(float(d["best"])),"text_dim") }
   if gui.button("beacons_reset","New run") {
      def f64 best=float(d["best"])
      physics["drill"]=_fresh()
      physics["drill"]["best"]=best
   }
   0
}

fn hooks() dict {
   {"name":"Beacons","is_scene":_is_scene,"title":_title,"prepare":_prepare,"startup":_startup,
    "info":_info,"update":_update,"draw_world":_draw_world,"hud":_hud,"panel":_panel}
}

#main {
   def dict h=hooks()
   h["play"]=!args.flag("--edit")
   engine.register(h)
   exit(editor.run({},true))
}
