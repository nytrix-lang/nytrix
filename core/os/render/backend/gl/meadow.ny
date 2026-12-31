;; The island (meadow.glsl) on the OpenGL 4.3+ compatibility profile. The same
;; source as Vulkan, rewritten at load time: push constants become a std140
;; block at the same byte offsets, buffer references become storage blocks,
;; the bindless texture table becomes four units and gl_VertexIndex becomes
;; gl_VertexID. GL has no blade/tree compute culling yet: every pass takes the
;; direct path, which the Vulkan backend also uses with NY_MEADOW_BLADE_CULL=0.
module core.os.render.backend.gl.meadow(supported,warm_ready,warm_step,draw,draw_records,draw_culled,draw_voxels,voxel_trees,blades,release,gl_source,failed)
use core
use core.os.render.viewer.graphics.geometry.relief as relief
use core.mem
use core.str as text
use core.math (sin,cos,sqrt,PI)
use core.os (file_read)
use core.os.path as path
use core.os.render.viewer.base.shared as render_shared
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.backend.gl.shadow as sun_map
use core.os.render.backend.gl.inspect as inspect
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.base.diagnostics.dump as profile

mut bool failed=false
mut str _cached_src=""
mut str _cached_body=""

fn _ident_byte(int c) bool { (c>=48 && c<=57) || (c>=65 && c<=90) || (c>=97 && c<=122) || c==95 }

;; name. -> inst. where name is not the tail of a longer identifier or member chain.
fn _swap_member(str line,str name,str inst) str {
   def str pat=name+"."
   mut int at=text.find(line,pat)
   if at<0 { return line }
   mut str out=""
   mut int from=0
   while at>=0 {
      def int prev=at>0 ? text.byte_at(line,at-1) : 32
      out=out+text._substr(line,from,at)+(_ident_byte(prev) || prev==46 ? pat : inst+".")
      from=at+pat.len
      at=text.find_from(line,pat,from)
   }
   out+text._substr(line,from,line.len)
}

fn _instance(str rhs) str {
   if rhs=="ProbeGrid(pc.probes)" { return "nyProbe" }
   if rhs=="cullDraws()" { return "nyCull" }
   if rhs=="BladeRecords(pc.blades)" { return "nyBlades" }
   if rhs=="treeDraws()" { return "nyTreeDraws0" }
   if rhs=="voxFarDraw()" { return "nyTreeDraws1" }
   if rhs=="voxMergedDraw()" { return "nyTreeDraws2" }
   ""
}

fn _count(str s,int c) int {
   mut int n=0
   for i in range(s.len) { if text.byte_at(s,i)==c { n+=1 } }
   n
}

fn _expand(str source) str {
   ;; Every `#include "x.glsl"`, nested ones too, from etc/assets/shaders.
   mut str t=source
   mut int rounds=0
   while rounds<6 {
      def int at=text.find(t,"#include \"")
      if at<0 { return t }
      def int end=text.find_from(t,"\"",at+10)
      if end<0 { return "" }
      def str part=text._substr(t,at+10,end)
      match file_read(path.resolve_repo_asset("etc/assets/shaders/"+part)) {
         ok(shared) -> { t=replace(t,"#include \""+part+"\"",shared) }
         err(code) -> { print("[gl:meadow] missing shader",part,code) return "" }
      }
      rounds+=1
   }
   t
}

