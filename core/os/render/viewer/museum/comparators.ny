;; Back faces of the north galleries. The reference row, optical targets and
;; metered lights are independent of time except for the UV pointer test.
module core.os.render.viewer.museum.comparators(populate,finish)
use core
use core.math (pow)
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.img.png as png
use core.os.render.viewer.geometry.lettering as lettering

def codes=[24,64,96,128,176,224]
def _fill_name="Motion / Pointer-driven fill"

fn _piece(dict r,str name,str shape,str finish,list pos,list size,bool solid=false) {
   def item={"name":name,"primitive":shape,"material":finish,"translation":pos,"scale":size}
   if solid { item["extras"]={"physics":"static","shape":"box"} }
   def list items=r["objects"]
   r["objects"]=items.append(item)
}

fn _material(dict r,str name,list color,dict ext) {
   r["materials"][name]={"name":name,"extensions":ext,"pbrMetallicRoughness":{
         "baseColorFactor":color,"metallicFactor":0.0,"roughnessFactor":0.19}}
}

fn _transfer(dict r,f64 x,f64 z) {
   ;; IEC sRGB. All six codes are above the linear toe.
   for i in range(codes.len) {
      def f64 v=pow((float(codes[i])/255.0+0.055)/1.055,2.4)
      def str key="Linear "+to_str(codes[i])
      _material(r,key,[v,v,v,1.0],{"KHR_materials_unlit":{}})
      _piece(r,key,"uvSquare",key,[x+0.50*(float(i)-2.5),1.85,z],[0.50,0.50,1.0])
   }
   _material(r,"sRGB strip",[1,1,1,1],{"KHR_materials_unlit":{}})
   _piece(r,"sRGB strip","uvSquare","sRGB strip",[x,1.35,z],[3.0,0.50,1.0])
}

fn _optical(dict r,f64 x,f64 z,bool archive) {
   _piece(r,"Slit target","ruler","ruling",[x,1.59,z-0.37],[3.28,1.27,1.0])
   for i in range(archive ? 4 : 2) {
      def str key=(archive ? "Archive " : "Atlas ")+to_str(i)
      def ext={}
      if archive && i==1 {
         ext["KHR_materials_diffuse_transmission"]={"diffuseTransmissionFactor":0.88}
      } elif !archive || i>1 {
         ext["KHR_materials_transmission"]={"transmissionFactor":1.0}
         ext["KHR_materials_ior"]={"ior":1.46}
         if archive || i==0 {
            ext["KHR_materials_volume"]={"thicknessFactor":archive ? 0.62 : 1.0,
               "attenuationDistance":0.49,"attenuationColor":[0.19,0.70,0.76]}
         }
         if archive && i==3 { ext["KHR_materials_dispersion"]={"dispersion":0.67} }
      } else { ext["KHR_materials_specular"]={"specularFactor":1.0} }
      _material(r,key,[0.95,0.88,0.73,1.0],ext)
      def f64 u=archive ? (float(i)-1.5)*0.82 : (float(i)-0.5)*1.57
      _piece(r,key,archive ? "sphere" : "box",key,[x+u,1.58,z],archive ? [0.71,1.07,0.65] : [1.50,1.11,0.09])
   }
}

fn _emitters(dict r,f64 x,f64 z) {
   for i in range(3) {
      def f64 u=x+float(i-1)*0.97
      def f64 watts=i==0 ? 14.0 : i==1 ? 38.0 : 74.0
      def str name="Emitter "+to_str(int(watts))+" W"
      _piece(r,name+" / Case","bevel","dark",[u,1.13,z],[0.49,0.28,0.56])
      _piece(r,name+" / Slot","box","cove",[u,1.277,z],[0.092,0.016,0.42])
      _piece(r,name+" / Screen","box","wall",[u,1.68,z-0.33],[0.81,1.35,0.035])
      def list lights=r["lights"]
      r["lights"]=lights.append({"name":name,"type":"point","color":[1.0,0.78,0.55],
            "translation":[u,1.39,z],"intensity":watts/12.566370614,"range":0.94})
   }
}

