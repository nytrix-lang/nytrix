;; The lab's granular station on the sand bed in the basics (plan.SAND_X/Z): GPU
;; grains (vk/compute/grains, CPU reference core.math.physics.granular) in
;; an open tray with one sphere and one box collider.
;;
;;   (unset)         off: opt-in until a manual GPU run survives
;;   NY_SAND=pour    two nozzles stream grains onto the sphere and the box
;;   NY_SAND=column  a cylinder of grains released at once collapses into a heap
;;   NY_SAND=0       off
;;   NY_GRAINS=N     particle budget, default 32768, clamped to 1024..262144
;;
;; Each run plays SAND_RUN frames and then starts over. Lab scene and
;; Vulkan with a compute-capable graphics queue only; anything else skips
;; the station silently.
module core.os.render.viewer.engine.world.exhibits.sandpit(enabled,draw,release)
use core
use core.common as cmn
use core.str (atoi)
use core.math (sin,cos,sqrt,abs)
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk_pass
use core.os.render.backend.vk.compute.grains as grains
use core.os.render.backend.vk.state (_total_frames)
use core.math.physics.granular as gr
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.exhibits.plan as plan

def f64 RADIUS=0.015
def int SUBSTEPS=6
def f64 CX=plan.SAND_X
def f64 CZ=plan.SAND_Z

;; 0 not tried, 1 running, 2 off or failed.
mut int _state=0
mut str _preset=""
mut int _n=0
mut int _frame=0
mut int _run=0
mut int _last= -1
mut ?ptr _params=0
mut ?ptr _initial=0

fn _tray() list { [CX-4.0,CX+4.0,CZ-4.0,CZ+4.0] }

fn _sphere() list { [CX-1.8,plan.PAD_TOP+0.5,CZ-1.0,0.5] }

fn _box_c() list { [CX+1.8,plan.PAD_TOP+0.3,CZ-1.0] }

fn _box_h() list { [0.4,0.3,0.4] }

;; Off the top centres, so grains split unevenly and roll off one side.
fn _nozzles() list { [[CX-1.75,1.7,CZ-1.05,0.07],[CX+1.65,1.7,CZ-0.85,0.07]] }

