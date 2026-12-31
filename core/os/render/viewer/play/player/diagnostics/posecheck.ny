;; Keywords: pose audit animation check contact sheet stick figure cad grid matrix
;; One-go pose audit for the player. Reads an NY_POSE_DUMP file (one
;; JSON line per skinned frame) and optional drive marks ("ms NAME" lines
;; from `mark:NAME` drive tokens), splits the frames into moves, checks every
;; frame for bad alignment and draws one compact CAD-style matrix: a row per
;; move, a few frames per row, each frame as front, side and top orthographic
;; views on a 10 cm grid in the body's own frame. Stick figures by default;
;; `mesh` skins the real player from NY_POSE_DUMP_FULL matrices.
;;
;; Checks (per frame, body frame: x left, y up, z forward):
;;   TORSO  elbow, forearm or wrist inside the torso profile (> 1 cm)
;;   BACK   a wrist more than 30 cm behind the chest (a walk swing reaches ~25)
;;   STRETCH a limb bone (forearm, hand, shin, foot, toe) 15 mm off its median
;;   SINK   a sole more than 5 cm under the ground (toe-off pitches ~3); the
;;          ground is the body height minus its median grounded gap
;;   FLOAT  grounded with both soles more than 8 cm over the ground
;;   KNEE   a bent knee pointing backwards
;;   CROSS  the left foot crossed past the right
;;   GRIP   a wrist more than 15 mm off its grip target (needs NY_HAND_DEBUG=1)
;;   WEAPON the barrel (grip to 40 cm ahead) inside the torso or the head
;;   WRIST  the hand bent more than 50 degrees off the forearm line
;;   TURN   a hand turned more than 25 degrees off its hold orientation (NY_HAND_DEBUG=1)
;;   POP    a bone direction swinging more than 50 degrees in one frame
module core.os.render.viewer.play.player.diagnostics.posecheck(load,marks,moves,audit,draw,report)
use core
use core.str as cstr
use core.math (sqrt,floor)
use core.os (file_read,file_write)
use core.math.parse.data.json as json
use core.os.render.viewer.base.diagnostics.sheet as sheet
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.geometry as geometry
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i32buf_new,i32buf_store)
use core.os.render.viewer.play.player.rig.geometry as geo
use core.os.render.viewer.play.player.rig.player as player

;; Degrees a hand may turn off its hold orientation before TURN.
def f64 TURN_LIMIT=25.0

;; Body joint names, in skin order (riggeometry.joint_names).
fn _body_names() list { geo.joint_names() }

fn _read(str file) str { match file_read(file) { ok(text) -> { return text } err(e) -> { _=e return "" } } }

fn load(str file) dict {
   "Frames of a pose dump: {names, frames:[{m,t,held,ground,prone,crouch,swimming,j:[[x,y,z] m],mat}]}"
   def text=_read(file)
   mut list names=[]
   mut list frames=[]
   for raw in cstr.split(text,"\n") {
      def str line=to_str(raw)
      if line.len<2 { continue }
      def row=json.json_decode(line)
      if !is_dict(row) { continue }
      if row.contains("names") { names=row["names"] continue }
      if !row.contains("j") { continue }
      mut list pts=[]
      for p in row["j"] { pts=pts.append([float(p[0])*0.001,float(p[1])*0.001,float(p[2])*0.001]) }
      mut dict f={"m":int(row.get("m",0)),"t":int(row.get("t",0)),"held":int(row.get("held",-1)),"ground":int(row.get("ground",0)),
         "prone":int(row.get("prone",0)),"crouch":int(row.get("crouch",0)),"swimming":int(row.get("swimming",0)),"y":float(row.get("y",0))*0.001,"j":pts}
      if row.contains("mat") { f["mat"]=row["mat"] }
      if row.contains("hd") {
         def h=row["hd"]
         mut list hd=[]
         for q in range(4) { hd=hd.append([float(h[q*3])*0.001,float(h[q*3+1])*0.001,float(h[q*3+2])*0.001]) }
         f["hd"]=hd
      }
      if row.contains("hr") && row["hr"].len==2 {
         f["hr"]=[float(row["hr"][0]),float(row["hr"][1])]
      }
      if row.contains("fl") && row["fl"].len==4 { mut list fl=[] for v in row["fl"] { fl=fl.append(float(v)*0.001) } f["fl"]=fl }
      if row.contains("gp") {
         def g=row["gp"]
         f["gp"]=[[float(g[0])*0.001,float(g[1])*0.001,float(g[2])*0.001],[float(g[3])*0.001,float(g[4])*0.001,float(g[5])*0.001]]
      }
      frames=frames.append(f)
   }
   {"names":names,"frames":frames}
}

