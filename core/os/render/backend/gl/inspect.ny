;; Lit materials and inspection for the Linux compatibility profile. Use the same
;; arrays, UV matrix and transforms as a regular scene draw. The shader is
;; lazy and active only between the scene's begin/end calls.
module core.os.render.backend.gl.inspect(begin_view,end_view,material,release,mode)
use core
use core.mem
use core.math (sin,cos,pow)
use core.os.render.viewer.lighting as lighting
use core.os.render.backend.gl.shadow as shadow
use core.os (file_read)
use core.os.path as path

mut int mode=0
#linux {
   #link "libGL.so"
   extern "" {
      fn glCreateShader(u32 kind) u32
      fn glShaderSource(u32 shader,i32 count,ptr strings,ptr lengths)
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
   }
   mut int program=0,location= -1
   mut int maps_id= -1,relief_id= -1,tint_id= -1,ao_id= -1
   mut int eye_id= -1, emission_id= -1, count_id= -1
   mut list sources=[],energies=[],cones=[]
   fn _attach(int kind,str source,ptr scratch) bool {
      def shader=glCreateShader(kind)
      if !shader { return false }
      store64_h(scratch,cstr(source),0)
      glShaderSource(shader,1,scratch,0)
      glCompileShader(shader)
      glGetShaderiv(shader,0x8B81,scratch)
      def ok=load32(scratch,0)!=0
      if ok { glAttachShader(program,shader) }
      glDeleteShader(shader)
      ok
   }
   fn _init() bool {
      def scratch=zalloc(8)
      if !scratch { return false }
      defer { free(scratch) }
      def vs=file_read(path.resolve_repo_asset("etc/assets/shaders/compat.vert.glsl"))
      def fs=file_read(path.resolve_repo_asset("etc/assets/shaders/compat.frag.glsl"))
      if !is_ok(vs) || !is_ok(fs) { return false }
      def str vertex=unwrap(vs),fragment=unwrap(fs)
      program=glCreateProgram()
      if !program || !_attach(0x8B31,vertex,scratch) || !_attach(0x8B30,fragment,scratch) { return false }
      glLinkProgram(program)
      glGetProgramiv(program,0x8B82,scratch)
      if !load32(scratch,0) { return false }
      location=glGetUniformLocation(program,cstr("params"))
      tint_id=glGetUniformLocation(program,cstr("tint"))
      maps_id=glGetUniformLocation(program,cstr("maps"))
      ao_id=glGetUniformLocation(program,cstr("aoMap"))
      relief_id=glGetUniformLocation(program,cstr("reliefMap"))
      eye_id=glGetUniformLocation(program,cstr("eye"))
      emission_id=glGetUniformLocation(program,cstr("emission"))
      count_id=glGetUniformLocation(program,cstr("count"))
      sources=[] energies=[] cones=[]
      for i in range(16) {
         def suffix="["+to_str(i)+"]"
         sources=sources.append(glGetUniformLocation(program,cstr("source"+suffix)))
         energies=energies.append(glGetUniformLocation(program,cstr("energy"+suffix)))
         cones=cones.append(glGetUniformLocation(program,cstr("cone"+suffix)))
      }
      location>=0
   }
   fn begin_view(int view,ptr slab,int lights,f64 x,f64 y,f64 z,list focus,f64 radius) {
      if view<0 || view>4 || program<0 { return }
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
      ;; Use the first directional light for the depth pass. Override the
      ;; direction and irradiance together, keeping local fixtures intact.
      def int limit=slab ? (lights>16 ? 16 : lights) : 0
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
         def f64 power=load32_f32(p,24)
         glUniform4f(sources[i],load32_f32(p,0),load32_f32(p,4),load32_f32(p,8),float(load32(p,32)))
         glUniform4f(energies[i],load32_f32(p,12)*power,load32_f32(p,16)*power,load32_f32(p,20)*power,load32_f32(p,28))
         glUniform4f(cones[i],load32_f32(p,36),load32_f32(p,40),load32_f32(p,44),load32_f32(p,48))
      }
      mut int total=limit
      if lighting.override_sun && (sun>=0 || limit<16) {
         if sun<0 { sun=limit total+=1 }
         glUniform4f(sources[sun],0.0,0.0,0.0,0.0)
         glUniform4f(energies[sun],lighting.red*lighting.intensity,lighting.green*lighting.intensity,lighting.blue*lighting.intensity,0.0)
         glUniform4f(cones[sun],-dx,-dy,-dz,0.0)
      }
      glUniform1i(count_id,total)
      shadow.configure(program,mode==5 && lighting.shadows ? sun : -1,focus,radius,dx,dy,dz)
   }
   fn material(int word,bool textured,bool unlit,int glow,int transmission,int normal,int color,bool decoded,int specular,int ao,int strength) {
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
      glUniform4f(emission_id,float(glow&255)*scale,float((glow>>8)&255)*scale,float((glow>>16)&255)*scale,unlit ? -1.0 : float(transmission)/255.0)
      glUniform4f(location,float(mode),float((word>>8)&255)/255.0,float(word&255)/255.0,textured ? 1.0 : 0.0)
   }
   fn end_view() {
      if mode!=0 { glUseProgram(0) mode=0 }
   }
   fn release() {
      end_view()
      shadow.release()
      if program>0 { glDeleteProgram(program) }
      program=0
      location= -1
   }
} #else {
   fn begin_view(int view,ptr slab,int lights,f64 x,f64 y,f64 z,list focus,f64 radius) {}
   fn material(int word,bool textured,bool unlit,int glow,int transmission,int normal,int color,bool decoded,int specular,int ao,int strength) {}
   fn end_view() {}
   fn release() {}
}
