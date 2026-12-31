;; Keywords: hand grip grasp fingers ik contact weapon tool procedural
;; Automatic hand placement. A hand is read from any glTF rig whose wrist node
;; has finger chains; a tool is any collision tree. Fingers close until they
;; touch, so no pose has to be authored per tool. Tool space is metres with
;; x right, y up and the working end towards -z.
module core.math.physics.grasp(hand,resting,release,hold,keyed,spec_hold,silhouette_spec,anchors,prop_hold,lever_point,lever_hold,relaxed,matrices,turn,clips,JOINTS)
use core
use core.math (sqrt,sin,cos,acos,abs)
use core.tbuf (f64buf_new,f64buf_load,f64buf_store)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.trace as cast

def int JOINTS=15
def f64 RAD=0.017453292519943295

fn _hand_add(list a,list b,f64 k=1.0) list { [float(a[0])+float(b[0])*k,float(a[1])+float(b[1])*k,float(a[2])+float(b[2])*k] }

fn _hand_dot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2]) }

fn _hand_cross(list a,list b) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),p=float(b[0]),q=float(b[1]),r=float(b[2])
   [y*r-z*q,z*p-x*r,x*q-y*p]
}

fn _hand_unit(list a) list { def f64 n=1.0/sqrt(_hand_dot(a,a)+1.0e-24) return [float(a[0])*n,float(a[1])*n,float(a[2])*n] }

fn _hand_mul(list a,list b) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),w=float(a[3]),p=float(b[0]),q=float(b[1]),r=float(b[2]),s=float(b[3])
   [w*p+x*s+y*r-z*q,w*q-x*r+y*s+z*p,w*r+x*q-y*p+z*s,w*s-x*p-y*q-z*r]
}

fn _hand_spin(list axis,f64 degrees) list {
   def f64 h=degrees*RAD*0.5
   def f64 s=sin(h)
   [float(axis[0])*s,float(axis[1])*s,float(axis[2])*s,cos(h)]
}

fn _hand_turn(list q,list p) list {
   def f64 a=float(q[0]),b=float(q[1]),c=float(q[2]),d=float(q[3]),x=float(p[0]),y=float(p[1]),z=float(p[2])
   def f64 tx=2.0*(b*z-c*y),ty=2.0*(c*x-a*z),tz=2.0*(a*y-b*x)
   [x+d*tx+b*tz-c*ty,y+d*ty+c*tx-a*tz,z+d*tz+a*ty-b*tx]
}

fn turn(list q,list p) list { _hand_turn(q,p) }

fn _hand_back(list q) list { [-float(q[0]),-float(q[1]),-float(q[2]),float(q[3])] }

;; A finger joint's turn in an open resting grip. A model whose bind pose has
;; straight fingers keeps that turn in extras.grip.
fn resting(dict node) list {
   def grip=node.get("extras",{}).get("grip",[])
   grip.len==4 ? grip : node.get("rotation",[0.0,0.0,0.0,1.0])
}

;; Read a hand. `node` is the wrist. Finger chains are its child branches with
;; three joints. The thumb is the branch that leaves the shared finger plane.
fn hand(list nodes,int node,f64 radius=0.0085,f64 thickness=0.021) dict {
   mut list digits=[]
   for child in nodes[node].get("children",[]) {
      mut list chain=[]
      mut int at=int(child)
      mut list p=[0.0,0.0,0.0],q=[0.0,0.0,0.0,1.0]
      while at>=0 && chain.len<3 {
         def n=nodes[at]
         def list t=n.get("translation",[0.0,0.0,0.0]),r=resting(n)
         p=_hand_add(p,_hand_turn(q,t))
         q=_hand_mul(q,r)
         chain=chain.append([at,t,r,p,q])
         def kids=n.get("children",[])
         at=kids.len>0 ? int(kids[0]) : -1
      }
      if chain.len==3 { digits=digits.append(chain) }
   }
   if digits.len<3 { return {} }
   ;; The thumb's first bone points furthest from the average finger.
   mut list mean=[0.0,0.0,0.0]
   for d in digits { mean=_hand_add(mean,_hand_unit(_hand_add(d[2][3],d[0][3],-1.0))) }
   mut int thumb=0
   mut f64 apart=2.0
   for i in range(digits.len) {
      def d=digits[i]
      ;; Weigh direction by how near the wrist the knuckle sits.
      def f64 c=_hand_dot(_hand_unit(_hand_add(d[2][3],d[0][3],-1.0)),_hand_unit(mean))*sqrt(_hand_dot(d[0][3],d[0][3]))
      if c<apart { apart=c thumb=i }
   }
   mut list order=[digits[thumb]]
   mut list rest=[]
   for i in range(digits.len) { if i!=thumb { rest=rest.append(digits[i]) } }
   ;; Fingers in order from the thumb side.
   while rest.len>0 {
      mut int best=0
      mut f64 near=1.0e9
      for i in range(rest.len) {
         def v=_hand_add(rest[i][0][3],digits[thumb][1][3],-1.0)
         if _hand_dot(v,v)<near { near=_hand_dot(v,v) best=i }
      }
      order=order.append(rest[best])
      mut list left=[]
      for i in range(rest.len) { if i!=best { left=left.append(rest[i]) } }
      rest=left
   }
   def list first=order[1],last=order[order.len-1]
   mut list reach=[0.0,0.0,0.0]
   for i in range(1,order.len) { reach=_hand_add(reach,_hand_unit(_hand_add(order[i][1][3],order[i][0][3],-1.0))) }
   def list along=_hand_unit(reach)
   def list span=_hand_add(first[0][3],last[0][3],-1.0)
   def list edge=_hand_unit(_hand_add(span,along,-_hand_dot(span,along)))
   mut list palm=_hand_unit(_hand_cross(edge,along))
   def list side=_hand_add(order[0][2][3],first[0][3],-1.0)
   if _hand_dot(palm,side)<0.0 { palm=[-float(palm[0]),-float(palm[1]),-float(palm[2])] }
   ;; Precompute each joint: parent offset, rest rotation, flex and spread axes.
   def ptr rig=f64buf_new(order.len*3*16)
   mut list ids=[]
   for i in range(order.len) {
      for k in range(3) {
         def j=order[i][k]
         ids=ids.append(int(j[0]))
         def list bone=k<2 ? _hand_add(order[i][k+1][3],j[3],-1.0) : _hand_add(j[3],order[i][k-1][3],-1.0)
         def f64 length=sqrt(_hand_dot(bone,bone))*(k<2 ? 1.0 : 0.82)
         ;; The thumb flexes across the palm, towards the finger bases.
         def list towards=i==0 ? _hand_unit(_hand_add(_hand_add(palm,edge,-0.55),along,0.25)) : palm
         def list hinge=_hand_unit(_hand_cross(bone,towards)),lift=_hand_unit(_hand_cross(hinge,bone))
         def f64 deep=radius*(i==0 ? 1.18 : (i==4 ? 0.90 : 1.0))
         def list rows=[j[1],j[2],_hand_turn(_hand_back(j[4]),hinge),_hand_turn(_hand_back(j[4]),lift),_hand_turn(_hand_back(j[4]),_hand_unit(bone))]
         def int o=(i*3+k)*16
         for a in range(3) { write_f(rig,o+a,float(rows[0][a])) write_f(rig,o+7+a,float(rows[2][a])) write_f(rig,o+10+a,float(rows[3][a])) }
         for a in range(4) { write_f(rig,o+3+a,float(rows[1][a])) }
         write_f(rig,o+13,length) write_f(rig,o+14,deep)
      }
   }
   mut int mid=1
   if order.len>=4 { mid=2 }
   def list middle=order[mid][0][3]
   mut list knuckles=[0.0,0.0,0.0]
   for i in range(1,order.len) { knuckles=_hand_add(knuckles,order[i][0][3],1.0/float(order.len-1)) }
   def list centre=_hand_add(_hand_add([0.0,0.0,0.0],knuckles,0.82),palm,thickness)
   {"wrist":node,"ids":ids,"digits":order.len,"rig":rig,"edge":edge,"along":along,"palm":palm,"centre":centre,
      "knuckles":[first[0][3],last[0][3]],"middle":middle,"thickness":thickness,"query":cast.query()}
}

