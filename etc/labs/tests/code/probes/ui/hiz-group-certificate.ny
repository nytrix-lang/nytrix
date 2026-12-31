;; CPU-only group certificate regression using the real loaded glTF record
;; shape. Run with NYTRIX_VK_HIZ=1 NY_GLTF_AUTO_FIT=0 NY_TEX_MIPS=0.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.visibility.hiz as hiz

assert(!gfx.renderer_gpu_ready(),"CPU-only")
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-hiz-group.gltf")
def list parts=sc.get("parts",[])
assert(parts.len==2,"actual fixture parts")
def ptr gpu=zalloc(48), material=zalloc(160)
assert(gpu && material,"test slabs")

;; Valid-shaped CPU memory only. No fake Vulkan calls are made.
store64_h(gpu,16,0) store64_h(gpu,32,16) store32(gpu,3,36)
def list ident=gfx.mat4_identity()
mut list originals=[]
for i in range(parts.len) {
   def dict part=parts[i]
   originals=originals.append([part.get("mesh",0),part.get("model",0)])
   def dict mesh={"hiz_mesh_serial":i+1,"sbuf_handle":16,"gpu_draw_slab":gpu,"material_slab":material,"mesh_task_data":1}
   part["mesh"]=mesh
   part["model"]=ident
}

@effects(all)
fn nested(dict group,list model,int identity,int revision) {
   assert(int(to_int(group))==identity,"same loaded group through nested calls")
   def list signature=gfx.hiz_group_signature(group,model)
   assert(signature.len==178,"two-part resident certificate")
   assert(hiz.certify_group(signature)==revision,"unchanged certificate")
}

@effects(all)
fn draw_surrogate(dict group,list model,int identity,int revision) {
   ;; Additional nested call reproduces the resize probe's call shape.
   nested(group,model,identity,revision)
}

@effects(all)
fn compare_surrogate(dict group,list model,int identity,int revision) {
   draw_surrogate(group,model,identity,revision)
}

def list baseline=gfx.hiz_group_signature(sc,ident)
assert(baseline.len==178,"initial certificate")
def int revision=hiz.certify_group(baseline)
for i in range(4) { compare_surrogate(sc,ident,int(to_int(sc)),revision) }

;; Geometry-affecting edits still invalidate the original certificate.
def dict first=parts[0]
first["visible"]=false
def list changed=gfx.hiz_group_signature(sc,ident)
assert(changed.len==178 && hiz.certify_group(changed)!=revision,"visibility invalidates certificate")
first["visible"]=true
first["alpha_u32"]=2
assert(gfx.hiz_group_signature(sc,ident).len==0,"blend cannot certify opaque depth")

;; Restore original mesh/model fields before releasing CPU-only test slabs.
for i in range(parts.len) {
   def dict part=parts[i]
   def list original=originals.get(i,[])
   part["mesh"]=original.get(0,0)
   part["model"]=original.get(1,0)
}

free(gpu,material)
print("HIZ-GROUP-CERTIFICATE-OK")
