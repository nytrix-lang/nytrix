;; Version 1 additive clip library. Track = [joint, axis, keys], axes
;; 0..2 local rotation degrees, joint -1 root translation metres. A
;; single key is a pose. Key time is normalized. Edges in priority order
;; are [destination, parameter, threshold, rising, crossfade seconds].
module core.os.render.viewer.play.player.motion_graph(valid,encode,decode,create,sample,advance,apply,reach,touch,grip,release,lever,lever_target,contact,contacts)
use core
use core.math (sin,cos,sqrt)
use core.math.parse.data.json (json_encode,json_decode)
use core.os.render.viewer.graphics.geometry.quaternion (qnorm,qmul,qaxis,bound)
use core.os.render.viewer.play.player.locomotion as limbs

fn _num(any x) bool { (is_float(x) || is_int(x)) && float(x)>= -100000.0 && float(x)<=100000.0 }

fn valid(any doc) bool {
   if !is_dict(doc) || doc.get("version",0)!=1 || !is_list(doc.get("clips",0)) { return false }
   def list clips=doc["clips"]
   if clips.len<1 || clips.len>64 { return false }
   for clip in clips {
      if !is_dict(clip) || !is_str(clip.get("name",0)) || !_num(clip.get("seconds",0)) ||
      float(clip.get("seconds",0))<0.05 || !is_list(clip.get("tracks",0)) || clip["tracks"].len>96 { return false }
      ;; One blend axis per state. Neighbouring child clips share the
      ;; parent phase. Events, IK and transition rules live on the parent.
      if clip.contains("blend") {
         def blend=clip["blend"]
         if !is_list(blend) || blend.len!=2 || !is_str(blend[0]) || !is_list(blend[1]) || blend[1].len<2 || blend[1].len>16 { return false }
         mut f64 previous= -100001.0
         for child in blend[1] {
            if !is_list(child) || child.len!=2 || !_num(child[0]) || float(child[0])<=previous ||
            !is_int(child[1]) || child[1]<0 || child[1]>=clips.len || !is_dict(clips[child[1]]) || clips[child[1]].contains("blend") { return false }
            previous=float(child[0])
         }
      }
      for row in clip["tracks"] {
         if !is_list(row) || row.len!=3 || !is_int(row[0]) || row[0]< -1 || row[0]>51 ||
         !is_int(row[1]) || row[1]<0 || row[1]>2 || !is_list(row[2]) || row[2].len<1 || row[2].len>256 { return false }
         mut f64 last= -1.0
         for key in row[2] {
            if !is_list(key) || key.len!=2 || !_num(key[0]) || !_num(key[1]) ||
            float(key[0])<0.0 || float(key[0])>1.0 || float(key[0])<=last { return false }
            last=float(key[0])
         }
      }
      def edges=clip.get("edges",[]),events=clip.get("events",[]),rig=clip.get("ik",[])
      if !is_list(edges) || !is_list(events) || !is_list(rig) || edges.len>32 || events.len>64 || rig.len>4 { return false }
      for edge in edges {
         if !is_list(edge) || edge.len!=5 || !is_int(edge[0]) || edge[0]<0 || edge[0]>=clips.len ||
         !is_str(edge[1]) || !_num(edge[2]) || !is_bool(edge[3]) || !_num(edge[4]) || float(edge[4])<0.0 { return false }
      }
      for cue in events {
         if !is_list(cue) || cue.len!=2 || !_num(cue[0]) || float(cue[0])<0.0 || float(cue[0])>=1.0 || !is_str(cue[1]) { return false }
      }
      for limb in rig {
         if !is_list(limb) || limb.len!=3 || (limb[0]!=5 && limb[0]!=9 && limb[0]!=14 && limb[0]!=18) ||
         !is_str(limb[1]) || !_num(limb[2]) { return false }
      }
   }
   true
}

fn encode(dict doc) str { valid(doc) ? json_encode(doc) : "" }

fn decode(str text) dict {
   if text.len>1048576 { return {} }
   def doc=json_decode(text)
   valid(doc) ? doc : {}
}