fn _rewrite_body(str source) str {
   if _cached_body.len>0 && _cached_src==source { return _cached_body }
   mut str t=_expand(source)
   if t.len==0 { return "" }
   t=replace(t,"#version 450","")
   t=replace(t,"layout(push_constant, std430) uniform PC {","layout(std140, binding=0) uniform PC {")
   t=replace(t,"layout(push_constant, std430) uniform RawPC {","layout(std140, binding=0) uniform RawPC {")
   t=replace(t,"layout(set=0, binding=3, std140) uniform SceneBlock {","layout(std140, binding=1) uniform SceneBlock {")
   t=replace(t,"layout(set=1, binding=0, std140) uniform SceneBlock {","layout(std140, binding=1) uniform SceneBlock {")
   def str ny_samplers="uniform sampler2D nySamplers[4];\nuniform ivec4 nySlotIds;\nint nySlot(uint id){ int i=int(id); return i==nySlotIds.x ? 0 : i==nySlotIds.y ? 1 : i==nySlotIds.z ? 2 : 3; }"
   t=replace(t,"layout(set=0, binding=0) uniform sampler2D texSamplers[1024];",ny_samplers)
   t=replace(t,"layout(set=0, binding=0) uniform sampler2D landTextures[1024];",ny_samplers)
   t=replace(t,"texSamplers[nonuniformEXT(uint(","nySamplers[nySlot(uint(")
   t=replace(t,"landTextures[nonuniformEXT(uint(","nySamplers[nySlot(uint(")
   ;; The GL cascade atlas holds three full size tiles.
   t=replace(t,"bool quarter=planeHeight!=3*full.y;","bool quarter=false;")
   def str ref="layout(buffer_reference,std430,buffer_reference_align=16) buffer "
   t=replace(t,ref+"BladeRecords { uint args[8]; vec4 rec[]; };","layout(std430,binding=1) buffer BladeRecordsB { uint args[8]; vec4 rec[]; } nyBlades;")
   t=replace(t,ref+"CullDraws {","layout(std430,binding=2) buffer CullDrawsB {")
   t=replace(t,"uint voxRockArgs[4]; vec4 recs[]; };","uint voxRockArgs[4]; vec4 recs[]; } nyCull;")
   t=replace(t,ref+"ProbeGrid { vec4 v[]; };","layout(std430,binding=3) buffer ProbeGridB { vec4 v[]; } nyProbe;")
   t=replace(t,ref+"TreeDraws { uint d[]; };",
      "layout(std430,binding=4) buffer TreeDrawsB0 { uint d[]; } nyTreeDraws0;\nlayout(std430,binding=5) buffer TreeDrawsB1 { uint d[]; } nyTreeDraws1;\nlayout(std430,binding=6) buffer TreeDrawsB2 { uint d[]; } nyTreeDraws2;")
   t=replace(t,"layout(buffer_reference,std430,buffer_reference_align=16) readonly buffer Sculpt { uint words[]; };",
      "layout(std430,binding=7) readonly buffer ReliefBuffer { uint words[]; } nyRelief;")
   t=replace(t,"Sculpt field=Sculpt(pc.relief);","")
   t=replace(t,"field.words","nyRelief.words")
   if text.str_contains(t,"layout(buffer_reference") { print("[gl:meadow] unhandled buffer reference") return "" }
   def list types=["ProbeGrid ","CullDraws ","TreeDraws ","BladeRecords "]
   def list inline=["ProbeGrid(pc.probes)","cullDraws()","BladeRecords(pc.blades)","treeDraws()","voxFarDraw()","voxMergedDraw()"]
   mut list out=[]
   mut int depth=0
   mut bool skip=false
   mut list names=[]
   mut list insts=[]
   for raw in text.split(t,"\n") {
      mut str line=to_str(raw)
      def str s=text.strip(line)
      if text.startswith(s,"#extension") { out.append("") continue }
      if depth==0 && (text.startswith(s,"CullDraws cullDraws()") || (text.startswith(s,"TreeDraws ") && text.str_contains(s,"(){"))) { skip=true }
      if !skip && !text.startswith(s,"#") {
         ;; Local handles: `Type name=rhs;` disappears, name. becomes the block.
         for ty in types {
            mut int at=text.find(line,ty)
            while at>=0 {
               def int eq=text.find_from(line,"=",at)
               def int semi=text.find_from(line,";",at)
               if eq<0 || semi<eq { break }
               def str name=text.strip(text._substr(line,at+ty.len,eq))
               def str inst=_instance(text.strip(text._substr(line,eq+1,semi)))
               if inst.len==0 || name.len==0 { break }
               names=[name]+names insts=[inst]+insts
               line=text._substr(line,0,at)+text._substr(line,semi+1,line.len)
               at=text.find(line,ty)
            }
         }
         for r in inline {
            if text.find(line,r+".")>=0 { line=replace(line,r+".",_instance(r)+".") }
         }
         for i in range(names.len) { line=_swap_member(line,to_str(names[i]),to_str(insts[i])) }
      }
      if text.startswith(s,"#") { out.append(skip ? "" : line) continue }
      depth+=_count(line,123)-_count(line,125)
      out.append(skip ? "" : line)
      if depth==0 { skip=false names=[] insts=[] }
   }
   def str body=text.join(out,"\n")
   _cached_src=source _cached_body=body
   body
}

fn gl_source(str source,bool fragment,int group,bool early_z=false,bool compute=false) str {
   "Rewrite meadow.glsl (includes not yet expanded) for one GL stage and pass group; compute is the NY_BLADES cull pass."
   def str body=_rewrite_body(source)
   if body.len==0 { return "" }
   ;; `packed` is a reserved word in desktop GLSL, not in Vulkan's.
   mut str head="#version 460 compatibility\n#define NY_GL 1\n#define packed nyPacked\n"
   if compute { head=head+"#define NY_VERTEX 1\n#define NY_BLADES 1\n" }
   else {
      head=head+"#define "+(fragment ? "NY_FRAGMENT" : "NY_VERTEX")+" 1\n#define NY_PASS "+to_str(group)+"\n"
      if early_z { head=head+"#define NY_EARLY_Z 1\nlayout(early_fragment_tests) in;\n" }
      head=head+"#define gl_VertexIndex gl_VertexID\n#define gl_InstanceIndex gl_InstanceID\n"
   }
   ;; Vulkan rasterizes with a top-left origin and +y down: match both the
   ;; dither pattern (gl_FragCoord) and the screen-space derivative normals.
   if fragment { head=head+"layout(origin_upper_left) in vec4 gl_FragCoord;\n#define dFdy(v) (-dFdy(v))\n" }
   head+body
}

