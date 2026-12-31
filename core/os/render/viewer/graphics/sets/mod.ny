;; Complex-plane navigation, iteration policy and reference sampling for Sets.
module core.os.render.viewer.graphics.sets(formula_names,formula_id,presets,preset_names,reset_view,point,pan,precision_floor,clamp_view,zoom_target,advance_view,choose_wide,quality,quality_target,pointer_action,escape_sample,pixel_color,shader_vertex,shader_fragment)
use core
use core.math (abs,log,exp,cos,min,max,clamp)
use core.math.float (is_nan,is_inf)
use core.os.render.window.consts as k

def formula_names=["Quadratic","Cubic / Multibrot","Burning Ship","Tricorn"]

fn formula_id(str name) int {
   match name {
      "cubic" -> 1
      "multibrot" -> 1
      "burning-ship" -> 2
      "ship" -> 2
      "tricorn" -> 3
      _ -> 0
   }
}

fn presets(int formula,int mode) list {
   if mode==1 {
      if formula==1 { return [[0.0,0.65],[0.38,0.0],[0.4,0.4],[-0.3,0.65],[0.0,-0.75],[-0.2,0.72]] }
      if formula==2 { return [[-0.4,-0.5],[-0.6,-0.2],[-0.7,-0.35],[-0.15,-0.65],[-0.9,-0.1],[-1.0,0.0]] }
      if formula==3 { return [[0.35,-0.5],[0.5,0.85],[0.3,0.6],[0.25,0.55],[-0.2,0.15],[0.2,-0.65]] }
      return [[-0.348827,0.607167],[-0.786268,0.169728],[-0.8,0.156],[0.285,0.0],[-0.835,-0.2321],[-0.70176,-0.3842]]
   }
   if formula==1 { return [[0.0,0.0,3.0],[0.0,0.85,0.6],[0.35,0.45,0.45],[-0.42,0.42,0.4],[0.38,0.0,0.25],[0.0,-0.9,0.3]] }
   if formula==2 { return [[-0.5,-0.5,3.0],[-1.75,-0.04,0.25],[-1.77,-0.01,0.06],[-1.80,-0.012,0.05],[-0.5,-0.6,0.4],[-0.05,-1.0,0.5]] }
   if formula==3 { return [[-0.15,0.0,3.0],[-1.5,0.0,0.8],[0.65,0.85,0.6],[0.2,0.6,0.4],[-0.75,0.15,0.4],[0.65,-0.85,0.6]] }
   ;; Preserve the original six numbered locations and three named views.
   [[-1.76826775,-0.00422996283,0.00005275],[0.322004497,-0.0357099883,0.00002655],[-0.748880744,-0.0562955774,0.00016238],[-1.78385007,-0.0156200649,0.00010274],[-0.0985441282,-0.924688697,0.00005712],[0.317785531,-0.0322612226,0.00005120],[-0.743643887037,0.131825904205,0.012],[-0.408333333333,-0.618333333333,0.0833333333],[-0.596666666667,-0.656666666667,0.1666666667]]
}

fn preset_names(int formula,int mode) list {
   if mode==1 { return ["1  Julia A","2  Julia B","3  Julia C","4  Julia D","5  Julia E","6  Julia F"] }
   if formula==1 { return ["1  Overview","2  Upper lobe","3  Northeast detail","4  Northwest detail","5  Real-axis neck","6  Lower lobe"] }
   if formula==2 { return ["1  Overview","2  Ship coast","3  Miniature ship","4  Western detail","5  Central folds","6  Lower folds"] }
   if formula==3 { return ["1  Overview","2  West arm","3  Upper arm","4  Upper cusp","5  Western cusp","6  Lower arm"] }
   ["1  Western filament","2  Spiral detail","3  Valley detail","4  Western detail","5  Southern detail","6  Spiral branch","Seahorse valley","Original view I","Original view II"]
}

fn reset_view(int formula,int mode) list {
   if mode==1 { return [0.0,0.0,3.0] }
   if formula==1 { return [0.0,0.0,3.0] }
   if formula==2 { return [-0.5,-0.5,3.0] }
   if formula==3 { return [-0.15,0.0,3.0] }
   [-0.5,0.0,3.0]
}

