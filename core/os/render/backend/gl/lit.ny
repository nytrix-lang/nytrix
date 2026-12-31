;; The Vulkan lit shader (lit.frag.glsl) on the OpenGL 4.5 compatibility
;; profile: the same source, rewritten at load time, with the same packed
;; material words and the same std140 scene block. Every material extension,
;; the solid and effect surfaces, contact AO, bounce, bloom and refraction
;; therefore follow Vulkan. gl/inspect.ny falls back to compat.frag.glsl when
;; the driver cannot build it.
module core.os.render.backend.gl.lit(program,WORDS,on,ready,failed,begin_view,resume,end_view,material,begin_pass,end_pass,pass_id,
   capture_scene,clear_capture,set_unit_scale,release,gl_source,sampler_calls,sun,eye,nested,nest,portal_current,portal_capture,bind_portal,portal_clip,tex_words,reset_frame_counters,prog_binds,tex_binds,invalidate_unit0)
use core
use core.mem
use core.common as cmn
use core.str as text
use core.math (max,min,pow)
use core.os (file_read)
use core.os.path as path
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.base.diagnostics.dump as profile

;; Material words as state.ny stores them: the lit push constant from byte
;; 128 (word 0 = isMask) to 256.
def int WORDS=32

;; Sampler slots, also the texture units.
def int S_BASE=0,S_NORMAL=1,S_OCC=2,S_SUN=3,S_ENV=4,S_ENV_SPEC=5,S_MR=6,S_EMISSIVE=7,S_EXT2=8,S_VIEW=9,S_RADIANCE=10,S_SCENE=11,S_PORTAL=12
def int SLOTS=13

;; std140 size of the scene block in display.glsl.
def int SCENE_BYTES=14896
def int LIGHTS=128
mut bool on=false
mut int program=0
mut int _using= -1

;; True while a window or scope draws the world from another eye: it reuses
;; the main view's shadows, depth and radiance, as the Vulkan capture does.
mut bool nested=false

;; Programs, their uniform slots, and the view whose eye each one holds.
;; Kept out of the #linux block: a list literal there starts empty.
;; Five words per program: GL name, the nyWords, nyEye and nySrgb locations
;; and the eye serial last sent. Raw memory: a typed int stored by index into
;; a module list is not tagged there, so odd names and locations read halved.
mut ptr table=0
def int NAME=0,WORDS_AT=4,EYE_AT=8,SRGB_AT=12,EYE_SENT=16

fn _entry(int kind,int field) int { table ? int(load32(table,kind*20+field)) : 0 }
mut bool failed=false
mut int pass_id=0
mut f64 _unit=1.0

fn set_unit_scale(f64 scale) { _unit=scale>0.0 ? scale : 1.0 }

fn _slot_of(str name,str source,int at) int {
   "The fixed unit behind one index expression of lit.frag.glsl."
   if name=="normalIndex" { return S_NORMAL }
   if name=="occIndex" { return S_OCC }
   if name=="mrWord - 1u" { return S_MR }
   if name=="emissiveIndex" { return S_EMISSIVE }
   if name=="ext2Index" { return S_EXT2 }
   if name=="uint(imageIndex)" { return S_PORTAL }
   if name=="uint(sceneIndex)" { return S_SCENE }
   if name=="uint(color)" { return S_RADIANCE }
   if name=="uint(depth)" { return S_VIEW }
   if name=="uint(envIndex)" { return at>text.find(source,"vec3 sampleEnvSpec(") ? S_ENV_SPEC : S_ENV }
   if name=="uint(id)" {
      if at>text.find(source,"float depthAt(") && at<text.find(source,"float viewDepthEncoded(") { return S_SUN }
      return text.find(text._substr(source,at,at+90),"roughness*10.0")>=0 ? S_RADIANCE : S_VIEW
   }
   S_BASE
}

fn sampler_calls(str s) str {
   "Gives every sampler access its fixed unit. Indexing with a variable makes
   the driver compile each read once per unit."
   def str key="texSamplers[nonuniformEXT("
   mut list parts=[]
   mut int from=0
   mut int at=text.find(s,key)
   while at>=0 {
      def int close=text.find_from(s,")]",at)
      def int unit=_slot_of(text._substr(s,at+key.len,close),s,at)
      ;; Filtered material reads also decode sRGB bytes.
      if at>=8 && text._substr(s,at-8,at)=="texture(" {
         parts=parts.append(text._substr(s,from,at-8)).append("nyTex("+to_str(unit)+"u")
      } else { parts=parts.append(text._substr(s,from,at)).append("texSamplers["+to_str(unit)+"]") }
      from=close+2
      at=text.find_from(s,key,from)
   }
   parts=parts.append(text._substr(s,from,s.len))
   text.join(parts,"")
}

fn _swap(str s,str a,str b) str {
   if text.find(s,a)<0 { print("[gl] lit.frag.glsl changed, not found:",text._substr(a,0,60)) failed=true return s }
   replace(s,a,b)
}

fn _defines() str {
   ;; The Vulkan lit pipeline's opt-in fog (vk/pipeline/mod.ny), same env.
   def int far=cmn.env_int_clamped("NYTRIX_VK_FOG_FAR",0,0,1000000)
   if far<=0 { return "" }
   def int r=cmn.env_int_clamped("NYTRIX_VK_FOG_R",100,0,255)
   def int g=cmn.env_int_clamped("NYTRIX_VK_FOG_G",115,0,255)
   def int b=cmn.env_int_clamped("NYTRIX_VK_FOG_B",135,0,255)
   def int near=cmn.env_int_clamped("NYTRIX_VK_FOG_NEAR_PERCENT",75,0,95)
   "#define NY_VK_FOG_FAR float("+to_str(far)+")\n#define NY_VK_FOG_NEAR_FRACTION (float("+to_str(near)+
   ")/100.0)\n#define NY_VK_FOG_COLOR vec3(float("+to_str(r)+")/255.0,float("+to_str(g)+")/255.0,float("+to_str(b)+")/255.0)\n"
}

