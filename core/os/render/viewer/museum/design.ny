;; Editable procedural Museum scene. Units are metres; Y is up.
;; Only the named stock GLBs are imported. All architecture and displays
;; are described here as instances of reusable native primitive meshes.
module core.os.render.viewer.museum.design(model_names,model_path,create)
use core
use core.math (clamp,min,max,sin,cos)
use core.math.parse.3d.gltf.primitives as mesh
use core.os.render.viewer.museum.lettering as lettering
use core.os.path as path
use core.os.render.viewer.museum.labs as labs
use core.os.render.viewer.museum.collection as collection
use core.os.render.viewer.museum.studies as studies
use core.os.render.viewer.museum.comparators as comparators
use core.os.render.viewer.museum.chamber as chamber
use core.os.render.viewer.museum.landscape as landscape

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

fn _place(dict r,str name,str shape,str finish,list pos,list size,list rotation=[],bool solid=false) {
   def obj=_object(name,shape,finish,pos,size)
   if rotation.len==4 { obj["rotation"]=rotation }
   if solid { obj["extras"]={"physics":"static","shape":"box"} }
   def list items=r["objects"]
   r["objects"]=items.append(obj)
}

fn _label(dict r,str text,list pos,f64 height,bool reverse=false) {
   def key="Sign / "+text
   def geo=r["geometry"]
   geo[key]=lettering.sign(text)
   def f64 unit=height/6.0
   _place(r,key,key,"letter",pos,[unit,unit,unit],reverse ? [0.0,1.0,0.0,0.0] : [])
}

fn _view(dict r,str name,list eye,list target,f64 fov) {
   def list cameras=r["cameras"]
   r["cameras"]=cameras.append(_camera(name,eye,target,fov))
}

;; Keep the rig and physics fixtures at metre scale. The broad central
;; avenue runs along X at Z=32. The two collection aisles flank the labs.
fn _slab(dict r,str name,str finish,f64 x,f64 z,f64 width,f64 depth) {
   _place(r,name,"box",finish,[x,0.0,z],[width,0.2,depth],[],true)
}

fn _courts(dict r) {
   def g=r["geometry"]
   g["grove"]=landscape.grove(true)
   g["trunks"]=landscape.grove(false)
   r["materials"]["cypress"]=_surface("Garden / Italian cypress",[0.078,0.132,0.083,1],0.94)
   r["materials"]["bark"]=_surface("Garden / Bark",[0.108,0.081,0.064,1],0.92)
   ;; Plant outside the island and the graded course. Draw every grove
   ;; with the same two meshes without expanding the editable hierarchy.
   for bed in [[-31,13,0.4],[-31,52,1.8],[-44,30,1.3],[14,61,1.1],
      [-9,61,2.1],[31,14,0.0],[34,49,1.7],[22,2,0.7],[-19,-6,2.8],[5,-12,1.4]] {
      def f64 a=float(bed[2])
      def q=[0.0,sin(a),0.0,cos(a)]
      def pos=[bed[0],-1.25,bed[1]]
      _place(r,"Garden / Crown","grove","cypress",pos,[1,1,1],q)
      _place(r,"Garden / Trunk","trunks","bark",pos,[1,1,1],q)
   }
   ;; Crossings at x = +/-11 stay open. Carry the two canopies on the
   ;; outer edges of the spine, with a continuous slot of sky between.
   for k in [-1.0,1.0] {
      def f64 side=float(k)
      def f64 z=32.0+side*3.59
      for x in [-22.64,-13.36,-8.64,8.64,13.36,22.64] {
         _place(r,"Loggia / Pier","box","concrete",[x,2.34,z],[0.42,4.48,0.58],[],true)
      }
      _place(r,"Loggia / Beam","box","concrete",[0,4.91,z],[46.9,0.66,0.70])
      _place(r,"Loggia / Eave","box","wall",[0,5.08,32.0+side*2.15],[46.9,0.32,2.18])
      _place(r,"Loggia / Light","box","cove",[0,4.91,32.0+side*2.98],[46.55,0.015,0.08])
   }
   for i in range(13) {
      _place(r,"Loggia / Baffle","box","stone",[float(i-6)*3.78,5.05,32.0],[0.14,0.38,2.12])
   }
}

