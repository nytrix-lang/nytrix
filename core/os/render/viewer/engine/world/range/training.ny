module core.os.render.viewer.engine.world.range.training(background, update, parents, setup, resolve_shot, punch)
use core
use core.os.render.viewer.play.museum.smash as smash
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.play.player.trigger as finger
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.common as cmn
use core.os.render.viewer.engine.world.range.drill as drill
use core.os.render.viewer.engine.world.player.pickups as pickups
use core.os.render.viewer.engine.world.range.turrets as turrets
use core.os.render.viewer.engine.world.range.capture as capture
use core.os.render.viewer.engine.world.exhibits.controls as controls
use core.os.render.viewer.engine.world.exhibits.gallery as gallery
use core.os.render.viewer.engine.world.parts.portals as portals
use core.os.render.viewer.engine.world.parts.aperture as aperture
use core.os.render.viewer.engine.world.player.savegame as savegame
use core.os.render.viewer.engine.world.range.vault as vault
use core.os.render.viewer.engine.world.parts.doors as doors
use core.os.render.viewer.engine.world.parts.glass as glass
use core.os.render.viewer.engine.world.parts.surfaces as surfaces
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.engine.world.parts.effects as effects
use core.str (atoi,str_contains)
use core.os.render.viewer.engine.world.player.practice as practice
use core.os.render.viewer.engine.world.range.smoke as smoke
use core.math (sin,cos,sqrt,abs,exp)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.math.physics.controller as controller
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qslerp)
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.os.render.viewer.engine.world.weapons.service as service
use core.os.render.viewer.play.player.rig.carry as carry
use core.os.render.viewer.engine.world.player.vitals as vitals
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle
use core.os.render.viewer.engine.world.range.targets as lanes
use core.os.render.viewer.engine.world.car.lot as lot
use core.os.render.viewer.engine.world.range.blasts as blasts
use core.os.render.viewer.engine.world.weapons.hold as hold
use core.os.render.viewer.engine.world.weapons.melee as melee
use core.os.render.viewer.engine.world.player.mining as mining

mut list parents=[-1,0,1,1,3,1,5,0,7,0,9]

fn _tool(str name,f64 z,int capacity,f64 delay,list color) dict {
   {"name":name,"kind":"weapon","owned":true,"pos":[21.8,0.164,z],"capacity":capacity,"rounds":capacity,"delay":delay,"color":color}
}

;; Capture aid: NY_FIT="slot:Mount:Name[,slot:Mount:Name...]" fits parts at
;; start, e.g. NY_FIT=1:Muzzle:Gravity. Unset, nothing changes.
fn _env_fit(dict d) dict {
   def str spec=cmn.env_trim("NY_FIT")
   if spec=="" { return d }
   for item in spec.split(",") {
      def parts=to_str(item).split(":")
      if parts.len==3 { _=attach.fit(d,atoi(to_str(parts[0])),to_str(parts[1]),to_str(parts[2])) }
   }
   d
}

fn setup() dict {
   def d=_env_fit(_setup())
   ;; Capture aid: NY_HELD=slot starts with that belt slot in hand.
   def int held=cmn.env_int_clamped("NY_HELD",-1,-1,attach.SMG)
   if held>=0 {
      d["held"]=held
      ;; Rehearse a tactical or empty reload without first firing a shot.
      if attach.is_gun(held) {
         def gun=d["tools"][held]
         def int capacity=int(gun["capacity"])
         gun["rounds"]=cmn.env_int_clamped("NY_HELD_ROUNDS",capacity,0,capacity)
      }
   }
   d
}

fn _setup() dict {
   {"tools":[_tool("Pulse",32.0,12,0.23,[0.25,0.92,0.84,1]),_tool("Relay",33.55,24,0.095,[1,0.54,0.19,1]),
         _tool("Fan",30.45,5,0.66,[0.68,0.65,1,1]),
         _tool("Ridge",35.1,6,0.88,[0.95,0.78,0.39,1]),
         _tool("Katana",36.65,1,0.62,[0.93,0.82,0.55,1]),
         _tool("AK-12",38.2,30,0.086,[0.21,0.79,0.71,1])],"held":-1,"near":-1,"flash":0.0,"reload":0.0,"wait":0.0,
      "targets":lanes.range_targets(),"score":0}
}

;; Damage over distance: full out to `near`, easing down to `floor` of it
;; at `far` and beyond. Pistol 15-40 m to 55%, carbine 25-55 m to 60%,
;; shotgun 6-18 m to 30%, rifle 45-90 m to 85%.
fn _falloff(int held,f64 distance) f64 {
   def list near=[15.0,25.0,6.0,45.0,0.0,22.0],far=[40.0,55.0,18.0,90.0,0.0,50.0],floor=[0.55,0.60,0.30,0.85,1.0,0.58]
   if !attach.is_gun(held) { return 1.0 }
   def f64 a=float(near[held]),b=float(far[held]),f=float(floor[held])
   if distance<=a { return 1.0 }
   if distance>=b { return f }
   def f64 t=(distance-a)/(b-a)
   1.0-(1.0-f)*t*t*(3.0-2.0*t)
}

;; Material resistance in metres along the actual ray. A secondary
;; trace spends the original range budget and may never penetrate twice.
fn _through(dict d,ptr q,ptr tree,list end,list dir,str material,f64 thickness,f64 remaining) list {
   def f64 limit=material=="metal" ? 0.065 : (material=="wood" ? 0.45 : (material=="soil" ? 0.14 : 0.25))
   if thickness<=0.0 || thickness>=limit || remaining<=thickness+0.02 { return end }
   def exit=vec.vmad(end,dir,thickness+0.02)
   d["impacts"]=d.get("impacts",[]).append({"p":vec.vmad(end,dir,thickness),"n":dir,"dir":dir,"steel":material=="metal","room":1.0,"surface":material})
   d["piercing"]=true d["pierce_scale"]=0.86*(1.0-thickness/limit)
   def last=_shot(d,q,tree,exit,dir,false,[],{},remaining-thickness-0.02)
   d["piercing"]=false d["pierce_scale"]=1.0
   d["pierced"]=int(d.get("pierced",0))+1
   last
}

