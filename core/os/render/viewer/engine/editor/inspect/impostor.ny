;; Studio lifetime and mesh presentation for the directional impostor baker.
module core.os.render.viewer.engine.editor.inspect.impostor(start,advance,select,release,busy,ready)
use core
use core.math (sqrt)
use core.math.physics.bvh as tri
use core.os.render.viewer.graphics.geometry.impostor as bake
use core.os.render as gfx
use core.os.render.viewer.base.diagnostics.dump as profile

def int tile_size=48
mut ptr source=0, pixels=0
mut int tile=0, texture=-1, last_view=-1
mut f64 cx=0.0, cy=0.0, cz=0.0, radius=0.0
mut bool distant=false, reported=false
mut list meshes=[]

fn _release_bake() {
   if source { tri.destroy(source) source=0 }
   if pixels { free(pixels) pixels=0 }
}

fn release() {
   _release_bake()
   for mesh in meshes {
      if is_dict(mesh) { _=gfx.mesh_destroy(mesh) }
   }
   if texture>=0 { _=gfx.texture_destroy(texture) }
   meshes=[] texture=-1 last_view=-1 distant=false reported=false
}

fn busy() bool { source!=0 }

fn ready() bool { texture>=0 }

fn start(ptr tree) bool {
   "Takes ownership of the tree and prepares a bounded, incremental bake."
   release()
   if !tree { return false }
   source=tree
   def root=tri.BVH_ROOT
   def f64 ax=tri.read_f(tree,root), ay=tri.read_f(tree,root+1), az=tri.read_f(tree,root+2)
   def f64 dx=(tri.read_f(tree,root+3)-ax)*0.5
   def f64 dy=(tri.read_f(tree,root+4)-ay)*0.5
   def f64 dz=(tri.read_f(tree,root+5)-az)*0.5
   cx=ax+dx cy=ay+dy cz=az+dz
   radius=sqrt(dx*dx+dy*dy+dz*dz)*1.03
   if radius>0.00001 { pixels=zalloc(4*tile_size*tile_size*bake.columns*bake.rows) }
   if !pixels { _release_bake() return false }
   tile=0
   for i in range(bake.view_count) { meshes=meshes.append(0) }
   meshes=own(meshes)
   true
}

fn advance() bool {
   "Bakes a single tile and publishes the atlas only after the final tile."
   if !source { return false }
   if !bake.bake_tile(source,pixels,tile,tile_size,cx,cy,cz,radius) {
      _release_bake() return true
   }
   tile+=1
   if tile<bake.view_count { return false }
   texture=gfx.texture_create_rgba(tile_size*bake.columns,tile_size*bake.rows,pixels,37,0)
   if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] impostor atlas",texture,"views",tile) }
   _release_bake()
   true
}

fn _quad(int index) any {
   if is_dict(meshes[index]) { return meshes[index] }
   def ptr raw=zalloc(64*6)
   if !raw { return 0 }
   def axes=bake.basis(index)
   def f64 rx=axes[3], rz=axes[5], ux=axes[6], uy=axes[7], uz=axes[8]
   def u0=(float(index%bake.columns)+0.5/float(tile_size))/float(bake.columns)
   def v0=(float(int(index/bake.columns))+0.5/float(tile_size))/float(bake.rows)
   def du=(1.0-1.0/float(tile_size))/float(bake.columns)
   def dv=(1.0-1.0/float(tile_size))/float(bake.rows)
   def list<int> corners=[0,2,1,1,2,3]
   for i in range(6) {
      def su=float(corners[i]&1), sv=float(corners[i]>>1)
      def x=(2.0*su-1.0)*radius
      def y=(1.0-2.0*sv)*radius
      _=gfx.push_vertex(raw+64*i,cx+rx*x+ux*y,cy+uy*y,cz+rz*x+uz*y,
         u0+du*su,v0+dv*sv,0xffffffff,0,axes[0],axes[1],axes[2])
   }
   def mesh=gfx.mesh_create_static(raw,6,false,{"unlit":true,"no_cull":true})
   if !is_dict(mesh) { free(raw) return 0 }
   mesh["tex_id"]=texture
   mesh["alpha_u32"]=1|(128<<8)
   mesh["impostor"]=true
   meshes[index]=own(mesh)
   meshes[index]
}

fn select(list model,f64 x,f64 y,f64 z,f64 threshold) any {
   if texture<0 { return 0 }
   ;; The authored transform has orthogonal axes and may have nonuniform scale.
   def f64 ex=x-float(model[14]), ey=y-float(model[15]), ez=z-float(model[16])
   def f64 ax=model[2], ay=model[3], az=model[4]
   def f64 bx=model[6], by=model[7], bz=model[8]
   def f64 cx_axis=model[10], cy_axis=model[11], cz_axis=model[12]
   def f64 a2=ax*ax+ay*ay+az*az, b2=bx*bx+by*by+bz*bz
   def f64 c2=cx_axis*cx_axis+cy_axis*cy_axis+cz_axis*cz_axis
   if a2<1e-12 || b2<1e-12 || c2<1e-12 { return 0 }
   def f64 dx=(ax*ex+ay*ey+az*ez)/a2-cx
   def f64 dy=(bx*ex+by*ey+bz*ez)/b2-cy
   def f64 dz=(cx_axis*ex+cy_axis*ey+cz_axis*ez)/c2-cz
   def f64 distance=sqrt(dx*dx+dy*dy+dz*dz)/radius
   def was_distant=distant
   distant=distance>=threshold*(distant ? 0.90 : 1.0)
   if (was_distant!=distant || !reported) && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] impostor distance",distance,"cutover",threshold,"using proxy",distant,"eye",x,y,z,"scale",model[2],"local",dx,dy,dz)
      reported=true
   }
   if !distant { return 0 }
   last_view=bake.nearest(dx,dy,dz,last_view)
   _quad(last_view)
}
