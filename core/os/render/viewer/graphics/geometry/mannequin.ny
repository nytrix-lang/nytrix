;; A low-poly practice figure built from cross sections in millimetres.
;; No source mesh, texture, animation, or stored vertex data is needed.
;;
;; Run this file to inspect the figure without a window:
;;   NY_MANNEQUIN_PREVIEW=build/mannequin.png ny core/os/render/viewer/graphics/geometry/mannequin.ny
;; NY_MANNEQUIN_TPOSE=1 holds the arms straight out; NY_MANNEQUIN_EXPORT=file.glb
;; writes a model the game never reads.
module core.os.render.viewer.graphics.geometry.mannequin(create)
use core
use core.math (sin,cos)
use core.math.parse.3d.gltf.builder as gb
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qaxis)
use core.common as cmn
use core.os (file_exists)
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.geometry as geometry
use core.math.parse.data.json (json_encode)
use core.os.render.viewer.base.diagnostics.sheet as sheet

fn _part() dict { {"positions":[],"normals":[],"indices":[]} }

;; A station is [height, depth radius, half width, forward offset,
;; lateral offset]. Each quad has its own normal, softened towards the
;; profile tangent. A single diagonal should never show across a panel.
fn _shell(dict mesh,list rows,int n,f64 side=1.0,f64 square=0.0) {
   mut list pos=mesh["positions"],norm=mesh["normals"],ix=mesh["indices"]
   mut list rings=[]
   for row in rows {
      mut list ring=[]
      for i in range(n) {
         def f64 a=side*6.283185307179586*float(i)/float(n)
         def f64 c=cos(a),s=sin(a),r=1.0+square*c*c*s*s
         ring=ring.append([float(row.get(3,0))+float(row[1])*c*r,float(row[0]),
               side*(float(row.get(4,0))+float(row[2])*s*r)])
      }
      rings=rings.append(ring)
   }
   mut list normals=[]
   for k in range(rings.len) {
      def ring=rings[k]
      def before=rings[k==0 ? k : k-1],after=rings[k+1==rings.len ? k : k+1]
      mut list smooth=[]
      for i in range(n) {
         def tangent=v.vsub(ring[(i+1)%n],ring[(i+n-1)%n])
         smooth=smooth.append(v.vunit(v.vcross(v.vsub(after[i],before[i]),tangent)))
      }
      normals=normals.append(smooth)
   }
   for k in range(rings.len-1) {
      for i in range(n) {
         def int j=(i+1)%n,base=pos.len/3
         def a=rings[k][i],b=rings[k+1][i],c=rings[k+1][j],d=rings[k][j]
         def flat=v.vunit(v.vcross(v.vsub(c,a),v.vsub(d,b)))
         for p in [a,b,c,d] { pos=pos.extend(v.vscale(p,0.001)) }
         for t in [normals[k][i],normals[k+1][i],normals[k+1][j],normals[k][j]] {
            norm=norm.extend(v.vunit(v.vmad(flat,t,1.05)))
         }
         ix=ix.extend([base,base+1,base+2,base,base+2,base+3])
      }
   }
   for end in [0,1] {
      def int base=pos.len/3
      for p in rings[end==0 ? 0 : rings.len-1] {
         pos=pos.extend(v.vscale(p,0.001))
         norm=norm.extend([0.0,end==0 ? -1.0 : 1.0,0.0])
      }
      for i in range(1,n-1) {
         if end==0 { ix=ix.extend([base,base+i,base+i+1]) }
         else { ix=ix.extend([base,base+i+1,base+i]) }
      }
   }
   mesh["positions"]=pos mesh["normals"]=norm mesh["indices"]=ix
}

