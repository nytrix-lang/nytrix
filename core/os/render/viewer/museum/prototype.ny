;; Port of Prism prototype.py. Face projections share an origin in metres,
;; including the rotated inclines. Only UVs change, never collision vertices.
module core.os.render.viewer.museum.prototype(prepare,bind)
use core
use core.math (abs,sqrt)
use core.os.render.viewer.geometry.vector as vec
use core.str as str
use core.os.render.viewer.texture.prototype as grid
use core.math.parse.3d.gltf.primitives as mesh
use core.math.parse.3d.gltf.builder as gb
use core.common as cmn

def finishes=[
   ["light_dotted","Porcelain",0.66,0.64,0.60,2.0],
   ["light_large","Workshop",0.88,0.86,0.81,2.0],
   ["dark_large","Promenade",0.98,0.95,0.89,2.0],
   ["dark_dotted","Blueprint",0.85,0.91,0.94,2.0],
   ["dark_small","Traction",0.97,0.94,0.89,2.0],
   ["light_small","Ochre",0.83,0.43,0.16,0.92],
   ["light_small","Sage",0.26,0.49,0.40,0.92]
]

fn _style(str name) int {
   ;; The compact hall (design.ny NY_MUSEUM_COMPACT) lays one light floor
   ;; everywhere except the visitor route: concourse, crossings and central
   ;; promenade keep the dark finish so the way round reads at a glance.
   ;; The UVs are world-projected, so the slabs tile as one.
   def bool one=cmn.env_toggle("NY_MUSEUM_COMPACT",true)
   def bool walk=name=="Central promenade" || name=="Crossing" || name=="East concourse"
   if name=="Plaza / Walk" { return 2 }
   if str.startswith(name,"Plaza / ") && str.endswith(name," / Pad") { return 0 }
   if one && name=="Foundation" { return 0 }
   if name=="Foundation" { return 1 }
   if walk { return 2 }
   if name=="Park / Concrete terrace" || str.endswith(name," / terrace") || name=="Arrival / landing" { return 0 }
   if str.endswith(name," / Backdrop") || name=="Fixture / Wall" { return 3 }
   if name=="Landing" || name=="Accessible ramp" || str.startswith(name,"Step ") ||
   name=="Range / Incline" || (str.startswith(name,"Climb / Grade") && !str.endswith(name," / Footing")) {
      if !str.endswith(name," / Datum") { return 4 }
   }
   if str.startswith(name,"Stack ") { return str.endswith(name,"0") || str.endswith(name,"2") ? 5 : 6 }
   -1
}

fn _rotate(list axis,f64 w,list v) list {
   def t=vec.vscale(vec.vcross(axis,v),2.0)
   vec.vadd(v,vec.vadd(vec.vscale(t,w),vec.vcross(axis,t)))
}

fn _project(dict geo,dict item,f64 repeat,bool local) list {
   def list p=geo["positions"],n=geo["normals"]
   def list offset=local ? [0.0,0.0,0.0] : item["translation"]
   def list scale=item["scale"]
   def q=item.get("rotation",[0,0,0,1])
   def axis=[q[0],q[1],q[2]]
   mut list uv=[]
   mut int i=0
   while i<p.len {
      def pos=[float(p[i])*float(scale[0]),float(p[i+1])*float(scale[1]),float(p[i+2])*float(scale[2])]
      def normal=[float(n[i])/float(scale[0]),float(n[i+1])/float(scale[1]),float(n[i+2])/float(scale[2])]
      def xyz=_rotate(axis,float(q[3]),pos)
      def d=vec.vunit(_rotate(axis,float(q[3]),normal))
      def f64 nx=abs(float(d[0])),ny=abs(float(d[1])),nz=abs(float(d[2]))
      def bool side=nx>ny && nx>nz
      def bool top=ny>=nx && ny>nz
      ;; Unfold tilted faces around the mesh origin. A metre measured on
      ;; the incline must cover the same UV distance as on a level slab.
      def int k=side ? 0 : (top ? 1 : 2)
      def target=[0.0,0.0,0.0]
      target[k]=float(d[k])<0.0 ? -1.0 : 1.0
      def f64 w=1.0+abs(float(d[k]))
      def f64 inv=1.0/sqrt(2.0*w)
      def flat=vec.vadd(offset,_rotate(vec.vscale(vec.vcross(d,target),inv),w*inv,xyz))
      def f64 u=(side ? -float(flat[2]) : float(flat[0]))/repeat
      def f64 v=(top ? float(flat[2]) : -float(flat[1]))/repeat
      uv=uv.append(u).append(v)
      i+=3
   }
   uv
}

fn _form_uv(dict geo,list scale) list {
   ;; Work in each casting's own frame. Keep the narrow faces inside the
   ;; unperforated centre of a form, and balance cut panels at opposite ends.
   def p=geo["positions"],n=geo["normals"]
   mut list uv=[]
   for i in range(0,p.len,3) {
      def int u=abs(float(n[i]))>0.5 ? 2 : 0
      def int v=abs(float(n[i+1]))>0.5 ? 2 : 1
      def f64 width=float(scale[u]),height=float(scale[v])
      def f64 x=float(p[i+u]),y=float(p[i+v])
      def f64 cols=width<1.8 ? width/2.4 : float(int(width/2.4+0.5))
      def f64 rows=height<1.0 ? height/1.2 : float(int(height/1.2+0.5))
      def f64 a=width<1.8 ? 0.5+x*cols : (x+0.5)*cols
      def f64 b=height<1.0 ? 0.25-y*rows*0.5 : (0.5-y)*rows*0.5
      uv=uv.append(a).append(b)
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
      ;; Buried finishes (design.ny _bury) keep their " / under" copy.
      def str had=to_str(item.get("material",""))
      def bool under=str.endswith(had," / under")
      if (had=="concrete" || had=="concrete / under") && item["primitive"]=="box" {
         def str key="Form / "+to_str(item["scale"])
         if !geometry.contains(key) {
            def geo=mesh.geometry("box")
            geo["uv"]=_form_uv(geo,item["scale"])
            geometry[key]=geo
         }
         item["primitive"]=key
         index+=1
         continue
      }
      if style<0 { continue }
      ;; Unseen colliders (the live contact bay) stay unseen.
      if had=="ghost" || had=="ghost / under" { index+=1 continue }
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
      if under {
         def str dark=key+" / under"
         if !materials.contains(dark) {
            def dict copy={}
            def dict src=materials[key]
            for k in src.keys() { copy[k]=src[k] }
            copy["name"]=key+" / under"
            materials[dark]=copy
         }
         item["material"]=dark
      } else { item["material"]=key }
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
         def raw=grid.encode(row[0])
         if !raw { return false }
         def int view=gb.append_buffer(ctx,raw)
         if view<0 { return false }
         def int image=gb.push(doc,"images",{"name":name,"mimeType":"image/png","bufferView":view})
         textures[name]=gb.push(doc,"textures",{"name":name,"source":image,"sampler":sampler})
      }
      doc["materials"][ids[key]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":textures[name]}
   }
   true
}
