;; Three impossible places on the west side of the Lab. Each exhibit
;; turns one idea from engine/space.ny into a rule you can feel.
;;   Fourth wall   The strip is a road along W, the fourth direction. The
;;                 solid is where a turning tesseract meets your slice of it.
;;                 Walk along W until nothing of it is left.
;;   Far field     The floor is the hyperbolic plane. Tiles stay put under
;;                 your feet, but there are far more of them than fit. Walk
;;                 out to the gold ring.
;;   Sight line    Four loose bars at four distances are one square from one
;;                 spot. Stand in the ring and face them.
module core.os.render.viewer.play.museum.spaces(sync,boxes,update,draw,hud,reset,progress)
use core
use core.os.render.viewer.play.museum.tour as tour
use core.math (sqrt,sin,cos,abs,atan2,exp,log)
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.space as space
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.player.hud as shell
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.interface.toolkit.gizmo as gizmo

def f64 TAU=6.283185307179586

;; Exhibit coordinates are local to the pad. Only placement, drawing and
;; the player's entry into the simulation cross this boundary.
def f64 ORIGIN=plan.SPACES_X
def f64 FLOOR=plan.PAD_TOP
def list FOURTH=[-10.5,-6.0]
def list PAD=[10.5,-5.5]
def list SIGHT=[-9.0,4.0]

;; Half length of the W road and how far W runs along it.
def f64 ROAD=5.0
def f64 ROAD_W=2.4

;; Far field: half size of the pad, metres per hyperbolic unit, ring of the goal.
def f64 PAD_R=7.0
def f64 UNIT=2.2
def int GOAL_RING=3
mut list tesseract=[]
mut list marks=[]
mut list routes=[]

fn _gold() list { return [1.0,0.78,0.28] }

fn _name(int i) str { i==0 ? "Fourth wall" : (i==1 ? "Far field" : "Sight line") }

fn _spot(int i) list { i==0 ? FOURTH : (i==1 ? PAD : SIGHT) }

fn _tint(int i) list {
   i==0 ? [0.98,0.50,0.22] : (i==1 ? [0.20,0.72,0.92] : [0.95,0.30,0.42])
}

fn _clamp(f64 x,f64 low,f64 high) f64 { x<low ? low : (x>high ? high : x) }

fn _mix(list a,list b,f64 t) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2])
   return [x+(float(b[0])-x)*t,y+(float(b[1])-y)*t,z+(float(b[2])-z)*t]
}

fn _done(dict d,int i) bool { bool(d["done"][i]) }

fn _ink(dict d,int i) list { _done(d,i) ? _gold() : _tint(i) }

fn _routes() list {
   ;; Where the coloured dashes run, corner by corner.
   if routes.len==0 {
      routes=[[[-1.0,-1.0],[-3.0,-3.0],[-7.0,-4.8]],
         [[1.0,-1.0],[3.4,-2.6]],
         [[-1.0,1.0],[-4.0,3.4],[-8.2,3.9]]]
   }
   routes
}

;; ---- The pad -----------------------------------------------------------------
fn _box(list objects,str name,str finish,f64 x,f64 y,f64 z,f64 w,f64 h,f64 depth) list {
   objects.append({"name":name,"primitive":"box","material":finish,"translation":[ORIGIN+x,FLOOR+y,z],"scale":[w,h,depth],
         "extras":{"physics":"static","shape":"box"}})
}

fn boxes(list objects) list {
   "The Lab pad supplies the floor. All raised parts have static collision."
   mut list out=objects
   ;; A dark screen behind each thing that glows.
   out=_box(out,"Spaces / Screen","dark",float(FOURTH[0]),2.0,-12.2,11.0,4.0,0.3)
   out=_box(out,"Spaces / Screen","dark",float(SIGHT[0]),2.4,14.7,12.0,4.8,0.3)
   out=_box(out,"Spaces / Pad","stone",float(FOURTH[0]),0.02,float(FOURTH[1]),2.0*ROAD,0.04,1.6)
   _box(out,"Spaces / Far pad","dark",float(PAD[0]),0.02,float(PAD[1]),2.0*PAD_R,0.04,2.0*PAD_R)
}