fn release(dict h) { if h.contains("rig") { def ptr p=h["rig"] free(p) def ptr q=h["query"] free(q) } }

;; Local joint rotation for flex and spread in degrees.
fn _hand_joint(ptr rig,int o,f64 flex,f64 spread) list {
   def list rest=[read_f(rig,o+3),read_f(rig,o+4),read_f(rig,o+5),read_f(rig,o+6)]
   def list bent=_hand_mul(rest,_hand_spin([read_f(rig,o+7),read_f(rig,o+8),read_f(rig,o+9)],flex))
   spread==0.0 ? bent : _hand_mul(_hand_mul(rest,_hand_spin([read_f(rig,o+10),read_f(rig,o+11),read_f(rig,o+12)],spread)),_hand_spin([read_f(rig,o+7),read_f(rig,o+8),read_f(rig,o+9)],flex))
}

;; Bone starts, tip and the final pad of one digit for a wrist frame [p,q].
fn _hand_digit(dict h,int i,list wrist,list bend) list {
   def ptr rig=h["rig"]
   mut list p=wrist[0],q=wrist[1],out=[]
   for k in range(3) {
      def int o=(i*3+k)*16
      p=_hand_add(p,_hand_turn(q,[read_f(rig,o),read_f(rig,o+1),read_f(rig,o+2)]))
      q=_hand_mul(q,_hand_joint(rig,o,k==0 ? float(bend[0]) : (k==1 ? float(bend[1]) : 0.62*float(bend[1])),k==0 ? float(bend[2]) : 0.0))
      ;; Flex axis x bone length gives the bone without storing its direction.
      def list hinge=[read_f(rig,o+7),read_f(rig,o+8),read_f(rig,o+9)],lift=[read_f(rig,o+10),read_f(rig,o+11),read_f(rig,o+12)]
      def list bone=_hand_turn(q,_hand_cross(lift,hinge))
      out=out.append([p,bone,read_f(rig,o+13),read_f(rig,o+14),_hand_turn(q,lift)])
   }
   out
}

fn _hand_touch(ptr q,ptr tree,list others,list p,f64 r) bool {
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
   if tree { if cast.sphere(q,tree,x,y,z,0.0,0.000001,0.0,r) && cast.start_solid(q) { return true } }
   for o in others {
      def f64 a=x-float(o[0]),b=y-float(o[1]),c=z-float(o[2]),d=r+float(o[3])
      if a*a+b*b+c*c<d*d { return true }
   }
   false
}

fn _hand_bone_hits(ptr q,ptr tree,list others,list bone) bool {
   def f64 length=float(bone[2]),r=float(bone[3])
   _hand_touch(q,tree,others,_hand_add(bone[0],bone[1],length*0.42),r) || _hand_touch(q,tree,others,_hand_add(bone[0],bone[1],length*0.88),r)
}

;; Close one finger. The knuckle turns until the first bone rests on the
;; surface, then the outer bones curl around it.
fn _hand_close(dict h,int i,list wrist,ptr tree,list others,f64 spread) list {
   def ptr q=h["query"]
   def bool thumb=i==0
   mut f64 base=thumb ? -34.0 : -8.0,mid=thumb ? 6.0 : 14.0,touching=0.0
   mut bool open=true
   mut list bones=_hand_digit(h,i,wrist,[base,mid,spread])
   if _hand_bone_hits(q,tree,others,bones[0]) || _hand_bone_hits(q,tree,others,bones[1]) || _hand_bone_hits(q,tree,others,bones[2]) { open=false }
   if !open {
      ;; The rest pose already passes through the tool. Find the nearest
      ;; knuckle angle either way that clears it, with the outer joints
      ;; eased, instead of leaving the digit inside the mesh.
      def f64 start=base
      for k in range(1,17) {
         for sign in [1.0,-1.0] {
            def f64 b=start+sign*3.0*float(k)
            if b< -64.0 || b>(thumb ? 48.0 : 88.0) || open { continue }
            for m in [mid,mid*0.5,0.0] {
               if open { continue }
               bones=_hand_digit(h,i,wrist,[b,m,spread])
               if !_hand_bone_hits(q,tree,others,bones[0]) && !_hand_bone_hits(q,tree,others,bones[1]) && !_hand_bone_hits(q,tree,others,bones[2]) {
                  open=true base=b mid=m
               }
            }
         }
      }
      if !open { return [start,mid,spread,-1.0] }
      ;; Clearing a knuckle need not straighten the outer two joints.
      ;; Keep that clearance while folding the pads back onto the rail.
      if base<start && thumb { return [base,mid,spread,0.6] }
   }
   def f64 stop=thumb ? 48.0 : 88.0,curl=thumb ? 62.0 : 100.0,step=3.0
   while base+step<=stop {
      bones=_hand_digit(h,i,wrist,[base+step,mid,spread])
      if _hand_bone_hits(q,tree,others,bones[0]) { touching+=1.0 break }
      if _hand_bone_hits(q,tree,others,bones[1]) || _hand_bone_hits(q,tree,others,bones[2]) { break }
      base+=step
   }
   mut bool hit=false
   while mid+step<=curl {
      bones=_hand_digit(h,i,wrist,[base,mid+step,spread])
      def bool two=_hand_bone_hits(q,tree,others,bones[1]),three=_hand_bone_hits(q,tree,others,bones[2])
      if two || three { hit=true touching+=two && three ? 2.0 : 1.4 break }
      mid+=step
   }
   if !hit {
      ;; Nothing in reach: a loose natural curl reads better than a fist.
      mid=thumb ? 18.0 : (mid>46.0 ? 46.0 : mid)
   }
   ;; Wrap: a finger that lies straight along a handle leaves its tip in
   ;; the air past the far edge. Easing the knuckle back by up to 15
   ;; degrees often lets the outer joints curl round that edge; keep the
   ;; deepest clear curl that still ends on the surface.
   if !thumb && hit && mid<60.0 {
      mut f64 best_base=base,best_mid=mid
      for back in [5.0,10.0,15.0] {
         def f64 b=base-back
         mut f64 m=mid
         while m+step<=curl {
            def next=_hand_digit(h,i,wrist,[b,m+step,spread])
            if _hand_bone_hits(q,tree,others,next[0]) || _hand_bone_hits(q,tree,others,next[1]) || _hand_bone_hits(q,tree,others,next[2]) { break }
            m+=step
         }
         if m+step<=curl && m>best_mid+8.0 { best_base=b best_mid=m }
      }
      base=best_base mid=best_mid
   }
   [base,mid,spread,touching]
}