fn create(dict doc) dict {
   if !valid(doc) { return {} }
   {"clips":doc["clips"],"index":0,"axis":0.0,"old_axis":0.0,"delta":[0.0,0.0,0.0],"empty":[],"phase":0.0,"before":-1,"from":0.0,"fade":0.0,"span":0.0,"events":[]}
}

fn sample(list keys,f64 t) f64 {
   mut int lo=0,hi=keys.len-1
   if hi<=0 || t<=float(keys[0][0]) { return float(keys[0][1]) }
   if t>=float(keys[hi][0]) { return float(keys[hi][1]) }
   while hi-lo>1 {
      def int mid=(lo+hi)/2
      if t<float(keys[mid][0]) { hi=mid } else { lo=mid }
   }
   def a=keys[lo],b=keys[hi]
   def f64 u=(t-float(a[0]))/(float(b[0])-float(a[0]))
   float(a[1])+(float(b[1])-float(a[1]))*u*u*(3.0-2.0*u)
}

fn advance(dict player,dict inputs,f64 dt) {
   if player.len==0 { return }
   def delta=player["delta"]
   delta[0]=0.0 delta[1]=0.0 delta[2]=0.0
   def clips=player["clips"]
   if player["events"].len>0 { player["events"]=[] }
   if dt<=0.0 { return }
   if float(player["fade"])<=0.0 {
      for edge in clips[int(player["index"])].get("edges",player["empty"]) {
         def value=inputs.get(edge[1],0.0)
         if !_num(value) || (float(value)>=float(edge[2]))!=edge[3] { continue }
         player["old_axis"]=player["axis"]
         player["before"]=player["index"] player["from"]=player["phase"]
         player["index"]=edge[0] player["phase"]=0.0
         player["fade"]=edge[4] player["span"]=edge[4]
         break
      }
   }
   def clip=clips[int(player["index"])]
   def f64 start=float(player["phase"]),end=start+bound(dt,0.0,0.25)/float(clip["seconds"])
   if clip.contains("blend") {
      def value=inputs.get(clip["blend"][0],0.0)
      player["axis"]=_num(value) ? float(value) : 0.0
   }
   mut int cycle=0
   while float(cycle)<end {
      for cue in clip.get("events",player["empty"]) {
         def f64 at=float(cycle)+float(cue[0])
         if at>=start && at<end { player["events"]=player["events"].append(cue[1]) }
      }
      cycle+=1
   }
   player["phase"]=end-float(int(end))
   player["fade"]=bound(float(player["fade"])-dt,0.0,float(player["span"]))
   def f64 weight=float(player["span"])>0.0 ? 1.0-float(player["fade"])/float(player["span"]) : 1.0
   _layer(clips,clip,float(player["axis"]),start,weight,player,player["empty"],0,end)
}

fn _layer(list clips,dict clip,f64 input,f64 phase,f64 weight,dict pose,list ids,int root,f64 end= -1.0) {
   if !clip.contains("blend") { _pose(clip,phase,weight,pose,ids,root,end) return }
   def points=clip["blend"][1]
   mut int i=1
   while i<points.len-1 && input>float(points[i][0]) { i+=1 }
   def a=points[i-1],b=points[i]
   def f64 t=bound((input-float(a[0]))/(float(b[0])-float(a[0])),0.0,1.0)
   _pose(clips[int(a[1])],phase,weight*(1.0-t),pose,ids,root,end)
   _pose(clips[int(b[1])],phase,weight*t,pose,ids,root,end)
}

