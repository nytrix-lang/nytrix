;; Hanging ropes on the proving ground. Jump into one with Space held to
;; grab it, swing on the grapple line physics, let go of Space to fly off.
;; The map draws the beams they hang from; this module owns where they are
;; and draws the ropes themselves, straight down or out to the hands.
;; The debug lab carries the same stations on its course slab
;; (plan.MOVES_DX/DZ): `use_scene("lab")` moves every list there.
module core.os.render.viewer.engine.world.ropes(anchors,draw,ladders,zips,poles,use_scene,release,bar,trolley,ZIP_BAR,ZIP_BAR_W)
use core
use core.os.render.viewer.engine.world.plan as plan
use core.math (sqrt)
use core.os.render.viewer.engine.world.solid as solid

;; [x, top y, z, bottom y]. Filled on first use: a module-level list literal
;; can read back empty on the AOT route.
mut list _all=[]
mut list _ladders=[]
mut list _zips=[]
mut list _poles=[]
;; Where each zipline trolley sits along its cable (0 top, 1 bottom).
mut list _trolley=[]
mut bool _lab=false

fn use_scene(str name) {
   "Pick the fixtures for a scene: \"lab\" for museum:lab, anything else the park."
   ;; A linked view can switch scenes twice in one frame. Preserve
   ;; the Lab fixtures and trolley positions while the island is drawn.
   _lab=name=="lab"
}

fn release() {
   "Reset the course for the next play session."
   _all=[] _ladders=[] _zips=[] _poles=[] _trolley=[] _lab=false
}

;; Each fixture exists twice, once in the yard and once in the move
;; course. Only the horizontal coordinates change between the two.
fn _lab_rows(list row,int x,int z,int x2= -1,int z2= -1) list {
   mut list course=[]
   for k in range(row.len) {
      mut f64 v=float(row[k])
      if k==x || k==x2 { v+=plan.MOVES_DX }
      if k==z || k==z2 { v+=plan.MOVES_DZ }
      course=course.append(v)
   }
   [course,row]
}

fn anchors() list {
   "Every rope as [x, top, z, bottom], scene metres."
   if _lab && _all.len==0 {
      for x in [70.6,73.4] { _all=_all.extend(_lab_rows([x,7.0,-6.0,2.2],0,2)) }
   }
   _lab ? _all : []
}

;; Ladders as [face x, face z, bottom, top, out x, out z]: the face centre
;; on the wall, the floor and the top it reaches, and the outward normal the
;; climber stands along. The map builds the rails and rungs (design._yard).
fn ladders() list {
   "Every ladder as [x, z, bottom, top, nx, nz], scene metres."
   if _lab && _ladders.len==0 {
      ;; The yard lookout's (lab only).
      _ladders=_lab_rows([69.2,-17.0,0.1,4.6,1.0,0.0],0,1)
   }
   _lab ? _ladders : []
}

;; Ziplines as [high x, y, z, low x, y, z]: the cable from a mast on the
;; yard lookout down to a post at the west end of the yard (design._yard).
fn zips() list {
   "Every zipline cable as [x0, y0, z0, x1, y1, z1], high end first, scene metres."
   if _lab && _zips.len==0 { _zips=_lab_rows([69.0,6.7,-17.5,45.6,3.0,-17.5],0,2,3,5) }
   _lab ? _zips : []
}

;; Climbing poles as [x, z, bottom, top]: steel posts on the proving ground
;; (design._proving). Jump or walk into one to grab it from any side.
fn poles() list {
   "Every climbing pole as [x, z, bottom, top], scene metres."
   if _lab && _poles.len==0 {
      for x in [45.0,47.8,50.6] { _poles=_poles.extend(_lab_rows([x,-6.0,0.1,6.1],0,1)) }
   }
   _lab ? _poles : []
}

fn draw(dict b) {
   "A straight hanging rope, or a taut line to the hands of a player on it."
   def int held=int(b.get("rope_index",-1))
   def list tone=[0.55,0.42,0.26,1.0]
   def list all=anchors()
   for i in range(all.len) {
      def r=all[i]
      def top=[float(r[0]),float(r[1]),float(r[2])]
      if i==held && b.get("on_rope",false) {
         ;; The body hangs behind the rope (traversal.rope_point): the line
         ;; runs 0.2 m in front of it, through the hands and down to the rope's end.
         def f64 a=float(b["yaw"])*0.01745329252
         def hands=[float(b["x"])+0.2*sin(a),float(b["y"])+1.95,float(b["z"])-0.2*cos(a)]
         solid.line(top,hands,tone,0.022)
         solid.line(hands,[float(hands[0]),float(r[3]),float(hands[2])],tone,0.022)
      } else {
         solid.line(top,[float(r[0]),float(r[3]),float(r[2])],tone,0.022)
      }
   }
   ;; Zipline cables, steel, each with its trolley: parked where it was let
   ;; go (the top at first), or rolling with the rider's hands on its bar.
   def list steel=[0.30,0.32,0.34,1.0]
   def list cables=zips()
   for i in range(cables.len) {
      def c=cables[i]
      solid.line([c[0],c[1],c[2]],[c[3],c[4],c[5]],steel,0.018)
      while _trolley.len<=i { _trolley=_trolley.append(0.04) }
      if b.get("on_zip",false) && int(b.get("zip_index",-1))==i { _trolley[i]=float(b.get("zip_t",0.04)) }
      trolley(c,float(_trolley[i]))
   }
}

;; The bar the hands hold hangs ZIP_BAR under the cable, ZIP_BAR_W wide
;; across it; traversal.zipline puts the hands on it.
def f64 ZIP_BAR=0.13
def f64 ZIP_BAR_W=0.46

fn bar(list c,f64 t) list {
   "The middle of a zipline trolley's hand bar at t along cable c, and its across axis: [x, y, z, ax, az]."
   def f64 dx=float(c[3])-float(c[0]),dy=float(c[4])-float(c[1]),dz=float(c[5])-float(c[2])
   def f64 h=sqrt(dx*dx+dz*dz)
   def f64 ax= -dz/(h>0.0001 ? h : 1.0),az=dx/(h>0.0001 ? h : 1.0)
   [float(c[0])+dx*t,float(c[1])+dy*t-ZIP_BAR,float(c[2])+dz*t,ax,az]
}

fn trolley(list c,f64 t) {
   "A zipline trolley at t along cable c: the wheel housing on the cable, two straps and the hand bar."
   def f64 dx=float(c[3])-float(c[0]),dy=float(c[4])-float(c[1]),dz=float(c[5])-float(c[2])
   def f64 n=sqrt(dx*dx+dy*dy+dz*dz)
   if n<0.01 { return }
   def along=[dx/n,dy/n,dz/n]
   def p=bar(c,t)
   def f64 ax=float(p[3]),az=float(p[4])
   def top=[float(c[0])+dx*t,float(c[1])+dy*t+0.015,float(c[2])+dz*t]
   def list body_tone=[0.62,0.20,0.10,1.0],dark=[0.12,0.12,0.13,1.0]
   solid.box(top,[ax,0.0,az],[0.0,1.0,0.0],along,0.05,0.07,0.20,body_tone)
   def f64 w=ZIP_BAR_W*0.5
   def l=[float(p[0])+ax*w,float(p[1]),float(p[2])+az*w],r=[float(p[0])-ax*w,float(p[1]),float(p[2])-az*w]
   solid.line([float(top[0]),float(top[1])-0.03,float(top[2])],l,dark,0.014)
   solid.line([float(top[0]),float(top[1])-0.03,float(top[2])],r,dark,0.014)
   solid.line(l,r,dark,0.030)
}