fn marks(str file) list {
   "Drive marks as [ms, name], oldest first."
   mut list out=[]
   if file.len==0 { return out }
   for raw in cstr.split(_read(file),"\n") {
      def parts=cstr.split(cstr.strip(to_str(raw))," ")
      if parts.len<2 { continue }
      out=out.append([cstr.atoi(to_str(parts[0])),to_str(parts[1])])
   }
   out
}

fn moves(dict dump,list mk) list {
   "Split frames into [name, first, last] moves by mark time; one move when there are no marks."
   def frames=dump["frames"]
   mut list out=[]
   if frames.len==0 { return out }
   if mk.len==0 { return [["all",0,frames.len-1]] }
   for i in range(mk.len) {
      def int t0=int(mk[i][0])
      mut int t1=2147483647
      if i+1<mk.len { t1=int(mk[i+1][0]) }
      mut int first= -1,last= -1
      for k in range(frames.len) {
         def int m=int(frames[k]["m"])
         if m>=t0 && m<t1 { if first<0 { first=k } last=k }
      }
      if first>=0 && to_str(mk[i][1])!="end" && !cstr.endswith(to_str(mk[i][1]),"/end") { out=out.append([to_str(mk[i][1]),first,last]) }
   }
   out
}

fn _idx(list names,str name) int {
   for i in range(names.len) { if to_str(names[i])==name { return i } }
   -1
}

fn _sub(list a,list b) list { [float(a[0])-float(b[0]),float(a[1])-float(b[1]),float(a[2])-float(b[2])] }

fn _dot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

fn _len(list a) f64 { sqrt(_dot(a,a)) }

fn _add(list a,list b) list { [float(a[0])+float(b[0]),float(a[1])+float(b[1]),float(a[2])+float(b[2])] }

fn _scale(list a,f64 s) list { [float(a[0])*s,float(a[1])*s,float(a[2])*s] }

fn _norm(list a) list {
   def f64 l=_len(a)
   if l<1e-9 { return [0.0,0.0,0.0] }
   _scale(a,1.0/l)
}

fn _cross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

;; Body frame of one frame: origin under the hips, x left, y up, z forward.
fn _frame(list pts,dict ix) list {
   def hips=pts[int(ix["Hips"])]
   def tl=pts[int(ix["Thigh.L"])],tr=pts[int(ix["Thigh.R"])]
   mut list lat=[float(tl[0])-float(tr[0]),0.0,float(tl[2])-float(tr[2])]
   if _len(lat)<0.01 {
      def cl=pts[int(ix["Clavicle.L"])],cr=pts[int(ix["Clavicle.R"])]
      lat=[float(cl[0])-float(cr[0]),0.0,float(cl[2])-float(cr[2])]
   }
   def l=_norm(lat)
   def fwd=_cross(l,[0.0,1.0,0.0])
   [[float(hips[0]),0.0,float(hips[2])],l,fwd]
}

fn _local(list fr,list p) list {
   def d=_sub(p,fr[0])
   [_dot(d,fr[1]),float(p[1]),_dot(d,fr[2])]
}

;; Torso profile depth, as riggait `_torso_depth`, in the dump's own frame.
fn _torso(list hips,list up,list lat,list fwd,list p,f64 limb) f64 {
   def rel=_sub(p,hips)
   def f64 h=_dot(rel,up)
   if h< -0.10 || h>0.62 { return 0.0 }
   mut f64 w=0.135
   mut f64 d=0.082
   if h>0.15 && h<=0.34 { w=0.092 d=0.072 }
   if h>0.34 {
      mut f64 t=(h-0.34)/0.26
      if t>1.0 { t=1.0 }
      w=0.118+0.047*t d=0.100
   }
   def f64 x=_dot(rel,lat)/(w+limb),z=_dot(rel,fwd)/(d+limb)
   def f64 e=x*x+z*z
   if e>=1.0 { return 0.0 }
   (1.0-sqrt(e))*(d+limb)
}

fn _median(list xs) f64 {
   if xs.len==0 { return 0.0 }
   def list s=sorted(xs)
   float(s[s.len/2])
}

