;; The island around the Museum. The GPU grows ground, blades, flowers,
;; trees and the sea from vertex numbers; this module only sends the eye, the wind
;; clock and the weather. See etc/assets/shaders/meadow.glsl.
module core.os.render.viewer.engine.world.ground.meadow(prepare,release,ready,draw,passes,sky_frame,swell_height)
use core
use core.os (ticks)
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.effects.liquid as liquid_fx
use core.os.render.viewer.engine.game as game
use core.os.render.viewer.graphics.environment.liquid as water
use core.os.render.backend.vk.renderer as vk_renderer
use core.os.render.backend.gl.resolve as gl_resolve
use core.common as common
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.viewer.graphics.environment.ocean as ocean
use core.os.render as gfx
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.graphics.geometry.matrix as rmat
use core.os.render.backend.vk.compute.queues as gpu_timing

;; mode, cell columns (rings for the ground and the sea), reach in metres, vertices
mut list passes=[
   ;; Three 96² grids at 1/2/4 m, four 192² grids at 8/16/32/64 m.
   ;; The near footprint and the far clip both stay fixed.
   [13.0,96.0,6144.0,1050624.0],
   [1.0,250.0,13.0,937500.0],
   ;; Mid blades 0.26 m apart to 80 m, so the dense three-stem fans carry
   ;; well past the middle distance. The distant field keeps its original
   ;; 17/22 m spacing in 456x322 fixed island cells, visible out to 320 m.
   ;; Whole plants retain their world anchors; the final 48 m fades into turf.
   [2.0,616.0,80.0,3415104.0],
   [3.0,456.0,320.0,440496.0],
   ;; The same 34 by 26 cells as island.mesh, including the last row.
   ;; 884 trees: 460 leaf cards plus 1392 bark vertices (384 stem, 576 main
   ;; limbs, 216 crown boughs, 216 curved roots). Species share this budget.
   [4.0,34.0,300.0,3670368.0],
   [6.0,34.0,300.0,509184.0],
   ;; The same trees and boulders on the continents' cells of that lattice,
   ;; in windows around the eye: 36x36 trees (+-144 m), 40x40 boulder cells.
   [15.0,36.0,150.0,5380992.0],
   [16.0,40.0,160.0,921600.0],
   ;; Low-poly stand-ins for the continents' trees beyond that window, out
   ;; to +-448 m: 112x112 cells x 42 vertices.
   [17.0,112.0,460.0,526848.0],
   ;; Ground props: 64x64 cells of 1.6 m to 52 m, a capped six-sided stick
   ;; (132 vertices) or one stone (24, with surplus slots dropped).
   [8.0,64.0,52.0,540672.0],
   ;; One 132-vertex ground patch per cell in the same 34x26 tree lattice:
   ;; capped logs, or leaf litter / flowers using their existing 72 vertices.
   [10.0,34.0,100.0,116688.0],
   ;; Sea life is drawn before the surface so shallow transmission reveals it.
   ;; 64x64 beds x 2 blades x 24 seagrass/kelp, 16 schools x 20 fish x 12.
   [7.0,0.0,0.0,200448.0],
   [5.0,120.0,8900.0,161280.0]
]

mut int _md_tree_tex= -1
mut str _md_tree_pixels=""

fn _tree_metadata() str {
   ;; One RGBA32F texel per fixed tree cell: presence, rendered foot height,
   ;; tree height, species. Empty cells stay zero and need one cheap fetch.
   if _md_tree_pixels.len==34*26*16 { return _md_tree_pixels }
   def ptr raw=malloc(34*26*16+32)
   if !raw { return "" }
   def str pixels=init_str(raw,34*26*16)
   memset(pixels,0,pixels.len)
   for j in range(26) { for i in range(34) {
         def t=island.tree(i,j)
         if t.len!=4 { continue }
         def int at=(j*34+i)*16
         store32_f32(pixels,1.0,at)
         store32_f32(pixels,island.tree_base(float(t[0]),float(t[1])),at+4)
         store32_f32(pixels,float(t[2]),at+8)
         store32_f32(pixels,float(t[3]),at+12)
      } }
   _md_tree_pixels=pixels
   pixels
}

fn prepare() bool {
   "Upload static tree metadata before drawing; failure keeps procedural shadows."
   if _md_tree_tex>=0 { return _md_tree_tex>0 && _md_tree_tex<1024 }
   if !gfx.meadow_supported() || !gfx.renderer_gpu_ready() { return false }
   def str pixels=_tree_metadata()
   if pixels.len!=34*26*16 { return false }
   ;; The existing raw upload supports RGBA32F directly. Nearest sampling and
   ;; no mipmaps preserve all four floats without color conversion or caches.
   _md_tree_tex=gfx.texture_create_rgba(34,26,pixels,109,0,33071,33071,false)
   _md_tree_tex>0 && _md_tree_tex<1024
}