fn _display_bay(dict r,str name,f64 z,f64 spacing) {
   def f64 span=min(3.96,spacing-0.44)
   _place(r,name+" / Reveal","box","concrete",[-26.79,1.94,z],[0.32,3.68,span],[],true)
   _place(r,name+" / Cornice","box","wall",[-25.51,3.91,z],[2.88,0.26,span])
   _place(r,name+" / Diffuser","box","cove",[-25.80,3.765,z],[1.22,0.021,span-0.28])
}

fn _island(dict r) {
   ;; Recess the dark footing below the cut limestone.
   ;; Contiguous slabs meet edge to edge, with no overlapping top faces.
   r["geometry"]["ridge"]=landscape.escarpment()
   _place(r,"Landscape / Limestone escarpment","ridge","limestone",[-3.55,0.0,29.0],[1.0,1.0,1.0])
   for block in [[0,32,54,48],[0,1,34,14],[-33,32,12,28],[29,32,4,14],[29,42,4,6]] {
      def f64 x=float(block[0]),z=float(block[1]),w=float(block[2]),d=float(block[3])
      _place(r,"Island / Footing","box","mineral",[x,-0.68,z],[w-0.58,0.6,d-0.58])
      _place(r,"Island / limestone","box","stone",[x,-0.27,z],[w,0.42,d],[],true)
   }
   _slab(r,"Foundation","floor",0.0,0.0,34.0,12.0)
   _slab(r,"East concourse","walkway",0.0,7.0,34.0,2.0)
   _slab(r,"Central promenade","walkway",0.0,32.0,50.0,8.0)
   _slab(r,"Forms / terrace","floor",-26.0,32.0,2.0,48.0)
   _slab(r,"Range / terrace","floor",-33.0,32.0,12.0,28.0)
   _slab(r,"Arrival / landing","floor",28.0,35.0,6.0,20.0)
   for side in [-1,1] {
      def f64 k=float(side)
      for z in [18.0,46.0] {
         _slab(r,"Crossing","walkway",11.0*k,float(z),4.0,20.0)
         _slab(r,"Park / Concrete terrace","floor",19.0*k,float(z),12.0,20.0)
      }
      _place(r,"Inset guide","box","bronze",[0.0,0.102,32.0+3.86*k],[49.94,0.004,0.025])
      _slab(r,"Park / Concrete terrace","floor",0.0,32.0+14.0*k,18.0,20.0)
   }
   ;; Entrance garden. Each open elliptical band is an editable sweep.
   _place(r,"Prism / Sculpture base","bevel","stone",[27.9,0.045,40.15],[3.25,0.38,8.64],[],true)
   def bands=[[3.10,0.38,-0.16,-91,199],[2.57,0.29,0.43,-75,225],[2.03,0.22,-0.61,-110,200]]
   for i in range(bands.len) {
      def band=bands[i]
      def f64 rad=float(band[0]),turn=0.7853981634+0.5*float(band[2])
      def str key="Prism / Bronze arc "+to_str(i+1)
      r["geometry"][key]=mesh.arc(rad,0.26,float(band[1]),float(band[3])*0.01745329252,float(band[4])*0.01745329252)
      _place(r,key,key,"bronze",[27.9,0.23+rad*0.77,40.15],[1.0,0.77,1.0],[0.0,sin(turn),0.0,cos(turn)])
   }
   _place(r,"Park / Museum marker","bevel","dark",[28.1,0.94,28.54],[4.12,1.68,0.25],[],true)
   _label(r,"Nytrix Museum",[28.1,1.0,28.678],0.23)
   _label(r,"Sculpture Park",[28.1,0.62,28.678],0.115)
}

;; +Z points towards the visitor in both rows. Rotate a complete study,
;; including its lamps and camera targets, around its display table.
fn _world(list p,f64 side,f64 x) list {
   [x-side*float(p[0]),p[1],32.0+side*(3.52-float(p[2]))]
}

