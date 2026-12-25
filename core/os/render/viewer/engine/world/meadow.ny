;; The island around the Museum. The GPU grows ground, blades, flowers,
;; trees and the sea from vertex numbers; this module only sends the eye, the wind
;; clock and the weather. See etc/assets/shaders/meadow.glsl.
module core.os.render.viewer.engine.world.meadow(prepare,release,ready,draw,passes,sky_frame,swell_height)
use core
use core.math (sin)
use core.os.time (ticks)
use core.os.render as gfx
use core.os.render.viewer.environment.weather as weather
use core.os.render.viewer.environment.daylight as daylight
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.geometry.matrix as rmat

;; mode, cell columns (rings for the ground and the sea), reach in metres, vertices
mut list passes=[
   ;; The one terrain, island and its neighbours: 6 rings of 96x96 cells x 6,
   ;; 1 m cells around the eye doubling per ring to 1.5 km.
   [13.0,96.0,1600.0,331776.0],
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
   ;; 48x48 kelp cells x 36, 16 schools x 20 fish x 12.
   [7.0,0.0,0.0,86784.0],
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
mut f64 _md_clock=0.0
mut int _md_tick=0
mut bool _md_sky_prepared=false

fn _advance_clock() {
   def int now=ticks()
   if _md_tick>0 && now>_md_tick && now-_md_tick<1000000000 {
      _md_clock+=float(now-_md_tick)*0.000000001*(0.4+0.6*weather.speed())
   }
   _md_tick=now
}

fn swell_height(f64 x,f64 z,f64 time,f64 wind,f64 storm) f64 {
   "The same bounded, curved swells as meadow.glsl::swellField."
   def f64 u=x*0.043+z*0.029+time*0.073+1.3
   def f64 v=x*-0.031+z*0.052-time*0.059+4.1
   def f64 su=sin(u),sv=sin(v)
   def f64 qx=x+3.2*su+1.7*sv,qz=z+2.4*sv-1.6*su
   mut f64 energy=0.42*wind+0.45*storm
   if energy<0.0 { energy=0.0 }
   if energy>1.0 { energy=1.0 }
   energy=0.46+0.89*energy
   energy*(0.020*sin(qx*0.23+qz*0.17-time*0.83+0.4)+
      0.017*sin(qx*-0.18+qz*0.31-time*1.11+2.1)+
      0.013*sin(qx*0.39+qz*-0.12-time*1.31+4.7)+
      0.010*sin(qx*-0.12+qz*-0.49-time*1.57+1.2))
}

fn sky_frame(f64 ex,f64 ey,f64 ez) list {
   "Sky model payload: eye depth under the same swell, with a negative w marker."
   _advance_clock()
   _md_sky_prepared=true
   if !is_list(_md_sky) { _md_sky=rmat.mat4_identity() }
   def list frame=_md_sky
   def f64 wind=0.35+0.65*weather.speed()
   ;; Match swellField in meadow.glsl. The following opaque and water draws
   ;; consume this exact wave time, including on slow or windy frames.
   def f64 swell=swell_height(ex,ez,_md_clock,wind,weather.coverage())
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

fn _band_frame(list m,list pass) list {
   mut list f=[]
   for v in m { f.append(v) }
   f[7]=float(pass[0]) f[8]=float(pass[2]) f[9]=_cells_field(float(pass[1]))
   f
}

fn draw(list projection,f64 ex,f64 ey,f64 ez,f64 fx,f64 fy,f64 fz,f64 scale=1.0,f64 tx=0.0,f64 ty=0.0,f64 tz=0.0,int phase=0) bool {
   "Draw the landscape in scene metres: phase 0 all, 1 opaque, 2 water over the completed scene."
   daylight.mark()
   ;; With no preceding sky draw, the opaque pass owns the clock advance.
   ;; The sky, opaque geometry and transparent surface otherwise share it.
   if phase!=2 {
      if !_md_sky_prepared { _advance_clock() }
      _md_sky_prepared=false
   }
   if !is_list(_md_frame) { _md_frame=rmat.mat4_identity() }
   def list m=_md_frame
   def f64 storm=weather.coverage()
   m[2]=ex m[3]=ey m[4]=ez m[5]=_md_clock
   m[6]=0.35+0.65*weather.speed()
   m[10]=fx m[11]=fy m[12]=fz m[13]=storm
   m[14]=tx m[15]=ty m[16]=tz m[17]=scale
   gfx.set_view_proj(projection,true)
   ;; A disk entirely inside a deck cannot contain any grass.
   ;; Over the bunker the meadow grows; inside it, none shows.
   def f64 deck=ey> -2.0 ? -island.plots(ex,ez) : -island.outside(ex,ez)
   ;; Below the hall ceiling (y -1.7) nothing of the island can be seen
   ;; except up the ladder shaft, so draw none of it unless the eye is
   ;; within 3 m of the hatch (-3, -10.1). This drops about 4.4M vertices
   ;; a frame in the halls.
   if ey< -3.0 && island.bunker(ex,ez)<0.5 && (ex+3.0)*(ex+3.0)+(ez+10.1)*(ez+10.1)>9.0 { return true }
   ;; The near and mid grass bands are culled once per blade on the GPU
   ;; (compute/blades.ny); each then draws only its survivors. Without it,
   ;; every blade vertex repeats the blade's placement and rejection tests.
   mut int records=0
   if phase!=2 {
      mut ?list near=0
      mut ?list mid=0
      for pass in passes {
         if int(pass[0])==1 { near=pass }
         if int(pass[0])==2 { mid=pass }
      }
      if near && mid && deck<float(mid[2]) {
         records=gfx.meadow_blades(_band_frame(m,near),_band_frame(m,mid))
      }
   }
   for pass in passes {
      def int kind=int(pass[0])
      if (phase==1 && kind==5) || (phase==2 && kind!=5) { continue }
      if kind>=1 && kind<=3 && deck>=float(pass[2]) { continue }
      def f64 cells=float(pass[1])
      m[7]=float(pass[0]) m[8]=float(pass[2]) m[9]=_cells_field(cells)
      if records!=0 && (kind==1 || kind==2) {
         m[7]=float(kind+10)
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
   true
}