fn release() {
   "Release after the renderer is idle, while its device is still alive."
   if _md_tree_tex>0 { gfx.texture_destroy(_md_tree_tex) }
   liquid_fx.reset()
   ocean.reset()
   _md_tree_tex= -1
   _md_tree_pixels=""
}

fn _cells_field(f64 cells) f64 {
   ;; Every pass uses fewer than 1024 cells. Positive table slots occupy the
   ;; higher bits; zero there means the shader uses its procedural fallback.
   def int count=int(cells)&1023
   def int table=_md_tree_tex>0 && _md_tree_tex<1024 ? _md_tree_tex+1 : 0
   float(count+1024*table)
}

mut any _md_frame=0
mut any _md_sky=0
mut any _md_near=0
mut any _md_mid=0

fn swell_height(f64 x,f64 z,f64 time,f64 wind,f64 storm) f64 {
   ocean.swell_height(x,z,time,wind,storm)
}

fn sky_frame(f64 ex,f64 ey,f64 ez) list {
   "Sky model payload: eye depth under the same swell, with a negative w marker."
   if !is_list(_md_sky) { _md_sky=rmat.mat4_identity() }
   def list frame=_md_sky
   def f64 swell=ocean.swell_height(ex,ez,ocean.time(),ocean.wind(),ocean.storm())
   frame[2]=island.water(ex,ey,ez)+swell-ey
   frame[17]= -1.0
   frame
}

fn ready(dict scene) bool {
   "True when the shader can replace the scene's static ground."
   if !gfx.meadow_supported() { return false }
   if !scene.contains("meadow") {
      mut bool found=false
      for item in scene["gltf_data"]["gltf"].get("materials",[]) {
         if to_str(item.get("name",""))=="Landscape / Meadow" { found=to_str(item.get("alphaMode",""))=="MASK" }
      }
      scene["meadow"]=found
   }
   scene["meadow"]
}

fn _band_frame(list m,list pass,list f) list {
   ;; Both matrices must survive until the compute call reads them. Reuse
   ;; separate storage across frames instead of appending two new lists.
   for i in range(2,18) { f[i]=m[i] }
   f[7]=float(pass[0]) f[8]=float(pass[2]) f[9]=_cells_field(float(pass[1]))
   f
}