fn _wing(dict r,int bay,f64 pitch,f64 aisle) {
   def f64 side=bay%2==0 ? 1.0 : -1.0
   def f64 x=float(1-(bay>>1))*pitch
   def ids=["A","B","C","D","E","F"]
   def titles=["Surface","Texture","Optics","Microstructure","Spectrum","Kinetics"]
   def str key="Wing "+to_str(ids[bay])
   def local={"objects":[],"lights":[],"cameras":[],"materials":r["materials"],"geometry":r["geometry"]}
   _place(local,key+" / Wall","box","concrete",[0.0,1.84,-14.53],[5.96,3.48,0.23],[],true)
   _place(local,key+" / Frieze","box","mineral",[0.0,2.78,-14.40],[5.47,0.72,0.06])
   _place(local,key+" / Hood","box","concrete",[0.0,3.58,-13.6],[6.18,0.34,2.10])
   _place(local,key+" / Slot","box","cove",[0.0,3.399,-13.83],[5.40,0.025,0.64])
   for k in [-1.0,1.0] {
      _place(local,key+" / Fin","box","concrete",[2.76*float(k),1.76,-13.72],[0.25,3.36,1.39],
         [0.0,0.0,0.042*float(k),0.999118],true)
   }
   _label(local,to_str(ids[bay])+"  "+to_str(titles[bay]),[0.0,2.61,-14.353],0.284)
   labs.populate(local,bay,aisle)
   _view(r,key,_world([4.13,6.25,1.07],side,x),_world([0.0,1.15,-7.76],side,x),51.0)
   for cam in local["cameras"] {
      def placed=_camera(cam["name"],_world(cam["eye"],side,x),_world(cam["target"],side,x),float(cam["fov"]))
      placed["pavilion"]=ids[bay]
      if cam.contains("expected") { placed["expected"]=cam["expected"] }
      def str section=cam.get("detail",false) ? "details" : "cameras"
      def list views=r[section]
      r[section]=views.append(placed)
   }
   for table in ["lights","objects"] {
      mut list out=r[table]
      for item in local[table] {
         item["translation"]=_world(item["translation"],side,x)
         if table=="objects" || item.get("type","")=="spot" {
            def q=item.get("rotation",[0.0,0.0,0.0,1.0])
            item["rotation"]=side<0.0 ? q : [q[2],q[3],0.0-float(q[0]),0.0-float(q[1])]
         }
         out=out.append(item)
      }
      r[table]=out
   }
}

fn _lightwell(dict r) {
   ;; Open clerestory and a deep reveal above the shared landing. Keep
   ;; the full width of both approaches clear for the capsule controller.
   _place(r,"Lightwell / North","box","concrete",[-11.2,4.35,-4.24],[6.76,8.5,0.32],[],true)
   _place(r,"Lightwell / West","box","concrete",[-14.28,4.35,-0.23],[0.60,8.5,7.7],[],true)
   _place(r,"Lightwell / East","box","concrete",[-8.12,3.55,-0.79],[0.39,6.9,6.35],[],true)
   _place(r,"Lightwell / Bridge","box","concrete",[-11.2,5.25,2.1],[6.1,0.55,2.7],[],true)
   _place(r,"Lightwell / Return","box","concrete",[-9.02,6.66,-1.7],[1.5,0.68,4.9],[],true)
   _place(r,"Lightwell / Spine","box","wall",[-10.93,0.92,1.23],[0.14,0.86,2.52],[0.17842,0.0,0.0,0.983955],true)
   _place(r,"Lightwell / Parapet","box","wall",[-10.93,1.315,-0.47],[0.14,0.68,0.94],[],true)
   ;; Thin fins shade the collection without closing the skylight.
   for i in range(12) {
      _place(r,"Gallery / Skylight rib","box","wall",[-7.65+1.91*float(i),4.3,1.05],[0.095,0.46,5.9])
   }
   for i in range(4) {
      _place(r,"Gallery / Skylight rail","box","wall",[2.85,4.3,-1.88+1.94*float(i)],[21.5,0.46,0.12])
   }
   _place(r,"Gallery / Fascia","box","concrete",[2.85,4.26,4.38],[21.5,0.64,0.8])
   _place(r,"Gallery / Cove","box","cove",[2.85,3.93,4.09],[21.46,0.024,0.16])
   for x in [-7.64,6.97,13.43] {
      _place(r,"Gallery / Pier","box","concrete",[x,2.04,4.38],[0.29,3.88,0.78],[],true)
   }
}

