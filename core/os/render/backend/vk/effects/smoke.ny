;; Volumetric smoke: one full-screen march per cloud against the depth of the
;; picture so far (viewer/engine/world/range/smoke.ny fills the 64 words).
module core.os.render.backend.vk.effects.smoke(begin,cloud,finish,release,warm)
use core
use core.os.render as gfx
use core.os.render.backend.vk.effects.veil as veil
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.vulkan as vk

def _vertex="""#version 450
layout(location=1) in vec2 uv;
void main(){ gl_Position=vec4(uv.x*2.-1.,1.-uv.y*2.,0.,1.); }
"""
def _fragment="""#version 450
#extension GL_EXT_nonuniform_qualifier : require
layout(set=0,binding=0) uniform sampler2D texSamplers[1024];
layout(push_constant) uniform Smoke {
   mat4 back;    // raw depth picture to metres
   vec4 sun;     // direction, 1 when it shines
   vec4 heart;   // centre, radius
   vec4 lower;   // room to -x -y -z, clock
   vec4 upper;   // room to +x +y +z, how full it stands
   vec4 info;    // noise sheet, depth, kind (0 thrown, 1 fire, 2 dust), age
   vec4 spare;
   vec4 hole[6]; // from + share of its life gone, to + radius
} pc;
layout(location=0) out vec4 outColor;
int sheet;
// The tileable volume of clouds.glsl: 64 slices in an 8 x 8 sheet.
vec4 cell(vec3 p){
   p=fract(p); float z=p.z*64.,a=floor(z),f=z-a;
   vec2 uv=p.xy*62./64.+1./64.; float b=mod(a+1.,64.); a=mod(a,64.);
   return mix(textureLod(texSamplers[nonuniformEXT(sheet)],(vec2(mod(a,8.),floor(a/8.))+uv)/8.,0.),
              textureLod(texSamplers[nonuniformEXT(sheet)],(vec2(mod(b,8.),floor(b/8.))+uv)/8.,0.),f);
}
float carved(vec3 p){
   float keep=1.;
   for(int i=0;i<3;i++){
      vec4 a=pc.hole[2*i],b=pc.hole[2*i+1];
      if(b.w<=0.) continue;
      vec3 d=b.xyz-a.xyz; float t=clamp(dot(p-a.xyz,d)/(dot(d,d)+1e-6),0.,1.);
      // It snaps open and closes from the rim inwards.
      float r=b.w*(1.-a.w*a.w)*(1.+min(.25,.10/b.w)*sin(p.y*5.+p.x*3.));
      keep=min(keep,mix(smoothstep(.55*r,1.15*r+.02,length(p-a.xyz-d*t)),1.,smoothstep(.55,1.,a.w)));
   }
   return keep;
}
float lobes,rim;   // left by density(): 1 on the heads, 0 in the creases; 0 at the heart, 1 outside
float density(vec3 p,bool fine){
   vec3 d=p-pc.heart.xyz;
   if(any(lessThan(d,-pc.lower.xyz)) || any(greaterThan(d,pc.upper.xyz))) return 0.;
   float R=pc.heart.w,t=pc.lower.w,age=pc.info.w;
   bool fire=pc.info.z==1.,dust=pc.info.z==2.;
   vec3 e=d/R;
   // Thrown smoke is a flattened ball. An explosion pulls its stem in under
   // a rolling cap. Dust hugs the floor.
   if(fire){ float w=mix(1.,mix(2.1,.95,smoothstep(-.85,.10,e.y)),smoothstep(.35,2.,age)); e.xz*=w; }
   else e.y*=dust ? 3.3 : 1.18;
   float r=length(e); rim=r;
   if(r>=1.) return 0.;
   vec3 q;
   if(fire){
      // The grain is carried outwards with the gas, then curls over a ring.
      q=d/(.55+.45*smoothstep(0.,.5,age)+.10*age);
      float flat_=length(q.xz)+1e-4,ring=.55*R,a=1.7*(1.-exp(-age*.9))*exp(-2.2*((flat_-ring)*(flat_-ring)+q.y*q.y)/(R*R));
      vec2 k=vec2(flat_-ring,q.y); k=vec2(cos(a)*k.x-sin(a)*k.y,sin(a)*k.x+cos(a)*k.y);
      q=vec3(q.xz/flat_*(k.x+ring),k.y).xzy+vec3(0.,-.35*age,0.);
   } else {
      float turn=.45*(1.-r)*sin(t*.21)+t*.045,c=cos(turn),s=sin(turn);
      q=vec3(c*d.x-s*d.z,d.y-t*.10,s*d.x+c*d.z);
      if(dust) q.xz*=1./(1.+.5*age);
   }
   vec4 broad=cell(q/(fire ? 4.3 : 6.1)+.17+pc.info.z*.31);
   float body=1.-smoothstep(.30,1.,r+.62*(.55-broad.r));
   if(body<=0.) return 0.;
   if(fine){
      vec4 n=cell(q/(fire ? 1.75 : 2.3)+vec3(broad.g,0.,broad.b)*.16),m=cell(q/(fire ? .66 : .92)-vec3(0.,t*.035,0.));
      lobes=n.g*.58+m.g*.29+m.b*.13;
      body=smoothstep(0.,fire ? .34 : .42,body-(1.-lobes)*(fire ? .78 : .60)*(1.-.62*body)-(1.-pc.upper.w)*.75);
   } else body*=.72*pc.upper.w;
   return body*carved(p);
}
// Glowing gas: deep red, orange, yellow, then almost white.
vec3 burn(float h){ return vec3(1.,.21,.035)*smoothstep(.05,.34,h)*.85+vec3(1.,.38,.08)*smoothstep(.28,.66,h)*1.7+vec3(1.,.70,.42)*smoothstep(.62,1.1,h)*3.2; }
void main(){
   sheet=int(pc.info.x);
   ivec2 at=ivec2(gl_FragCoord.xy);
   vec2 size=vec2(textureSize(texSamplers[nonuniformEXT(int(pc.info.y))],0));
   vec2 ndc=vec2(gl_FragCoord.x/size.x*2.-1.,1.-gl_FragCoord.y/size.y*2.);
   vec4 a=pc.back*vec4(ndc,1.,1.),b=pc.back*vec4(ndc,.02,1.);
   vec3 from=a.xyz/a.w,ray=normalize(b.xyz/b.w-from);
   bool fire=pc.info.z==1.,dust=pc.info.z==2.;
   float age=pc.info.w,R=pc.heart.w,wall=1e6;
   float raw=texelFetch(texSamplers[nonuniformEXT(int(pc.info.y))],at,0).r;
   vec3 ground_=vec3(0.);
   if(raw>0.){ vec4 w=pc.back*vec4(ndc,raw,1.); ground_=w.xyz/w.w; wall=dot(ground_-from,ray); }
   // The flash falls on everything around, by distance and by the slope of
   // the surface; the glow of the fireball follows it.
   float flash=fire ? 1.5*exp(-age*11.)+.42*exp(-age*2.6) : 0.,shine=0.;
   if(flash>.01 && raw>0.){
      vec3 l=pc.heart.xyz+vec3(0.,.5,0.)-ground_,n=normalize(cross(dFdx(ground_),dFdy(ground_)));
      if(dot(n,ray)>0.) n=-n;
      float far2=dot(l,l);
      shine=flash*(.25+.75*max(dot(n,l)/sqrt(far2+1e-4),0.))/(1.+far2*.16)*(1.-smoothstep(60.,140.,far2));
      shine=1.-exp(-1.4*shine);
   }
   // The ball first, then the room: most of the screen leaves here.
   vec3 o=from-pc.heart.xyz; float half_=dot(o,ray),root=half_*half_-dot(o,o)+R*R;
   float near=0.,far=-1.;
   if(root>0.){
      root=sqrt(root);
      vec3 inv=1./(ray+vec3(equal(ray,vec3(0.)))*1e-6),u=(-pc.lower.xyz-o)*inv,v=(pc.upper.xyz-o)*inv;
      vec3 lo=min(u,v),hi=max(u,v);
      near=max(max(-half_-root,0.),max(lo.x,max(lo.y,lo.z))); far=min(min(-half_+root,min(hi.x,min(hi.y,hi.z))),wall);
   }
   if(far<=near && shine<=.004) discard;
   float clear=1.; vec3 sum=vec3(0.);
   if(far>near){
   float grain=fract(52.9829189*fract(dot(gl_FragCoord.xy,vec2(.06711056,.00583715))));
   int steps=int(clamp((far-near)/R*22.,8.,fire ? 40. : 34.));
   float width=(far-near)/float(steps);
   float thick=fire ? 5.2 : (dust ? 1.7 : 3.0),mu=dot(ray,pc.sun.xyz);
   // Two lobes: a bright rim against the sun, soft light everywhere else.
   float phase=mix(.62,1.,.5+.5*mu)+.85*pow(max(mu,0.),9.);
   float day=smoothstep(-.12,.16,pc.sun.y)*pc.sun.w;
   vec3 key=mix(vec3(1.,.52,.27),vec3(1.,.95,.87),smoothstep(0.,.42,pc.sun.y))*1.12*day;
   vec3 sky=mix(vec3(.10,.13,.20),vec3(.50,.59,.70),max(day,.25*pc.sun.w)),ground=sky*vec3(.52,.48,.43);
   // Soot greys as it mixes with air.
   vec3 tint=fire ? mix(vec3(.115,.10,.092),vec3(.33,.31,.30),smoothstep(.4,4.5,age)) : (dust ? vec3(.66,.58,.48) : vec3(.90,.915,.93));
   float heat=fire ? 1.25*exp(-age*1.55)+1.1*exp(-age*7.) : 0.;
   for(int i=0;i<steps;i++){
      float x=near+width*(float(i)+.5+(grain-.5)*.7);
      vec3 p=from+ray*x; float d=density(p,true);
      if(d<=.003) continue;
      float head=lobes,out_=rim;
      // Thin out where it touches a surface or the lens: no hard cut.
      d*=smoothstep(0.,.32,wall-x)*smoothstep(.05,.75,x);
      float tau=0.,s=.24;
      for(int j=0;j<3;j++){ tau+=density(p+pc.sun.xyz*s,j==0)*s*1.6; s*=2.1; }
      float deep=exp(-tau*thick*.62)*.72+exp(-tau*thick*.16)*.28;
      float up=clamp((p.y-pc.heart.y)/R*.5+.5,0.,1.);
      vec3 glow=tint*(key*deep*phase*(1.-.35*exp(-d*7.))+mix(ground,sky,up)*mix(.55,1.,1.-d)*(fire ? mix(.55,1.1,head) : 1.));
      if(heat>.01){
         // Hot inside, sooty on the heads, so fire shows through the creases.
         float h=heat*(1.22-1.10*out_)+(.35+.65*heat)*1.5*(.50-head)*smoothstep(.02,.25,heat);
         glow+=burn(clamp(h,0.,1.1));
      }
      float pass=exp(-d*thick*width);
      sum+=clear*glow*(1.-pass); clear*=pass;
      if(clear<.01){ clear=0.; break; }
   }
   }
   float cover=1.-clear;
   vec3 c=cover>0. ? sum/cover : vec3(0.);
   // Bright fire rolls off by its strongest channel and only then whitens.
   float most=max(c.r,max(c.g,c.b)),held=most>.75 ? .75+.25*(1.-exp(-(most-.75)*1.1)) : most;
   c*=held/max(most,1e-4); c=mix(c,vec3(1.,.87,.56)*held,.92*smoothstep(1.15,3.4,most));
   c=pow(clamp(c,0.,1.),vec3(1./1.55));
   float light=clear*shine*.62,all=cover+light;
   if(all<=.004) discard;
   outColor=vec4((c*cover+vec3(1.,.70,.36)*light)/all,all);
}
"""
mut ?handle _pipe=0
mut ?handle _device=0
mut ?handle _pass=0
mut bool _attempted=false

