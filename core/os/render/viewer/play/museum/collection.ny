;; Small studies on the two side aisles. A study supplies its own framing
;; and a short description of the result to inspect in the camera extras.
module core.os.render.viewer.play.museum.collection(populate,finish)
use core
use core.math (sin,cos)
use core.math.parse.3d.gltf.primitives as mesh
use core.os.render.viewer.graphics.geometry.lettering as lettering
use core.math.parse.3d.gltf.builder as gb

fn _piece(dict r,str name,str shape,str finish,list pos,list size,list q=[]) {
   def item={"name":name,"primitive":shape,"material":finish,"translation":pos,"scale":size}
   if shape=="bevel" && finish=="wall" { item["extras"]={"physics":"static","shape":"box"} }
   if q.len==4 { item["rotation"]=q }
   def list items=r["objects"]
   r["objects"]=items.append(item)
}

fn _lamp(dict r,f64 x,f64 z) {
   ;; A low-poly lamp: an octagonal faceted shade of tinted glass round a
   ;; glowing core, on a slim stem, capped in bronze.
   def g=r["geometry"]
   g["lamp foot"]=mesh.revolve([[0,0],[0.40,0],[0.40,0.05],[0.12,0.11],[0.045,0.24],[0.045,1.10],[0,1.10]],8)
   g["lamp shade"]=mesh.revolve([[0,0],[0.26,0.0],[0.44,0.20],[0.47,0.42],[0.40,0.66],[0.22,0.80],[0,0.82]],8,true)
   g["lamp cap"]=mesh.revolve([[0,0],[0.24,0],[0.24,0.04],[0.10,0.10],[0,0.11]],8)
   if !r["materials"].contains("lamp_core") {
      def dict core={"name":"Lamp / Warm core","pbrMetallicRoughness":{"baseColorFactor":[1.0,0.86,0.62,1.0],"roughnessFactor":0.5,"metallicFactor":0.0}}
      core["emissiveFactor"]=[1.0,0.72,0.40]
      r["materials"]["lamp_core"]=core
   }
   _piece(r,"Lamp / Stem","lamp foot","bronze",[x,0.87,z],[1,1,1])
   _piece(r,"Lamp / Shade","lamp shade","glass",[x,1.55,z],[1,1,1])
   _piece(r,"Lamp / Opal","sphere","lamp_core",[x,1.95,z],[0.30,0.36,0.30])
   _piece(r,"Lamp / Cap","lamp cap","bronze",[x,2.36,z],[1,1,1])
   def list lights=r["lights"]
   r["lights"]=lights.append({"name":"Lamp / Glow","type":"point","color":[1.0,0.78,0.50],
         "translation":[x,1.95,z],"intensity":8.0,"range":3.5})
}

def _steps=24

fn _channels(dict r,f64 x,f64 z) {
   ;; One shared arched surface keeps the grazing highlights comparable.
   mut list p=[],n=[],uv=[],ix=[]
   for i in range(_steps+1) {
      def f64 u=float(i)/float(_steps)
      def f64 angle=(u-0.5)*2.8
      for j in range(2) {
         p=p.extend([0.5-float(j),0.5*sin(angle),0.5*cos(angle)])
         n=n.extend([0.0,sin(angle),cos(angle)])
         uv=uv.extend([1.0-float(j),1.0-u])
      }
      def int a=i*2
      if i<_steps { ix=ix.extend([a,a+2,a+1,a+1,a+2,a+3]) }
   }
   r["geometry"]["swatch"]={"positions":p,"normals":n,"indices":ix,"uv":uv}
   _piece(r,"Channels / Frame","bevel","dark",[x,1.55,z-0.07],[2.65,1.36,0.14])
   def labels=["OCC","ROUGH","METAL","SPEC","NORM"]
   for j in range(5) {
      def str legend="Legend / "+labels[j]
      r["geometry"][legend]=lettering.sign(labels[j])
      _piece(r,legend,legend,"letter",[x+0.51*float(j-2),0.93,z+0.01],[0.012,0.012,0.012])
      for row in range(2) {
         def str key="Channels / "+labels[j]+" "+to_str(row)
         def pbr={"baseColorFactor":[0.392,0.392,0.319,1.0],"roughnessFactor":j==1 ? 0.12+0.72*float(row) : 0.25,
            "metallicFactor":j==2 ? float(row) : 0.0}
         def mat={"name":key,"pbrMetallicRoughness":pbr}
         if j==3 { mat["extensions"]={"KHR_materials_specular":{"specularFactor":float(row)}} }
         r["materials"][key]=mat
         _piece(r,key,"swatch",key,[x+0.51*float(j-2),1.91-0.57*float(row),z],[0.455,0.49,0.49])
      }
   }
}