fn audit(dict dump,list mv) list {
   "Flags per frame: a list (one per frame) of [code, joint index, amount]."
   def names=dump["names"]
   def frames=dump["frames"]
   mut dict ix={}
   for n in _body_names() { ix[to_str(n)]=_idx(names,to_str(n)) }
   mut list flags=[]
   for k in range(frames.len) { flags=flags.append([]) }
   def parents=geo.joint_parents()
   ;; Median body bone lengths over the whole dump.
   mut list rest=[]
   for j in range(1,22) {
      def int p=int(parents[j])
      mut list ls=[]
      if p>=1 {
         def int step=frames.len>400 ? frames.len/400 : 1
         mut int k=0
         while k<frames.len {
            def pts=frames[k]["j"]
            ls=ls.append(_len(_sub(pts[j],pts[p])))
            k=k+step
         }
      }
      rest=rest.append(_median(ls))
   }
   for m in mv {
      def int first=int(m[1]),last=int(m[2])
      ;; The ground follows the body: the median gap between the body
      ;; height and the lowest sole over grounded frames, so stairs, slopes
      ;; and decks keep their own floor.
      mut list soles=[]
      for k in range(first,last+1) {
         def f=frames[k]
         if int(f["ground"])!=1 { continue }
         def pts=f["j"]
         def f64 low=_sole(pts,ix,0)<_sole(pts,ix,1) ? _sole(pts,ix,0) : _sole(pts,ix,1)
         soles=soles.append(float(f["y"])-low)
      }
      def f64 gap=_median(soles)
      for k in range(first,last+1) {
         def f=frames[k]
         def pts=f["j"]
         mut list out=[]
         ;; Torso clearance of the arms.
         def hips=pts[int(ix["Hips"])],neck=pts[int(ix["Neck"])]
         def up=_norm(_sub(neck,hips))
         ;; Across from the upper arms: both clavicle roots sit on the spine
         ;; (often the same point), which left the axis zero and flagged
         ;; every elbow of a still pose as inside the torso.
         def across=_sub(pts[int(ix["UpperArm.R"])],pts[int(ix["UpperArm.L"])])
         def lat=_norm(_sub(across,_scale(up,_dot(across,up))))
         def fwd=_cross(up,lat)
         for side in [["L",0],["R",1]] {
            def str s=to_str(side[0])
            def int e=int(ix["Forearm."+s]),w=int(ix["Hand."+s])
            def ep=pts[e],wp=pts[w]
            mut f64 deep=_torso(hips,up,lat,fwd,ep,0.045)
            def f64 mid=_torso(hips,up,lat,fwd,[float(ep[0])*0.5+float(wp[0])*0.5,float(ep[1])*0.5+float(wp[1])*0.5,float(ep[2])*0.5+float(wp[2])*0.5],0.042)
            if mid>deep { deep=mid }
            def f64 wd=_torso(hips,up,lat,fwd,wp,0.04)
            if deep>0.01 { out=out.append(["TORSO",e,deep]) }
            if wd>0.01 { out=out.append(["TORSO",w,wd]) }
         }
         ;; Hands behind the back, in the chest's forward axis.
         def chest=pts[int(ix["Chest"])]
         def fr=_frame(pts,ix)
         for s in ["L","R"] {
            def int w=int(ix["Hand."+s])
            def f64 back=_dot(_sub(pts[w],chest),fr[2])
            if back< -0.30 && int(f["prone"])<500 { out=out.append(["BACK",w,0.0-back]) }
         }
         ;; Stretched bones.
         ;; Hands off their grip: the solved wrist against its target.
         if f.contains("hd") {
            def hd=f["hd"]
            def f64 sl=_len(_sub(hd[1],hd[0])),tr=_len(_sub(hd[3],hd[2]))
            if sl>0.015 && _len(hd[0])>0.001 { out=out.append(["GRIP",int(ix["Hand.L"]),sl]) }
            if tr>0.015 && _len(hd[2])>0.001 { out=out.append(["GRIP",int(ix["Hand.R"]),tr]) }
         }
         ;; A hand turned off its hold: the wrist is on the grip but the palm
         ;; no longer wraps it (the wrist range pass flipped the support palm
         ;; out over the handguard looking up).
         if f.contains("hr") {
            def hr=f["hr"]
            if float(hr[0])>TURN_LIMIT { out=out.append(["TURN",int(ix["Hand.L"]),float(hr[0])]) }
            if float(hr[1])>TURN_LIMIT { out=out.append(["TURN",int(ix["Hand.R"]),float(hr[1])]) }
         }
         ;; The weapon through the body: barrel samples from the grip
         ;; forward against the torso profile and a head sphere. The stock
         ;; belongs at the shoulder, so it is not tested.
         if f.contains("gp") {
            def gp=f["gp"]
            def head=pts[int(ix["Head"])]
            def hc=_add(head,_scale(up,0.08))
            mut f64 worst=0.0
            for i in range(9) {
               def f64 t=-0.05+0.45*float(i)/8.0
               def q=_add(gp[0],_scale(gp[1],t))
               def f64 d=_torso(hips,up,lat,fwd,q,0.02)
               if d>worst { worst=d }
               def f64 hd2=0.13-_len(_sub(q,hc))
               if hd2>worst { worst=hd2 }
            }
            if worst>0.01 { out=out.append(["WEAPON",int(ix["Chest"]),worst]) }
         }
         ;; Wrists: the hand's knuckle line against the forearm. Past 50
         ;; degrees a rigid wrist reads as broken.
         for sd in ["L","R"] {
            def int e=int(ix["Forearm."+sd]),w=int(ix["Hand."+sd])
            def int kn=_idx(names,"Middle1."+sd)
            if kn<0 { continue }
            def fa=_norm(_sub(pts[w],pts[e])),ha=_norm(_sub(pts[kn],pts[w]))
            def f64 c=_dot(fa,ha)
            if c<0.6428 { out=out.append(["WRIST",w,1.0-c]) }
         }
         ;; Rigid limb links only: clavicles, neck and head slide on purpose.
         for j in [6,7,10,11,15,16,17,19,20,21] {
            def int p=int(parents[j])
            def f64 dev=_len(_sub(pts[j],pts[p]))-float(rest[j-1])
            if dev>0.015 || dev< -0.015 { out=out.append(["STRETCH",j,dev]) }
         }
         ;; Feet against the move's ground.
         def f64 ground=float(f["y"])-gap
         if soles.len>0 && int(f["ground"])==1 && int(f["swimming"])==0 {
            ;; Each sole's height over its floor. With floor probes under each
            ;; heel and toe ("fl") each part of a sole is measured against the
            ;; tread under it, directly: a median calibration over the move
            ;; took the hovering stance of a stair climb as the zero, so feet
            ;; that touched a tread read as sunk. Without probes, against the
            ;; move's ground.
            mut list over=[]
            for side in [0,1] { over=over.append(f.contains("fl") ? _sole_gap(pts,ix,side,f["fl"]) : _sole(pts,ix,side)-ground) }
            for side in [0,1] {
               if float(over[side])< -0.05 { out=out.append(["SINK",_toe(ix,side),0.0-float(over[side])]) }
            }
            if int(f["prone"])<500 {
               def f64 a=float(over[0]),b=float(over[1])
               def f64 low=a<b ? a : b
               if low>0.08 { out=out.append(["FLOAT",_toe(ix,0),low]) }
            }
         }
         ;; Knees: a bent knee must sit in front of the hip-to-ankle line.
         for s in ["L","R"] {
            def hp=pts[int(ix["Thigh."+s])],kn=pts[int(ix["Shin."+s])],an=pts[int(ix["Foot."+s])]
            def line=_norm(_sub(an,hp))
            def rel=_sub(kn,hp)
            def off=_sub(rel,_scale(line,_dot(rel,line)))
            def f64 bend=_len(off)
            def f64 ahead=_dot(off,fr[2])
            if bend>0.04 && ahead< -0.03 { out=out.append(["KNEE",int(ix["Shin."+s]),0.0-ahead]) }
         }
         ;; Crossed feet, in the body frame.
         def fl=_local(fr,pts[int(ix["Foot.L"])]),frr=_local(fr,pts[int(ix["Foot.R"])])
         if float(fl[0])<float(frr[0])-0.02 && int(f["prone"])<500 { out=out.append(["CROSS",int(ix["Foot.L"]),float(frr[0])-float(fl[0])]) }
         ;; Pops: a bone whose direction swings more than 50 degrees within
         ;; one frame. Directions ignore where the whole body goes.
         if k>first {
            def prev=frames[k-1]
            def int dt=int(f["m"])-int(prev["m"])
            if dt>0 && dt<80 {
               def pp=prev["j"]
               for j in range(2,22) {
                  def int p=int(parents[j])
                  if p<1 { continue }
                  def a=_norm(_sub(pts[j],pts[p])),b=_norm(_sub(pp[j],pp[p]))
                  def f64 c=_dot(a,b)
                  if c<0.6428 && _len(_sub(pts[j],pts[p]))>0.03 { out=out.append(["POP",j,1.0-c]) }
               }
            }
         }
         flags[k]=out
      }
   }
   flags
}

