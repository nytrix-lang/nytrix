;; Digging and placing blocks with the empty hand or the block tool.
module core.os.render.viewer.engine.world.player.mining(mine_input, mine_context, mine_material, mine_update)
use core
use core.os.render.viewer.graphics.voxel.stamps as stamps
use core.os.render.viewer.engine.world.ground.sculpt as sculpt
use core.os.render.viewer.engine.world.parts.blocks as blocks
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.engine.world.parts.effects as effects
use core.math (sin)
use core.math.physics.bvh (high)
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.engine.world.weapons.service as service
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle
use core.os.render.viewer.engine.world.weapons.hold as hold

fn _mine_available(dict state,dict b,dict sim) bool {
   ;; A pit dug below sea level floods. Empty hands still shape its bed, or
   ;; the digger could never fill it in again.
   def bool shaper=state.get("landscape",false) && int(state.get("drill",{}).get("held",-1))<0
   bool(sim.get("mine_controls",false)) && bool(state.get("walk",false)) && !bool(state.get("ghost",false)) &&
   !bool(state.get("wheel",{}).get("open",false)) && !bool(state.get("inspect",{}).get("open",false)) &&
   !bool(state.get("fall",{}).get("arena",0)) && (shaper || !bool(b.get("swimming",false))) && !bool(b.get("recovery",0)) &&
   !bool(b.get("gliding",false)) && !bool(b.get("hook",false)) && !bool(b.get("on_ladder",false)) &&
   !bool(b.get("on_rope",false)) && !bool(b.get("on_zip",false)) && float(b.get("wall",0.0))==0.0 &&
   float(b.get("mantle",0.0))<=0.0 && float(b.get("roll",0.0))<=0.0 && float(b.get("flip",0.0))<=0.0 &&
   float(b.get("scramble",0.0))<=0.0 && !state.get("drill",{}).contains("grab")
}

fn mine_input(dict state,dict b,dict sim,bool entered=false) int {
   "Consume contextual construction edges; both tools wait for release after an input handoff."
   def d=state.get("drill",{})
   def bool active=bool(d.get("mine_active",false))
   def bool left=bool(sim.get("mine_primary",false))
   def bool right=bool(sim.get("mine_secondary",false))
   def bool reset=bool(sim.get("mine_reset",false))
   def bool pick=bool(sim.get("mine_pick",false))
   def bool old_pick=bool(d.get("mine_pick",false))
   d["mine_pick"]=pick
   def bool cycle=bool(sim.get("mine_cycle",false))
   def bool cycle_held=sim.contains("mine_cycle_held") ? bool(sim["mine_cycle_held"]) : cycle
   def bool old_left=bool(d.get("mine_left",false))
   def bool old_right=bool(d.get("mine_right",false))
   def bool old_reset=bool(d.get("mine_reset",false))
   def bool old_cycle=bool(d.get("mine_cycle",false))
   d["mine_left"]=left d["mine_right"]=right
   d["mine_reset"]=reset d["mine_cycle"]=cycle
   def bool blocked=entered || bool(state.get("mine_input_blocked",false)) ||
   (sim.contains("mine_controls") && !bool(sim["mine_controls"])) || (active && !_mine_available(state,b,sim))
   state["mine_input_blocked"]=false
   def bool waiting=blocked || bool(d.get("mine_release",false))
   ;; This runs before controller.advance as well as weapon logic: a held
   ;; trigger may neither edit a new target nor fire/grapple when it is lost.
   if active || waiting {
      state["trigger"]=false d["buffer"]=0.0 d["queued_shot"]=false
      sim["fire"]=false sim["secondary"]=false sim["grapple"]=false sim["reel"]=false sim["aim"]=false
   }
   if blocked {
      def bool released=!left && !right && !reset && !cycle && !cycle_held && !pick
      def bool returned=bool(sim.get("mine_controls",true)) && bool(state.get("walk",false)) &&
      !bool(state.get("wheel",{}).get("open",false)) && !bool(state.get("inspect",{}).get("open",false))
      d["mine_release"]=!(released && returned) d["mine_ready"]=false
      return 0
   }
   if waiting {
      def bool released=!left && !right && !reset && !cycle && !cycle_held && !pick
      d["mine_release"]=!released d["mine_ready"]=active && released
      return 0
   }
   d["mine_ready"]=active
   if !active { return 0 }
   ;; A frame has one edit owner. Simultaneous mouse buttons do nothing.
   if pick { return !old_pick && !left && !right ? 16 : 0 }
   if reset && !old_reset && bool(sim.get("mine_reset_allowed",true)) { return 4 }
   if cycle && !old_cycle && bool(sim.get("mine_cycle_allowed",true)) { return 8 }
   if left && !right && !old_left { return 1 }
   if right && !left && !old_right { return 2 }
   0
}

