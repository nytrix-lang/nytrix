;; geometry.mannequin constructs the fifteen parts in these joint frames.
;; The bind origins, basis and lengths below are in metres. Only the
;; matrices change during play. All three figures share one indexed mesh set.
module core.os.render.viewer.engine.world.parts.mannequin(meshes,draw,draw_head,release)
use core
use core.os.render.viewer.base.shared.utils as render_utils
use core.math (sqrt,abs)
use core.math.physics.bvh (low,high)
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.graphics.geometry.vector as vec

;; Node order is part of the asset. A loader may submit primitives in
;; material order, so bind by node and reject an incomplete rig as a unit.
fn meshes(dict group) list {
   def parts=group.get("parts",[])
   if parts.len!=15 { return [] }
   mut list rig=[]
   for i in range(15) {
      for part in parts {
         if int(part.get("node_idx",-1))==i && is_dict(part.get("mesh",0)) {
            rig=rig.append(part["mesh"])
            break
         }
      }
      if rig.len!=i+1 { return [] }
   }
   rig
}

;; Recoloured copies of a rig, one per paint: [key, colour, rig, slabs].
;; A copy shares the original's GPU buffers and only swaps the material
;; slab, so it is made once the original's buffers exist (its first draw)
;; and dropped, with its slabs, before the original is destroyed.
mut list _paints=[]

fn release() {
   "Free the recoloured rigs' slabs; call before the source rig is destroyed."
   for e in _paints { for slab in e[3] { free(slab) } }
   _paints=[]
}

fn _pack(list c) int {
   def r=int(high(0.0,low(1.0,float(c[0])))*255.0+0.5)
   def g=int(high(0.0,low(1.0,float(c[1])))*255.0+0.5)
   def b=int(high(0.0,low(1.0,float(c[2])))*255.0+0.5)
   r | (g<<8) | (b<<16) | (255<<24)
}

;; The rig in `paint` (linear RGB); the eyes keep their own material.
fn _painted(list rig,list paint) list {
   if paint.len<3 { return rig }
   def int c=_pack(paint)
   if c==int(rig[0].get("base_color_u32",0)) { return rig }
   def int key=int(rig[0].get("material_slab",0))
   for e in _paints { if int(e[0])==key && int(e[1])==c { return e[2] } }
   for m in rig { if !m.contains("gpu_draw_slab") { return rig } }
   mut list out=[]
   mut list slabs=[]
   for i in range(rig.len) {
      def m=rig[i]
      if i==2 { out=out.append(m) continue }
      def slab=render_utils.pack_material_slab({"base_color_u32":c,"material_u32":int(m.get("material_u32",0x0000ff00)),
            "tex_id":int(m.get("tex_id",-1)),"vc_mode":int(m.get("vc_mode",0))})
      if !slab { for s in slabs { free(s) } return rig }
      slabs=slabs.append(slab)
      def copy=clone(m)
      copy["material_slab"]=slab
      copy["base_color_u32"]=c
      out=out.append(copy)
   }
   _paints=_paints.append([key,c,out,slabs])
   out
}

;; Local X faces forward and Y runs from the proximal to the distal
;; joint. Choose a perpendicular even when a punch points straight ahead.
fn _frame(list p,list axis,list facing,f64 radius,f64 length) list {
   def y=vec.vdot(axis,axis)>1e-10 ? vec.vunit(axis) : [0.0,1.0,0.0]
   mut z=vec.vcross(facing,y)
   if vec.vdot(z,z)<1e-8 {
      z=vec.vcross(abs(float(y[1]))<0.9 ? [0.0,1.0,0.0] : [1.0,0.0,0.0],y)
   }
   z=vec.vunit(z)
   def x=vec.vcross(y,z)
   def m=matrix.mat4_identity()
   for k in range(3) {
      m[2+k]=float(x[k])*radius
      m[6+k]=float(y[k])*length
      m[10+k]=float(z[k])*radius
      m[14+k]=float(p[k])
   }
   m
}

fn _place(list rig,int slot,list world,list local) {
   gfx.set_model_matrix(matrix.mat4_mul(world,local))
   gfx.draw_mesh(rig[slot])
}

fn _bone(list rig,int slot,list world,list a,list b,list f,f64 s,f64 rest) {
   def d=vec.vsub(b,a)
   def f64 len=sqrt(vec.vdot(d,d))
   if len<0.0001 { return }
   _place(rig,slot,world,_frame(a,d,f,s,len/rest))
}

fn draw_head(list rig,list world,list neck,list axis,list facing,f64 scale) {
   "Draw only the two rigid head pieces in the supplied neck frame."
   if rig.len!=15 { return }
   _place(rig,1,world,_frame(neck,axis,facing,scale,scale))
   gfx.draw_mesh(rig[2])
}

fn draw(list source,list world,list pelvis,list top,list head,list f,list up,f64 scale,
   list shl,list shr,list el,list er,list wl,list wr,list hl,list hr,list kl,list kr,list fl,list fr,list paint=[]) {
   def f64 x=float(pelvis[0]),y=float(pelvis[1]),z=float(pelvis[2])
   if !gfx.world_box_visible(x,y,z,1.55,1.55,1.55) { return }
   gfx.set_unlit(false)
   def rig=_painted(source,paint)
   _bone(rig,0,world,pelvis,top,f,scale,0.534846)
   draw_head(rig,world,top,vec.vsub(head,top),f,scale)
   ;; Use the shoulder line for forearm roll. A punch passes through
   ;; the facing direction, where a forward-based wrist frame flips.
   def across=vec.vsub(shl,shr)
   for side in [[3,shl,el,wl,hl,kl,fl],[9,shr,er,wr,hr,kr,fr]] {
      def int i=int(side[0])
      def shoulder=side[1],elbow=side[2],wrist=side[3]
      def hip=side[4],knee=side[5],sole=side[6]
      def ankle=vec.vmad(sole,up,0.1347*scale)
      _bone(rig,i,world,shoulder,elbow,f,scale,0.30340)
      def forearm=vec.vsub(wrist,elbow)
      def palm=vec.vcross(forearm,across)
      _bone(rig,i+1,world,elbow,wrist,palm,scale,0.26975)
      if vec.vdot(forearm,forearm)>1e-8 {
         _place(rig,i+2,world,_frame(wrist,forearm,palm,scale,scale))
      }
      _bone(rig,i+3,world,hip,knee,f,scale,0.42572)
      _bone(rig,i+4,world,knee,ankle,f,scale,0.40197)
      _place(rig,i+5,world,_frame(sole,up,f,scale,scale))
   }
   gfx.set_model_matrix(world)
   gfx.set_unlit(true)
}
