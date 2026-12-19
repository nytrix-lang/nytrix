;; Per-object hierarchical diffuse irradiance cache. A dense baked atlas is
;; the signal source, not the storage model: a bounded octree holds spatial
;; means. All node budgets are planned BEFORE activating any descendants:
;;   1. bottom-up RGB/coverage deltas and subtree demand sums;
;;   2. root-budget prefix-clamp into disjoint child quotas;
;;   3. top-down propagation into a compact, bounded live octree.
;; The ordinary Vulkan material shader consumes the reconstructed atlas;
;; no render pipeline or dynamic voxel-physics hooks are required.
module core.os.render.viewer.lighting.irradiance(build,release,gather,atlas,reconstruct_atlas,projected_pixels,lod_depth,fallback_depth,projected_pixels_live,budget_for_pixels)
use core
use core.math (sqrt,tan)

def int POT_STRIDE=40
def int LIVE_STRIDE=64
def int MAX_DEPTH=5
def int MAX_BUDGET=513

fn _potential_count(int depth) int {
   mut int n=1
   mut int level=1
   mut int cells=1
   while level<=depth { cells*=8 n+=cells level+=1 }
   n
}

fn lod_depth(int res,int pixels) int {
   "Screen-space object coverage chooses maximum spatial frequency."
   if res<2 || pixels<1 { return 0 }
   mut int depth=0
   mut int width=1
   while depth<MAX_DEPTH && width*2<=res && width*24<=pixels {
      width*=2
      depth+=1
   }
   depth
}

fn projected_pixels(dict scene,int viewport_height) int {
   "Conservative pixel diameter of a single object's fitted world bounds."
   if viewport_height<1 { return 128 }
   def lo=scene.get("fit_world_min",scene.get("min",[-1.0,-1.0,-1.0]))
   def hi=scene.get("fit_world_max",scene.get("max",[1.0,1.0,1.0]))
   def f64 extent=max(abs(float(hi.get(0,1.0))-float(lo.get(0,0.0))),
      max(abs(float(hi.get(1,1.0))-float(lo.get(1,0.0))),
          abs(float(hi.get(2,1.0))-float(lo.get(2,0.0)))))
   def f64 dx=float(scene.get("fit_cam_x",0.0))-float(scene.get("fit_target_x",0.0))
   def f64 dy=float(scene.get("fit_cam_y",0.0))-float(scene.get("fit_target_y",0.0))
   def f64 dz=float(scene.get("fit_cam_z",0.0))-float(scene.get("fit_target_z",0.0))
   def f64 distance=max(0.1,sqrt(dx*dx+dy*dy+dz*dz))
   def f64 angle=clamp(float(scene.get("fit_cam_fov",65.0)),15.0,120.0)*3.141592653589793/360.0
   int(clamp(float(viewport_height)*extent/max(0.01,2.0*distance*tan(angle)),16.0,4096.0))
}

fn projected_pixels_live(dict scene,int viewport_height,
      f64 eye_x,f64 eye_y,f64 eye_z,f64 camera_fov) int {
   "A per-frame projected diameter in actual view coordinates, not the static fit camera.
   The same object bounds can rebudget when either the camera or viewport changes."
   if viewport_height<1 { return 16 }
   def lo=scene.get("fit_world_min",scene.get("min",[-1.0,-1.0,-1.0]))
   def hi=scene.get("fit_world_max",scene.get("max",[1.0,1.0,1.0]))
   if !is_list(lo) || !is_list(hi) || lo.len<3 || hi.len<3 { return 16 }
   def f64 extent=max(abs(float(hi.get(0,1.0))-float(lo.get(0,0.0))),
      max(abs(float(hi.get(1,1.0))-float(lo.get(1,0.0))),
          abs(float(hi.get(2,1.0))-float(lo.get(2,0.0)))))
   def f64 mid_x=(float(hi.get(0,1.0))+float(lo.get(0,0.0)))*0.5
   def f64 mid_y=(float(hi.get(1,1.0))+float(lo.get(1,0.0)))*0.5
   def f64 mid_z=(float(hi.get(2,1.0))+float(lo.get(2,0.0)))*0.5
   def f64 dx=eye_x-mid_x,dy=eye_y-mid_y,dz=eye_z-mid_z
   def f64 distance=max(0.1,sqrt(dx*dx+dy*dy+dz*dz))
   def f64 half_angle=clamp(camera_fov,15.0,120.0)*3.141592653589793/360.0
   int(clamp(float(viewport_height)*extent/max(0.01,2.0*distance*tan(half_angle)),8.0,4096.0))
}

