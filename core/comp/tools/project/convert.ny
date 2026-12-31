;; Converts a trusted project model to a new GLB.
;;
;;   ny core/comp/tools/project/convert.ny MODEL --name NAME
;;
;; Writes build/imports/NAME.glb below the current folder and never replaces
;; a file. FBX, DAE, OBJ, STL and PLY convert natively in Ny. USD uses Blender.
module core.comp.tools.project.convert(convert)
use core
use core.str as str
use core.os (getcwd,file_read)
use core.os.fs as fs
use core.math.parse.data.json (json_try_decode)
use core.comp.tools.project.files as files
use core.math.parse.3d.model as model_loader

def str BLENDER="import bpy, sys\nsource, dest = sys.argv[-2:]\nbpy.ops.wm.read_factory_settings(use_empty=True)\n"
+"if source.lower().endswith('.fbx'):\n    result = bpy.ops.import_scene.fbx(filepath=source, use_image_search=False)\n"
+"else:\n    result = bpy.ops.wm.usd_import(filepath=source)\n"
+"if 'FINISHED' not in result or not any(o.type == 'MESH' for o in bpy.context.scene.objects):\n    raise RuntimeError('No meshes imported')\n"
+"if 'FINISHED' not in bpy.ops.export_scene.gltf(filepath=dest, export_format='GLB'):\n    raise RuntimeError('GLB export failed')\n"

fn _validate(str path) {
   def str data=files.text(path)
   if data.len<28 || data.len>536870912 { files.fail("invalid GLB size") }
   def int n=load32(data,12)
   if load32(data,0)!=0x46546c67 || load32(data,4)!=2 || load32(data,8)!=data.len || load32(data,16)!=0x4e4f534a ||
   n<0 || n>data.len-20 || n>33554432 { files.fail("invalid GLB header") }
   def dict r=json_try_decode(str._substr(data,20,20+n))
   def doc=bool(r["ok"]) ? r["value"] : nil
   if !is_dict(doc) || !is_list(doc.get("meshes",nil)) || doc["meshes"].len==0 { files.fail("conversion produced no meshes") }
   for kind in ["buffers","images"] {
      for entry in doc.get(kind,[]) {
         def uri=entry.get("uri",nil)
         if is_str(uri) && !str.startswith(uri,"data:") { files.fail("converted model references external data") }
      }
   }
   for mesh in doc["meshes"] {
      for p in mesh.get("primitives",[]) { if !is_nil(p.get("attributes",{}).get("POSITION",nil)) { return } }
   }
   files.fail("no vertex positions")
}

fn _kind(str path) str {
   def str low=str.lower(path)
   for k in [".fbx",".dae",".obj",".stl",".ply",".usd",".usda",".usdc",".usdz"] { if str.endswith(low,k) { return k } }
   ""
}

fn _native_kind(str kind) bool {
   kind==".fbx" || kind==".dae" || kind==".obj" || kind==".stl" || kind==".ply"
}

fn convert(str root,str raw,str name) str {
   def str source=files.project_path(root,raw),kind=_kind(source)
   if !fs.is_file(source) || files.odd(source)!="" { files.fail("expected a regular file: "+raw) }
   if kind=="" { files.fail("expected FBX, DAE, OBJ, STL, PLY or USD. Open GLB and glTF directly.") }
   if files.size(source)>268435456 { files.fail("expected a file up to 256 MiB") }
   if !files.plain_name(name) { files.fail("invalid output name") }
   def str target=files.project_path(root,"build/imports/"+name+".glb")
   if files.taken(target) { files.fail(target+" already exists") }
   files.make_dirs(root+"/build/imports")
   def str made=files.scratch(root+"/build/imports")+"/converted.glb"
   if _native_kind(kind) {
      def native=model_loader.convert_native_to_glb(source,made,name)
      if !bool(native.get("ok",false)) {
         files.fail("conversion failed: "+to_str(native.get("error","native parser error")))
      }
   } else {
      def list line=["blender","--background","-noaudio","--factory-startup","--disable-autoexec","--python-exit-code","1","--python-expr",BLENDER,"--",source,made]
      def dict r=files.run(line,180)
      if !bool(r["ok"]) || !fs.is_file(made) || files.is_link(made) {
         def str said=to_str(r["stdout"])
         files.fail("conversion failed: "+str._substr(said,said.len>1024 ? said.len-1024 : 0,said.len))
      }
   }
   _validate(made)
   if !files.publish(made,target) { files.fail(target+" already exists") }
   files.tidy()
   target
}

fn _main() {
   def list words=files.arguments(),names=files.option(words,"--name")
   mut str source=""
   mut bool rest=false
   mut int at=0
   while at<words.len {
      def str w=to_str(words[at])
      if !rest && w=="--" { rest=true }
      elif !rest && w=="--name" { at+=1 }
      elif !rest && str.startswith(w,"--name=") {}
      elif source=="" && (rest || !str.startswith(w,"-")) { source=w }
      else { files.fail("unexpected argument "+w) }
      at+=1
   }
   if source=="" || names.len!=1 { files.fail("usage: import.ny MODEL --name NAME") }
   print(convert(getcwd(),source,to_str(names[0])))
}

#main { _main() }
