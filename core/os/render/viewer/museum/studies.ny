;; The east arcade faces -X. Horizontal offsets in a case run along +Z.
;; Build the detail tests from the same recipes as the isolated previews.
module core.os.render.viewer.museum.studies(populate,finish,details)
use core
use core.math (min,max,pow)
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.primitives as mesh
use core.math.parse.img.png as png
use core.os.render.viewer.museum.lettering as lettering
use core.os.render.viewer.museum.probes as probes

def arcade=[
   [13.0,"Primitive assembly","TOPOLOGY","Compare the seven primitive modes with their expanded reference above."],
   [17.8,"Study / Lantern","LANTERN","Inspect the mantle through the curved glass."],
   [22.6,"Sampler arithmetic","SAMPLING","Midpoint, NPOT and vertex tint above match the linear references below."],
   [38.6,"Morph / Twelve targets","TWELVE","One target per second, including targets nine to twelve.","morph-targets-12"],
   [43.4,"Morph / Two primitives","PRIMITIVES","Both peaks lift in sync.","morph-multiple-primitives"],
   [48.2,"Skin / Nested instances","INSTANCES","The two tips move together. Their bases stay fixed.","nested-skin-instances"],
   [53.0,"Pointer / Visibility","VISIBILITY","The light switches off, the tile hides, then both return.","pointer-color-and-visibility"]
]
def face=[0.0,-0.707106781,0.0,0.707106781]

fn _part(dict r,str name,str shape,str finish,list pos,list size,list q=[],bool solid=false) {
   def obj={"name":name,"primitive":shape,"material":finish,"translation":pos,"scale":size}
   if q.len==4 { obj["rotation"]=q }
   if solid { obj["extras"]={"physics":"static","shape":"box"} }
   def list items=r["objects"]
   r["objects"]=items.append(obj)
}

fn _lantern(dict r,f64 z) {
   def profile=[[0,0],[0.44,0],[0.45,0.045],[0.41,0.12],[0.28,0.17],[0.27,0.21],[0,0.21]]
   r["geometry"]["lantern foot"]=mesh.revolve(profile,48)
   r["geometry"]["lantern globe"]=mesh.revolve([[0,0],[0.28,0.02],[0.34,0.18],[0.33,0.31],[0.23,0.59],[0.23,0.78],[0,0.78]],40,true)
   r["geometry"]["lantern crown"]=mesh.revolve([[0,0],[0.39,0],[0.39,0.055],[0.23,0.12],[0.18,0.17],[0.18,0.25],[0.21,0.26],[0.21,0.29],[0,0.29]],40)
   r["geometry"]["bail"]=mesh.arc(0.47,0.024,0.035,0.0,3.14159265,36)
   _part(r,"Lantern / Reservoir","lantern foot","dark",[23.4,0.91,z],[1,1,1])
   _part(r,"Lantern / Hurricane glass","lantern globe","glass",[23.4,1.12,z],[1,1,1])
   _part(r,"Lantern / Mantle","sphere","cove",[23.4,1.42,z],[0.24,0.54,0.24])
   _part(r,"Lantern / Chimney","lantern crown","bronze",[23.4,1.90,z],[1,1,1])
   _part(r,"Lantern / Bail","bail","bronze",[23.4,1.94,z],[1,1,1],face)
   for sign in [-1.0,1.0] {
      _part(r,"Lantern / Guard","cylinder","bronze",[23.4,1.51,z+0.407*float(sign)],[0.053,0.99,0.053])
      _part(r,"Lantern / Hinge","sphere","dark",[23.4,1.94,z+0.43*float(sign)],[0.14,0.14,0.18])
   }
}

fn _arithmetic(dict r,f64 z) {
   mut list rgb=[]
   for code in [170,220,140] { rgb=rgb.append(pow((float(code)/255.0+0.055)/1.055,2.4)) }
   def refs=[[0.5,0.5,0.5,1.0],[rgb[0],rgb[1],rgb[2],1.0],
      [0.70*float(rgb[0]),0.58*float(rgb[1])*80.0/255.0,0.40*float(rgb[2])*40.0/255.0,1.0]]
   for i in range(3) {
      for j in range(2) {
         def str key=(j==0 ? "Sample " : "Reference ")+to_str(i)
         def list factor=j==1 ? refs[i] : (i==2 ? [0.70,0.58,0.40,1.0] : [1,1,1,1])
         r["materials"][key]={"name":key,"extensions":{"KHR_materials_unlit":{}},
            "pbrMetallicRoughness":{"baseColorFactor":factor,"metallicFactor":0.0}}
         _part(r,key,"uvSquare",key,[23.4,1.94-0.51*float(j),z+0.815*float(i-1)],[0.787,0.487,1.0],face)
      }
   }
}