fn budget_for_pixels(int pixels,int max_budget=257) int {
   "Quantized screen-driven node cap: one root plus up to 32 octant groups.
   Quantization avoids rebuilding on every subpixel camera movement."
   if max_budget<1 { return 1 }
   def int groups=min(32,max(0,int(pixels/24)))
   min(1+8*groups,1+8*int((max_budget-1)/8))
}

fn _source_ok(ptr src) bool {
   if !src { return false }
   def int w=int(load32(src,0)), h=int(load32(src,4))
   def int r=int(load32(src,8)), t=int(load32(src,12))
   r>=2 && r<=64 && t>=1 && t<=8 && t*t>=r &&
      w==r*t && h==r*int((r+t-1)/t) && w<=512 && h<=512 &&
      load64_f64(src,16)>0.0
}

fn _pot(ptr p,int node) ptr { ptr_add(p,node*POT_STRIDE) }
fn _live(ptr p,int node) ptr { ptr_add(p,node*LIVE_STRIDE) }
fn _child(int node,int octant) int { node*8+1+octant }

fn _cell_count(int res,int scale,int ix,int iy,int iz) int {
   def int nx=int((ix+1)*res/scale)-int(ix*res/scale)
   def int ny=int((iy+1)*res/scale)-int(iy*res/scale)
   def int nz=int((iz+1)*res/scale)-int(iz*res/scale)
   nx*ny*nz
}

fn _leaf_color(ptr source,ptr p,int res,int tiles,int scale,int ix,int iy,int iz) {
   def int x0=int(ix*res/scale), x1=int((ix+1)*res/scale)
   def int y0=int(iy*res/scale), y1=int((iy+1)*res/scale)
   def int z0=int(iz*res/scale), z1=int((iz+1)*res/scale)
   def int w=tiles*res
   def ptr pixels=ptr_add(source,48)
   mut f64 r,g,b,coverage=0.0,0.0,0.0,0.0
   for z in range(z0,z1) {
      for y in range(y0,y1) {
         for x in range(x0,x1) {
            def int col=int(load32(pixels,4*(x+(z%tiles)*res + w*(y+int(z/tiles)*res))))
            if (col&0xff000000)!=0 {
               def f64 rr=float(col&255), gg=float((col>>8)&255), bb=float((col>>16)&255)
               r+=rr*rr/65025.0 g+=gg*gg/65025.0 b+=bb*bb/65025.0
               coverage+=1.0
            }
         }
      }
   }
   def int count=max(1,(x1-x0)*(y1-y0)*(z1-z0))
   store32_f32(p,r/float(count),8)
   store32_f32(p,g/float(count),12)
   store32_f32(p,b/float(count),16)
   store32_f32(p,coverage/float(count),20)
   store32(p,count,32)
}

