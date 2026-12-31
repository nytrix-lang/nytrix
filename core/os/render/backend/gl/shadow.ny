;; Sun cascades for the compatibility profile, as the Vulkan backend draws
;; them: the same fitted sun, cascades.plan tiles (three full size tiles in
;; one atlas), no raster bias, and the one-texel crack fill. The parts are
;; queued before camera culling so off-screen occluders still cast shadows.
module core.os.render.backend.gl.shadow(configure,begin_depth,submit,end_depth,release,collect_begin,collect_end,collecting,collect,collect_effect,gl_tile,stage)
use core
use core.math (sqrt,abs)
use core.mem
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.lighting.cascades as cascades
use core.os.render.viewer.base.shared (VERTEX_STRIDE)
use core.os.render.viewer.graphics.geometry.matrix as matrices
use core.os.render.backend.gl.lit as lit

fn gl_tile(list m) list {
   "A Vulkan clip light matrix (y down, z 0..1) as GL clip (y up, z -1..1):
   GL window rows then land on the atlas rows the shader reads
   (uv=q.xy*(0.5,-0.5)+0.5) and the stored depth equals q.z."
   def out=matrices.mat4_identity()
   for c in range(4) {
      def f64 y=float(m[3+4*c]),z=float(m[4+4*c]),w=float(m[5+4*c])
      out[2+4*c]=float(m[2+4*c]) out[3+4*c]= -y out[4+4*c]=2.0*z-w out[5+4*c]=w
   }
   out
}