fn _calibration(dict r) {
   ;; Camera faces +Z. Swatches are linear reflectances converted from the
   ;; sRGB patch chart. Equal diameter probes share the same illumination.
   def m=r["materials"]
   def patches=[
      [0.171,0.084,0.058],[0.54,0.305,0.223],[0.122,0.194,0.337],[0.095,0.15,0.049],[0.235,0.216,0.44],[0.097,0.509,0.381],
      [0.8,0.212,0.026],[0.065,0.105,0.392],[0.578,0.059,0.087],[0.111,0.043,0.15],[0.337,0.503,0.048],[0.83,0.381,0.014],
      [0.038,0.05,0.287],[0.044,0.235,0.062],[0.456,0.025,0.038],[0.888,0.589,0.007],[0.533,0.059,0.275],[0.007,0.194,0.352],
      [0.896,0.896,0.888],[0.578,0.578,0.578],[0.352,0.352,0.352],[0.195,0.195,0.195],[0.09,0.09,0.09],[0.035,0.035,0.035]]
   _place(r,"Calibration / Frame","box","ink",[-0.41,1.04,-2.86],[2.25,1.53,0.10],[],true)
   for i in range(24) {
      def rgb=patches[i]
      def key="Patch "+to_str(i+1)
      m[key]=_surface(key,[rgb[0],rgb[1],rgb[2],1.0],0.93)
      _place(r,key,"box",key,[0.49-0.36*float(i%6),1.58-0.36*float(i-i%6)/6.0,-2.919],[0.329,0.329,0.021])
   }
   def probes=["chrome","white","grey","ink"]
   for i in range(4) {
      def f64 x=4.57-0.96*float(i)
      _place(r,"Calibration / Stem","cylinder","brushed",[x,0.32,-2.96],[0.08,0.44,0.08])
      _place(r,"Calibration / Foot","cylinder","brushed",[x,0.12,-2.96],[0.25,0.04,0.25])
      _place(r,"Calibration / "+probes[i],"sphere",probes[i],[x,0.86,-2.96],[0.69,0.69,0.69])
   }
   _place(r,"Calibration / Back","box","concrete",[1.5,2.05,-2.08],[9.2,3.9,0.15])
   ;; Continue the optics counter on the sheltered face of the contact lab.
   _place(r,"Optics / Counter","bevel","stone",[10.35,0.48,-2.92],[5.81,0.76,1.44],[],true)
   for j in range(6) {
      _place(r,"Optics / Sample","sphere",j%2==0 ? "glass" : "flint",
         [10.35+(float(j)-2.5)*0.81,1.22,-2.92],[0.72,0.72,0.72])
   }
}

fn _workshop(dict r) {
   def centers=[-5.0,1.55,10.35]
   def widths=[5.85,6.8,6.45]
   def names=["Surface","Motion","Contacts"]
   for i in range(3) {
      def f64 x=float(centers[i])
      def f64 w=float(widths[i])
      def str name=to_str(names[i])
      _place(r,name+" / Backdrop","box","mineral",[x,2.06,-1.89],[w,3.92,0.22],[],true)
      _place(r,name+" / Lintel","box","stone",[x,4.045,-1.89],[w,0.05,0.24])
      _label(r,name,[x,3.32,-1.76],0.215)
      if i==0 {
         _place(r,"Sample wall","box","concrete",[x,1.54,-1.69],[w,2.88,0.18],[],true)
         def finishes=["chrome","coat","fabric","brushed","film","copper","glass","stone"]
         for j in range(8) {
            def f64 u=x+(float(j)-3.5)*0.698
            _place(r,"Sample / Reveal","cylinder","ink",[u,1.58,-1.586],[0.61,0.04,0.61],[0.70710678,0,0,0.70710678])
            _place(r,"Sample / "+finishes[j],"sphere",finishes[j],[u,1.58,-1.536],[0.52,0.52,0.52])
         }
      } elif i==1 {
         _place(r,name+" / Stage","cylinder","stone",[x,0.18,0.0],[2.65,0.16,2.65],[],true)
         def list stations=r["rigs"]
         r["rigs"]=stations.append({"variant":"motion","position":[x,0.26,0.0]})
      }
   }
   _place(r,"Silhouette / Backdrop","box","walkway",[13.84,1.66,3.0],[0.22,3.12,5.0],[],true)
   _place(r,"Silhouette / Dais","box","stone",[12.0,0.18,3.0],[2.0,0.16,2.0],[],true)
   _place(r,"Silhouette / Vessel","flask","brushed",[12.0,0.26,3.0],[3.17,3.17,3.17])
   _lightwell(r)
   _calibration(r)
   chamber.populate(r,0.10)
}

