;; Smoke with a body: clouds that fill the room they stand in, close again
;; behind a bullet, are torn open by a blast and hide who stands in them.
;; Gameplay keeps up to six; the renderer marches each one against the depth
;; of the finished picture (backend/vk/effects/smoke.ny). Where that cannot be
;; read, plain puffs stand in.
module core.os.render.viewer.engine.world.range.smoke(puff,burst,pierce,update,hides,draw,forget,standing,marches)
use core
use core.math (sqrt,exp,sin,cos,abs)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.os.render as gfx
use core.os.render.viewer.engine.world.parts.effects as effects
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.geometry.matrix as mat

def int MOST=8
def f64 REACH=3.9 ; radius of a grenade's cloud in the open
def f64 LASTS=15.0
def f64 THINS=3.2 ; the last seconds, in which it dissolves
def int WORDS=64
mut list _clouds=[]
mut list _holes=[] ; [ax,ay,az,age,bx,by,bz,radius,life]
mut ptr _words=0
mut f64 _clock=0.0
mut f64 _spill=0.0

fn standing() int { _clouds.len }

fn forget() { _clouds=[] _holes=[] }

fn marches() bool { "Whether smoke is drawn as a volume here." weather.noise_texture()>=0 && gfx.get_active_backend()==gfx.BACKEND_VK }

fn _room(list at,ptr q,ptr tree,f64 r) list {
   ;; How far the smoke gets each way before a wall: -x,-y,-z,+x,+y,+z.
   mut list out=[]
   for side in [-1.0,1.0] {
      for axis in range(3) {
         def f64 far=float(side)*(r*1.5)
         mut f64 span=r*1.5
         if tree && cast.ray(q,tree,at[0],at[1],at[2],axis==0 ? far : 0.0,axis==1 ? far : 0.0,axis==2 ? far : 0.0) { span=high(0.05,span*cast.fraction(q)) }
         out=out.append(span)
      }
   }
   out
}

fn _enter(list at,ptr q,ptr tree,f64 r,int kind,f64 life) {
   def list c=[float(at[0]),float(at[1])+(kind==0 ? 0.25 : (kind==1 ? 0.45 : 0.12)),float(at[2])]
   def list room=_room(c,q,tree,r)
   ;; What a wall or the floor keeps out goes into the ways left open.
   mut f64 open=0.0
   for span in room { open+=low(1.0,float(span)/r) }
   def f64 more=low(1.45,sqrt(sqrt(6.0/high(1.0,open))))
   mut list next=[]
   ;; The oldest gives way, explosions before thrown smoke.
   mut int drop= -1
   if _clouds.len>=MOST {
      drop=0
      for i in range(_clouds.len) { if int(_clouds[i]["kind"])>0 { drop=i break } }
   }
   for i in range(_clouds.len) { if i!=drop { next=next.append(_clouds[i]) } }
   _clouds=next.append({"at":c,"room":room,"r":r*more,"kind":kind,"age":0.0,"life":life,"salt":_clock*0.37+float(c[0])*0.13})
}

fn puff(list at,ptr q,ptr tree) { "A smoke grenade goes off." _enter(at,q,tree,REACH,0,LASTS) }

fn burst(list at,ptr q,ptr tree,f64 size=1.0) {
   "Fire and black smoke of an explosion. It also blows a hole in smoke that hangs there."
   tear(at,at,3.1*size,2.8)
   ;; Dust runs out along the ground under the fire.
   _enter(at,q,tree,4.6*size,2,3.6)
   _enter(at,q,tree,2.7*size,1,6.5)
}

fn tear(list a,list b,f64 radius,f64 life) {
   mut list next=[]
   for i in range(_holes.len) { if i>0 || _holes.len<12 { next=next.append(_holes[i]) } }
   _holes=next.append([float(a[0]),float(a[1]),float(a[2]),0.0,float(b[0]),float(b[1]),float(b[2]),radius,life])
}

fn pierce(list from,list to) {
   "A shot through smoke leaves a tunnel for a moment."
   for c in _clouds {
      if _gap(from,to,c["at"])<float(c["r"]) { tear(from,to,0.34,1.5) return }
   }
}

fn _gap(list a,list b,list p) f64 {
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1]),dz=float(b[2])-float(a[2])
   def f64 ex=float(p[0])-float(a[0]),ey=float(p[1])-float(a[1]),ez=float(p[2])-float(a[2])
   def f64 t=low(1.0,high(0.0,(ex*dx+ey*dy+ez*dz)/(dx*dx+dy*dy+dz*dz+1e-9)))
   def f64 x=ex-t*dx,y=ey-t*dy,z=ez-t*dz
   sqrt(x*x+y*y+z*z)
}

fn _full(dict c) f64 {
   ;; 0 as it opens, 1 once it stands, back to 0 as it dissolves.
   def f64 t=float(c["age"]),left=float(c["life"])-t
   (1.0-exp(-t*(int(c["kind"])==0 ? 2.3 : 16.0)))*low(1.0,high(0.0,left/(int(c["kind"])==0 ? THINS : 3.6)))
}

fn hides(list a,list b) bool {
   "True when smoke stands between two points and no hole lies on the way."
   for c in _clouds {
      if int(c["kind"])!=0 || _full(c)<0.45 || _gap(a,b,c["at"])>0.72*float(c["r"]) { continue }
      mut bool through=false
      for h in _holes {
         if float(h[3])<0.55*float(h[8]) && float(h[7])>1.0 && _gap(a,b,[h[0],h[1],h[2]])<0.7*float(h[7]) { through=true }
      }
      if !through { return true }
   }
   false
}