fn _hand_frame(dict h,list edge,list fingers,list at,ptr tree,list others) list {
   ;; Rotation taking the hand's edge, reach and palm axes to the wanted ones.
   def list f=_hand_unit(fingers)
   def list e=_hand_unit(_hand_add(edge,f,-_hand_dot(edge,f)))
   def list he=h["edge"],hf=h["along"],hn=h["palm"]
   def f64 hands=_hand_dot(_hand_cross(he,hf),hn)<0.0 ? -1.0 : 1.0
   def list c=_hand_cross(e,f)
   def list n=[float(c[0])*hands,float(c[1])*hands,float(c[2])*hands]
   mut list m=[]
   for r in range(3) { for k in range(3) { m=m.append(float(e[r])*float(he[k])+float(f[r])*float(hf[k])+float(n[r])*float(hn[k])) } }
   def list q=_hand_quat(m)
   ;; Bring the palm in along its own normal until it rests on the surface.
   def ptr query=h["query"]
   def f64 pad=0.010
   mut f64 travel= -0.075
   while travel<0.05 {
      if _hand_touch(query,tree,others,_hand_add(at,n,travel),pad) { break }
      travel+=0.0015
   }
   if travel>=0.05 { travel=0.0 }
   def list surface=_hand_add(at,n,travel+pad-0.0015)
   [_hand_add(surface,_hand_turn(q,h["centre"]),-1.0),q,n]
}

fn _hand_quat(list m) list {
   def f64 a=float(m[0]),b=float(m[4]),c=float(m[8])
   if a+b+c>0.0 {
      def f64 s=sqrt(a+b+c+1.0)*2.0
      return [(float(m[7])-float(m[5]))/s,(float(m[2])-float(m[6]))/s,(float(m[3])-float(m[1]))/s,0.25*s]
   }
   if a>b && a>c {
      def f64 s=sqrt(1.0+a-b-c)*2.0
      return [0.25*s,(float(m[1])+float(m[3]))/s,(float(m[2])+float(m[6]))/s,(float(m[7])-float(m[5]))/s]
   }
   if b>c {
      def f64 s=sqrt(1.0+b-a-c)*2.0
      return [(float(m[1])+float(m[3]))/s,0.25*s,(float(m[5])+float(m[7]))/s,(float(m[2])-float(m[6]))/s]
   }
   def f64 s=sqrt(1.0+c-a-b)*2.0
   [(float(m[2])+float(m[6]))/s,(float(m[5])+float(m[7]))/s,0.25*s,(float(m[3])-float(m[1]))/s]
}

;; Point the index finger at a trigger and choose the least bend that gets there.
fn _hand_reach(dict h,list wrist,list goal,ptr tree=0,list others=[]) list {
   mut list best=[20.0,20.0,0.0]
   mut f64 error=1.0e9
   mut f64 stride=8.0
   for pass in range(3) {
      def list from=best
      for a in range(-4,5) { for b in range(-4,5) { for c in range(-1,2) {
               def f64 base=(pass==0 ? 24.0 : float(from[0]))+float(a)*stride
               def f64 mid=(pass==0 ? 34.0 : float(from[1]))+float(b)*stride,spread=float(from[2])+float(c)*stride
               if base< -12.0 || base>80.0 || mid<0.0 || mid>100.0 || spread>16.0 || spread< -16.0 { continue }
               def tip=_hand_digit(h,1,wrist,[base,mid,spread])[2]
               def pad=_hand_add(_hand_add(tip[0],tip[1],float(tip[2])*0.62),tip[4],float(tip[3])*0.85)
               def d=_hand_add(pad,goal,-1.0)
               mut f64 cost=_hand_dot(d,d)*1.0e6+abs(spread)*0.05+abs(mid-base)*0.02
               ;; A bone inside the tool costs as much as missing the trigger by
               ;; 10 mm: the pad still lands on it, the knuckles stay out of the
               ;; guard. Checked only for a candidate that could win.
               if tree && cost<error {
                  def ptr q=h["query"]
                  for bone in _hand_digit(h,1,wrist,[base,mid,spread]) { if _hand_bone_hits(q,tree,others,bone) { cost+=100.0 } }
               }
               if cost<error { error=cost best=[base,mid,spread] }
            } } }
      stride=stride/3.0
   }
   best.append(1.0)
}

fn _index_joints(dict h,list bend) list {
   def ptr rig=h["rig"]
   return [_hand_joint(rig,48,float(bend[0]),float(bend[2])),
      _hand_joint(rig,64,float(bend[1]),0.0),_hand_joint(rig,80,0.62*float(bend[1]),0.0)]
}

fn _hand_pack(dict h,list wrist,list bends,f64 score) dict {
   def ptr rig=h["rig"]
   mut list joints=[],spheres=[]
   for i in range(int(h["digits"])) {
      def b=bends[i]
      for k in range(3) { joints=joints.append(_hand_joint(rig,(i*3+k)*16,k==0 ? float(b[0]) : (k==1 ? float(b[1]) : 0.62*float(b[1])),k==0 ? float(b[2]) : 0.0)) }
      for bone in _hand_digit(h,i,wrist,b) {
         for t in [0.15,0.5,0.9] {
            def p=_hand_add(bone[0],bone[1],float(bone[2])*t)
            spheres=spheres.append([p[0],p[1],p[2],float(bone[3])])
         }
      }
   }
   ;; The back of the hand blocks a second hand as well.
   for t in [0.35,0.65,0.95] { for k in range(3) {
         def edge=_hand_add(h["knuckles"][0],_hand_add(h["knuckles"][1],h["knuckles"][0],-1.0),float(k)*0.5)
         def p=_hand_add(wrist[0],_hand_turn(wrist[1],[float(edge[0])*t,float(edge[1])*t,float(edge[2])*t]))
         spheres=spheres.append([p[0],p[1],p[2],0.0155])
      } }
   {"position":wrist[0],"rotation":wrist[1],"joints":joints,"spheres":spheres,"score":score,"bends":bends}
}