;; ---- Rules -------------------------------------------------------------------
;; near: the place the player is at, -1 in between. The rest is what the rules
;; measured this frame; the drawing and the hints read it.
fn _fresh() dict {
   {"done":[false,false,false],"count":0,"clock":0.0,"finish":0.0,"near":-1,"flash":0.0,"flash_of":0,"at":[0.0,7.0],"active":false,"visible":false,
      "w":0.0,"slice":[],"plane":[0.0,0.0,0.0],"walking":false,"last":[0.0,0.0],"ring":0.0,"tiles":[],
      "aim":0.0,"tall":1.7}
}

fn _run(dict state) dict {
   if !is_dict(state.get("spaces",0)) { state["spaces"]=_fresh() }
   state["spaces"]
}

fn reset(dict state) { state["spaces"]=_fresh() }

fn progress(dict state) list {
   "[name, solved] for each puzzle."
   def dict d=_run(state)
   mut list out=[]
   for i in range(3) { out=out.append([_name(i),_done(d,i)]) }
   out
}

fn _solve(dict d,int goal) {
   if bool(d["done"][goal]) { return }
   d["done"][goal]=true
   d["count"]=int(d["count"])+1
   d["flash"]=4.0
   d["flash_of"]=goal
   if int(d["count"])==3 { d["finish"]=float(d["clock"]) }
}

fn sync(dict state,int mask=0) int {
   "Solved puzzles are monotonic within a shared visit."
   def d=_run(state)
   mut int bits=0
   for i in range(3) {
      if (mask&(1<<i))!=0 { _solve(d,i) }
      if _done(d,i) { bits=bits|(1<<i) }
   }
   bits
}

fn _fourth(dict d,f64 x,f64 z) {
   ;; Walk along x, move along W. However a unit tesseract is turned, it ends at W=2.
   def bool road=abs(z-FOURTH[1])<1.6 && abs(x-FOURTH[0])<ROAD+0.4
   if road { d["w"]=_clamp((x-FOURTH[0])/ROAD,-1.0,1.0)*ROAD_W }
   if tesseract.len==0 { tesseract=space.box4([1.0,1.0,1.0,1.0]) }
   def list corners=tesseract[0]
   def f64 turn=float(d["clock"])*0.35
   mut turned=[]
   for p in corners { turned=turned.append(space.rotate4(space.rotate4(p,0,3,turn),1,2,turn*0.6)) }
   d["slice"]=space.slice4(turned,tesseract[1],float(d["w"]))
   if road && abs(float(d["w"]))>1.9 && d["slice"].len==0 { _solve(d,0) }
}

;; Rings of tiles one hyperbolic unit apart. A ring at distance k needs
;; TAU*sinh(k) tiles of the same size, not TAU*k: that is the whole trick.
fn _make_marks() list {
   mut out=[]
   mut list at=[0.0,0.0,0.0]
   for ring in range(1,GOAL_RING+2) {
      at=space.ball_walk(at,[1.0,0.0,0.0])
      def f64 e=exp(float(ring)),r=float(at[0])
      def int n=int(TAU*0.5*(e-1.0/e)+0.5)
      for k in range(n) {
         def f64 t=TAU*float(k)/float(n)
         out=out.append([[r*cos(t),0.0,r*sin(t)],ring,k%2])
      }
   }
   out
}

fn _far_field(dict d,f64 x,f64 z) {
   def f64 dx=x-PAD[0],dz=z-PAD[1]
   if marks.len==0 { marks=_make_marks() }
   def bool was=bool(d["walking"])
   mut bool moved=d["tiles"].len==0
   if was && (abs(dx)>PAD_R || abs(dz)>PAD_R) {
      d["walking"]=false
      d["plane"]=[0.0,0.0,0.0]
      moved=true
   } elif was {
      def f64 sx=(x-float(d["last"][0]))/UNIT,sz=(z-float(d["last"][1]))/UNIT
      if sx*sx+sz*sz>1e-8 {
         d["plane"]=space.ball_walk(d["plane"],[sx,0.0,sz])
         d["last"]=[x,z]
         moved=true
      }
   } elif dx*dx+dz*dz<1.0 {
      ;; From the middle on, the picture is centred on the walker.
      d["walking"]=true
      d["plane"]=space.ball_walk([0.0,0.0,0.0],[dx/UNIT,0.0,dz/UNIT])
      d["last"]=[x,z]
      moved=true
   }
   if !moved { return }
   def list p=d["plane"]
   def f64 r=sqrt(float(p[0])*p[0]+float(p[2])*p[2])
   d["ring"]=r<1e-9 ? 0.0 : log((1.0+r)/(1.0-r))
   def list back=[-float(p[0]),0.0,-float(p[2])]
   mut tiles=[]
   for mark in marks {
      def list q=space.ball_shift(mark[0],back)
      if q.len==3 {
         def f64 size=1.0-(float(q[0])*q[0]+float(q[2])*q[2])
         if size>0.03 { tiles=tiles.append([q[0],q[2],size,mark[1],mark[2]]) }
      }
   }
   d["tiles"]=tiles
   if float(d["ring"])>=float(GOAL_RING)-0.1 { _solve(d,1) }
}