fn enabled() bool {
   ;; Opt-in (NY_SAND=pour or column) until a manual run on the real GPU
   ;; survives: the compute pass was only verified on lavapipe, and RDNA4
   ;; ring resets take the desktop down (the meadow's rule, TODO).
   def str v=cmn.env_lower("NY_SAND")
   v=="pour" || v=="column" || v=="1" || v=="on"
}

fn release() {
   grains.release()
   if _params { free(_params) _params=0 }
   if _initial { free(_initial) _initial=0 }
   _state=0 _n=0 _frame=0 _last= -1
}

fn _start() bool {
   _state=2
   if !enabled() || !gfx.vk_available() || !grains.available() { return false }
   _preset=cmn.env_lower("NY_SAND")=="column" ? "column" : "pour"
   mut int n=32768
   def str budget=cmn.env_trim("NY_GRAINS")
   if budget.len>0 { n=atoi(budget) }
   if n<1024 { n=1024 } if n>262144 { n=262144 }
   _n=n
   _params=zalloc(gr.PARAM_BYTES)
   _initial=zalloc(n*gr.STATE_STRIDE)
   if !_params || !_initial { return false }
   gr.params(_params,n,_tray(),_sphere(),_box_c(),_box_h(),plan.PAD_TOP,RADIUS,1.0/(60.0*float(SUBSTEPS)))
   if _preset=="column" {
      _=gr.seed_column(_initial,n,CX,CZ-0.9,plan.PAD_TOP,RADIUS)
      _run=900
   } else {
      def list noz=_nozzles()
      gr.seed_pour(_initial,n,noz,RADIUS,2.0)
      ;; The last grain's spawn frame, then ten seconds to settle.
      _run=int(load32_f32(_initial,(n-1)*16+12))+600
   }
   if !grains.create(_initial,n) { return false }
   print("[sand] station preset="+_preset+" grains="+to_str(n)+" substeps="+to_str(SUBSTEPS)+" run="+to_str(_run))
   _frame=0
   _state=1
   true
}

fn _camera(dict d) {
   def eye=d.get("eye",[]),fw=d.get("forward",[])
   if eye.len!=3 || fw.len!=3 { return }
   def f64 fx=float(fw[0]),fy=float(fw[1]),fz=float(fw[2])
   ;; right = forward x up, up' = right x forward.
   mut f64 rx= -fz,rz=fx
   def f64 rl=sqrt(rx*rx+rz*rz)
   if rl<1e-6 { rx=1.0 rz=0.0 } else { rx/=rl rz/=rl }
   def f64 ux= -rz*fy,uy=rz*fx-rx*fz,uz=rx*fy
   def f64 ul=sqrt(ux*ux+uy*uy+uz*uz)
   store32_f32(_params,rx,32) store32_f32(_params,0.0,36) store32_f32(_params,rz,40)
   if ul>1e-6 { store32_f32(_params,ux/ul,48) store32_f32(_params,uy/ul,52) store32_f32(_params,uz/ul,56) }
}

fn _shade(f64 r,f64 g,f64 b,f64 k) int { solid.pack([r*k,g*k,b*k,1.0]) }

fn _ball(list s) {
   ;; A lit UV sphere, flat shaded per face against a high key light.
   def f64 cx=float(s[0]),cy=float(s[1]),cz=float(s[2]),r=float(s[3])
   def int rings=12,segs=20
   for a in range(rings) {
      def f64 t0=3.14159265*float(a)/float(rings),t1=3.14159265*float(a+1)/float(rings)
      for b in range(segs) {
         def f64 p0=6.2831853*float(b)/float(segs),p1=6.2831853*float(b+1)/float(segs)
         def f64 tm=(t0+t1)*0.5,pm=(p0+p1)*0.5
         def f64 nx=sin(tm)*cos(pm),ny=cos(tm),nz=sin(tm)*sin(pm)
         def f64 lit=nx*0.35+ny*0.85+nz*0.39
         def f64 k=lit>0.0 ? 0.45+0.55*lit : 0.45
         def int c=_shade(0.30,0.52,0.70,k)
         def f64 ax=cx+r*sin(t0)*cos(p0),ay=cy+r*cos(t0),az=cz+r*sin(t0)*sin(p0)
         def f64 bx=cx+r*sin(t1)*cos(p0),by=cy+r*cos(t1),bz=cz+r*sin(t1)*sin(p0)
         def f64 qx=cx+r*sin(t1)*cos(p1),qy=cy+r*cos(t1),qz=cz+r*sin(t1)*sin(p1)
         def f64 ex=cx+r*sin(t0)*cos(p1),ey=cy+r*cos(t0),ez=cz+r*sin(t0)*sin(p1)
         solid.vertex(ax,ay,az,c) solid.vertex(bx,by,bz,c) solid.vertex(qx,qy,qz,c)
         solid.vertex(ax,ay,az,c) solid.vertex(qx,qy,qz,c) solid.vertex(ex,ey,ez,c)
      }
   }
}

fn _fixtures() {
   def list t=_tray()
   def f64 x0=float(t[0]),x1=float(t[1]),z0=float(t[2]),z1=float(t[3])
   def f64 y=plan.PAD_TOP+0.06
   def rim=[0.22,0.25,0.29,1],rx=[1.0,0.0,0.0],up=[0.0,1.0,0.0],rz=[0.0,0.0,1.0]
   solid.box([(x0+x1)*0.5,y,z0-0.05],rx,up,rz,x1-x0+0.2,0.12,0.1,rim)
   solid.box([(x0+x1)*0.5,y,z1+0.05],rx,up,rz,x1-x0+0.2,0.12,0.1,rim)
   solid.box([x0-0.05,y,(z0+z1)*0.5],rx,up,rz,0.1,0.12,z1-z0,rim)
   solid.box([x1+0.05,y,(z0+z1)*0.5],rx,up,rz,0.1,0.12,z1-z0,rim)
   _ball(_sphere())
   def list c=_box_c(),h=_box_h()
   solid.box(c,rx,up,rz,float(h[0])*2.0,float(h[1])*2.0,float(h[2])*2.0,[0.78,0.42,0.22,1])
   if _preset=="pour" {
      ;; Hoppers over each nozzle on a gantry beam.
      def list noz=_nozzles()
      for nz in noz {
         solid.box([float(nz[0]),float(nz[1])+0.16,float(nz[2])],rx,up,rz,0.26,0.22,0.26,[0.30,0.32,0.36,1])
         solid.box([float(nz[0]),float(nz[1])+0.02,float(nz[2])],rx,up,rz,0.12,0.08,0.12,[0.20,0.21,0.24,1])
      }
      def list a=noz[0],b=noz[1]
      solid.box([(float(a[0])+float(b[0]))*0.5,float(a[1])+0.32,(float(a[2])+float(b[2]))*0.5],rx,up,rz,
         abs(float(b[0])-float(a[0]))+0.4,0.08,0.10,[0.24,0.26,0.30,1])
   }
}

fn draw(dict d) {
   "Step the station one frame (once per rendered frame) and draw it. Lab scene only."
   if _state==2 { return }
   if _state==0 && !_start() { return }
   if !grains.live() {
      ;; A swapchain teardown freed the GPU side: build it again from the seed.
      if !grains.create(_initial,_n) { _state=2 return }
      _frame=0
   }
   _fixtures()
   if _last!=_total_frames {
      _last=_total_frames
      if _frame>=_run { _=grains.reset(_initial) _frame=0 }
      _camera(d)
      if vk_pass.grains_step(_params,_frame,SUBSTEPS) { _frame+=1 }
   }
   solid.flush()
   def buf=grains.vertex_buffer()
   if buf { _=gfx.draw_effect_buffer(int(buf),grains.vertex_count()) }
}