fn _sole(list pts,dict ix,int side) f64 {
   "Lowest point of a shoe: heel and ball a sole's depth under the ankle and toe along the foot's own down axis, or the ankle and toe joints themselves."
   def parts=_sole_parts(pts,ix,side)
   float(parts[0])<float(parts[1]) ? float(parts[0]) : float(parts[1])
}

;; [heel, ball]: the lowest point of the shoe under the ankle and under the toe.
fn _sole_parts(list pts,dict ix,int side) list {
   mut str s="L"
   if side==1 { s="R" }
   def knee=pts[int(ix["Shin."+s])],ankle=pts[int(ix["Foot."+s])],toe=pts[int(ix["Toe."+s])]
   ;; Down out of the sole: across the shin and the foot, then back
   ;; through the foot. Upright it is straight down; a foot lying on its
   ;; instep (kneeling, prone) points it sideways or up, where the old
   ;; straight-down offsets read 5 cm into the floor.
   def along=_norm(_sub(toe,ankle))
   def hinge=_cross(_sub(ankle,knee),along)
   mut list down=[0.0,-1.0,0.0]
   if _len(hinge)>0.0001 { down=_norm(_cross(along,_norm(hinge))) }
   mut f64 heel=float(ankle[1])+float(down[1])*0.104
   mut f64 ball=float(toe[1])+float(down[1])*0.056
   if float(ankle[1])-0.05<heel { heel=float(ankle[1])-0.05 }
   if float(toe[1])-0.035<ball { ball=float(toe[1])-0.035 }
   [heel,ball]
}

