;; Deterministic CPU-only scene startup probe. Exercises the real scene loader
;; on 539 meshes, 1258 nodes and 2080 accessors, including 1011 visible parts.
;; All meshes reuse a small, valid fixture primitive: measurements isolate
;; scene assembly and CPU fallback costs, not the original geometry sizes.
;; Run: NYTRIX_STD_CACHE=0 NY_SCENE_PROFILE_TRACE=1 build/release/ny-full --run=jit --no-progress <file>
use core
use core.math.parse.3d.gltf as gltf
use core.os.render as render
use core.os.render.viewer.graphics.scene as scene

assert(render.set_backend_type(render.BACKEND_MOCK), "CPU-only backend")
def str path="etc/labs/tests/code/probes/ui/fixtures/standard-static-batch.gltf"
def dict data=gltf.load_gltf_file(path)
assert(is_dict(data) && !data.contains("error"), "fixture glTF parse")
def dict document=data.get("gltf",{})
def list source_meshes=document.get("meshes",[])
def list source_accessors=document.get("accessors",[])
def list source_views=document.get("bufferViews",[])
assert(source_meshes.len>0 && source_accessors.len>1 && source_views.len>1,"fixture source arrays")
mut list meshes=list(539)
mut int i=0
while i<539 { meshes[i]=source_meshes[0] i+=1 }
document["meshes"]=meshes
mut list accessors=list(2080)
i=0
while i<2080 { accessors[i]=source_accessors[i%source_accessors.len] i+=1 }
document["accessors"]=accessors
mut list views=list(2107)
i=0
while i<2107 { views[i]=source_views[i%source_views.len] i+=1 }
document["bufferViews"]=views
mut list nodes=list(1258)
mut list roots=list(1258)
i=0
while i<1258 {
   def int column=i%37
   def int row=i/37
   if i<1011 {
      nodes[i]={"name":"Fixture part "+to_str(i),"mesh":i%539,"translation":[float(column)*0.45,float(row)*0.12,0.0]}
   } else { nodes[i]={"name":"Fixture anchor "+to_str(i)} }
   roots[i]=i
   i+=1
}

document["nodes"]=nodes
document["scenes"]=[{"nodes":roots}]
document["scene"]=0
def int begin=ticks()
def scene_data=scene.load_scene_mesh(path,"Startup fixture",0,0,0,0,0,-1,data)
def int elapsed=ticks()-begin
assert(is_dict(scene_data),"scene loader result")
def parts=scene_data.get("parts",[])
assert(is_list(parts) && parts.len==1011,"one drawable for every mesh node")
assert(int(scene_data.get("parts_count",-1))==1011,"scene part count")
assert(int(scene_data.get("gpu_parts_count",-1))==0,"CPU-only no GPU parts")
def collision=scene_data.get("collision_parts",[])
assert(is_list(collision) && collision.len==1011,"collision source parts retained")
mut int meshes_with_cpu=0
mut int scene_named=0
mut int has_vertex_ptr=0
mut int has_index_ptr=0
mut int has_models=0
mut int has_materials=0
mut int node_sum=0
mut list node_seen=list(1011)
for j in range(1011) { node_seen[j]=false }
for part in parts {
   if is_dict(part) {
      def int node=int(part.get("node_idx",-1))
      assert(node>=0 && node<1011,"all node indices valid")
      assert(!bool(node_seen[node]),"every node has one drawable part")
      node_seen[node]=true
      node_sum+=node
      if is_dict(part.get("mesh",0)) { meshes_with_cpu+=1 }
      if to_str(part.get("scene_name",""))=="Startup fixture" { scene_named+=1 }
      if part.get("vptr",0) { has_vertex_ptr+=1 }
      if part.get("iptr",0) { has_index_ptr+=1 }
      def mat=part.get("model",0)
      if is_list(mat) && mat.len>=16 { has_models+=1 }
      if int(part.get("mat_idx",-1))==0 { has_materials+=1 }
   }
}

assert(meshes_with_cpu==1011,"CPU drawable meshes intact")
assert(scene_named==1011,"part scene names intact")
assert(has_vertex_ptr==1011 && has_index_ptr==1011,"vertex/index sources intact")
assert(node_sum==510555,"all source nodes retained")
assert(has_models==1011 && has_materials==1011,"model matrices and materials intact")
print("SCENE-STARTUP-CPU-OK", "elapsed_ms",float(elapsed)/1000000.0,"parts",parts.len,
   "mesh",meshes_with_cpu,"named",scene_named,"vptr",has_vertex_ptr,"iptr",has_index_ptr,
   "models",has_models,"materials",has_materials,"node_sum",node_sum)
assert(scene.destroy_scene(scene_data),"scene cleanup")
