;; Bounded diagnostic stream. One immediate draw, no per-line objects.
module core.os.render.viewer.engine.world.parts.colliders(draw,pack)
use core
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.math.physics.storage as st
use core.math.physics.broadphase as db
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.sdf as sdf
use core.math.physics.manifold as patch

def int limit=16384

fn _line(ptr p,int n,f64 x,f64 y,f64 z,f64 u,f64 v,f64 t,int color) int {
   if n>=limit { return limit }
   def a=p+n*128
   store32_f32(a,x,0) store32_f32(a,y,4) store32_f32(a,z,8)
   store32_f32(a,u,64) store32_f32(a,v,68) store32_f32(a,t,72)
   store32(a,color,20) store32(a,color,84)
   n+1
}

fn _bounds(ptr p,int n,ptr tree,int a,int color) int {
   mut i=0
   mut next=n
   while i<8 {
      def x=read_f(tree,a+((i & 1)==0 ? 0 : 3))
      def y=read_f(tree,a+1+((i & 2)==0 ? 0 : 3))
      def z=read_f(tree,a+2+((i & 4)==0 ? 0 : 3))
      if (i & 1)==0 { next=_line(p,next,x,y,z,read_f(tree,a+3),y,z,color) }
      if (i & 2)==0 { next=_line(p,next,x,y,z,x,read_f(tree,a+4),z,color) }
      if (i & 4)==0 { next=_line(p,next,x,y,z,x,y,read_f(tree,a+5),color) }
      i+=1
   }
   next
}

fn pack(ptr w,ptr p,bool detailed) int {
   def int awake=gui.theme_color_u32("ok")
   def int asleep=gui.theme_color_u32("text_dim")
   def int active=gui.theme_color_u32("accent")
   def int samples=gui.theme_color_u32("accent",0.6)
   def int joint=gui.theme_color_u32("text")
   def int contact=gui.theme_color_u32("danger")
   def int static_geometry=gui.theme_color_u32("warn")
   mut n=0
   mut i=1
   while i<=st.body_count(w) && n<limit {
      def a=st.body(i)
      def x,y,z=read_f(w,a),read_f(w,a+1),read_f(w,a+2)
      if detailed && read_f(st.layer(w),db.offset(i)+11)>0.0 {
         n=_bounds(p,n,st.layer(w),db.offset(i),awake)
      } else {
         def q=st.scratch(w)
         mut k=0
         while k<3 {
            write_f(q,k,read_f(w,a+k)-read_f(w,a+7+k))
            write_f(q,k+3,read_f(w,a+k)+read_f(w,a+7+k))
            k+=1
         }
         n=_bounds(p,n,q,0,read_f(w,a+14)>0.0 ? asleep : active)
      }
      def field=st.shape(w,a)
      if detailed && field {
         mut k=0
         while k<sdf.surface_count(field) && n<limit {
            def u,v,t=x+sdf.surface(field,k,0),y+sdf.surface(field,k,1),z+sdf.surface(field,k,2)
            n=_line(p,n,u,v,t,u,v+0.012,t,samples)
            k+=4
         }
      }
      i+=1
   }
   i=0
   while i<st.joint_count(w) && n<limit {
      def j=st.joint(w,i)
      def a,b=st.resolve(w,int(read_f(w,j))),st.resolve(w,int(read_f(w,j+1)))
      n=_line(p,n,read_f(w,a),read_f(w,a+1),read_f(w,a+2),read_f(w,b),read_f(w,b+1),read_f(w,b+2),joint)
      i+=1
   }
   i=0
   while i<st.contact_count(w) && n<limit {
      def j=st.contact(w,i)
      def a=int(read_f(w,j))
      def x,y,z=read_f(w,a),read_f(w,a+1),read_f(w,a+2)
      if patch.point_count(w,j)>0 {
         mut k=0
         while k<patch.point_count(w,j) {
            def u,v,t=patch.contact_point(w,j,k,0),patch.contact_point(w,j,k,1),patch.contact_point(w,j,k,2)
            n=_line(p,n,u,v,t,u+read_f(w,j+2)*0.13,v+read_f(w,j+3)*0.13,t+read_f(w,j+4)*0.13,contact)
            k+=1
         }
      } else {
         n=_line(p,n,x,y,z,x+read_f(w,j+2)*0.4,y+read_f(w,j+3)*0.4,z+read_f(w,j+4)*0.4,contact)
      }
      i+=1
   }
   def tree=st.geometry(w)
   if detailed && tree {
      mut k=tri.BVH_ROOT
      def end=int(read_f(tree,k+8))
      def skip=int(high(1.0,float(tri.nodes(tree))*6.0/high(1.0,float(limit-n))))
      mut leaf=0
      while k<end && n<limit {
         if read_f(tree,k+7)>0.0 {
            if leaf%skip==0 { n=_bounds(p,n,tree,k,static_geometry) }
            leaf+=1
         }
         k+=tri.stride
      }
   }
   n
}

fn draw(dict state) {
   def ptr w=state.get("world",0)
   if !w || !state.get("debug",0) { return }
   mut ptr p=state.get("lines",0)
   if !p {
      p=malloc(limit*128)
      if !p { return }
      memset(p,0,limit*128)
      state["lines"]=p
   }
   def n=pack(w,p,int(state.get("debug"))==2)
   gfx.set_unlit(true)
   gfx.draw_lines_raw(p,n,1.0)
   gfx.set_unlit(false)
}