;; Lowest height of a sole over the floor under it: the heel over the floor
;; under the ankle, the ball over the floor under the toe ("fl": left
;; ankle, left toe, right ankle, right toe).
fn _sole_gap(list pts,dict ix,int side,list fl) f64 {
   def parts=_sole_parts(pts,ix,side)
   def f64 a=float(parts[0])-float(fl[side*2]),b=float(parts[1])-float(fl[side*2+1])
   a<b ? a : b
}

fn _toe(dict ix,int side) int {
   if side==1 { return int(ix["Toe.R"]) }
   int(ix["Toe.L"])
}

;; Which frames to show for a move: evenly spaced, with the worst frame of
;; each flag code swapped in for the nearest plain sample.
fn _pick(list flags,int first,int last,int count) list {
   mut list out=[]
   def int n=last-first+1
   for i in range(count) {
      mut int k=first
      if count>1 { k=first+(n-1)*i/(count-1) }
      out=out.append(k)
   }
   mut dict worst={}
   mut dict size={}
   for k in range(first,last+1) {
      for fl in flags[k] {
         def str c=to_str(fl[0])
         if !size.contains(c) || float(fl[2])>float(size[c]) { size[c]=float(fl[2]) worst[c]=k }
      }
   }
   for c in worst.keys() {
      def int k=int(worst[c])
      mut bool shown=false
      for v in out { if int(v)==k { shown=true } }
      if shown { continue }
      ;; Replace the nearest unflagged sample.
      mut int best= -1
      mut int gap=2147483647
      for i in range(out.len) {
         def int v=int(out[i])
         if flags[v].len>0 { continue }
         def int g=v>k ? v-k : k-v
         if g<gap { gap=g best=i }
      }
      if best>=0 { out[best]=k }
   }
   def list ordered=sorted(out)
   ordered
}

fn _colour(str name) list {
   if cstr.endswith(name,".L") { return [0.35,0.75,1.0] }
   if cstr.endswith(name,".R") { return [1.0,0.62,0.25] }
   [0.92,0.92,0.95]
}

;; Bones as [child, parent] index pairs, fingers included.
fn _bones(list names) list {
   mut list out=[]
   def parents=geo.joint_parents()
   def body=_body_names()
   for j in range(1,body.len) {
      def int p=int(parents[j])
      if p<1 { continue }
      def int a=_idx(names,to_str(body[j])),b=_idx(names,to_str(body[p]))
      if a>=0 && b>=0 { out=out.append([a,b]) }
   }
   for s in ["L","R"] {
      def int hand=_idx(names,"Hand."+s)
      for digit in ["Thumb","Index","Middle","Ring","Pinky"] {
         mut int prev=hand
         for n in ["1","2","3"] {
            def int at=_idx(names,digit+n+"."+s)
            if at>=0 && prev>=0 { out=out.append([at,prev]) }
            if at>=0 { prev=at }
         }
      }
   }
   out
}