fn update(dict state,dict b,list eye,f64 step) {
   "One step of every rule; b is the player's body."
   if !b.contains("x") { return }
   def dict d=_run(state)
   def f64 x=float(b["x"])-ORIGIN,z=float(b["z"])
   d["active"]=abs(x)<=19.0 && z>= -14.0 && z<=16.0
   d["visible"]=abs(x)<58.0 && abs(z)<52.0
   if !bool(d["visible"]) { d["walking"]=false return }
   d["at"]=[x,z]
   d["clock"]=float(d["clock"])+step
   if float(d["flash"])>0.0 { d["flash"]=float(d["flash"])-step }
   def f64 a=float(b.get("yaw",0.0))*0.01745329252,pitch=float(b.get("pitch",0.0))*0.01745329252
   def list ahead=[sin(a)*cos(pitch),sin(pitch),-cos(a)*cos(pitch)]
   mut int near= -1
   mut f64 best=8.0
   for i in range(3) {
      def list p=_spot(i)
      def f64 dx=x-float(p[0]),dz=z-float(p[1]),far=sqrt(dx*dx+dz*dz)
      if far<best { best=far near=i }
   }
   d["near"]=near
   if d["active"] { tour.advance(_routes(),sync(state),x,z,step) }
   _fourth(d,x,z)
   _far_field(d,x,z)
   ;; Sight line: how close the four bars are to closing, 0 to 1.
   def f64 sx=x-SIGHT[0],sz=z-SIGHT[1],off=sqrt(sx*sx+sz*sz)
   d["aim"]=_clamp(1.0-(off-0.15)/2.5,0.0,1.0)
   ;; The bars are hung for this player's eyes, measured on the way in.
   if off>2.5 || float(d["clock"])<1.0 { d["tall"]=float(eye[1])-FLOOR }
   if off<0.35 && float(ahead[2])>0.85 { _solve(d,2) }
}

;; ---- World -------------------------------------------------------------------
fn _slab(f64 x,f64 y,f64 z,f64 w,f64 h,f64 depth,list tint,f64 turn=0.0) {
   solid.box([ORIGIN+x,FLOOR+y,z],[cos(turn),0.0,-sin(turn)],[0.0,1.0,0.0],[sin(turn),0.0,cos(turn)],w,h,depth,tint)
}

fn _ring(f64 x,f64 z,f64 r,list tint,f64 width=0.07,f64 y=0.06) {
   ;; One flat band: its segments share corners, so no notch opens between them.
   def int n=r>2.0 ? 72 : 40
   def f64 a=r-width*0.5,b=r+width*0.5
   mut f64 c0=1.0,s0=0.0
   for k in range(1,n+1) {
      def f64 t=TAU*float(k)/float(n),c1=cos(t),s1=sin(t)
      solid.quad([ORIGIN+x+a*c0,FLOOR+y,z+a*s0],[ORIGIN+x+a*c1,FLOOR+y,z+a*s1],[ORIGIN+x+b*c1,FLOOR+y,z+b*s1],[ORIGIN+x+b*c0,FLOOR+y,z+b*s0],tint)
      c0=c1 s0=s1
   }
}

fn _draw_paths(dict d) {
   ;; Dashes run from the middle to each place, and turn gold when it is solved.
   def f64 clock=float(d["clock"]),slide=clock*0.6-float(int(clock*0.6))
   def list ways=_routes()
   for i in range(3) {
      def list way=ways[i],tint=_ink(d,i),p=_spot(i)
      mut f64 t=slide
      for k in range(1,way.len) {
         def list a=way[k-1],b=way[k]
         def f64 dx=float(b[0])-float(a[0]),dz=float(b[1])-float(a[1]),far=sqrt(dx*dx+dz*dz),turn=atan2(dx,dz)
         while t<far {
            _slab(float(a[0])+dx/far*t,0.02,float(a[1])+dz/far*t,0.14,0.08,0.5,tint,turn)
            t+=1.0
         }
         t-=far
      }
      ;; A turning marker over the place, seen from anywhere.
      def f64 spin=clock*1.2+float(i)
      _slab(float(p[0]),(i==1 ? 2.6 : 4.4)+0.08*sin(spin*1.7),float(p[1]),0.26,0.26,0.26,tint,spin)
   }
}