;; How many finger bones of a solved hand sit inside the tool. A bone is a
;; round capsule a little fatter than the skin over it; `slack` (metres) is
;; how far that capsule may sink in before it counts.
fn clips(dict h,ptr tree,dict grip,f64 slack=0.0) int {
   def ptr q=h["query"]
   mut int n=0
   for i in range(int(h["digits"])) {
      for bone in _hand_digit(h,i,[grip["position"],grip["rotation"]],grip["bends"][i]) {
         if _hand_bone_hits(q,tree,[],[bone[0],bone[1],bone[2],high(0.001,float(bone[3])-slack)]) { n+=1 }
      }
   }
   n
}

;; Best hold near `at`. `edge` runs from the little finger to the index finger,
;; `fingers` along the open fingers. `goal` optionally places the index pad.
mut bool _thumb_trace=false

;; The muzzle direction while `spec_hold` solves a hand on a pistol-style
;; grip, else empty.
mut list _thumb_ahead=[]
mut f64 _thumb_weight=1.6

;; `wrap` (+1 or -1) asks the thumb to cross to that side of the tool (x),
;; around the back of a handle, instead of lying open along it.
;; `aheads` slides the whole hand along its fingers (metres) to search
;; where the knuckle line meets the handle's front edge; `wrap_gain` scores
;; how far the gripping fingers (middle, ring, little, and the index when
;; it has no trigger) curl round it, so a
;; hand whose fingers merely touch the handle's side loses to one whose
;; fingers close round its front.
fn hold(dict h,ptr tree,list at,list edge,list fingers,list others=[],list goal=[],f64 wrap=0.0,list aheads=[],f64 wrap_gain=0.0,f64 side=0.0,dict fit={}) dict {
   ;; Coarse to fine: turn the hand over twist, roll and swing at its
   ;; keyed spot, then slide the best turn along the handle and the
   ;; fingers. Searching every slide with every turn cost a game load
   ;; minutes of grip solving.
   ;; A thumb asked across the handle needs the web of the hand on the back
   ;; strap: search a wider roll for it.
   ;; That is a turn about the knuckle line (the handle's own axis).
   mut list twists=[0.0]
   if wrap!=0.0 { twists=[0.0,-15.0,15.0,-30.0,30.0] }
   mut list best=[],bends=[]
   mut f64 top= -1.0e9
   ;; The three best turns, as [score, twist, roll, swing], for the slide.
   mut list lead=[]
   def list shifts=aheads.len>0 ? [0.0] : [0.0,-0.009,0.009,-0.018]
   for twist in twists { for roll in [0.0,-14.0,14.0] { for swing in [0.0,-14.0,14.0] { for shift in shifts {
               def r=_hold_try(h,tree,at,edge,fingers,others,goal,wrap,wrap_gain,side,fit,float(twist),float(roll),float(swing),float(shift),0.0)
               if float(r[0])>top { top=float(r[0]) best=r[1] bends=r[2] }
               lead=_keep_best(lead,[float(r[0]),float(twist),float(roll),float(swing)],3)
            } } } }
   if aheads.len>0 {
      for t in lead { for shift in [0.0,0.012,0.024] { for ahead in aheads {
               if float(shift)==0.0 && float(ahead)==0.0 { continue }
               def r=_hold_try(h,tree,at,edge,fingers,others,goal,wrap,wrap_gain,side,fit,float(t[1]),float(t[2]),float(t[3]),float(shift),float(ahead))
               if float(r[0])>top { top=float(r[0]) best=r[1] bends=r[2] }
            } } }
   }
   ;; With the wrist fixed, settle the thumb pad against the surface.
   ;; The coarse spread search alone can leave it jutting out sideways.
   if wrap!=0.0 && _thumb_ahead.len==3 && bends.len>0 {
      def ptr query=h["query"]
      mut f64 rank= -1.0e9
      for base in [-60.0,-48.0,-36.0,-24.0,-12.0,0.0,12.0,24.0,36.0,48.0] {
         for spread in [-50.0,-40.0,-30.0,-20.0,-10.0,0.0,10.0,20.0,30.0,40.0] {
            for flex in [0.0,10.0,20.0,30.0,40.0,50.0,60.0] {
               def bend=[base,flex,spread,1.0]
               def bones=_hand_digit(h,0,best,bend)
               def tip=bones[2],pad=_hand_add(tip[0],tip[1],float(tip[2])*0.88)
               if wrap*float(pad[0])<0.008 || wrap*float(tip[0][0])<0.008 { continue }
               if fit.contains("guard") && float(pad[1])<float(fit["guard"][1]) { continue }
               def f64 value=2.0*_hand_dot(tip[1],_thumb_ahead)-abs(spread)*0.004-abs(flex-20.0)*0.003
               if value<=rank || !_hand_touch(query,tree,others,pad,float(tip[3])+0.003) { continue }
               if _hand_bone_hits(query,tree,others,bones[0]) || _hand_bone_hits(query,tree,others,bones[1]) || _hand_bone_hits(query,tree,others,tip) { continue }
               rank=value bends[0]=bend
            }
         }
      }
   }
   _hand_pack(h,best,bends,top)
}

;; `items` sorted by their first value, highest first, at most `count`.
fn _keep_best(list items,list item,int count) list {
   mut list out=[]
   mut bool put=false
   for it in items {
      if !put && float(item[0])>float(it[0]) { out=out.append(item) put=true }
      if out.len<count { out=out.append(it) }
   }
   if !put && out.len<count { out=out.append(item) }
   out.len>count ? out[0:count] : out
}

;; One candidate hand pose for `hold`: [score, wrist, bends].
fn _hold_try(dict h,ptr tree,list at,list edge,list fingers,list others,list goal,f64 wrap,f64 wrap_gain,f64 side,dict fit,f64 twist,f64 roll,f64 swing,f64 shift,f64 ahead) list {
   def list n=_hand_unit(_hand_cross(edge,fingers))
   def list tilt=_hand_mul(_hand_spin(_hand_unit(edge),twist),_hand_mul(_hand_spin(_hand_unit(fingers),roll),_hand_spin(n,swing)))
   def list e=_hand_turn(tilt,edge),f=_hand_turn(tilt,fingers)
   def wrist=_hand_frame(h,e,f,_hand_add(_hand_add(at,_hand_unit(e),shift),_hand_unit(f),float(ahead)),tree,others)
   ;; A wrapped finger may cross the centreline. The wrist must still
   ;; approach from its own side, even if a reversed hold closes more digits.
   def f64 lateral=side*float(wrist[0][0])
   def f64 margin=goal.len==3 ? 0.010 : 0.020
   mut f64 score=side!=0.0 && lateral<margin ? (lateral-margin)*500.0 : 0.0
   score-= (abs(roll)+abs(swing)+abs(twist))*0.012+abs(shift)*20.0+abs(float(ahead))*8.0
   mut list set=[]
   mut bool clear=true
   for i in range(int(h["digits"])) {
      mut list b=[]
      if i==0 {
         mut f64 rank= -1.0e9
         for spread in [0.0,-22.0,22.0,-40.0,40.0] {
            def c=_hand_close(h,0,wrist,tree,others,spread)
            mut f64 value=float(c[3])-abs(spread)*0.004
            if wrap!=0.0 && float(c[3])>=0.0 {
               def tip=_hand_digit(h,0,wrist,c)[2]
               def end=_hand_add(tip[0],tip[1],float(tip[2]))
               if float(end[0])*wrap>0.004 { value+=2.0 }
               ;; A thumb high on the grip, not run down its side.
               if float(end[1])> -0.006 { value+=1.5 }
            }
            ;; Pistol thumbs point at the target along the frame: the best
            ;; clear angle alone left the firing thumb sticking out sideways
            ;; and the support thumb pointing back (hold sheet 2026-12-25).
            if _thumb_ahead.len==3 && float(c[3])>=0.0 {
               value+=_thumb_weight*_hand_dot(_hand_digit(h,0,wrist,c)[2][1],_thumb_ahead)
            }
            if wrap!=0.0 && roll==0.0 && swing==0.0 && shift==0.0 && _thumb_trace {
               def tip=_hand_digit(h,0,wrist,c)[2]
               print("[thumb] spread",spread,"bend",c,"end",_hand_add(tip[0],tip[1],float(tip[2])))
            }
            if value>rank { rank=value b=c }
         }
         if wrap!=0.0 {
            ;; Across the handle: try the thumb flexed over its back
            ;; directly. The nearest clear angle from rest only ever
            ;; opens the thumb away along the near side.
            def ptr tq=h["query"]
            for fb in [48.0,36.0,24.0,12.0] { for fs in [-50.0,-30.0,-10.0,10.0,30.0] { for fm in [8.0,24.0,40.0] {
                     def bones=_hand_digit(h,0,wrist,[fb,fm,fs])
                     if _hand_bone_hits(tq,tree,others,bones[0]) || _hand_bone_hits(tq,tree,others,bones[1]) || _hand_bone_hits(tq,tree,others,bones[2]) { continue }
                     def tip=bones[2]
                     def end=_hand_add(tip[0],tip[1],float(tip[2]))
                     if float(end[0])*wrap<=0.004 { continue }
                     mut f64 value=1.0+2.0-abs(fs)*0.004
                     if float(end[1])> -0.006 { value+=1.5 }
                     if _thumb_ahead.len==3 { value+=_thumb_weight*_hand_dot(tip[1],_thumb_ahead) }
                     if value>rank { rank=value b=[fb,fm,fs,1.0] }
                  } } }
         }
         ;; A support thumb belongs on the wrist side of the guard.
         ;; Rank the whole hold too: the best spread of a reversed palm
         ;; can still leave every thumb joint across the barrel.
         if side*wrap>0.0 {
            def pad=_hand_digit(h,0,wrist,b)[2][0]
            def f64 near=side*float(pad[0])
            if near<0.008 { score-=(0.008-near)*300.0 }
         }
      } elif i==1 && goal.len==3 { b=_hand_reach(h,wrist,goal,tree,others) }
      else {
         b=_hand_close(h,i,wrist,tree,others,0.0)
         if goal.len==3 {
            ;; Only the index finger belongs inside the guard.
            for bone in _hand_digit(h,i,wrist,b) { for t in [0.5,1.0] {
                  def p=_hand_add(bone[0],bone[1],float(bone[2])*t)
                  def f64 dy=float(p[1])-float(goal[1]),dz=float(p[2])-float(goal[2])
                  if dy> -0.0235 && dy<0.03 && dz> -0.034 && dz<0.012 { b[3]=float(b[3])-1.6 }
               } }
         }
      }
      if float(b[3])<0.0 { clear=false score-=2.4 } else { score+=float(b[3]) }
      if wrap_gain>0.0 && (i>=2 || (i==1 && goal.len!=3)) && float(b[3])>0.0 {
         def f64 depth=float(b[0])+float(b[1])
         score+=wrap_gain*(depth>150.0 ? 1.0 : depth/150.0)
      }
      set=set.append(b)
   }
   if goal.len==3 {
      def tip=_hand_digit(h,1,wrist,set[1])[2]
      def d=_hand_add(_hand_add(_hand_add(tip[0],tip[1],float(tip[2])*0.62),tip[4],float(tip[3])*0.85),goal,-1.0)
      score-=sqrt(_hand_dot(d,d))*160.0
   }
   if fit.contains("forearm") {
      ;; Bias the wrist toward the forearm of a shouldered weapon.
      ;; A level hand with the knuckles pointing out can close on the
      ;; grip, but forces the index away from the trigger during arm IK.
      def axis=_hand_unit(_hand_turn(wrist[1],h["middle"]))
      score-=24.0*(1.0-_hand_dot(axis,_hand_unit(fit["forearm"])))
      if !clear { score-=12.0 }
      def thumb=_hand_digit(h,0,wrist,set[0])[2]
      score+=3.0*_hand_dot(thumb[1],_thumb_ahead)
   }
   if fit.contains("guard") {
      ;; Keep the heel and knuckles below the thumb. Just checking the
      ;; wrist permits a reversed scoop with fingers over the sight rail.
      def centre=_hand_add(wrist[0],_hand_turn(wrist[1],h["centre"]))
      def f64 y=float(fit["guard"][1])
      def f64 dx=float(centre[0])+0.020,dy=float(centre[1])-y+0.010
      score-=220.0*sqrt(dx*dx+dy*dy)
      score-=70.0*abs(float(wrist[0][1])-y+0.010)
      for i in range(1,int(h["digits"])) {
         def tip=_hand_digit(h,i,wrist,set[i])[2]
         def f64 high=float(tip[0][1])-y-0.010
         if high>0.0 { score-=high*110.0 }
      }
      if !clear { score-=20.0 }
   }
   [score,wrist,set]
}

;; A hold from animator keypoints: the wrist, the wrist-to-middle-knuckle
;; vector and the little-to-index knuckle line, all in tool space. This
;; hand's own bind vectors are turned onto them, which fixes the palm point,
;; edge and finger direction exactly; `hold` then seats the palm and closes
;; the fingers on the mesh.
fn _hand_basis(list a,list b) list {
   def list x=_hand_unit(a)
   def list y=_hand_unit(_hand_add(b,x,-_hand_dot(b,x)))
   [x,y,_hand_cross(x,y)]
}

fn keyed(dict h,ptr tree,list wrist,list knuckle,list edge,list others=[],list goal=[],f64 wrap=0.0,list aheads=[],f64 wrap_gain=0.0,f64 side=0.0,dict fit={}) dict {
   def list kn=h["knuckles"]
   def src=_hand_basis(h["middle"],_hand_add(kn[0],kn[1],-1.0))
   def dst=_hand_basis(knuckle,edge)
   ;; v -> sum_i dst_i (src_i . v)
   mut list m=[]
   for r in range(3) { for k in range(3) { m=m.append(float(dst[0][r])*float(src[0][k])+float(dst[1][r])*float(src[1][k])+float(dst[2][r])*float(src[2][k])) } }
   def list q=_hand_quat(m)
   def list at=_hand_add(wrist,_hand_turn(q,h["centre"]))
   hold(h,tree,at,_hand_turn(q,h["edge"]),_hand_turn(q,h["along"]),others,goal,wrap,aheads,wrap_gain,side,fit)
}

;; Open hand with an even, resting curl.
fn relaxed(dict h,f64 curl=1.0) list {
   def ptr rig=h["rig"]
   mut list out=[]
   for i in range(int(h["digits"])) {
      def f64 base=i==0 ? 4.0*curl : (13.0+3.0*float(i))*curl,mid=i==0 ? 14.0*curl : (22.0+4.0*float(i))*curl
      for k in range(3) { out=out.append(_hand_joint(rig,(i*3+k)*16,k==0 ? base : (k==1 ? mid : 0.62*mid),0.0)) }
   }
   out
}

;; Find the handle and foregrip of a hand tool from its side silhouette. The
;; trigger guard is the closed hole with a handle right behind it.
fn anchors(ptr tree,list box) dict {
   def f64 cell=0.003
   def f64 z0=float(box[2])-0.012,y0=float(box[1])-0.012
   def int w=int((float(box[5])-z0)/cell)+5,h=int((float(box[4])-y0)/cell)+5
   def ptr g=f64buf_new(w*h+1),q=cast.query(),stack=f64buf_new(w*h*4+8)
   for j in range(h) { for i in range(w) {
         def bool solid=cast.sphere(q,tree,float(box[0])-0.1,y0+float(j)*cell,z0+float(i)*cell,float(box[3])-float(box[0])+0.2,0.0,0.0,0.0021)
         write_f(g,j*w+i,solid ? 1.0 : 0.0)
      } }
   ;; 1 is solid, 2 is outside, 3 and up are holes.
   mut int mark=2
   mut list holes=[]
   for start in range(w*h) {
      if read_f(g,start)!=0.0 { continue }
      mut int top=1,area=0
      mut f64 sy=0.0,sz=0.0,back= -1.0e9
      write_f(stack,0,float(start)) write_f(g,start,float(mark))
      while top>0 {
         top-=1
         def int at=int(read_f(stack,top)),x=at%w,y=at/w
         area+=1 sy+=float(y) sz+=float(x)
         back=high(back,float(x))
         for d in range(4) {
            def int nx=d==0 ? x+1 : (d==1 ? x-1 : x),ny=d==2 ? y+1 : (d==3 ? y-1 : y)
            if nx<0 || ny<0 || nx>=w || ny>=h { continue }
            if read_f(g,ny*w+nx)==0.0 { write_f(g,ny*w+nx,float(mark)) write_f(stack,top,float(ny*w+nx)) top+=1 }
         }
      }
      if mark>2 && float(area)*cell*cell>0.00008 && float(area)*cell*cell<0.0022 {
         holes=holes.append([y0+sy/float(area)*cell,z0+sz/float(area)*cell,float(area)*cell*cell,z0+back*cell])
      }
      mark+=1
   }
   mut list trigger=[]
   mut f64 deepest=0.045,score=0.40
   for hole in holes {
      ;; A handle is a broad solid block right behind the opening. A stock
      ;; or a carry loop only has a thin bar there.
      mut f64 solid=0.0,cells=0.0,drop=0.0
      for i in range(w) {
         def f64 z=z0+float(i)*cell
         if z<float(hole[3])+0.004 || z>float(hole[3])+0.085 { continue }
         for j in range(h) {
            def f64 y=y0+float(j)*cell
            if y>float(hole[0]) { break }
            def bool full=read_f(g,j*w+i)==1.0
            if full && float(hole[0])-y>drop { drop=float(hole[0])-y }
            if z<float(hole[3])+0.045 && y>float(hole[0])-0.050 { cells+=1.0 if full { solid+=1.0 } }
         }
      }
      if cells>0.0 && solid/cells>score && drop>0.045 { score=solid/cells deepest=drop trigger=hole }
   }
   if trigger.len==0 { free(g) free(q) free(stack) return {} }
   ;; The slant of the handle: midline of the solid rows below the guard.
   mut f64 n=0.0,sy=0.0,sz=0.0,syy=0.0,syz=0.0
   for j in range(h) {
      def f64 y=y0+float(j)*cell
      if y>float(trigger[0])-0.012 || y<float(trigger[0])-deepest+0.006 { continue }
      mut f64 sum=0.0,count=0.0
      for i in range(w) {
         def f64 z=z0+float(i)*cell
         if z<float(trigger[3])-0.015 || z>float(trigger[3])+0.10 { continue }
         if read_f(g,j*w+i)==1.0 { sum+=z count+=1.0 }
      }
      if count>4.0 { def f64 z=sum/count n+=1.0 sy+=y sz+=z syy+=y*y syz+=y*z }
   }
   def f64 slant=n>3.0 ? (n*syz-sy*sz)/(n*syy-sy*sy) : -0.3
   ;; The foregrip: the run of columns ahead of the guard whose underside is
   ;; level, which skips a magazine.
   mut list under=[]
   mut f64 mean=0.0
   def f64 ahead=float(trigger[1])-0.05
   for i in range(w) {
      def f64 z=z0+float(i)*cell
      if z>ahead { break }
      mut f64 low_=9.0,high_= -9.0
      for j in range(h) { if read_f(g,j*w+i)==1.0 { def f64 y=y0+float(j)*cell low_=low(low_,y) high_=high(high_,y) } }
      under=under.append([z,low_,high_])
   }
   def f64 barrel=float(trigger[1])-float(box[2])
   mut list support=[]
   if barrel>0.24 {
      ;; Walk forward from the guard and take the first level run at least
      ;; 7 cm long: the handguard just ahead of the magazine. The longest run
      ;; can be the bare barrel and gas tube out at the front sight.
      mut f64 best=0.0,run=0.0,level=0.0
      for k in range(under.len) {
         def u=under[under.len-1-k]
         def f64 y=float(u[1])
         if float(u[2])-y>0.026 && float(u[2])-y<0.085 && (run==0.0 || abs(y-level)<0.006) {
            if run==0.0 { level=y }
            run+=cell
            if run>best { best=run support=[y,float(u[0])+run] }
         } else {
            if best>=0.07 { break }
            run=0.0
         }
      }
      if support.len==2 { support=[0.0,float(support[0]),float(support[1])-low(best*0.5,0.080)] }
   }
   free(g) free(q) free(stack)
   {"trigger":[0.0,float(trigger[0]),float(trigger[3])],"slant":slant,"support":support,"barrel":barrel}
}

;; Hand templates measured from hand-placed holds on three guns (a
;; compact pistol and two rifles), so any gun the silhouette reads gets
;; the same hold. Each is a wrist, a wrist-to-middle-knuckle vector and a
;; little-to-index knuckle line. The trigger hand lives in the grip frame
;; (x right, down the handle, forward); the rifle support hand in tool
;; axes from the handguard point; the pistol support hand in the grip
;; frame from the trigger wrist. Across the three guns each term agreed
;; within about 15 mm and 20 degrees. Functions, not module lists: module
;; list globals are not initialised on import.
fn _trigger_key() list { [0.0098,0.0904,-0.0913,0.0234,-0.0520,0.0602,-0.0094,-0.0561,-0.0131] }

fn _guard_key() list { [-0.0540,-0.0093,0.0804,0.0178,-0.0044,-0.0850,-0.0235,0.0452,-0.0291] }

;; The pistol support hand, thumbs forward: the palm upright against the
;; grip's left side under the frame (not cupped beneath it, which the
;; measured key gave: its edge ran up and left, so the palm faced down),
;; little-to-index running up the grip, the fingers reaching forward to
;; close over the firing fingers round the front strap. The hand comes in
;; from its own shoulder, 32 degrees across the bore. Pointed straight ahead
;; it pulled the left elbow over to the right of the body.
fn _cup_key() list { [-0.0620,-0.0120,-0.0040,0.0450,-0.0100,0.0710,0.0,-0.0550,0.0080] }