fn _collision_pair(dict r) {
   ;; The same sphere falls on a closed convex pyramid and a hollow bowl.
   def g=r["geometry"]
   g["pyramid"]=mesh.revolve([[0,0],[0.93,0],[0,0.66]],4)
   g["receiver"]=mesh.revolve([[0,0],[0.68,0],[0.80,0.075],[0.90,0.34],[0.94,0.47],
         [0.96,0.49],[0.91,0.50],[0.86,0.45],[0.74,0.27],[0.57,0.13],[0.36,0.085],[0,0.085]],64,true)
   for i in range(2) {
      def f64 z=24.55+3.44*float(i)
      def str key=i==0 ? "Convex" : "Concave"
      _place(r,key+" / Base","bevel","stone",[-30.67,0.19,z],[2.52,0.18,2.8],[],true)
      _place(r,key+" / Profile",i==0 ? "pyramid" : "receiver",i==0 ? "bronze" : "mineral",
         [-30.67,0.28,z],[1,1,1])
      def list objects=r["objects"]
      r["objects"]=objects.append(_object(key+" / Contact sphere","sphere","wall",
            [-30.67,1.82,z+(i==0 ? -0.30 : 0.0)],[0.4,0.4,0.4],
            {"physics":{"mode":1,"shape":"sphere","mass":0.65,"friction":0.62,"bounce":0.025}}))
   }
}

fn _hill(dict r) {
   ;; The path starts flush with the workshop. Each level terrace gives a
   ;; clean transition between grades for walking, grounding and slope tests.
   def f64 x= -5.66
   mut f64 y=0.1,z= -6.0
   r["geometry"]["grade"]=mesh.extrude([[0,0],[1,0],[0,4]],3.2)
   for i in range(3) {
      def f64 rise=i==0 ? 0.35 : i==1 ? 0.8 : 1.4
      def str key="Climb / Grade "+to_str(i+1)
      _place(r,key,"grade","walkway",[x,y,z-4.0],[rise,1.0,1.0],[0.0,0.0,0.70710678,0.70710678])
      _place(r,key+" / Footing","box","mineral",[x,(y-1.0)*0.5,z-2.0],[3.2,y+1.0,4.0],[],true)
      y+=rise
      def f64 length=i==2 ? 3.6 : 1.2
      _place(r,key+" / Landing","box","stone",[x,(y-1.0)*0.5,z-4.0-length*0.5],[3.2,1.0+y,length],[],true)
      for side in [-1.0,1.0] {
         _place(r,key+" / Datum","box","bronze",[x+1.51*float(side),y+0.21,z-4.14],[0.07,0.42,0.07])
      }
      z-=4.0+length
   }
   _place(r,"Climb / Horizon","box","concrete",[x,y+0.35,z+0.1],[3.2,0.7,0.2],[],true)
}