;; Grid quads on one plane behind the body, drawn as real triangles so the
;; mesh and the stick figure both sit in front of them.
fn _grid(dict s,int view,list centre,f64 reach) {
   def int lines=int(reach*2.0/0.1)+3
   def int faces=lines*2*2
   def ptr p=f64buf_new(faces*9+9)
   def ptr ix=i32buf_new(faces*3+3)
   def ptr paint=i32buf_new(faces+1)
   mut int f=0
   def f64 cx=float(centre[0]),cy=float(centre[1]),cz=float(centre[2])
   for axis in [0,1] {
      for i in range(lines) {
         def f64 o=floor((0.0-reach)/0.1)*0.1+float(i)*0.1
         mut f64 a0=0.0
         mut bool major=false
         ;; Lines through whole 50 cm marks are major.
         def int tenth=int(floor(o*10.0+0.5))
         if tenth%5==0 { major=true }
         def f64 hw=major ? 0.0035 : 0.0015
         mut list q=[]
         if view==0 {
            ;; Front: plane z = -0.7 in the body frame (behind).
            if axis==0 { def f64 y=floor(cy*10.0)*0.1+o q=[[cx-reach*1.6,y-hw,-0.7],[cx+reach*1.6,y-hw,-0.7],[cx+reach*1.6,y+hw,-0.7],[cx-reach*1.6,y+hw,-0.7]] }
            else { def f64 x=o q=[[x-hw,cy-reach*1.2,-0.7],[x+hw,cy-reach*1.2,-0.7],[x+hw,cy+reach*1.2,-0.7],[x-hw,cy+reach*1.2,-0.7]] }
         } elif view==1 {
            ;; Side (seen from the left): plane x = +0.7, behind the body.
            if axis==0 { def f64 y=floor(cy*10.0)*0.1+o q=[[0.7,y-hw,cz-reach*1.6],[0.7,y-hw,cz+reach*1.6],[0.7,y+hw,cz+reach*1.6],[0.7,y+hw,cz-reach*1.6]] }
            else { def f64 z=floor(cz*10.0)*0.1+o q=[[0.7,cy-reach*1.2,z-hw],[0.7,cy-reach*1.2,z+hw],[0.7,cy+reach*1.2,z+hw],[0.7,cy+reach*1.2,z-hw]] }
         } else {
            ;; Top: plane y = -0.05 under the feet.
            if axis==0 { def f64 z=floor(cz*10.0)*0.1+o q=[[cx-reach*1.6,-0.05,z-hw],[cx+reach*1.6,-0.05,z-hw],[cx+reach*1.6,-0.05,z+hw],[cx-reach*1.6,-0.05,z+hw]] }
            else { def f64 x=o q=[[x-hw,-0.05,cz-reach*1.6],[x+hw,-0.05,cz-reach*1.6],[x+hw,-0.05,cz+reach*1.6],[x-hw,-0.05,cz+reach*1.6]] }
         }
         for t in [[0,1,2],[0,2,3]] {
            for c in range(3) {
               def v=q[int(t[c])]
               f64buf_store(p,(f*3+c)*3,float(v[0])) f64buf_store(p,(f*3+c)*3+1,float(v[1])) f64buf_store(p,(f*3+c)*3+2,float(v[2]))
               i32buf_store(ix,f*3+c,f*3+c)
            }
            mut int tone=0
            if major { tone=1 }
            i32buf_store(paint,f,tone)
            f+=1
         }
      }
   }
   sheet.mesh(s,p,ix,f,[[0.17,0.19,0.23],[0.27,0.30,0.36]],paint)
   free(p) free(ix) free(paint)
}