fn _metrics(ptr potential,ptr source,int node,int depth,int ix,int iy,int iz,int maxdepth,int res,int tiles) f64 {
   "Pass 1: aggregate child radiances, then accumulate error bottom-up."
   def ptr p=_pot(potential,node)
   if depth==maxdepth {
      _leaf_color(source,p,res,tiles,1<<depth,ix,iy,iz)
      store32_f32(p,0.0,24) store32_f32(p,0.0,28)
      return 0.0
   }
   mut f64 sumr,sumg,sumb,sumcov,sumdemand=0.0,0.0,0.0,0.0,0.0
   mut int n=0
   for oct in range(8) {
      def int child=_child(node,oct)
      sumdemand+=_metrics(potential,source,child,depth+1,2*ix+(oct&1),
         2*iy+((oct>>1)&1),2*iz+((oct>>2)&1),maxdepth,res,tiles)
      def ptr c=_pot(potential,child)
      def int count=int(load32(c,32))
      n+=count
      sumr+=float(load32_f32(c,8))*float(count)
      sumg+=float(load32_f32(c,12))*float(count)
      sumb+=float(load32_f32(c,16))*float(count)
      sumcov+=float(load32_f32(c,20))*float(count)
   }
   def f64 inv=1.0/float(max(1,n))
   def f64 r=sumr*inv, g=sumg*inv, b=sumb*inv, cov=sumcov*inv
   store32_f32(p,r,8) store32_f32(p,g,12) store32_f32(p,b,16)
   store32_f32(p,cov,20) store32(p,n,32)
   mut f64 delta=0.0
   for oct in range(8) {
      def ptr c=_pot(potential,_child(node,oct))
      def f64 weight=float(int(load32(c,32)))*inv
      delta+=weight*(abs(float(load32_f32(c,8))-r)+
         abs(float(load32_f32(c,12))-g)+abs(float(load32_f32(c,16))-b)+
         0.24*abs(float(load32_f32(c,20))-cov))
   }
   ;; Error is summed over descendants, with 0.7 attenuation so a few
   ;; tiny high-frequency cells cannot monopolize an object's whole budget.
   def f64 demand=delta+0.7*sumdemand
   store32_f32(p,delta,24) store32_f32(p,demand,28)
   demand
}

fn _plan(ptr potential,int node,int depth,int maxdepth,int grant) {
   "Pass 2: weighted sibling prefix sums, clamped to exact subtree capacity."
   def ptr p=_pot(potential,node)
   store32(p,grant,0)
   if grant<9 || depth>=maxdepth { return }
   def int split_slots=int((grant-9)/8)
   mut f64 total=0.0
   for oct in range(8) {
      total+=max(0.000001,float(load32_f32(_pot(potential,_child(node,oct)),28)))
   }
   mut list quotas=[0,0,0,0,0,0,0,0]
   mut f64 prefix=0.0
   mut int granted=0
   def int cap=int((_potential_count(maxdepth-depth-1)-1)/8)
   for oct in range(8) {
      prefix+=max(0.000001,float(load32_f32(_pot(potential,_child(node,oct)),28)))
      def int next=int(float(split_slots)*prefix/total)
      def int allot=min(cap,max(0,next-granted))
      quotas[oct]=allot
      granted+=allot
   }
   ;; Clamped children may leave unused slots. Redistribute deterministically
   ;; to unsaturated siblings without ever crossing the root grant.
   mut int spare=split_slots-granted
   while spare>0 {
      mut bool progress=false
      for oct in range(8) {
         if spare>0 && int(quotas[oct])<cap {
            quotas[oct]=int(quotas[oct])+1
            spare-=1
            progress=true
         }
      }
      if !progress { break }
   }
   for oct in range(8) {
      _plan(potential,_child(node,oct),depth+1,maxdepth,1+8*int(quotas[oct]))
   }
}

fn _write_live(ptr live,int live_index,ptr potential,int potential_index,int depth,int ix,int iy,int iz) {
   def ptr dst=_live(live,live_index)
   def ptr src=_pot(potential,potential_index)
   store32(dst,depth,0) store32(dst,ix,4) store32(dst,iy,8) store32(dst,iz,12)
   store32(dst,0xffffffff,16) store32(dst,potential_index,20)
   store32_f32(dst,load32_f32(src,8),24)
   store32_f32(dst,load32_f32(src,12),28)
   store32_f32(dst,load32_f32(src,16),32)
   store32_f32(dst,load32_f32(src,20),36)
}

fn _emit(dict cache,int pot_index,int live_index,int depth,int ix,int iy,int iz) {
   "Pass 3: instantiate ONLY granted nodes, with contiguous octant siblings."
   def ptr pot=cache.get("potential",0)
   def ptr live=cache.get("nodes",0)
   _write_live(live,live_index,pot,pot_index,depth,ix,iy,iz)
   if int(load32(_pot(pot,pot_index),0))<9 { return }
   def int first=int(cache.get("used",0))
   if first+8>int(cache.get("budget",0)) { return }
   cache["used"]=first+8
   store32(_live(live,live_index),first,16)
   for oct in range(8) {
      _write_live(live,first+oct,pot,_child(pot_index,oct),depth+1,
         2*ix+(oct&1),2*iy+((oct>>1)&1),2*iz+((oct>>2)&1))
   }
   for oct in range(8) {
      _emit(cache,_child(pot_index,oct),first+oct,depth+1,
         2*ix+(oct&1),2*iy+((oct>>1)&1),2*iz+((oct>>2)&1))
   }
}