fn _range(dict r) {
   _place(r,"Range / Legend wall","box","wall",[-38.61,1.58,32.0],[0.24,2.96,25.5],[],true)
   _place(r,"Range / Upper reveal","box","dark",[-38.46,2.73,32.0],[0.07,0.045,18.68])
   _place(r,"Range / Orrery base","bevel","walkway",[-35.84,0.23,25.5],[3.46,0.26,3.46],[],true)
   r["parents"]={"Orrery / Sun":"Orrery / Tilt","Orrery / Solar path":"Orrery / Tilt",
      "Orrery / Planet":"Orrery / Solar path","Orrery / Lunar path":"Orrery / Solar path",
      "Orrery / Moon":"Orrery / Lunar path"}
   r["geometry"]["orbit"]=mesh.torus(0.91,0.013,72,8)
   r["geometry"]["satellite"]=mesh.torus(0.355,0.009,48,8)
   _place(r,"Orrery / Tilt","group","bronze",[-35.84,1.79,25.5],[1,1,1],[-0.182236,0.0,0.0,0.983255])
   _place(r,"Orrery / Sun","sphere","brushed",[0,0,0],[0.84,0.84,0.84])
   _place(r,"Orrery / Solar path","orbit","copper",[0,0,0],[1,1,1])
   _place(r,"Orrery / Planet","sphere","coat",[0.91,0,0],[0.38,0.38,0.38])
   _place(r,"Orrery / Lunar path","satellite","dark",[0.91,0,0],[1,1,1])
   _place(r,"Orrery / Moon","sphere","wall",[0.355,0,0],[0.17,0.17,0.17])
   _place(r,"Orrery / Spindle","cylinder","bronze",[-35.84,0.95,25.5],[0.044,1.18,0.044])
   _collision_pair(r)
   _hill(r)
   _place(r,"Range / Prism bed","bevel","stone",[-35.84,0.23,32.0],[3.46,0.26,3.46],[],true)
   for j in range(7) {
      def f64 a=6.28318530718*float(j)/7.0
      def f64 h=1.65+0.65*cos(a)
      _place(r,"Prism Court / Spire","prism",j%2==0 ? "film" : "glass",
         [-35.84+0.81*cos(a),0.36+h*0.5,32.0+0.81*sin(a)],[0.55,h,0.55],[0.0,sin(a*0.5),0.0,cos(a*0.5)])
   }
   for j in range(2) {
      def f64 z=37.0+float(j)*2.1
      _place(r,"Range / Incline","box","walkway",[-35.84,0.83,z],[3.6,0.15,1.53],[0.0,0.0,-0.184,0.982926],true)
      _place(r,"Range / Stop","box","dark",[-33.3,0.66,z],[0.13,1.12,1.53],[],true)
      def obj=_object("Range / Slider","box",j==0 ? "copper" : "stone",[-36.74,1.59,z],[0.58,0.58,0.58],
         {"physics":{"mode":1,"shape":"box","mass":1.0,"friction":j==0 ? 0.02 : 0.94}})
      obj["rotation"]=[0.0,0.0,-0.184,0.982926]
      def list items=r["objects"]
      r["objects"]=items.append(obj)
   }
}

fn _cascade(dict r) {
   _place(r,"Cascade / Shelf","bevel","mineral",[-31.12,0.28,39.18],[1.78,0.36,5.03],[],true)
   for i in range(10) {
      def tile=_object("Cascade / Tile "+to_str(i+1),"box",i==0 || i==9 ? "copper" : i%2==0 ? "wall" : "mineral",
         [-31.12,1.0,37.42+0.30*float(i)],[0.58,1.08,0.10],
         {"test":"edgePivot","delaySeconds":0.50+float(i)*0.14})
      def list items=r["objects"]
      r["objects"]=items.append(tile)
   }
   _view(r,"Cascade",[-27.45,2.66,41.65],[-31.12,0.86,39.17],46.0)
   _view(r,"Dynamics court",[-27.3,6.54,32.50],[-35.58,0.98,32.5],67.0)
}