fn draw(dict dump,list mv,list flags,str out,int count=6,bool skin=false,int tile=150) bool {
   "Draw the matrix: one row per move, `count` frames per row, three views each. `skin` draws the player's mesh."
   def names=dump["names"]
   def frames=dump["frames"]
   if mv.len==0 || frames.len==0 { return false }
   mut dict ix={}
   for n in _body_names() { ix[to_str(n)]=_idx(names,to_str(n)) }
   def bones=_bones(names)
   ;; The real mesh, when asked for and the dump has matrices.
   mut bool mesh=false
   mut dict data={}
   mut dict soup={}
   mut list skin_ids=[]
   if skin && frames[0].contains("mat") {
      data=player.load()
      if is_dict(data) && data.contains("gltf") {
         soup=geometry.soup(data)
         skin_ids=geometry.skin_joints(data)
         mesh=true
      }
   }
   def int columns=count*4
   def s=sheet.create(columns,mv.len,tile,tile,[0.075,0.08,0.10])
   def f64 reach=1.05
   for row in range(mv.len) {
      def m=mv[row]
      def picks=_pick(flags,int(m[1]),int(m[2]),count)
      for c in range(picks.len) {
         def int k=int(picks[c])
         def f=frames[k]
         def pts=f["j"]
         def fr=_frame(pts,ix)
         mut list loc=[]
         for p in pts { loc=loc.append(_local(fr,p)) }
         ;; Fit: centre on the body's extent per view at a fixed scale.
         mut f64 x0=1.0e9,x1= -1.0e9,y0=1.0e9,y1= -1.0e9,z0=1.0e9,z1= -1.0e9
         for p in loc {
            def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
            if px<x0 { x0=px } if px>x1 { x1=px }
            if py<y0 { y0=py } if py>y1 { y1=py }
            if pz<z0 { z0=pz } if pz>z1 { z1=pz }
         }
         def centre=[(x0+x1)*0.5,(y0+y1)*0.5,(z0+z1)*0.5]
         mut dict bad={}
         for fl in flags[k] { bad[to_str(int(fl[1]))]=to_str(fl[0]) }
         ;; Skinned mesh points in the body frame, once per frame.
         mut ptr posed=0
         if mesh {
            def mt=f["mat"]
            mut dict mats={}
            for i in range(skin_ids.len) {
               mut list row16=[]
               for q in range(16) { row16=row16.append(float(mt[i*16+q])) }
               mats[int(skin_ids[i])]=row16
            }
            def ptr world=geometry.skin(data,soup,mats)
            def int n=int(soup["count"])
            posed=f64buf_new(n*3+3)
            for i in range(n) {
               def lp=_local(fr,[f64buf_load(world,i*3),f64buf_load(world,i*3+1),f64buf_load(world,i*3+2)])
               f64buf_store(posed,i*3,float(lp[0])) f64buf_store(posed,i*3+1,float(lp[1])) f64buf_store(posed,i*3+2,float(lp[2]))
            }
            free(world)
         }
         ;; The hands close-up centres between the wrists.
         def wl=loc[int(ix["Hand.L"])],wr=loc[int(ix["Hand.R"])]
         def hmid=[(float(wl[0])+float(wr[0]))*0.5,(float(wl[1])+float(wr[1]))*0.5,(float(wl[2])+float(wr[2]))*0.5]
         for v in range(4) {
            def int slot=row*columns+c*4+v
            mut str from="front"
            mut list target=[float(centre[0]),float(centre[1]),0.0]
            if v==1 { from="left" target=[0.0,float(centre[1]),float(centre[2])] }
            if v==2 { from="top" target=[float(centre[0]),0.0,float(centre[2])] }
            mut f64 r=reach
            if v==3 { from="three" target=hmid r=0.30 }
            sheet.view(s,slot,from,target,r)
            if mesh { sheet.mesh(s,posed,soup["index"],int(soup["faces"]),[[0.55,0.57,0.62]]) }
            if v<3 { _grid(s,v,target,reach) }
            for b in bones {
               def int a=int(b[0]),p=int(b[1])
               mut list q=_colour(to_str(names[a]))
               if bad.contains(to_str(a)) { q=[1.0,0.18,0.18] }
               mut int thick=a<22 ? 3 : 1
               if v==3 && a>=22 { thick=2 }
               sheet.line(s,loc[a],loc[p],q,thick)
            }
            if f.contains("gp") {
               def gp=f["gp"]
               def g0=_local(fr,gp[0])
               def gf=_sub(_local(fr,_add(gp[0],gp[1])),_local(fr,[float(gp[0][0]),float(gp[0][1]),float(gp[0][2])]))
               ;; The receiver axis: 30 cm back to 45 cm forward.
               mut list gun=[0.80,0.80,0.55]
               for fl in flags[k] { if to_str(fl[0])=="WEAPON" { gun=[1.0,0.2,0.2] } }
               sheet.line(s,_add(g0,_scale(gf,-0.30)),_add(g0,_scale(gf,0.45)),gun,3)
            }
            if f.contains("hd") {
               def hd=f["hd"]
               if _len(hd[0])>0.001 { sheet.dot(s,_local(fr,hd[0]),[0.3,1.0,0.4],5) }
               if _len(hd[2])>0.001 { sheet.dot(s,_local(fr,hd[2]),[0.3,1.0,0.4],5) }
            }
            for key in bad.keys() {
               def int j=cstr.atoi(key)
               if j>=0 && j<loc.len { sheet.dot(s,loc[j],[1.0,0.2,0.2],9) }
            }
            ;; Labels: move and frame on the front view, flags on the side.
            if v==0 {
               sheet.text(s,4,4,to_str(m[0]))
               sheet.text(s,4,tile-10,"f"+to_str(k-int(m[1])),[0.6,0.65,0.75])
            }
            if v==1 {
               mut int y=14
               mut dict said={}
               for fl in flags[k] {
                  def str code=to_str(fl[0])
                  if said.contains(code) { continue }
                  said[code]=true
                  sheet.text(s,4,y,code,[1.0,0.35,0.3])
                  y+=8
               }
            }
            if v==2 { sheet.text(s,4,4,"top",[0.5,0.55,0.65]) }
            if v==3 { sheet.text(s,4,4,"hands",[0.5,0.55,0.65]) }
         }
         if mesh { free(posed) }
      }
   }
   def bool ok=sheet.save(s,out)
   sheet.destroy(s)
   if mesh { geometry.release(soup) }
   ok
}

