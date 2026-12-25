;; Hanging ropes on the proving ground. Jump into one with Space held to
;; grab it, swing on the grapple line physics, let go of Space to fly off.
;; The map draws the beams they hang from; this module owns where they are
;; and draws the ropes themselves, straight down or out to the hands.
module core.os.render.viewer.engine.world.ropes(anchors,draw,ladders,zips,poles)
use core
use core.os.render.viewer.engine.world.island as island
use core.math (sqrt)
use core.os.render.viewer.engine.world.solid as solid

;; [x, top y, z, bottom y]. Filled on first use: a module-level list literal
;; can read back empty on the AOT route.
mut list _all=[]

fn anchors() list {
   "Every rope as [x, top, z, bottom], scene metres."
   if _all.len==0 {
      def f64 d=island.DEPTH
      _all=[[70.6,7.0+d,-6.0,2.2+d],[73.4,7.0+d,-6.0,2.2+d]]
   }
   _all
}

;; Ladders as [face x, face z, bottom, top, out x, out z]: the face centre
;; on the wall, the floor and the top it reaches, and the outward normal the
;; climber stands along. The map builds the rails and rungs (design._yard).
mut list _ladders=[]

fn ladders() list {
   "Every ladder as [x, z, bottom, top, nx, nz], scene metres."
   if _ladders.len==0 { _ladders=[[69.2,-17.0,0.1+island.DEPTH,4.6+island.DEPTH,1.0,0.0],[-3.8,-10.1,0.1+island.DEPTH,-0.93,1.0,0.0]] }
   _ladders
}

;; Ziplines as [high x, y, z, low x, y, z]: the cable from a mast on the
;; yard lookout down to a post at the west end of the yard (design._yard).
mut list _zips=[]

fn zips() list {
   "Every zipline cable as [x0, y0, z0, x1, y1, z1], high end first, scene metres."
   if _zips.len==0 { _zips=[[69.0,6.7+island.DEPTH,-17.5,45.6,2.5+island.DEPTH,-17.5]] }
   _zips
}

;; Climbing poles as [x, z, bottom, top]: steel posts on the proving ground
;; (design._proving). Jump or walk into one to grab it from any side.
mut list _poles=[]

fn poles() list {
   "Every climbing pole as [x, z, bottom, top], scene metres."
   if _poles.len==0 {
      def f64 d=island.DEPTH
      _poles=[[45.0,-6.0,0.1+d,6.1+d],[47.8,-6.0,0.1+d,6.1+d],[50.6,-6.0,0.1+d,6.1+d]]
   }
   _poles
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
   ;; Zipline cables, steel, and the handle under the hands of a rider.
   def list steel=[0.30,0.32,0.34,1.0]
   def list cables=zips()
   for i in range(cables.len) {
      def c=cables[i]
      solid.line([c[0],c[1],c[2]],[c[3],c[4],c[5]],steel,0.018)
      if b.get("on_zip",false) && int(b.get("zip_index",-1))==i {
         def f64 x=float(b["x"]),y=float(b["y"])+1.95,z=float(b["z"])
         solid.line([x,y,z],[x,y-0.10,z],[0.12,0.12,0.13,1.0],0.03)
      }
   }
}