fn populate(dict r) {
   for bay in arcade {
      def f64 z=float(bay[0])
      def str key=bay[1],label=bay[2]
      _part(r,key+" / Plinth","bevel","stone",[23.43,0.49,z],[1.29,0.78,2.79],[],true)
      _part(r,key+" / Top","box","dark",[23.43,0.895,z],[1.30,0.03,2.80])
      _part(r,key+" / Recess","box","mineral",[24.03,1.705,z],[0.1,1.61,2.79],[],true)
      _part(r,key+" / Soffit","box","wall",[23.68,2.55,z],[0.81,0.08,2.79])
      _part(r,key+" / Reveal","box","cove",[23.55,2.499,z],[0.09,0.018,2.56])
      def str sign="Legend / "+label
      r["geometry"][sign]=lettering.sign(label)
      _part(r,sign,sign,"dark",[22.765,0.56,z],[0.028,0.028,0.028],face)
      def list views=r["cameras"]
      r["cameras"]=views.append({"name":key,"eye":[20.16,1.58,z+(label=="LANTERN" ? 0.52 : 0.0)],"target":[23.42,1.47,z],"fov":44.0,"expected":bay[3]})
      if label=="TOPOLOGY" {
         r["materials"]["Topology"]={"name":"Topology / Ochre","extensions":{"KHR_materials_unlit":{}},
            "pbrMetallicRoughness":{"baseColorFactor":[0.92,0.63,0.29,1.0]}}
         ;; Replace the temporary face with a single multi-primitive sheet.
         _part(r,"Topology / Modes","uvSquare","Topology",[23.4,1.71,z],[0.59,0.89,1.0],face)
      } elif label=="LANTERN" { _lantern(r,z) }
      elif label=="SAMPLING" { _arithmetic(r,z) }
   }
}

fn details(list imports) list {
   mut list result=imports
   def catalog=probes.manifest()
   for bay in arcade {
      if bay.len<5 { continue }
      def str name=bay[4]
      mut int index=0
      while index<catalog.len && catalog[index]["file"]!=name+".glb" { index+=1 }
      def ctx=probes.make_case(index)
      def doc=gb.json_doc(ctx)
      ;; The four test cards deform within their local XY plane. Give them a
      ;; shared front normal so the gallery lights also work on skinned tips.
      def int normal=gb.add_accessor(ctx,gb.pack_f32([0,0,1,0,0,1,0,0,1]),5126,"VEC3",3,{},{"target":34962})
      for prim in doc["meshes"][0]["primitives"] { prim["attributes"]["NORMAL"]=normal }
      def f64 size=name=="morph-targets-12" || name=="pointer-color-and-visibility" ? 0.52 : 0.44
      def f64 z=float(bay[0])
      def position=[23.4,1.56,z]
      def scale=[size,size,size]
      def opts={"scene":0,"name":name,"rotation":face,"scale":scale,"translation":position}
      doc["animations"][0]["name"]="Detail / "+name
      for n in range(doc["nodes"].len) { doc["nodes"][n]["name"]=name+" / "+to_str(n) }
      if name=="nested-skin-instances" {
         ;; Transform the two skeletons. Skinned draw nodes stay at scene root.
         for n in [0,5] {
            def root=doc["nodes"][n]
            root["translation"]=[23.4,1.56,z+size*float(root["translation"][0])]
            root["rotation"]=face
            root["scale"]=scale
            root["children"]=[n+1]
         }
         doc["scenes"][0]["nodes"]=[0,5,4,9]
         result=result.append({"model":gb.model(ctx),"options":{"scene":0}})
      } else {
         if name=="pointer-color-and-visibility" {
            def light=doc["extensions"]["KHR_lights_punctual"]["lights"][0]
            light["range"]=1.7
            light["intensity"]=3.5
         }
         result=result.append({"model":gb.model(ctx),"options":opts})
      }
   }
   result
}