fn build(ptr source,int budget=257,int screen_pixels=384) dict {
   "Builds an independent owned, capped tree from the RGBA irradiance atlas."
   if !_source_ok(source) || budget<1 || budget>MAX_BUDGET { return {} }
   def int res=int(load32(source,8)), tiles=int(load32(source,12))
   def int depth=lod_depth(res,screen_pixels)
   def int total=_potential_count(depth)
   def int max_nodes=min(budget,total)
   def int actual=1+8*int((max_nodes-1)/8)
   def ptr potential=zalloc(total*POT_STRIDE)
   if !potential { return {} }
   def ptr nodes=zalloc(actual*LIVE_STRIDE)
   if !nodes { free(potential) return {} }
   def f64 demand=_metrics(potential,source,0,0,0,0,0,depth,res,tiles)
   _plan(potential,0,0,depth,actual)
   mut dict cache={"potential":potential,"nodes":nodes,"budget":actual,
      "used":1,"res":res,"tiles":tiles,"depth":depth,
      "source":source,"demand":demand,"screen_pixels":screen_pixels}
   _emit(cache,0,0,0,0,0,0)
   cache["metrics_nodes"]=total
   cache["root_grant"]=actual
   cache["committed_nodes"]=int(cache.get("used",0))
   ;; Potential nodes are a planning scratch arena, not long-term storage.
   free(potential)
   cache["potential"]=0
   cache
}

fn release(dict cache) bool {
   if !is_dict(cache) { return false }
   mut bool released=false
   def ptr p=cache.get("nodes",0)
   if p { free(p) cache["nodes"]=0 released=true }
   def ptr q=cache.get("potential",0)
   if q { free(q) cache["potential"]=0 released=true }
   cache["source"]=0
   released
}

@inline
fn _node_at_raw(ptr live,int depth,int x,int y,int z) int {
   "Lookup at requested LOD, falling back to an existing ancestor."
   if !live { return -1 }
   mut int index=0
   mut int level=1
   while level<=depth {
      def ptr p=_live(live,index)
      def int child=int(load32(p,16))
      if child==0xffffffff { return index }
      def int shift=depth-level
      def int oct=((x>>shift)&1)|(((y>>shift)&1)<<1)|(((z>>shift)&1)<<2)
      index=child+oct
      level+=1
   }
   index
}

fn _node_at(dict cache,int depth,int x,int y,int z) int {
   _node_at_raw(cache.get("nodes",0),depth,x,y,z)
}

fn fallback_depth(dict cache,int depth,int x,int y,int z) int {
   "Depth of the deepest allocated ancestor for a requested octree cell."
   if depth<0 || depth>int(cache.get("depth",0)) { return -1 }
   def int idx=_node_at(cache,depth,x,y,z)
   if idx<0 { return -1 }
   int(load32(_live(cache.get("nodes",0),idx),0))
}

@inline
fn _grid_coord(f64 normalized,int cells) f64 {
   def f64 f=clamp(normalized,0.0,1.0)*float(cells)-0.5
   if f<=0.0 { return 0.0 }
   if f>=float(cells-1) { return float(cells-1) }
   f
}

@inline
fn _last_cell(int i,int cells) int { i<cells ? i : cells-1 }