fn _shot(dict d,ptr q,ptr tree,list start,list dir,bool probe=false,list links=[],dict peer={},f64 reach=192.0) list {
   mut f64 distance=reach
   mut list normal=[0.0,0.0,0.0]
   mut bool solid=false
   mut int owner= -1
   if cast.sphere(q,tree,start[0],start[1],start[2],reach*float(dir[0]),reach*float(dir[1]),reach*float(dir[2]),0.012) {
      distance*=cast.fraction(q)
      owner=cast.owner(q)
      normal=[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]
      solid=true
   }
   mut int hit= -1
   def targets=d["targets"]
   for i in range(targets.len) {
      def f64 at=lanes.board_hit(targets[i],start,dir,distance)
      if at<distance { distance=at hit=i }
   }
   mut int keg= -1
   def barrels=blasts.fuel(d,q,tree)
   for i in range(barrels.len) {
      if float(barrels[i]["gone"])>0.0 { continue }
      def f64 at=blasts.barrel_hit(barrels[i],start,dir,distance)
      if at<distance { distance=at keg=i hit= -1 }
   }
   ;; A round that meets a control post button presses it.
   if !probe { def ctl=controls.ray(d,start,dir,distance) if int(ctl[0])>=0 { _=controls.strike(d,start,dir,distance) return vec.vadd(start,vec.vscale(dir,float(ctl[2]))) } }
   ;; Gallery figures, blade and bag take the round as an impulse.
   if !probe {
      def gal=gallery.ray(d,start,dir,distance)
      if int(gal[0])!=0 {
         def int held=int(d["held"])
         gallery.hit(d,int(gal[0]),dir,held==3 ? 70.0 : held==2 ? 22.0 : 40.0)
         def at=vec.vadd(start,vec.vscale(dir,float(gal[1])))
         d["impacts"]=d.get("impacts",[]).append({"p":at,"n":vec.vscale(dir,-1.0),"dir":dir,"steel":false,"room":0.0,"surface":"wood"})
         return at
      }
   }
   def sentry=turrets.ray(d,start,dir,distance)
   mut int guard= -1
   if int(sentry[0])>=0 { guard=int(sentry[0]) distance=float(sentry[1]) hit= -1 keg= -1 }
   ;; Door panels stop rounds too (an AP round goes through, below).
   def door=doors.ray(d,start,dir,distance)
   mut bool panel=false
   if door[1].len==3 { panel=true distance=float(door[0]) normal=door[1] solid=false hit= -1 keg= -1 guard= -1 }
   ;; Breakable walls stop rounds until they give.
   def wall=glass.wall_ray(d,start,dir,distance)
   mut int brick= -1
   if int(wall[0])>=0 { brick=int(wall[0]) distance=float(wall[1]) normal=wall[2] solid=false hit= -1 keg= -1 guard= -1 panel=false }
   ;; Loose bodies: crates break, boxes and debris are shoved.
   mut int box=0
   if d.contains("loose") {
      def ray=lab.ray(d["loose"],start,dir,distance)
      if int(ray[0])!=0 { box=int(ray[0]) distance=float(ray[1]) hit= -1 keg= -1 guard= -1 solid=false panel=false brick= -1 }
   }
   ;; Cars: bodywork and wheels stop a round, their glass does not.
   def metal=lot.ray(start,dir,distance)
   if metal.len>0 { distance=float(metal["t"]) normal=metal["n"] hit= -1 keg= -1 guard= -1 box=0 solid=false panel=false brick= -1 }
   def prop=smash.ray(start,dir,distance)
   if prop.len>0 { distance=float(prop["t"]) normal=prop["n"] solid=false }
   ;; Probe in the unfolded sight frame, then pass the actual projectile
   ;; through the same opening. Do not bend the muzzle toward a remote
   ;; world coordinate. One hop per shot, including penetrating rounds.
   if links.len>0 {
      def crossing=aperture.intersect(links,start,dir,low(reach,distance+(solid ? 0.045 : 0.0)))
      if crossing.len==3 && (float(crossing[1])<=distance || (hit<0 && keg<0 && guard<0)) {
         def link=crossing[0],src=link[0],dst=link[1]
         def bool local=link[2]==""
         if local || (peer.contains("drill") && peer.get("tree",0)) {
            def mapped=aperture.direction(src,dst,dir)
            def exit=vec.vmad(aperture.point(src,dst,crossing[2]),mapped,0.04)
            def world=local ? d : peer["drill"]
            def held=world.get("held",-1)
            world["held"]=d["held"]
            def end=_shot(world,q,local ? tree : peer["tree"],exit,mapped,probe,[],{},high(0.0,reach-float(crossing[1])-0.04))
            world["held"]=held
            return probe ? aperture.point(dst,src,end) : crossing[2]
         }
      }
   }
   ;; In shoulder view find the visible point without applying an impact.
   ;; Resolve the real shot from the character so nearby cover still wins.
   if probe { return vec.vadd(start,vec.vscale(dir,distance)) }
   ;; Glass does not stop a round: every pane it crosses breaks.
   def int glass_tool=int(d["held"])
   mut f64 glass_power=3.0
   if glass_tool==3 { glass_power=5.0 } elif glass_tool==2 { glass_power=2.2 }
   _=glass.pierce(d,start,dir,distance,glass_power)
   def int gun=int(d["held"])
   def f64 car_power=(gun==2 ? 9.0 : gun==3 ? 62.0 : gun==attach.SMG ? 27.0 : 34.0)*_falloff(gun,distance)*attach.stat(d,gun,"damage")*_round_scale(d)
   lot.pierce(start,dir,distance,car_power)
   if prop.len>0 {
      def at=vec.vmad(start,dir,distance)
      smash.strike(prop,at,dir,car_power)
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":normal,"dir":dir,"steel":prop["steel"],"room":0.0})
      return at
   }
   if metal.len>0 {
      def at=vec.vadd(start,vec.vscale(dir,distance))
      def bool lit=lot.strike(metal,car_power)
      lanes.mark_hit(d,at,car_power,false,lit)
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":normal,"dir":dir,"steel":true,"room":0.0})
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[car] hit",metal["hit"][1],"power",car_power,"harm",metal["car"]["harm"],"lit",lit) }
      ;; An AP round goes through the skin and on into what is behind it.
      if d.get("ap",false) && !d.get("piercing",false) && gun!=2 {
         return _through(d,q,tree,at,dir,"metal",0.012/high(0.2,abs(vec.vdot(dir,normal))),reach-distance)
      }
      return at
   }
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] end",vec.vadd(start,vec.vscale(dir,distance)),"distance",distance,"target",hit,"falloff",_falloff(int(d["held"]),distance)) }
   if brick>=0 {
      def int held=int(d["held"])
      def at=vec.vadd(start,vec.vscale(dir,distance))
      def f64 harm=(held==3 ? 34.0 : held==2 ? 30.0 : held==attach.SMG ? 12.0 : held==1 ? 11.0 : 14.0)*attach.stat(d,held,"damage")*_round_scale(d)
      _=glass.wall_damage(d,brick,at,dir,harm)
      ;; Angle increases the length of the path through the concrete.
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":normal,"dir":dir,"steel":false,"room":0.0})
      if d.get("ap",false) && !d.get("piercing",false) && held!=2 {
         return _through(d,q,tree,at,dir,"stone",glass.WALL_DEPTH/high(0.01,abs(vec.vdot(dir,normal))),reach-distance)
      }
      return at
   }
   if box!=0 {
      def int held=int(d["held"])
      def f64 power=(held==3 ? 22.0 : held==2 ? 5.0 : held==1 ? 8.5 : 7.0)*_falloff(held,distance)*attach.stat(d,held,"damage")*_round_scale(d)
      def at=vec.vadd(start,vec.vscale(dir,distance))
      if lab.hit(d["loose"],box,at,dir,power) { d["quake"]=high(float(d.get("quake",0.0)),0.12) }
      ;; Splinters and dust, without a hole on a moving board.
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":vec.vscale(dir,-1.0),"dir":dir,"steel":false,"room":0.0,"surface":"wood"})
   }
   if hit>=0 {
      def int held=int(d["held"])
      lanes.fall(d,hit,dir,vec.vadd(start,vec.vscale(dir,distance)),(held==2 ? 6.0 : 26.0)*_falloff(held,distance)*attach.stat(d,held,"damage")*_round_scale(d))
      d["score"]=int(d["score"])+1
   }
   if guard>=0 {
      def int held=int(d["held"])
      def f64 harm=(held==2 ? 9.0 : held==3 ? 55.0 : held==attach.SMG ? 32.0 : 34.0)*_falloff(held,distance)*attach.stat(d,held,"damage")*_round_scale(d)
      def str by=held>=0 && held<d["tools"].len ? to_str(d["tools"][held]["name"]) : "Fists"
      def bool broke=turrets.damage(d,guard,harm,by,dir)
      lanes.mark_hit(d,vec.vadd(start,vec.vscale(dir,distance)),harm,false,broke)
      d["score"]=int(d["score"])+1
   }
   if keg>=0 {
      def barrel=barrels[keg]
      blasts.barrel_shot(d,barrel,vec.vadd(start,vec.vscale(dir,distance)),dir,int(d["held"]))
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[barrel] hit",keg,"lit",barrel["lit"]) }
   }
   def end=vec.vadd(start,vec.vscale(dir,distance))
   ;; Effects read these: steel rings with sparks, walls get a hole.
   if guard>=0 {
      d["impacts"]=d.get("impacts",[]).append({"p":end,"n":vec.vscale(dir,-1.0),"dir":dir,"steel":true,"room":1.0})
   } elif panel {
      d["impacts"]=d.get("impacts",[]).append({"p":muzzle.along(end,normal,0.002),"n":normal,"dir":dir,"steel":false,"room":1.0})
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] door at",distance) }
      if d.get("ap",false) && !d.get("piercing",false) && int(d["held"])!=2 {
         def f64 cross=abs(vec.vdot(dir,normal))
         return _through(d,q,tree,end,dir,"wood",0.06/high(cross,0.01),reach-distance)
      }
      return end
   } elif keg>=0 {
      def bp=barrels[keg]["p"]
      def out=vec.vunit([float(end[0])-float(bp[0]),0.0,float(end[2])-float(bp[2])])
      d["impacts"]=d.get("impacts",[]).append({"p":end,"n":out,"dir":dir,"steel":true,"room":1.0})
   } elif hit>=0 || solid {
      ;; The sweep ends with a ball resting on the wall. The hole belongs on
      ;; the wall itself, and wholly on it when the shot lands near an edge.
      mut list at=hit>=0 ? end : muzzle.along(end,normal,-0.012)
      if hit<0 && terrain.strike(tree,owner,at,normal) {
         _=effects.burst("chip",at,normal,7,[0.53,0.45,0.34,0.95],2.4,0.42,0.038)
         _=effects.burst("dust",at,normal,5,[0.59,0.54,0.46,0.60],1.2,0.48,0.07)
         d["impacts"]=d.get("impacts",[]).append({"p":at,"n":normal,"dir":dir,"room":0.0,"steel":false,"owner":owner})
         return end
      }
      def f64 room=hit>=0 ? 1.0 : lanes.surface(q,tree,at,normal)
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":hit>=0 ? vec.vscale(dir,-1.0) : normal,"dir":dir,"steel":hit>=0,"room":room,"owner":hit>=0 ? -1 : owner})
   }
   ;; A reverse trace must find the back of the same object.
   if solid && hit<0 && keg<0 && guard<0 && box==0 && d.get("ap",false) && !d.get("piercing",false) && int(d["held"])!=2 {
      def far=vec.vadd(end,vec.vscale(dir,0.45))
      if !cast.ray(q,tree,far[0],far[1],far[2],-0.45*float(dir[0]),-0.45*float(dir[1]),-0.45*float(dir[2])) || cast.start_solid(q) { return end }
      def f64 thick=0.45*(1.0-cast.fraction(q))
      if cast.owner(q)!=owner { return end }
      return _through(d,q,tree,end,dir,surfaces.kind(owner),thick,reach-distance)
   }
   end
}

;; Round type and wall loss: AP hits 15% lighter, and a round that came
;; through a wall keeps 60%. The Power pickup makes every round 1.5x.
fn _round_scale(dict d) f64 {
   mut f64 k=float(d.get("pierce_scale",1.0))
   if d.get("ap",false) { k*=0.85 }
   if float(d.get("power",0.0))>0.0 { k*=1.5 }
   k
}

fn punch(dict d,f64 dt) list {
   "View recoil since the last frame in degrees: pitch, yaw. It springs back, and part of it stays for the player to pull down."
   def f64 w=22.0,step=low(0.05,high(0.0,dt))
   def f64 e=exp(-w*step)
   mut list out=[0.0,0.0]
   for k in [0,1] {
      def str at=k==0 ? "punch_p" : "punch_y",speed=k==0 ? "punch_vp" : "punch_vy"
      def f64 x=float(d.get(at,0.0)),v=float(d.get(speed,0.0))
      if x==0.0 && v==0.0 { continue }
      ;; Exact critically damped step, so the kick is the same at any rate.
      def f64 a=v+w*x
      def f64 next=(x+a*step)*e,rate=(v-w*a*step)*e
      def bool rest=next*next<0.0000003 && rate*rate<0.0004
      ;; A fifth of the climb is kept.
      def f64 kept=k==0 && next>x ? 0.20*(next-x) : 0.0
      out[k]=(rest ? 0.0 : next)-x+kept
      d[at]=rest ? 0.0 : next
      d[speed]=rest ? 0.0 : rate
   }
   out
}