fn _draw_core(dict d) {
   ;; The whole hypercube, turning in two planes over the centre of the pad.
   def f64 clock=float(d["clock"])
   def bool all=int(d["count"])==3
   mut list points=[]
   for i in range(16) {
      def p=[float(i&1)-0.5,float((i>>1)&1)-0.5,float((i>>2)&1)-0.5,float((i>>3)&1)-0.5]
      def q=space.project4(space.rotate4(space.rotate4(p,0,3,clock*0.42),1,2,clock*0.24),1.6)
      points=points.append([ORIGIN+float(q[0]),FLOOR+5.6+float(q[1]),float(q[2])])
   }
   for i in range(16) {
      for bit in [1,2,4,8] {
         if (i&bit)==0 { solid.line(points[i],points[i+bit],all ? _gold() : (bit==8 ? [1.0,0.54,0.12] : [0.24,0.94,1.0]),0.034) }
      }
   }
   _ring(0.0,0.0,0.7,[0.9,0.9,0.95],0.09)
}

fn _draw_fourth(dict d) {
   ;; Every face is lit by its own direction, so the solid reads as a solid.
   def list at=[ORIGIN+FOURTH[0],FLOOR+2.1,FOURTH[1]-3.4],tint=_tint(0)
   def list faces=d["slice"]
   for face in faces {
      def list p=face[0],q=face[1],r=face[2]
      def f64 ux=float(q[0])-float(p[0]),uy=float(q[1])-float(p[1]),uz=float(q[2])-float(p[2])
      def f64 vx=float(r[0])-float(p[0]),vy=float(r[1])-float(p[1]),vz=float(r[2])-float(p[2])
      def f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx,l=sqrt(nx*nx+ny*ny+nz*nz)
      if l<1e-9 { continue }
      def f64 lit=0.35+0.65*abs(0.35*nx+0.80*ny+0.49*nz)/l
      mut list fan=[]
      for i in range(1,face.len-1) {
         for k in [0,i,i+1] { def list c=face[k] fan=fan.append([float(c[0])+at[0],float(c[1])+at[1],float(c[2])+at[2]]) }
      }
      solid.triangles(fan,[float(tint[0])*lit,float(tint[1])*lit,float(tint[2])*lit])
   }
   ;; The road: ticks along W, gold where it ends, and a bead where you are.
   for k in range(-4,5) {
      def f64 w=float(k)*0.5
      def bool end=abs(w)>=1.9
      _slab(FOURTH[0]+w/ROAD_W*ROAD,0.055,FOURTH[1],end ? 0.10 : 0.05,0.03,end ? 1.6 : 0.7,end ? _gold() : [0.55,0.57,0.62])
   }
   _slab(FOURTH[0]+float(d["w"])/ROAD_W*ROAD,0.15,FOURTH[1]-0.95,0.22,0.22,0.22,_ink(d,0),0.785)
}

fn _draw_far_field(dict d) {
   ;; Near your feet a tile is as big and as still as a real one.
   def bool walking=bool(d["walking"])
   def f64 cx=walking ? float(d["last"][0]) : float(PAD[0]),cz=walking ? float(d["last"][1]) : float(PAD[1]),scale=2.0*UNIT
   def list tiles=d["tiles"]
   for q in tiles {
      def f64 qx=float(q[0]),qz=float(q[1]),size=0.42*UNIT*float(q[2])
      if abs(cx+scale*qx-PAD[0])>PAD_R || abs(cz+scale*qz-PAD[1])>PAD_R { continue }
      def list ink=int(q[3])==GOAL_RING ? _gold() : (int(q[4])==0 ? _tint(1) : [0.86,0.92,0.96])
      _slab(cx+scale*qx,0.055,cz+scale*qz,size,0.03,size,ink,atan2(qx,qz))
   }
   if !walking {
      _ring(cx,cz,scale,[0.35,0.42,0.55],0.05)
      _ring(float(PAD[0]),float(PAD[1]),0.5,_tint(1),0.09) }
}