fn populate(dict r) {
   def names=["Color transfer","Thickness Atlas / Thin Wall","Transmission archive","Pointer / UV & Material Factors","Point emitter slots"]
   def captions=["TRANSFER","THICKNESS","TRANSMISSION","POINTER","EMITTERS"]
   def checks=["Linear factors above should match the sRGB texels below.",
      "Only the left pane has a thickness gradient. The right pane is thin.",
      "Read left to right. Opaque, diffuse transmission, volume and dispersion.",
      "Play Radiance. Compare the moving right tile, luminous strip and fill against the left reference.",
      "Compare the three warm light pools from the weakest to the strongest."]
   for i in range(names.len) {
      def f64 x=float([17.85,5.3,0.0,-5.3,-17.85][i])
      def f64 z=i%2==0 ? 50.63 : 52.38
      def str key=names[i]
      _piece(r,key+" / Panel","box","mineral",[x,1.57,z-0.413],[3.66,2.94,0.069],true)
      _piece(r,key+" / Base","bevel","wall",[x,0.54,z],[3.66,0.88,0.87],true)
      _piece(r,key+" / Edge","box","dark",[x,0.97,z],[3.68,0.04,0.91])
      def str sign="Legend / "+captions[i]
      r["geometry"][sign]=lettering.sign(captions[i])
      _piece(r,sign,sign,"letter",[x,2.51,z-0.37],[0.025,0.025,0.025])
      def cam={"name":key,"eye":[x,1.76,z+3.26],"target":[x,1.76,z],"fov":43.0,"expected":checks[i]}
      if i==0 { cam["ortho"]=1.32 }
      if i==2 { cam["infinite"]=true }
      def list views=r["cameras"]
      r["cameras"]=views.append(cam)
      if i==0 { _transfer(r,x,z) }
      elif i==1 || i==2 { _optical(r,x,z,i==2) }
      elif i==3 {
         for j in range(2) {
            def name=j==0 ? "UV reference" : "UV moving"
            _material(r,name,[1,1,1,1],{})
            _piece(r,name,"uvChart",name,[x+float(j)*1.59-0.795,1.61,z],[1.51,1.20,1.0])
         }
         _material(r,"Pulse",[0.08,0.12,0.03,1],{"KHR_materials_emissive_strength":{"emissiveStrength":1.7}})
         r["materials"]["Pulse"]["emissiveFactor"]=[0.6,0.9,0.3]
         _piece(r,"Motion / Pointer-driven radiance","box","Pulse",[x+0.795,1.024,z+0.06],[1.52,0.043,0.10])
      } else { _emitters(r,x,z) }
   }
   def list lights=r["lights"]
   r["lights"]=lights.append({"name":_fill_name,"type":"point","color":[0.65,0.91,0.33],
         "translation":[-4.505,1.81,53.01],"intensity":0.9,"range":1.26})
}

fn _strip(dict ctx,bool gray) int {
   def int w=gray ? codes.len : 128
   def pixels=bytes(w*4)
   def ptr p=pixels
   for i in range(w) {
      def int rgb=gray ? int(codes[i])*0x010101 : (15+i*240/127)<<8
      store32(p,0xff000000|rgb,i*4)
   }
   def image=png.encode({"width":w,"height":1,"channels":4,"data":pixels})
   if !image || image.len==0 { return -1 }
   def doc=gb.json_doc(ctx)
   def filter=gray ? 9728 : 9729
   def sampler=gb.push(doc,"samplers",{"magFilter":filter,"minFilter":filter,"wrapS":33071,"wrapT":33071})
   def view=gb.append_buffer(ctx,image)
   def source=gb.push(doc,"images",{"mimeType":"image/png","bufferView":view})
   gb.push(doc,"textures",{"source":source,"sampler":sampler})
}

fn finish(dict ctx,dict ids,int tile,int time,int color,list lights) bool {
   def doc=gb.json_doc(ctx)
   def mats=doc["materials"]
   ;; Other rooms may append lights after this study is authored.
   mut int fill_slot=-1
   for i in range(lights.len) {
      if lights[i].get("name","")==_fill_name { fill_slot=i break }
   }
   if fill_slot<0 { return false }
   def gray=_strip(ctx,true),depth=_strip(ctx,false)
   if gray<0 || depth<0 { return false }
   mats[ids["sRGB strip"]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":gray}
   mats[ids["Atlas 0"]]["extensions"]["KHR_materials_volume"]["thicknessTexture"]={"index":depth}
   def id=ids["UV moving"]
   mats[ids["UV reference"]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":tile}
   mats[id]["pbrMetallicRoughness"]["baseColorTexture"]={"index":tile,"extensions":{"KHR_texture_transform":{"offset":[0.0,0.0]}}}
   def offset=gb.add_accessor(ctx,gb.pack_f32([0,0,0.25,0,0.5,0,0.75,0,1,0]),5126,"VEC2",5)
   def base="/materials/"+to_str(id)+"/pbrMetallicRoughness/"
   def pulse="/materials/"+to_str(ids["Pulse"])+"/"
   def rough=gb.add_accessor(ctx,gb.pack_f32([0.19,0.85,0.08,0.44,0.19]),5126,"SCALAR",5)
   def factor=gb.add_accessor(ctx,gb.pack_f32([0.6,0.9,0.3, 0.94,0.54,0.16, 0.2,0.47,0.97, 0.54,0.74,0.39, 0.6,0.9,0.3]),5126,"VEC3",5)
   def power=gb.add_accessor(ctx,gb.pack_f32([1.7,9,0.35,1.7,1.7]),5126,"SCALAR",5)
   def fill=gb.add_accessor(ctx,gb.pack_f32([0.9,1.8,0.3,0.9,0.9]),5126,"SCALAR",5)
   def clip={"name":"Motion / Pointer radiance and fill","samplers":[],"channels":[]}
   for pair in [[offset,base+"baseColorTexture/extensions/KHR_texture_transform/offset"],[color,base+"baseColorFactor"],
      [rough,base+"roughnessFactor"],[factor,pulse+"emissiveFactor"],
      [power,pulse+"extensions/KHR_materials_emissive_strength/emissiveStrength"],
      [fill,"/extensions/KHR_lights_punctual/lights/"+to_str(fill_slot)+"/intensity"]] {
      def s=gb.push(clip,"samplers",{"input":time,"output":pair[0]})
      _=gb.push(clip,"channels",{"sampler":s,"target":{"path":"pointer",
               "extensions":{"KHR_animation_pointer":{"pointer":pair[1]}}}})
   }
   _=gb.push(doc,"animations",clip)
   true
}