fn _grip_frame(f64 slant) list {
   def list down=_hand_unit([0.0,-1.0,-slant])
   [[1.0,0.0,0.0],down,_hand_cross([1.0,0.0,0.0],down)]
}

fn _in(list frame,list k,int at) list {
   _hand_add(_hand_add(_hand_add([0.0,0.0,0.0],frame[0],float(k[at])),frame[1],float(k[at+1])),frame[2],float(k[at+2]))
}

;; Hold specs. Every tool is held from one spec format, the same for a
;; pistol, a rifle or a sword:
;;   {"grip": {"trigger": [x,y,z], "slant": dz/dy down the handle}  (guns)
;;    "right": HAND, "left": HAND}
;; with HAND = {"key": KIND, ...} and KIND one of
;;   "trigger" the firing hand from the trigger template, index pad on the
;;             trigger, thumb along the muzzle (needs "grip")
;;   "cup"     the pistol support hand over the solved firing hand, thumb
;;             along the muzzle (needs "grip")
;;   "guard"   the support palm under a handguard at "at"
;;   "palm"    an explicit hold: palm point "at", little-to-index "edge" and
;;             open-finger direction "fingers"
;; Each kind brings its search defaults (KIND_DEFAULTS below); a HAND may
;; override "wrap" (thumb across the handle to that x side), "aheads"
;; (slides along the fingers, metres) and "gain" (how much finger wrap
;; counts). A trigger may specify the usual "forearm" direction in tool
;; space for a shouldered hold. The right hand is solved first; the left avoids it.
;; Tool space is metres, x right, y up, working end -Z.
;; A HAND may instead carry a finished "pose": the wrist "at" and "turn" in
;; tool space and one [base, middle, spread] bend in degrees per digit, thumb
;; first. It is used as given. A two-hand pistol grip is one interlocked
;; shape, and a search that seats one hand at a time does not find it.
;; [wrap, aheads, gain] by kind. The firing hand searches 1.6 cm either
;; way for the knuckles to meet the front strap and weighs its wrap most:
;; the measured key alone left the fingers along the handle's side, curled
;; 30 degrees (hold sheet, 2026-12-25). The handguard hand wraps the far
;; side with its thumb on the near one.
fn _kind_defaults(str kind) list {
   if kind=="trigger" { return [-1.0,[-0.016,0.0,0.016],1.6] }
   if kind=="guard" { return [-1.0,[-0.020,0.0,0.020],1.2] }
   if kind=="cup" { return [-1.0,[-0.016,0.0,0.016],1.2] }
   [0.0,[-0.012,0.0,0.012],1.2]
}