fn _topology(dict ctx,int id) {
   def doc=gb.json_doc(ctx)
   def paths=[[0,1,2,3],[0,1,2,3],[0,1,1,2,2,3,3,0],[0,1,1,2,2,3],
      [0,1,2],[0,1,2,2,1,3],[0,1,2,0,2,3,0,3,4,0,4,1]]
   mut list parts=[]
   for mode in range(7) {
      mut list xy=[-0.25,-0.11,-0.12,0.14,0.07,-0.09,0.24,0.12]
      if mode==4 { xy=[-0.25,-0.14,0.24,-0.14,0.0,0.14] }
      if mode==5 { xy=[-0.24,0.14,-0.24,-0.14,0.22,0.08,0.22,-0.14] }
      if mode==6 { xy=[0.0,0.0,0.25,0.0,0.0,0.16,-0.25,0.0,0.0,-0.16] }
      for row in range(2) {
         mut list pos=[]
         def list lo=[8.0,8.0,0],hi=[-8.0,-8.0,0]
         for j in range(xy.len/2) {
            def f64 x=0.63*float(mode-3)+float(xy[2*j])
            def f64 y=0.29-0.58*float(row)+float(xy[2*j+1])
            lo[0]=min(float(lo[0]),x) lo[1]=min(float(lo[1]),y)
            hi[0]=max(float(hi[0]),x) hi[1]=max(float(hi[1]),y)
            pos=pos.extend([x,y,0.0])
         }
         def a=gb.add_accessor(ctx,gb.pack_f32(pos),5126,"VEC3",pos.len/3,{"min":lo,"max":hi},{"target":34962})
         def prim={"attributes":{"POSITION":a},"material":id,"mode":mode}
         if row==0 || mode==6 {
            def ix=row==0 ? paths[mode] : [0,1,2,3,4,1]
            prim["indices"]=gb.add_accessor(ctx,gb.pack_uint(ix,1),5121,"SCALAR",ix.len,{},{"target":34963})
            if row==0 { prim["mode"]=mode==0 ? 0 : (mode<4 ? 1 : 4) }
         }
         parts=parts.append(prim)
      }
   }
   for item in doc["meshes"] {
      if item["primitives"][0]["material"]==id { item["primitives"]=parts break }
   }
}

fn finish(dict ctx,dict ids) {
   def doc=gb.json_doc(ctx)
   _topology(ctx,ids["Topology"])
   def sampler=gb.push(doc,"samplers",{"wrapS":33071,"wrapT":33071,"magFilter":9729,"minFilter":9729})
   mut int texture= -1
   for i in range(3) {
      if i<2 {
         def int w=i==0 ? 2 : 3
         def int h=i==0 ? 1 : 5
         def pixels=bytes(w*h*4)
         def ptr p=pixels
         for j in range(w*h) { store32(p,i==1 ? 0xff8cdcaa : (j==0 ? 0xff000000 : 0xffffffff),j*4) }
         def view=gb.append_buffer(ctx,png.encode({"width":w,"height":h,"channels":4,"data":pixels}))
         def src=gb.push(doc,"images",{"mimeType":"image/png","bufferView":view})
         texture=gb.push(doc,"textures",{"source":src,"sampler":sampler})
      }
      def id=ids["Sample "+to_str(i)]
      doc["materials"][id]["pbrMetallicRoughness"]["baseColorTexture"]={"index":texture}
      for item in doc["meshes"] {
         def prim=item["primitives"][0]
         if prim["material"]!=id { continue }
         def attrs=dict_clone(prim["attributes"])
         if i==0 { attrs["TEXCOORD_0"]=gb.add_accessor(ctx,gb.pack_f32([0.5,0.5,0.5,0.5,0.5,0.5,0.5,0.5]),5126,"VEC2",4,{},{"target":34962}) }
         if i==2 {
            attrs["COLOR_0"]=gb.add_accessor(ctx,gb.pack_uint([255,80,40,255,255,80,40,255,255,80,40,255,255,80,40,255],1),5121,"VEC4",4,{"normalized":true},{"target":34962})
         }
         prim["attributes"]=attrs
      }
   }
}