#linux {
   #link "libGL.so"
   extern "" {
      fn glGenTextures(i32 count,ptr names)
      fn glDeleteTextures(i32 count,ptr names)
      fn glBindTexture(u32 target,u32 texture)
      fn glActiveTexture(u32 unit)
      fn glTexParameteri(u32 target,u32 property,i32 value)
      fn glTexImage2D(u32 target,i32 level,i32 internal,i32 width,i32 height,i32 border,u32 format,u32 typ,ptr data)
      fn glGenFramebuffers(i32 count,ptr names)
      fn glBindFramebuffer(u32 target,u32 buffer)
      fn glDeleteFramebuffers(i32 count,ptr names)
      fn glFramebufferTexture2D(u32 target,u32 slot,u32 kind,u32 texture,i32 level)
      fn glCheckFramebufferStatus(u32 target) u32
      fn glGetIntegerv(u32 key,ptr out)
      fn glDrawBuffer(u32 buffer)
      fn glReadBuffer(u32 buffer)
      fn glPushAttrib(u32 mask)
      fn glPopAttrib()
      fn glPushClientAttrib(u32 mask)
      fn glPopClientAttrib()
      fn glViewport(i32 x,i32 y,i32 w,i32 h)
      fn glScissor(i32 x,i32 y,i32 w,i32 h)
      fn glColorMask(u8 r,u8 g,u8 b,u8 a)
      fn glDepthMask(u8 enabled)
      fn glDepthFunc(u32 func)
      fn glClearDepth(f64 depth)
      fn glEnable(u32 cap)
      fn glDisable(u32 cap)
      fn glClear(u32 mask)
      fn glMatrixMode(u32 mode)
      fn glPushMatrix()
      fn glPopMatrix()
      fn glLoadMatrixf(ptr m)
      fn glRectf(f32 x,f32 y,f32 u,f32 v)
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
      fn glUniform2f(i32 loc,f32 x,f32 y)
      fn glUniform1f(i32 loc,f32 x)
      fn glUniform4f(i32 loc,f32 x,f32 y,f32 z,f32 w)
      fn glUniform1i(i32 loc,i32 value)
      fn glUniformMatrix4fv(i32 loc,i32 count,u8 transpose,ptr data)
      fn glClientActiveTexture(u32 unit)
      fn glEnableClientState(u32 key)
      fn glDisableClientState(u32 key)
      fn glBindBuffer(u32 target,u32 buffer)
      fn glVertexPointer(i32 size,u32 typ,i32 stride,ptr data)
      fn glTexCoordPointer(i32 size,u32 typ,i32 stride,ptr data)
      fn vertex_offset(i32 size,u32 typ,i32 stride,handle data) as "glVertexPointer"
      fn glDrawElements(u32 kind,i32 count,u32 typ,ptr indices)
      fn indexed_offset(u32 kind,i32 count,u32 typ,handle indices) as "glDrawElements"
      fn indexed_base_vertex(u32 kind,i32 count,u32 typ,handle indices,i32 basevertex) as "glDrawElementsBaseVertex"
      fn glDrawArrays(u32 kind,i32 first,i32 count)
   }
   def texture2d=0x0DE1,framebuffer=0x8D40,projection=0x1701,modelview=0x1700
   ;; Crack fill as the Vulkan atlas copy: a texel farther than both of
   ;; its opposite neighbours on any axis takes the farther of the two.
   def _fill_vertex="#version 120\nvoid main(){gl_Position=gl_Vertex;}\n"
   def _fill_fragment="""#version 120
uniform sampler2D depthMap;
uniform vec2 tile;
float readDepth(vec2 q,float base){
    q=clamp(q,vec2(0.0),tile-1.0);
    return texture2D(depthMap,(q+vec2(0.0,base)+0.5)/vec2(tile.x,3.0*tile.y)).r;
}
void main(){
    vec2 p=floor(gl_FragCoord.xy);
    float base=floor(p.y/tile.y)*tile.y;
    vec2 q=vec2(p.x,p.y-base);
    float z=readDepth(q,base);
    float fill=min(max(readDepth(q-vec2(1,0),base),readDepth(q+vec2(1,0),base)),
                   max(readDepth(q-vec2(0,1),base),readDepth(q+vec2(0,1),base)));
    if(all(greaterThan(q,vec2(0.0))) && all(lessThan(q,tile-1.0))){
        fill=min(fill,min(max(readDepth(q-vec2(1,1),base),readDepth(q+vec2(1,1),base)),
                          max(readDepth(q+vec2(-1,1),base),readDepth(q+vec2(1,-1),base))));
    }
    gl_FragColor=vec4(min(z,fill),0.0,0.0,1.0);
}
"""
   ;; Of the vertex-coloured props only the solid ones (kind 5..7 in u) are
   ;; surfaces: lit.frag drops smoke, sparks and glow from the sun pass.
   def _solid_vertex="#version 120\nvarying float u;\nvoid main(){gl_Position=ftransform();u=gl_MultiTexCoord0.x;}\n"
   def _solid_fragment="#version 120\nvarying float u;\nvoid main(){float k=floor((u+4.0)/8.0);if(k<5.0||k>7.0) discard;gl_FragColor=vec4(1.0);}\n"
   mut int solid=0
   ;; Copies of this frame's prop vertices: [ptr, count, model slot].
   mut list props=[]
   ;; storage: 0 three tile projections (GL clip), 192 three light
   ;; matrices (Vulkan clip, for the shader), 384 names, 400 saved FBOs.
   mut ptr storage=0
   mut ptr models=0
   mut ptr balls=0
   mut ptr draw_recs=0
   mut int model_cap=0
   mut list queued=[]
   ;; Game casters (the player, portals): near and middle tiles only, as
   ;; the Vulkan pass replays game.draw_shadow for cascades 0 and 1.
   mut ptr extra_models=0
   mut int extra_cap=0
   mut list extra=[]
   mut bool gathering=false
   mut int depth_tex=0,atlas=0,depth_fbo=0,atlas_fbo=0,fill=0,fill_tile= -1
   mut int tile_w=0,tile_h=0,shader=0,light= -1
   mut int map_slot= -1,sun_slot= -1,filter_slot= -1,atlas_slot= -1,splits_slot= -1,reach_slot= -1
   mut f64 reach=0.0
   mut int side=0
   ;; The middle and far tiles take turns: `kept` stays as it was drawn this
   ;; frame, matrix included. `owed`: matrices stored but not drawn yet.
   mut int kept= -1,turn=0
   mut bool owed=false
   mut int near_slot= -1,mid_slot= -1,far_slot= -1
   mut f64 split0=1e30,split1=1e30,blend0=0.0,blend1=0.0
   mut bool perspective=true,failed=false
   ;; What the atlas on the card was drawn with.
   mut bool drawn=false,drawn_far=true,drawn_plan=false
   mut f64 drawn0=1e30,drawn1=1e30,drawn2=0.0,drawn3=0.0
   fn _free_targets() {
      if !storage { return }
      if depth_tex { glDeleteTextures(1,storage+384) }
      if atlas { glDeleteTextures(1,storage+388) }
      if depth_fbo { glDeleteFramebuffers(1,storage+392) }
      if atlas_fbo { glDeleteFramebuffers(1,storage+396) }
      depth_tex=0 atlas=0 depth_fbo=0 atlas_fbo=0 tile_w=0 tile_h=0 drawn=false
   }
   fn _free_props() {
      for p in props { free(__ffi_untag_ptr(p[0])) }
      props=[]
   }
   fn release() {
      _free_targets()
      if fill>0 { glDeleteProgram(fill) }
      if solid>0 { glDeleteProgram(solid) }
      _free_props()
      solid=0
      if storage { free(storage) }
      if models { free(models) }
      if balls { free(balls) }
      if draw_recs { free(draw_recs) }
      balls=0 draw_recs=0
      if extra_models { free(extra_models) }
      storage=0 models=0 model_cap=0 queued=[] fill=0 fill_tile= -1
      extra_models=0 extra_cap=0 extra=[] gathering=false
      shader=0 light= -1 failed=false
   }
   ;; Vulkan clip (y down, z 0..1) to GL clip: the atlas rows then match
   ;; the shader's uv=q.xy*(0.5,-0.5)+0.5 and its depth equals q.z.
   fn _store(list m,int at) {
      def g=gl_tile(m)
      for i in range(16) {
         store32_f32(storage,float(g[2+i]),at+4*i)
         store32_f32(storage,float(m[2+i]),at+192+4*i)
      }
   }
   fn configure(int program,int sun,list low,list high,any vp,int width,int height,f64 dx,f64 dy,f64 dz,bool first=false) {
      if shader!=program {
         shader=program
         map_slot=glGetUniformLocation(program,cstr("sunMap"))
         sun_slot=glGetUniformLocation(program,cstr("shadowLight"))
         filter_slot=glGetUniformLocation(program,cstr("sunFilter"))
         atlas_slot=glGetUniformLocation(program,cstr("sunAtlas"))
         splits_slot=glGetUniformLocation(program,cstr("sunSplits"))
         reach_slot=glGetUniformLocation(program,cstr("sunReach"))
         near_slot=glGetUniformLocation(program,cstr("sunNear"))
         mid_slot=glGetUniformLocation(program,cstr("sunMid"))
         far_slot=glGetUniformLocation(program,cstr("sunFar"))
         glUniform1i(map_slot,3)
      }
      glUniform2f(filter_slot,float(lighting.contact_rays),lighting.sun_diameter)
      glUniform4f(atlas_slot,0.0,0.0,0.0,0.0)
      light= -1
      glUniform1i(sun_slot,-1)
      if failed || sun<0 || !is_list(vp) || width<8 || height<8 { return }
      def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
      if len<0.00001 { return }
      def sun_vp=cascades.fit_sun(low,high,dx/len,dy/len,dz/len)
      if sun_vp.len!=18 { return }
      if !storage { storage=zalloc(416) }
      if !storage { return }
      if side<=0 {
         ;; Three tiles share one texture. The window's size gave a tile of
         ;; 960x600 in a small window: blocks and crawling edges.
         glGetIntegerv(0x0D33,storage+400)
         side=int(clamp(load32(storage,400)/3,512,3072))
      }
      def plan=cascades.plan(sun_vp,vp,low,high,side,side,first)
      if is_dict(plan) {
         turn=1-turn
         kept=drawn && drawn_plan && !owed && side==tile_w && side==tile_h ? 1+turn : -1
         _store(plan["near"],0)
         if kept!=1 { _store(plan["mid"],64) }
         if kept!=2 { _store(plan.get("far",sun_vp),128) }
         drawn_plan=true
         split0=float(plan["split0"]) split1=float(plan["split1"])
         blend0=float(plan["blend0"]) blend1=float(plan["blend1"])
         perspective=bool(plan["perspective"])
         reach=float(plan.get("reach",0.0))
      } else {
         ;; One whole sun tile, as the single map fallback.
         for i in range(3) { _store(sun_vp,64*i) }
         kept= -1 drawn_plan=false
         split0=1e30 split1=1e30 blend0=0.0 blend1=0.0 perspective=true reach=0.0
      }
      if side!=tile_w || side!=tile_h { _free_targets() tile_w=side tile_h=side }
      owed=true
      light=sun
   }
   fn _attach(int program,int kind,str source,ptr scratch) bool {
      def shader_id=glCreateShader(kind)
      if !shader_id { return false }
      def ptr buffer=zalloc(source.len+1)
      if !buffer { glDeleteShader(shader_id) return false }
      memcpy(buffer,source,source.len)
      store64_h(scratch,buffer,0)
      store32(scratch,source.len,8)
      glShaderSource(shader_id,1,scratch,scratch+8)
      free(buffer)
      glCompileShader(shader_id)
      glGetShaderiv(shader_id,0x8B81,scratch)
      def ok=load32(scratch,0)!=0
      if ok { glAttachShader(program,shader_id) }
      glDeleteShader(shader_id)
      ok
   }
   fn _fill_program() bool {
      if fill<0 { return false }
      if fill>0 { return true }
      def scratch=zalloc(64)
      if !scratch { return false }
      defer { free(scratch) }
      fill=glCreateProgram()
      if !fill || !_attach(fill,0x8B31,_fill_vertex,scratch) || !_attach(fill,0x8B30,_fill_fragment,scratch) {
         if fill>0 { glDeleteProgram(fill) }
         fill= -1
         return false
      }
      glLinkProgram(fill)
      glGetProgramiv(fill,0x8B82,scratch)
      if !load32(scratch,0) { glDeleteProgram(fill) fill= -1 return false }
      glUseProgram(fill)
      glUniform1i(glGetUniformLocation(fill,cstr("depthMap")),3)
      fill_tile=glGetUniformLocation(fill,cstr("tile"))
      true
   }
   fn _solid_program() bool {
      if solid<0 { return false }
      if solid>0 { return true }
      def scratch=zalloc(64)
      if !scratch { return false }
      defer { free(scratch) }
      solid=glCreateProgram()
      if solid>0 && _attach(solid,0x8B31,_solid_vertex,scratch) && _attach(solid,0x8B30,_solid_fragment,scratch) {
         glLinkProgram(solid)
         glGetProgramiv(solid,0x8B82,scratch)
         if load32(scratch,0) { return true }
      }
      if solid>0 { glDeleteProgram(solid) }
      solid= -1
      print("[gl] Prop shadow shader unavailable")
      false
   }
   fn _texture(int slot,int internal,u32 format,u32 typ) int {
      glGenTextures(1,storage+slot)
      def int id=load32(storage,slot)
      glBindTexture(texture2d,id)
      glTexImage2D(texture2d,0,internal,tile_w,3*tile_h,0,format,typ,0)
      glTexParameteri(texture2d,0x2801,0x2600)
      glTexParameteri(texture2d,0x2800,0x2600)
      glTexParameteri(texture2d,0x2802,0x812F)
      glTexParameteri(texture2d,0x2803,0x812F)
      glTexParameteri(texture2d,0x884C,0)
      id
   }
   fn _targets() bool {
      if depth_tex && atlas { return true }
      glActiveTexture(0x84C3)
      depth_tex=_texture(384,0x81A6,0x1902,0x1405)
      atlas=_texture(388,0x822E,0x1903,0x1406)
      glGenFramebuffers(1,storage+392)
      depth_fbo=load32(storage,392)
      glGenFramebuffers(1,storage+396)
      atlas_fbo=load32(storage,396)
      if !depth_fbo || !atlas_fbo { return false }
      glBindFramebuffer(framebuffer,depth_fbo)
      glFramebufferTexture2D(framebuffer,0x8D00,texture2d,depth_tex,0)
      glDrawBuffer(0)
      glReadBuffer(0)
      if glCheckFramebufferStatus(framebuffer)!=0x8CD5 { return false }
      glBindFramebuffer(framebuffer,atlas_fbo)
      glFramebufferTexture2D(framebuffer,0x8CE0,texture2d,atlas,0)
      glDrawBuffer(0x8CE0)
      glReadBuffer(0x8CE0)
      glCheckFramebufferStatus(framebuffer)==0x8CD5
   }
   ;; The last cascade atlas for another program's scene block (the meadow
   ;; draws before this frame's atlas exists, so it reads the last pair of
   ;; atlas and matrices). Returns the texture, 0 without one.
   fn stage(ptr scene,int id) int {
      if !drawn || failed || !storage || !atlas { return 0 }
      memcpy(scene+624,storage+192,128)
      memcpy(scene+400,storage+320,64)
      store32_f32(scene,drawn0,752) store32_f32(scene,drawn1,756)
      store32_f32(scene,drawn2,760) store32_f32(scene,drawn3,764)
      store32_f32(scene,float(id+1),768)
      store32_f32(scene,float(tile_w),772) store32_f32(scene,float(tile_h),776)
      store32_f32(scene,drawn_far ? 1.0 : -1.0,780)
      atlas
   }
   fn begin_depth() bool {
      if light<0 || failed { return false }
      queued=[]
      true
   }
   ;; Copy the model matrix: the caller reuses its buffer per part.
   ;; low, high: the mesh's own box ([]: unknown, drawn in every tile).
   fn submit(dict m,ptr model,any low=0,any high=0) {
      if !model || light<0 { return }
      def int n=queued.len
      if n>=model_cap {
         def int cap=model_cap<64 ? 64 : model_cap*2
         def ptr grown=zalloc(cap*64)
         if !grown { return }
         def ptr wide=zalloc(cap*16)
         if !wide { free(grown) return }
         def ptr recs=zalloc(cap*32)
         if !recs { free(grown) free(wide) return }
         if balls { memcpy(wide,balls,model_cap*16) free(balls) }
         balls=wide
         if models { memcpy(grown,models,model_cap*64) free(models) }
         models=grown
         if draw_recs { memcpy(recs,draw_recs,model_cap*32) free(draw_recs) }
         draw_recs=recs model_cap=cap
      }
      memcpy(models+n*64,model,64)
      _ball(n,model,low,high)
      def int roff=n*32
      def gpu=m.get("gpu_draw",0)
      if is_list(gpu) && gpu.len>=8 && gpu[0] && gpu[2] && int(gpu[5])>0 && !m.get("dynamic_vertices",false) {
         store32(draw_recs,int(gpu[0]),roff)
         store32(draw_recs,int(gpu[1]),roff+4)
         store32(draw_recs,int(gpu[2]),roff+8)
         store32(draw_recs,int(gpu[3]),roff+12)
         store32(draw_recs,int(gpu[5]),roff+16)
         store32(draw_recs,gpu[7] ? 1 : 0,roff+20)
         store32(draw_recs,1,roff+24)
      } else {
         store32(draw_recs,0,roff+24)
      }
      queued=queued.append(m)
   }
   ;; World sphere of part n: center and radius, radius -1 without a box.
   fn _ball(int n,ptr m,any low,any high) {
      store32_f32(balls,-1.0,n*16+12)
      if !is_list(low) || !is_list(high) || low.len<3 || high.len<3 { return }
      def f64 x=0.5*(float(low[0])+float(high[0])),y=0.5*(float(low[1])+float(high[1])),z=0.5*(float(low[2])+float(high[2]))
      def f64 a=float(high[0])-x,b=float(high[1])-y,c=float(high[2])-z
      mut f64 grow=0.0
      for col in range(3) {
         def f64 u=load32_f32(m,16*col),v=load32_f32(m,16*col+4),w=load32_f32(m,16*col+8)
         grow=float(max(grow,u*u+v*v+w*w))
      }
      def f64 r=sqrt((a*a+b*b+c*c)*grow)
      if !(r>=0.0 && r<1e12) { return }
      for row in range(3) {
         store32_f32(balls,load32_f32(m,4*row)*x+load32_f32(m,16+4*row)*y+load32_f32(m,32+4*row)*z+load32_f32(m,48+4*row),n*16+4*row)
      }
      store32_f32(balls,r,n*16+12)
   }
   ;; Whether part n can mark tile's texels: inside its square, and wider
   ;; than one texel. Its depth range holds the whole scene.
   fn _in_tile(int n,int tile) bool {
      def f64 r=load32_f32(balls,n*16+12)
      if r<0.0 { return true }
      def f64 x=load32_f32(balls,n*16),y=load32_f32(balls,n*16+4),z=load32_f32(balls,n*16+8)
      def ptr m=storage+64*tile
      for row in range(2) {
         def f64 a=load32_f32(m,4*row),b=load32_f32(m,16+4*row),c=load32_f32(m,32+4*row)
         def f64 span=r*sqrt(a*a+b*b+c*c)
         if abs(a*x+b*y+c*z+load32_f32(m,48+4*row))>1.0+span || span*float(tile_w)<1.0 { return false }
      }
      true
   }
   fn collect_begin() bool {
      extra=[] _free_props()
      gathering=light>=0 && !failed
      gathering
   }
   fn collect_end() { gathering=false }
   fn collecting() bool { gathering }
   ;; draw_mesh while collecting: queue the mesh with the current model.
   fn collect(dict m,any model) bool {
      if !gathering || !is_list(model) || model.len!=18 { return true }
      def int slot=_keep_model(model)
      if slot>=0 { extra=extra.append([m,slot]) }
      true
   }
   fn _keep_model(list model) int {
      def int n=extra.len+props.len
      if n>=extra_cap {
         def int cap=extra_cap<16 ? 16 : extra_cap*2
         def ptr grown=zalloc(cap*64)
         if !grown { return -1 }
         if extra_models { memcpy(grown,extra_models,extra_cap*64) free(extra_models) }
         extra_models=grown extra_cap=cap
      }
      for i in range(16) { store32_f32(extra_models,float(model[2+i]),n*64+4*i) }
      n
   }
   ;; draw_effect_vertices while collecting. The caller reuses its buffer.
   fn collect_effect(ptr p,int count,any model) bool {
      if !gathering || !p || count<3 || !is_list(model) || model.len!=18 { return true }
      def ptr copy=malloc(count*VERTEX_STRIDE)
      if !copy { return true }
      def int slot=_keep_model(model)
      if slot<0 { free(copy) return true }
      memcpy(copy,p,count*VERTEX_STRIDE)
      props=props.append([to_int(copy),count,slot])
      true
   }
   fn _draw(dict m,ptr model) {
      def gpu=m.get("gpu_draw",0)
      if is_list(gpu) && gpu.len>=8 && gpu[0] && gpu[2] && int(gpu[5])>0 && !m.get("dynamic_vertices",false) {
         glLoadMatrixf(model)
         glBindBuffer(0x8892,gpu[0])
         glBindBuffer(0x8893,gpu[2])
         vertex_offset(3,0x1406,VERTEX_STRIDE,gpu[1])
         indexed_offset(4,gpu[5],gpu[7] ? 0x1405 : 0x1403,gpu[3])
         return
      }
      def ptr p=__ffi_untag_ptr(m.get("ptr",0))
      def int n=int(m.get("draw_count",m.get("count",0)))
      if !p || n<=0 { return }
      glLoadMatrixf(model)
      glBindBuffer(0x8892,0)
      glBindBuffer(0x8893,0)
      glVertexPointer(3,0x1406,VERTEX_STRIDE,p)
      def ptr ix=__ffi_untag_ptr(m.get("idx_ptr",0))
      def int count=int(m.get("draw_index_count",m.get("index_count",0)))
      if ix && count>0 { glDrawElements(4,count,m.get("index_type_u32",false) ? 0x1405 : 0x1403,ix) }
      else { glDrawArrays(4,0,n) }
   }
   fn _render() bool {
      if !_targets() || !_fill_program() { return false }
      glUseProgram(0)
      glBindFramebuffer(framebuffer,depth_fbo)
      glViewport(0,0,tile_w,3*tile_h)
      glColorMask(0,0,0,0)
      glDepthMask(1)
      glDepthFunc(0x0201)
      glEnable(0x0B71)
      glDisable(0x0C11)
      glDisable(0x0B44)
      glDisable(0x0B50)
      glDisable(0x8037)
      glDisable(0x0BE2)
      glDisable(texture2d)
      glClearDepth(1.0)
      glEnable(0x0C11)
      for i in range(3) {
         glClientActiveTexture(0x84C0+i)
         glDisableClientState(0x8078)
      }
      glDisableClientState(0x8076)
      glDisableClientState(0x8075)
      glEnableClientState(0x8074)
      glMatrixMode(projection)
      glPushMatrix()
      glMatrixMode(modelview)
      glPushMatrix()
      for tile in range(3) {
         if tile==kept { continue }
         glViewport(0,tile*tile_h,tile_w,tile_h)
         glScissor(0,tile*tile_h,tile_w,tile_h)
         glClear(0x0100)
         glMatrixMode(projection)
         glLoadMatrixf(storage+64*tile)
         glMatrixMode(modelview)
         mut int cur_vbo=-1,cur_ibo=-1,cur_voff=-1
         mut ptr cur_mat=0
         def int qn=queued.len
         for i in range(qn) {
            if !_in_tile(i,tile) { continue }
            def int roff=i*32
            if draw_recs && load32(draw_recs,roff+24)==1 {
               def ptr mp=models+i*64
               mut bool same_mat=cur_mat!=0
               if same_mat {
                  mut int mo=0
                  while mo<64 {
                     if load64(mp,mo)!=load64(cur_mat,mo) { same_mat=false break }
                     mo+=8
                  }
               }
               if !same_mat { glLoadMatrixf(mp) cur_mat=mp }
               def int vbo=load32(draw_recs,roff),voff=load32(draw_recs,roff+4),ibo=load32(draw_recs,roff+8)
               if vbo!=cur_vbo { glBindBuffer(0x8892,vbo) cur_vbo=vbo cur_voff=-1 }
               if ibo!=cur_ibo { glBindBuffer(0x8893,ibo) cur_ibo=ibo }
               if (voff&63)==0 {
                  if cur_voff!=0 { vertex_offset(3,0x1406,VERTEX_STRIDE,0) cur_voff=0 }
                  indexed_base_vertex(4,load32(draw_recs,roff+16),load32(draw_recs,roff+20)!=0 ? 0x1405 : 0x1403,load32(draw_recs,roff+12),voff>>6)
               } else {
                  if voff!=cur_voff { vertex_offset(3,0x1406,VERTEX_STRIDE,voff) cur_voff=voff }
                  indexed_offset(4,load32(draw_recs,roff+16),load32(draw_recs,roff+20)!=0 ? 0x1405 : 0x1403,load32(draw_recs,roff+12))
               }
            } else {
               _draw(queued[i],models+i*64)
               cur_vbo=-1 cur_ibo=-1 cur_voff=-1 cur_mat=0
            }
         }
         if tile<2 && extra.len>0 {
            for item in extra { _draw(item[0],extra_models+int(item[1])*64) }
         }
      }
      if props.len>0 && _solid_program() {
         glUseProgram(solid)
         glBindBuffer(0x8892,0)
         glClientActiveTexture(0x84C0)
         glEnableClientState(0x8078)
         for tile in range(2) {
            if tile==kept { continue }
            glViewport(0,tile*tile_h,tile_w,tile_h)
            glScissor(0,tile*tile_h,tile_w,tile_h)
            glMatrixMode(projection)
            glLoadMatrixf(storage+64*tile)
            glMatrixMode(modelview)
            for item in props {
               def ptr p=__ffi_untag_ptr(item[0])
               glLoadMatrixf(extra_models+int(item[2])*64)
               glVertexPointer(3,0x1406,VERTEX_STRIDE,p)
               glTexCoordPointer(2,0x1406,VERTEX_STRIDE,p+12)
               glDrawArrays(4,0,int(item[1]))
            }
         }
         glDisableClientState(0x8078)
         glUseProgram(0)
      }
      glBindBuffer(0x8892,0)
      glBindBuffer(0x8893,0)
      glPopMatrix()
      glMatrixMode(projection)
      glPopMatrix()
      glMatrixMode(modelview)
      ;; Fill pass: depth atlas -> R32F atlas.
      glBindFramebuffer(framebuffer,atlas_fbo)
      glViewport(0,0,tile_w,3*tile_h)
      glDisable(0x0B71)
      glDepthMask(0)
      glColorMask(1,1,1,1)
      glUseProgram(fill)
      glUniform2f(fill_tile,float(tile_w),float(tile_h))
      glActiveTexture(0x84C3)
      glBindTexture(texture2d,depth_tex)
      for tile in range(3) {
         if tile==kept { continue }
         glScissor(0,tile*tile_h,tile_w,tile_h)
         glRectf(-1.0,-1.0,1.0,1.0)
      }
      true
   }
   fn end_depth() {
      if light<0 || failed || !storage { return }
      glGetIntegerv(0x8CA6,storage+400)
      glGetIntegerv(0x8CAA,storage+404)
      glPushAttrib(0x000fffff)
      glPushClientAttrib(2)
      def ok=_render()
      glBindFramebuffer(0x8CA9,load32(storage,400))
      glBindFramebuffer(0x8CA8,load32(storage,404))
      glPopClientAttrib()
      glPopAttrib()
      queued=[]
      owed=!ok
      glUseProgram(shader)
      if !ok {
         failed=true
         print("[gl] Sun cascade framebuffer unavailable")
         glActiveTexture(0x84C0)
         return
      }
      glActiveTexture(0x84C3)
      glBindTexture(texture2d,atlas)
      glActiveTexture(0x84C0)
      glUniformMatrix4fv(near_slot,1,0,storage+192)
      glUniformMatrix4fv(mid_slot,1,0,storage+256)
      glUniformMatrix4fv(far_slot,1,0,storage+320)
      glUniform4f(splits_slot,split0,split1,blend0,blend1)
      glUniform1f(reach_slot,reach)
      glUniform4f(atlas_slot,1.0,float(tile_w),float(tile_h),perspective ? 1.0 : -1.0)
      glUniform1i(sun_slot,light)
      drawn=true drawn_far=perspective drawn0=split0 drawn1=split1 drawn2=blend0 drawn3=blend1
      lit.sun(atlas,storage+192,split0,split1,blend0,blend1,tile_w,tile_h,perspective)
   }
} #else {
   fn configure(int program,int sun,list low,list high,any vp,int width,int height,f64 dx,f64 dy,f64 dz,bool first=false) {}
   fn begin_depth() bool { false }
   fn stage(ptr scene,int id) int { 0 }
   fn submit(dict m,ptr model,any low=0,any high=0) {}
   fn end_depth() {}
   fn release() {}
   fn collect_begin() bool { false }
   fn collect_end() {}
   fn collecting() bool { false }
   fn collect(dict m,any model) bool { true }
   fn collect_effect(ptr p,int count,any model) bool { true }
}
