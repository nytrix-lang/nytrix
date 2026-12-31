;; Destructible static asset mode. The authored glTF BVH supplies the
;; occupancy and albedo, never a substitute demo mesh. The original model
;; remains intact and reset restores its normal rendering.
module core.os.render.viewer.engine.editor.voxel(active,enabled,release,build_tree,command,advance,camera_focus,prepare,draw,status,world_handle,scene_handle,receivers,bind_receivers,shadow_bounds,draw_shadow)
use core
use core.str as str
use core.common as common
use core.math (sqrt)
use core.math.physics.storage as st
use core.math.physics.voxel as vox
use core.math.physics.solver as solver
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.voxel.surface as volume
use core.os.render.viewer.graphics.voxel.scene as chunks
use core.os.render.viewer.graphics.voxel.rays as ray
use core.os.render.viewer.graphics.voxel.receiver as receiver
use core.os.render.viewer.engine.editor.preview as preview
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.model as model_loader
use core.tbuf (i64buf_load)

mut ptr world=0
mut ptr field=0
mut ptr mapping=0
mut int resolution=0
mut int tile=0
mut int tiles=0
mut int authored_chunks=0
mut int authored_cells=0
mut f64 ox=0.0
mut f64 oy=0.0
mut f64 oz=0.0
mut f64 unit=0.0
mut bool indirect=true
mut bool playing=false
mut bool dirty=false
mut f64 accumulator=0.0
mut bool follow=true
mut f64 follow_radius=16.0
mut ptr receiver_geometry=0
mut ptr receiver_pixels=0
mut int receiver_texture=-1
mut bool atlas_dirty=false
mut ptr receiver_history=0
mut bool atlas_upload=false
mut list _shadow_local_bounds=[]

;; Half of the prior 12^3 receiver tracing lattice, reconstructed by the
;; ordinary material shader. Five passes sample at most 216 probes each.
def int ATLAS_FULL_RES=12
def int ATLAS_RES=6
def int ATLAS_TILES=3
def int ATLAS_W=18
def int ATLAS_H=12
def list receiver_matrix=mat.mat4_identity()

fn active() bool { field!=0 }

fn enabled(str feature) bool {
   if !active() { return false }
   if feature=="gravity" { return read_f(world,8)!=0.0 }
   if feature=="gi" { return indirect }
   if feature=="follow" { return follow }
   feature=="play" && playing
}

fn receivers() bool { receiver_geometry!=0 }

fn world_handle() ptr { world }

fn scene_handle() ptr { field }

fn release() {
   if receiver_texture>=0 {
      gfx.renderer_set_voxel_irradiance(-1,0,0,[])
      _=gfx.texture_destroy(receiver_texture)
      receiver_texture=-1
   }
   if receiver_pixels { free(receiver_pixels) receiver_pixels=0 }
   if receiver_history { receiver.release(receiver_history) receiver_history=0 }
   if field { chunks.release(field) field=0 }
   if world { st.destroy(world) world=0 }
   if receiver_geometry { tri.destroy(receiver_geometry) receiver_geometry=0 }
   if mapping { free(mapping) mapping=0 }
   resolution=0 tile=0 tiles=0 authored_chunks=0 authored_cells=0
   dirty=false playing=false accumulator=0.0 indirect=true
   follow=true follow_radius=16.0
   atlas_dirty=false
   atlas_upload=false
   _shadow_local_bounds=[]
}

fn _offset(int x,int y,int z,int stride) int { x+stride*(y+stride*z) }

fn _flood(ptr colors,int stride,int fallback) bool {
   ;; Padding makes the outer boundary unambiguously empty. Flood through
   ;; face-adjacent empty cells; only enclosed empty cells become solid.
   def count=stride*stride*stride
   def queue=malloc(count*4)
   if !queue { return false }
   store32(colors,1,0) store32(queue,0,0)
   mut head,tail=0,1
   while head<tail {
      def i=int(load32(queue,4*head))
      head+=1
      def x=i%stride
      def y=int(i/stride)%stride
      def z=int(i/(stride*stride))
      mut axis=0
      while axis<6 {
         def c=axis<2 ? x : axis<4 ? y : z
         def sign=(axis&1)==0 ? -1 : 1
         if c+sign>=0 && c+sign<stride {
            def d=axis<2 ? 1 : axis<4 ? stride : stride*stride
            def j=i+sign*d
            if load32(colors,4*j)==0 {
               store32(colors,1,4*j) store32(queue,j,4*tail)
               tail+=1
            }
         }
         axis+=1
      }
   }
   mut i=0
   while i<count {
      def color=int(load32(colors,4*i))
      if color==0 { store32(colors,fallback,4*i) }
      elif color==1 { store32(colors,0,4*i) }
      i+=1
   }
   free(queue)
   true
}