fn _in_world(dict state) bool {
   def d=state["drill"]
   ;; The endless world is dug with empty hands; a held weapon keeps its trigger.
   terrain.live(state.get("tree",0)) && !state.get("lab_scene",false) && int(d.get("held",-1))<0 && !d.contains("pickup_pending")
}

fn _mine_aim(dict state,dict b,list eye,list forward) dict {
   if _in_world(state) { return terrain.aim(eye,forward) }
   def d=state["drill"]
   if state.get("landscape",false) && int(d.get("held",-1))<0 && !d.contains("pickup_pending") {
      return sculpt.aim(state.get("tree",0),eye,forward,float(d.get("brush_radius",4.0)))
   }
   blocks.aim(state,b,eye,forward,6.0)
}

fn mine_context(dict state,dict b,dict sim,list eye,list forward,bool refresh=false) int {
   "Acquire a visible miniature without changing equipment. Refresh after movement rechecks the target."
   if !state.contains("drill") { return 0 }
   def dict d=state["drill"]
   def bool before=bool(d.get("mine_active",false))
   def bool available=_mine_available(state,b,sim)
   def dict aim=_mine_aim(state,b,available ? eye : [],available ? forward : [])
   def bool active=available && (bool(aim.get("can_reset",false)) || aim.contains("cell") || aim.get("sculpt",false))
   d["mine_active"]=active d["mine_aim"]=aim
   if !active { b["mine_grip"]=[] }
   ;; Runtime samples once before movement. Only a changed context consumes
   ;; that edge again, preventing a move across its boundary from editing.
   def bool sampled=refresh && bool(sim.get("mine_sampled",false))
   def int action=sampled && before==active ? int(sim.get("mine_action",0)) : mine_input(state,b,sim,before!=active)
   sim["mine_sampled"]=true sim["mine_action"]=action
   action
}

fn mine_material(dict d,bool cycle=false,bool pick=false) int {
   def list palette=d.get("mine_aim",{}).get("world",false) ? terrain.materials() : blocks.materials()
   if palette.len==0 {
      d["mine_name"]="No material" d["mine_color"]=[0.58,0.76,0.82,1.0]
      return 0
   }
   mut int index=int(d.get("mine_material",0))
   if index<0 || index>=palette.len { index=0 }
   if pick && d["mine_aim"].get("can_break",false) {
      ;; Resolve the hit only on the edge. A world query may have to build
      ;; a chunk. Palette positions and material IDs are different domains.
      def hit=d["mine_aim"]
      def c=hit.get("cell",[])
      def int kind=hit.get("world",false) && c.len==3 ? terrain.voxel(int(c[0]),int(c[1]),int(c[2])) : int(hit.get("material",0))
      for i in range(palette.len) {
         if int(palette[i]["id"])==kind {
            index=i
            if hit.get("world",false) { d["brush"]="Block" }
            d["mine_pulse"]=1.0
            break
         }
      }
   }
   if cycle { index=(index+1)%palette.len }
   d["mine_material"]=index
   def dict material=palette[index]
   d["mine_name"]=to_str(material.get("name","Block"))
   d["mine_color"]=material.get("color",[0.58,0.76,0.82,1.0])
   int(material.get("id",0))
}