fn create(dict options={}) dict {
   "Return an editable island, in metres. Only the eight exhibits need external assets."
   def f64 spacing=clamp(float(options.get("spacing",5.65)),3.6,6.15)
   def f64 aisle=clamp(float(options.get("aisle",5.2)),4.9,5.75)
   def f64 pedestal=clamp(float(options.get("pedestal_height",0.72)),0.2,1.2)
   def f64 model_size=clamp(float(options.get("exhibit_size",1.56)),0.5,2.1)
   def f64 pitch=17.85
   def dict materials={
      "floor":_surface("Porcelain / warm mineral",[0.64,0.62,0.58,1.0],0.85),
      "walkway":_surface("Promenade / ground limestone",[0.49,0.47,0.43,1.0],0.89),
      "stone":_surface("Plinth / pale limestone",[0.69,0.65,0.57,1.0],0.63),
      "wall":_surface("Architecture / warm white",[0.79,0.82,0.81,1.0],0.82),
      "dark":_surface("Structure / graphite",[0.045,0.065,0.075,1.0],0.39,0.38),
      "copper":_surface("Anodized copper",[0.75,0.25,0.11,1.0],0.26,0.78),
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
   materials["concrete"]=_surface("Board formed concrete",[0.64,0.62,0.58,1.0],0.87)
   materials["cove"]=_surface("Opal glass",[0.94,0.91,0.84,1.0],0.56)
   materials["cove"]["emissiveFactor"]=[1.0,0.94,0.82]
   materials["white"]=_surface("White / 90 percent",[0.9,0.9,0.9,1.0],0.61)
   materials["grey"]=_surface("Grey / 18 percent",[0.18,0.18,0.18,1.0],0.61)
   materials["ink"]=_surface("Carbon / 2 percent",[0.02,0.02,0.02,1.0],0.56)
   materials["mineral"]=_surface("Gallery / honed slate",[0.19,0.25,0.26,1.0],0.86)
   materials["limestone"]=_surface("Landscape / Weathered limestone",[0.46,0.43,0.37,1.0],0.96)
   materials["bronze"]=_surface("Prism / Satin bronze",[0.47,0.21,0.092,1.0],0.32,0.82)
   materials["letter"]=_surface("Wayfinding / ivory",[0.98,0.94,0.81,1.0],0.42)
   materials["letter"]["emissiveFactor"]=[0.35,0.29,0.19]
   def dict r={"name":"Museum","version":3,"materials":materials,"objects":[],"exhibits":[],"rigs":[],"cameras":[],"details":[],"geometry":{},
      "lights":[{"name":"Sun / south west","type":"directional","color":[1.0,0.945,0.84],"intensity":3.4,
            "rotation":[-0.46194,-0.331414,-0.191342,0.800103]}]}
   if options.get("chamber",false) {
      r["chamber"]=true
      r["rigs"]=[{"variant":"motion","position":[0.0,0.0,0.0]}]
      _place(r,"Foundation","box","floor",[0.0,-0.17,0.1],[28.0,0.34,11.0],[],true)
      _place(r,"Fixture / Wall","box","mineral",[10.35,1.96,-1.89],[6.45,3.92,0.22],[],true)
      chamber.populate(r,0.0)
      _view(r,"Contacts",[10.42,2.0,4.96],[10.35,1.25,-0.65],43.0)
      _view(r,"Traversal",[-10.8,2.4,6.0],[-11.0,0.6,0.0],53.0)
      _view(r,"Motion Lab",[0.36,1.36,3.1],[0.0,1.17,0.0],43.0)
      return r
   }
   _view(r,"Museum Overlook",[58.0,51.5,57.0],[-2.2,0.5,27.0],50.0)
   _view(r,"Museum Entry",[24.65,2.2,32.0],[-18.0,1.39,32.0],54.0)
   _view(r,"Museum / East concourse",[-12.0,2.2,6.7],[0.3,1.25,1.7],56.0)
   _view(r,"Museum / Materials laboratory",[-5.0,1.74,3.08],[-5.0,1.78,-1.55],49.0)
   _island(r)
   _courts(r)
   def list names=model_names()
   def list angles=[0.22,-0.40,-0.85,1.3,-0.38,0.24,-0.31,0.34]
   for i in range(names.len) {
      def str name=to_str(names[i])
      def f64 z=32.0+(float(i)-3.5)*spacing
      def f64 y=0.1+pedestal
      def list turn=[0.0,0.707106781,0.0,0.707106781]
      _display_bay(r,name,z,spacing)
      _place(r,name+" / Basalt","bevel","dark",[-25.46,y*0.5+0.01,z],[1.91,pedestal-0.08,2.55],[],true)
      _place(r,name+" / Mount","bevel","stone",[-25.46,y-0.04,z],[1.75,0.08,2.38])
      def str key="Sign / "+name
      r["geometry"][key]=lettering.sign(name)
      _place(r,key,key,"letter",[-24.49,0.1+pedestal*0.34,z],[0.022,0.022,0.022],turn)
      def list exhibits=r["exhibits"]
      def f64 yaw=float(angles[i])
      r["exhibits"]=exhibits.append({"name":name,"asset":name+".glb","position":[-25.46,y,z],
            "size":model_size,"yaw":1.570796327+yaw})
      _view(r,name+" / Exhibit",[-22.54,y+1.02,z+(i==0 || i==7 ? -0.44 : 0.44)],[-25.46,y+model_size*0.24,z],54.5)
   }
   for bay in range(6) { _wing(r,bay,pitch,aisle) }
   _range(r)
   _workshop(r)
   _view(r,"Orrery",[-33.11,2.8,27.2],[-35.84,1.73,25.5],45.0)
   _view(r,"Prism Court",[37.2,3.8,45.8],[27.9,2.51,40.15],36.0)
   _view(r,"Rebound gauges",[-pitch+0.955,1.91,25.89],[-pitch+0.955,1.74,23.30],43.0)
   _view(r,"Layered promenade",[22.5,1.54,28.9],[-21.0,1.56,28.9],53.0)
   _view(r,"Classic Forms",[-3.5,10.36,32.0],[-25.46,1.0,32.0],63.0)
   _view(r,"Museum / Campus",[49.5,49.5,2.0],[0.25,0.0,26.0],53.0)
   _view(r,"Museum / From the lab",[2.35,1.64,4.0],[-14.5,1.6,20.0],51.0)
   _view(r,"Museum / Silhouette",[8.93,1.48,3.0],[12.0,1.35,3.0],47.0)
   _view(r,"Friction ramps",[-32.15,2.75,38.0],[-35.84,0.97,38.0],54.0)
   _view(r,"Museum / South terrace",[30.3,1.62,33.31],[27.5,1.03,28.54],52.0)
   _view(r,"Motion Lab",[1.91,1.36,3.1],[1.55,1.17,0.0],43.0)
   _view(r,"Motion / Portrait",[2.28,1.64,1.35],[1.55,1.62,0.0],35.0)
   def list gallery=r["cameras"]
   r["cameras"]=gallery.extend(r["details"])
   _cascade(r)
   _view(r,"Optical Balls / Ior & Transmission",[10.35,1.57,-6.76],[10.35,1.23,-2.9],50.0)
   _view(r,"Skin and morph study",[-pitch-0.92,1.78,25.52],[-pitch-0.92,1.56,23.30],49.0)
   _view(r,"Cam_07_Park_Walk",[11.0,1.68,6.6],[11.0,1.32,32.0],54.0)
   _view(r,"Contacts",[10.0,1.91,3.54],[10.32,1.67,-0.65],57.0)
   _view(r,"Daylight stair",[-12.36,1.32,4.88],[-11.19,2.66,-1.33],69.0)
   _view(r,"Reflectance chart",[1.67,1.56,-8.25],[1.67,1.08,-2.91],44.0)
   _view(r,"Material library",[-1.88,1.62,0.07],[-5.33,1.56,-1.42],49.0)
   _view(r,"Skylight gallery",[-7.24,1.72,2.85],[8.8,1.66,0.08],61.0)
   _view(r,"Convex and concave",[-26.96,2.22,26.27],[-30.67,0.98,26.27],57.0)
   _view(r,"Hill climb",[-5.66,1.6,-4.75],[-5.66,1.97,-16.0],51.0)
   _view(r,"Ridge outlook",[-5.66,4.29,-22.54],[0.0,1.8,7.0],52.0)
   collection.populate(r)
   comparators.populate(r)
   studies.populate(r)
   _view(r,"Promenade / Shadow intervals",[16.6,1.53,30.18],[-7.0,2.1,32.35],58.0)
   _view(r,"Forms / Oblique light",[-22.28,1.60,9.17],[-25.12,1.66,17.92],54.0)
   _view(r,"Garden / Bronze and cypress",[24.43,1.71,34.35],[28.2,2.54,40.5],55.0)
   _view(r,"Stair / Formwork",[-11.55,2.15,0.12],[-13.94,3.98,-3.15],56.0)
   r
}
