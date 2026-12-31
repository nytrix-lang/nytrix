;; Post passes of the compatibility profile, fragment twins of
;; backend/vk/effects: FXAA over the completed scene (also the TAA fallback,
;; as on Vulkan when the temporal pass is unavailable) and depth of field
;; (effects/dof.ny: same lens, autofocus and 48-tap gather) before overlays.
module core.os.render.backend.gl.post(fxaa,dof,style,liquid,release)
use core
use core.os.render.viewer.graphics.effects.liquid as liquid_fx
use core.os.render.backend.gl.resolve as color_resolve
use core.mem
use core.str as text
use core.math (min,max,exp)
use core.os.time (ticks)
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.viewer.graphics.effects.style as look

#linux {
   #link "libGL.so"
   extern "" {
      fn glGenTextures(i32 count,ptr names)
      fn glDeleteTextures(i32 count,ptr names)
      fn glBindTexture(u32 target,u32 texture)
      fn glActiveTexture(u32 unit)
      fn glTexParameteri(u32 target,u32 property,i32 value)
      fn glTexImage2D(u32 target,i32 level,i32 internal,i32 width,i32 height,i32 border,u32 format,u32 typ,ptr data)
      fn glCopyTexSubImage2D(u32 target,i32 level,i32 x,i32 y,i32 sx,i32 sy,i32 w,i32 h)
      fn glGetIntegerv(u32 key,ptr out)
      fn glPushAttrib(u32 mask)
      fn glPopAttrib()
      fn glDisable(u32 cap)
      fn glDepthMask(u8 enabled)
      fn glRectf(f32 x,f32 y,f32 u,f32 v)
      fn glCreateShader(u32 kind) u32
      fn glShaderSource(u32 shader,i32 count,ptr strings,ptr lengths)
      fn glCompileShader(u32 shader)
      fn glGetShaderiv(u32 shader,u32 key,ptr out)
      fn glGetShaderInfoLog(u32 shader,i32 size,ptr len,ptr log)
      fn glDeleteShader(u32 shader)
      fn glCreateProgram() u32
      fn glAttachShader(u32 program,u32 shader)
      fn glLinkProgram(u32 program)
      fn glGetProgramiv(u32 program,u32 key,ptr out)
      fn glDeleteProgram(u32 program)
      fn glUseProgram(u32 program)
      fn glGetUniformLocation(u32 program,ptr name) i32
      fn glUniform1i(i32 loc,i32 value)
      fn glUniform4f(i32 loc,f32 x,f32 y,f32 z,f32 w)
      fn glGenerateMipmap(u32 target)
      fn glReadPixels(i32 x,i32 y,i32 w,i32 h,u32 format,u32 typ,ptr data)
      fn glGetFloatv(u32 key,ptr out)
   }
   def texture2d=0x0DE1
   def _vertex="#version 120\nvoid main(){gl_Position=vec4(gl_Vertex.xy,0.0,1.0);}"
   ;; backend/vk/effects/fxaa.ny with window (y-up) neighbours: nw is
   ;; up-left, and the blur direction's vertical axis flips with it.
   def _fragment="""#version 120
uniform sampler2D scene;
uniform vec4 rect;
vec3 sampleScene(vec2 uv, vec2 texel) {
    return texture2D(scene, clamp(uv, 0.5*texel, vec2(1.0)-0.5*texel)).rgb;
}
float luma(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }
void main() {
    vec2 texel = rect.zw;
    vec2 uv = (gl_FragCoord.xy-rect.xy)*texel;
    vec3 center = sampleScene(uv, texel);
    float m = luma(center);
    vec3 c_nw = sampleScene(uv + vec2(-1.0, 1.0)*texel, texel);
    float nw = luma(c_nw);
    vec3 c_ne = sampleScene(uv + vec2( 1.0, 1.0)*texel, texel);
    float ne = luma(c_ne);
    vec3 c_sw = sampleScene(uv + vec2(-1.0,-1.0)*texel, texel);
    float sw = luma(c_sw);
    vec3 c_se = sampleScene(uv + vec2( 1.0,-1.0)*texel, texel);
    float se = luma(c_se);
    float lo = min(m, min(min(nw, ne), min(sw, se)));
    float hi = max(m, max(max(nw, ne), max(sw, se)));
    if (hi - lo < max(0.024, hi * 0.105)) {
        gl_FragColor = vec4(center, 1.0);
        return;
    }
    vec2 dir = vec2(-((nw + ne) - (sw + se)), (nw + sw) - (ne + se));
    float reduce = max((nw + ne + sw + se) * (0.25 * 0.125), 1.0 / 128.0);
    dir = clamp(dir / (min(abs(dir.x), abs(dir.y)) + reduce), vec2(-8.0), vec2(8.0)) * texel;
    dir.y = -dir.y;
    vec3 a = 0.5 * (sampleScene(uv - dir / 6.0, texel) + sampleScene(uv + dir / 6.0, texel));
    vec3 b = 0.5 * a + 0.25 * (sampleScene(uv - dir * 0.5, texel) + sampleScene(uv + dir * 0.5, texel));
    float lb = luma(b);
    // Opposing gradients cancel on subpixel highlights and thin lines.
    // Reuse the four taps only for extrema, leaving broad edges directional.
    vec3 ring = 0.25 * (c_nw + c_ne + c_sw + c_se);
    float impulse = smoothstep(0.55, 1.0, abs(luma(ring) - m) / (hi - lo));
    vec3 edge = (lb < lo || lb > hi) ? a : b;
    gl_FragColor = vec4(mix(edge, ring, 0.30 * impulse), 1.0);
}
"""
   ;; backend/vk/effects/dof.ny fragment. Distance is clip W rebuilt from
   ;; window depth through GL_PROJECTION (z_clip = a*w + b), the Vulkan
   ;; meters(); mips are selected by bias over a viewport-sized texture.
   def _dof_fragment="""#version 120
uniform sampler2D scene, depthMap;
uniform vec4 rect;    // viewport origin, 1/size
uniform vec4 lens;    // near, far, focus distance, background blur (px)
uniform vec4 limits;  // max radius px, max mip
float meters(float z) {
    if (z >= 0.999999) return lens.y;
    mat4 rows = transpose(gl_ProjectionMatrix);
    float a = dot(rows[2].xyz,rows[3].xyz)/max(dot(rows[3].xyz,rows[3].xyz),1e-12);
    float b = rows[2].w-a*rows[3].w;
    float d = b/((z*2.0-1.0)-a);
    return d > 0.0 ? d : lens.y;
}
float coc(float d) { return min(limits.x, lens.w*abs(1.0 - lens.z/d)); }
void main() {
    vec2 texel = rect.zw;
    vec2 uv = (gl_FragCoord.xy-rect.xy)*texel;
    float dc = meters(texture2D(depthMap,uv).r);
    float cc = coc(dc);
    vec3 center = texture2D(scene,uv).rgb;
    float radius = limits.x;
    if (radius < 0.75) { gl_FragColor = vec4(center,1.0); return; }
    vec3 sum = center;
    float weight = 1.0;
    for (int i = 0; i < 48; ++i) {
        float r = radius*sqrt((float(i)+0.5)/48.0);
        float t = float(i)*2.39996323;
        // Window rows run upward: mirror the tap pattern's y as Vulkan sees it.
        vec2 o = vec2(cos(t),-sin(t))*r;
        vec2 su = clamp(uv + o*texel, 0.5*texel, vec2(1.0)-0.5*texel);
        float ds = meters(texture2D(depthMap,(floor(su/texel)+0.5)*texel).r);
        float cs = coc(ds);
        if (ds > dc) cs = min(cs, max(cc, 0.0));
        float w = smoothstep(-0.75, 0.75, cs - r + 0.5);
        if (w <= 0.0) continue;
        float lod = clamp(log2(max(cs*0.35,1.0)), 0.0, limits.y);
        sum += texture2D(scene,su,lod).rgb*w;
        weight += w;
    }
    gl_FragColor = vec4(sum/weight,1.0);
}
"""
   mut int dof_program=0,dof_color=0,dof_depth=0,dof_w=0,dof_h=0
   mut int dof_rect= -1,dof_lens= -1,dof_limits= -1
   mut bool dof_failed=false,dof_warm=false
   mut f64 focus_now=4.0,focus_target=4.0
   mut int focus_tick=0
   mut ptr storage=0
   mut int program=0,texture=0,width=0,height=0,rect_slot= -1
   mut bool failed=false
   fn _attach(int kind,str source,int dest) bool {
      def shader=glCreateShader(kind)
      if !shader { return false }
      def ptr buffer=zalloc(source.len+1)
      if !buffer { glDeleteShader(shader) return false }
      memcpy(buffer,source,source.len)
      store64_h(storage,buffer,0)
      store32(storage,source.len,8)
      glShaderSource(shader,1,storage,storage+8)
      free(buffer)
      glCompileShader(shader)
      glGetShaderiv(shader,0x8B81,storage+16)
      def ok=load32(storage,16)!=0
      if ok { glAttachShader(dest,shader) }
      else {
         def ptr log=zalloc(2048)
         if log { glGetShaderInfoLog(shader,2047,0,log) print("[gl] post shader",text.cstr_to_str(log)) free(log) }
      }
      glDeleteShader(shader)
      ok
   }
   fn _program(str fragment) int {
      def int id=glCreateProgram()
      if !id { return 0 }
      if !_attach(0x8B31,_vertex,id) || !_attach(0x8B30,fragment,id) { glDeleteProgram(id) return 0 }
      glLinkProgram(id)
      glGetProgramiv(id,0x8B82,storage+16)
      if !load32(storage,16) { glDeleteProgram(id) return 0 }
      id
   }
   fn _ensure() bool {
      if failed { return false }
      if program { return true }
      if !storage { storage=zalloc(64) }
      if !storage { return false }
      program=_program(_fragment)
      if !program { failed=true return false }
      glUseProgram(program)
      glUniform1i(glGetUniformLocation(program,cstr("scene")),0)
      rect_slot=glGetUniformLocation(program,cstr("rect"))
      glUseProgram(0)
      true
   }
   fn release() {
      if program { glDeleteProgram(program) }
      if dof_program { glDeleteProgram(dof_program) }
      if style_program { glDeleteProgram(style_program) }
      if water_program { glDeleteProgram(water_program) }
      water_program=0 water_failed=false
      style_program=0 style_failed=false
      if texture && storage { glDeleteTextures(1,storage+24) }
      if dof_color && storage { glDeleteTextures(1,storage+48) }
      if dof_depth && storage { glDeleteTextures(1,storage+52) }
      if storage { free(storage) }
      storage=0 program=0 texture=0 width=0 height=0 failed=false
      dof_program=0 dof_color=0 dof_depth=0 dof_w=0 dof_h=0 dof_failed=false dof_warm=false focus_tick=0
   }
   fn _metres(f64 d,ptr proj,f64 far) f64 {
      ;; Column-major GL_PROJECTION: row r, column c at 4*(c*4+r).
      def f64 r2x=load32_f32(proj,8),r2y=load32_f32(proj,24),r2z=load32_f32(proj,40),r2w=load32_f32(proj,56)
      def f64 r3x=load32_f32(proj,12),r3y=load32_f32(proj,28),r3z=load32_f32(proj,44),r3w=load32_f32(proj,60)
      def f64 a=(r2x*r3x+r2y*r3y+r2z*r3z)/max(r3x*r3x+r3y*r3y+r3z*r3z,1e-12)
      def f64 b=r2w-a*r3w
      if !(d>=0.0) || d>=0.999999 { return far }
      def f64 v=b/((d*2.0-1.0)-a)
      v>0.0 ? v : far
   }
   fn _autofocus(int x,int y,int w,int h,f64 far) f64 {
      ;; dof.ny: a 5x5 grid over the central 6% of the height; the nearer
      ;; third wins (index 8 of 25 sorted).
      def int step=max(1,int(float(h)*0.015))
      def ptr px=zalloc(4+64+25*8)
      if !px { return focus_target }
      glGetFloatv(0x0BA7,px+4)
      mut int n=0
      for j in range(5) {
         for i in range(5) {
            glReadPixels(x+w/2+(i-2)*step,y+h/2+(j-2)*step,1,1,0x1902,0x1406,px)
            def f64 v=_metres(load32_f32(px,0),px+4,far)
            mut int k=n
            while k>0 && load64_f64(px+68,(k-1)*8)>v {
               store64_f64(px+68,load64_f64(px+68,(k-1)*8),k*8)
               k-=1
            }
            store64_f64(px+68,v,k*8)
            n+=1
         }
      }
      def f64 pick=load64_f64(px+68,64)
      free(px)
      min(pick,far*0.5)
   }
   fn _dof_targets(int w,int h) bool {
      if dof_color && w==dof_w && h==dof_h { return true }
      if !dof_color { glGenTextures(1,storage+48) dof_color=load32(storage,48) }
      if !dof_depth { glGenTextures(1,storage+52) dof_depth=load32(storage,52) }
      glBindTexture(texture2d,dof_color)
      glTexImage2D(texture2d,0,0x8058,w,h,0,0x1908,0x1401,0)
      glTexParameteri(texture2d,0x2801,0x2703)
      glTexParameteri(texture2d,0x2800,0x2601)
      glTexParameteri(texture2d,0x2802,0x812F)
      glTexParameteri(texture2d,0x2803,0x812F)
      glTexParameteri(texture2d,0x813D,5)
      glGenerateMipmap(texture2d)
      glBindTexture(texture2d,dof_depth)
      glTexImage2D(texture2d,0,0x81A6,w,h,0,0x1902,0x1405,0)
      glTexParameteri(texture2d,0x2801,0x2600)
      glTexParameteri(texture2d,0x2800,0x2600)
      glTexParameteri(texture2d,0x2802,0x812F)
      glTexParameteri(texture2d,0x2803,0x812F)
      glTexParameteri(texture2d,0x884C,0)
      dof_w=w dof_h=h
      true
   }
   fn dof(f64 near,f64 far,bool ortho=false) bool {
      "Blur the completed scene by depth around the autofocus distance, as effects/dof.ny."
      if ortho || dof_failed || !(near>0.0) || !(far>near) { return false }
      if !storage { storage=zalloc(64) }
      if !storage { return false }
      if !dof_program {
         dof_program=_program(_dof_fragment)
         if !dof_program { dof_failed=true return false }
         glUseProgram(dof_program)
         glUniform1i(glGetUniformLocation(dof_program,cstr("scene")),0)
         glUniform1i(glGetUniformLocation(dof_program,cstr("depthMap")),1)
         dof_rect=glGetUniformLocation(dof_program,cstr("rect"))
         dof_lens=glGetUniformLocation(dof_program,cstr("lens"))
         dof_limits=glGetUniformLocation(dof_program,cstr("limits"))
         glUseProgram(0)
      }
      glGetIntegerv(0x0BA2,storage+32)
      def int x=load32(storage,32),y=load32(storage,36),w=load32(storage,40),h=load32(storage,44)
      if w<=0 || h<=0 { return false }
      ;; Focus: fixed, or eased toward the centre depth in diopters.
      def int now=ticks()
      def f64 dt=focus_tick>0 ? min(0.25,max(0.0,float(now-focus_tick)/1000000000.0)) : 0.0
      focus_tick=now
      def str fixed_env=profile.env_trim_cached("NY_DOF_FOCUS")
      def f64 fixed=fixed_env.len>0 ? float(fixed_env) : 0.0
      if fixed>0.0 {
         focus_target=fixed
         focus_now=fixed
      } else {
         if dof_warm {
            def f64 aim=_autofocus(x,y,w,h,far)
            if abs(aim-focus_target)>0.015*focus_target { focus_target=aim }
         }
         def f64 a=1.0/max(near,focus_now),b=1.0/max(near,focus_target)
         focus_now=1.0/max(1.0/far,a+(b-a)*(1.0-exp(-dt*6.0)))
      }
      def str ap=profile.env_trim_cached("NY_DOF_APERTURE")
      def f64 scale=ap.len>0 ? float(ap) : 1.0
      glPushAttrib(0x000fffff)
      glActiveTexture(0x84C1)
      _dof_targets(w,h)
      glBindTexture(texture2d,dof_depth)
      glCopyTexSubImage2D(texture2d,0,0,0,x,y,w,h)
      glActiveTexture(0x84C0)
      glBindTexture(texture2d,dof_color)
      color_resolve.copy_color(x,y,w,h)
      glGenerateMipmap(texture2d)
      dof_warm=true
      glDisable(0x0B71) glDisable(0x0BE2) glDisable(0x0C11) glDisable(0x0B44)
      glDepthMask(0)
      glUseProgram(dof_program)
      glUniform4f(dof_rect,float(x),float(y),1.0/float(w),1.0/float(h))
      glUniform4f(dof_lens,near,far,focus_now,float(h)*0.006*scale)
      glUniform4f(dof_limits,min(48.0,float(h)*0.010*max(1.0,scale)),5.0,0.0,0.0)
      glRectf(-1.0,-1.0,1.0,1.0)
      glUseProgram(0)
      glPopAttrib()
      true
   }
   mut int style_program=0
   mut bool style_failed=false
   mut list style_slots=[]
   def list _HEADS=["h0","h1","h2","eye","rx","ry","rz"]
   mut int water_program=0
   mut bool water_failed=false
   mut list water_slots=[]
   fn style(ptr words) bool {
      if liquid_fx.pending.len>0 { _=liquid(words,liquid_fx.pending) }
      _color_pass(words,[])
   }
   fn liquid(ptr words,list params) bool {
      params.len==39 && color_resolve.samples()<=1 && _color_pass(words,params)
   }
   fn _color_pass(ptr words,list params) bool {
      "Lay the look (viewer/effects/style.ny) over the finished scene in the current viewport."
      def bool wet=params.len>0
      mut int program=wet ? water_program : style_program
      mut list slots=wet ? water_slots : style_slots
      if wet ? water_failed : style_failed { return false }
      if !storage { storage=zalloc(64) }
      if !storage { return false }
      if !program {
         program=_program(wet ? look.liquid_source(true) : look.source(true))
         if !program { if wet { water_failed=true } else { style_failed=true } return false }
         glUseProgram(program)
         glUniform1i(glGetUniformLocation(program,cstr("scene")),0)
         glUniform1i(glGetUniformLocation(program,cstr("depthMap")),1)
         slots=[glGetUniformLocation(program,cstr("rect"))]
         for name in _HEADS { slots=slots.append(glGetUniformLocation(program,cstr(to_str(name)))) }
         for i in range(wet ? 9 : (look.count()+3)/4) { slots=slots.append(glGetUniformLocation(program,cstr((wet ? "water[" : "knob[")+to_str(i)+"]"))) }
         if wet { water_program=program water_slots=slots } else { style_program=program style_slots=slots }
         glUseProgram(0)
      }
      glGetIntegerv(0x0BA2,storage+32)
      def int x=load32(storage,32),y=load32(storage,36),w=load32(storage,40),h=load32(storage,44)
      if w<=0 || h<=0 { return false }
      store32_f32(words,0.0,0) store32_f32(words,(wet || look.wants_depth()) ? 1.0 : -1.0,4)
      store32_f32(words,float(w),40) store32_f32(words,float(h),44)
      glPushAttrib(0x000fffff)
      glActiveTexture(0x84C1)
      _dof_targets(w,h)
      glBindTexture(texture2d,dof_depth)
      if wet || look.wants_depth() { glCopyTexSubImage2D(texture2d,0,0,0,x,y,w,h) }
      glActiveTexture(0x84C0)
      glBindTexture(texture2d,dof_color)
      color_resolve.copy_color(x,y,w,h)
      ;; The lens keeps a mip chain here; this pass reads whole pixels.
      glTexParameteri(texture2d,0x2801,0x2601)
      glDisable(0x0B71) glDisable(0x0BE2) glDisable(0x0C11) glDisable(0x0B44)
      glDepthMask(0)
      glUseProgram(program)
      glUniform4f(int(slots[0]),float(x),float(y),1.0/float(w),1.0/float(h))
      for i in range(7) {
         if wet && i==1 { glUniform4f(int(slots[2]),load32_f32(words,16),load32_f32(words,20),float(params[36]),float(params[37])) continue }
         if wet && i==2 { glUniform4f(int(slots[3]),float(params[38]),-1.0,float(w),float(h)) continue }
         glUniform4f(int(slots[1+i]),load32_f32(words,16*i),load32_f32(words,16*i+4),load32_f32(words,16*i+8),load32_f32(words,16*i+12))
      }
      if wet {
         for i in range(9) {
            glUniform4f(int(slots[8+i]),float(params[4*i]),float(params[4*i+1]),float(params[4*i+2]),float(params[4*i+3]))
         }
      }
      def int n=wet ? 0 : look.count()
      for i in range((n+3)/4) {
         glUniform4f(int(slots[8+i]),look.knob(4*i),4*i+1<n ? look.knob(4*i+1) : 0.0,4*i+2<n ? look.knob(4*i+2) : 0.0,4*i+3<n ? look.knob(4*i+3) : 0.0)
      }
      glRectf(-1.0,-1.0,1.0,1.0)
      glUseProgram(0)
      glTexParameteri(texture2d,0x2801,0x2703)
      glPopAttrib()
      true
   }
   fn fxaa() bool {
      "Filter the completed scene in the current viewport once, before overlays."
      ;; Multisampled windows are already antialiased. As on Vulkan, the
      ;; filter needs a single-sample scene and would only soften it.
      if color_resolve.samples()>1 || !_ensure() { return false }
      glGetIntegerv(0x0BA2,storage+32)
      def int x=load32(storage,32),y=load32(storage,36),w=load32(storage,40),h=load32(storage,44)
      if w<=0 || h<=0 { return false }
      glPushAttrib(0x000fffff)
      glActiveTexture(0x84C0)
      if !texture || w!=width || h!=height {
         if !texture { glGenTextures(1,storage+24) texture=load32(storage,24) }
         glBindTexture(texture2d,texture)
         glTexImage2D(texture2d,0,0x8058,w,h,0,0x1908,0x1401,0)
         glTexParameteri(texture2d,0x2801,0x2601)
         glTexParameteri(texture2d,0x2800,0x2601)
         glTexParameteri(texture2d,0x2802,0x812F)
         glTexParameteri(texture2d,0x2803,0x812F)
         width=w height=h
      } else { glBindTexture(texture2d,texture) }
      color_resolve.copy_color(x,y,w,h)
      glDisable(0x0B71) glDisable(0x0BE2) glDisable(0x0C11) glDisable(0x0B44)
      glDepthMask(0)
      glUseProgram(program)
      glUniform4f(rect_slot,float(x),float(y),1.0/float(w),1.0/float(h))
      glRectf(-1.0,-1.0,1.0,1.0)
      glUseProgram(0)
      glPopAttrib()
      true
   }
} #else {
   fn fxaa() bool { false }
   fn dof(f64 near,f64 far,bool ortho=false) bool { false }
   fn style(ptr words) bool { false }
   fn liquid(ptr words,list params) bool { false }
   fn release() {}
}