fn mine_update(dict state,dict b,list eye,list right,list forward,f64 dt,int press) {
   def d=state["drill"]
   mut int action=press
   def bool world=d["mine_aim"].get("world",false)
   if state.get("lan_build",false) && d.get("brush","Block")=="Blueprint" { d["brush"]="Block" }
   ;; In the endless world a held button keeps working, four blocks a second.
   def bool left=bool(d.get("mine_left",false)),other=bool(d.get("mine_right",false))
   def bool shaping=d["mine_aim"].get("sculpt",false)
   if (world || shaping) && bool(d.get("mine_ready",false)) && left!=other && !d.get("mine_pick",false) {
      def f64 wait=press!=0 ? 0.25 : float(d.get("mine_wait",0.25))-dt
      d["mine_wait"]=wait
      if wait<=0.0 { action=left ? 1 : 2 d["mine_wait"]=0.25 }
   }
   def int material=shaping ? 0 : mine_material(d,action==8,action==16)
   ;; Construction uses its own sample block, never a receiver or a reload rig.
   b["armed"]=false b["tool"]= -1 b["grip"]=[] b["mine_grip"]=[]
   b["tracked"]=false b["contacts"]=[] b["fingers"]=[]
   b["jab"]=0.0 b["guard"]=0.0
   b["katana_phase"]=0.0
   b["service"]=0.0 b["lower"]=0.0 b["charge"]=0.0
   d["buffer"]=0.0 d["queued_shot"]=false d["flash"]=0.0 d["hot"]=0.0
   if d.get("job",{}).len>0 {
      def int held=int(d.get("held",-1))
      if held>=0 && held<d["tools"].len { service.cancel(d["tools"][held],d["job"]) }
      hold.idle(d)
   }
   d["reload"]=0.0 d["bash"]=0.0 d["melee"]=0.0
   d["katana"]=0.0 d["katana_stop"]=0.0 d["fire_held"]=false d["cues"]=[]
   d["charging"]=false d["melee_charge"]=0.0 d["carry"]=0 d["wind"]=0.0
   d["aim_item"]=0 d["punt_held"]=false d["punt_charge"]=0.0 d["punt_flash"]=0.0
   d["mine_pulse"]=high(0.0,float(d.get("mine_pulse",0.0))-dt*5.0)
   if !bool(d.get("mine_ready",false)) { return }
   def dict aim=d["mine_aim"]
   if shaping {
      def bool shared=state.get("lan_build",false)
      if shared { d["sculpt_mode"]="Sculpt" }
      if action==16 && !shared {
         def list modes=sculpt.modes
         def int index=(int(d.get("sculpt_index",0))+1)%modes.len
         d["sculpt_index"]=index d["sculpt_mode"]=modes[index]
         return
      }
      aim["layer"]=shared ? 0 : int(d.get("sculpt_layer",0))
      aim["mode"]=d.get("sculpt_mode","Sculpt")
      aim["mirror"]=shared ? 0 : int(d.get("sculpt_mirror",0))
      if action==1 || action==2 || action==4 {
         if !shared && !d.contains("sculpt_history") { d["sculpt_history"]={"record":true} }
         def journal=shared ? {} : d["sculpt_history"]
         if sculpt.apply(state["tree"],aim,action==4 ? 0.0 : (action==1 ? -0.55 : 0.55),journal) {
            if state.get("lan_build",false) { state["lan_stroke"]=[action,aim,0,0,0] }
            _=sculpt.carry(state["tree"],b)
            _=effects.burst("dust",aim["point"],aim["normal"],12,[0.58,0.52,0.39,0.70],1.2,0.45,0.06)
            d["mine_pulse"]=1.0
         }
      }
      return
   }
   if world { d["brush_kind"]=material }
   if action==4 && world && stamps.sized(d.get("brush","Block")) {
      d["brush_radius"]=1+int(d.get("brush_radius",2))%3
   } elif action==8 {
      d["notice"]="Material: "+to_str(d["mine_name"]) d["notice_time"]=1.3
   } elif action==4 && !world {
      def bool reset=bool(aim.get("can_reset",false)) && blocks.reset(state)
      d["notice"]=reset ? "Reset "+to_str(aim.get("name","miniature")) :
      bool(aim.get("can_reset",false)) ? to_str(aim.get("hint","Reset blocked")) : "Aim at a miniature to reset it"
      d["notice_time"]=1.6
      if reset { d["mine_aim"]=blocks.aim(state,b,eye,forward,6.0) }
   } elif action==1 || action==2 {
      def bool place=action==2
      def bool changed=material>0 && (world ? terrain.brush(to_str(d.get("brush","Block")),place,material,b,int(d.get("brush_radius",2))) : blocks.edit(state,place,material))
      if changed {
         if world && state.get("lan_build",false) {
            def str tool=to_str(d.get("brush","Block"))
            for k in range(stamps.tools.len) {
               if tool==stamps.tools[k] { state["lan_stroke"]=[action,aim,k,material,int(d.get("brush_radius",2))] break }
            }
         }
         if world && !place && d.get("brush","Block")!="Blueprint" { _=effects.burst("dust",aim["point"],aim["normal"],10,[0.50,0.45,0.38,0.75],1.6,0.55,0.07) }
         d["mine_pulse"]=1.0
         if !world { d["mine_aim"]=blocks.aim(state,b,eye,forward,6.0) }
         d["mine_edits"]=int(d.get("mine_edits",0))+1 d["mine_placed"]=place
      }
      elif press!=0 {
         d["notice"]=world && aim.get("can_break",false) ? (place ? "No valid placement" : "Nothing to break") : to_str(aim.get("hint",place ? "Placement blocked" : "Nothing to break"))
         d["notice_time"]=1.1
      }
   }
   def bool shoulder=int(state.get("view_shoulder",state.get("shoulder",0)))!=0 && !state.get("inside",false)
   def up=vec.vunit(vec.vcross(right,forward))
   def origin=hold.weapon_origin(b,eye,right,forward,shoulder)
   def f64 pulse=float(d.get("mine_pulse",0.0))
   def p=muzzle.along(muzzle.along(muzzle.along(origin,right,shoulder ? 0.19 : 0.26),forward,0.48+0.025*sin(pulse*3.14159265359)),up,shoulder ? -0.19 : -0.27)
   def r=vec.vadd(vec.vscale(right,0.94),vec.vscale(forward,0.342))
   def f=vec.vsub(vec.vscale(forward,0.94),vec.vscale(right,0.342))
   b["mine_grip"]=[p,r,up,f]
}