fn _valid(f64 v) bool { !is_nan(v) && !is_inf(v) }

fn point(list view,f64 w,f64 h,f64 x,f64 y) list {
   "Complex coordinate at a framebuffer point. Retains the original Sets screen-down imaginary convention."
   def unit=float(view[2])/max(1.0,h)
   [float(view[0])+(x-w*0.5)*unit,float(view[1])+(y-h*0.5)*unit]
}

fn pan(list view,f64 h,f64 dx,f64 dy) list {
   def unit=float(view[2])/max(1.0,h)
   [float(view[0])-dx*unit,float(view[1])-dy*unit,view[2]]
}

;; Even near coordinate zero the iteration usually reaches unit-scale orbit
;; values, and a Julia parameter is independently rounded to shader precision.
fn _magnitude(list view) f64 { max(1.0,max(abs(float(view[0])),abs(float(view[1])))) }

fn precision_floor(list view,f64 h,bool wide_available) f64 {
   "Conservative minimum vertical span, allowing at least four floating-point epsilon steps per pixel."
   _magnitude(view)*max(1.0,h)*(wide_available ? 8.881784197001252e-16 : 4.76837158203125e-7)
}

fn clamp_view(list view,f64 h,bool wide_available) list {
   def floor=precision_floor(view,h,wide_available)
   if float(view[2])>=floor { return view }
   [view[0],view[1],floor]
}

fn zoom_target(list view,f64 factor,f64 w,f64 h,f64 x,f64 y,bool wide_available) list {
   "Apply one wheel event to its own cursor anchor. Compose successive events on the target view."
   if !_valid(factor) || factor<=0.0 || !_valid(x) || !_valid(y) || h<=0.0 { return view }
   def old=float(view[2])
   mut f64 next=clamp(old*factor,precision_floor(view,h,wide_available),max(20.0,precision_floor(view,h,wide_available)))
   mut list candidate=view
   ;; The anchor moves the centre slightly; re-evaluate the representable
   ;; step at that centre before committing the actual zoom.
   for i in range(3) {
      def delta=(old-next)/h
      candidate=[float(view[0])+(x-w*0.5)*delta,float(view[1])+(y-h*0.5)*delta,next]
      def floor=precision_floor(candidate,h,wide_available)
      if next>=floor { return candidate }
      next=floor
   }
   clamp_view(candidate,h,wide_available)
}

fn advance_view(list view,list target,f64 h,f64 dt) list {
   "Time-based zoom animation. Position uses the same span progress, preserving an unchanged cursor anchor through the entire easing."
   if !_valid(dt) || dt<=0.0 { return view }
   def old=float(view[2]),goal=float(target[2])
   def dx=float(target[0])-float(view[0]),dy=float(target[1])-float(view[1])
   def ratio=log(goal/old)
   if abs(ratio)<0.0001 && max(abs(dx),abs(dy))*max(1.0,h)/old<0.05 { return target }
   def t=1.0-exp(-24.0*clamp(dt,0.0,0.1))
   def next=old*exp(ratio*t)
   def blend=abs(ratio)<1e-8 ? t : clamp((next-old)/(goal-old),0.0,1.0)
   def nx=float(view[0])+dx*blend,ny=float(view[1])+dy*blend
   ;; A deep view's remaining centre movement can be less than one
   ;; representable step. Finish that last step rather than easing forever.
   if nx==float(view[0]) && ny==float(view[1]) && next==old { return target }
   [nx,ny,next]
}

fn choose_wide(list view,f64 h,bool was_wide,bool has32,bool has64) bool {
   "Switch to FP64 before approaching FP32's floor; return to FP32 only after twice the entry threshold."
   if !has64 { return false }
   if !has32 { return true }
   float(view[2])/max(1.0,h) < _magnitude(view)*(was_wide ? 0.000004 : 0.000002)
}

fn quality_target(int base,bool adaptive,f64 span,int previous=0) int {
   if !adaptive { return base }
   def raw=clamp(float(base)+max(0.0,log(3.0/span)/0.6931471805599453)*48.0,float(base),8192.0)
   ;; Quantize to 64-iteration bands with a 32-iteration hysteresis overlap.
   if previous>=base && previous<=8192 && abs(raw-float(previous))<48.0 { return previous }
   int(min(8192,base+64*int((raw-float(base)+32.0)/64.0)))
}