;; Atlas reconstruction uses the raw tree and a caller-owned RGB scratch.
;; Public gather still returns the same list; the inner loop allocates none.
fn _gather_impl(ptr live,f64 x,f64 y,f64 z,ptr out) any {
   if !live {
      if out { store64_f64(out,0.0,0) store64_f64(out,0.0,8) store64_f64(out,0.0,16) return 0 }
      return [0.0,0.0,0.0]
   }
   x=clamp(x,0.0,1.0) y=clamp(y,0.0,1.0) z=clamp(z,0.0,1.0)
   mut int index=0
   while true {
      def ptr p=_live(live,index)
      def int child=int(load32(p,16))
      if child==0xffffffff { break }
      def int depth=int(load32(p,0))
      def int scale=1<<(depth+1)
      def int ix=_last_cell(int(x*float(scale)),scale)&1
      def int iy=_last_cell(int(y*float(scale)),scale)&1
      def int iz=_last_cell(int(z*float(scale)),scale)&1
      index=child+ix+(iy<<1)+(iz<<2)
   }
   def int depth=int(load32(_live(live,index),0))
   def int cells=1<<depth
   def f64 xs=_grid_coord(x,cells),ys=_grid_coord(y,cells),zs=_grid_coord(z,cells)
   def int ix=int(xs),iy=int(ys),iz=int(zs)
   def f64 fx=xs-float(ix),fy=ys-float(iy),fz=zs-float(iz)
   mut f64 r,g,b=0.0,0.0,0.0
   mut int oct=0
   while oct<8 {
      def int dx=oct&1, dy=(oct>>1)&1, dz=(oct>>2)&1
      def f64 weight=(dx==0 ? 1.0-fx : fx)*(dy==0 ? 1.0-fy : fy)*(dz==0 ? 1.0-fz : fz)
      if weight>0.0 {
         def int other=_node_at_raw(live,depth,_last_cell(ix+dx,cells),
            _last_cell(iy+dy,cells),_last_cell(iz+dz,cells))
         if other>=0 {
            def ptr p=_live(live,other)
            r+=weight*float(load32_f32(p,24))
            g+=weight*float(load32_f32(p,28))
            b+=weight*float(load32_f32(p,32))
         }
      }
      oct+=1
   }
   if out {
      store64_f64(out,r,0) store64_f64(out,g,8) store64_f64(out,b,16)
      return 0
   }
   [r,g,b]
}

fn gather(dict cache,f64 x,f64 y,f64 z) list {
   "Trilinear irradiance around the enclosing leaf; missing siblings use ancestors."
   _gather_impl(cache.get("nodes",0),x,y,z,0)
}

fn atlas(dict cache) ptr {
   "Reconstruct a shader-compatible sparse RGBA8 atlas from cached trilinear gathers."
   def ptr source=cache.get("source",0),live=cache.get("nodes",0)
   if !_source_ok(source) || !live { return 0 }
   def int w=int(load32(source,0)), h=int(load32(source,4))
   def int res=int(load32(source,8)), tiles=int(load32(source,12))
   def ptr output=zalloc(48+4*w*h)
   if !output { return 0 }
   def ptr rgb=malloc(24)
   if !rgb { free(output) return 0 }
   __copy_mem(output,source,48)
   def ptr src=ptr_add(source,48), dst=ptr_add(output,48)
   mut int z=0
   while z<res {
      def f64 nz=(float(z)+0.5)/float(res)
      def int tile_x=(z%tiles)*res,tile_y=int(z/tiles)*res
      mut int y=0
      while y<res {
         def f64 ny=(float(y)+0.5)/float(res)
         mut int off=4*(tile_x+w*(y+tile_y))
         mut int x=0
         while x<res {
            def int alpha=load32(src,off)&0xff000000
            if alpha!=0 {
               _gather_impl(live,(float(x)+0.5)/float(res),ny,nz,rgb)
               def int r=int(255.0*sqrt(clamp(float(load64_f64(rgb,0)),0.0,1.0))+0.5)
               def int g=int(255.0*sqrt(clamp(float(load64_f64(rgb,8)),0.0,1.0))+0.5)
               def int b=int(255.0*sqrt(clamp(float(load64_f64(rgb,16)),0.0,1.0))+0.5)
               store32(dst,alpha|r|(g<<8)|(b<<16),off)
            }
            x+=1 off+=4
         }
         y+=1
      }
      z+=1
   }
   free(rgb)
   output
}

fn reconstruct_atlas(ptr source,int budget=257,int screen_pixels=384) ptr {
   "Convenience hook for existing static Engine/Vulkan baked GI materials."
   def built=build(source,budget,screen_pixels)
   if !built.get("nodes",0) { return 0 }
   def out=atlas(built)
   release(built)
   out
}