fn _pose(dict clip,f64 phase,f64 weight,dict pose,list ids,int root,f64 end) {
   if weight<=0.0 { return }
   for row in clip["tracks"] {
      def int j=int(row[0]),axis=int(row[1])
      if end>=0.0 {
         if j== -1 {
            def keys=row[2],d=pose["delta"]
            def f64 loops=float(int(end))
            def f64 diff=sample(keys,end-loops)-sample(keys,phase)+loops*(sample(keys,1.0)-sample(keys,0.0))
            d[axis]=float(d[axis])+weight*diff
         }
         continue
      }
      if j>=ids.len { continue }
      def f64 delta=weight*sample(row[2],phase)
      if j<0 {
         if !pose.contains(root) || !pose[root].contains("T") { continue }
         def t=pose[root]["T"]
         t[axis]=float(t[axis])+delta
      } elif pose.contains(ids[j]) && pose[ids[j]].contains("R") {
         def rec=pose[ids[j]]
         if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
         rec["R"]=qnorm(qmul(qaxis(axis,delta),rec["R"]))
      }
   }
}

fn apply(dict player,dict pose,list ids,int root) {
   if player.len==0 { return }
   def clips=player["clips"]
   def f64 old=float(player["fade"])>0.0 ? float(player["fade"])/float(player["span"]) : 0.0
   if old>0.0 { _layer(clips,clips[int(player["before"])],float(player["old_axis"]),float(player["from"]),old,pose,ids,root) }
   _layer(clips,clips[int(player["index"])],float(player["axis"]),float(player["phase"]),1.0-old,pose,ids,root)
}

fn reach(dict player,dict targets,dict pose,list nodes,list ids,int root) {
   if player.len==0 || targets.len==0 { return }
   for rig in player["clips"][int(player["index"])].get("ik",player["empty"]) {
      def goal=targets.get(rig[1],[])
      if goal.len!=2 || goal[0].len!=3 || goal[1].len!=3 { continue }
      def int j=int(rig[0])
      def path=j<14 ? [1,2,3,j-1,j,j+1,j+2] : [1,j,j+1,j+2]
      def chain=limbs.bone_chain(pose,nodes,ids,root,path)
      _=limbs.bone_limb(pose,nodes,ids,chain,j,goal[0],goal[1],bound(float(rig[2]),0.0,1.0))
   }
}

;; A short authoritative contact can also be requested without a clip library.
;; The caller owns the target vector and may move it with a lever or handle.
fn touch(dict body,int joint,list target,list pole,f64 seconds=0.36) bool {
   if (joint!=5 && joint!=9) || target.len!=3 || pole.len!=3 || !(seconds>=0.1 && seconds<=10.0) { return false }
   body["hand_contact"]=[joint,target,pole,body["clock"],seconds]
   true
}

;; A held contact for arbitrary prop grips. `seconds <= 0` keeps the hand on
;; the target until `release`, so a moving grip or lever can update the target
;; every frame; a positive span fades out after that many seconds.
fn grip(dict body,int joint,list target,list pole,f64 seconds=0.36) bool {
   if (joint!=5 && joint!=9) || target.len!=3 || pole.len!=3 || !(seconds==0.0 || (seconds>=0.1 && seconds<=60.0)) { return false }
   def list all=body.get("hand_contacts",[])
   mut list out=[]
   mut bool kept=false
   for task in all {
      if int(task[0])==joint {
         out=out.append([joint,target,pole,task[3],seconds])
         kept=true
      } else { out=out.append(task) }
   }
   if !kept { out=out.append([joint,target,pole,body["clock"],seconds]) }
   body["hand_contacts"]=out
   ;; Keep the single-contact field for existing callers and gait checks.
   def list prior=body.get("hand_contact",[joint,target,pole,body["clock"],seconds])
   body["hand_contact"]=[joint,target,pole,prior[3],seconds]
   true
}

fn release(dict body,int joint=0) bool {
   "Release one hand contact (5 or 9), or every contact when `joint` is 0."
   if !body.contains("hand_contacts") && !body.contains("hand_contact") { return false }
   if joint==0 {
      body.remove("hand_contacts")
      body.remove("hand_contact")
      return true
   }
   mut bool removed=false
   mut list out=[]
   for task in body.get("hand_contacts",body.contains("hand_contact") ? [body["hand_contact"]] : []) {
      if int(task[0])==joint { removed=true } else { out=out.append(task) }
   }
   if out.len==0 {
      body.remove("hand_contacts")
      body.remove("hand_contact")
   } else {
      body["hand_contacts"]=out
      body["hand_contact"]=out[0]
   }
   removed
}