;; Four overlapping lobes. The exposed arcs make the waist and rib
;; breaks legible even when the gallery tints the whole figure one colour.
fn _body() dict {
   def m=_part()
   _shell(m,[[-97,35,61],[-79,80,113],[-40,111,150,-5],[14,118,163,-6],
         [71,103,145,-2],[107,70,95]],12)
   _shell(m,[[55,80,108],[89,110,141],[136,119,150,2],[179,113,143,4],[218,81,118]],12)
   _shell(m,[[157,87,117],[209,122,157,3],[267,131,166,4],[317,122,156],[357,91,117]],12)
   _shell(m,[[286,93,119],[326,125,161,7],[385,144,183,12],[451,139,185,10],
         [499,108,160,6],[533,67,101]],12)
   _shell(m,[[440,52,124],[477,81,188],[519,85,220],[556,73,203],[581,49,149],[588,28,65]],12)
   m
}

fn _head() dict {
   def m=_part()
   _shell(m,[[-8,45,43],[49,59,57],[110,54,50,5],[153,39,42,10]],10)
   _shell(m,[[82,32,34,52],[103,57,51,43],[150,83,70,29],[198,98,84,21],
         [246,100,86,16],[282,91,79,13],[311,67,59,12],[325,36,32,12],[328,14,13,12]],12,1.0,0.27)
   m
}

fn _eyes() dict {
   def m=_part()
   for s in [-1,1] {
      _shell(m,[[188,6,6,111,s*33],[193,12,12,111,s*33],[201,14,14,111,s*33],
            [209,12,12,111,s*33],[214,6,6,111,s*33]],8)
   }
   m
}

fn _hand(f64 side) dict {
   def m=_part()
   _shell(m,[[-19,21,15],[10,34,25],[50,45,26,3,-2],[83,44,21,1,-6],[101,34,14,0,-10]],8,side,0.42)
   ;; The open hand curls towards the body. Stagger the four knuckles
   ;; around the middle finger and oppose a shorter, splayed thumb.
   for i in range(4) {
      def f64 x=33.0-22.0*i,h=float([93,102,94,75][i])
      def f64 y=81.0-float([0,0,3,7][i])
      def f64 curl=1.0+0.12*i
      _shell(m,[[y,9,10,x,-5],[y+16,10.4,11,x*1.04,-9],
            [y+h*0.52,10,10,x*1.12,-17*curl],[y+h*0.81,9,9,x*1.16,-29*curl],
            [y+h,6,6,x*1.17,-40*curl]],6,side)
   }
   _shell(m,[[21,13,12,22,-4],[45,16,16,41,-14],[73,14,14,55,-24],
         [100,11,11,60,-38],[115,7,7,57,-51]],7,side)
   m
}

fn _limb(int slot,f64 side) dict {
   if slot==2 { return _hand(side) }
   def m=_part()
   if slot==0 {
      _shell(m,[[-42,20,20],[-27,48,47],[8,60,62],[76,63,61,2],[225,56,55],
            [279,50,49],[309,35,35],[324,16,16]],10)
   } elif slot==1 {
      _shell(m,[[-27,18,18],[-10,39,37],[33,48,46],[84,47,45],
            [202,37,35],[248,34,33],[273,27,26]],10)
   } elif slot==3 {
      _shell(m,[[-51,38,38],[-19,72,71],[40,89,87],[118,90,88,2],[302,78,73,4],
            [389,70,66,2],[431,51,49],[449,26,25]],10)
   } elif slot==4 {
      _shell(m,[[-37,21,20],[-14,53,51],[30,67,65],[110,70,66,-6],
            [255,59,54,-5],[365,50,47],[405,39,38],[423,23,22]],10)
   } else {
      _shell(m,[[0,125,47,62],[11,133,54,64],[37,132,54,65],[56,113,51,48],
            [87,75,47,14],[128,51,44,-2],[155,39,39,-2]],10,1.0,0.74)
   }
   m
}

fn _add(dict ctx,dict mesh,str name,list origin,list rotation=[]) {
   def doc=ctx["doc"]
   def primitive=gb.primitive(ctx,mesh)
   assert(primitive.len>0,"invalid mannequin part "+name)
   primitive["material"]=name=="Eyes" ? 1 : 0
   def index=gb.push(doc,"meshes",{"name":name,"primitives":[primitive]})
   def node={"name":name,"mesh":index,"translation":v.vscale(origin,0.001)}
   if rotation.len>0 { node["rotation"]=rotation }
   _=gb.push(doc,"nodes",node)
   _=gb.push(doc["scenes"][0],"nodes",index)
   ctx["triangles"]=int(ctx.get("triangles",0))+mesh["indices"].len/3
}

