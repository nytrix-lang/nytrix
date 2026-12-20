;; Small studies on the two side aisles. A study supplies its own framing
;; and a short description of the result to inspect in the camera extras.
module core.os.render.viewer.museum.collection(populate,finish)
use core
use core.math (sin,cos,sqrt)
use core.math.parse.3d.gltf.primitives as mesh
use core.os.render.viewer.museum.lettering as lettering
use core.math.parse.3d.gltf.builder as gb

fn _piece(dict r,str name,str shape,str finish,list pos,list size,list q=[]) {
   def item={"name":name,"primitive":shape,"material":finish,"translation":pos,"scale":size}
   if shape=="bevel" && finish=="wall" { item["extras"]={"physics":"static","shape":"box"} }
   if q.len==4 { item["rotation"]=q }
   def list items=r["objects"]
   r["objects"]=items.append(item)
}

fn _shell() dict {
   ;; Corrugated nacre, with normals derived from the radial profile.
   mut list p=[],n=[],ix=[],uv=[]
   for i in range(129) {
      def f64 a=2.48*(float(i)/128.0-0.5)
      def f64 s=sin(a),c=cos(a)
      def f64 h=0.16+0.052*cos(38.0*a)
      def f64 d= -1.976*sin(38.0*a)
      def f64 inv=1.0/sqrt(1.0+h*h+d*d)
      for j in range(2) {
         def f64 radius=j==0 ? 0.13 : 1.07+0.023*cos(38.0*a)
         p=p.extend([radius*s,radius*c,radius*h])
         n=n.extend([(-h*s-d*c)*inv,(-h*c+d*s)*inv,inv])
         uv=uv.extend([float(i)/128.0,float(j)])
      }
      def int a0=i*2
      if i<128 { ix=ix.extend([a0,a0+2,a0+1,a0+1,a0+2,a0+3]) }
   }
   {"positions":p,"normals":n,"indices":ix,"uv":uv}
}

fn _lamp(dict r,f64 x,f64 z) {
   def g=r["geometry"]
   g["lamp foot"]=mesh.revolve([[0,0],[0.44,0],[0.43,0.07],[0.14,0.12],[0.047,0.28],[0.047,1.14],[0,1.14]],40)
   _piece(r,"Lamp / Stem","lamp foot","bronze",[x,0.87,z],[1,1,1])
   _piece(r,"Lamp / Opal","sphere","cove",[x,1.95,z],[0.61,0.61,0.61])
   for i in range(16) {
      def f64 a=6.28318530718*float(i)/16.0
      def f64 s=sin(a*0.5),c=cos(a*0.5)
      _piece(r,"Lamp / Pane","box",i%2==0 ? "glass" : "flint",[x+0.48*sin(a),1.96,z+0.48*cos(a)],
         [0.174,0.77,0.034],[0,s,0,c])
      _piece(r,"Lamp / Lead","box","bronze",[x+0.49*sin(a+0.19635),1.96,z+0.49*cos(a+0.19635)],
         [0.018,0.8,0.033],[0,s,0,c])
   }
   for y in [1.56,2.36] { _piece(r,"Lamp / Rim","cylinder","bronze",[x,y,z],[1.0,0.038,1.0]) }
}

fn _helmet(dict r,f64 x,f64 z) {
   def g=r["geometry"]
   g["helm"]=mesh.revolve([[0.49,0],[0.55,0.07],[0.58,0.42],[0.51,0.65],[0.35,0.8],[0.18,0.86],[0,0.88]],48,true)
   _piece(r,"Helmet / Mount","cylinder","dark",[x,1.17,z],[0.41,0.6,0.41])
   _piece(r,"Helmet / Shell","helm","brushed",[x,1.43,z],[1.19,1,1.35])
   _piece(r,"Helmet / Visor","sphere","ink",[x,1.69,z+0.4],[1.25,0.64,1.01])
   for side in [-1.0,1.0] {
      _piece(r,"Helmet / Hinge","cylinder","bronze",[x+0.67*float(side),1.68,z],[0.41,0.14,0.41],[0,0,0.70710678,0.70710678])
      _piece(r,"Helmet / Cheek","bevel","dark",[x+0.38*float(side),1.4,z+0.41],
         [0.23,0.47,0.48],[0,0,-0.17*float(side),0.985444])
   }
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
   def names=["Winding / Normal Basis","Iridescence Abalone","Coat Normal / Carbon Fibre","Morph storage",
      "Stained Glass Lamp","Channel pairs","Helmet / Brushed alloy","Sampler totems"]
   def checks=["Compare a flat normal, raised border and reversed relief.","Orbit the flutes to check grazing interference.",
      "Compare clearcoat roughness over the same woven base.","Dense and sparse deltas must lift the same two corners.",
      "Inspect alternating glass indices against the inner diffuser.","Compare occlusion, roughness, metal, dielectric specular and normal relief from left to right.",
      "Inspect the brushed shell against the dark visor.","Compare repeat, mirrored repeat and clamp at the tile boundaries."]
   def g=r["geometry"]
   def m=r["materials"]
   g["nacre"]=_shell()
   m["nacre"]={"doubleSided":true,"pbrMetallicRoughness":{"baseColorFactor":[0.27,0.52,0.41,1.0],
         "metallicFactor":0.38,"roughnessFactor":0.24},"extensions":{"KHR_materials_iridescence":{
            "iridescenceFactor":1.0,"iridescenceThicknessMinimum":350.0,"iridescenceThicknessMaximum":650.0}}}
   def depths=[12.44,21.70,37.68,47.51]
   for i in range(8) {
      def f64 x=i<4 ? -7.15 : 7.15
      def f64 z=float(depths[i%4])
      def str key=names[i]
      _piece(r,key+" / Foot","box","mineral",[x,0.155,z],[2.43,0.11,1.04])
      _piece(r,key+" / Plinth","bevel","wall",[x,0.54,z],[2.68,0.66,1.23])
      def list views=r["cameras"]
      r["cameras"]=views.append({"name":key,"eye":[x+0.26,1.81,z+2.96],"target":[x,1.55,z],"fov":42.0,"expected":checks[i]})
      if i==1 {
         _piece(r,"Nacre / Cast","nacre","nacre",[x,0.97,z],[1.1,1.18,1.0])
         _piece(r,"Nacre / Pin","cylinder","bronze",[x,1.02,z],[0.16,0.30,0.16])
      } elif i==4 { _lamp(r,x,z) }
      elif i==5 { _channels(r,x,z) }
      elif i==6 { _helmet(r,x,z) }
      elif i==3 {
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
            if i==2 {
               pbr["baseColorFactor"]=[0.085,0.09,0.11,1.0]
               mat["extensions"]={"KHR_materials_clearcoat":{"clearcoatFactor":1.0,"clearcoatRoughnessFactor":0.04+0.39*float(j)}}
            }
            m[name]=mat
            _piece(r,name,i==7 ? "uvChart" : "uvSquare",name,[x+0.81*float(j-1),1.58,z],[0.76,1.40,1.0])
            _piece(r,"Study / Recess","box","dark",[x+0.81*float(j-1),1.58,z-0.055],[0.79,1.43,0.1])
         }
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