fn spec_hold(dict right,dict left,ptr tree,dict spec,bool trace=false) dict {
   _thumb_trace=trace
   def one=_spec_hand(right,tree,spec,spec["right"],[],{})
   def two=_spec_hand(left,tree,spec,spec["left"],one["spheres"],one)
   ;; Solve once in the same wrist frame as the normal trigger contact.
   ;; The index rests outside the guard, then pulls 5 mm towards the grip.
   if spec["right"].get("key","")=="trigger" && spec.contains("grip") {
      def t=spec["grip"]["trigger"]
      def wrist=[one["position"],one["rotation"]]
      def safe=_hand_reach(right,wrist,[0.024,float(t[1])+0.014,float(t[2])-0.042],tree,two["spheres"])
      def pull=_hand_reach(right,wrist,[-0.004,float(t[1]),float(t[2])-0.017],tree,two["spheres"])
      one["trigger"]=[_index_joints(right,safe),_index_joints(right,pull)]
   }
   _thumb_ahead=[]
   {"right":one,"left":two}
}

fn _spec_hand(dict h,ptr tree,dict spec,dict s,list others,dict first) dict {
   if s.contains("pose") {
      def set=s["pose"]
      if set["bends"].len==int(h["digits"]) { return _hand_pack(h,[set["at"],set["turn"]],set["bends"],0.0) }
   }
   def f64 side=first.len==0 ? 1.0 : -1.0
   def str kind=to_str(s.get("key","palm"))
   def base=_kind_defaults(kind)
   def f64 wrap=float(s.get("wrap",base[0])),gain=float(s.get("gain",base[2]))
   def list aheads=s.get("aheads",base[1])
   def grip=spec.get("grip",{})
   def list g=grip.len>0 ? _grip_frame(float(grip["slant"])) : []
   ;; Hands on a pistol-style grip point their thumbs along the muzzle.
   _thumb_ahead=kind=="guard" ? [0.0,0.0,-1.0] : ((kind=="trigger" || kind=="cup") && g.len==3 ? g[2] : [])
   ;; A spec may aim the thumb itself ("thumb", tool space), e.g. in
   ;; against the near side of a handguard instead of out along it.
   _thumb_weight=1.6
   if s.contains("thumb") { _thumb_ahead=_hand_unit(s["thumb"]) _thumb_weight=4.0 }
   if kind=="trigger" && g.len==3 {
      def list t=grip["trigger"]
      def tk=_trigger_key()
      def list goal=[-0.004,float(t[1]),float(t[2])-0.022]
      ;; Preserve the best reachable trigger pose if it is already on
      ;; the correct side. Penalising preliminary poses can prune the
      ;; winning slide before the index has reached the trigger.
      def start=_hand_add(t,_in(g,tk,0)),axis=_in(g,tk,3),edge=_in(g,tk,6)
      def free_hold=keyed(h,tree,start,axis,edge,others,goal,wrap,aheads,gain,0.0,s)
      if side*float(free_hold["position"][0])>=0.010 { return free_hold }
      return keyed(h,tree,start,axis,edge,others,goal,wrap,aheads,gain,side,s)
   }
   if kind=="cup" && g.len==3 && first.contains("position") {
      ;; From the solved firing wrist, so the two hands stay one grip
      ;; wherever the search seated the first.
      def ck=_cup_key()
      return keyed(h,tree,_hand_add(first["position"],_in(g,s.get("offset",ck),0)),_in(g,ck,3),_in(g,ck,6),others,[],wrap,aheads,gain,side,s)
   }
   if kind=="guard" {
      def axes=[[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0]]
      ;; A spec may carry its own "frame" (wrist, knuckle and edge, the
      ;; layout of the keys above) for a handguard the default does not fit.
      def list gk=s.get("frame",_guard_key())
      return keyed(h,tree,_hand_add(s["at"],_in(axes,gk,0)),_in(axes,gk,3),_in(axes,gk,6),others,[],wrap,aheads,gain,side,{"guard":s["at"]})
   }
   hold(h,tree,s["at"],s["edge"],s["fingers"],others,[],wrap,aheads,gain,side)
}