fn create(bool tpose=false) dict {
   "Build the same fifteen joint-local meshes for the plinth and the live figures."
   def ctx=gb.document("Nytrix / Practice figure")
   def doc=ctx["doc"]
   doc["materials"]=[
      {"name":"Cobalt","pbrMetallicRoughness":{"baseColorFactor":[0.18,0.24,0.95,1.0],"metallicFactor":0.0,"roughnessFactor":0.51}},
      {"name":"Porcelain","pbrMetallicRoughness":{"baseColorFactor":[0.93,0.96,1.0,1.0],"metallicFactor":0.0,"roughnessFactor":0.38}}]
   _add(ctx,_body(),"Body",[0,962.39,0])
   _add(ctx,_head(),"Head",[0,1497.236,0])
   _add(ctx,_eyes(),"Eyes",[0,1497.236,0])
   def titles=["Upper arm","Forearm","Hand","Thigh","Calf","Foot"]
   for side in [1,-1] {
      def label=side==1 ? "Left " : "Right "
      def f64 a=tpose ? 1.5707963267948966 : 2.45
      def f64 b=tpose ? a : 2.26
      def shoulder=[0,1497.236,-177*side]
      def elbow=v.vmad(shoulder,[0,cos(a),-side*sin(a)],303.4)
      def wrist=v.vmad(elbow,[0,cos(b),-side*sin(b)],269.75)
      def arm=[-side*sin(a*0.5),0,0,cos(a*0.5)],forearm=[-side*sin(b*0.5),0,0,cos(b*0.5)]
      def origins=[shoulder,elbow,wrist,[0,962.39,-100*side],[0,536.67,-100*side],[0,0,-100*side]]
      def hand=tpose ? forearm : qmul(forearm,qaxis(1,-28.0*side))
      def turns=[arm,forearm,hand,[1,0,0,0],[1,0,0,0],[]]
      for i in range(6) { _add(ctx,_limb(i,side),label+titles[i],origins[i],turns[i]) }
   }
   ctx
}

fn _inspect() {
   "Print the figure's size and write the pictures or model asked for."
   def ctx=create(cmn.env_truthy("NY_MANNEQUIN_TPOSE"))
   print("Mannequin",ctx["doc"]["nodes"].len,"rigid parts",ctx["triangles"],"triangles")
   def image=cmn.env_trim("NY_MANNEQUIN_PREVIEW")
   if image!="" {
      def model=gb.model(ctx)
      def bytes raw=model["bin"]
      def ptr buffer=model["bin"]
      def data=gltf.parse_gltf_str(json_encode(model["doc"]),"",{"ptr":buffer,"len":raw.len,"kind":"borrowed","owner":raw})
      def body=geometry.soup(data)
      assert(body["faces"]==ctx["triangles"],"all mannequin surfaces loaded")
      def graph=sheet.create(3,1,580,600,[0.09,0.12,0.16])
      def views=[[[1,0,0],"FRONT"],[[1,0.11,0.64],"THREE QUARTER"],[[-1,0.08,-0.45],"BACK"]]
      for i in range(views.len) {
         sheet.view(graph,i,views[i][0],[0.0,0.91,0.0],1.04,views[i][1])
         sheet.mesh(graph,body["points"],body["index"],int(body["faces"]),[[0.45,0.56,0.99],[0.96,0.98,1.0]],body["paint"])
      }
      assert(sheet.save(graph,image),"unable to write preview")
      sheet.destroy(graph)
      geometry.release(body)
      gltf.gltf_free_data(data)
   }
   def output=cmn.env_trim("NY_MANNEQUIN_EXPORT")
   if output!="" {
      assert(!file_exists(output),"choose a new path for the export")
      assert(gb.write_glb(ctx,output),"unable to write model")
   }
}

#main { _inspect() }