fn _world(list axes,list v) list { vec.vadd(vec.vscale(axes[1],float(v[0])),vec.vadd(vec.vscale(axes[2],float(v[1])),vec.vscale(axes[3],float(v[2])))) }

;; The empty magazine leaves the well as a body of its own.
fn _spill(dict d,dict b,dict weapon,dict job) {
   def axes=b.get("grip",[]),a=weapon.get("anatomy",{})
   if axes.len!=4 || a.len==0 { return }
   def x=axes[1],y=_world(axes,a["axis"]),z=vec.vcross(x,y)
   def p=vec.vadd(axes[0],_world(axes,service.place(job.get("release_pose",job["mag"]),a["centre"])))
   def f64 s=float(job.get("speed",1.0))
   ;; Clear the support hand and drift ahead of the feet. Retain player
   ;; momentum and tumble about the short axis after clearing the well.
   def v=vec.vmad(vec.vmad(vec.vmad([b["vx"],b["vy"],b["vz"]],y,-s),axes[3],0.48),x,0.19)
   def spin=vec.vmad(vec.vscale(x,low(5.2,0.34/high(0.045,float(a["half"][1])))),z,-1.15)
   ;; It leaves at the size the gun drew it (rangeview._sized scales about
   ;; the well end, so the centre drops by half*(along-1) along the axis).
   def list shape=attach.mag_shape(d,int(d["held"]))
   def f64 along=float(shape[0]),across=float(shape[1])
   def list h=a["half"]
   def list half=[float(h[0])*across,float(h[1])*along,float(h[2])*across]
   def at=vec.vsub(p,vec.vscale(y,float(h[1])*(along-1.0)))
   def int id=loose.toss(d["loose"],"mag"+to_str(muzzle.model_mesh(int(d["held"]))),at,loose.quat(x,y,z),half,0.22*along*across,v,spin,45.0)
   if id>0 && (along!=1.0 || across!=1.0) {
      for item in d["loose"]["items"] { if int(item["id"])==id { item["scale"]=[across,along,across] } }
   }
}

;; Let go of the weapon. A tap sets it down; a wind-up sends it flying.
fn _throw(dict d,dict b,dict item,int held) {
   def axes=b.get("grip",[])
   if axes.len!=4 { return }
   def f64 wind=float(d.get("wind",0.0)),force=wind*wind
   def x=axes[1],y=axes[2],z=vec.vscale(axes[3],-1.0)
   def box=item.get("hold",{}).get("box",[-0.02,-0.1,-0.2,0.02,0.06,0.2])
   mut list half=[],middle=[]
   for k in range(3) { half=half.append(0.5*(float(box[k+3])-float(box[k]))) middle=middle.append(0.5*(float(box[k+3])+float(box[k]))) }
   def q=loose.quat(x,y,z)
   item["middle"]=middle item["turn"]=q
   def f=d["forward"]
   def f64 speed=0.9+10.5*force
   def v=[float(b["vx"])+float(f[0])*speed,float(b["vy"])+float(f[1])*speed+0.5+1.7*force,float(b["vz"])+float(f[2])*speed]
   ;; Over the top, with a little wobble that grows with the effort.
   def spin=vec.vadd(vec.vscale(d["right"],-1.2-9.0*force),vec.vscale(axes[2],0.8+1.5*force))
   item["body"]=loose.toss(d["loose"],"tool",vec.vadd(axes[0],qrotate(q,middle)),q,half,held==0 ? 1.0 : 3.6,v,spin)
   item["pos"]=axes[0]
   item["owned"]=int(item["body"])==0
   d["wind"]=0.0
}

;; Seconds from the press until the hand has the weapon, then until it is up.
mut bool _trace_pickup=false
def f64 GRAB=0.46
def f64 RISE=0.40

;; Where a weapon lies, as the frame the hands hold: point, right, up, ahead.
fn _lying(dict item) list {
   if item.contains("turn") {
      return [item["pos"],qrotate(item["turn"],[1.0,0.0,0.0]),qrotate(item["turn"],[0.0,1.0,0.0]),qrotate(item["turn"],[0.0,0.0,-1.0])]
   }
   [item["pos"],[0.0,1.0,0.0],[-1.0,0.0,0.0],[0.0,0.0,-1.0]]
}

;; A weapon just taken travels from where it lay into the hands. The arms
;; follow the grip frame, so they carry it up.
fn _pickup_lift_tick(dict d,f64 dt) {
   ;; The held slot is a rendering proxy until the lift reaches the hands.
   ;; Only then is it selectable inventory. This runs for the katana too,
   ;; which uses its own hand rig instead of _rise.
   if !d.contains("pickup_pending") { return }
   def int i=int(d["pickup_pending"])
   if i<0 || i>=d["tools"].len { d.remove("pickup_pending") d.remove("lift") d.remove("lift_off") return }
   def f64 t=low(1.0,float(d.get("lift_t",0.0))+dt/RISE)
   d["lift_t"]=t
   if t<1.0 { return }
   d["tools"][i]["owned"]=true
   d["pickup"]=false
   d.remove("pickup_pending") d.remove("lift") d.remove("lift_off")
}

fn _rise(dict d,list axes,f64 dt) list {
   if !d.contains("lift") || axes.len!=4 { return axes }
   def f64 t=low(1.0,float(d["lift_t"]))
   def from=d["lift"]
   if t>=1.0 { return axes }
   def f64 k=t*t*t*(t*(t*6.0-15.0)+10.0)
   ;; The weapon rides with the hands: keep its offset from the hold as it
   ;; was when the fingers closed and let only that offset shrink, so
   ;; standing up carries it instead of leaving it behind on a world path.
   if !d.contains("lift_off") { d["lift_off"]=vec.vsub(from[0],axes[0]) }
   def p=vec.vadd(vec.vadd(axes[0],vec.vscale(d["lift_off"],1.0-k)),[0.0,0.06*sin(3.14159265*k),0.0])
   ;; Axis-wise interpolation collapses at a half turn. Interpolate
   ;; the rigid frame along its shortest arc, including upside-down drops.
   def start=loose.quat(from[1],from[2],vec.vscale(from[3],-1.0))
   def goal=loose.quat(axes[1],axes[2],vec.vscale(axes[3],-1.0))
   def turn=qslerp(start,goal,k)
   [p,qrotate(turn,[1.0,0.0,0.0]),qrotate(turn,[0.0,1.0,0.0]),qrotate(turn,[0.0,0.0,-1.0])]
}

fn _mix(list a,list b,f64 k) list {
   [float(a[0])+(float(b[0])-float(a[0]))*k,float(a[1])+(float(b[1])-float(a[1]))*k,float(a[2])+(float(b[2])-float(a[2]))*k]
}

fn background(dict d,dict b,f64 dt,bool fallen) {
   d["lab_time"]=float(d.get("lab_time",0.0))+dt
   ;; Notices expire whatever is held. Counted only by the gravity and
   ;; gate tools, one stayed on screen for good with a gun in hand.
   d["notice_time"]=high(0.0,float(d.get("notice_time",0.0))-dt)
   if !d.contains("loose") { return }
   if fallen {
      d["carry"]=0 d["cues"]=[] d["flash"]=0.0 d["queued_shot"]=false
      d["melee"]=0.0
   }
   def set=d["loose"]
   if !fallen { loose.walker(set,float(b["x"]),float(b["y"])-0.18,float(b["z"]),float(b["vx"]),float(b["vy"]),float(b["vz"]),1.75-0.62*float(b["crouch"])-1.3*float(b["prone"]))
   } else { set["walk"]=[] }
   loose.update(set,dt)
   ;; Debug: NY_CRATE_BREAK=<seconds> hits every crate once at that time,
   ;; from the side, to film the break without aiming. Default off.
   if !d.contains("crate_break") { d["crate_break"]=cmn.env_trim("NY_CRATE_BREAK") }
   if to_str(d["crate_break"]).len>0 && float(d.get("lab_time",0.0))>to_str(d["crate_break"]).atof() {
      d["crate_break"]=""
      for item in set["items"] {
         if item["kind"]!="crate" { continue }
         def pose=loose.frame(set,int(item["id"]))
         if pose.len==2 { _=lab.hit(set,int(item["id"]),vec.vadd(pose[0],[0.2,0.05,0.0]),[-1.0,0.0,0.0],9.0) }
      }
   }
   drill.update(d,b,dt)
   doors.update(d,b,dt)
   if !fallen { doors.block(d,b) vault.block(b) blasts.barrel_block(d,b) turrets.block(d,b) controls.block(d,b) gallery.block(d,b) }
   for target in d["targets"] {
      lanes.ride(target,dt)
      lanes.tick(d,target,b,dt)
      if !fallen && abs(float(target.get("tilt",0.0)))<0.35 { lanes.block(b,target) }
   }
   ;; Weapons on the ground move with their bodies.
   for item in d["tools"] {
      if int(item.get("body",0))==0 { continue }
      def at=loose.frame(set,int(item["body"]))
      if at.len!=2 { item["body"]=0 item["owned"]=true continue }
      item["turn"]=at[1]
      item["pos"]=vec.vsub(at[0],qrotate(at[1],item["middle"]))
   }
}

;; Seconds the old weapon takes to go down before the next one comes up, and
;; seconds the next one takes to rise.
def f64 STOW_TIME=0.10
def f64 DRAW_TIME=0.28
def f64 SLING_TIME=0.28
def f64 UNSLING_TIME=0.30