fn release() {
   if _pipe && _device && _device==vks._device {
      _=vk.device_wait_idle(_device)
      vk.destroy_pipeline(_device,_pipe,0)
   }
   _pipe=0 _device=0 _pass=0 _attempted=false
}

fn _ensure() bool {
   if _device!=vks._device || _pass!=vks._render_pass {
      release()
      _device=vks._device _pass=vks._render_pass
   }
   if _attempted { return !!_pipe }
   _attempted=true
   if !_device || !_pass { return false }
   def vs=gfx.compile_shader(_vertex,"vert")
   if !vs { return false }
   def fs=gfx.compile_shader(_fragment,"frag")
   if fs {
      _pipe=gfx.create_pipeline(vs,fs,3,0,0,0)
      vk.destroy_shader_module(_device,fs,0)
   }
   vk.destroy_shader_module(_device,vs,0)
   !!_pipe
}

fn warm() bool { "Builds the pass ahead of its first cloud: 0.4 s that must not fall into a fight." gfx.vk_available() && _ensure() }

fn begin() int {
   "Copies the depth for the clouds of this frame; -1 where smoke cannot be marched."
   if !gfx.vk_available() || vks._cfg_msaa!=1 || !vks._bindless_ds || !vks.frame_open() || !_ensure() { return -1 }
   def int slot=veil.depth()
   slot>=0 && slot<1024 ? slot : -1
}

fn cloud(ptr words) bool {
   gfx.draw_shader_rect(0.0,0.0,float(vks._swapchain_extent_w),float(vks._swapchain_extent_h),_pipe,words,256,0)
}

fn finish() { renderer.clear_scene_color_capture() }
