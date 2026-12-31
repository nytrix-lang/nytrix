;; Named prop grips and levers in the world, sharing the console reach and the
;; player's hand IK. A prop adds entries to d["interactions"]; F/use or a shot
;; ray finds the nearest handle within reach, and the hand follows a moving grip
;; or lever pivot through motion_graph's persistent contact. Existing console
;; buttons and weapons keep their own paths.
module core.os.render.viewer.engine.world.parts.interact(register_grip,register_lever,place,prop_items,prop_ray,prop_target,prop_hint,prop_activate,prop_pull,prop_update,prop_release)
use core
use core.math (sqrt,sin,cos,abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.play.player.motion_graph as motion

def f64 REACH=2.2

fn prop_items(dict d) list {
   if !d.contains("interactions") { d["interactions"]=[] }
   d["interactions"]
}

fn _unit(list v) list {
   if v.len!=3 { return [0.0,1.0,0.0] }
   def f64 n=sqrt(float(v[0])*float(v[0])+float(v[1])*float(v[1])+float(v[2])*float(v[2]))
   n<0.000001 ? [0.0,1.0,0.0] : [float(v[0])/n,float(v[1])/n,float(v[2])/n]
}

fn _qrotate(list q,list p) list {
   if q.len!=4 { return p }
   def f64 x=float(q[0]),y=float(q[1]),z=float(q[2]),w=float(q[3])
   def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
   def f64 tx=2.0*(y*pz-z*py),ty=2.0*(z*px-x*pz),tz=2.0*(x*py-y*px)
   [px+w*tx+y*tz-z*ty,py+w*ty+z*tx-x*tz,pz+w*tz+x*ty-y*tx]
}

fn _world(dict item,list local) list {
   def origin=item.get("origin",[0.0,0.0,0.0]),turn=item.get("turn",[0.0,0.0,0.0,1.0])
   def q=origin.len==3 && turn.len==4 ? _qrotate(turn,local) : local
   [float(origin[0])+float(q[0]),float(origin[1])+float(q[1]),float(origin[2])+float(q[2])]
}

;; Place a registered interaction on a moving prop. Local points stay fixed;
;; origin and quaternion move the handle and lever frame together.
fn place(dict d,int index,list origin,list turn=[0.0,0.0,0.0,1.0]) bool {
   def all=prop_items(d)
   if index<0 || index>=all.len || origin.len!=3 || (turn.len!=4 && turn.len!=0) { return false }
   all[index]["origin"]=origin
   all[index]["turn"]=turn.len==4 ? turn : [0.0,0.0,0.0,1.0]
   true
}

fn register_grip(dict d,str name,list at,list pole,dict opts={}) int {
   "Add a world grip point [x,y,z] with palm pole direction; returns its index."
   if at.len!=3 || pole.len!=3 { return -1 }
   def all=prop_items(d)
   def int hand=opts.contains("hand") ? int(opts["hand"]) : 0
   def f64 radius=opts.contains("radius") ? float(opts["radius"]) : 0.18
   def f64 seconds=opts.contains("seconds") ? float(opts["seconds"]) : 0.0
   def list item={"kind":"grip","name":name,"at":at,"pole":_unit(pole),"radius":radius,"hand":hand,"seconds":seconds,
      "origin":[0.0,0.0,0.0],"turn":[0.0,0.0,0.0,1.0]}
   all=all.append(item)
   d["interactions"]=all
   all.len-1
}

fn register_lever(dict d,str name,list pivot,list axis,list arm,list pole,dict opts={}) int {
   "Add a lever: handle point is pivot + rotate(arm, axis, angle)."
   if pivot.len!=3 || axis.len!=3 || arm.len!=3 || pole.len!=3 { return -1 }
   def all=prop_items(d)
   def int hand=opts.contains("hand") ? int(opts["hand"]) : 0
   def f64 radius=opts.contains("radius") ? float(opts["radius"]) : 0.18
   def f64 angle=opts.contains("angle") ? float(opts["angle"]) : 0.0
   def f64 least=opts.contains("min") ? float(opts["min"]) : -1.2
   def f64 most=opts.contains("max") ? float(opts["max"]) : 1.2
   def f64 step=opts.contains("step") ? float(opts["step"]) : 0.35
   def list item={"kind":"lever","name":name,"pivot":pivot,"axis":_unit(axis),"arm":arm,"pole":_unit(pole),
      "radius":radius,"hand":hand,"angle":angle,"min":least,"max":most,"step":step,
      "origin":[0.0,0.0,0.0],"turn":[0.0,0.0,0.0,1.0]}
   all=all.append(item)
   d["interactions"]=all
   all.len-1
}

fn prop_target(dict d,int index) list {
   "World point of the handle currently exposed by an interaction."
   def all=prop_items(d)
   if index<0 || index>=all.len { return [] }
   def item=all[index]
   if to_str(item["kind"])=="lever" {
      def local=motion.lever_target(item["pivot"],item["axis"],item["arm"],float(item["angle"]))
      local.len==3 ? _world(item,local) : []
   } else { _world(item,item["at"]) }
}

fn prop_ray(dict d,list start,list dir,f64 limit=REACH) list {
   "Nearest grip or lever handle along a ray: [index, distance], or [-1, limit]."
   mut int best_index=-1
   mut f64 best=limit
   def all=prop_items(d)
   def f64 dx=float(dir[0]),dy=float(dir[1]),dz=float(dir[2])
   for i in range(all.len) {
      def p=prop_target(d,i)
      if p.len!=3 { continue }
      def f64 r=float(all[i].get("radius",0.18))
      def f64 ox=float(start[0])-float(p[0]),oy=float(start[1])-float(p[1]),oz=float(start[2])-float(p[2])
      def f64 b=ox*dx+oy*dy+oz*dz
      def f64 c=ox*ox+oy*oy+oz*oz-r*r
      def f64 disc=b*b-c
      if disc<0.0 { continue }
      def f64 at=-b-sqrt(disc)
      if at>0.0 && at<best { best=at best_index=i }
   }
   [best_index,best]
}

fn prop_hint(dict d,list eye,list forward,f64 reach=REACH) str {
   def hit=prop_ray(d,eye,forward,reach)
   d["focused_interaction"]=hit[0]
   def int i=int(hit[0])
   if i<0 { return "" }
   def item=prop_items(d)[i]
   def str kind=to_str(item["kind"])
   if kind=="lever" {
      def f64 angle=float(item["angle"])
      to_str(item["name"])+"   /   "+"lever "+to_str(int(angle*57.2957795))+" deg   F to pull   Space to release"
   } else {
      to_str(item["name"])+"   /   grip   F to hold   F again to release"
   }
}

fn _choose_hand(dict body,dict item) int {
   def int hand=int(item.get("hand",0))
   if hand==5 || hand==9 { return hand }
   body.get("armed",false) ? 5 : 9
}

fn _release_body(dict body) {
   if !body.contains("clock") { return }
   _=motion.release(body,0)
   body.remove("interaction")
}

fn prop_release(dict d,dict body) bool {
   "Release the hand from any active prop grip or lever."
   if !is_dict(body) { return false }
   def had=body.contains("interaction") || body.contains("hand_contact") || body.contains("hand_contacts")
   _release_body(body)
   had
}

fn prop_pull(dict d,dict body,int index,f64 delta) bool {
   "Move a lever by `delta` radians (clamped) and keep the active hand on its handle."
   def all=prop_items(d)
   if index<0 || index>=all.len || to_str(all[index]["kind"])!="lever" { return false }
   def item=all[index]
   def f64 angle=low(float(item["max"]),high(float(item["min"]),float(item["angle"])+delta))
   def active=body.get("interaction",{})
   if angle==float(item["angle"]) && (!is_dict(active) || int(active.get("index",-1))!=index) { return false }
   item["angle"]=angle
   if is_dict(body) && body.contains("clock") {
      def int hand=_choose_hand(body,item)
      def p=prop_target(d,index)
      if p.len==3 {
         _=motion.lever(body,hand,item["pivot"],item["axis"],item["arm"],item["pole"],angle,0.0)
         body["interaction"]={"index":index,"hand":hand,"kind":"lever"}
      }
   }
   true
}

fn prop_activate(dict d,dict body,list eye,list forward,f64 reach=REACH) bool {
   "Use the focused grip or lever. Returns true when the action was consumed."
   def hit=prop_ray(d,eye,forward,reach)
   def int index=int(hit[0])
   if index<0 || !is_dict(body) || !body.contains("clock") { return false }
   def all=prop_items(d)
   def item=all[index]
   def active=body.get("interaction",{})
   if is_dict(active) && active.len>0 && int(active.get("index",-1))==index {
      _release_body(body)
      return true
   }
   if body.get("on_zip",false) || body.get("on_rope",false) || body.get("on_ladder",false) { return false }
   def int hand=_choose_hand(body,item)
   if to_str(item["kind"])=="lever" {
      def f64 angle=low(float(item["max"]),high(float(item["min"]),float(item["angle"])+float(item["step"])))
      item["angle"]=angle
      def p=prop_target(d,index)
      if p.len!=3 { return false }
      if !motion.lever(body,hand,item["pivot"],item["axis"],item["arm"],item["pole"],angle,0.0) { return false }
   } else {
      def p=prop_target(d,index)
      if p.len!=3 { return false }
      if !motion.grip(body,hand,p,item["pole"],float(item.get("seconds",0.0))) { return false }
   }
   body["interaction"]={"index":index,"hand":hand,"kind":to_str(item["kind"])}
   true
}

fn prop_update(dict d,dict body,list eye,list forward,f64 dt) bool {
   "Keep the active grip/lever target current and drop it if the hand is taken."
   if !is_dict(body) || !body.contains("clock") { return false }
   def active=body.get("interaction",{})
   if !is_dict(active) || active.len==0 { return false }
   def int index=int(active["index"])
   def all=prop_items(d)
   if index<0 || index>=all.len {
      _release_body(body)
      return false
   }
   def item=all[index]
   if body.get("on_zip",false) || body.get("on_rope",false) || body.get("on_ladder",false) {
      _release_body(body)
      return false
   }
   if !body.contains("hand_contact") && !body.contains("hand_contacts") {
      body.remove("interaction")
      return false
   }
   def int hand=int(active["hand"])
   def p=prop_target(d,index)
   if p.len!=3 { return false }
   if to_str(item["kind"])=="lever" {
      return motion.lever(body,hand,item["pivot"],item["axis"],item["arm"],item["pole"],float(item["angle"]),0.0)
   }
   motion.grip(body,hand,p,item["pole"],float(item.get("seconds",0.0)))
}