#linux {
   #link "libGL.so"
   extern "" {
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
      fn glGetProgramInfoLog(u32 program,i32 size,ptr len,ptr log)
      fn glDeleteProgram(u32 program)
      fn glUseProgram(u32 program)
      fn glGetUniformLocation(u32 program,ptr name) i32
      fn glUniform1iv(i32 loc,i32 count,ptr values)
      fn glUniform4i(i32 loc,i32 x,i32 y,i32 z,i32 w)
      fn glGetIntegerv(u32 key,ptr out)
      fn glGenBuffers(i32 n,ptr out)
      fn glDeleteBuffers(i32 n,ptr ids)
      fn glBindBuffer(u32 target,u32 id)
      fn glBufferData(u32 target,i64 size,ptr data,u32 usage)
      fn glBindBufferBase(u32 target,u32 index,u32 id)
      fn glGenVertexArrays(i32 n,ptr out)
      fn glDeleteVertexArrays(i32 n,ptr ids)
      fn glBindVertexArray(u32 id)
      fn glDrawArrays(u32 mode,i32 first,i32 count)
      fn glEnable(u32 key)
      fn glDisable(u32 key)
      fn glDepthMask(u32 flag)
      fn glDepthFunc(u32 f)
      fn glBlendFunc(u32 s,u32 d)
      fn glColorMask(u32 r,u32 g,u32 b,u32 a)
      fn glPushAttrib(u32 mask)
      fn glPopAttrib()
      fn glActiveTexture(u32 unit)
      fn glBindTexture(u32 target,u32 tex)
      fn glGetString(u32 name) ptr
      fn glBindBufferRange(u32 target,u32 index,u32 id,i64 offset,i64 size)
      fn glDispatchCompute(u32 x,u32 y,u32 z)
      fn glMemoryBarrier(u32 bits)
      fn glDrawArraysIndirect(u32 mode,i64 offset)
   }
   ;; Record and probe buffers: compute/blades.ny's layout, byte for byte
   ;; (keep these in step with it and with meadow.glsl's caps).
   def int NEAR_CAP=62500
   def int MID_CAP=379456
   def int CULL_INST_OFF=32+(NEAR_CAP+MID_CAP)*64
   def int TREE_CAP=2180
   def int ROCK_CAP=2484
   def int INST_BYTES=64+TREE_CAP*48+ROCK_CAP*32+2180*32+2484*32
   def int BYTES=CULL_INST_OFF+INST_BYTES
   def int GI_PROBES=8000
   def int CELL_RECORDS=112*112
   def int TPL_CMDS=GI_PROBES*4+884*2+CELL_RECORDS*2+1
   def int TPL_CAPTURE=15*4152
   def int VOX_VEC4=640
   def int VOX_FLAG_VEC4=GI_PROBES*4+884*2+CELL_RECORDS*2+1+32+32*1024*2+98304*3+TPL_CAPTURE*3+6
   def int VOX_FAR_CMDS_VEC4=VOX_FLAG_VEC4+1+15*VOX_VEC4
   def int VOX_MERGED_CMDS_VEC4=VOX_FAR_CMDS_VEC4+1
   def int GI_BYTES=(VOX_MERGED_CMDS_VEC4+1+2048*2+16384*2+884*2)*16
   ;; Program per pass group, as pipeline/mod.ny groups them (vertex group, fragment group).
   ;; Raw tables keyed by vertex group*32 + fragment group*2 + early z:
   ;; program name (0 unbuilt, -1 failed) and its nySlotIds location.
   mut ptr _prog_tab=0
   mut str _gl_meadow_src=""
   mut int _warm_idx=0
   mut ptr _loc_tab=0
   ;; Sun atlas (unit 9), and the slot number the shader knows it by.
   mut int _sun_tex=0
   def int SUN_ID=1000
   mut int _sculpt_buffer=0,_uploaded= -1
   mut int _pc_ubo=0,_scene_ubo=0,_vao=0
   mut ptr _pc=0
   mut ptr _scene=0
   def int SCENE_BYTES=14896
   mut int _cs=0,_bl=0,_gi=0
   mut bool _cs_failed=false,_gi_live=false,_vox_baked=false,_gi_built=false,_vox_on=false
   mut int _frame=0,_gi_warm=0,_gi_slice=0,_rebuild=1
   mut bool _cell_valid=false,_gi_pos_valid=false
   mut f64 _cell_ex=0.0,_cell_ey=0.0,_cell_ez=0.0,_cell_fx=0.0,_cell_fy=0.0,_cell_fz=0.0
   mut f64 _gi_ex=0.0,_gi_ey=0.0,_gi_ez=0.0,_gi_sx=0.0,_gi_sy=0.0,_gi_sz=0.0
   mut ptr _band=0
   fn _compile(int kind,str source,ptr scratch) u32 {
      def u32 shader=glCreateShader(kind)
      if !shader { return 0 }
      def ptr buffer=zalloc(source.len+1)
      if !buffer { glDeleteShader(shader) return 0 }
      memcpy(buffer,source,source.len)
      store64_h(scratch,buffer,0)
      store32(scratch,source.len,8)
      glShaderSource(shader,1,scratch,scratch+8)
      free(buffer)
      glCompileShader(shader)
      glGetShaderiv(shader,0x8B81,scratch)
      if load32(scratch,0)==0 {
         glGetShaderInfoLog(shader,4000,0,scratch)
         print("[gl:meadow] compile",kind==0x8B30 ? "frag" : "vert",text.cstr_to_str(scratch))
         glDeleteShader(shader)
         return 0
      }
      shader
   }
   fn _group(int mode) list {
      ;; [vertex group, fragment group, early z, alpha blend]
      def bool ez=!profile.env_present_cached("NY_MEADOW_EARLY_Z") || profile.env_truthy_cached("NY_MEADOW_EARLY_Z")
      if mode==5 { return [1,1,false,true] }
      if mode==13 { return [2,2,false,false] }
      if mode==4 || mode==15 || mode==19 { return [4,4,false,false] }
      if mode==6 || mode==16 || mode==20 { return [5,5,ez,false] }
      if mode==7 { return [5,8,false,false] }
      if mode==8 { return [6,6,ez,false] }
      if mode==10 { return [9,9,false,false] }
      if mode==17 || mode==18 { return [7,4,false,false] }
      if mode>=21 && mode<=24 { return [10,10,false,false] }
      [3,3,ez,false]
   }
   fn _ld(ptr p,int at) int { def int v=load32(p,at) v>=0x80000000 ? v-0x100000000 : v }
   fn _code(list g) int { int(g[0])*32+int(g[1])*2+(bool(g[2]) ? 1 : 0) }
   fn _program(list g) int {
      def str key=to_str(g[0])+"/"+to_str(g[1])+(g[2] ? "z" : "")
      if !_prog_tab { _prog_tab=zalloc(2048) _loc_tab=zalloc(2048) }
      if !_prog_tab || !_loc_tab { return 0 }
      def int at=_code(g)*4
      def int known=_ld(_prog_tab,at)
      if known!=0 { return known>0 ? known : 0 }
      store32(_prog_tab,-1,at)
      if _gl_meadow_src.len==0 {
         match file_read(path.resolve_repo_asset("etc/assets/shaders/meadow.glsl")) {
            ok(s) -> { _gl_meadow_src=s }
            err(code) -> { print("[gl:meadow] missing meadow.glsl",code) return 0 }
         }
      }
      def str source=_gl_meadow_src
      def ptr scratch=zalloc(4096)
      if !scratch { return 0 }
      defer { free(scratch) }
      def u32 vs=_compile(0x8B31,gl_source(source,false,int(g[0])),scratch)
      if !vs { return 0 }
      def u32 fs=_compile(0x8B30,gl_source(source,true,int(g[1]),bool(g[2])),scratch)
      if !fs { glDeleteShader(vs) return 0 }
      def u32 program=glCreateProgram()
      glAttachShader(program,vs) glAttachShader(program,fs)
      glLinkProgram(program)
      glDeleteShader(vs) glDeleteShader(fs)
      glGetProgramiv(program,0x8B82,scratch)
      if load32(scratch,0)==0 {
         glGetProgramInfoLog(program,4000,0,scratch)
         print("[gl:meadow] link",key,text.cstr_to_str(scratch))
         glDeleteProgram(program)
         return 0
      }
      glUseProgram(program)
      for i in range(4) { store32(scratch,8+i,i*4) }
      def int units=glGetUniformLocation(program,cstr("nySamplers"))
      if units>=0 { glUniform1iv(units,4,scratch) }
      store32(_loc_tab,glGetUniformLocation(program,cstr("nySlotIds")),at)
      store32(_prog_tab,int(program),at)
      if profile.env_truthy_cached("NY_GL_MEADOW_TRACE") { print("[gl:meadow] program",key,program) }
      int(program)
   }
   fn _buffers() bool {
      if _pc_ubo && _scene_ubo && _vao { return true }
      if !_pc { _pc=zalloc(256) }
      if !_scene { _scene=zalloc(SCENE_BYTES) }
      if !_pc || !_scene { return false }
      def ptr ids=zalloc(16)
      if !ids { return false }
      defer { free(ids) }
      glGenBuffers(3,ids)
      _sculpt_buffer=load32(ids,8)
      relief.enable(_sculpt_buffer!=0)
      _pc_ubo=load32(ids,0) _scene_ubo=load32(ids,4)
      glBindBuffer(0x8A11,_pc_ubo) glBufferData(0x8A11,256,0,0x88E8)
      glBindBuffer(0x8A11,_scene_ubo) glBufferData(0x8A11,SCENE_BYTES,0,0x88E8)
      glBindBuffer(0x8A11,0)
      glGenVertexArrays(1,ids)
      _vao=load32(ids,0)
      _pc_ubo!=0 && _scene_ubo!=0 && _vao!=0
   }
   ;; The scene block the Vulkan studio pass stages (postfx.prepare_scene +
   ;; configure_lighting) for the open-air island: the clock's sun, colour,
   ;; exposure lift, sky fill and the sun cascades of gl/shadow.ny.
   fn _stage_scene() {
      memset(_scene,0,SCENE_BYTES)
      def f64 a=lighting.azimuth*PI/180.0,e=lighting.elevation*PI/180.0
      mut f64 dx=sin(a)*cos(e),dy=sin(e),dz=cos(a)*cos(e)
      mut f64 energy=lighting.override_sun ? lighting.intensity : -1.0
      mut f64 fill=1.0,lift=0.0
      if !lighting.override_sun {
         ;; The scene's own sun, as the lit pass and the sky have it.
         def list sun=inspect.look_dir
         if sun.len>=3 { dx=float(sun[0]) dy=float(sun[1]) dz=float(sun[2]) }
         else { dx=-0.40 dy=0.82 dz=0.42 }
      }
      if !lighting.override_sun && !lighting.sun_blocked && daylight.live() && profile.env_trim_cached("NY_DAY")!="0" {
         def str hour=profile.env_trim_cached("NY_DAY_HOUR")
         def str span=profile.env_trim_cached("NY_DAY_MINUTES")
         def f64 f=daylight.advance(hour=="" ? 13.968 : text.atof(hour),span=="" ? 24.0 : text.atof(span))
         def list k=daylight.key(f)
         dx=float(k[0]) dy=float(k[1]) dz=float(k[2])
         energy= -2.0-f
         fill=float(k[7])
         lift=float(k[8])
      }
      store32_f32(_scene,1.0,384)
      store32_f32(_scene,lighting.exposure+lift,388)
      store32_f32(_scene,float(lighting.tone),392)
      store32_f32(_scene,float(lighting.display),396)
      store32_f32(_scene,dx,480) store32_f32(_scene,dy,484) store32_f32(_scene,dz,488)
      store32_f32(_scene,lighting.sun_blocked ? 0.0 : energy,492)
      store32_f32(_scene,lighting.red,496) store32_f32(_scene,lighting.green,500) store32_f32(_scene,lighting.blue,504)
      store32_f32(_scene,lighting.overcast ? 1.0 : (fill<0.999 ? -1.0-max(fill,0.0) : 0.0),508)
      store32_f32(_scene,lighting.radius,524)
      store32_f32(_scene,lighting.sun_diameter,528)
      store32_f32(_scene,float(lighting.ao_mode),536)
      _sun_tex=lighting.shadows && !lighting.sun_blocked ? sun_map.stage(_scene,SUN_ID) : 0
   }
   fn supported() bool {
      "True until a meadow program failed to build on this context (NY_GL_MEADOW=0 opts out)."
      !failed && (!profile.env_present_cached("NY_GL_MEADOW") || profile.env_truthy_cached("NY_GL_MEADOW"))
   }
   fn _sync_relief() {
      if !_sculpt_buffer { return }
      if _uploaded!=relief.revision {
         glBindBuffer(0x90D2,_sculpt_buffer)
         glBufferData(0x90D2,relief.bytes,relief.data(),0x88E8)
         _uploaded=relief.revision
         _cell_valid=false _gi_warm=0 _gi_built=false
      }
      glBindBufferBase(0x90D2,7,_sculpt_buffer)
   }
   fn _bind_storage() {
      if _bl {
         glBindBufferRange(0x90D2,1,_bl,0,BYTES)
         glBindBufferRange(0x90D2,2,_bl,CULL_INST_OFF,INST_BYTES)
      }
      if _gi {
         glBindBufferRange(0x90D2,3,_gi,0,GI_BYTES)
         glBindBufferRange(0x90D2,4,_gi,TPL_CMDS*16,GI_BYTES-TPL_CMDS*16)
         glBindBufferRange(0x90D2,5,_gi,VOX_FAR_CMDS_VEC4*16,GI_BYTES-VOX_FAR_CMDS_VEC4*16)
         glBindBufferRange(0x90D2,6,_gi,VOX_MERGED_CMDS_VEC4*16,GI_BYTES-VOX_MERGED_CMDS_VEC4*16)
      }
   }
   ;; One pass: direct (vertices > 0) or indirect from buffer `source` at `offset`.
   fn _pass(int vertices,int source,int offset,any vp,any field) bool {
      if failed || !is_list(vp) || !is_list(field) { return false }
      if !_buffers() { failed=true return false }
      def int mode=int(field[7])
      def list g=_group(mode)
      def int program=_program(g)
      if program<=0 { failed=true print("[gl:meadow] disabled: pass",mode,"did not build") return false }
      memset(_pc,0,256)
      if !render_shared.store_mat4_cm_raw(_pc,vp,true) || !render_shared.store_mat4_cm_raw(_pc+64,field,true) { return false }
      _stage_scene()
      memcpy(_pc+224,_scene+480,16)
      ;; The storage blocks stand in for the device addresses: any non-zero
      ;; value turns the shader's record and probe reads on.
      _sync_relief()
      if _sculpt_buffer && relief.data() { store32(_pc,1,144) }
      if _bl { store32(_pc,1,240) }
      if _gi && _gi_live { store32(_pc,1,248) }
      glBindBuffer(0x8A11,_pc_ubo) glBufferData(0x8A11,256,_pc,0x88E8)
      glBindBuffer(0x8A11,_scene_ubo) glBufferData(0x8A11,SCENE_BYTES,_scene,0x88E8)
      glBindBuffer(0x8A11,0)
      def ptr prev=zalloc(16)
      if !prev { return false }
      defer { free(prev) }
      glGetIntegerv(0x8B8D,prev)
      glGetIntegerv(0x85B5,prev+4)
      glGetIntegerv(0x84E0,prev+8)
      glPushAttrib(0x2000|0x4000|0x0100)
      glUseProgram(program)
      glBindBufferBase(0x8A11,0,_pc_ubo)
      glBindBufferBase(0x8A11,1,_scene_ubo)
      _bind_storage()
      ;; The tree table (cells field >> 10, slot + 1) on unit 8.
      def int table=(int(field[9])>>10)-1
      def int loc=_ld(_loc_tab,_code(g)*4)
      if loc>=0 { glUniform4i(loc,table>=0 ? table : -9,_sun_tex ? SUN_ID : -9,-9,-9) }
      glActiveTexture(0x84C0+9)
      glBindTexture(0x0DE1,_sun_tex)
      glActiveTexture(0x84C0+8)
      glBindTexture(0x0DE1,table>0 ? table : 0)
      glBindVertexArray(_vao)
      glDisable(0x0B44) glDisable(0x0BC0)
      glEnable(0x0B71) glDepthFunc(0x0203)
      if bool(g[3]) {
         glEnable(0x0BE2) glBlendFunc(0x0302,0x0303) glDepthMask(0)
      } else {
         glDisable(0x0BE2) glDepthMask(1)
      }
      glColorMask(1,1,1,1)
      if vertices>0 { glDrawArrays(4,0,vertices) }
      else {
         glBindBuffer(0x8F3F,source)
         glDrawArraysIndirect(4,offset)
         glBindBuffer(0x8F3F,0)
      }
      glBindTexture(0x0DE1,0)
      glActiveTexture(0x84C0+9)
      glBindTexture(0x0DE1,0)
      glActiveTexture(load32(prev,8))
      glBindVertexArray(load32(prev,4))
      glUseProgram(load32(prev,0))
      glPopAttrib()
      true
   }
   fn draw(int vertices,any vp,any field) bool {
      "Draw one meadow pass from vertex numbers. field is the 18-slot frame matrix (meadow.ny)."
      vertices>=3 && _pass(vertices,0,0,vp,field)
   }
   fn draw_records(int band,any vp,any field) bool {
      "Draw one culled grass band (0 near, 1 mid) from the records blades() wrote."
      band>=0 && band<=1 && _bl!=0 && _pass(0,_bl,band*16,vp,field)
   }
   fn draw_culled(int kind,any vp,any field) bool {
      "Draw culled trees (0), boulders (1), voxel trees (2) or voxel boulders (3)."
      kind>=0 && kind<=3 && _bl!=0 && _pass(0,_bl,CULL_INST_OFF+kind*16,vp,field)
   }
   fn voxel_trees() bool { _gi_live && _vox_baked && _vox_on }
   fn draw_voxels(int tier,any vp,any field) bool {
      "Draw far voxel trees (0) or merged hillside voxel clusters (1)."
      voxel_trees() && _pass(0,_gi,(tier==0 ? VOX_FAR_CMDS_VEC4 : VOX_MERGED_CMDS_VEC4)*16,vp,field)
   }
   fn _compute_ready() bool {
      if _cs_failed { return false }
      if _cs && _bl && _gi { return true }
      if !_buffers() { _cs_failed=true return false }
      mut str source=""
      match file_read(path.resolve_repo_asset("etc/assets/shaders/meadow.glsl")) {
         ok(s) -> { source=s }
         err(code) -> { _cs_failed=true return false }
      }
      def ptr scratch=zalloc(4096)
      if !scratch { _cs_failed=true return false }
      defer { free(scratch) }
      def u32 cs=_compile(0x91B9,gl_source(source,false,0,false,true),scratch)
      if !cs { _cs_failed=true return false }
      def u32 program=glCreateProgram()
      glAttachShader(program,cs) glLinkProgram(program) glDeleteShader(cs)
      glGetProgramiv(program,0x8B82,scratch)
      if load32(scratch,0)==0 {
         glGetProgramInfoLog(program,4000,0,scratch)
         print("[gl:meadow] cull link",text.cstr_to_str(scratch))
         glDeleteProgram(program) _cs_failed=true return false
      }
      _cs=int(program)
      glGenBuffers(2,scratch)
      _bl=load32(scratch,0) _gi=load32(scratch,4)
      ;; Probes start invalid (zero) until each has been traced once.
      def ptr zero=zalloc(GI_BYTES)
      if !zero || !_bl || !_gi { _cs_failed=true return false }
      glBindBuffer(0x90D2,_bl) glBufferData(0x90D2,BYTES,0,0x88EA)
      glBindBuffer(0x90D2,_gi) glBufferData(0x90D2,GI_BYTES,zero,0x88EA)
      glBindBuffer(0x90D2,0)
      free(zero)
      if !_band { _band=zalloc(512) }
      if profile.env_truthy_cached("NY_GL_MEADOW_TRACE") { print("[gl:meadow] cull program",_cs,"buffers",_bl,_gi) }
      _band!=0
   }
   ;; compute/blades.ny _stage: one band's constants, then the frame words.
   fn _stage(ptr dst,ptr band,f64 mode) {
      memcpy(dst,band,256)
      memcpy(dst+224,_scene+480,16)
      store32(dst,_frame,128)
      store32(dst,_rebuild,132)
      store32(dst,4,136)
      store32(dst,_vox_on ? 1 : 0,140)
      store64(dst,_sculpt_buffer && relief.data() ? 1 : 0,144)
      store32(dst,1,240) store32(dst,1,248)
      if mode>0.0 { store32_f32(dst,mode,84) }
   }
   fn _dispatch(ptr pc,int groups) {
      glBufferData(0x8A11,256,pc,0x88E8)
      glDispatchCompute(groups,1,1)
      ;; Storage reads and the indirect commands see every write.
      glMemoryBarrier(0x2000|0x40|0x1)
   }
   fn blades(list near,list mid,any vp) int {
      "Cull both grass bands, place trees and boulders and update the probe GI (compute/blades.ny record). 1 when the culled draws are ready, 0 for the direct path."
      if failed || !is_list(vp) || near.len!=18 || mid.len!=18 || float(near[7])!=1.0 || float(mid[7])!=2.0 { return 0 }
      if profile.env_present_cached("NY_MEADOW_BLADE_CULL") && !profile.env_truthy_cached("NY_MEADOW_BLADE_CULL") { return 0 }
      if !_compute_ready() { return 0 }
      def int cells_near=int(near[9])&1023,cells_mid=int(mid[9])&1023
      if cells_near==0 || cells_mid==0 || cells_near*cells_near>NEAR_CAP || cells_mid*cells_mid>MID_CAP { return 0 }
      def ptr bn=_band,bm=_band+256
      memset(bn,0,512)
      if !render_shared.store_mat4_cm_raw(bn,vp,true) || !render_shared.store_mat4_cm_raw(bn+64,near,true) { return 0 }
      if !render_shared.store_mat4_cm_raw(bm,vp,true) || !render_shared.store_mat4_cm_raw(bm+64,mid,true) { return 0 }
      _stage_scene()
      _sync_relief()
      _frame+=1
      def f64 ex=float(near[2]),ey=float(near[3]),ez=float(near[4])
      def f64 fx=float(near[10]),fy=float(near[11]),fz=float(near[12])
      def f64 sx=load32_f32(_scene,480),sy=load32_f32(_scene,484),sz=load32_f32(_scene,488)
      def f64 cdx=ex-_cell_ex,cdy=ey-_cell_ey,cdz=ez-_cell_ez
      def f64 fdot=fx*_cell_fx+fy*_cell_fy+fz*_cell_fz
      _vox_on=!profile.env_present_cached("NY_VOXEL_TREES") || profile.env_truthy_cached("NY_VOXEL_TREES")
      mut bool rebuild=!(_cell_valid && !profile.env_truthy_cached("NY_NO_CELL_CACHE") && cdx*cdx+cdy*cdy+cdz*cdz<4.0 && fdot>0.998)
      if _vox_on && !_vox_baked { rebuild=true }
      _rebuild=rebuild ? 1 : 0
      mut bool run_gi=true
      mut int stride=4
      def f64 gdx=ex-_gi_ex,gdy=ey-_gi_ey,gdz=ez-_gi_ez,dsx=sx-_gi_sx,dsy=sy-_gi_sy,dsz=sz-_gi_sz
      def f64 gd2=gdx*gdx+gdy*gdy+gdz*gdz
      if _gi_pos_valid && gd2>64.0 { _gi_warm=0 }
      if _gi_warm>=8 && !profile.env_truthy_cached("NY_GI_ALWAYS") && gd2<1.0 && dsx*dsx+dsy*dsy+dsz*dsz<0.000004 {
         stride=16
         run_gi=(_frame&7)==0
      }
      def ptr prev=zalloc(16)
      if !prev { return 0 }
      defer { free(prev) }
      glGetIntegerv(0x8B8D,prev)
      glUseProgram(_cs)
      glBindBufferBase(0x8A11,0,_pc_ubo)
      glBindBuffer(0x8A11,_pc_ubo)
      _bind_storage()
      def ptr scratch=zalloc(256)
      if !scratch { glUseProgram(load32(prev,0)) return 0 }
      defer { free(scratch) }
      ;; Mode 99: reset the draw commands.
      _stage(scratch,bn,99.0) _dispatch(scratch,1)
      def bool gi_on=!profile.env_present_cached("NY_MEADOW_GI") || profile.env_truthy_cached("NY_MEADOW_GI")
      if gi_on {
         if _vox_on && !_vox_baked {
            _stage(scratch,bn,92.0) _dispatch(scratch,(15*VOX_VEC4+63)/64)
            _vox_baked=true
            _gi_built=false
         }
         if !_gi_built {
            _stage(scratch,bn,97.0) _dispatch(scratch,(884+63)/64)
            _gi_built=true
         }
      }
      _stage(scratch,bn,0.0) _dispatch(scratch,(cells_near*cells_near+63)/64)
      _stage(scratch,bm,0.0) _dispatch(scratch,(cells_mid*cells_mid+63)/64)
      if gi_on {
         ;; Far-tree templates (modes 95, tree_lod) are Vulkan-only: with
         ;; voxel trees off GL keeps the hand-made stand-ins.
         if rebuild {
            _stage(scratch,bn,96.0) _dispatch(scratch,(CELL_RECORDS+63)/64)
            if _vox_on && _vox_baked { _stage(scratch,bn,91.0) _dispatch(scratch,(72*72*2+63)/64) }
            _cell_ex=ex _cell_ey=ey _cell_ez=ez _cell_fx=fx _cell_fy=fy _cell_fz=fz
            _cell_valid=true
         }
         if run_gi {
            _stage(scratch,bn,98.0)
            store32(scratch,_gi_slice,128)
            store32(scratch,stride,136)
            _dispatch(scratch,(GI_PROBES/stride+63)/64)
            _gi_slice+=1
            _gi_warm+=1
            _gi_ex=ex _gi_ey=ey _gi_ez=ez _gi_sx=sx _gi_sy=sy _gi_sz=sz
            _gi_pos_valid=true
         }
         _gi_live=true
      }
      _stage(scratch,bn,94.0) _dispatch(scratch,(TREE_CAP+63)/64)
      _stage(scratch,bn,93.0) _dispatch(scratch,(ROCK_CAP+63)/64)
      glBindBuffer(0x8A11,0)
      glUseProgram(load32(prev,0))
      1
   }
   fn warm_ready() bool { _warm_idx>=9 && _pc_ubo!=0 }
   fn warm_step() int {
      "Compile one GL meadow pass program per call so portal views never stall."
      if warm_ready() { return 1 }
      if !_buffers() { return -1 }
      def bool ez=!profile.env_present_cached("NY_MEADOW_EARLY_Z") || profile.env_truthy_cached("NY_MEADOW_EARLY_Z")
      def list groups=[[2,2,false],[1,1,false],[3,3,ez],[4,4,false],[5,5,ez],[5,8,false],[6,6,ez],[9,9,false],[10,10,false]]
      if _warm_idx<groups.len {
         _=_program(groups[_warm_idx])
         _warm_idx+=1
      }
      _warm_idx>=9 ? 1 : 0
   }
   fn release() {
      "Drop the programs and buffers (the context is still current)."
      if _prog_tab {
         for i in range(512) { def int p=_ld(_prog_tab,i*4) if p>0 { glDeleteProgram(p) } }
         memset(_prog_tab,0,2048)
      }
      if _cs>0 { glDeleteProgram(_cs) }
      def ptr ids=zalloc(32)
      if ids {
         store32(ids,_pc_ubo,0) store32(ids,_scene_ubo,4) store32(ids,_bl,8) store32(ids,_gi,12)
         store32(ids,_sculpt_buffer,16)
         glDeleteBuffers(5,ids)
         store32(ids,_vao,0)
         if _vao { glDeleteVertexArrays(1,ids) }
         free(ids)
      }
      _cs=0 _bl=0 _gi=0 _cs_failed=false _gi_live=false _vox_baked=false _gi_built=false _cell_valid=false _gi_pos_valid=false _gi_warm=0
      relief.enable(false) _sculpt_buffer=0 _uploaded= -1
      _pc_ubo=0 _scene_ubo=0 _vao=0 _warm_idx=0 _gl_meadow_src="" failed=false
   }
} #else {
   fn supported() bool { false }
   fn warm_ready() bool { true }
   fn warm_step() int { 1 }
   fn draw(int _vertices,any _vp,any _field) bool { false }
   fn draw_records(int _band,any _vp,any _field) bool { false }
   fn draw_culled(int _kind,any _vp,any _field) bool { false }
   fn draw_voxels(int _tier,any _vp,any _field) bool { false }
   fn voxel_trees() bool { false }
   fn blades(list _near,list _mid,any _vp) int { 0 }
   fn warm_ready() bool { _warm_idx>=9 && _pc_ubo!=0 }
   fn warm_step() int {
      "Compile one GL meadow pass program per call so portal views never stall."
      if warm_ready() { return 1 }
      if !_buffers() { return -1 }
      def bool ez=!profile.env_present_cached("NY_MEADOW_EARLY_Z") || profile.env_truthy_cached("NY_MEADOW_EARLY_Z")
      def list groups=[[2,2,false],[1,1,false],[3,3,ez],[4,4,false],[5,5,ez],[5,8,false],[6,6,ez],[9,9,false],[10,10,false]]
      if _warm_idx<groups.len {
         _=_program(groups[_warm_idx])
         _warm_idx+=1
      }
      _warm_idx>=9 ? 1 : 0
   }
   fn release() {}
}