;; One program per job, so each holds only the code it runs: the full and the
;; plain metallic/roughness material (Vulkan's NY_LIT_FAST), each with and
;; without the radiance pass, and the view depth pass.
def int FULL=0,FAST=1,DEPTH=2,FULL_RADIANCE=3,FAST_RADIANCE=4
def int PROGRAMS=5

fn gl_source(str source,int kind=0) str {
   "Rewrites the include-expanded Vulkan fragment shader for desktop GL."
   mut str s=source
   def int pass=kind==DEPTH ? 2 : (kind>=FULL_RADIANCE ? 3 : 0)
   def bool fast=kind==FAST || kind==FAST_RADIANCE || kind==DEPTH
   s=_swap(s,"int geometryPass = (pc.isMask >> 8) & 7 ;","const int geometryPass = "+to_str(pass)+" ;")
   s=_swap(s,"#version 450","#version 450 compatibility\n#define NY_GL 1\n#define packed nyPacked\n"+(fast ? "#define NY_LIT_FAST 1\n" : "")+_defines())
   s=_swap(s,"#extension GL_GOOGLE_include_directive : require","")
   s=_swap(s,"#extension GL_EXT_nonuniform_qualifier : enable","#define nonuniformEXT(x) (x)")
   ;; Vulkan rows run down the screen.
   s=_swap(s,"layout(location=0) in vec4 vColor ;","layout(origin_upper_left) in vec4 gl_FragCoord ;\nlayout(location=0) in vec4 vColor ;")
   s=_swap(s,"layout(set=1, binding=0, std140) uniform SceneBlock","layout(binding=3, std140) uniform SceneBlock")
   ;; Push constants: 32 words from byte 128, the matrix from GL state.
   s=_swap(s,"layout(push_constant, std430) uniform PCB { PCD pcg ; } ;",
      """uniform uvec4 nyWords[8] ;
uniform vec3 nyEye ;
uniform uint nySrgb ;
PCD nyPush(){
  PCD p ;
  p.vp=gl_ProjectionMatrix ; p.model=gl_ModelViewMatrix ;
  p.isMask=int(nyWords[0].x) ; p.isUnlit=int(nyWords[0].y) ; p.baseColor=nyWords[0].z ; p.material=nyWords[0].w ;
  p.viewportW=int(nyWords[1].x) ; p.viewportH=int(nyWords[1].y) ; p.bsdf4Packed=nyWords[1].z ; p.bsdf5Packed=nyWords[1].w ;
  p.camPosX=nyEye.x ; p.camPosY=nyEye.y ; p.camPosZ=nyEye.z ; p.emissivePacked=nyWords[2].w ;
  p.emissiveTexIndex=nyWords[3].x ; p.baseTexIndex=nyWords[3].y ; p.alphaPacked=nyWords[3].z ; p.occlusionTexIndex=nyWords[3].w ;
  p.bsdf0Packed=nyWords[4].x ; p.bsdf1Packed=nyWords[4].y ; p.bsdf2Packed=nyWords[4].z ; p.bsdf3Packed=nyWords[4].w ;
  p.baseUvXf0=nyWords[5].x ; p.baseUvXf1=nyWords[5].y ; p.normalUvXf0=nyWords[5].z ; p.normalUvXf1=nyWords[5].w ;
  p.mrUvXf0=nyWords[6].x ; p.mrUvXf1=nyWords[6].y ; p.occlusionUvXf0=nyWords[6].z ; p.occlusionUvXf1=nyWords[6].w ;
  p.emissiveUvXf0=nyWords[7].x ; p.emissiveUvXf1=nyWords[7].y ; p.normalTexIndex=nyWords[7].z ; p.mrTexIndex=nyWords[7].w ;
  return p ;
}""")
   s=_swap(s,"  pc = pcg ;","  pc = nyPush() ;")
   s=_swap(s,"pc.isMask = pcg.isMask & ~0x10000000 ;","")
   s=_swap(s,"layout(set = 1, binding = 1, std430) readonly buffer PartDataBuf { PartData parts[] ; } ;",
      "layout(binding = 7, std430) readonly buffer PartDataBuf { PartData parts[] ; } ;")
   s=_swap(s,"layout(set=0, binding=0) uniform sampler2D texSamplers[1024] ;",
      """uniform sampler2D texSamplers["""+to_str(SLOTS)+"""] ;
vec3 srgbToLinear(vec3 c) ;
vec4 nyDecode(vec4 c,uint slot){
  if((nySrgb&(1u<<slot))!=0u){ c.rgb=srgbToLinear(c.rgb) ; }
  return c ;
}
#define nyTex(slot,uv) nyDecode(texture(texSamplers[slot],uv),slot)
// Images drawn or copied by GL keep their first row at the bottom.
vec2 nyRow(vec2 uv){ return vec2(uv.x,1.0-uv.y) ; }""")
   ;; dFdy follows the window rows, which run upward here.
   s=replace(s,"dFdy(","nyDdy(")
   s=_swap(s,"const float PI = 3.141592653589793 ;","#define nyDdy(x) (-dFdy(x))\nconst float PI = 3.141592653589793 ;")
   ;; The GL cascade atlas holds three full size tiles.
   s=_swap(s,"bool quarter=planeHeight!=3*full.y;","bool quarter=false;")
   s=_swap(s,"vec2 rg = round(texelFetch(texSamplers[nonuniformEXT(uint(id))],clamp(px,ivec2(0),sz-1),0).rg*255.0);",
      "px=clamp(px,ivec2(0),sz-1); px.y=sz.y-1-px.y;\n  vec2 rg = round(texelFetch(texSamplers[nonuniformEXT(uint(id))],px,0).rg*255.0);")
   s=_swap(s,"vec2 uv = gl_FragCoord.xy / vec2(textureSize(texSamplers[nonuniformEXT(uint(id))],0)) ;",
      "vec2 uv = nyRow(gl_FragCoord.xy / vec2(textureSize(texSamplers[nonuniformEXT(uint(id))],0))) ;")
   s=_swap(s,"textureLod(texSamplers[nonuniformEXT(uint(color))],uv,","textureLod(texSamplers[nonuniformEXT(uint(color))],nyRow(uv),")
   s=_swap(s,"textureLod(texSamplers[nonuniformEXT(uint(id))],uv,roughness*10.0)","textureLod(texSamplers[nonuniformEXT(uint(id))],nyRow(uv),roughness*10.0)")
   s=_swap(s,"textureLod(texSamplers[nonuniformEXT(uint(sceneIndex))], clamp(uv, vec2(0.0), vec2(1.0)), lod)",
      "textureLod(texSamplers[nonuniformEXT(uint(sceneIndex))], nyRow(clamp(uv, vec2(0.0), vec2(1.0))), lod)")
   ;; Portal views are captured in GL rows.
   s=_swap(s,"ivec2(gl_FragCoord.xy), 0).rgb, 1.0);","ivec2(gl_FragCoord.x,float(textureSize(texSamplers[nonuniformEXT(uint(imageIndex))],0).y)-gl_FragCoord.y), 0).rgb, 1.0);")
   ;; Either environment map, by a branch rather than a sampler index.
   s=_swap(s,"textureLod(texSamplers[nonuniformEXT(uint(texIndex))], dirToLatLongUv(normalize(d)), lod).rgb",
      "(texIndex=="+to_str(S_ENV)+" ? textureLod(texSamplers["+to_str(S_ENV)+"], dirToLatLongUv(normalize(d)), lod) : textureLod(texSamplers["+to_str(S_ENV_SPEC)+"], dirToLatLongUv(normalize(d)), lod)).rgb")
   ;; Vulkan-only inputs: baked voxels, surfels, the Hi-Z pyramid, the light
   ;; prepass, virtual textures and the single sun map. Constants let the
   ;; driver drop their code.
   s=replace(s,"scene.voxelAtlas","vec4(0.0)")
   s=replace(s,"scene.shadowOptions.w","0.0")
   s=replace(s,"scene.shadowOptions.y","0.0")
   s=replace(s,"scene.targets.x","0.0")
   s=replace(s,"scene.lightPrepassCamera","vec4(0.0)")
   s=replace(s,"scene.lightPrepassVP","mat4(1.0)")
   s=replace(s,"scene.lightPrepass","uvec4(0u)")
   s=_swap(s,"(pc.baseTexIndex & 0x00800000u) != 0u ? virtualBaseSample(","false ? virtualBaseSample(")
   sampler_calls(s)
}

#linux {
   #link "libGL.so"
   extern "" {
      fn glCreateShader(u32 kind) u32
      fn glShaderSource(u32 shader,i32 count,ptr strings,ptr lengths)
      fn glCompileShader(u32 shader)
      fn glGetShaderiv(u32 shader,u32 key,ptr out)
      fn glGetString(u32 name) ptr
      fn glGetShaderInfoLog(u32 shader,i32 size,ptr len,ptr log)
      fn glDeleteShader(u32 shader)
      fn glCreateProgram() u32
      fn glAttachShader(u32 program,u32 shader)
      fn glLinkProgram(u32 program)
      fn glGetProgramiv(u32 program,u32 key,ptr out)
      fn glGetProgramInfoLog(u32 program,i32 size,ptr len,ptr log)
      fn glDeleteProgram(u32 program)
      fn glUseProgram(u32 program)
      fn glGetUniformLocation(u32 program,ptr name) i32
      fn glUniform1i(i32 loc,i32 value)
      fn glUniform1ui(i32 loc,u32 value)
      fn glUniform3f(i32 loc,f32 x,f32 y,f32 z)
      fn glUniform1iv(i32 loc,i32 count,ptr values)
      fn glUniform4uiv(i32 loc,i32 count,ptr values)
      fn glGenBuffers(i32 count,ptr names)
      fn glDeleteBuffers(i32 count,ptr names)
      fn glBindBuffer(u32 target,u32 buffer)
      fn glBufferData(u32 target,i64 size,ptr data,u32 usage)
      fn glBufferSubData(u32 target,i64 offset,i64 size,ptr data)
      fn glBindBufferBase(u32 target,u32 index,u32 buffer)
      fn glGenTextures(i32 count,ptr names)
      fn glDeleteTextures(i32 count,ptr names)
      fn glActiveTexture(u32 unit)
      fn glBindTexture(u32 target,u32 texture)
      fn glTexParameteri(u32 target,u32 property,i32 value)
      fn glTexImage2D(u32 target,i32 level,i32 internal,i32 width,i32 height,i32 border,u32 format,u32 typ,ptr data)
      fn glCopyTexSubImage2D(u32 target,i32 level,i32 x,i32 y,i32 sx,i32 sy,i32 w,i32 h)
      fn glGenerateMipmap(u32 target)
      fn glGenFramebuffers(i32 count,ptr names)
      fn glBindFramebuffer(u32 target,u32 buffer)
      fn glDeleteFramebuffers(i32 count,ptr names)
      fn glFramebufferTexture2D(u32 target,u32 slot,u32 kind,u32 texture,i32 level)
      fn glCheckFramebufferStatus(u32 target) u32
      fn glDrawBuffer(u32 buffer)
      fn glReadBuffer(u32 buffer)
      fn glGetIntegerv(u32 key,ptr out)
      fn glClearColor(f32 r,f32 g,f32 b,f32 a)
      fn glClearDepth(f64 depth)
      fn glClear(u32 mask)
      fn glDepthMask(u8 flag)
      fn glColorMask(u8 r,u8 g,u8 b,u8 a)
      fn glDisable(u32 cap)
      fn glEnable(u32 cap)
      fn glPushAttrib(u32 mask)
      fn glPopAttrib()
      fn glEnableVertexAttribArray(u32 slot)
      fn glDisableVertexAttribArray(u32 slot)
      fn glVertexAttribIPointer(u32 slot,i32 size,u32 typ,i32 stride,handle data)
   }
   def texture2d=0x0DE1,framebuffer=0x8D40,ubo_target=0x8A11
   ;; Normals and tangents are transformed as lit.vert.glsl does.
   def _vertex="""#version 450 compatibility
// Attribute 7 aliases no fixed-function array on any driver.
layout(location=7) in uint texWord ;
layout(location=0) out vec4 vColor ;
layout(location=1) out vec2 vUV ;
layout(location=2) out vec3 vNormal ;
layout(location=3) flat out uint vTexIndex ;
layout(location=4) out vec3 vWorldPos ;
layout(location=5) out vec4 vTangent ;
layout(location=6) out vec2 vUV2 ;
layout(location=7) flat out int vPartIdx ;
uniform uvec4 nyWords[8] ;
// Leaves of the block world (kinds 15 to 19) stir in the wind. The field is
// smooth over the crown, so no seam opens between its faces.
vec3 plantMove(vec3 at,vec3 eye,float t){
  float front=.5+.5*sin(dot(at.xz,vec2(.115,.073))-t*1.15+1.6*sin(dot(at.xz,vec2(-.031,.052))+t*.21));
  float far=1.-smoothstep(90.,170.,length(at-eye));
  return far*(.25+.75*front*front)*vec3(.075*sin(t*1.7+dot(at,vec3(.9,.55,.7))),.035*sin(t*2.3+dot(at,vec3(-.6,.4,.8))),
                                        .065*sin(t*1.4+dot(at,vec3(.5,-.45,1.))));
}
void main(){
  // The compatibility backend keeps the view-projection in GL_PROJECTION.
  vec4 wp = gl_ModelViewMatrix * gl_Vertex ;
  int plant = int(gl_MultiTexCoord0.x + .5) ;
  if(gl_MultiTexCoord0.y >= 0. && (nyWords[0].y & 4u) != 0u && (plant > 14 && plant < 20)){
    vec4 e = inverse(gl_ProjectionMatrix) * vec4(0.,0.,1.,0.) ;
    float unit = max(length(gl_ModelViewMatrix[0].xyz), 1e-6) ;
    vec3 low = vec3(0., gl_ModelViewMatrix[3].y, 0.) ;
    wp.xyz += unit * plantMove((wp.xyz-low)/unit, (e.xyz/e.w-low)/unit,float((nyWords[3].z >> 8u) & 65535u) / 64.) ;
  }
  vWorldPos = wp.xyz ;
  gl_Position = gl_ProjectionMatrix * wp ;
  mat3 m = mat3(gl_ModelViewMatrix) ;
  vNormal = transpose(inverse(m)) * gl_Normal ;
  vec4 t = gl_MultiTexCoord2 ;
  vTangent = vec4(m * t.xyz, determinant(m) < 0.0 ? -t.w : t.w) ;
  vColor = gl_Color ;
  vUV = gl_MultiTexCoord0.xy ;
  vUV2 = gl_MultiTexCoord1.xy ;
  vTexIndex = texWord ;
  vPartIdx = 0 ;
}
"""
   mut int view_serial=0
   mut f64 eye_x=0.0,eye_y=0.0,eye_z=0.0
   ;; scene: the std140 block; push: 32 words; names: GL object names.
   mut ptr scene=0,push=0,names=0
   mut int ubo=0,view_tex=0,radiance_tex=0,depth_buf=0,view_fbo=0,radiance_fbo=0,scene_tex=0
   mut int width=0,height=0,sun_tex=0,saved_draw=0,saved_read=0
   mut bool have_view=false,have_radiance=false,scene_live=false,dirty=false
   mut int env_word=0x7ff,env_spec_word=0x7ff,env_tex=0,env_spec_tex=0
   mut f64 bloom=0.0,contact=0.0,gain=0.0
   mut bool mirror=false
   fn ready() bool { on }
   fn _shader(int prog,int kind,str source,ptr scratch) bool {
      def id=glCreateShader(kind)
      if !id { return false }
      def ptr buffer=zalloc(source.len+1)
      if !buffer { glDeleteShader(id) return false }
      memcpy(buffer,source,source.len)
      store64_h(scratch,buffer,0)
      store32(scratch,source.len,8)
      glShaderSource(id,1,scratch,scratch+8)
      free(buffer)
      glCompileShader(id)
      glGetShaderiv(id,0x8B81,scratch)
      def ok=load32(scratch,0)!=0
      if ok { glAttachShader(prog,id) }
      else {
         memset(scratch,0,4096)
         glGetShaderInfoLog(id,4000,0,scratch)
         print("[gl] lit shader",kind,text.cstr_to_str(scratch))
      }
      glDeleteShader(id)
      ok
   }
   fn _source(int kind) str {
      mut str s=""
      match file_read(path.resolve_repo_asset("etc/assets/shaders/lit.frag.glsl")) {
         ok(source) -> { s=source }
         err(code) -> { print("[gl] missing lit.frag.glsl",code) return "" }
      }
      for part in ["display.glsl","portal.glsl","air.glsl","sunfilter.glsl","suncascade.glsl"] {
         match file_read(path.resolve_repo_asset("etc/assets/shaders/"+part)) {
            ok(shared) -> { s=replace(s,"#include \""+part+"\"",shared) }
            err(code) -> { print("[gl] missing shader",part,code) return "" }
         }
      }
      gl_source(s,kind)
   }
   fn _build(int kind) bool {
      def scratch=zalloc(4096)
      if !scratch { return false }
      defer { free(scratch) }
      def str frag=_source(kind)
      if frag.len==0 || failed { failed=true return false }
      def int prog=glCreateProgram()
      if !prog { failed=true return false }
      if !_shader(prog,0x8B31,_vertex,scratch) || !_shader(prog,0x8B30,frag,scratch) {
         glDeleteProgram(prog) failed=true
         return false
      }
      glLinkProgram(prog)
      glGetProgramiv(prog,0x8B82,scratch)
      if !load32(scratch,0) {
         glGetProgramInfoLog(prog,4000,0,scratch)
         print("[gl] lit link",kind,text.cstr_to_str(scratch))
         glDeleteProgram(prog) failed=true
         return false
      }
      store32(table,int(prog),kind*20+NAME) store32(table,-1,kind*20+EYE_SENT)
      store32(table,int(glGetUniformLocation(prog,cstr("nyWords"))),kind*20+WORDS_AT)
      store32(table,int(glGetUniformLocation(prog,cstr("nyEye"))),kind*20+EYE_AT)
      store32(table,int(glGetUniformLocation(prog,cstr("nySrgb"))),kind*20+SRGB_AT)
      glUseProgram(prog)
      for i in range(SLOTS) { store32(scratch,i,i*4) }
      glUniform1iv(glGetUniformLocation(prog,cstr("texSamplers")),SLOTS,scratch)
      true
   }
   ;; Mesa's CPU drivers can spend minutes compiling all five full
   ;; material programs. Use the compatibility shader there unless the
   ;; full path is explicitly requested. Reset the choice with the context.
   mut bool compatibility=false
   fn _init() bool {
      if program>0 { return true }
      if failed || compatibility { return false }
      def mode=profile.env_trim_cached("NY_GL_LIT")
      if mode=="0" { return false }
      if mode=="" {
         def raw=glGetString(0x1F01)
         def name=raw ? text.lower(text.cstr_to_str(raw)) : ""
         if text.find(name,"llvmpipe")>=0 || text.find(name,"softpipe")>=0 {
            compatibility=true
            return false
         }
      }
      ;; Build all of them before the first frame depends on any.
      if !table { table=zalloc(PROGRAMS*20) }
      if !table { failed=true return false }
      for kind in range(PROGRAMS) { if !_build(kind) { _drop_programs() return false } }
      scene=zalloc(SCENE_BYTES) push=zalloc(WORDS*4) names=zalloc(64)
      if !scene || !push || !names { failed=true return false }
      glGenBuffers(1,names)
      ubo=load32(names,0)
      program=_entry(FULL,NAME)
      true
   }
   fn _drop_programs() {
      for kind in range(PROGRAMS) {
         if _entry(kind,NAME)>0 { glDeleteProgram(_entry(kind,NAME)) }
         if table { store32(table,0,kind*20+NAME) }
      }
      program=0 _using= -1
   }
   mut ptr _last_push=0
   mut int _last_push_k= -1
   mut int _last_srgb= -1
   mut ptr _unit_tex=0
   mut int _active_unit= -1
   mut bool _ubo_allocated=false
   mut int _frame_prog_binds=0
   mut int _frame_tex_binds=0
   mut bool _words_enabled=false
   mut int _words_last_base= -1
   mut int _words_last_stride= -1
   fn reset_frame_counters() { _frame_prog_binds=0 _frame_tex_binds=0 }
   fn prog_binds() int { _frame_prog_binds }
   fn tex_binds() int { _frame_tex_binds }
   fn invalidate_unit0() { if _unit_tex { store32(_unit_tex,-1,0) } _active_unit= -1 }
   fn _reset_unit_cache() {
      if !_unit_tex { _unit_tex=malloc(64) }
      if _unit_tex { memset(_unit_tex,255,64) }
      _active_unit= -1
   }
   fn _use(int kind) {
      if _using!=kind {
         glUseProgram(_entry(kind,NAME))
         _using=kind
         _last_push_k= -1
         _last_srgb= -1
         _frame_prog_binds+=1
      }
      if _entry(kind,EYE_SENT)!=view_serial {
         glUniform3f(_entry(kind,EYE_AT),eye_x,eye_y,eye_z)
         store32(table,view_serial,kind*20+EYE_SENT)
      }
   }
   fn eye(f64 x,f64 y,f64 z) {
      "Moves the eye for the draws of a nested view."
      eye_x=x eye_y=y eye_z=z view_serial+=1
   }
   fn _bind(int slot,int tex) {
      if tex<=0 { return }
      if _unit_tex && slot>=0 && slot<16 && int(load32(_unit_tex,slot*4))==tex { return }
      if _active_unit!=slot { glActiveTexture(0x84C0+slot) _active_unit=slot }
      glBindTexture(texture2d,tex)
      if _unit_tex && slot>=0 && slot<16 { store32(_unit_tex,tex,slot*4) }
      _frame_tex_binds+=1
   }
   fn _restore_unit0() {
      if _active_unit!=0 { glActiveTexture(0x84C0) _active_unit=0 }
   }
   fn _units() {
      _bind(S_SUN,sun_tex) _bind(S_ENV,env_tex) _bind(S_ENV_SPEC,env_spec_tex)
      _bind(S_VIEW,view_tex) _bind(S_RADIANCE,radiance_tex) _bind(S_SCENE,scene_tex)
      _restore_unit0()
   }
   fn _upload() {
      glBindBuffer(ubo_target,ubo)
      if !_ubo_allocated {
         glBufferData(ubo_target,SCENE_BYTES,scene,0x88E8)
         _ubo_allocated=true
      } else {
         glBufferSubData(ubo_target,0,SCENE_BYTES,scene)
      }
      glBindBufferBase(ubo_target,3,ubo)
      dirty=false
   }
   fn _lights(ptr slab,int lights) {
      def int n=slab ? (lights>LIGHTS ? LIGHTS : lights) : 0
      ;; Scenes brighter than 128 at peak are scaled down together
      ;; (vk renderer._scene_light_exposure_from_peak).
      mut f64 peak=0.0
      for i in range(n) {
         def ptr q=slab+i*56
         def f64 v=load32_f32(q,24)*max(load32_f32(q,12),max(load32_f32(q,16),load32_f32(q,20)))
         if v>peak { peak=v }
      }
      def f64 scale=peak<=128.0 ? 1.0 : 128.0/peak
      mut int active=0
      for i in range(n) {
         def ptr p=slab+i*56
         def f64 power=load32_f32(p,24)*scale
         def int pos=i<8 ? i*16 : 848+48*(i-8)
         def int col=i<8 ? 128+i*16 : pos+16
         def int dir=i<8 ? 256+i*16 : pos+32
         for k in range(3) {
            store32_f32(scene,load32_f32(p,k*4),pos+k*4)
            store32_f32(scene,load32_f32(p,12+k*4)*power,col+k*4)
            store32_f32(scene,load32_f32(p,36+k*4),dir+k*4)
         }
         store32_f32(scene,float(load32(p,32)),pos+12)
         store32_f32(scene,load32_f32(p,28),col+12)
         store32_f32(scene,load32_f32(p,48),dir+12)
         if power>0.0 { active+=1 }
      }
      store32(scene,n,784) store32(scene,2,788) store32(scene,active,792) store32(scene,0,796)
   }
   fn begin_view(int view,ptr slab,int lights,f64 x,f64 y,f64 z,list key,f64 fill,list env,list spec,f64 unit,int w,int h,bool outdoor) bool {
      "Fills the scene block as postfx.prepare_scene and the Vulkan renderer do."
      on=false
      if !_init() { return false }
      _unit=unit>0.0 ? unit : 1.0
      if w!=width || h!=height { _free_targets() width=w height=h }
      memset(scene,0,SCENE_BYTES)
      _lights(slab,lights)
      contact=view==3 && lighting.contact==0.0 ? 1.0 : lighting.contact
      bloom=lighting.bloom
      mirror=lighting.reflections && view==0
      def bool skip_gi=outdoor && !mirror && view==0 && !profile.env_truthy_cached("NY_OUTDOOR_SSGI")
      gain=view==4 ? 1.0 : (view==0 && !lighting.sun_blocked && !skip_gi ? lighting.indirect : 0.0)
      store32_f32(scene,_unit,384)
      store32_f32(scene,lighting.exposure+float(key[6]),388)
      store32_f32(scene,float(lighting.tone),392)
      store32_f32(scene,float(lighting.shader_view(view)),396)
      store32_f32(scene,contact,472)
      store32_f32(scene,bloom,476)
      store32_f32(scene,float(key[0]),480)
      store32_f32(scene,float(key[1]),484)
      store32_f32(scene,float(key[2]),488)
      store32_f32(scene,lighting.sun_blocked ? 0.0 : float(key[4]),492)
      store32_f32(scene,lighting.red,496)
      store32_f32(scene,lighting.green,500)
      store32_f32(scene,lighting.blue,504)
      store32_f32(scene,lighting.overcast ? 1.0 : (fill<0.999 ? -1.0-max(fill,0.0) : 0.0),508)
      store32_f32(scene,lighting.radius,524)
      store32_f32(scene,lighting.sun_diameter,528)
      store32_f32(scene,float(lighting.screen_modes()),536)
      env_tex=int(env[0]) env_spec_tex=int(spec[0])
      env_word=env_tex>0 ? (S_ENV | (bool(env[2]) ? 0x400000 : 0)) : 0x7ff
      if env_spec_tex<=0 { env_spec_tex=env_tex }
      env_spec_word=int(spec[0])>0 ? (S_ENV_SPEC | (bool(spec[2]) ? 0x400000 : 0)) : 0x7ff
      have_view=false have_radiance=false scene_live=false
      sun_tex=0
      on=true
      eye(x,y,z)
      _using= -1
      _reset_unit_cache()
      _use(FULL)
      _units()
      _upload()
      true
   }
   fn sun(int atlas,ptr matrices,f64 split0,f64 split1,f64 blend0,f64 blend1,int w,int h,bool perspective) {
      "The cascade atlas of gl/shadow.ny: near, middle and far Vulkan clip matrices."
      if !on { return }
      memcpy(scene+624,matrices,128)
      memcpy(scene+400,matrices+128,64)
      store32_f32(scene,split0,752) store32_f32(scene,split1,756)
      store32_f32(scene,blend0,760) store32_f32(scene,blend1,764)
      store32_f32(scene,float(S_SUN+1),768)
      store32_f32(scene,float(w),772) store32_f32(scene,float(h),776)
      store32_f32(scene,perspective ? 1.0 : -1.0,780)
      sun_tex=atlas
      _bind(S_SUN,atlas)
      _restore_unit0()
      _upload()
      _using= -1
      _use(FULL)
   }
   fn _texture(int slot,int unit) int {
      glGenTextures(1,names+slot)
      def int id=load32(names,slot)
      glActiveTexture(0x84C0+unit)
      _active_unit=unit
      glBindTexture(texture2d,id)
      if _unit_tex && unit>=0 && unit<16 { store32(_unit_tex,id,unit*4) }
      glTexImage2D(texture2d,0,0x8058,width,height,0,0x1908,0x1401,0)
      glTexParameteri(texture2d,0x2801,0x2703)
      glTexParameteri(texture2d,0x2800,0x2601)
      glTexParameteri(texture2d,0x2802,0x812F)
      glTexParameteri(texture2d,0x2803,0x812F)
      glGenerateMipmap(texture2d)
      _restore_unit0()
      id
   }
   fn _free_targets() {
      if !names { return }
      if view_tex { glDeleteTextures(1,names+4) }
      if radiance_tex { glDeleteTextures(1,names+8) }
      if scene_tex { glDeleteTextures(1,names+12) }
      if depth_buf { glDeleteTextures(1,names+16) }
      if view_fbo { glDeleteFramebuffers(1,names+20) }
      if radiance_fbo { glDeleteFramebuffers(1,names+24) }
      for i in range(4) { if load32(names,40+i*4) { glDeleteTextures(1,names+40+i*4) store32(names,0,40+i*4) } }
      view_tex=0 radiance_tex=0 scene_tex=0 depth_buf=0 view_fbo=0 radiance_fbo=0
   }
   fn _target(int slot,int tex) int {
      if !depth_buf {
         glGenTextures(1,names+16)
         depth_buf=load32(names,16)
         glActiveTexture(0x84C0+S_VIEW)
         _active_unit=S_VIEW
         glBindTexture(texture2d,depth_buf)
         if _unit_tex { store32(_unit_tex,depth_buf,S_VIEW*4) }
         glTexImage2D(texture2d,0,0x81A6,width,height,0,0x1902,0x1405,0)
         glTexParameteri(texture2d,0x2801,0x2600)
         glTexParameteri(texture2d,0x2800,0x2600)
         _restore_unit0()
      }
      glGenFramebuffers(1,names+slot)
      def int id=load32(names,slot)
      glBindFramebuffer(framebuffer,id)
      glFramebufferTexture2D(framebuffer,0x8CE0,texture2d,tex,0)
      glFramebufferTexture2D(framebuffer,0x8D00,texture2d,depth_buf,0)
      glDrawBuffer(0x8CE0)
      glReadBuffer(0x8CE0)
      glCheckFramebufferStatus(framebuffer)==0x8CD5 ? id : 0
   }
   fn _wanted(int pass) bool {
      def bool radiance=mirror || gain>0.0
      if pass==2 { return lighting.trace_contacts() || contact>0.0 || bloom>0.0 || radiance }
      radiance && have_view
   }
   fn tex_words(bool enable,int base,int stride,int at) {
      "Points attribute 7 at each vertex's packed texture and tint word."
      if enable {
         if !_words_enabled { glEnableVertexAttribArray(7) _words_enabled=true }
         glVertexAttribIPointer(7,1,0x1405,stride,base+at)
      } else {
         if _words_enabled { glDisableVertexAttribArray(7) _words_enabled=false }
      }
   }
   fn begin_pass(int pass) bool {
      "Opens Vulkan geometry pass 2 (view depth and glow) or 3 (opaque radiance)."
      if !on || width<8 || height<8 || !_wanted(pass) { return false }
      glGetIntegerv(0x8CA6,names+32) glGetIntegerv(0x8CAA,names+36)
      saved_draw=load32(names,32) saved_read=load32(names,36)
      if pass==2 {
         if !view_tex { view_tex=_texture(4,S_VIEW) }
         if !view_fbo { view_fbo=_target(20,view_tex) }
         glBindFramebuffer(framebuffer,view_fbo)
      } else {
         if !radiance_tex { radiance_tex=_texture(8,S_RADIANCE) }
         if !radiance_fbo { radiance_fbo=_target(24,radiance_tex) }
         glBindFramebuffer(framebuffer,radiance_fbo)
      }
      if (pass==2 ? view_fbo : radiance_fbo)==0 {
         glBindFramebuffer(0x8CA9,saved_draw) glBindFramebuffer(0x8CA8,saved_read)
         print("[gl] View pass framebuffer unavailable")
         width=0
         return false
      }
      ;; Unwritten texels: pass 2 is infinitely far, pass 3 black.
      glPushAttrib(0x4000|0x0100|0x0800)
      glColorMask(1,1,1,1) glDepthMask(1) glClearDepth(1.0)
      if pass==2 { glClearColor(1.0,1.0,0.0,1.0) } else { glClearColor(0.0,0.0,0.0,1.0) }
      glClear(0x4100)
      glPopAttrib()
      pass_id=pass
      true
   }
   fn end_pass() {
      if pass_id==0 { return }
      def int unit=pass_id==2 ? S_VIEW : S_RADIANCE
      def int tid=pass_id==2 ? view_tex : radiance_tex
      glActiveTexture(0x84C0+unit)
      _active_unit=unit
      glBindTexture(texture2d,tid)
      if _unit_tex { store32(_unit_tex,tid,unit*4) }
      glGenerateMipmap(texture2d)
      _restore_unit0()
      glBindFramebuffer(0x8CA9,saved_draw) glBindFramebuffer(0x8CA8,saved_read)
      if pass_id==2 { have_view=true store32_f32(scene,float(S_VIEW+1),468) }
      else {
         have_radiance=true
         store32_f32(scene,float(S_RADIANCE+1),512)
         store32_f32(scene,gain,516)
         store32_f32(scene,mirror ? 1.0 : 0.0,520)
      }
      pass_id=0
      _upload()
   }
   fn capture_scene() bool {
      "Copies the opaque scene for refraction, with the Vulkan mip chain."
      if !on || width<8 { return false }
      if !scene_tex { scene_tex=_texture(12,S_SCENE) }
      glActiveTexture(0x84C0+S_SCENE)
      _active_unit=S_SCENE
      glBindTexture(texture2d,scene_tex)
      if _unit_tex { store32(_unit_tex,scene_tex,S_SCENE*4) }
      glCopyTexSubImage2D(texture2d,0,0,0,0,0,width,height)
      glGenerateMipmap(texture2d)
      _restore_unit0()
      scene_live=true
      true
   }
   fn clear_capture() { scene_live=false }
   fn _slot(int slot,int tex,int srgb) int {
      _bind(slot,tex)
      srgb!=0 ? (1<<slot) : 0
   }
   ;; `w` holds state.ny's unpacked material: the shader words with GL texture
   ;; names in 12 (emissive), 13 (base), 15 (occlusion), 30 (normal), 31
   ;; (ext2) and the high half of 3 (metallic-roughness). `decode` marks the
   ;; slots whose bytes are sRGB but not decoded by the texture unit.
   fn material(ptr w,int base,int emissive,int emissive_set,int occ,int occ_set,int vc_mode,bool unlit,int decode,int portal=0) {
      if !on { return }
      memcpy(push,w,WORDS*4)
      mut int srgb=0
      store32(push,pass_id<<8,0)
      store32(push,unlit ? 1 : 0,4)
      if scene_live { store32(push,0x80000000|(S_SCENE+1)|((env_word&0x7ff)<0x7ff ? ((S_ENV+1)<<11) : 0)|(env_word&0x400000),16) }
      else { store32(push,env_word,16) }
      store32(push,env_spec_word,20)
      ;; An opaque effect draw keeps Vulkan's tag word.
      def int alpha=load32(w,56)
      if alpha==0xef00 { store32(push,0xef02,56) }
      mut int flags=0
      if (vc_mode&1)!=0 { flags=flags|0x40000000 }
      if (vc_mode&4)!=0 { flags=flags|0x10000000 }
      if (vc_mode&2)!=0 { flags=flags|0x20000000 }
      if (vc_mode&8)!=0 { flags=flags|0x04000000 }
      if (vc_mode&16)!=0 { flags=flags|0x08000000 }
      if (vc_mode&32)!=0 { flags=flags|0x02000000 }
      if (vc_mode&64)!=0 { flags=flags|0x01000000 }
      if (vc_mode&128)!=0 { flags=flags|0x00400000 }
      if (vc_mode&256)!=0 { flags=flags|0x00200000 }
      if base>0 { srgb=srgb|_slot(S_BASE,base,decode&1) flags=flags|S_BASE } else { flags=flags|0x80000000 }
      store32(push,flags,52)
      def int mr=(load32(w,12)>>16)&0x7fff
      if mr>0 {
         srgb=srgb|_slot(S_MR,mr-1,decode&32)
         store32(push,(load32(w,12)&0x8000ffff)|((S_MR+1)<<16),12)
      }
      if emissive>0 {
         srgb=srgb|_slot(S_EMISSIVE,emissive,decode&2)
         store32(push,S_EMISSIVE|((emissive_set&1)<<16)|((emissive_set&2)<<16)|((emissive_set&4)<<16),48)
      } else { store32(push,0x80000000,48) }
      if occ>0 { srgb=srgb|_slot(S_OCC,occ,decode&4) store32(push,S_OCC|(occ_set==1 ? 0x10000 : 0),60) }
      else { store32(push,0x80000000,60) }
      def int nw=load32(w,120),nt=nw&0xffff
      if nt>0 && nt<65535 {
         srgb=srgb|_slot(S_NORMAL,nt,decode&64)
         store32(push,(nw&0xffee0000)|S_NORMAL|((load32(w,92)&0x40000000)!=0 ? 0x10000 : 0)|((decode&16)!=0 ? 0x100000 : 0),120)
      } else { store32(push,(nw&0xffee0000)|0xffff,120) }
      def int ew=load32(w,124)
      if (ew&0x80000000)==0 {
         def int et=ew&0xffff
         if et>0 && et<65535 { srgb=srgb|_slot(S_EXT2,et,decode&8) store32(push,(ew&0x7fff0000)|S_EXT2,124) }
      }
      if portal>0 { _bind(S_PORTAL,portal) }
      if clip_on { store32(push,(pass_id<<8)|0x08000000,0) store32_f32(push,clip_a,112) store32_f32(push,clip_d,116) }
      _restore_unit0()
      def bool plain=!unlit && (alpha&0xff000003)!=2 && (alpha&0xff000000)==0 && mr==0 && emissive<=0 && occ<=0 &&
      (nt==0 || nt==65535) && (nw&0x80000000)==0 && ew==0x80000000 && (vc_mode&26)==0 &&
      (load32(w,64)&0xffffff00)==0 && load32(w,72)==0 && load32(w,24)==0 && (load32(w,28)&0x00ffffff)==0 &&
      ((load32(w,84)|load32(w,100)|load32(w,108)|load32(w,116))&0x80000000)==0
      def int k=pass_id==2 ? DEPTH : (pass_id==3 ? (plain ? FAST_RADIANCE : FULL_RADIANCE) : (plain ? FAST : FULL))
      _use(k)
      if !_last_push { _last_push=zalloc(128) }
      mut bool push_dirty=_last_push_k!=k || !_last_push
      if !push_dirty {
         mut int off=0
         while off<128 {
            if load64(push,off)!=load64(_last_push,off) { push_dirty=true break }
            off+=8
         }
      }
      if push_dirty {
         glUniform4uiv(_entry(k,WORDS_AT),8,push)
         if _last_push { memcpy(_last_push,push,128) }
         _last_push_k=k
      }
      if _last_srgb!=srgb {
         glUniform1ui(_entry(k,SRGB_AT),srgb)
         _last_srgb=srgb
      }
   }
   fn resume() bool {
      if !on || program<=0 { return false }
      _using= -1
      _last_push_k= -1
      _last_srgb= -1
      _reset_unit_cache()
      _use(FULL)
      glBindBufferBase(ubo_target,3,ubo)
      _units()
      true
   }
   fn end_view() { scene_live=false }
   mut f64 home_x=0.0,home_y=0.0,home_z=0.0
   fn nest(bool inside,f64 x,f64 y,f64 z) {
      ;; The view that was interrupted gets its own eye back afterwards.
      if inside && !nested { home_x=eye_x home_y=eye_y home_z=eye_z }
      if nested && !inside { eye(home_x,home_y,home_z) }
      nested=inside
      if !on || !inside { return }
      ;; Keep the main view's lights: Vulkan has one light block a frame, so
      ;; its nested views are lit by the world the player stands in.
      eye(x,y,z)
   }
   ;; Captured windows (engine apertures): names at 40, one per slot. Slot 3
   ;; keeps the main view while a scope draws its own over part of it.
   fn portal_current(int slot) int { names && slot>=0 && slot<3 ? int(load32(names,40+slot*4)) : 0 }
   fn portal_capture(int slot,int rx=0,int ry=0,int rw=-1,int rh=-1) int {
      if !on || !names || slot<0 || slot>3 || width<8 { return -1 }
      glActiveTexture(0x84C0+S_PORTAL)
      _active_unit=S_PORTAL
      if !load32(names,40+slot*4) {
         glGenTextures(1,names+40+slot*4)
         glBindTexture(texture2d,load32(names,40+slot*4))
         glTexImage2D(texture2d,0,0x8058,width,height,0,0x1908,0x1401,0)
         glTexParameteri(texture2d,0x2801,0x2600)
         glTexParameteri(texture2d,0x2800,0x2600)
      }
      def int id=load32(names,40+slot*4)
      glBindTexture(texture2d,id)
      if _unit_tex { store32(_unit_tex,id,S_PORTAL*4) }
      if rw>0 && rh>0 {
         def int cx=max(0,min(rx,width-1)),cw=min(rw,width-cx)
         def int gy=height-(ry+rh)
         def int cy=max(0,min(gy,height-1)),ch=min(rh,height-cy)
         if cw>0 && ch>0 {
            glCopyTexSubImage2D(texture2d,0,cx,cy,cx,cy,cw,ch)
         } else {
            glCopyTexSubImage2D(texture2d,0,0,0,0,0,width,height)
         }
      } else {
         glCopyTexSubImage2D(texture2d,0,0,0,0,0,width,height)
      }
      _restore_unit0()
      id
   }
   fn bind_portal(int tex) { _bind(S_PORTAL,tex) _restore_unit0() }
   ;; Upright gate plane for the following draws (vk renderer.portal_clip).
   mut bool clip_on=false
   mut f64 clip_a=0.0,clip_d=0.0
   fn portal_clip(bool enabled,f64 heading,f64 distance) { clip_on=enabled clip_a=heading clip_d=distance }
   fn release() {
      on=false pass_id=0
      _free_targets()
      if ubo && names { glDeleteBuffers(1,names) }
      _drop_programs()
      if scene { free(scene) }
      if push { free(push) }
      if names { free(names) }
      if _unit_tex { free(_unit_tex) }
      if _last_push { free(_last_push) }
      scene=0 push=0 names=0 _unit_tex=0 _last_push=0 ubo=0 _ubo_allocated=false _words_enabled=false _active_unit= -1 width=0 height=0 failed=false compatibility=false
   }
} #else {
   fn ready() bool { false }
   fn begin_view(int view,ptr slab,int lights,f64 x,f64 y,f64 z,list key,f64 fill,list env,list spec,f64 unit,int w,int h,bool outdoor) bool { false }
   fn sun(int atlas,ptr matrices,f64 split0,f64 split1,f64 blend0,f64 blend1,int w,int h,bool perspective) {}
   fn begin_pass(int pass) bool { false }
   fn tex_words(bool enable,int base,int stride,int at) {}
   fn end_pass() {}
   fn capture_scene() bool { false }
   fn clear_capture() {}
   fn material(ptr w,int base,int emissive,int emissive_set,int occ,int occ_set,int vc_mode,bool unlit,int decode,int portal=0) {}
   fn resume() bool { false }
   fn eye(f64 x,f64 y,f64 z) {}
   fn end_view() {}
   fn nest(bool inside,f64 x,f64 y,f64 z) {}
   fn portal_current(int slot) int { 0 }
   fn portal_capture(int slot,int rx=0,int ry=0,int rw=-1,int rh=-1) int { -1 }
   fn bind_portal(int tex) {}
   fn portal_clip(bool enabled,f64 heading,f64 distance) {}
   fn reset_frame_counters() {}
   fn prog_binds() int { 0 }
   fn tex_binds() int { 0 }
   fn invalidate_unit0() {}
   fn release() {}
}