fn build_tree(ptr tree,int res=8,int side=4,int limit=2,ptr receiver=0) bool {
   "Borrow a static authored triangle BVH. Bound total grid, live cells and physics arena before allocation."
   if !tree || tri.face_count(tree)<1 || tri.face_count(tree)>100000 || res<2 || res>64 ||
   side<1 || side>8 || limit<1 || limit>chunks.MAX_CHUNKS || limit*side*side*side>chunks.MAX_LIVE { return false }
   def nt=int((res+side-1)/side)
   def slots=nt*nt*nt
   def grid=volume.bake(tree,res)
   if !grid { return false }
   def x,y,z=read_f(grid,2),read_f(grid,3),read_f(grid,4)
   def h=read_f(grid,5)
   def stride=res+2
   def color_grid=malloc(4*stride*stride*stride)
   if !color_grid { volume.release(grid) return false }
   memset(color_grid,0,4*stride*stride*stride)
   def end=8+2*(i64buf_load(grid,1)+1)
   mut fallback=0xffaaaaaa
   mut i=8
   while i<end {
      def key=i64buf_load(grid,i)
      if key!=0 {
         def color=(i64buf_load(grid,i+1)&0xffffff)|0xff000000
         store32(color_grid,color,4*_offset(key&1023,(key>>10)&1023,(key>>20)&1023,stride))
         fallback=color
      }
      i+=2
   }
   volume.release(grid)
   if !_flood(color_grid,stride,fallback) { free(color_grid) return false }
   def cells=side*side*side
   ;; The tile address map is dense, but backing is reserved only for
   ;; occupied tiles. Sparse authored geometry can use the full grid.
   def map=malloc(4*slots)
   if !map { free(color_grid) return false }
   memset(map,0,4*slots)
   mut capacity=0
   mut gz=0
   while gz<res {
      mut gy=0
      while gy<res {
         mut gx=0
         while gx<res {
            if load32(color_grid,4*_offset(gx+1,gy+1,gz+1,stride))!=0 {
               def at=4*_offset(int(gx/side),int(gy/side),int(gz/side),nt)
               if load32(map,at)==0 { store32(map,1,at) capacity+=1 }
            }
            gx+=1
         }
         gy+=1
      }
      gz+=1
   }
   if capacity<1 || capacity>chunks.MAX_CHUNKS || capacity*cells>chunks.MAX_BACKING {
      free(map) free(color_grid) return false
   }
   def w=st.create(2*limit*cells+1,receiver)
   if !w { free(map) free(color_grid) return false }
   def p=chunks.create(w,capacity,int(low(float(limit),float(capacity))),cells,cells)
   def bytes=malloc(cells)
   if !p || !bytes {
      if p { chunks.release(p) }
      if map { free(map) }
      if bytes { free(bytes) }
      st.destroy(w) free(color_grid) return false
   }
   write_f(w,8,0.0)
   ;; A real floor collider sits just below the voxelized source bounds.
   def span=h*float(res)
   if !receiver && !st.add_body(w,st.STATIC,st.BOX,x+span*0.5,y-h*0.75,z+span*0.5,span*2.0,h*0.5,span*2.0) {
      chunks.release(p) st.destroy(w) free(map) free(bytes) free(color_grid) return false
   }
   mut count,total=0,0
   i=0
   while i<slots {
      if load32(map,4*i)==0 { i+=1 continue }
      def tx=(i%nt)*side
      def ty=(int(i/nt)%nt)*side
      def tz=int(i/(nt*nt))*side
      mut n=0
      mut k=0
      mut color=fallback
      while k<cells {
         def gx=tx+k%side
         def gy=ty+int(k/side)%side
         def gz=tz+int(k/(side*side))
         def c=gx<res && gy<res && gz<res ? int(load32(color_grid,4*_offset(gx+1,gy+1,gz+1,stride))) : 0
         store8(bytes,c!=0 ? 1 : 0,k)
         if c!=0 { n+=1 color=c }
         k+=1
      }
      if n>0 {
         def id=chunks.register(p,bytes,cells,side,side,side,x+h*float(tx),y+h*float(ty),z+h*float(tz),h,color)
         if id<0 { chunks.release(p) st.destroy(w) free(map) free(bytes) free(color_grid) return false }
         store32(map,id+1,i*4)
         k=0
         while k<cells {
            if load8(bytes,k)!=0 {
               def a=k%side
               def b=int(k/side)%side
               def c=int(k/(side*side))
               _=chunks.set_cell_color(p,id,a,b,c,int(load32(color_grid,4*_offset(tx+a+1,ty+b+1,tz+c+1,stride))))
            }
            k+=1
         }
         count+=1 total+=n
      }
      i+=1
   }
   free(bytes) free(color_grid)
   if count==0 || chunks.stream(p,x+span*0.5,y+span*0.5,z+span*0.5,span*2.0)<1 {
      chunks.release(p) st.destroy(w) free(map) return false
   }
   release()
   world=w field=p mapping=map
   receiver_geometry=receiver
   resolution=res tile=side tiles=nt authored_chunks=count authored_cells=total
   ox=x oy=y oz=z unit=h dirty=true
   follow=true follow_radius=2.0*float(res)
   true
}