fn draw(list projection,f64 ex,f64 ey,f64 ez,f64 fx,f64 fy,f64 fz,f64 scale=1.0,f64 tx=0.0,f64 ty=0.0,f64 tz=0.0,int phase=0,bool skip_compute=false) bool {
   "Draw the landscape in scene metres: phase 0 all, 1 opaque, 2 water over the completed scene, 3 fast portal-LOD opaque."
   daylight.mark()
   if !is_list(_md_frame) { _md_frame=rmat.mat4_identity() }
   def list m=_md_frame
   def f64 storm=ocean.storm()
   ;; Keep the native interface for portals, distant views and MSAA. Near
   ;; the water the depth resolve sees the unobstructed shore and sky.
   def bool primary=!game.in_subview() && (abs(float(projection[5]))+abs(float(projection[9]))+abs(float(projection[13])))>1e-8
   def bool resolve=primary && (phase==1 || phase==2) && ey<=island.sea+0.18 && water.mode>0 &&
   (gfx.vk_available() ? common.reverse_depth() && vk_renderer.temporal_depth_available() : gl_resolve.samples()<=1)
   def f64 flag=resolve ? 0.25 : 0.0
   m[2]=ex m[3]=ey m[4]=ez m[5]=ocean.time()
   m[6]=ocean.wind()
   ;; Preserve the legacy frame for dry weather. Negative values encode
   ;; 8 bits of snow, 8 of cloud and 7 of swell, plus the precipitation kind.
   def f64 cloud=weather.cloud_cover()
   def f64 cover=cloud<0.0 ? 0.0 : (cloud>1.0 ? 1.0 : cloud)
   def int depth=int(255.0*weather.snow_layer(0,weather.falling==2,cover,ticks())+0.5)
   m[10]=fx m[11]=fy m[12]=fz m[13]=storm
   if depth>0 || weather.falling==2 || abs(cover-storm)>0.001 {
      def int flags=weather.falling==2 ? 8388608 : 0
      m[13]= -float(1+depth+256*int(cover*255.0+0.5)+65536*int(storm*127.0+0.5)+flags)
   }
   m[14]=tx m[15]=ty m[16]=tz m[17]=scale
   gfx.set_view_proj(projection,true)
   ;; GPU compute blade/tree/boulder culling is on by default (measured -26%
   ;; frame time & 5x tighter jitter on lavapipe); NY_MEADOW_BLADE_CULL=0 opts out.
   mut int records=0
   if phase==3 {
      if !skip_compute && !profile.env_truthy_cached("NY_NO_MEADOW_SKY_HOIST") {
         if !is_list(_md_near) { _md_near=rmat.mat4_identity() }
         _=gfx.meadow_sky(_band_frame(m,passes[1],_md_near))
      }
   } elif phase!=2 && !skip_compute {
      def bool want_cull=!profile.env_present_cached("NY_MEADOW_BLADE_CULL") || profile.env_truthy_cached("NY_MEADOW_BLADE_CULL")
      if want_cull {
         if !is_list(_md_near) { _md_near=rmat.mat4_identity() }
         if !is_list(_md_mid) { _md_mid=rmat.mat4_identity() }
         records=gfx.meadow_blades(_band_frame(m,passes[1],_md_near),_band_frame(m,passes[2],_md_mid))
      } elif !profile.env_truthy_cached("NY_NO_MEADOW_SKY_HOIST") {
         if !is_list(_md_near) { _md_near=rmat.mat4_identity() }
         _=gfx.meadow_sky(_band_frame(m,passes[1],_md_near))
      }
      gpu_timing.graphics_mark(6)
   }
   ;; Reorder when compute cull is active so opaque occluders (terrain,
   ;; boulders, trees) populate depth BEFORE grass blades test Early-Z.
   mut bool trees_drawn=false
   mut bool rocks_drawn=false
   mut bool voxels_drawn=false
   if records!=0 && phase!=2 {
      for pass in passes {
         if int(pass[0])==13 {
            m[7]=13.0+flag m[8]=float(pass[2]) m[9]=_cells_field(float(pass[1]))
            gfx.set_model_matrix(m)
            if !gfx.draw_meadow(int(pass[3])) { return false }
            break
         }
      }
      gpu_timing.graphics_mark(11)
      m[7]=20.0+flag m[8]=300.0 m[9]=_cells_field(34.0)
      gfx.set_model_matrix(m)
      rocks_drawn=gfx.draw_meadow_culled(1,records)
      m[7]=19.0+flag m[8]=300.0 m[9]=_cells_field(34.0)
      gfx.set_model_matrix(m)
      trees_drawn=gfx.draw_meadow_culled(0,records)
      if gfx.meadow_voxel_trees() {
         m[7]=24.0 m[8]=300.0 m[9]=_cells_field(34.0)
         gfx.set_model_matrix(m)
         def bool v0=gfx.draw_meadow_culled(3,records)
         m[7]=21.0 m[8]=260.0 m[9]=_cells_field(34.0)
         gfx.set_model_matrix(m)
         def bool v1=gfx.draw_meadow_culled(2,records)
         m[7]=22.0 m[8]=260.0 m[9]=_cells_field(34.0)
         gfx.set_model_matrix(m)
         def bool v2=gfx.draw_meadow_voxels(0)
         m[7]=23.0 m[8]=1150.0 m[9]=_cells_field(34.0)
         gfx.set_model_matrix(m)
         def bool v3=gfx.draw_meadow_voxels(1)
         voxels_drawn=v0 && v1 && v2 && v3
      }
      gpu_timing.graphics_mark(7)
   }
   for pass in passes {
      def int kind=int(pass[0])
      if resolve && kind==5 { continue }
      if ((phase==1 || phase==3) && kind==5) || (phase==2 && kind!=5) { continue }
      if phase==3 && (kind==1 || kind==2 || kind==7 || kind==8 || kind==10 || kind==15 || kind==16) { continue }
      if records!=0 && phase!=2 && kind==13 { continue }
      if trees_drawn && (kind==4 || kind==15) { continue }
      if rocks_drawn && (kind==6 || kind==16) { continue }
      if voxels_drawn && kind==17 { continue }
      def f64 cells=float(pass[1])
      m[7]=float(pass[0])+flag m[8]=float(pass[2]) m[9]=_cells_field(cells)
      if records!=0 && (kind==1 || kind==2) {
         m[7]=float(kind+10)+flag
         gfx.set_model_matrix(m)
         if !gfx.draw_meadow_records(kind-1,records) { return false }
         continue
      }
      ;; Far trees: the mesh optimizer's templates once they are built
      ;; (compute/tree_lod.ny), the hand-made stand-ins until then.
      if kind==17 && records!=0 {
         m[7]=18.0
         gfx.set_model_matrix(m)
         if gfx.draw_meadow_trees() { continue }
         m[7]=17.0
      }
      gfx.set_model_matrix(m)
      if !gfx.draw_meadow(int(pass[3])) { return false }
   }
   if phase!=2 { gpu_timing.graphics_mark(8) }
   if phase==2 && primary { liquid_fx.coast(island.sea,ex,ey,ez) }
   if phase!=1 { ocean.finish_frame() }
   true
}
