;; Experience and credits for the session. Takedowns, sentries, a taken
;; point and finished drills give XP; every XP point also gives half a
;; credit. Level n needs 100 * n * (n + 1) / 2 XP in all, so each level
;; asks 100 more than the last. Credits buy a resupply at a checkpoint
;; post (training._resupply).
module core.os.render.viewer.engine.world.player.progress(award,level,toasts,shown)
use core
use core.math (sqrt)
use core.math.physics.bvh (low,high)
use core.common as cmn

fn _total(int n) int { 50*n*(n+1) }

fn level(dict d) list {
   "[level, xp into it, xp the level needs, credits, total xp]."
   def int xp=int(d.get("xp",0))
   mut int n=int((sqrt(1.0+float(xp)/12.5)-1.0)*0.5)
   while _total(n+1)<=xp { n+=1 }
   while n>0 && _total(n)>xp { n-=1 }
   [n+1,xp-_total(n),_total(n+1)-_total(n),int(d.get("credits",0)),xp]
}

fn award(dict d,int xp,str why) {
   "Add XP and half as many credits; a toast says why, and a new level adds a notice."
   if xp<=0 { return }
   def int before=int(level(d)[0])
   d["xp"]=int(d.get("xp",0))+xp
   d["credit_part"]=int(d.get("credit_part",0))+xp
   d["credits"]=int(d.get("credits",0))+int(d["credit_part"])/2
   d["credit_part"]=int(d["credit_part"])%2
   ;; Built with append: `[{...}]+list` came back as a raw word here.
   mut list keep=[{"n":xp,"why":why,"t":1.8}]
   for t in d.get("awards",[]) { if float(t["t"])>0.0 && keep.len<4 { keep=keep.append(t) } }
   d["awards"]=keep
   d["xp_shown"]=4.0
   def int after=int(level(d)[0])
   if after>before {
      d["level_up"]=2.5
      d["notice"]="Level "+to_str(after) d["notice_time"]=2.0
   }
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[xp] +",xp,why,"total",d["xp"],"level",after,"credits",d["credits"]) }
}

fn toasts(dict d,f64 dt) list {
   "Live award toasts, newest first, ageing them by dt."
   mut list live=[]
   for t in d.get("awards",[]) {
      t["t"]=float(t["t"])-dt
      if float(t["t"])>0.0 { live=live.append(t) }
   }
   d["awards"]=live
   d["xp_shown"]=high(0.0,float(d.get("xp_shown",0.0))-dt)
   d["level_up"]=high(0.0,float(d.get("level_up",0.0))-dt)
   live
}

fn shown(dict d) f64 {
   "How visible the XP strip is, 0 to 1: up for 4 s after an award, fading over the last."
   low(1.0,float(d.get("xp_shown",0.0)))
}
