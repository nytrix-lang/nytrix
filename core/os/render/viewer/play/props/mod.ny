;; Keywords: procedural prop model medkit target barrel attachment ammo grenade
;; Small models made from code when they are first needed: range furniture,
;; gun attachments, cartridges and grenades. There are no files to load.
;;
;;   def data=props.load("Medkit")      ; the same data as gltf.load_gltf_file
;;
;; Run this file to list sizes, triangle counts and build times:
;;   NY_PROPS_PREVIEW=build/props.png ny core/os/render/viewer/play/props/mod.ny
;; NY_PROPS_ONLY=Medkit,Scope limits the list; NY_PROPS_EXPORT=dir writes GLBs.
module core.os.render.viewer.play.props(names,has,create,load,LENS)
use core
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.data.json (json_encode)
use core.os.render.viewer.play.props.range as range_props
use core.os.render.viewer.play.props.attachments as attachments
use core.os.render.viewer.play.props.ammunition as ammunition
use core.os.render.viewer.play.props.grenades as grenades
use core.os.render.viewer.play.props.katana as katana
use core.os.render.viewer.play.props.milky as milky
use core.os.render.viewer.play.props.armory.mk18 as mk18
use core.os.render.viewer.play.props.armory.mk23 as mk23
use core.os.render.viewer.play.props.armory.fal as fal
use core.os.render.viewer.play.props.armory.ak12 as ak12
use core.common as cmn
use core.math (sqrt)
use core.str (split)
use core.os (file_exists,ticks)
use core.math.parse.3d.gltf.geometry as geometry
use core.os.render.viewer.base.diagnostics.sheet as sheet

;; Finish name of the see-through panes in the reflex sights.
def str LENS="Lens"

fn names() list {
   mut list all=["Katana","Milky","Mk23","Mk18","FAL","Ak12"]
   for set in [range_props.names(),attachments.names(),ammunition.names(),grenades.names()] { for name in set { all=all.append(name) } }
   all
}

fn has(str name) bool { names().contains(name) }

fn create(str name) dict {
   "Build a prop as an editable glTF document (gltf.builder), or {} when the name is unknown."
   if name=="Mk23" { return mk23.create() }
   if name=="Mk18" { return mk18.create() }
   if name=="FAL" { return fal.create() }
   if name=="Ak12" { return ak12.create() }
   if name=="Katana" { return katana.create() }
   if name=="Milky" { return milky.create() }
   if range_props.names().contains(name) { return range_props.create(name) }
   if attachments.names().contains(name) { return attachments.create(name) }
   if ammunition.names().contains(name) { return ammunition.create(name) }
   if grenades.names().contains(name) { return grenades.create(name) }
   {}
}

fn load(str name) dict {
   "A prop as loaded glTF data. Free it with gltf_free_data."
   def ctx=create(name)
   if ctx.len==0 { return {} }
   def model=gb.model(ctx)
   def bytes raw=model["bin"]
   def ptr buffer=raw
   gltf.parse_gltf_str(json_encode(model["doc"]),"",{"ptr":buffer,"len":raw.len,"kind":"borrowed","owner":raw})
}

fn _inspect() {
   "Print each prop's size and write the pictures or models asked for."
   def str only=cmn.env_trim("NY_PROPS_ONLY"),preview=cmn.env_trim("NY_PROPS_PREVIEW"),folder=cmn.env_trim("NY_PROPS_EXPORT")
   def list wanted=only=="" ? names() : split(only,",")
   for name in wanted { assert(has(name),"unknown prop "+name) }
   for name in wanted {
      def int start=ticks()
      def ctx=create(name)
      def int built=ticks()
      def accessors=ctx["doc"]["accessors"]
      mut int faces=0
      mut list lo=[1e9,1e9,1e9],hi=[-1e9,-1e9,-1e9]
      for a in accessors {
         if a["type"]=="SCALAR" && a["componentType"]!=5126 { faces+=int(a["count"])/3 }
         if !a.contains("min") || a["type"]!="VEC3" { continue }
         for i in range(3) {
            if float(a["min"][i])<float(lo[i]) { lo[i]=float(a["min"][i]) }
            if float(a["max"][i])>float(hi[i]) { hi[i]=float(a["max"][i]) }
         }
      }
      print(name,faces,"triangles",float(built-start)/1000000.0,"ms",lo,hi)
      if folder!="" {
         def str path=folder+"/"+name+".glb"
         assert(!file_exists(path),"choose an empty folder for the export")
         assert(gb.write_glb(ctx,path),"unable to write "+path)
      }
   }
   if preview!="" {
      def int columns=wanted.len<6 ? wanted.len : 6
      def graph=sheet.create(columns,(wanted.len+columns-1)/columns,440,330,[0.58,0.64,0.69])
      for i in range(wanted.len) {
         def data=load(wanted[i])
         def body=geometry.soup(data)
         def ptr p=body["points"]
         mut list colours=[]
         ;; The sheet writes display bytes directly. Lift linear PBR swatches
         ;; into display space so that the dark finishes keep their detail.
         for m in data["gltf"]["materials"] {
            def c=m.get("pbrMetallicRoughness",{}).get("baseColorFactor",[1.0,1.0,1.0])
            colours=colours.append([sqrt(float(c[0])),sqrt(float(c[1])),sqrt(float(c[2]))])
         }
         ;; Middle and size, without node transforms.
         mut list lo=[1e9,1e9,1e9],hi=[-1e9,-1e9,-1e9]
         for a in data["gltf"]["accessors"] {
            if !a.contains("min") || a["type"]!="VEC3" { continue }
            for k in range(3) {
               if float(a["min"][k])<float(lo[k]) { lo[k]=float(a["min"][k]) }
               if float(a["max"][k])>float(hi[k]) { hi[k]=float(a["max"][k]) }
            }
         }
         mut f64 reach=0.0
         for k in range(3) { reach+=(float(hi[k])-float(lo[k]))*0.40 }
         def list middle=[(float(lo[0])+float(hi[0]))*0.5,(float(lo[1])+float(hi[1]))*0.5,(float(lo[2])+float(hi[2]))*0.5]
         def bool arm=["Mk23","Mk18","Ak12","FAL"].contains(wanted[i])
         if arm { reach=(float(hi[2])-float(lo[2]))*0.43 }
         def direction=arm ? [1.0,0.31,-0.41] : wanted[i]=="Milky" ? [0.85,0.3,1.0] : (wanted[i]=="Katana" ? [1.0,0.45,0.25] : [1.0,0.5,-0.8])
         sheet.view(graph,i,direction,middle,wanted[i]=="Katana" ? 0.595 : reach,wanted[i])
         sheet.mesh(graph,p,body["index"],int(body["faces"]),colours,body["paint"])
         geometry.release(body)
         gltf.gltf_free_data(data)
      }
      assert(sheet.save(graph,preview),"unable to write preview")
      sheet.destroy(graph)
   }
}

#main { _inspect() }
