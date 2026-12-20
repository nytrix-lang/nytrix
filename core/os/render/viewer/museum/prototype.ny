;; Port of Prism prototype.py. Face projections share an origin in metres,
;; including the rotated inclines. Only UVs change, never collision vertices.
module core.os.render.viewer.museum.prototype(prepare,bind)
use core
use core.math (abs)
use core.str as str
use core.os (file_read)
use core.os.path as path
use core.math.parse.3d.gltf.primitives as mesh
use core.math.parse.3d.gltf.builder as gb

def finishes=[
   ["light_dotted","Porcelain",0.76,0.74,0.70,2.0],
   ["light_large","Workshop",0.88,0.86,0.81,2.0],
   ["dark_large","Promenade",0.98,0.95,0.89,2.0],
   ["dark_dotted","Blueprint",0.85,0.91,0.94,2.0],
   ["dark_small","Traction",0.97,0.94,0.89,1.6],
   ["light_small","Ochre",0.83,0.43,0.16,0.92],
   ["light_small","Sage",0.26,0.49,0.40,0.92]
]

fn _style(str name) int {
   if name=="Foundation" { return 1 }
   if name=="Central promenade" || name=="Crossing" || name=="East concourse" { return 2 }
   if name=="Park / Concrete terrace" || str.endswith(name," / terrace") || name=="Arrival / landing" { return 0 }
   if str.endswith(name," / Backdrop") || name=="Fixture / Wall" { return 3 }
   if name=="Landing" || name=="Accessible ramp" || str.startswith(name,"Step ") ||
   name=="Range / Incline" || (str.startswith(name,"Climb / Grade") && !str.endswith(name," / Footing")) {
      if !str.endswith(name," / Datum") { return 4 }
   }
   if str.startswith(name,"Stack ") { return str.endswith(name,"0") || str.endswith(name,"2") ? 5 : 6 }
   -1
}

fn _project(dict geo,dict item,f64 repeat,bool local) list {
   def list p=geo["positions"],n=geo["normals"]
   def list offset=local ? [0.0,0.0,0.0] : item["translation"]
   def list scale=item["scale"]
   ;; These pieces rotate only around Z, including the 90 degree wedge.
   def q=item.get("rotation",[0,0,0,1])
   def f64 c=1.0-2.0*float(q[2])*float(q[2])
   def f64 s=2.0*float(q[2])*float(q[3])
   mut list uv=[]
   ;; REPEAT accepts signed coordinates. Keep the same world origin across
   ;; adjoining meshes and avoid converting floor() integers back into UVs.
   mut int i=0
   while i<p.len {
      def f64 x=float(p[i])*float(scale[0]),y=float(p[i+1])*float(scale[1])
      def f64 xx=c*x-s*y+float(offset[0]),yy=s*x+c*y+float(offset[1])
      def f64 zz=float(p[i+2])*float(scale[2])+float(offset[2])
      def f64 a=float(n[i])/float(scale[0]),b=float(n[i+1])/float(scale[1])
      def f64 nx=abs(c*a-s*b),ny=abs(s*a+c*b),nz=abs(float(n[i+2])/float(scale[2]))
      def f64 u=(nx>ny && nx>nz ? -zz : xx)/repeat
      def f64 v=(ny>=nx && ny>nz ? zz : -yy)/repeat
      uv=uv.append(u).append(v)
      i+=3
   }
   uv
}

fn prepare(dict r) {
   def materials=r["materials"]
   def geometry=r["geometry"]
   def shapes={}
   mut int index=0
   for item in r["objects"] {
      def int style=_style(item["name"])
      ;; Board forms repeat every 2.4 metres. Keep the end grain and
      ;; tie holes at the same scale on a pier, a short reveal or a wall.
      if item.get("material","")=="concrete" && item["primitive"]=="box" {
         def str key="Form / "+to_str(index)
         def geo=mesh.geometry("box")
         geo["uv"]=_project(geo,item,2.4,false)
         geometry[key]=geo
         item["primitive"]=key
         index+=1
         continue
      }
      if style<0 { continue }
      def row=finishes[style]
      def str key="Prototype / "+row[1]
      if !materials.contains(key) {
         materials[key]={"name":key,"pbrMetallicRoughness":{"baseColorFactor":[row[2],row[3],row[4],1.0],
               "metallicFactor":0.0,"roughnessFactor":0.82}}
      }
      def str kind=item["primitive"]
      if !shapes.contains(kind) { shapes[kind]=geometry.contains(kind) ? geometry[kind] : mesh.geometry(kind) }
      def str shape=style>=5 ? "Grid / Stack" : "Grid / "+to_str(index)
      if !geometry.contains(shape) {
         def geo=dict_clone(shapes[kind])
         geo["uv"]=_project(geo,item,float(row[5]),style>=5)
         geometry[shape]=geo
      }
      item["primitive"]=shape
      item["material"]=key
      index+=1
   }
}

fn bind(dict ctx,dict ids) bool {
   def doc=gb.json_doc(ctx)
   def sampler=gb.push(doc,"samplers",{"magFilter":9729,"minFilter":9987,"wrapS":10497,"wrapT":10497})
   def textures={}
   for row in finishes {
      def str key="Prototype / "+row[1]
      if !ids.contains(key) { continue }
      def str name="prototype_grid_"+row[0]
      if !textures.contains(name) {
         def raw=file_read(path.resolve_repo_asset("etc/assets/images/prototype/"+name+".png"))
         if is_err(raw) { return false }
         def int view=gb.append_buffer(ctx,unwrap(raw))
         if view<0 { return false }
         def int image=gb.push(doc,"images",{"name":name,"mimeType":"image/png","bufferView":view})
         textures[name]=gb.push(doc,"textures",{"name":name,"source":image,"sampler":sampler})
      }
      doc["materials"][ids[key]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":textures[name]}
   }
   true
}