fn _far_field_kept(dict d) {
   ;; The tiles only move under a walking player. Otherwise last frame's
   ;; vertices are still right.
   def list p=d["plane"],l=d["last"]
   def list key=[bool(d["walking"]) ? 1.5 : 0.5,float(p[0]),float(p[2]),float(l[0]),float(l[1]),float(d["tiles"].len)+0.5]
   if solid.replay("spaces far field",key) { return }
   def int from=solid.mark()
   _draw_far_field(d)
   solid.keep("spaces far field",key,from)
}

fn _draw_sight(dict d) {
   ;; One square on the sight lines from the ring, its corners cut to meet;
   ;; each side pushed to its own distance.
   def f64 aim=float(d["aim"]),z=float(SIGHT[1])+4.0,x=ORIGIN+float(SIGHT[0])
   def list eye=[x,FLOOR+float(d["tall"]),SIGHT[1]],tint=_done(d,2) ? _gold() : _mix([0.45,0.16,0.22],_tint(2),aim)
   def f64 y=FLOOR+1.95,a=0.94,b=1.08
   def list sx=[-1.0,1.0,1.0,-1.0],sy=[-1.0,-1.0,1.0,1.0],far=[0.62,1.0,1.4,1.9]
   for i in range(4) {
      def int j=(i+1)%4
      def f64 k=float(far[i]),ax=float(sx[i]),ay=float(sy[i]),bx=float(sx[j]),by=float(sy[j])
      def list bar=space.anamorph(eye,[[x+a*ax,y+a*ay,z],[x+b*ax,y+b*ay,z],[x+b*bx,y+b*by,z],[x+a*bx,y+a*by,z]],[k,k,k,k])
      if bar.len==4 { solid.quad(bar[0],bar[1],bar[2],bar[3],tint) }
   }
   _ring(float(SIGHT[0]),float(SIGHT[1]),0.45,_ink(d,2),0.09)
}

fn draw(dict state) {
   if !is_dict(state.get("spaces",0)) { return }
   def dict d=state["spaces"]
   if !bool(d["visible"]) { return }
   ;; Each part asks for itself: most of the time the walls hide them all.
   if gfx.world_box_visible(ORIGIN,FLOOR+3.6,0.0,2.2,3.7,2.2) { _draw_core(d) }
   if gfx.world_box_visible(ORIGIN,FLOOR+2.4,0.0,12.5,2.5,8.0) { _draw_paths(d) }
   if gfx.world_box_visible(ORIGIN+float(FOURTH[0]),FLOOR+2.1,float(FOURTH[1])-1.8,ROAD+0.4,2.2,4.2) { _draw_fourth(d) }
   if gfx.world_box_visible(ORIGIN+float(PAD[0]),FLOOR+0.06,float(PAD[1]),PAD_R+1.0,0.08,PAD_R+1.0) { _far_field_kept(d) }
   if gfx.world_box_visible(ORIGIN+float(SIGHT[0]),FLOOR+1.9,float(SIGHT[1])+4.0,3.2,2.1,4.8) { _draw_sight(d) }
   if d["active"] { tour.draw(ORIGIN,FLOOR) }
   solid.flush()
}

;; ---- HUD ---------------------------------------------------------------------
;; [what to do, what you are looking at, meter 0..1 or -1]
fn _hint(dict d,int i) list {
   def bool done=_done(d,i)
   if i==0 {
      return [done ? "Gone. It still exists, just not at your W." : "Walk along the road to a gold line",
         "The road is the fourth direction. You see one slice of a 4D cube.",abs(float(d["w"]))/2.0]
   }
   if i==1 {
      return [done ? "That ring has 63 tiles. On a flat floor it has 19." : (bool(d["walking"]) ? "Keep walking to the gold ring" : "Step into the middle"),
         "Space grows as you go, so far more waits ahead than fits.",float(d["ring"])/float(GOAL_RING)]
   }
   return [done ? "One square, at four distances" : (float(d["aim"])>0.94 ? "Now turn to face the bars" : "Stand in the red ring"),
      "Four loose bars. They meet from one spot only.",float(d["aim"])]
}

fn _center(int font,str text,f64 x,f64 y,any ink) { _=gfx.draw_text(font,text,x-float(gfx.measure_text_fast(font,text)[0])*0.5,y,ink) }