;; The spec of a gun read from its side silhouette (`anchors`), for a model
;; no one has written a spec for. Empty when no trigger guard is found.
fn silhouette_spec(ptr tree,list box) dict {
   def a=anchors(tree,box)
   if a.len==0 { return {} }
   def left=a["support"].len==3 ? {"key":"guard","at":a["support"]} : {"key":"cup"}
   {"grip":{"trigger":a["trigger"],"slant":a["slant"]},"right":{"key":"trigger"},"left":left}
}

;; Generic arbitrary-prop hold. A gun silhouette solves the grip hand from its
;; trigger/guard; anything else searches the handful of box faces for the
;; cleanest wrapped hold on the collision tree, so props need no authored spec.
fn prop_hold(dict h,ptr tree,list box,dict opts={}) dict {
   if box.len<6 { return {} }
   def a=anchors(tree,box)
   if a.len>0 {
      def spec=silhouette_spec(tree,box)
      return _spec_hand(h,tree,spec,spec["right"],[],{})
   }
   def f64 cx=0.5*(float(box[0])+float(box[3])),cy=0.5*(float(box[1])+float(box[4])),cz=0.5*(float(box[2])+float(box[5]))
   def list candidates=[
      [[cx,cy,float(box[5])],[1.0,0.0,0.0],[0.0,0.0,-1.0]],
      [[cx,cy,float(box[2])],[-1.0,0.0,0.0],[0.0,0.0,1.0]],
      [[float(box[3]),cy,cz],[0.0,0.0,-1.0],[-1.0,0.0,0.0]],
      [[float(box[0]),cy,cz],[0.0,0.0,1.0],[1.0,0.0,0.0]],
      [[cx,float(box[4]),cz],[1.0,0.0,0.0],[0.0,0.0,1.0]],
      [[cx,float(box[1]),cz],[1.0,0.0,0.0],[0.0,0.0,-1.0]]]
   def f64 wrap=float(opts.get("wrap",1.0)),gain=float(opts.get("gain",1.0)),side=float(opts.get("side",0.0))
   def list aheads=opts.get("aheads",[])
   def list at0=opts.get("at",[]),edge0=opts.get("edge",[]),fingers0=opts.get("fingers",[])
   mut dict best={}
   mut f64 top= -1.0e9
   for cand in candidates {
      def list at=at0.len==3 ? at0 : cand[0]
      def list edge=edge0.len==3 ? edge0 : cand[1]
      def list fingers=fingers0.len==3 ? fingers0 : cand[2]
      def r=hold(h,tree,at,edge,fingers,[],[],wrap,aheads,gain,side)
      if float(r.get("score",-1.0e9))>top { top=float(r.get("score",-1.0e9)) best=r }
   }
   best
}