fn report(dict dump,list mv,list flags) str {
   "One line per move: frames and the count of frames per flag code."
   mut list lines=[]
   ;; Calibration: the debug wrist against the dumped Hand joint. Near 0
   ;; means grip targets and skinned joints share one space.
   def names=dump["names"]
   def int hl=_idx(names,"Hand.L"),hr=_idx(names,"Hand.R")
   mut list gaps=[]
   for f in dump["frames"] {
      if !f.contains("hd") { continue }
      def hd=f["hd"]
      if _len(hd[1])>0.001 { gaps=gaps.append(_len(_sub(hd[1],f["j"][hl]))) }
      if _len(hd[3])>0.001 { gaps=gaps.append(_len(_sub(hd[3],f["j"][hr]))) }
   }
   if gaps.len>0 { lines=lines.append("calibration: debug wrist vs skinned Hand median "+to_str(int(_median(gaps)*1000.0))+" mm over "+to_str(gaps.len)+" samples") }
   for m in mv {
      def int first=int(m[1]),last=int(m[2])
      mut dict count={}
      mut list order=[]
      for k in range(first,last+1) {
         mut dict seen={}
         for fl in flags[k] {
            def str c=to_str(fl[0])
            if seen.contains(c) { continue }
            seen[c]=true
            if !count.contains(c) { count[c]=0 order=order.append(c) }
            count[c]=int(count[c])+1
         }
      }
      ;; Which joints each code hits most, for the first three.
      mut dict joints={}
      for k in range(first,last+1) {
         for fl in flags[k] {
            def str key=to_str(fl[0])+":"+to_str(int(fl[1]))
            if !joints.contains(key) { joints[key]=0 }
            joints[key]=int(joints[key])+1
         }
      }
      mut str line=to_str(m[0])+" frames "+to_str(last-first+1)
      for c in order {
         line=line+"  "+to_str(c)+" "+to_str(int(count[c]))
         mut list top=[]
         for key in joints.keys() {
            def parts=cstr.split(to_str(key),":")
            if to_str(parts[0])!=to_str(c) { continue }
            top=top.append([int(joints[key]),cstr.atoi(to_str(parts[1]))])
         }
         mut str who=""
         for pass in range(3) {
            mut int best= -1
            for i in range(top.len) { if int(top[i][0])>0 && (best<0 || int(top[i][0])>int(top[best][0])) { best=i } }
            if best<0 { break }
            def int j=int(top[best][1])
            if who.len>0 { who=who+"," }
            who=who+to_str(names[j])+" "+to_str(int(top[best][0]))
            top[best]=[0,j]
         }
         if who.len>0 { line=line+" ("+who+")" }
      }
      lines=lines.append(line)
   }
   cstr.join(lines,"\n")
}
