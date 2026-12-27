;; Lit materials and inspection for the Linux compatibility profile. Use the same
;; arrays, UV matrix and transforms as a regular scene draw. The shader is
;; lazy and active only between the scene's begin/end calls.
module core.os.render.backend.gl.inspect(draw_sky,begin_view,resume_view,end_view,material,release,mode,look,set_env)
use core
use core.mem
use core.str as text
use core.math (sin,cos,pow,max,abs)
use core.os.render.viewer.lighting as lighting
use core.common as cmn
use core.os.render.backend.gl.shadow as shadow
use core.os.render.backend.gl.screen as screen
use core.os.render.backend.gl.lit as lit
use core.os (file_read)
use core.os.time (ticks)
use core.os.render.viewer.environment.weather as weather
use core.os.path as path

mut int mode=0
;; Display state shared with the Vulkan scene pass (postfx.sun_key): the
;; daylight exposure lift (stops) and the sky fill of buried halls.
mut f64 look_lift=0.0
mut f64 look_fill=1.0
mut list look_dir=[]
mut bool look_cast=true,look_outdoor=false
;; Lat-long environment textures for lit shading (render set_env_tex /
;; set_env_spec_tex), as the Vulkan lit pipeline samples them: GL name,
;; mip level count, already linear (float) or sRGB-encoded bytes.
mut list env_maps=[[-1,0,false],[-1,0,false]]
fn set_env(int tex,bool spec,int levels,bool linear) {
   "Binds the diffuse (spec=false) or specular environment for the next lit views (tex <= 0 clears)."
   env_maps[spec ? 1 : 0]=[tex>0 ? tex : -1,levels,linear]
}
fn look(f64 lift,f64 fill,list sun=[],bool cast=true,bool outdoor=false) {
   "Sets the exposure lift, sky fill and sun direction [x, y, z] (toward the source) for the lit shader and sky."
   look_lift=lift look_fill=fill look_dir=sun look_cast=cast look_outdoor=outdoor
}
;; Light uniforms in compat.frag.glsl (source/energy/cone arrays).
def int LIGHTS=64
#linux {
   #link "libGL.so"
   extern "" {
      fn glPushAttrib(u32 mask)
      fn glPopAttrib()
      fn glDisable(u32 key)
      fn glEnable(u32 key)
      fn glDepthFunc(u32 func)
      fn glDepthMask(u8 flag)
      fn glRectf(f32 x,f32 y,f32 u,f32 v)
      fn glCreateShader(u32 kind) u32
      fn glShaderSource(u32 shader,i32 count,ptr strings,ptr lengths)
      fn glGetShaderInfoLog(u32 shader,i32 size,ptr len,ptr log)
      fn glGetProgramInfoLog(u32 program,i32 size,ptr len,ptr log)
      fn glCompileShader(u32 shader)
      fn glGetShaderiv(u32 shader,u32 key,ptr out)
      fn glDeleteShader(u32 shader)
      fn glCreateProgram() u32
      fn glAttachShader(u32 program,u32 shader)
      fn glLinkProgram(u32 program)
      fn glGetProgramiv(u32 program,u32 key,ptr out)
      fn glDeleteProgram(u32 program)
      fn glUseProgram(u32 program)
      fn glGetUniformLocation(u32 program,ptr name) i32
      fn glActiveTexture(u32 unit)
      fn glBindTexture(u32 target,u32 tex)
      fn glUniform1i(i32 loc,i32 value)
      fn glUniform4f(i32 loc,f32 x,f32 y,f32 z,f32 w)
      fn glUniform2f(i32 loc,f32 x,f32 y)
      fn glUniform3f(i32 loc,f32 x,f32 y,f32 z)
   }
   mut int program=0,location= -1
   mut int maps_id= -1,relief_id= -1,tint_id= -1,ao_id= -1
   mut int eye_id= -1, emission_id= -1, count_id= -1, contact_id= -1
   mut int look_id= -1,env_info_id= -1,env_levels_id= -1
   mut list sources=[],energies=[],cones=[]
   fn _attach(int kind,str source,ptr scratch,int dest) bool {
      def shader=glCreateShader(kind)
      if !shader { return false }
      ;; Keep the source and length alive across the driver call.
      def ptr buffer=zalloc(source.len+1)
      if !buffer { glDeleteShader(shader) return false }
      memcpy(buffer,source,source.len)
      store64_h(scratch,buffer,0)
      store32(scratch,source.len,8)
      glShaderSource(shader,1,scratch,scratch+8)
      free(buffer)
      glCompileShader(shader)
      glGetShaderiv(shader,0x8B81,scratch)
      def ok=load32(scratch,0)!=0
      if ok { glAttachShader(dest,shader) }
      else {
         glGetShaderInfoLog(shader,2048,0,scratch)
         print("[gl] shader",kind,source.len,load8(source,0),text.cstr_to_str(scratch))
      }
      glDeleteShader(shader)
      ok
   }
   fn _fog_defines() str {
      ;; The Vulkan lit pipeline's opt-in fog (vk/pipeline/mod.ny), same env.
      def int far=cmn.env_int_clamped("NYTRIX_VK_FOG_FAR",0,0,1000000)
      if far<=0 { return "" }
      def int r=cmn.env_int_clamped("NYTRIX_VK_FOG_R",100,0,255)
      def int g=cmn.env_int_clamped("NYTRIX_VK_FOG_G",115,0,255)
      def int b=cmn.env_int_clamped("NYTRIX_VK_FOG_B",135,0,255)
      def int near=cmn.env_int_clamped("NYTRIX_VK_FOG_NEAR_PERCENT",75,0,95)
      "\n#define NY_VK_FOG_FAR float("+to_str(far)+")\n#define NY_VK_FOG_NEAR_FRACTION (float("+to_str(near)+
         ")/100.0)\n#define NY_VK_FOG_COLOR vec3(float("+to_str(r)+")/255.0,float("+to_str(g)+")/255.0,float("+to_str(b)+")/255.0)"
   }
   fn _load_shader(int kind,str file,ptr scratch) bool {
      match file_read(path.resolve_repo_asset(file)) {
         ok(source) -> {
            mut str expanded=source
            if kind==0x8B30 {
               for part in ["display.glsl","sunfilter.glsl","suncascade.glsl","portal.glsl","glscreen.glsl"] {
                  match file_read(path.resolve_repo_asset("etc/assets/shaders/"+part)) {
                     ok(shared) -> { expanded=replace(expanded,"#include \""+part+"\"",shared) }
                     err(code) -> { print("[gl] missing shader",part,code) return false }
                  }
               }
            }
            if kind==0x8B30 { expanded=replace(expanded,"#version 130","#version 130"+_fog_defines()) }
            return _attach(kind,expanded,scratch,program)
         }
         err(code) -> { print("[gl] missing shader",file,code) return false }
      }
   }
   mut int sky=0,sky_tick=0,sky_base= -1,sky_right= -1,sky_up= -1,sky_sun= -1,sky_weather= -1,sky_key= -1,sky_flags= -1
   mut f64 phase=0.0
   fn _sky_init(ptr scratch) bool {
      ;; At the far plane: the runtime may draw the sky after opaque geometry.
      def vertex="#version 330 compatibility\nout vec2 screen; void main(){screen=gl_Vertex.xy;gl_Position=vec4(gl_Vertex.xy,1.0,1.0);}"
      sky=glCreateProgram()
      if !sky { return false }
      if !_attach(0x8B31,vertex,scratch,sky) { return false }
      match file_read(path.resolve_repo_asset("etc/assets/shaders/sky.frag.glsl")) {
         ok(source) -> {
            ;; Pixel rows count from the top, so the cloud grain and the dither match.
            mut str frag=replace(source,"#version 450","#version 330 compatibility\nlayout(origin_upper_left) in vec4 gl_FragCoord;\n#define NY_COMPAT_SKY 1")
            for part in ["display.glsl","air.glsl","clouds.glsl"] {
               match file_read(path.resolve_repo_asset("etc/assets/shaders/"+part)) {
                  ok(shared) -> { frag=replace(frag,"#include \""+part+"\"",shared) }
                  err(code) -> { print("[gl] missing shader",part,code) return false }
               }
            }
            if !_attach(0x8B30,frag,scratch,sky) { return false }
         }
         err(code) -> { return false }
      }
      glLinkProgram(sky)
      glGetProgramiv(sky,0x8B82,scratch)
      if !load32(scratch,0) { glGetProgramInfoLog(sky,2048,0,scratch) print("[gl] sky",text.cstr_to_str(scratch)) return false }
      sky_base=glGetUniformLocation(sky,cstr("rayBase"))
      sky_right=glGetUniformLocation(sky,cstr("rayRight"))
      sky_up=glGetUniformLocation(sky,cstr("rayUp"))
      sky_sun=glGetUniformLocation(sky,cstr("daylight"))
      sky_weather=glGetUniformLocation(sky,cstr("windCover"))
      sky_key=glGetUniformLocation(sky,cstr("skyKey"))
      sky_flags=glGetUniformLocation(sky,cstr("skyFlags"))
      glUseProgram(sky)
      glUniform1i(glGetUniformLocation(sky,cstr("cloudNoise")),6)
      glUseProgram(0)
      true
   }
   ;; One edge of the view ray: a x b over the determinant.
   fn _ray(int slot,list m,int a,int b,f64 inv) {
      def f64 ax=float(m[2+a]),ay=float(m[6+a]),az=float(m[10+a])
      def f64 bx=float(m[2+b]),by=float(m[6+b]),bz=float(m[10+b])
      glUniform3f(slot,(ay*bz-az*by)*inv,(az*bx-ax*bz)*inv,(ax*by-ay*bx)*inv)
   }
   ;; view_proj has no translation. Inverting it keeps the roll and the
   ;; off-centre axis of a portal, scope or docked view.
   fn draw_sky(any view_proj) bool {
      if sky<0 || !is_list(view_proj) || view_proj.len!=18 { return false }
      def list m=view_proj
      def f64 det=float(m[2])*(float(m[7])*float(m[13])-float(m[11])*float(m[9]))+
         float(m[6])*(float(m[11])*float(m[5])-float(m[3])*float(m[13]))+
         float(m[10])*(float(m[3])*float(m[9])-float(m[7])*float(m[5]))
      if abs(det)<1e-12 { return false }
      if sky==0 {
         def scratch=zalloc(2048)
         if !scratch { return false }
         defer { free(scratch) }
         if !_sky_init(scratch) { if sky>0 { glDeleteProgram(sky) } sky= -1 return false }
      }
      def int now=ticks()
      if sky_tick>0 && now>sky_tick && now-sky_tick<1000000000 { phase+=float(now-sky_tick)*1e-9*weather.speed() }
      phase=weather.sky_time(phase)
      sky_tick=now
      def f64 cover=weather.coverage()+(weather.evolving() ? weather.coverage()*(1.0-weather.coverage())*0.48*sin(phase*0.041) : 0.0)
      def f64 rad=0.01745329252,a=lighting.azimuth*rad,e=lighting.elevation*rad
      ;; The sky may precede or follow the material pass (the runtime defers it
      ;; after opaque geometry, as Vulkan does): test depth LEQUAL at the far
      ;; plane without writing it. Restore the active inspection program after.
      glPushAttrib(0x2000|0x0100)
      glDisable(0x0B44) glDisable(0x0BE2)
      glEnable(0x0B71) glDepthFunc(0x0203) glDepthMask(0)
      glUseProgram(sky)
      _ray(sky_base,m,0,1,1.0/det)
      _ray(sky_right,m,1,3,1.0/det)
      _ray(sky_up,m,3,0,1.0/det)
      ;; The sun of the scene pass (postfx.sun_key, daylight clock) when known.
      def bool keyed=look_dir.len>=3
      glUniform4f(sky_sun,keyed ? float(look_dir[0]) : sin(a)*cos(e),keyed ? float(look_dir[1]) : sin(e),
         keyed ? float(look_dir[2]) : cos(a)*cos(e),lighting.exposure+look_lift)
      glUniform4f(sky_weather,phase,cover,float(lighting.tone),0.0)
      ;; Vulkan heavens(): key light and day clock (scene.sun), cloud noise, overcast override.
      def int noise=weather.noise_texture()
      glUniform4f(sky_key,keyed ? float(look_dir[0]) : sin(a)*cos(e),keyed ? float(look_dir[1]) : sin(e),
         keyed ? float(look_dir[2]) : cos(a)*cos(e),look_dir.len>3 ? float(look_dir[3]) : -1.0)
      glUniform2f(sky_flags,noise>0 ? 1.0 : 0.0,lighting.overcast ? 1.0 : (look_fill<0.999 ? -1.0-max(look_fill,0.0) : 0.0))
      if noise>0 { glActiveTexture(0x84C6) glBindTexture(0x0DE1,noise) glActiveTexture(0x84C0) }
      glRectf(-1.0,-1.0,1.0,1.0)
      if mode==0 { glUseProgram(0) } elif !lit.resume() { glUseProgram(program) }
      glPopAttrib()
      true
   }
   fn _init() bool {
      def scratch=zalloc(2048)
      if !scratch { return false }
      defer { free(scratch) }
      program=glCreateProgram()
      if !program { return false }
      if !_load_shader(0x8B31,"etc/assets/shaders/compat.vert.glsl",scratch) { return false }
      if !_load_shader(0x8B30,"etc/assets/shaders/compat.frag.glsl",scratch) { return false }
      glLinkProgram(program)
      glGetProgramiv(program,0x8B82,scratch)
      if !load32(scratch,0) {
         glGetProgramInfoLog(program,2048,0,scratch)
         print("[gl] link",text.cstr_to_str(scratch))
         return false
      }
      location=glGetUniformLocation(program,cstr("params"))
      tint_id=glGetUniformLocation(program,cstr("tint"))
      maps_id=glGetUniformLocation(program,cstr("maps"))
      ao_id=glGetUniformLocation(program,cstr("aoMap"))
      relief_id=glGetUniformLocation(program,cstr("reliefMap"))
      eye_id=glGetUniformLocation(program,cstr("eye"))
      emission_id=glGetUniformLocation(program,cstr("emission"))
      count_id=glGetUniformLocation(program,cstr("count"))
      contact_id=glGetUniformLocation(program,cstr("aoParams"))
      look_id=glGetUniformLocation(program,cstr("look"))
      env_info_id=glGetUniformLocation(program,cstr("envInfo"))
      env_levels_id=glGetUniformLocation(program,cstr("envLevels"))
      glUseProgram(program)
      glUniform1i(glGetUniformLocation(program,cstr("envMap")),4)
      glUniform1i(glGetUniformLocation(program,cstr("envSpecMap")),5)
      glUseProgram(0)
      sources=[] energies=[] cones=[]
      for i in range(LIGHTS) {
         def suffix="["+to_str(i)+"]"
         sources=sources.append(glGetUniformLocation(program,cstr("source"+suffix)))
         energies=energies.append(glGetUniformLocation(program,cstr("energy"+suffix)))
         cones=cones.append(glGetUniformLocation(program,cstr("cone"+suffix)))
      }
      location>=0
   }
   fn begin_view(int view,ptr slab,int lights,f64 x,f64 y,f64 z,list focus,f64 radius,list low=[],list high=[],any vp=0,int width=0,int height=0,bool first=false,f64 unit=1.0) {
      if view<0 || view>4 { return }
      ;; The Vulkan lit shader itself where GL 4.5 is available.
      if look_dir.len>3 {
         def f64 dx=float(look_dir[0]),dy=float(look_dir[1]),dz=float(look_dir[2])
         if lit.begin_view(view,slab,lights,x,y,z,[dx,dy,dz,look_cast,float(look_dir[3]),look_fill,look_lift],look_fill,
            env_maps[0],env_maps[1],unit,width,height,look_outdoor) {
            mode=view==0 ? 5 : view
            shadow.configure(lit.program,look_cast ? 0 : -1,low,high,vp,width,height,dx,dy,dz,first)
            return
         }
      }
      if program<0 { return }
      if !program && !_init() {
         if program>0 { glDeleteProgram(program) }
         program= -1
         print("[gl] Cannot compile the material inspection shader")
         return
      }
      mode=view==0 ? 5 : view
      glUseProgram(program)
      glUniform1i(relief_id,1)
      glUniform1i(ao_id,2)
      glUniform4f(eye_id,x,y,z,pow(2.0,lighting.exposure))
      ;; display.glsl transform: exposure stops, tone curve, sky fill, overcast.
      glUniform4f(look_id,lighting.exposure+look_lift,float(lighting.tone),look_fill,lighting.overcast ? 1.0 : 0.0)
      ;; Environment maps (units 4, 5): bound, linear, mip levels.
      def d=env_maps[0],sp=env_maps[1]
      def int dt=int(d[0]),st=int(sp[0])>0 ? int(sp[0]) : int(d[0])
      def list sl=int(sp[0])>0 ? sp : d
      if dt>0 { glActiveTexture(0x84C4) glBindTexture(0x0DE1,dt) }
      if st>0 { glActiveTexture(0x84C5) glBindTexture(0x0DE1,st) }
      glActiveTexture(0x84C0)
      glUniform4f(env_info_id,dt>0 ? 1.0 : 0.0,bool(d[2]) ? 1.0 : 0.0,st>0 ? 1.0 : 0.0,bool(sl[2]) ? 1.0 : 0.0)
      glUniform4f(env_levels_id,float(int(d[1])),float(int(sl[1])),0.0,0.0)
      ;; Use the first directional light for the depth pass. Override the
      ;; direction and irradiance together, keeping local fixtures intact.
      def int limit=slab ? (lights>LIGHTS ? LIGHTS : lights) : 0
      ;; As the Vulkan light slab: scenes brighter than 128 at peak are
      ;; scaled down together (renderer._scene_light_exposure_from_peak).
      mut f64 peak=0.0
      for i in range(limit) {
         def ptr q=slab+i*56
         def f64 v=load32_f32(q,24)*max(load32_f32(q,12),max(load32_f32(q,16),load32_f32(q,20)))
         if v>peak { peak=v }
      }
      def f64 scale=peak<=128.0 ? 1.0 : 128.0/peak
      def f64 a=lighting.azimuth*0.01745329252,e=lighting.elevation*0.01745329252
      mut f64 dx=sin(a)*cos(e),dy=sin(e),dz=cos(a)*cos(e)
      mut int sun= -1
      for i in range(limit) {
         def ptr p=slab+i*56
         if load32(p,32)==0 && sun<0 {
            sun=i
            if lighting.override_sun { continue }
            dx= -load32_f32(p,36)
            dy= -load32_f32(p,40)
            dz= -load32_f32(p,44)
         }
         def f64 power=load32_f32(p,24)*scale
         glUniform4f(sources[i],load32_f32(p,0),load32_f32(p,4),load32_f32(p,8),float(load32(p,32)))
         glUniform4f(energies[i],load32_f32(p,12)*power,load32_f32(p,16)*power,load32_f32(p,20)*power,load32_f32(p,28))
         glUniform4f(cones[i],load32_f32(p,36),load32_f32(p,40),load32_f32(p,44),load32_f32(p,48))
      }
      mut int total=limit
      if lighting.override_sun && (sun>=0 || limit<LIGHTS) {
         if sun<0 { sun=limit total+=1 }
         glUniform4f(sources[sun],0.0,0.0,0.0,0.0)
         glUniform4f(energies[sun],lighting.red*lighting.intensity,lighting.green*lighting.intensity,lighting.blue*lighting.intensity,0.0)
         glUniform4f(cones[sun],-dx,-dy,-dz,0.0)
      }
      glUniform1i(count_id,total)
      shadow.configure(program,mode==5 && lighting.shadows && !lighting.sun_blocked ? sun : -1,low,high,vp,width,height,dx,dy,dz,first)
      ;; Contact AO as the Vulkan pass: strength, radius in scene units, method.
      def f64 contact=view==3 && lighting.contact==0.0 ? 1.0 : lighting.contact
      glUniform4f(contact_id,contact,lighting.radius*(unit>0.0 ? unit : 1.0),float(lighting.ao_mode),mode==5 || view==3 ? 1.0 : 0.0)
      screen.configure(program)
   }
   fn material(int word,bool textured,bool unlit,int glow,int transmission,int normal,int color,bool decoded,int specular,int ao,int strength,bool effect=false) {
      def int tex=normal&65535
      def bool mapped=tex!=65535 && tex>0
      if mapped {
         glActiveTexture(0x84C1)
         glBindTexture(0x0DE1,tex)
         glActiveTexture(0x84C0)
      }
      if ao>0 && mode>=3 {
         glActiveTexture(0x84C2)
         glBindTexture(0x0DE1,ao)
         glActiveTexture(0x84C0)
      }
      glUniform4f(maps_id,mapped ? float((normal>>24)&127)/63.5 : 0.0,decoded ? 1.0 : 0.0,
         float(specular)/255.0,ao>0 && mode>=3 ? float(strength)/255.0 : -1.0)
      glUniform4f(tint_id,float(color&255)/255.0,float((color>>8)&255)/255.0,float((color>>16)&255)/255.0,float((color>>24)&255)/255.0)
      def f64 scale=float((glow>>24)&255)*64.0/65025.0
      glUniform4f(emission_id,float(glow&255)*scale,float((glow>>8)&255)*scale,float((glow>>16)&255)*scale,effect ? -2.0 : (unlit ? -1.0 : float(transmission)/255.0))
      glUniform4f(location,float(mode),float((word>>8)&255)/255.0,float(word&255)/255.0,textured ? 1.0 : 0.0)
   }
   fn resume_view(int view) {
      if view<0 || view>4 { return }
      if lit.resume() { mode=view==0 ? 5 : view return }
      if program<=0 { return }
      glUseProgram(program)
      mode=view==0 ? 5 : view
   }
   fn end_view() {
      if mode!=0 { glUseProgram(0) mode=0 lit.end_view() }
   }
   fn release() {
      end_view()
      shadow.release()
      screen.release()
      lit.release()
      if sky>0 { glDeleteProgram(sky) }
      sky=0 sky_tick=0 phase=0.0
      if program>0 { glDeleteProgram(program) }
      program=0
      location= -1
   }
} #else {
   fn draw_sky(any view_proj) bool { false }
   fn begin_view(int view,ptr slab,int lights,f64 x,f64 y,f64 z,list focus,f64 radius,list low=[],list high=[],any vp=0,int width=0,int height=0,bool first=false,f64 unit=1.0) {}
   fn material(int word,bool textured,bool unlit,int glow,int transmission,int normal,int color,bool decoded,int specular,int ao,int strength,bool effect=false) {}
   fn resume_view(int view) {}
   fn end_view() {}
   fn release() {}
}
