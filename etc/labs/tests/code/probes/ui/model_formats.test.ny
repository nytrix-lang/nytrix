use core
use core.test
use core.math.parse.3d.model as loader
use core.math.parse.3d.gltf as gltf

def ROOT = "etc/labs/tests/code/probes/ui/fixtures/native/"
test "native model formats convert to glTF data" tag "headless" {
   for name in ["tri.fbx","quad.bin.fbx","quad.7500.fbx","quad.obj","tri.stl","tri.bin.stl","quad.ply","tri.bin.ply","quad.dae"] {
      assert(loader.is_supported_extension(name))
      def data = loader.load_model_file(ROOT + name)
      assert(is_dict(data))
      assert(!data.contains("error"))
      def gltf = data.get("gltf", {})
      def meshes = gltf.get("meshes", [])
      assert(is_list(meshes) && meshes.len == 1)
      def prims = meshes[0].get("primitives", [])
      assert(is_list(prims) && prims.len >= 1)
      assert(is_list(gltf.get("accessors", [])) && gltf.get("accessors", []).len >= 3)
      assert(is_list(gltf.get("buffers", [])) && gltf.get("buffers", []).len >= 1)
   }
}

test "native model binary encoders build valid GLB" {
   def mesh = loader.native_mesh_from_file(ROOT + "quad.ply")
   assert(is_dict(mesh))
   def glb = loader.mesh_to_glb_bytes(mesh, "Quad")
   assert(is_dict(glb) && bool(glb.get("ok", false)))
   def bytes = glb.get("glb", "")
   assert(bytes.len > 12)
   def parsed = gltf.parse_glb_bytes(bytes, ROOT)
   assert(is_dict(parsed) && !parsed.contains("error"))
   assert(parsed.get("gltf", {}).get("meshes", []).len == 1)
}