fn quality(list state,int base,bool adaptive,f64 span,bool moving,f64 frame_dt) list {
   "Iteration target and actual budget. Only sustained slow motion lowers quality; idle refinement proceeds in steps. Manual mode is exact."
   def target=quality_target(base,adaptive,span,int(state.get(0,0)))
   if !adaptive { return [base,base,0.0,0.0,false] }
   def dt=_valid(frame_dt) ? clamp(frame_dt,0.0,0.1) : 0.0
   mut bool limited=bool(state.get(4,false))
   mut int live=limited ? int(clamp(float(state.get(1,target)),float(base),float(target))) : target
   mut f64 slow=float(state.get(2,0.0)),idle=float(state.get(3,0.0))
   if moving {
      idle=0.0
      slow=dt>0.05 ? slow+dt : max(0.0,slow-dt*2.0)
      if slow>=0.20 && live>base {
         live=int(max(base,live-128))
         limited=live<target
         slow=0.0
      }
   } else {
      slow=0.0
      idle+=dt
      if limited && idle>=0.28 {
         live=int(min(target,live+128))
         limited=live<target
         idle=0.20
      }
   }
   if live>=target { limited=false }
   [target,live,slow,idle,limited]
}

fn pointer_action(int typ,int button,bool inside,bool claimed,bool popup,bool dragging,int mode) str {
   "Captured drags own motion/release across panels; new gestures require an unclaimed point in the fractal viewport."
   if dragging {
      if typ==k.EVENT_MOUSE_POS_CHANGED { return "pan" }
      if typ==k.EVENT_MOUSE_BUTTON_RELEASED && button==0 { return "release" }
   }
   if !inside || claimed || popup { return "" }
   if typ==k.EVENT_MOUSE_SCROLL { return "zoom" }
   if typ==k.EVENT_MOUSE_BUTTON_PRESSED && !dragging {
      if button==0 { return "begin" }
      if button==1 && mode==0 { return "julia" }
   }
   ""
}

fn escape_sample(int formula,int mode,f64 x,f64 y,f64 jr,f64 ji,int limit) list {
   "CPU reference for the shader recurrence. Returns [escaped, smooth iteration count, integer iterations]."
   def cx=mode==1 ? jr : x,cy=mode==1 ? ji : y
   mut f64 zr=mode==1 ? x : 0.0,zi=mode==1 ? y : 0.0
   if formula==0 && mode==0 {
      def qx=cx-0.25,q=qx*qx+cy*cy
      if q*(q+qx)<=0.25*cy*cy || (cx+1.0)*(cx+1.0)+cy*cy<=0.0625 { return [false,0.0,limit] }
   }
   mut f64 r2=zr*zr+zi*zi
   mut f64 check_r=zr,check_i=zi
   mut int block=8,next=8,i=0
   while i<limit && r2<=256.0 {
      def a=formula==2 ? abs(zr) : zr
      def b=formula==2 ? abs(zi) : (formula==3 ? -zi : zi)
      if formula==1 {
         zr=a*(a*a-3.0*b*b)+cx
         zi=b*(3.0*a*a-b*b)+cy
      } else {
         zr=a*a-b*b+cx
         zi=2.0*a*b+cy
      }
      i+=1
      r2=zr*zr+zi*zi
      if r2>256.0 { break }
      if zr==check_r && zi==check_i { return [false,0.0,limit] }
      if i==next { check_r=zr check_i=zi block*=2 next+=block }
   }
   if r2<=256.0 { return [false,0.0,limit] }
   def degree=formula==1 ? 3.0 : 2.0
   def n=max(0.0,float(i)+1.0-log(log(max(r2,4.0))*0.5)/log(degree))
   [true,n,i]
}

