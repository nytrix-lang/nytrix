;; Editable procedural Museum scene. Units are metres; Y is up.
;; Only the named stock GLBs are imported. All architecture and displays
;; are described here as instances of reusable native primitive meshes.
module core.os.render.viewer.museum.design(model_names,model_path,create)
use core
use core.math (clamp)
use core.os.path as path

fn model_names() list {
   ["Avocado","Bunny","Cow","Dragon","Duck","Milky","Suzanne","Teapot"]
}

fn model_path(str root,str name) str {
   if !model_names().contains(name) { return "" }
   path.join(root,name+".glb")
}

fn _surface(str name,list color,f64 roughness,f64 metallic=0.0,dict ext={}) dict {
   def dict out={"name":name,"pbrMetallicRoughness":{
      "baseColorFactor":color,"roughnessFactor":roughness,"metallicFactor":metallic}}
   if ext.len>0 { out["extensions"]=ext }
   out
}

fn _object(str name,str primitive,str finish,list position,list size,dict extra={}) dict {
   {"name":name,"primitive":primitive,"material":finish,"translation":position,
    "scale":size,"extras":extra}
}

fn _camera(str name,list eye,list target,f64 fov=48.0) dict {
   {"name":name,"eye":eye,"target":target,"fov":fov}
}

fn create(dict options={}) dict {
   "Return the editable scene recipe. No file reads, GPU allocation or global state."
   def f64 spacing=clamp(float(options.get("spacing",4.8)),3.6,8.0)
   def f64 aisle=clamp(float(options.get("aisle",7.4)),5.0,14.0)
   def f64 pedestal=clamp(float(options.get("pedestal_height",0.58)),0.2,1.2)
   def f64 model_size=clamp(float(options.get("exhibit_size",1.65)),0.5,2.4)
   def f64 width=spacing*4.0+2.8
   def f64 depth=aisle+13.0
   def f64 edge=width*0.5-0.8
   def f64 lab_z=-aisle*0.5-4.8
   def dict materials={
      "floor":_surface("Porcelain / warm mineral",[0.57,0.61,0.60,1.0],0.72),
      "walkway":_surface("Promenade / marine lacquer",[0.035,0.13,0.16,1.0],0.44),
      "stone":_surface("Plinth / pale limestone",[0.69,0.65,0.57,1.0],0.63),
      "wall":_surface("Architecture / warm white",[0.79,0.82,0.81,1.0],0.82),
      "dark":_surface("Structure / graphite",[0.045,0.065,0.075,1.0],0.39,0.38),
      "copper":_surface("Anodized copper",[0.75,0.25,0.11,1.0],0.26,0.78),
      "leaf":_surface("Plant / mineral green",[0.095,0.31,0.20,1.0],0.85),
      "chrome":_surface("Polished metal",[0.82,0.85,0.89,1.0],0.07,1.0),
      "coat":_surface("Clearcoat / cobalt",[0.035,0.13,0.54,1.0],0.24,0.15,
         {"KHR_materials_clearcoat":{"clearcoatFactor":1.0,"clearcoatRoughnessFactor":0.08}}),
      "glass":_surface("Glass / optical volume",[0.92,0.98,0.96,1.0],0.08,0.0,
         {"KHR_materials_transmission":{"transmissionFactor":0.96},
          "KHR_materials_volume":{"thicknessFactor":0.22,"attenuationDistance":1.6,"attenuationColor":[0.72,0.95,0.89]},
          "KHR_materials_ior":{"ior":1.45}}),
      "fabric":_surface("Sheen / terracotta",[0.50,0.10,0.055,1.0],0.65,0.0,
         {"KHR_materials_sheen":{"sheenColorFactor":[0.8,0.27,0.16],"sheenRoughnessFactor":0.48}})
   }
   mut list objects=[
      _object("Foundation","box","floor",[0.0,-0.18,-1.7],[width,0.36,depth],{"physics":"static","shape":"box"}),
      ;; Keep the promenade surface above the foundation, rather than
      ;; sharing its top plane and flickering under the depth test.
      _object("Central promenade","box","walkway",[0.0,0.025,0.0],[width-1.6,0.05,2.1]),
      _object("Laboratory deck","box","stone",[0.0,0.025,lab_z],[width-2.0,0.05,3.8]),
      _object("Laboratory backdrop","box","wall",[0.0,1.45,lab_z-2.0],[width-2.0,2.9,0.16])
   ]
   mut list exhibits=[]
   mut list cameras=[
      _camera("Museum Overlook",[width*0.72,depth*0.74,depth*0.87],[0.0,0.5,-1.5],48.0),
      _camera("Museum Entry",[0.0,2.2,aisle*0.5+5.0],[0.0,1.0,0.0],58.0),
      _camera("Museum / East concourse",[edge-0.7,1.75,0.0],[-edge+0.7,1.2,0.0],56.0),
      _camera("Museum / Materials laboratory",[0.0,2.5,lab_z+4.4],[0.0,0.9,lab_z],54.0)
   ]
   def list names=model_names()
   for i in range(names.len) {
      def str name=to_str(names[i])
      def f64 x=(float(i%4)-1.5)*spacing
      def f64 z=i<4 ? -aisle*0.5 : aisle*0.5
      def f64 front=i<4 ? 1.0 : -1.0
      objects=objects.append(_object(name+" / plinth","box","stone",[x,pedestal*0.5,z],
         [2.4,pedestal,2.35],{"physics":"static","shape":"box"}))
      objects=objects.append(_object(name+" / copper rim","box","copper",[x,pedestal-0.045,z],[2.43,0.065,2.38]))
      exhibits=exhibits.append({"name":name,"asset":name+".glb","position":[x,pedestal,z],
         "size":model_size,"yaw":i<4 ? 0.0 : 3.141592653589793})
      cameras=cameras.append(_camera(name+" / Exhibit",[x+0.9,pedestal+1.4,z+3.1*front],
         [x,pedestal+model_size*0.45,z],43.0))
   }
   for side in [-1,1] {
      def f64 x=float(side)*edge
      objects=objects.append(_object("Colonnade beam "+to_str(side),"box","dark",
         [x,3.85,-0.5],[0.22,0.23,aisle+7.0]))
      for i in range(5) {
         def f64 z=(float(i)-2.0)*(aisle+6.6)/4.0-0.5
         objects=objects.append(_object("Colonnade pillar "+to_str(side)+"/"+to_str(i),"box","wall",
            [x,1.91,z],[0.30,3.82,0.30],{"physics":"static","shape":"box"}))
      }
      for i in range(2) {
         def f64 z=(float(i)-0.5)*aisle
         objects=objects.append(_object("Bench seat "+to_str(side)+"/"+to_str(i),"box","walkway",
            [x-float(side)*0.7,0.46,z],[0.48,0.14,2.15]))
         for j in [-1,1] {
            objects=objects.append(_object("Bench support","box","dark",
               [x-float(side)*0.7,0.20,z+float(j)*0.78],[0.4,0.40,0.18]))
         }
      }
   }
   ;; Material swatches share one sphere and one pedestal mesh. Their
   ;; materials, not imported geometry or texture bakes, define the study.
   def list finishes=["chrome","coat","glass","fabric"]
   for i in range(finishes.len) {
      def str finish=to_str(finishes[i])
      def f64 x=(float(i)-1.5)*spacing
      objects=objects.append(_object("Optics / "+finish+" base","box","dark",[x,0.29,lab_z],[1.75,0.48,1.75]))
      objects=objects.append(_object("Optics / "+finish,"sphere",finish,[x,1.10,lab_z],[1.15,1.15,1.15]))
   }
   ;; A reusable roughness/metalness chart, editable through the same PBR
   ;; material descriptions rather than hardcoded baked assets.
   for row in range(2) {
      for col in range(5) {
         def str key="pbr_"+to_str(row)+"_"+to_str(col)
         materials[key]=_surface("PBR / "+to_str(row)+" / "+to_str(col),
            [0.56,0.60,0.65,1.0],0.05+0.225*float(col),float(row))
         objects=objects.append(_object("PBR swatch "+to_str(row)+"/"+to_str(col),"sphere",key,
            [(float(col)-2.0)*0.64,0.7+float(row)*0.64,lab_z-1.70],[0.49,0.49,0.49]))
      }
   }
   def list lights=[
      {"name":"Warm key","type":"directional","color":[1.0,0.94,0.83],"intensity":3.0,
         "rotation":[-0.3826834324,0.0,0.0,0.9238795325]},
      {"name":"Lab fill","type":"point","color":[0.82,0.91,1.0],"intensity":180.0,
         "translation":[0.0,3.8,lab_z+1.1],"range":16.0}
   ]
   {"name":"Museum","version":1,"materials":materials,"objects":objects,
    "exhibits":exhibits,"cameras":cameras,"lights":lights}
}
