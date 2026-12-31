;; Authored UV2 irradiance maps are independent of base-color and emissive
;; maps. glTF has no core lightmap property, so the static Engine accepts an
;; explicit document-level extras.nytrixLightmap TextureInfo:
;; {"index":N,"texCoord":1,"encoding":"srgb"} (or "linear").
;; One atlas covers the complete authored asset. No UV0 substitution or
;; filename heuristics: missing UV2 is an import error, not a projected bake.
module core.os.render.viewer.graphics.world.lightmap(load)
use core
use core.math.parse.3d.gltf.material as material
use core.math.parse.img as image

fn _fail(str reason) dict { {"present":true,"error":reason} }

fn load(dict data) dict {
   def doc=data.get("gltf",{})
   def extras=doc.get("extras",{})
   if !is_dict(extras) || !extras.contains("nytrixLightmap") { return {"present":false} }
   def spec=extras.get("nytrixLightmap",0)
   if !is_dict(spec) || int(spec.get("texCoord",-1))!=1 {
      return _fail("nytrixLightmap requires texCoord 1.")
   }
   def str encoding=to_str(spec.get("encoding","srgb"))
   if encoding!="srgb" && encoding!="linear" { return _fail("Lightmap encoding must be srgb or linear.") }
   def accessors=doc.get("accessors",[])
   mut int count=0
   for mesh in doc.get("meshes",[]) {
      for prim in mesh.get("primitives",[]) {
         if int(prim.get("mode",4))<4 { continue }
         def attrs=prim.get("attributes",{})
         def int uv=int(attrs.get("TEXCOORD_1",-1)),pos=int(attrs.get("POSITION",-1))
         if uv<0 || uv>=accessors.len || pos<0 || pos>=accessors.len {
            return _fail("Every triangle primitive must supply TEXCOORD_1.")
         }
         def a=accessors[uv]
         def int component=int(a.get("componentType",0))
         if a.get("type","")!="VEC2" || int(a.get("count",0))<1 ||
         int(a.get("count",0))!=int(accessors[pos].get("count",-1)) ||
         !(component==5126 || ((component==5121 || component==5123) && bool(a.get("normalized",false)))) {
            return _fail("Lightmap TEXCOORD_1 must be a complete glTF VEC2 accessor.")
         }
         count+=1
      }
   }
   if count==0 { return _fail("No UV2 triangle primitives found.") }
   def str path=material._gltf_resolve_image_uri(data,spec)
   if path=="" { return _fail("Invalid authored lightmap texture reference.") }
   def decoded=image.load(path)
   if !is_dict(decoded) { return _fail("Could not decode the authored lightmap image.") }
   def int w=int(decoded.get("width",0)),h=int(decoded.get("height",0))
   if w<=0 || h<=0 || w>8192 || h>8192 { return _fail("Unsupported lightmap dimensions.") }
   def int channels=int(decoded.get("channels",0))
   def data_bytes=decoded.get("data",0)
   if channels<1 || channels>4 || !is_str(data_bytes) || data_bytes.len!=w*h*channels {
      return _fail("Lightmap requires an 8-bit image.")
   }
   def rgba=channels==4 ? decoded : image.convert_channels(decoded,4)
   if !is_dict(rgba) { return _fail("Lightmap requires an 8-bit RGB/RGBA image.") }
   {"present":true,"error":"","width":w,"height":h,"pixels":rgba.get("data",0),
      "format":encoding=="srgb" ? 43 : 37,"primitive_count":count}
}