;; Rotate `arm` about unit `axis` by `angle` radians (Rodrigues).
fn _spin(list axis,list arm,f64 angle) list {
   def f64 ax=float(axis[0]),ay=float(axis[1]),az=float(axis[2])
   def f64 l=sqrt(ax*ax+ay*ay+az*az)
   if l<0.000001 { return arm }
   ax/=l ay/=l az/=l
   def f64 x=float(arm[0]),y=float(arm[1]),z=float(arm[2])
   def f64 d=ax*x+ay*y+az*z
   def f64 cx=ay*z-az*y,cy=az*x-ax*z,cz=ax*y-ay*x
   def f64 s=sin(angle),c=cos(angle)
   [x*c+cx*s+ax*d*(1.0-c),y*c+cy*s+ay*d*(1.0-c),z*c+cz*s+az*d*(1.0-c)]
}

fn lever_target(list pivot,list axis,list arm,f64 angle) list {
   "World point of a lever handle rotated `angle` radians about `axis` from `arm`."
   if pivot.len!=3 || axis.len!=3 || arm.len!=3 { return [] }
   def r=_spin(axis,arm,angle)
   [float(pivot[0])+float(r[0]),float(pivot[1])+float(r[1]),float(pivot[2])+float(r[2])]
}

;; Keep one hand on a lever handle, optionally moving it to `angle` radians.
;; The caller owns the pivot, axis and arm vector and can update any of them.
fn lever(dict body,int joint,list pivot,list axis,list arm,list pole,f64 angle,f64 seconds=0.0) bool {
   if (joint!=5 && joint!=9) || pivot.len!=3 || axis.len!=3 || arm.len!=3 || pole.len!=3 || !(angle> -100.0 && angle<100.0) { return false }
   def point=lever_target(pivot,axis,arm,angle)
   if point.len!=3 { return false }
   body["lever"]={"joint":joint,"pivot":pivot,"axis":axis,"arm":arm,"pole":pole,"angle":angle}
   grip(body,joint,point,pole,seconds)
}

;; All hand contacts, including the legacy single field. Expired or traversal
;; contacts are pruned before the pose is resolved.
fn contacts(dict body) list {
   def list out=[]
   if body.contains("hand_contacts") {
      for task in body["hand_contacts"] { out=out.append(task) }
   } elif body.contains("hand_contact") { out=out.append(body["hand_contact"]) }
   out
}

fn contact(dict body,dict pose,list nodes,list ids,int root) {
   def list all=contacts(body)
   if all.len==0 {
      body.remove("hand_contact")
      return
   }
   def bool blocked=body.get("on_zip",false) || body.get("on_rope",false) || body.get("on_ladder",false)
   mut list live=[]
   mut list legacy=[]
   for task in all {
      if task.len!=5 { continue }
      def int j=int(task[0])
      def f64 age=float(body["clock"])-float(task[3]),span=float(task[4])
      if age<0.0 || blocked || (span>0.0 && age>=span) { continue }
      mut f64 t=0.0
      if span<=0.0 { t=bound(age/0.12,0.0,1.0) }
      else { t=bound((age<span*0.5 ? age : span-age)/0.12,0.0,1.0) }
      live=live.append(task)
      if ids.len<=j+2 { continue }
      def links=limbs.bone_chain(pose,nodes,ids,root,[1,2,3,j-1,j,j+1,j+2])
      _=limbs.bone_limb(pose,nodes,ids,links,j,task[1],task[2],t*t*(3.0-2.0*t))
      if task.len==5 && span>0.0 { legacy=legacy.append(task) }
   }
   if live.len==0 {
      body.remove("hand_contacts")
      body.remove("hand_contact")
      body.remove("lever")
   } else {
      body["hand_contacts"]=live
      body["hand_contact"]=live[0]
   }
}
