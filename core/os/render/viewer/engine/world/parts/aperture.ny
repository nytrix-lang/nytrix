;; A portal frame is [origin, outward normal, right]. The third axis
;; (normal cross right) need not be vertical. All inputs are scene metres.
module core.os.render.viewer.engine.world.parts.aperture(handoff,intersect,valid,point,direction,link,frame,rect,clip)
use core
use core.math (abs,min,max,sin,cos)
use core.math.float (is_nan,is_inf)
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.viewer.graphics.geometry.vector as v

fn valid(any g) bool {
   if !is_list(g) || g.len!=3 { return false }
   for axis in g {
      if !is_list(axis) || axis.len!=3 { return false }
      for x in axis { if (!is_int(x) && !is_float(x)) || is_nan(float(x)) || is_inf(float(x)) { return false } }
   }
   abs(v.vdot(g[1],g[1])-1.0)<0.001 && abs(v.vdot(g[2],g[2])-1.0)<0.001 && abs(v.vdot(g[1],g[2]))<0.001
}

fn direction(list src,list dst,list a) list {
   def up=v.vcross(src[1],src[2])
   v.vmad(v.vmad(v.vscale(dst[1],-v.vdot(a,src[1])),dst[2],-v.vdot(a,src[2])),
      v.vcross(dst[1],dst[2]),v.vdot(a,up))
}

;; The same rigid mapping as a matrix, for whole meshes.
fn link(list src,list dst) list {
   def out=m.mat4_identity()
   def x=direction(src,dst,[1.0,0.0,0.0]),y=direction(src,dst,[0.0,1.0,0.0]),z=direction(src,dst,[0.0,0.0,1.0]),o=point(src,dst,[0.0,0.0,0.0])
   for k in range(3) { out[2+k]=x[k] out[6+k]=y[k] out[10+k]=z[k] out[14+k]=o[k] }
   out
}

fn point(list src,list dst,list a) list {
   v.vadd(dst[0],direction(src,dst,v.vsub(a,src[0])))
}

;; Closest entry, measured along a unit shot ray. The wall collision
;; sphere reaches the supporting face slightly before the centre ray.
fn intersect(list links,list origin,list dir,f64 limit) list {
   ;; Keep the plane and edge tests scalar. A missed gate needs neither
   ;; an intersection vector nor a cross product allocated for it.
   def f64 ox=float(origin[0]),oy=float(origin[1]),oz=float(origin[2])
   def f64 vx=float(dir[0]),vy=float(dir[1]),vz=float(dir[2])
   mut f64 best=limit
   mut int closest= -1,i=0
   while i<links.len {
      def link=links[i],g=link[0],n=g[1],c=g[0]
      i+=1
      def f64 nx=float(n[0]),ny=float(n[1]),nz=float(n[2])
      def f64 speed=vx*nx+vy*ny+vz*nz
      if abs(speed)<0.00001 { continue }
      def f64 cx=float(c[0])-ox,cy=float(c[1])-oy,cz=float(c[2])-oz
      def f64 t=(cx*nx+cy*ny+cz*nz)/speed
      if t<0.0001 || t>best { continue }
      def axis=g[2]
      def f64 rx=float(axis[0]),ry=float(axis[1]),rz=float(axis[2])
      def f64 dx=t*vx-cx,dy=t*vy-cy,dz=t*vz-cz
      def f64 x=dx*rx+dy*ry+dz*rz
      def f64 y=dx*(ny*rz-nz*ry)+dy*(nz*rx-nx*rz)+dz*(nx*ry-ny*rx)
      if link[2]=="" {
         if x*x/(0.565*0.565)+y*y/(1.025*1.025)>1.0 { continue }
      } else {
         def f64 rise=max(0.0,y-2.0)
         if y<0.0 || x*x+rise*rise>1.05*1.05 { continue }
      }
      closest=i-1 best=t
   }
   if closest<0 { return [] }
   [links[closest],best,[ox+vx*best,oy+vy*best,oz+vz*best]]
}

fn frame(list g) list {
   def out=m.mat4_identity(),up=v.vcross(g[1],g[2])
   for k in range(3) {
      out[2+k]=g[2][k] out[6+k]=up[k] out[10+k]=g[1][k] out[14+k]=g[0][k]
   }
   out
}