fn update(f64 dt) {
   if _clouds.len==0 && _holes.len==0 { return }
   _clock+=dt _spill+=dt
   mut list next=[]
   for c in _clouds {
      c["age"]=float(c["age"])+dt
      ;; Hot smoke climbs and leans with the wind.
      if int(c["kind"])==1 {
         def f64 rise=dt*1.9*exp(-float(c["age"])*0.62)
         c["at"][1]=float(c["at"][1])+rise
         ;; The floor stays where it is.
         c["room"][1]=float(c["room"][1])+rise
      }
      if float(c["age"])<float(c["life"]) { next=next.append(c) }
   }
   _clouds=next
   mut list open=[]
   for h in _holes { h[3]=float(h[3])+dt if float(h[3])<float(h[8]) { open=open.append(h) } }
   _holes=open
}

fn _matrix(list vp,list world) list {
   ;; VP times world in full precision, inverted, and turned to take the raw
   ;; reversed depth (1 at the lens, 0 far away) directly.
   def out=mat.mat4_identity()
   for c in range(4) {
      def int k=2+4*c
      for r in range(4) {
         out[k+r]=float(vp[2+r])*float(world[k])+float(vp[6+r])*float(world[k+1])+float(vp[10+r])*float(world[k+2])+float(vp[14+r])*float(world[k+3])
      }
   }
   def inv=mat.mat4_inverse(out)
   for r in range(4) {
      inv[14+r]=float(inv[14+r])+float(inv[10+r])
      inv[10+r]= -float(inv[10+r])
   }
   inv
}

fn _put(int o,f64 a,f64 b,f64 c,f64 d) {
   store32_f32(_words,a,o) store32_f32(_words,b,o+4) store32_f32(_words,c,o+8) store32_f32(_words,d,o+12)
}

fn _holes_near(dict c) {
   ;; The three that matter most to this cloud: wide and fresh first.
   mut list best=[-1,-1,-1],list score=[0.0,0.0,0.0]
   for i in range(_holes.len) {
      def h=_holes[i]
      ;; A blast opens the smoke that hung there, not its own.
      if float(h[3])>=float(c["age"])-0.001 { continue }
      if _gap([h[0],h[1],h[2]],[h[4],h[5],h[6]],c["at"])>float(c["r"])+float(h[7]) { continue }
      def f64 s=(0.2+float(h[7]))*(1.0-float(h[3])/float(h[8]))
      mut int k=0
      while k<3 {
         if s>float(score[k]) {
            mut int j=2
            while j>k { best[j]=best[j-1] score[j]=score[j-1] j-=1 }
            best[k]=i score[k]=s
            k=3
         }
         k+=1
      }
   }
   for k in range(3) {
      if int(best[k])<0 { _put(160+32*k,0.0,0.0,0.0,1.0) _put(176+32*k,0.0,0.0,0.0,0.0) continue }
      def h=_holes[int(best[k])]
      _put(160+32*k,h[0],h[1],h[2],float(h[3])/float(h[8]))
      _put(176+32*k,h[4],h[5],h[6],h[7])
   }
}

fn draw(list eye,list world,bool plain=false) {
   "Every cloud, farthest first. `plain` draws the stand-in puffs."
   if _clouds.len==0 { return }
   def int noise=weather.noise_texture()
   def int depth=plain || noise<0 ? -1 : gfx.smoke_begin()
   if depth<0 {
      ;; Without a depth picture: a few soft puffs a second for each cloud.
      if plain || _spill<0.07 { return }
      _spill=0.0
      for c in _clouds { effects.fog(c["at"],float(c["r"])*_full(c),int(c["kind"])) }
      return
   }
   if !_words { _words=zalloc(256) }
   def sun=postfx.sun_now()
   def f64 lit=sun.len>=3 ? 1.0 : 0.0
   if !gfx.store_mat4_cm(_words,_matrix(gfx.line_view(),world)) { gfx.smoke_end() return }
   mut list order=[]
   for c in _clouds {
      def f64 x=float(c["at"][0])-float(eye[0]),y=float(c["at"][1])-float(eye[1]),z=float(c["at"][2])-float(eye[2])
      c["far"]=x*x+y*y+z*z
      mut int k=0
      while k<order.len && float(order[k]["far"])>float(c["far"]) { k+=1 }
      mut list next=[]
      for i in range(order.len) { if i==k { next=next.append(c) } next=next.append(order[i]) }
      if k==order.len { next=next.append(c) }
      order=next
   }
   for c in order {
      def f64 full=_full(c),t=float(c["age"]),r=float(c["r"])*(0.30+0.70*(1.0-exp(-t*(int(c["kind"])==0 ? 1.9 : (int(c["kind"])==1 ? 9.0 : 3.6)))))+(int(c["kind"])==1 ? 0.20*t : 0.0)
      def list room=c["room"]
      _put(64,lit>0.0 ? sun[0] : 0.0,lit>0.0 ? sun[1] : 1.0,lit>0.0 ? sun[2] : 0.0,lit)
      _put(80,c["at"][0],c["at"][1],c["at"][2],r)
      _put(96,room[0],room[1],room[2],_clock+float(c["salt"]))
      _put(112,room[3],room[4],room[5],full)
      _put(128,float(noise),float(depth),float(c["kind"]),t)
      _put(144,0.0,0.0,0.0,0.0)
      _holes_near(c)
      if !gfx.smoke_cloud(_words) { break }
   }
   gfx.smoke_end()
}