fn _chunk_id(int x,int y,int z) int {
   if !active() || x<0 || y<0 || z<0 || x>=resolution || y>=resolution || z>=resolution { return -1 }
   int(load32(mapping,4*_offset(int(x/tile),int(y/tile),int(z/tile),tiles)))-1
}

fn _cut(int x,int y,int z,bool blast) int {
   def id=_chunk_id(x,y,z)
   if id<0 || !chunks.resident(field,id) { return -1 }
   mut index=0
   mut handle=0
   while true {
      def root=chunks.root(field,id,index)
      if !root { return -1 }
      handle=vox.cell_handle(world,root,x%tile,y%tile,z%tile)
      if handle { break }
      index+=1
   }
   def a=st.resolve(world,handle)
   def px,py,pz=read_f(world,a),read_f(world,a+1),read_f(world,a+2)
   def count=chunks.cut(field,id,x%tile,y%tile,z%tile)
   if count<0 { return count }
   if blast {
      index=0
      while index<count {
         def root=chunks.cut_component(field,index)
         def r=st.resolve(world,root)
         def dx,dy,dz=read_f(world,r)-px,read_f(world,r+1)-py,read_f(world,r+2)-pz
         def distance=sqrt(dx*dx+dy*dy+dz*dz)
         if distance>1e-10 {
            def force=3.0*unit/(read_f(world,r+6)*distance)
            _=solver.impulse(world,root,force*dx,force*dy,force*dz)
         }
         index+=1
      }
   }
   dirty=true
   count
}

fn _focus(f64 x,f64 y,f64 z,f64 radius) int {
   if !(radius>=0.0 && radius<=1024.0) { return -1 }
   def previous=chunks.stream_revision(field)
   def n=chunks.stream(field,ox+unit*(x+0.5),oy+unit*(y+0.5),oz+unit*(z+0.5),radius*unit)
   if previous!=chunks.stream_revision(field) { dirty=true }
   n
}

fn camera_focus(list model,f64 x,f64 y,f64 z) bool {
   "Stream nearest chunks to the rendered camera, transformed from fitted world space to authored grid units."
   if !active() || !follow || model.len!=18 { return false }
   ;; Invert the affine model's three columns analytically, including an
   ;; edited nonuniform scale. A singular transform leaves residency alone.
   def a,b,c=float(model[2]),float(model[3]),float(model[4])
   def d,e,f=float(model[6]),float(model[7]),float(model[8])
   def g,h,i=float(model[10]),float(model[11]),float(model[12])
   def u,v,t=x-float(model[14]),y-float(model[15]),z-float(model[16])
   def j,k,l=e*i-f*h,f*g-d*i,d*h-e*g
   def det=a*j+b*k+c*l
   if det==0.0 { return false }
   def px=(u*j+v*k+t*l)/det
   def py=(u*(h*c-i*b)+v*(i*a-g*c)+t*(g*b-h*a))/det
   def pz=(u*(b*f-c*e)+v*(c*d-a*f)+t*(a*e-b*d))/det
   if !(px>= -1e20 && px<=1e20 && py>= -1e20 && py<=1e20 && pz>= -1e20 && pz<=1e20) { return false }
   def previous=chunks.stream_revision(field)
   _=_focus((px-ox)/unit-0.5,(py-oy)/unit-0.5,(pz-oz)/unit-0.5,follow_radius)
   previous!=chunks.stream_revision(field)
}