;; Conservative screen bounds. A near-plane straddle can cover the whole
;; screen, even if none of its corners project inside the viewport.
fn rect(list clip,bool arch,int width,int height) list {
   def f64 r=arch ? 1.12 : 0.58,lo=arch ? -0.12 : -1.04,hi=arch ? 3.12 : 1.04
   mut f64 x0=1.0,x1= -1.0,y0=1.0,y1= -1.0
   mut int front=0,left=0,right=0,above=0,below=0
   for i in range(4) {
      def f64 x=i%2==0 ? -r : r,y=i<2 ? lo : hi
      def f64 w=clip[5]*x+clip[9]*y+clip[17]
      def f64 u=clip[2]*x+clip[6]*y+clip[14],t=clip[3]*x+clip[7]*y+clip[15]
      if u< -w { left+=1 }
      if u>w { right+=1 }
      if t< -w { below+=1 }
      if t>w { above+=1 }
      if w<=0.000001 { continue }
      front+=1
      x0=min(x0,u/w) x1=max(x1,u/w) y0=min(y0,t/w) y1=max(y1,t/w)
   }
   if front==0 || left==4 || right==4 || above==4 || below==4 { return [] }
   if front<4 { return [0,0,width,height] }
   def int l=max(0,int((1.0+x0)*0.5*width)-2),t=max(0,int((1.0-y1)*0.5*height)-2)
   def int w=min(width,int((1.0+x1)*0.5*width)+3)-l,h=min(height,int((1.0-y0)*0.5*height)+3)-t
   if w<7 || h<7 || w*h<144 { return [] }
   [l,t,w,h]
}

;; Vulkan depth runs from zero to w. Make the exit plane z=0 while
;; retaining the far corner furthest inside the visible half-space.
;; Rows x,y,w are untouched, including an off-axis or jittered projection.
;; With the eye closer to the plane than the near distance the ordinary near
;; plane already starts behind it: an oblique one through the eye has no depth.
fn clip(list p,list view,list origin,list normal) list {
   def c=m.mat4_mul_vec4(view,[origin[0],origin[1],origin[2],1.0])
   def n=m.mat4_mul_vec4(view,[normal[0],normal[1],normal[2],0.0])
   def f64 d= -float(n[0])*c[0]-float(n[1])*c[1]-float(n[2])*c[2]
   if float(p[5])*float(p[5])+float(p[9])*float(p[9])+float(p[13])*float(p[13])>0.0000001 && abs(float(p[12]))>0.0000001 &&
   d> -1.6*abs(float(p[16])/float(p[12])) { return p.clone() }
   def q=m.mat4_mul_vec4(m.mat4_inverse(p),[n[0]<0.0 ? -1.0 : 1.0,n[1]<0.0 ? -1.0 : 1.0,1.0,1.0])
   def f64 extent=float(n[0])*q[0]+float(n[1])*q[1]+float(n[2])*q[2]+d*float(q[3])
   if extent<=0.000001 { return [] }
   def out=m.mat4_identity()
   for k in range(2,18) { out[k]=p[k] }
   out[4]=float(n[0])/extent out[8]=float(n[1])/extent out[12]=float(n[2])/extent out[16]=d/extent
   out
}

;; The job is local to the receiver and moves as a single transaction.
;; The sword springs are offsets in world axes. Turn them with the body,
;; rebasing their timestamps onto the destination simulation clock.
fn handoff(dict src,dict dst,f64 turn) {
   for key in ["job","work","handle","reload","cycle","jolt","jolt_v","recoil_phase",
      "katana","katana_kind","katana_len","katana_hit","katana_swish","katana_stop",
      "melee_charge","charging","heavy","fire_held"] {
      if src.contains(key) { _=dict_set(dst,key,src.get(key,0)) }
      elif dst.contains(key) { _=dst.remove(key) }
   }
   src["job"]={} src["reload"]=0.0 src["work"]=0.0 src["handle"]=0.0
   dst["cues"]=[]
   def f64 angle=turn*0.017453292519943295,c=cos(angle),s=sin(angle)
   for key in ["kat_x","kat_v","kat_a","kat_w","kat_up"] {
      def vec=src.get(key,[])
      if vec.len==3 { _=dict_set(dst,key,[float(vec[0])*c-float(vec[2])*s,vec[1],float(vec[0])*s+float(vec[2])*c]) }
      elif dst.contains(key) { _=dst.remove(key) }
   }
   dst["kat_seen"]=float(dst.get("lab_time",0.0))-(float(src.get("lab_time",0.0))-float(src.get("kat_seen",-1.0)))
}