fn pixel_color(list sample,int palette) list {
   "Stable reference palette; escaped pixels do not change color when the iteration budget rises."
   if !bool(sample[0]) { return [7,10,19] }
   def n=float(sample[1]),t=log(1.0+n)*2.1
   mut f64 r=130.0+120.0*cos(t+2.0),g=130.0+120.0*cos(t+0.2),b=150.0+105.0*cos(t-0.7)
   if palette==1 { r=140.0+115.0*cos(t) g=105.0+100.0*cos(t+0.9) b=80.0+75.0*cos(t+2.0) }
   if palette==2 { r=255.0*n/(n+64.0) g=r b=r }
   if palette==3 { r=95.0+85.0*cos(t+2.0) g=145.0+105.0*cos(t+0.6) b=175.0+75.0*cos(t-0.5) }
   [int(clamp(r,0.0,255.0)+0.5),int(clamp(g,0.0,255.0)+0.5),int(clamp(b,0.0,255.0)+0.5)]
}

def shader_vertex="""#version 450
layout(location=1) in vec2 uv;
layout(push_constant) uniform Params { layout(offset=124) float width_ratio; } pc;
void main(){
    gl_Position=vec4(2.0*uv.x*pc.width_ratio-1.0,1.0-2.0*uv.y,0.0,1.0);
}
"""

fn shader_fragment(bool wide) str {
   def prefix=wide ? "#version 450\n#extension GL_ARB_gpu_shader_fp64 : require\n#define REAL double\n#define VEC dvec2\n" : "#version 450\n#define REAL float\n#define VEC vec2\n"
   prefix+"""
layout(location=0) out vec4 color;
layout(push_constant) uniform Params {
    layout(offset=64) REAL cx; layout(offset=72) REAL cy; layout(offset=80) REAL span;
    layout(offset=88) REAL jr; layout(offset=96) REAL ji;
    layout(offset=104) float width; layout(offset=108) float height;
    layout(offset=112) int mode; layout(offset=116) int iterations; layout(offset=120) int palette;
} pc;
void main(){
    // Sample exact framebuffer pixel centres; interpolated float UVs would
    // discard part of the precision gained by the double-precision shader.
    VEC point=VEC(pc.cx,pc.cy)+(VEC(gl_FragCoord.xy)-VEC(pc.width,pc.height)*REAL(0.5))*(pc.span/REAL(pc.height));
    bool julia=(pc.mode & 1)!=0;
    int formula=pc.mode >> 1;
    VEC c=julia?VEC(pc.jr,pc.ji):point;
    VEC z=julia?point:VEC(0.0);
    REAL qx=c.x-REAL(0.25), q=qx*qx+c.y*c.y;
    bool inside=formula==0 && !julia && (q*(q+qx)<=REAL(0.25)*c.y*c.y || dot(c+VEC(1,0),c+VEC(1,0))<=REAL(0.0625));
    REAL r2=dot(z,z);
    VEC checkpoint=z;
    int block=8,next=8,i=0;
    if(!inside) for(;i<pc.iterations && r2<=REAL(256.0);){
        VEC a=formula==2?abs(z):z;
        if(formula==3) a.y=-a.y;
        if(formula==1) z=VEC(a.x*(a.x*a.x-REAL(3.0)*a.y*a.y),a.y*(REAL(3.0)*a.x*a.x-a.y*a.y))+c;
        else z=VEC(a.x*a.x-a.y*a.y,REAL(2.0)*a.x*a.y)+c;
        r2=dot(z,z);
        i++;
        if(r2>REAL(256.0)) break;
        if(all(equal(z,checkpoint))){i=pc.iterations;break;}
        if(i==next){checkpoint=z;block*=2;next+=block;}
    }
    if(inside || r2<=REAL(256.0)){color=vec4(0.027,0.039,0.075,1.0);return;}
    float degree=formula==1?3.0:2.0;
    float n=max(0.0,float(i)+1.0-log(log(max(float(r2),4.0))*0.5)/log(degree));
    float t=log(1.0+n)*2.1;
    vec3 rgb=vec3(130,130,150)+vec3(120,120,105)*cos(t+vec3(2,.2,-.7));
    if(pc.palette==1) rgb=vec3(140,105,80)+vec3(115,100,75)*cos(t+vec3(0,.9,2));
    if(pc.palette==2) rgb=vec3(255.0*n/(n+64.0));
    if(pc.palette==3) rgb=vec3(95,145,175)+vec3(85,105,75)*cos(t+vec3(2,.6,-.5));
    color=vec4(clamp(rgb/255.0,0.0,1.0),1.0);
}
"""
}