fn _stow_old(dict d,dict b,int before,int want,bool stowed,f64 dt) int {
   if want==before || before<0 || stowed || d.contains("lift") || d.contains("grab") || d.contains("pickup_pending") || !d["tools"][before]["owned"] {
      if d.contains("stow_to") { _=dict_remove(d,"stow_to") }
      ;; The next change may come while this one is still rising.
      b["hand_watch"]=float(d.get("draw",0.0))>0.8
      return want
   }
   ;; One that is still on its way up needs no putting away.
   if float(d.get("draw",0.0))<(d.contains("stow_to") ? 1.0 : 0.85) { d["stow_to"]=want b["hand_watch"]=true return before }
   if d.contains("stow_to") { _=dict_remove(d,"stow_to") }
   b["hand_watch"]=true
   want
}

fn update(dict state,dict b,list eye,ptr q,ptr tree,dict sim,f64 elapsed) {
   if !state.contains("drill") { state["drill"]=setup() }
   def d=state["drill"]
   ;; A live scene from the old equipment layout may still carry its tail
   ;; tool. Saves contain no inventory, so no persistent migration is needed.
   if d["tools"].len>7 && d["tools"][7].get("kind","")=="mine" {
      d["tools"]=d["tools"][0:7]
      if int(d.get("held",-1))>=7 { d["held"]= -1 }
      if int(d.get("last_weapon",-1))>=7 { d["last_weapon"]= -1 }
   }
   if !d.contains("time_scale") { d["time_scale"]=float(cmn.env_int_clamped("NY_TIME_SCALE_PCT",100,1,400))/100.0 }
   def f64 dt=low(0.1,high(elapsed,0.0))*float(d["time_scale"])
   d["frame_dt"]=dt
   if !d.contains("loose") {
      d["loose"]=loose.create(tree)
      ;; Whatever lands in water floats, or sinks if it is heavy: the lab's
      ;; pools, the sea with its swell, lakes, rivers and floating streams.
      d["loose"]["surface"]=true
      _trace_pickup=cmn.env_truthy("NY_PICKUP_TRACE")
   }
   if state.get("lab_scene",state.get("lab",false)) && !d.get("stocked",false) { lab.stock(d["loose"]) d["stocked"]=true }
   background(d,b,dt,false)
   ;; The save: read once, then written a second after it changes. Play
   ;; always starts at the scene's entry; the saved checkpoint is kept for
   ;; the pause menu's Return to checkpoint and for respawns.
   if !d.get("save_loaded",false) {
      d["save_loaded"]=true
      _=savegame.load(d)
   }
   ;; The pause menu's Return to checkpoint and Reset progress.
   if state.get("pause_recall",false) {
      state["pause_recall"]=false
      if int(d.get("checkpoint",-1))<0 { d["checkpoint"]=0 }
      _=pickups.recall(d,b,sim)
   }
   if state.get("pause_reset",false) {
      state["pause_reset"]=false
      d["credits"]=0 d["xp"]=0 d["vault_key"]=false d["checkpoint"]= -1 d["downs"]=0 d["fit"]={} d["owned_parts"]={}
      d["post_msg"]="Progress reset" d["post_msg_time"]=1.6
   }
   pickups.update(d,b,dt)
   ;; Stop the transaction clock while a fall, traversal or construction
   ;; hides the hand lift. Resume where the animation left off.
   if !b.get("recovery",0) && float(b["mantle"])<=0.0 && float(b["roll"])<=0.0 &&
   float(b.get("flip",0.0))<=0.0 && !d.get("mine_active",false) {
      _pickup_lift_tick(d,dt)
   }
   vault.update(d,dt)
   savegame.tick(d,dt)
   ;; NY_POWER=1 starts with Power running for good (captures). Default off.
   if !d.contains("power") && cmn.env_truthy("NY_POWER") { d["power"]=1.0e9 }
   ;; NY_CREDITS=N starts with N credits (captures). Default off.
   if !d.contains("credits") && cmn.env_int_clamped("NY_CREDITS",0,0,100000)>0 { d["credits"]=cmn.env_int_clamped("NY_CREDITS",0,0,100000) }
   d["power"]=high(0.0,float(d.get("power",0.0))-dt)
   d["armour"]=high(0.0,float(d.get("armour",0.0))-dt)
   turrets.update(state,d,b,dt,q,tree)
   capture.update(d,b,dt)
   def bool back=sim.get("key_j",false)
   if back && !d.get("back_held",false) { if pickups.recall(d,b,sim) { d["sentry_grace"]=3.0 if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry] recall grace t",d.get("lab_time",0.0)) } } }
   d["back_held"]=back
   blasts.resupply(state,d,b,sim.get("key_u",false),dt)
   if d.contains("pickup_apply") {
      def v=vitals.of(state)
      if int(d["pickup_apply"])==0 { v["health"]=low(1.0,float(v["health"])+0.5) v["hurt"]=0.0 }
      elif int(d["pickup_apply"])==1 { v["shield"]=1.0 }
      d.remove("pickup_apply")
   }
   ;; NY_DOWN_AT=<seconds>: knock the player out at that play time (tests
   ;; the down and checkpoint return).
   if !d.contains("down_at") { d["down_at"]=float(cmn.env_int_clamped("NY_DOWN_AT",0,0,3600)) }
   if float(d["down_at"])>0.0 && float(d.get("lab_time",0.0))>=float(d["down_at"]) {
      d["down_at"]= -1.0
      def v=vitals.of(state)
      v["shield"]=0.0
      if vitals.harm(state,2.0) { b["collapse_pending"]=true }
   }
   if float(d.get("burn",0.0))>0.0 {
      ;; Shield first, and a hot floor never takes the last 5%.
      def v=vitals.of(state)
      def f64 amount=float(d["burn"]),shield=float(v.get("shield",0.0))
      def f64 soak=amount<shield ? amount : shield
      v["shield"]=shield-soak
      v["health"]=high(0.05,float(v["health"])-(amount-soak))
      v["hurt"]=high(float(v["hurt"]),0.45) v["rest"]=0.0
   }
   _hook_items(d,b,q,tree,eye,dt)
   _=blasts.fuel(d,q,tree)
   blasts.barrels_tick(state,d,b,dt)
   glass.tick(d,b,q,tree,dt)
   def set=d["loose"]
   def tools=d["tools"]
   mut int held=int(d["held"]),near= -1
   def f64 x=float(b["x"]),z=float(b["z"]),y=float(b["y"])
   mut f64 best=5.76
   for i in range(tools.len) {
      if i==held || tools[i]["owned"] { continue }
      ;; Look from the chest at the middle of the weapon, lifted off the
      ;; floor it lies on, so the floor itself does not hide it.
      def p=tools[i].contains("middle") && tools[i].contains("turn") ? vec.vadd(tools[i]["pos"],qrotate(tools[i]["turn"],tools[i]["middle"])) : tools[i]["pos"]
      def f64 dx=float(p[0])-x,dz=float(p[2])-z,dy=float(p[1])+0.06-y-0.9
      def f64 dist=dx*dx+dz*dz
      if dist<best && y>float(p[1])-0.9 && y<float(p[1])+0.9 && b["ground"] &&
      (!cast.sphere(q,tree,x,y+0.9,z,dx,dy,dz,0.02) || cast.fraction(q)>0.92) {
         best=dist near=i
      }
   }
   if d.contains("pickup_pending") { near= -1 }
   def f64 a=float(b["yaw"])*0.01745329252,pitch=float(b["pitch"])*0.01745329252
   def forward=[sin(a)*cos(pitch),sin(pitch),-cos(a)*cos(pitch)]
   def right=[cos(a),0.0,sin(a)]
   d["right"]=right d["forward"]=forward d["eye"]=eye
   ;; The frame the hands move in: the eye, or the body from outside.
   b["hold_was"]=b.get("hold_view",[])
   b["hold_view"]=[b.get("eye_pose",b.get("first_person",false)) ? eye : [x,y,z],right,vec.vcross(right,forward),forward]
   def int mine_action=mining.mine_context(state,b,sim,eye,forward,true)
   sim["mine_sampled"]=false
   ;; The Light rail part throws a spot along the view while its gun is
   ;; held; the runtime hands it to the renderer (scene runtime_lights).
   def int lit_held=int(d.get("held",-1))
   if attach.is_gun(lit_held) && to_str(attach.fitted(d,lit_held,"Rail").get("name",""))=="Light" {
      ;; The beam starts 0.9 m out along the view, past the muzzle, so the
      ;; held gun sits behind its cone instead of washing out white.
      d["flashlight"]=[[float(eye[0])+right[0]*0.16+float(forward[0])*0.9,float(eye[1])-0.10+float(forward[1])*0.9,float(eye[2])+right[2]*0.16+float(forward[2])*0.9],forward]
   } elif d.contains("flashlight") { _=dict_remove(d,"flashlight") }
   blasts.grenades(state,d,b,sim,eye,forward,q,tree,dt)
   blasts.rockets(state,d,b,q,tree,dt)
   ;; N (or R3 while aiming on a pad) swaps FMJ and AP rounds.
   def bool swap=sim.get("key_n",false)
   if swap && !d.get("swap_held",false) && attach.is_gun(int(d["held"])) {
      d["ap"]=!d.get("ap",false)
      d["notice"]=d["ap"] ? "AP rounds: through thin walls" : "FMJ rounds"
      d["notice_time"]=1.2
   }
   d["swap_held"]=swap
   ;; Limit angular velocity as a vector. Filtering the wrapped view
   ;; delta here keeps recoil and hand registration in one camera frame.
   def f64 yaw_step=a-float(d.get("view_yaw",a))
   def f64 pitch_step=pitch-float(d.get("view_pitch",pitch))
   d["view_yaw"]=a d["view_pitch"]=pitch
   def f64 yaw_delta=yaw_step>3.14159265 ? yaw_step-6.28318531 : yaw_step< -3.14159265 ? yaw_step+6.28318531 : yaw_step
   def f64 norm=high(high(0.001,dt)*3.1,sqrt(yaw_delta*yaw_delta+pitch_step*pitch_step))
   _=hold.chase(d,"lag_yaw","lag_yaw_v",yaw_delta/norm,33.0,dt)
   _=hold.chase(d,"lag_pitch","lag_pitch_v",pitch_step/norm,33.0,dt)
   hold.carry_motion(d,b,dt)
   def f64 blend=float(d.get("air_weight",0.0))
   def f64 recovery=0.32-0.16*low(1.0,float(b["stride"]))
   d["air_weight"]=b["ground"] || float(b["mantle"])>0.0 ? high(0.0,blend-dt/recovery) : low(1.0,blend+dt*10.0)
   ;; Jump motion: the receiver follows the landing dip and the climb or fall
   ;; through eased copies (about 40 ms), so a touch-down sinks the weapon
   ;; over a few frames instead of in one.
   def f64 settle=1.0-exp(-28.0*dt)
   d["land_ease"]=float(d.get("land_ease",0.0))+(float(b["land"])-float(d.get("land_ease",0.0)))*settle
   d["vy_ease"]=float(d.get("vy_ease",0.0))+(float(b["vy"])-float(d.get("vy_ease",0.0)))*settle
   ;; Control posts at the physics exhibits take F first.
   controls.update(state,d,b,eye,d["forward"],dt)
   gallery.update(state,d,b,eye,d["forward"],dt)
   mut str action=state.get("action","")
   state["action"]=""
   if d.get("mine_active",false) && action=="reload" { action="" }
   ;; The weapon is in the lifting hand, but not yet part of inventory:
   ;; don't change slots, throw it, shoot or begin another pickup mid-lift.
   if d.contains("pickup_pending") { action="" }
   ;; F next to a closed loot crate opens it instead of picking up.
   if action=="use" && vault.open_near(d,b) { action="" }
   ;; At a locked keypad door Use asks the runtime for the keypad.
   if action=="use" && doors.keypad_near(d)>=0 { d["keypad_request"]=true action="" }
   def bool climbing=hold.climbing(b)
   def bool busy=b.get("recovery",0) || float(b["mantle"])>0.0 || climbing || float(b["roll"])>0.0 || float(b.get("flip",0.0))>0.0
   ;; Keep trigger and reload locked until the support hand is back.
   ;; The draw clock must keep running during that return.
   def bool stowed=busy || float(d.get("sling",0.0))>0.06
   ;; Climbing, the sling moves the weapon: ease the draw underneath it.
   d["draw"]=climbing && !b.get("recovery",0) ? low(1.0,float(d.get("draw",0.0))+dt/SLING_TIME) : busy ? 1.0 : d.contains("stow_to") ? low(1.0,float(d.get("draw",0.0))+dt/STOW_TIME) : high(0.0,float(d.get("draw",0.0))-dt/DRAW_TIME)
   if stowed { d["pickup"]=false }
   b["holster"]=high(0.0,float(b.get("holster",0.0))-dt)
   def int before=held
   if d.contains("stow_to") { held=int(d["stow_to"]) }
   if action=="cycle" {
      def int delta=int(state.get("cycle_steps",0))
      state["cycle_steps"]=0
      def int step=delta<0 ? -1 : 1
      mut int count=0
      for item in tools { if item["owned"] { count+=1 } }
      if count>0 && delta!=0 {
         def int clicks=delta*step
         mut int left=1+(clicks-1)%count
         mut int at=held<0 && step<0 ? 0 : held
         while left>0 {
            at=(at+step+tools.len)%tools.len
            if tools[at]["owned"] { left-=1 }
         }
         held=at
      }
   } elif action=="toggle_hands" && !d.contains("grab") {
      if held>=0 { held= -1 }
      else {
         ;; Ownership can change while holstered. Never recall a loose body.
         def int last=int(d.get("last_weapon",-1))
         if last>=0 && last<tools.len && tools[last]["owned"] { held=last }
         else {
            for i in range(tools.len) {
               if tools[i]["owned"] { held=i break }
            }
         }
      }
   } elif action=="fit" {
      ;; The inspect view fits an attachment on the held gun.
      ;; Credits unlock an attachment the first time (attachments.buy).
      ;; The panel already shows what is fitted; only a refusal or a
      ;; purchase needs words.
      def str said=attach.buy(d,held,to_str(state.get("fit_mount","")),to_str(state.get("fit_name","")))
      d["fits"]=int(d.get("fits",0))+1 d["fit_ok"]=said==to_str(state.get("fit_name","")) || str_contains(said," removed") || str_contains(said,"Unlocked")
      if said!=to_str(state.get("fit_name","")) && !str_contains(said," removed") { d["notice"]=said d["notice_time"]=1.6 }
   } elif action=="select" {
      def int slot=int(state.get("slot",-1))
      if slot== -1 || (slot>=0 && slot<tools.len && tools[slot]["owned"]) { held=slot }
   } elif (action=="equip" || (action=="use" && float(d.get("wind",0.0))<0.3)) && near>=0 && !d.contains("grab") {
      ;; Crouch and reach first; the weapon stays where it lies until the
      ;; fingers close on it.
      d["grab"]={"i":near,"t":0.0}
      held= -1
   }
   if d.contains("grab") {
      def g=d["grab"]
      def int i=int(g["i"])
      def item=tools[i]
      def at=_lying(item)
      def f64 dx=float(at[0][0])-x,dz=float(at[0][2])-z
      def f64 gap=sqrt(dx*dx+dz*dz)
      ;; Walk up first: stop a forearm short, with the weapon by the right
      ;; hand, and only then bend down for it. Give up after 1.6 s of walking.
      g["walk"]=float(g.get("walk",0.0))+(gap>0.62 ? dt : 0.0)
      if stowed || item["owned"] || dx*dx+dz*dz>9.0 || float(g["walk"])>1.6 {
         d.remove("grab") b["stoop"]=false b["pickup"]=0.0 b["approach"]=[]
      } elif gap>0.62 && float(g["t"])<=0.0 {
         def f64 a=float(b["yaw"])*0.01745329252
         ;; Aim for a point left of the weapon, so it ends up by the right hand.
         def f64 tx=dx-cos(a)*0.18,tz=dz-sin(a)*0.18
         def f64 tl=max(0.001,sqrt(tx*tx+tz*tz))
         b["approach"]=[tx/tl,tz/tl,min(0.55,0.25+0.3*(gap-0.62))]
         b["pickup"]=0.0
      } else {
         b["approach"]=[]
         def f64 t=float(g["t"])+dt
         g["t"]=t
         if _trace_pickup { print("[pickup] grab",t,"crouch",float(b["crouch"]),"y",float(b["y"])) }
         b["stoop"]=true
         ;; Aim the palm at the middle of the weapon, a hand's width above it.
         def middle=item.contains("middle") ? qrotate(item["turn"],item["middle"]) : [0.0,0.0,0.0]
         b["pickup_point"]=vec.vadd(vec.vadd(at[0],middle),[0.0,0.045,0.0])
         ;; The hand closes. Rushing it or reaching too far can miss: the
         ;; fingers knock the weapon on instead of closing on it.
         mut bool missed=false
         if t>=GRAB {
            def f64 speed=sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
            def f64 risk=low(1.0,high(0.0,(speed-2.0)/2.6))+low(1.0,high(0.0,(gap-0.70)/0.45))+(b["ground"] ? 0.0 : 0.5)
            d["luck"]=(int(d.get("luck",12345))*1103515245+12345)&0x7fffffff
            missed=risk>0.0 && float((int(d["luck"])>>8)&0xffff)/65535.0<risk
            if _trace_pickup { print("[pickup] close speed",speed,"gap",gap,"risk",risk,"missed",missed) }
         }
         if missed {
            if int(item.get("body",0))!=0 {
               def f64 push=1.2+0.5*sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
               def f64 sl=high(0.001,sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"])))
               def f64 kx=sl>0.3 ? float(b["vx"])/sl : dx/high(0.001,gap),kz=sl>0.3 ? float(b["vz"])/sl : dz/high(0.001,gap)
               loose.strike(set,int(item["body"]),vec.vadd(at[0],middle),[kx*push,0.9,kz*push])
            }
            d.remove("grab") b["stoop"]=false
            d["missed"]=1.2
         } elif t>=GRAB {
            ;; Move the physical body into the animated hand, but transfer
            ;; ownership only when the following lift finishes.
            if int(item.get("body",0))!=0 { loose.take(set,int(item["body"])) item["body"]=0 }
            d["pickup_pending"]=i
            d["lift"]=at d["lift_t"]=0.0 d.remove("lift_off")
            d.remove("grab") b["stoop"]=false
            held=i near= -1
         }
      }
   } elif (action=="drop" || action=="use") && held>=0 {
      _throw(d,b,tools[held],held)
      near=held held= -1
   }
   held=_stow_old(d,b,before,held,stowed,dt)
   ;; Holding the key winds up for a throw.
   d["wind"]=held>=0 && !d.contains("pickup_pending") && state.get("winding",false) ? low(1.0,float(d.get("wind",0.0))+dt/0.75) : high(0.0,float(d.get("wind",0.0))-dt*6.0)
   ;; The magazine lives on the item. Everything describing a gesture
   ;; belongs to the current draw and must never leak across a swap.
   if before!=held {
      b["trigger_pressure"]= -1.0
      b["trigger_poses"]=[]
      if held>=0 { d["last_weapon"]=held }
      if before>=0 && d.get("job",{}).len>0 { service.cancel(tools[before],d["job"]) }
      hold.idle(d)
      b["holster"]=held<0 ? 0.45 : 0.0
      b["wall_rotation"]=0 b["service"]=0.0 b["tracked"]=false b["contacts"]=[]
      b["hand_swap"]=held>=0 && !d.contains("lift") b["hand_off"]=[]
      b["trigger_plane"]=[] b["support_plane"]=[]
      d["kat_seen"]= -1.0 d["katana"]=0.0 d["katana_stop"]=0.0
      ;; A weapon lifted from the floor is already in the hands: no draw.
      d["pickup"]=d.contains("lift")
      d["draw"]=held>=0 && !d.contains("lift") ? 1.0 : 0.0
      d["travel"]=0.0 d["recoil_phase"]=1.0
      d["wait"]=held>=0 ? 0.24 : 0.0
      d["reload"]=0.0 d["flash"]=0.0 d["ready"]=0.0 d["hot"]=0.0
   }
   d["missed"]=high(0.0,float(d.get("missed",0.0))-dt)
   d["near"]=near d["held"]=held
   b["armed"]=held>=0
   def f64 slung=before!=held || held<0 || b.get("recovery",0) ? 0.0 : float(d.get("sling",0.0))
   d["sling"]=held<0 || b.get("recovery",0) ? 0.0 : climbing ? low(1.0,slung+dt/SLING_TIME) : high(0.0,slung-dt/UNSLING_TIME)
   b["sling"]=d["sling"]
   hold.stand_off(b,q,tree,forward,held>=0 && !stowed && b["ground"] && float(b["prone"])<0.02 && !b.get("swimming",false) && !b.get("first_person",false),dt)
   ;; Reach over the first 80 % of the grab, then hold while it closes.
   b["pickup"]=d.contains("grab") ? low(1.0,float(d["grab"]["t"])/(0.8*GRAB)) : 0.0
   if !d.contains("grab") && b.get("approach",[]).len>0 { b["approach"]=[] }
   b["tool"]=muzzle.model_index(held)
   b["slot"]=held
   d["cycle"]=0.0
   ;; One press survives a short cooldown or the end of a draw.
   d["buffer"]=before!=held || b.get("recovery",0) ? 0.0 : state.get("trigger",false) ? 0.14 : high(0.0,float(d.get("buffer",0.0))-dt)
   if d.contains("pickup_pending") { d["buffer"]=0.0 }
   def bool tap=float(d["buffer"])>0.0
   state["trigger"]=false
   def bool secondary=sim.get("secondary",false)
   def bool alt=secondary && !d.get("alt",false)
   d["alt"]=secondary
   ;; A utility muzzle (gravity, gates, grapple) takes the trigger.
   def int drive=attach.mode(d)
   d["mode"]=drive
   if d.get("mine_active",false) {
      mining.mine_update(state,b,eye,right,forward,dt,mine_action)
      return
   }
   if drive!=attach.GRAVITY || stowed { d["carry"]=0 }
   d["punt_flash"]=high(0.0,float(d.get("punt_flash",0.0))-dt)
   d["aim_item"]=drive==attach.GRAVITY && !stowed ? lab.aim(d,q,tree,eye,forward) : 0
   if drive==attach.LAUNCHER && !stowed && float(d["draw"])<0.30 && tap {
      blasts.launch(d,b,eye,forward)
   }
   if drive>=attach.GRAVITY && drive!=attach.LAUNCHER && !d.contains("pickup_pending") && !stowed && float(d["draw"])<0.30 {
      lab.operate(d,b,sim,q,tree,eye,forward,tap,alt,dt)
      if tap || alt { d["buffer"]=0.0 d["hot"]=1.0 }
      if d.contains("punt") {
         def dir=d["punt"]
         d.remove("punt")
         ;; The punt fans out a little and topples the first target in its
         ;; reach: 9 m for a tap, up to 16 m and four times the force charged.
         mut int hit= -1
         mut f64 best=float(d.get("punt_reach",9.0))
         for k in [[0.0,0.0],[0.06,0.0],[-0.06,0.0],[0.0,0.06],[0.0,-0.06],[0.12,0.0],[-0.12,0.0]] {
            def ray=vec.vunit(muzzle.along(muzzle.along(dir,d["right"],float(k[0])),vec.vcross(d["right"],dir),float(k[1])))
            for i in range(d["targets"].len) {
               def f64 t=lanes.board_hit(d["targets"][i],eye,ray,best)
               if t<best { best=t hit=i }
            }
         }
         if hit>=0 {
            d["blame"]="Gravity"
            lanes.fall(d,hit,dir,muzzle.along(eye,dir,best),64.0*float(d.get("punt_power",1.0)))
            d.remove("blame")
            d["punt_end"]=muzzle.along(eye,dir,best)
         }
         b["kick"]=float(b.get("kick",0.0))+0.15
      }
   }
   d["fire_held"]=sim.get("fire",false)
   if (held!=muzzle.KATANA_SLOT && held>=0) || stowed { d["charging"]=false d["melee_charge"]=0.0 b["charge"]=0.0 }
   if held<0 && !stowed && !d.contains("grab") && !b.get("swimming",false) && !b.get("hook",false) {
      melee.melee(d,b,q,tree,forward,tap,dt)
   } else { b["jab"]=0.0 d["melee"]=0.0 b["guard"]=0.0 }
   if held<0 { b["lower"]=0.0 b["grip"]=[] d["hot"]=0.0 d["bash"]=0.0 return }
   ;; Hold the ready position briefly after each shot.
   d["ready"]=high(0.0,float(d.get("ready",0.0))-dt)
   ;; It comes up on a curve with no first jerk: a plain exponential threw a
   ;; hip-carried rifle 17 cm in the first frame.
   def f64 hot=float(d["ready"])>0.0 ? 1.0 : 0.0
   def raise_=carry.ease([float(d.get("hot",0.0))-hot,0.0,0.0],[float(d.get("hot_v",0.0)),0.0,0.0],hot>0.0 ? 36.0 : 11.0,dt)
   d["hot"]=low(1.0,high(0.0,hot+float(raise_[0][0]))) d["hot_v"]=raise_[1][0]
   def weapon=tools[held]
   d["flash"]=high(0.0,float(d["flash"])-dt)
   d["wait"]=high(0.0,float(d["wait"])-dt)
   melee.bash(d,b,q,tree,forward,held!=muzzle.KATANA_SLOT && sim.get("key_x",false) && !d.contains("pickup_pending") && !stowed && float(d["reload"])<=0.0 && float(b["mantle"])==0.0 && !b.get("on_ladder",false),dt)
   def solved=weapon.get("hold",{})
   if solved.contains("anatomy") { weapon["anatomy"]=solved["anatomy"] }
   ;; A swap, a fall or a climb clears the timer and drops the job.
   if d.get("job",{}).len>0 && float(d["reload"])<=0.0 { service.cancel(weapon,d["job"]) hold.idle(d) }
   if d.get("job",{}).len==0 && !d.contains("pickup_pending") && (action=="reload" || int(weapon["rounds"])==0) && weapon["rounds"]!=weapon["capacity"] && !stowed && float(d["draw"])<0.25 {
      d["job"]=service.begin(weapon,muzzle.model_index(held))
      d["reload"]=1.0
   }
   ;; Contacts of the resting hold, or the old hand-tuned ones for a tool
   ;; whose mesh offered no solution.
   if !weapon.contains("seated") {
      def hands=weapon.get("profile",{}).get("hands",[])
      if solved.contains("contacts") { weapon["seated"]=solved["contacts"] }
      elif hands.len>1 { weapon["seated"]=hold.stock_seat(hands[0],muzzle.model_index(held),1.0) }
   }
   def rest=weapon.get("seated",[])
   b["tracked"]=rest.len>=18
   b["contacts"]=rest
   b["fingers"]=solved.contains("left") ? [solved["left"],solved["right"],1.0,1.0] : []
   b["support_fit"]=1.0
   d["work"]=0.0 d["cues"]=[]
   mut dict released={}
   if d.get("job",{}).len>0 && rest.len>=18 {
      def job=d["job"]
      mut list keep=[]
      for k in [0,1,2,3,4,5,12,13,14] { keep=keep.append(float(rest[k])) }
      def step=service.advance(job,weapon,keep,hold.pouch(b,d),dt)
      def h=step["hand"]
      mut list contacts=[]
      for k in range(rest.len) { contacts=contacts.append(k<6 ? float(h[k]) : (k>=12 && k<15 ? float(h[k-6]) : float(rest[k]))) }
      b["contacts"]=contacts
      if b["fingers"].len==4 { b["fingers"]=[step["use"]=="mag" ? solved["fingers_mag"] : solved["left"],solved["right"],step["grip"],1.0] }
      b["support_fit"]=1.0-float(step["reach"])
      d["cycle"]=step["cycle"] d["work"]=step["work"] d["cues"]=job["cues"] d["handle"]=step["draw"]
      d["reload_drop"]=step.get("drop",0.0) d["rechamber"]=step.get("rechamber",0.0)
      for cue in job["cues"] {
         if cue=="spill" { released=job }
         elif cue=="out" { d["jolt_v"]=float(d.get("jolt_v",0.0))-0.65 }
         elif cue=="in" { d["jolt_v"]=float(d.get("jolt_v",0.0))+2.6 }
         elif cue=="grab" { d["jolt_v"]=float(d.get("jolt_v",0.0))-0.45 }
         elif cue=="bolt" { d["jolt_v"]=float(d.get("jolt_v",0.0))-1.55 }
      }
      if step["done"] { hold.idle(d) }
   } elif d.get("job",{}).len>0 { hold.idle(d) weapon["rounds"]=weapon["capacity"] }
   ;; The receiver sits on a spring: a seated magazine and a closing bolt
   ;; both knock it.
   mut f64 jolt=float(d.get("jolt",0.0)),jv=float(d.get("jolt_v",0.0))
   mut f64 left=low(dt,0.05)
   while left>0.0 {
      def f64 h=low(left,0.004)
      jv+=(-720.0*jolt-24.0*jv)*h
      jolt+=jv*h
      left-=h
   }
   d["jolt"]=jolt d["jolt_v"]=jv
   def f64 reload=float(d["work"])
   b["service"]=reload
   def f64 traverse=high(float(b["roll"]),float(b["mantle"]))
   b["lower"]=high(reload,sin(3.14159265359*traverse))
   ;; `shoulder` picks the weapon model, not the camera: with one pose for
   ;; both views (eye_pose) the shoulder camera hangs the weapon from the
   ;; character's own eye, exactly as first person does.
   def bool eye_pose=b.get("eye_pose",false) && b.get("head_eye",[]).len==3
   def bool shoulder=int(state.get("view_shoulder",state.get("shoulder",0)))!=0 && !state.get("inside",false) && !eye_pose
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   ;; Fade the eye mount into the same chest mount used from outside.
   ;; Keeping the blend through wing folding avoids an origin discontinuity.
   def f64 stand=1.42-1.2*float(b["prone"])-0.62*float(b["crouch"])
   mut list origin=hold.weapon_origin(b,eye,right,forward,shoulder)
   if !shoulder && fly>0.0 { origin=muzzle.along(origin,vec.vsub(hold.weapon_origin(b,eye,right,forward,true),origin),fly) }
   d["origin"]=origin
   if held==muzzle.KATANA_SLOT {
      if !stowed && !b.get("swimming",false) { melee.katana(d,b,q,tree,forward,tap,dt,tools) }
      elif float(d["sling"])>0.0 && d.contains("sling_from") {
         ;; No swing to solve while climbing: carry on from the last hold.
         def was=d["sling_from"]
         b["grip"]=[vec.vadd(was[0],[float(b["x"]),float(b["y"]),float(b["z"])]),was[1],was[2],was[3]]
      } else { b["grip"]=[] }
      if b["grip"].len==4 { b["grip"]=_rise(d,b["grip"],dt) }
      if b["grip"].len==4 && b.contains("spine_at") { b["grip"]=hold.outside_body(b["grip"],hold.spine_now(b),held,b.get("contacts",[])) }
      ;; Down and up again on a change of weapon, like the guns.
      if b["grip"].len==4 && float(d["draw"])>0.0 { b["grip"][0]=muzzle.along(b["grip"][0],b["hold_view"][2],-0.16*service.smooth(float(d["draw"]))) }
      if !stowed && b["grip"].len==4 { d["sling_from"]=[vec.vsub(b["grip"][0],[float(b["x"]),float(b["y"]),float(b["z"])]),b["grip"][1],b["grip"][2],b["grip"][3]] }
      return
   }
   mut bool shot=false
   if attach.is_gun(held) && drive==held && !d.contains("pickup_pending") && !stowed && int(weapon["rounds"])>0 && float(d["draw"])<0.30 && float(d.get("bash",0.0))<=0.0 && (tap || ((held==1 || held==attach.SMG) && sim.get("fire",false))) && float(d["wait"])<=0.0 && float(d["reload"])<=0.0 && float(b["mantle"])==0.0 && float(b["roll"])==0.0 {
      shot=true
      ;; A third of the way up on the shot itself, the rest within 60 ms.
      d["hot"]=high(float(d.get("hot",0.0)),0.3) d["hot_v"]=high(float(d.get("hot_v",0.0)),22.0)
      d["flash"]=0.085 d["wait"]=weapon["delay"] d["ready"]=0.55
      weapon["rounds"]=int(weapon["rounds"])-1
      def f64 tame=attach.stat(d,held,"recoil")
      controller.kick(b,(held==3 ? 0.58 : held==attach.SMG ? 0.11 : held==1 ? 0.12 : (held==2 ? 0.52 : 0.30))*(1.0-0.5*float(b["aim"]))*(1.0-0.28*service.smooth(float(b["prone"])))*tame)
      d["queued_shot"]=true
      ;; Push the view up and a little to one side. Aiming braces it.
      def f64 brace=1.0-0.42*float(b["aim"])-0.18*float(b["crouch"])
      def f64 climb=(held==3 ? 3.1 : held==attach.SMG ? 0.56 : held==1 ? 0.62 : (held==2 ? 2.7 : 1.25))*tame
      d["shake"]=(int(d.get("shake",17))*1103515245+12345)&0x7fffffff
      def f64 wander=float((int(d["shake"])>>10)&0xfff)/2047.5-1.0
      d["punch_vp"]=float(d.get("punch_vp",0.0))+climb*brace*59.8
      d["punch_vy"]=float(d.get("punch_vy",0.0))+climb*brace*(0.10+0.42*wander)*59.8
      d["buffer"]=0.0
   }
   _=hold.recoil_kick(d,held,dt,shot)
   ;; One sweep from the chest decides how far the weapon folds away. A dead
   ;; band and a slow release keep it still while the player shuffles.
   def int rig=held
   def f64 need=muzzle.nose(rig,true)+attach.length(d,held)+0.46
   mut f64 crowd=0.0
   ;; Prone, the chest is 22 cm up: a sweep 33 cm under it would run through
   ;; the floor and fold the rifle muzzle-up. Keep it above the ground.
   def f64 sweep_y=high(stand-0.33,0.16)
   if float(b["mantle"])<=0.0 && float(b["roll"])<=0.0 &&
   cast.sphere(q,tree,x,y+sweep_y,z,need*float(forward[0]),need*float(forward[1]),need*float(forward[2]),0.07) {
      crowd=low(1.0,high(0.0,(1.0-cast.fraction(q))*need/0.34))
   }
   def f64 want=float(d.get("crowd",0.0))
   if abs(crowd-want)>0.05 || crowd==0.0 || crowd==1.0 { d["crowd"]=crowd }
   def f64 fold=float(d.get("tuck",0.0)),gap=float(d["crowd"])-fold
   d["tuck"]=fold+gap*(1.0-exp(-(gap>0.0 ? 15.0 : 6.5)*dt))
   if float(d["tuck"])<0.002 { d["tuck"]=0.0 }
   b["folded"]=d["tuck"]
   mut list axes=hold.receiver(d,b,rig,weapon.get("imported",false),shoulder)
   if fly>0.0 {
      def flown=hold.flight_receiver(d,b,rig,weapon.get("imported",false))
      if flown.len==4 { axes=hold.blend_frame(axes,flown,fly) }
      elif !shoulder { axes=hold.blend_frame(axes,hold.receiver(d,b,rig,weapon.get("imported",false),true),fly) }
   }
   b["grip"]=_rise(d,hold.clear_walls(b,q,tree,origin,axes,held,dt,float(d["tuck"]),d,weapon),dt)
   ;; Every view: the first-person body is the same body (pose matrix
   ;; fp_relay_floor), so the weapon stays out of it there as well.
   if b.contains("spine_at") && b["grip"].len==4 { b["grip"]=hold.outside_body(b["grip"],hold.spine_now(b),held,b.get("contacts",[])) }
   if b["grip"].len==4 && attach.is_gun(held) && !stowed {
      def ray=_sight_ray(d,b,b["grip"],held)
      b["grip"]=hold.face_point(d,b,b["grip"],_shot(d,q,tree,ray[0],ray[1],true),held,dt)
   }
   if b["grip"].len==4 { b["grip"]=hold.along_line(d,b,b["grip"],held,dt) }
   ;; Inspect (T): ease the gun out left of the view centre, muzzle to the
   ;; left and the top tipped toward the eye, so both mounts show.
   mut dict inspecting={}
   if is_dict(state.get("inspect",nil)) { inspecting=state["inspect"] }
   def bool looking=bool(inspecting.get("open",false)) && attach.is_gun(held)
   def f64 cursor=float(inspecting.get("x",0.0))
   def f64 ins_t=float(d.get("inspect_t",0.0))
   d["inspect_t"]=ins_t+((looking ? 1.0 : 0.0)-ins_t)*(1.0-exp(-9.0*dt))
   b["trigger_poses"]=solved.get("trigger",[])
   def bool safe=stowed || looking || float(d["reload"])>0.0 || float(d["draw"])>=0.30 || float(d.get("bash",0.0))>0.0
   b["trigger_pressure"]=finger.pressure(float(b.get("trigger_pressure",-1.0)),dt,
      high(float(b["aim"]),float(d["hot"])),float(d["flash"]),(held==1 || held==attach.SMG) && drive==held && d["fire_held"],safe)
   if float(d["inspect_t"])>0.002 && b["grip"].len==4 { b["grip"]=hold.inspect_pose(b["grip"],float(d["inspect_t"]),origin,forward,held,cursor) }
   ;; Spawn from this frame’s final receiver, including lean and clearance.
   if released.len>0 { _spill(d,b,weapon,released) }
   if _trace_pickup { print("[pickup] lift",float(d.get("lift_t",-1.0)),"held",held,"pickup",float(b["pickup"]),"crouch",float(b["crouch"])) }
   if shot && !state.get("defer_shot",false) { resolve_shot(state,b,q,tree) }
}

;; On a taut line the rope pulls the muzzle toward the anchor: the weapon
;; turns about the grip until the barrel lies along the line, as a real
;; launcher would under tension. The turn follows a damped spring, so it
;; swings into line and settles rather than snapping, and it eases off for
;; an anchor far behind the view, where a wrist could not follow.
;; The grapple also takes loose bodies (crates, dropped weapons). A press
;; that finds a body nearer than the world anchor, or finds only a body,
;; hooks the body instead: the line follows it, holding reels it in at
;; 6 m/s to 1.6 m, and a taut line drags it toward the player along the
;; floor (no lift unless the line points up). The player is not pulled.
fn _hook_items(dict d,dict b,ptr q,ptr tree,list eye,f64 dt) {
   if !d.contains("loose") { return }
   def set=d["loose"]
   def bool down=b.get("hook_down",false)
   def bool fresh=down && !d.get("hook_was",false)
   d["hook_was"]=down
   if !down || attach.mode(d)!=attach.GRAPPLE {
      ;; A latched line must not stay on where a released body was.
      if int(b.get("hook_item",0))>0 { b["hook"]=false }
      b["hook_item"]=0
      return
   }
   def f64 yaw=float(b["yaw"])*0.01745329252,pitch=float(b["pitch"])*0.01745329252
   def f=[sin(yaw)*cos(pitch),sin(pitch),-cos(yaw)*cos(pitch)]
   def chest=[float(b["x"]),float(b["y"])+1.1,float(b["z"])]
   if fresh {
      mut f64 reach=practice.hook_range
      if b.get("hook",false) && b.get("anchor",[]).len==3 { def gap=vec.vsub(b["anchor"],eye) reach=sqrt(vec.vdot(gap,gap)) }
      mut int id=lab.nearest(set,q,tree,eye,f,reach)
      if id==0 && !b.get("hook",false) { id=lab.cone(set,q,tree,eye,f,reach,6.0) }
      if id>0 {
         def pose=loose.frame(set,id)
         if pose.len==2 {
            def at=pose[0]
            b["hook_item"]=id
            b["anchor"]=at
            def gap=vec.vsub(at,chest)
            b["rope"]=sqrt(vec.vdot(gap,gap))
            b["hook"]=true b["hook_time"]=0.0 b["hook_aim"]=[]
            if b.get("glide_trace",false) { print("[hook] item",id,"rope",b["rope"]) }
         }
      }
   }
   def int id=int(b.get("hook_item",0))
   if id<=0 || !b.get("hook",false) { b["hook_item"]=0 return }
   def pose=loose.frame(set,id)
   if pose.len!=2 { b["hook_item"]=0 b["hook"]=false return }
   b["anchor"]=pose[0]
   def line=vec.vsub(pose[0],chest)
   def f64 dist=sqrt(vec.vdot(line,line))
   b["rope"]=high(1.6,float(b.get("rope",dist))-6.0*dt)
   if dist>float(b["rope"]) && dist>0.01 {
      mut goal=vec.vadd(chest,vec.vscale(line,float(b["rope"])/dist))
      ;; Drag along the floor: never lift a body the line does not lift.
      if float(goal[1])>float(pose[0][1]) && float(line[1])<0.0 { goal=[goal[0],pose[0][1],goal[2]] }
      loose.guide(set,id,goal,dt)
   }
}

fn _sight_ray(dict d,dict b,list axes,int held) list {
   def int kind=attach.optic_kind(d,held)
   if b.get("first_person",false) && float(b.get("aim",0.0))>0.9 {
      if kind>=2 && float(b.get("optic",0.0))>=0.30 && practice.lens_view() {
         return [muzzle.objective(axes,held),axes[3],axes[1]]
      }
      ;; The collimated reflex dot is the eye ray parallel to the tube.
      if kind==1 { return [d["eye"],axes[3],axes[1]] }
   }
   [d["eye"],d["forward"],d["right"]]
}

fn _converge(list tip,list point,list axis) list {
   def offset=vec.vsub(point,tip)
   vec.vdot(offset,axis)>0.025 ? vec.vunit(offset) : axis
}

fn resolve_shot(dict state,dict b,ptr q,ptr tree) {
   ;; Wait for the final grip fit. The camera only chooses a point. The
   ;; muzzle owns the hit, tracer and flash, including in shoulder view.
   def d=state["drill"]
   if !d.get("queued_shot",false) { return }
   d["queued_shot"]=false
   def int held=int(d["held"])
   def axes=b.get("grip",[])
   if held<0 || axes.len!=4 { return }
   def sight=_sight_ray(d,b,axes,held)
   def forward=sight[1],right=sight[2]
   def bool imported=d["tools"][held].get("imported",false)
   def f64 length=muzzle.nose(held,imported)+attach.length(d,held)
   def tip=muzzle.along(muzzle.muzzle(axes,held,imported),axes[3],attach.length(d,held))
   d["muzzle"]=tip
   d["blocked"]=false
   d["impacts"]=[] d["shots"]=int(d.get("shots",0))+1
   d["shot_noise"]=float(attach.fitted(d,held,"Muzzle").get("noise",0.0))
   ;; A thin rail can lie between the fitted receiver and the tip even
   ;; when both ends are clear. Stop at the near face in that case.
   def base=muzzle.along(tip,axes[3],-length),barrel=vec.vsub(tip,base)
   def bool covered=cast.sphere(q,tree,base[0],base[1],base[2],barrel[0],barrel[1],barrel[2],0.012)
   def prop=smash.ray(base,axes[3],covered ? length*cast.fraction(q) : length)
   if prop.len>0 {
      def at=_shot(d,q,tree,base,axes[3],false,[],{},length)
      d["muzzle"]=at d["blocked"]=true d["ends"]=[at]
      return
   }
   if covered {
      def contact=muzzle.along(base,barrel,cast.fraction(q))
      def normal=[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]
      d["muzzle"]=contact
      d["blocked"]=true
      d["ends"]=[contact]
      d["impacts"]=[{"p":contact,"n":normal,"dir":axes[3],"steel":false}]
      return
   }
   ;; Each bullet first picks its point under the pattern from the eye,
   ;; then flies there from the muzzle.
   def up=vec.vcross(right,forward)
   def offsets=_pattern(d,b,held)
   mut list ends=[]
   mut list goal=[]
   def links=portals.views(state)
   def peer={}
   for o in offsets {
      def aim=vec.vunit(muzzle.along(muzzle.along(forward,right,float(o[0])),up,float(o[1])))
      def point=_shot(d,q,tree,sight[0],aim,true,links,peer)
      if goal.len==0 { goal=point }
      ;; Never reverse a projectile into the player at point-blank range.
      def direction=_converge(tip,point,axes[3])
      ends=ends.append(_shot(d,q,tree,tip,direction,false,links,peer))
   }
   d["ends"]=ends
   if smoke.standing()>0 { for end in ends { smoke.pierce(tip,end) } }
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] held",held,"burst",d.get("burst",0),"offsets",offsets,"goal",goal,"tip",tip) }
}

fn _hash(f64 n,f64 k) f64 {
   def f64 x=sin(n*12.9898+k*78.233)*43758.5453
   x-float(int(x))+(x<0.0 ? 1.0 : 0.0)
}

;; Where each bullet goes, as small angles (radians) right and up of the
;; view centre. A cone that tightens aimed, widens with speed and in the
;; air and blooms over a burst; the Relay adds a learnable drift over a
;; burst (first three tight, then up and swaying); the Fan throws eight
;; pellets in a fixed ring round a centre pellet, tighter when aimed.
fn _pattern(dict d,dict b,int held) list {
   def f64 now=float(d.get("lab_time",0.0))
   def f64 delay=float(d["tools"][held]["delay"])
   def int burst=now-float(d.get("burst_time",-9.0))<delay*2.2+0.05 ? int(d.get("burst",0))+1 : 0
   d["burst"]=burst d["burst_time"]=now
   def f64 ads=low(1.0,high(0.0,float(b.get("aim",0.0))))
   def f64 pace=sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
   def bool air=!b["ground"]
   def list hip=[1.4,2.2,1.0,5.0,0.0,2.0],tight=[0.22,0.32,0.75,0.0,0.0,0.30]
   def f64 cone_deg=float(hip[held])*(1.0-ads)+float(tight[held])*ads+pace*(0.25-0.17*ads)+(air ? 2.5-1.3*ads : 0.0)+
   ((held==1 || held==attach.SMG) ? low(1.5,0.18*float(burst))*(1.0-0.66*ads) : 0.0)
   def f64 rad=0.01745329252
   def f64 n=float(int(d.get("shots",0)))
   mut list out=[]
   if held==2 {
      def f64 ring=(2.6-0.65*ads)*rad,turn=_hash(n,7.0)*6.2831853
      out=out.append([0.0,0.0])
      for k in range(7) {
         def f64 a=turn+6.2831853*float(k)/7.0
         def f64 jr=(0.5*_hash(n,float(k)+1.0))*rad,ja=_hash(n,float(k)+11.0)*6.2831853
         out=out.append([ring*cos(a)+jr*cos(ja),ring*sin(a)+jr*sin(ja)])
      }
      return out
   }
   mut f64 px=0.0,py=0.0
   if (held==1 || held==attach.SMG) && burst>2 {
      def f64 m=float(burst-2)
      px=0.55*sin(0.55*m)*rad
      py=0.14*low(6.0,m)*rad
   }
   ;; A settled first Relay round registers on the dot. Retain the
   ;; authored moving, airborne, hip and sustained burst dispersion.
   if held==1 && ads>=0.999 && !air && pace<0.05 && burst==0 { return [[0.0,0.0]] }
   ;; Uniform point in the cone.
   def f64 r=cone_deg*rad*sqrt(_hash(n,3.0)),a=_hash(n,5.0)*6.2831853
   [[px+r*cos(a),py+r*sin(a)]]
}