fn populate(dict r) {
   def names=["Winding / Normal Basis","Morph storage","Stained Glass Lamp","Channel pairs","Sampler totems"]
   def checks=["Compare a flat normal, raised border and reversed relief.","Dense and sparse deltas must lift the same two corners.",
      "Inspect alternating glass indices against the inner diffuser.","Compare occlusion, roughness, metal, dielectric specular and normal relief from left to right.",
      "Compare repeat, mirrored repeat and clamp at the tile boundaries."]
   def g=r["geometry"]
   def m=r["materials"]
   ;; One row with the live benches (world/gallery.ny, final z 26.9): the
   ;; studies stand between them, clear of both aisles and the centre
   ;; crossing. The walk across the gallery runs along the north side (final
   ;; z 22), so each stand is built facing +Z and then turned to face it.
   def places=[12.25,-14.65,-21.05,2.5,22.35]
   for i in range(5) {
      def f64 x=float(places[i]),z=34.9
      def int first=r["objects"].len
      def str key=names[i]
      _piece(r,key+" / Foot","box","mineral",[x,0.155,z],[2.43,0.11,1.04])
      _piece(r,key+" / Plinth","bevel","wall",[x,0.54,z],[2.68,0.66,1.23])
      def list views=r["cameras"]
      r["cameras"]=views.append({"name":key,"eye":[x-0.26,1.81,z-2.96],"target":[x,1.55,z],"fov":42.0,"expected":checks[i]})
      if i==2 { _lamp(r,x,z) }
      elif i==3 { _channels(r,x,z) }
      elif i==1 {
         for j in range(2) {
            def name=j==0 ? "Dense" : "Sparse"
            g[name]=g["uvSquare"]
            _piece(r,name,name,"coat",[x+(j==0 ? -0.61 : 0.61),1.43,z],[0.94,1.11,1.0])
         }
      } else {
         for j in range(3) {
            def name=key+" / "+to_str(j)
            def pbr={"baseColorFactor":[0.93,0.91,0.88,1.0],"metallicFactor":0.04,"roughnessFactor":0.56}
            def mat={"name":name,"pbrMetallicRoughness":pbr}
            m[name]=mat
            _piece(r,name,i==4 ? "uvChart" : "uvSquare",name,[x+0.81*float(j-1),1.58,z],[0.76,1.40,1.0])
            ;; Set back far enough that depth still tells the two apart from
            ;; the other end of the hall. At 5 mm they flickered.
            _piece(r,"Study / Recess","box","dark",[x+0.81*float(j-1),1.58,z-0.08],[0.79,1.43,0.1])
         }
      }
      def list items=r["objects"]
      for k in range(first,items.len) {
         def p=items[k]["translation"],q=items[k].get("rotation",[0.0,0.0,0.0,1.0])
         items[k]["translation"]=[2.0*x-float(p[0]),p[1],2.0*z-float(p[2])]
         items[k]["rotation"]=[q[2],q[3],0.0-float(q[0]),0.0-float(q[1])]
      }
   }
}

fn finish(dict ctx,dict ids,int tile,int normal,int inverse,int weave,int occlusion) {
   def doc=gb.json_doc(ctx)
   def materials=doc["materials"]
   for j in range(3) {
      def str suffix=" / "+to_str(j)
      def basis=materials[ids["Winding / Normal Basis"+suffix]]
      if j>0 { basis["normalTexture"]={"index":j==1 ? normal : inverse,"scale":0.73} }
      def carbon=materials[ids["Coat Normal / Carbon Fibre"+suffix]]
      carbon["pbrMetallicRoughness"]["baseColorTexture"]={"index":weave}
      carbon["extensions"]["KHR_materials_clearcoat"]["clearcoatNormalTexture"]={"index":normal,"scale":0.43}
      def pair=materials[ids["UV set "+to_str(j)]]
      pair["normalTexture"]={"index":normal,"texCoord":1,"extensions":{"KHR_texture_transform":{"rotation":0.47*float(j)}}}
      def wrap=j==0 ? 10497 : j==1 ? 33648 : 33071
      def sampler=gb.push(doc,"samplers",{"wrapS":wrap,"wrapT":wrap,"magFilter":9729,"minFilter":9987})
      def index=gb.push(doc,"textures",{"source":doc["textures"][tile]["source"],"sampler":sampler})
      materials[ids["Sampler totems"+suffix]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":index}
   }
   materials[ids["Channels / OCC 1"]]["occlusionTexture"]={"index":occlusion}
   materials[ids["Channels / NORM 1"]]["normalTexture"]={"index":normal}
   mut list frame=[]
   for i in range(_steps+1) {
      for j in range(2) { frame=frame.extend([1.0,0.0,0.0,-1.0]) }
   }
   def curved=gb.add_accessor(ctx,gb.pack_f32(frame),5126,"VEC4",2*(_steps+1),{},{"target":34962})
   def second=gb.add_accessor(ctx,gb.pack_f32([0,2,2,2,2,0,0,0]),5126,"VEC2",4,{},{"target":34962})
   def tangent=gb.add_accessor(ctx,gb.pack_f32([1,0,0,-1,1,0,0,-1,1,0,0,-1,1,0,0,-1]),5126,"VEC4",4,{},{"target":34962})
   for node in doc["nodes"] {
      if !node.contains("mesh") { continue }
      def prim=doc["meshes"][node["mesh"]]["primitives"][0]
      def mat=materials[prim["material"]]
      if mat.contains("normalTexture") || mat.get("extensions",{}).get("KHR_materials_clearcoat",{}).contains("clearcoatNormalTexture") {
         prim["attributes"]=dict_clone(prim["attributes"])
         prim["attributes"]["TANGENT"]=prim["material"]==ids["Channels / NORM 1"] ? curved : tangent
         if mat.get("normalTexture",{}).get("texCoord",0)==1 { prim["attributes"]["TEXCOORD_1"]=second }
      }
   }
}
