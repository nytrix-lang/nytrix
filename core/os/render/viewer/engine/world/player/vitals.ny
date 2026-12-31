;; Health and breath of the player. A hard landing or a long dive costs some,
;; and both come back with rest. Nobody dies in a museum: at zero the body
;; gives way and gets up again.
module core.os.render.viewer.engine.world.player.vitals(of,harm,land,update,run)
use core
use core.math.physics.bvh (low,high)
use core.common as cmn

;; Landing speeds in m/s: legs take the first, bones the second.
def f64 SAFE=9.5
def f64 BREAK=17.0

fn of(dict state) dict {
   ;; NY_HEALTH_PCT starts lower, with no shield, for captures of low-health effects.
   if !state.contains("vitals") && cmn.env_int_clamped("NY_HEALTH_PCT",100,1,100)<100 {
      state["vitals"]={"health":float(cmn.env_int_clamped("NY_HEALTH_PCT",100,1,100))/100.0,"shield":0.0,"air":1.0,"hurt":0.0,"rest":0.0,"stamina":1.0,"tired":0.0,"winded":false}
   }
   if !state.contains("vitals") { state["vitals"]={"health":1.0,"shield":1.0,"air":1.0,"hurt":0.0,"rest":0.0,"stamina":1.0,"tired":0.0,"winded":false} }
   state["vitals"]
}

fn harm(dict state,f64 amount) bool {
   "Take a share of health. True when it ran out and the body gives way."
   def v=of(state)
   ;; The Armour power-up halves every blow while it runs.
   mut f64 blow=amount
   if float(state.get("drill",{}).get("armour",0.0))>0.0 { blow=amount*0.5 }
   ;; The shield takes the blow first; only what it cannot hold reaches health.
   def f64 shield=float(v.get("shield",0.0))
   def f64 soak=blow<shield ? blow : shield
   v["shield"]=shield-soak
   def f64 left=float(v["health"])-(blow-soak)
   v["rest"]=0.0 v["hurt"]=low(1.0,float(v["hurt"])+0.35+blow)
   v["health"]=left>0.0 ? left : 0.25
   ;; Out: the body goes down and play brings it back at the checkpoint
   ;; (physics._down) instead of letting it stand up where it fell.
   if left<=0.0 { v["out"]=true }
   left<=0.0
}

fn land(dict state,f64 speed,bool rolling) bool {
   "Landing at `speed`. A roll sheds 4 m/s of it. True when the legs fail."
   def f64 felt=speed-(rolling ? 4.0 : 0.0)
   if felt<=SAFE { return false }
   def bool out=harm(state,0.12+0.6*(felt-SAFE)/(BREAK-SAFE))
   out || felt>BREAK
}

fn update(dict state,bool under,f64 dt) bool {
   "Breathe and heal. True when the diver runs out of both."
   def v=of(state)
   v["hurt"]=high(0.0,float(v["hurt"])-dt*0.9)
   v["rest"]=float(v["rest"])+dt
   v["air"]=under ? high(0.0,float(v["air"])-dt/24.0) : low(1.0,float(v["air"])+dt/2.5)
   if under && float(v["air"])<=0.0 && float(v["rest"])>1.0 { return harm(state,0.15) }
   if float(v["rest"])>4.0 && float(v["health"])<1.0 { v["health"]=low(1.0,float(v["health"])+dt*0.14) }
   ;; The shield recharges sooner and faster than health.
   if float(v["rest"])>3.0 && float(v.get("shield",1.0))<1.0 { v["shield"]=low(1.0,float(v.get("shield",1.0))+dt*0.35) }
   false
}

fn run(dict state,bool want,f64 dt) bool {
   "Spend stamina on a sprint: 7 s from full, back in 3.5 s after 0.8 s of
   rest. Empty leaves the runner winded until a third has come back. True
   when the sprint may go on."
   def v=of(state)
   mut f64 left=float(v.get("stamina",1.0))
   if want && !v.get("winded",false) {
      left-=dt/7.0 v["tired"]=0.0
   } else {
      v["tired"]=float(v.get("tired",0.0))+dt
      if float(v["tired"])>0.8 { left+=dt/3.5 }
   }
   left=high(0.0,low(1.0,left))
   if left<=0.0 { v["winded"]=true }
   if v.get("winded",false) && left>=0.35 { v["winded"]=false }
   v["stamina"]=left
   want && !v.get("winded",false)
}