fn _step(int count) bool {
   mut i=0
   while i<count {
      if !solver.step(world) { playing=false dirty=true return false }
      i+=1
   }
   dirty=true
   true
}

fn advance(f64 dt) bool {
   if !active() { return false }
   ;; The existing Engine update hook requests redraws until temporal
   ;; receiver sampling settles, including a paused static voxel world.
   def pending=receivers() && indirect && (atlas_dirty || atlas_upload || receiver.passes(receiver_history)<receiver.MAX_PASSES)
   if !playing { return pending }
   accumulator+=low(0.1,high(0.0,dt))
   mut n=0
   while accumulator>=1.0/60.0 && n<4 {
      if !_step(1) { return true }
      accumulator-=1.0/60.0 n+=1
   }
   accumulator=low(accumulator,1.0/60.0)
   n>0 || pending
}

fn prepare() int {
   if !active() { return -1 }
   if dirty {
      def n=receivers() ? 0 : int(low(16.0,float(resolution+4)))
      def step=unit*float(resolution+4)/float(n>0 ? n : 1)
      def result=chunks.prepare(field,ox-2.0*unit,oy-0.25*unit,oz-2.0*unit,n,n,step,0xffa4aaa9,indirect)
      if result<0 { return result }
      if common.env_truthy("NY_UI_STUDIO_TRACE") {
         def grid=chunks.ray_grid(field)
         print("[studio] unified voxel ray grid",ray.resolution(grid),"static cells",ray.static_count(grid),
            "dynamic boxes",ray.dynamic_count(grid),"GPU raster",ray.raster_gpu(grid))
      }
      dirty=false
      atlas_dirty=true
      _shadow_local_bounds=[]
   }
   chunks.face_count(field)*6
}

fn bind_receivers(list model) bool {
   "Bind the live irradiance atlas before ordinary scene material draws."
   if !receivers() || !indirect || !gfx.vk_available() || prepare()<0 {
      gfx.renderer_set_voxel_irradiance(-1,0,0,[])
      return false
   }
   if !receiver_pixels {
      receiver_pixels=malloc(ATLAS_W*ATLAS_H*4)
      atlas_dirty=true
   }
   if !receiver_history {
      receiver_history=receiver.create(ATLAS_FULL_RES)
      atlas_dirty=true
   }
   if !receiver_pixels || !receiver_history { return false }
   def span=unit*float(resolution)
   def step=2.0*span/float(ATLAS_RES)
   def x,y,z=ox-0.5*span,oy-0.5*span,oz-0.5*span
   if atlas_dirty {
      if !receiver.reset(receiver_history,x,y,z,step) { return false }
      atlas_dirty=false
   }
   if receiver.passes(receiver_history)<receiver.MAX_PASSES {
      if !receiver.update(receiver_history,field,receiver_pixels) { return false }
      atlas_upload=true
   }
   if atlas_upload {
      if receiver_texture<0 {
         receiver_texture=gfx.texture_create_rgba(ATLAS_W,ATLAS_H,receiver_pixels,37,0)
         if receiver_texture<0 { return false }
      } elif !gfx.texture_update_rgba(receiver_texture,ATLAS_W,ATLAS_H,receiver_pixels) {
         gfx.renderer_set_voxel_irradiance(-1,0,0,[])
         return false
      }
      atlas_upload=false
      if common.env_truthy("NY_UI_STUDIO_TRACE") {
         print("[studio] voxel receiver temporal pass",receiver.passes(receiver_history),"probes",receiver.probe_samples(receiver_history),"texture",receiver_texture)
      }
   }
   receiver_matrix[17]=0.0
   _=mat.mat4_inverse_into(model,receiver_matrix)
   if receiver_matrix[17]==0.0 {
      gfx.renderer_set_voxel_irradiance(-1,0,0,[])
      return false
   }
   mut j=0
   while j<3 {
      mut k=0
      while k<4 {
         def i=2+j+4*k
         def offset=k==3 ? (j==0 ? x : j==1 ? y : z) : 0.0
         receiver_matrix[i]=(float(receiver_matrix[i])-offset)/step
         k+=1
      }
      j+=1
   }
   gfx.renderer_set_voxel_irradiance(receiver_texture,ATLAS_RES,ATLAS_TILES,receiver_matrix)
   true
}

