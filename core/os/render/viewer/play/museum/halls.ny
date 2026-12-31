;; The walls of the lab's open-topped halls. plan.rooms() says where they
;; stand and where their doors are; the renderer reads the same table to skip
;; what a wall hides (graphics/visibility/rooms.ny), so the two always agree.
;; The Effects hall has a roof and builds itself (effectshall.ny).
module core.os.render.viewer.play.museum.halls(install)
use core
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.play.museum.exhibition as exhibition

def f64 THICK=0.22

;; Longest stretch of wall between two piers.
def f64 BAY=4.9

fn _put(dict r,bool along,f64 a,f64 y,f64 at,f64 long,f64 tall,f64 deep,str finish,bool solid=true) {
   ;; `a` runs along the wall and `at` is where the wall stands across it.
   def dict o={"name":"Gallery / Walls","primitive":"box","material":finish,
      "translation":along ? [a,y,at] : [at,y,a],"scale":along ? [long,tall,deep] : [deep,tall,long]}
   if !solid { o["extras"]={"collide":false} }
   def list items=r["objects"]
   r["objects"]=items.append(o)
}

fn _run(dict r,bool along,f64 at,f64 from,f64 to,f64 tall,str glow) {
   ;; One unbroken stretch: foot, panel, piers and coping.
   def f64 long=to-from,mid=(from+to)*0.5
   if long<0.3 { return }
   _put(r,along,mid,0.175,at,long,0.33,THICK+0.10,"hall_wall")
   _put(r,along,mid,0.34+(tall-0.46)*0.5,at,long,tall-0.46,THICK,"hall_skin")
   _put(r,along,mid,tall-0.06,at,long+0.10,0.12,THICK+0.18,"hall_wall")
   _put(r,along,mid,tall-0.15,at,long-0.08,0.035,THICK+0.03,glow,false)
   def int n=int(long/BAY)+1
   for i in range(n+1) {
      def f64 a=from+0.13+(long-0.26)*float(i)/float(n)
      ;; Wider than the end of the wall by 2 cm: flush with the foot, the two
      ;; end faces fought over the same pixels.
      _put(r,along,a,(tall-0.12)*0.5,at,0.30,tall-0.12,THICK+0.14,"hall_skin")
   }
}

fn _side(dict r,bool along,f64 at,f64 from,f64 to,list holes,f64 tall,str glow) {
   ;; Holes are [from, to, top], in order. One as tall as the wall is a gap.
   mut f64 a=from
   for hole in holes {
      def f64 b=float(hole[0]),c=float(hole[1]),top=float(hole[2])
      _run(r,along,at,a,b,tall,glow)
      if top<tall-0.3 {
         ;; The light owns the underside. Recess the lintel into the cap
         ;; and overlap the trim ends inside the piers.
         _put(r,along,(b+c)*0.5,(top+tall-0.08)*0.5,at,c-b,tall-0.12-top,THICK,"hall_wall")
         _put(r,along,(b+c)*0.5,tall-0.06,at,c-b,0.12,THICK+0.14,"hall_wall")
         _put(r,along,(b+c)*0.5,top+0.02,at,c-b+0.04,0.04,THICK+0.04,glow,false)
         for e in [b-0.03,c+0.03] { _put(r,along,float(e),top*0.5,at,0.05,top-0.04,THICK+0.16,glow,false) }
      }
      a=c
   }
   _run(r,along,at,a,to,tall,glow)
}

fn _holes(list doors,f64 axis,f64 at) list {
   mut list out=[]
   for d in doors {
      def f64 off=float(d[1])-at
      if float(d[0])==axis && off<0.6 && off> -0.6 { out=out.append([float(d[2]),float(d[3]),float(d[4])]) }
   }
   out
}

fn _name(dict r,str words,f64 x,f64 y,f64 z,f64 height,f64 width,int way) {
   ;; way: 1 faces +z, -1 faces -z, 2 faces +x, -2 faces -x.
   exhibition.label(r,words,[x,y,z],height,way== -1,width)
   def o=r["objects"][r["objects"].len-1]
   o["material"]="hall_ink"
   if way==2 { o["rotation"]=[0.0,0.7071067812,0.0,0.7071067812] }
   if way== -2 { o["rotation"]=[0.0,-0.7071067812,0.0,0.7071067812] }
}

fn install(dict r) {
   "Author the walls round the rendering gallery and the live simulations."
   def list all=plan.rooms()
   ;; The gallery. Three of its backdrops already close most of the north side.
   def list g=all[1]
   def f64 gx=float(g[1]),z0=float(g[2]),z1=float(g[3]),gt=plan.GALLERY_TOP
   for run in [[-gx,-8.24],[11.16,13.32],[19.79,gx]] { _run(r,true,z0,float(run[0]),float(run[1]),gt,"hall_a") }
   ;; The way in between two of them: a beam with the name on it.
   _put(r,true,0.985,3.81,z0,6.74,0.78,THICK,"hall_wall")
   _put(r,true,0.985,3.42,z0,6.78,0.04,THICK+0.04,"hall_a",false)
   _name(r,"Rendering gallery",0.985,3.62,z0-THICK*0.5-0.02,0.40,6.0,-1)
   _side(r,true,z1,-gx,gx,_holes(g[6],1.0,z1),gt,"hall_a")
   _side(r,false,gx,z0,z1,_holes(g[6],0.0,gx),gt,"hall_a")
   _side(r,false,-gx,z0,z1,_holes(g[6],0.0,-gx),gt,"hall_a")
   ;; Short lintels have room for a number and a name at walking distance.
   ;; Repeat the number at eye height on the approach side of each jamb.
   for door in g[6] {
      def bool along=float(door[0])==1.0
      def f64 at=float(door[1]),mid=(float(door[2])+float(door[3]))*0.5
      if along && at<0.0 { continue }
      def f64 side=at<0.0 ? -1.0 : 1.0
      def int way=along ? 1 : (side<0.0 ? -2 : 2)
      def f64 face=at+side*(THICK*0.5+0.02)
      _name(r,"02  Gallery",along ? mid : face,3.54,along ? face : mid,0.34,2.72,way)
      def f64 post=float(door[3])+0.82
      _put(r,along,post,1.76,at+side*0.205,1.12,1.82,0.04,"hall_wall",false)
      _put(r,along,post,2.61,at+side*0.23,1.12,0.08,0.02,"hall_a",false)
      def f64 ink=at+side*0.24
      _name(r,"02",along ? post : ink,1.67,along ? ink : post,0.47,0.94,way)
      _name(r,"Gallery",along ? post : ink,1.30,along ? ink : post,0.17,0.96,way)
   }
   ;; The live simulations keep an open front for the crosswalk.
   def list l=all[2]
   def f64 lx0=float(l[0])+0.12,lx1=float(l[1])-0.12,lz0=float(l[2]),lz1=float(l[3])-0.12,lt=float(l[4])
   _side(r,true,lz1,lx0,lx1,[],lt,"hall_c")
   _side(r,false,lx0,lz0,lz1,[],lt,"hall_c") _side(r,false,lx1,lz0,lz1,[],lt,"hall_c")
}