;; Handle point of a lever rotated by `angle` radians about `axis` from `arm`.
fn _prop_spin(list axis,list arm,f64 angle) list {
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

fn lever_point(list pivot,list axis,list arm,f64 angle) list {
   if pivot.len!=3 || axis.len!=3 || arm.len!=3 { return [] }
   def r=_prop_spin(axis,arm,angle)
   [float(pivot[0])+float(r[0]),float(pivot[1])+float(r[1]),float(pivot[2])+float(r[2])]
}

;; Wrap one hand round a moving lever handle. The knuckle line lies along the
;; lever axis and the fingers meet the tangent, so the palm faces the pivot.
fn lever_hold(dict h,ptr tree,list pivot,list axis,list arm,f64 angle,dict opts={}) dict {
   if pivot.len!=3 || axis.len!=3 || arm.len!=3 { return {} }
   def p=lever_point(pivot,axis,arm,angle)
   if p.len!=3 { return {} }
   def list r=_prop_spin(axis,arm,angle)
   def list edge=opts.get("edge",[]),fingers=opts.get("fingers",[])
   def list e=edge.len==3 ? edge : _hand_unit(axis)
   def list f=fingers.len==3 ? fingers : _hand_unit(_hand_cross(_hand_unit(axis),_hand_unit(r)))
   def list at=opts.contains("at") ? opts["at"] : p
   def f64 wrap=float(opts.get("wrap",0.0)),gain=float(opts.get("gain",0.6)),side=float(opts.get("side",0.0))
   def result=hold(h,tree,at,e,f,[],[],wrap,opts.get("aheads",[]),gain,side)
   result["point"]=p
   result
}

;; Column-major node matrices of a solved hand, for skinning a preview.
fn matrices(dict h,dict grip) dict {
   def ptr rig=h["rig"]
   def ids=h["ids"],joints=grip["joints"]
   def out=dict(32)
   out[int(h["wrist"])]=_hand_matrix(grip["position"],grip["rotation"])
   for i in range(int(h["digits"])) {
      mut list p=grip["position"],q=grip["rotation"]
      for k in range(3) {
         def int o=(i*3+k)*16
         p=_hand_add(p,_hand_turn(q,[read_f(rig,o),read_f(rig,o+1),read_f(rig,o+2)]))
         q=_hand_mul(q,joints[i*3+k])
         out[int(ids[i*3+k])]=_hand_matrix(p,q)
      }
   }
   out
}

fn _hand_matrix(list p,list q) list {
   def x=_hand_turn(q,[1.0,0.0,0.0]),y=_hand_turn(q,[0.0,1.0,0.0]),z=_hand_turn(q,[0.0,0.0,1.0])
   [float(x[0]),float(x[1]),float(x[2]),0.0,float(y[0]),float(y[1]),float(y[2]),0.0,float(z[0]),float(z[1]),float(z[2]),0.0,float(p[0]),float(p[1]),float(p[2]),1.0]
}