fn shadow_bounds(list model) list {
   def count=prepare()
   if count<=0 || model.len!=18 { return [] }
   if _shadow_local_bounds.len!=6 {
      def p=chunks.vertices(field)
      mut f64 lx=load32_f32(p,0), ly=load32_f32(p,4), lz=load32_f32(p,8)
      mut f64 hx=lx, hy=ly, hz=lz
      mut i=1
      while i<count {
         def q=p+64*i
         def f64 x=load32_f32(q,0), y=load32_f32(q,4), z=load32_f32(q,8)
         lx=low(lx,x) ly=low(ly,y) lz=low(lz,z)
         hx=high(hx,x) hy=high(hy,y) hz=high(hz,z)
         i+=1
      }
      _shadow_local_bounds=[lx,ly,lz,hx,hy,hz]
   }
   mut f64 lx=1e30, ly=1e30, lz=1e30
   mut f64 hx=-1e30, hy=-1e30, hz=-1e30
   mut i=0
   while i<8 {
      def q=mat.mat4_mul_vec4(model,[_shadow_local_bounds[(i&1)!=0 ? 3 : 0],_shadow_local_bounds[(i&2)!=0 ? 4 : 1],_shadow_local_bounds[(i&4)!=0 ? 5 : 2],1.0])
      lx=low(lx,float(q[0])) ly=low(ly,float(q[1])) lz=low(lz,float(q[2]))
      hx=high(hx,float(q[0])) hy=high(hy,float(q[1])) hz=high(hz,float(q[2]))
      i+=1
   }
   [[lx,ly,lz],[hx,hy,hz]]
}

fn _draw_vk(bool shadowed) bool {
   ;; Voxel radiance is precomputed, but the live sun map can attenuate it.
   ;; Explicit opaque material state prevents a preceding glTF material's
   ;; alpha/transmission settings from suppressing the shadow caster.
   gfx.set_unlit(true)
   vk.set_material_packed(0xffffffff,0xff00)
   vk.bind_default_texture()
   vk.set_vertex_color_mode(shadowed ? 129 : 1)
   def ok=vk.draw_vertices_raw(chunks.vertices(field),chunks.face_count(field)*6,-1,vk._get_mesh_opaque_unlit_nocull_pipeline())
   vk.set_vertex_color_mode(0)
   gfx.set_unlit(false)
   ok
}

fn draw_shadow() bool {
   if !gfx.vk_available() || prepare()<=0 { return false }
   _draw_vk(false)
}

fn draw(bool shadowed=false) bool {
   if prepare()<=0 { return false }
   if shadowed && gfx.vk_available() { return _draw_vk(true) }
   def ok=chunks.draw(field)
   gfx.set_unlit(false)
   ok
}

fn status() str {
   if !active() { return "Destructible voxel mode is off." }
   "Voxel asset: "+to_str(authored_cells)+" authored cells, "+to_str(chunks.resident_count(field))+"/"+to_str(authored_chunks)+
   " resident chunks, "+to_str(st.body_count(world)-(receivers() ? 0 : 1))+" active physics rows, GI "+(indirect ? "on" : "off")+
   ", "+(playing ? "playing" : "paused")+", "+(follow ? "camera streaming" : "manual streaming")
}

fn _int_arg(list parts,int i,int fallback) int {
   if i>=parts.len { return fallback }
   def s=to_str(parts[i])
   def n=str.atoi(s)
   s==to_str(n) ? n : -1
}

fn _option(str action,list parts) str {
   if action=="follow" {
      def enabled=to_str(parts.get(2,"on"))!="off"
      def radius=parts.len>3 ? str.atof(to_str(parts[3])) : follow_radius
      if !(radius>0.0 && radius<=1024.0) { return "Follow radius must be positive, in grid units." }
      follow=enabled follow_radius=radius
   }
   elif action=="gi" { indirect=to_str(parts.get(2,"on"))!="off" dirty=true }
   elif action=="gravity" { write_f(world,8,to_str(parts.get(2,"on"))=="off" ? 0.0 : -9.81*unit) }
   elif action!="status" { return "Unknown voxel command. See voxel help." }
   ""
}