fn _light(list t) list { return [0.4+0.6*float(t[0]),0.4+0.6*float(t[1]),0.4+0.6*float(t[2]),1.0] }

fn _labels(dict d,int font,list vp,f64 w,f64 h,f64 u) {
   if vp.len<18 { return }
   def f64 tall=gfx.font_line_height(font)
   for i in range(3) {
      if i==int(d["near"]) { continue }
      def list p=_spot(i)
      def xy=gizmo.project_point(vp,w,h,ORIGIN+float(p[0]),FLOOR+(i==1 ? 3.0 : 4.8),float(p[1]))
      if !is_list(xy) || xy.len<2 { continue }
      def f64 x=float(xy[0]),y=float(xy[1]),wide=float(gfx.measure_text_fast(font,_name(i))[0])
      if x<0.0 || x>w || y<135.0*u || y>h { continue }
      shell.card(x-wide*0.5-9.0*u,y-tall-3.0*u,wide+18.0*u,tall+6.0*u,6.0*u)
      _center(font,_name(i),x,y-tall,_light(_ink(d,i)))
   }
}

fn hud(dict state,int f,int g,f64 w,f64 h,bool free,any vp) {
   if !is_dict(state.get("spaces",0)) { return }
   def dict d=state["spaces"]
   if !bool(d["active"]) { return }
   def f64 row=gfx.font_line_height(f),u=row/18.0,tall=gfx.font_line_height(g),mid=w*0.5
   if !free && is_list(vp) { _labels(d,f,vp,w,h,u) }
   ;; One card under the compass: the place you are at, what to do, how far along.
   def int near=int(d["near"])
   def list hint=near<0 ? [int(d["count"])==3 ? "All three puzzles solved" : "Follow a coloured path","",-1.0] : _hint(d,near)
   if near<0 && tour.goal()>=0 && int(d["count"])<3 { hint[0]="Follow the gold guide to "+_name(tour.goal()) }
   def list t=near<0 ? [0.9,0.9,0.95] : _ink(d,near)
   def list edge=[t[0],t[1],t[2],1.0]
   def str title=near<0 ? "Spaces" : _name(near),act=to_str(hint[0]),why=to_str(hint[1])
   def f64 bar=float(hint[2])
   mut f64 wide=float(gfx.measure_text_fast(g,title)[0])
   for line in [act,why] { def f64 n=float(gfx.measure_text_fast(f,line)[0]) if n>wide { wide=n } }
   def f64 tallness=tall+row+(why.len>0 ? row+4.0*u : 0.0)+(bar>=0.0 ? 14.0*u : 0.0)+37.0*u,top=40.0*u,left=mid-wide*0.5-20.0*u
   shell.card(left,top,wide+40.0*u,tallness,10.0*u)
   ;; Three beads: what there is to solve, and what is solved.
   for i in range(3) {
      def list ink=_ink(d,i)
      def f64 size=(_done(d,i) ? 5.0 : 3.0)*u
      _=gfx.draw_rect_rounded_sdf(mid+(float(i)-1.0)*16.0*u-size,top+12.0*u-size,2.0*size,2.0*size,size,[ink[0],ink[1],ink[2],1.0])
   }
   mut f64 y=top+22.0*u
   _center(g,title,mid,y,gui.theme_color("text"))
   y+=tall+3.0*u
   _center(f,act,mid,y,_light(t))
   y+=row+4.0*u
   if why.len>0 { _center(f,why,mid,y,gui.theme_color("text_dim")) y+=row+4.0*u }
   if bar>=0.0 {
      def f64 full=220.0*u
      _=gfx.draw_rect_rounded_sdf(mid-full*0.5,y+2.0*u,full,5.0*u,2.5*u,[1.0,1.0,1.0,0.14])
      _=gfx.draw_rect_rounded_sdf(mid-full*0.5,y+2.0*u,full*_clamp(bar,0.03,1.0),5.0*u,2.5*u,edge)
   }
   if float(d["flash"])>0.0 {
      def list t=_gold()
      _center(g,int(d["count"])==3 ? "All solved in "+str.to_fixed(float(d["finish"]),0)+" s" : _name(int(d["flash_of"]))+" solved",
         mid,top+tallness+14.0*u,[t[0],t[1],t[2],_clamp(float(d["flash"]),0.0,1.0)])
   }
}
