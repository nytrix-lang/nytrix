;; Build a self-contained glTF model from a JSON surface recipe.
;; NY_MESH_INPUT=etc/assets/models/lamp.json NY_MESH_OUTPUT=build/lamp.glb ny core/comp/tools/mesh/meshgen.ny
use core
use core.common as cm
use core.os (file_exists,file_read)
use core.math.parse.data.json (json_decode)
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.primitives as prim
use core.math.parse.3d.gltf.loft as loft
use core.math.parse.3d.gltf.surface as surface

fn shape(dict spec) dict {
   def str kind=spec["kind"]
   def int sides=int(spec.get("sides",24))
   if sides<3 || sides>512 { return {} }
   if kind=="loft" { return loft.shell(spec["sections"],spec.get("contour",[]),sides) }
   if kind=="bezier" { return loft.bezier(spec["net"],int(spec.get("columns",12)),int(spec.get("rows",12))) }
   if kind=="grid" { return surface.grid(spec["rows"],spec.get("closed",false)) }
   if kind=="sweep" { return surface.sweep(spec["path"],sides) }
   if kind=="revolve" { return prim.revolve(spec["profile"],sides,spec.get("smooth",false)) }
   if kind=="extrude" { return prim.extrude(spec["polygon"],float(spec["height"]),float(spec.get("bevel",0))) }
   prim.geometry(kind)
}

def str input=cm.env_trim("NY_MESH_INPUT"),output=cm.env_trim("NY_MESH_OUTPUT")
assert(input.len>0 && output.len>0 && !file_exists(output),"choose a JSON input and unused GLB output")
def recipe=json_decode(unwrap(file_read(input)))
def ctx=gb.document()
def doc=ctx["doc"]
def list materials=recipe.get("materials",[])

if materials.len>0 { doc["materials"]=materials }
mut list pieces=[]
for part in recipe["parts"] {
   def str kind=part["kind"]
   def int finish=int(part.get("material",-1))
   assert(finish>= -1 && finish<materials.len,"material index outside recipe")
   def geometry=shape(part)
   assert(geometry.len>0,"invalid shape "+kind)
   if part.contains("frames") {
      assert(part["frames"].len>0,"expected at least one instance")
      for frame in part["frames"] {
         def transformed=surface.stamp(geometry,frame)
         assert(transformed.len>0,"invalid frame for "+kind)
         pieces=pieces.append([finish,transformed])
      }
   } else { pieces=pieces.append([finish,geometry]) }
}

mut list parts=[]
mut int faces=0
for batch in surface.batches(pieces) {
   def primitive=gb.primitive(ctx,batch[1])
   assert(primitive.len>0,"invalid surface")
   if int(batch[0])>=0 { primitive["material"]=batch[0] }
   parts=parts.append(primitive)
   faces+=batch[1]["indices"].len/3
}

assert(parts.len>0,"empty or invalid recipe")
doc["meshes"]=[{"name":recipe.get("name","Model"),"primitives":parts}]
doc["nodes"]=[{"mesh":0}]
doc["scenes"]=[{"nodes":[0]}]
assert(gb.write_glb(ctx,output),"could not write GLB")
print(output,faces,"triangles",pieces.len,"instances",parts.len,"batches")