fn command(any asset,list parts) str {
   def action=to_str(parts.get(1,"status"))
   if action=="reset" || action=="off" { release() return status() }
   if action=="build" || action=="attach" {
      if !is_dict(asset) || !asset.contains("gltf_data") { return "Load a static glTF asset first." }
      def source=asset.get("gltf_data",{}).get("gltf",{})
      if source.get("animations",[]).len>0 || source.get("skins",[]).len>0 ||
      asset.get("physics",{}).get("world",0) { return "Voxel mode requires an unanimated asset with ordinary physics stopped." }
      def attach=action=="attach"
      if attach && (!gfx.vk_available() || parts.len<3) { return "Usage: voxel attach PATH [res tile limit] (Vulkan receiver materials, shared authored coordinates)." }
      def offset=attach ? 3 : 2
      def res=_int_arg(parts,offset,8)
      def side=_int_arg(parts,offset+1,4)
      def limit=_int_arg(parts,offset+2,2)
      if res<2 || res>64 || side<1 || side>8 || limit<1 || limit>chunks.MAX_CHUNKS || limit*side*side*side>chunks.MAX_LIVE {
         return "Usage: voxel build [resolution 2..64] [tile 1..8] [resident limit]; at most 512 chunks, 512 live cells and 32768 backing cells."
      }
      mut ptr receiver=0
      mut ptr tree=0
      if attach {
         def data=model_loader.load_model_file(to_str(parts[2]))
         if !is_dict(data) || data.contains("error") { return "Cannot read voxel source glTF." }
         def source_data=data.get("gltf",{})
         if source_data.get("animations",[]).len>0 || source_data.get("skins",[]).len>0 {
            gltf.gltf_free_data(data)
            return "Voxel source must be static."
         }
         tree=preview.authored({"gltf_data":data})
         gltf.gltf_free_data(data)
         if tree { receiver=preview.authored(asset) }
         if !receiver {
            if tree { tri.destroy(tree) }
            return "No authored receiver triangles."
         }
      } else { tree=preview.authored(asset) }
      if !tree { return "No authored triangle geometry." }
      def ok=build_tree(tree,res,side,limit,receiver)
      tri.destroy(tree)
      if !ok {
         if receiver { tri.destroy(receiver) }
         return "Voxel asset exceeds the bounded grid or physics budget."
      }
      print("[studio] "+status())
      return status()
   }
   if action=="help" { return "voxel build [res tile limit] | attach PATH [res tile limit] | cut X Y Z | blast X Y Z | focus X Y Z R | follow on/off [radius] | save PATH | load PATH | step N | play | pause | gi on/off | gravity on/off | reset | status" }
   if !active() { return "Use voxel build to activate a static asset." }
   if action=="save" || action=="load" {
      if parts.len!=3 { return "Usage: voxel "+action+" PATH" }
      def path=to_str(parts[2])
      if action=="save" { return chunks.checkpoint(field,path) ? "Voxel checkpoint saved." : "Could not save voxel checkpoint." }
      if !chunks.restore(field,path) { return "Checkpoint invalid or does not match this voxel asset." }
      playing=false follow=false accumulator=0.0 dirty=true
      return "Voxel checkpoint restored. "+status()
   }
   if action=="cut" || action=="blast" {
      def n=_cut(_int_arg(parts,2,-1),_int_arg(parts,3,-1),_int_arg(parts,4,-1),action=="blast")
      if n<0 { return "No editable resident cell at that grid coordinate." }
      def message="Voxel cell removed; "+to_str(n)+" fragments. "+status()
      print("[studio] "+message)
      return message
   }
   if action=="focus" || action=="stream" {
      if parts.len!=6 { return "Usage: voxel focus X Y Z R (grid units)." }
      def n=_focus(str.atof(to_str(parts[2])),str.atof(to_str(parts[3])),str.atof(to_str(parts[4])),str.atof(to_str(parts[5])))
      if n<0 { return "Cannot update resident chunks." }
      follow=false
      print("[studio] "+status())
      return status()
   }
   if action=="step" {
      def n=_int_arg(parts,2,1)
      if n<1 || n>600 { return "Voxel step accepts 1..600 ticks." }
      if !_step(n) { return "Voxel solver capacity exceeded." }
   } elif action=="play" { playing=true accumulator=0.0 }
   elif action=="pause" { playing=false accumulator=0.0 }
   else {
      def message=_option(action,parts)
      if message!="" { return message }
   }
   print("[studio] "+status())
   status()
}
