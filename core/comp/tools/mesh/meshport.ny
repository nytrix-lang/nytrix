;; Offline GLB to Ny surface compiler. No external tools or runtime files.
;; NY_MESH_INPUT=...glb NY_MESH_OUTPUT=...ny NY_MESH_MODULE=project.prop
;; Optional NY_MESH_MIRROR=x for identity-bind symmetric rigs or static meshes.
use core
use core.common as cm
use core.os (file_exists,file_write)
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.meshport as port

def str input=cm.env_trim("NY_MESH_INPUT"),output=cm.env_trim("NY_MESH_OUTPUT"),name=cm.env_trim("NY_MESH_MODULE")
def str mirror=cm.env_trim("NY_MESH_MIRROR")
assert(name.len>0 && input.len>0 && output.len>0 && !file_exists(output),"specify an input, module name and unused output path")
assert(["","x","y","z"].contains(mirror),"invalid mirror axis")
def model=compose.open_model(input)
assert(model.get("ok",false),to_str(model.get("error","invalid model")))
def str code=port.source(model,name,mirror=="" ? -1 : (mirror=="x" ? 0 : (mirror=="y" ? 1 : 2)))
match file_write(output,code) {
   ok(n) -> { assert(int(n)==code.len,"short write exporting Ny module") }
   err(e) -> { panic("meshport: "+to_str(e)) }
}

print(name,code.len,"bytes")
