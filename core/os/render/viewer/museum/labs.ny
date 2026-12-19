;; Four measured studies along the north gallery, facing +Z. All positions are
;; metres. Geometry belongs to the editable recipe. Baking adds only glTF data
;; that depends on resolved node, material and attribute indices.
module core.os.render.viewer.museum.labs(populate,finish)
use core
use core.math (sin,cos,sqrt,min,max)
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.primitives as shapes
use core.math.parse.img.png as png

def _tau=6.283185307179586
def _loop_name="Kinetics / Tidal loop"
def _pointer="KHR_animation_pointer"

fn _material(str name,list color,f64 rough,f64 metal=0.0,dict ext={}) dict {
   def dict out={"name":name,"pbrMetallicRoughness":{
      "baseColorFactor":color,"roughnessFactor":rough,"metallicFactor":metal}}
   if ext.len>0 { out["extensions"]=ext }
   out
}

fn _place(dict r,str name,str shape,str surface,list p,list scale,dict extras={}) {
   def list items=r["objects"]
   r["objects"]=items.append({"name":name,"primitive":shape,"material":surface,
      "translation":p,"scale":scale,"extras":extras})
}

fn _bench(dict r,str name,f64 x,f64 z,f64 q) {
   _place(r,name+" / Recessed foot","bevel","dark",[x,0.18,z-0.18],[3.4*q,0.16,1.34])
   _place(r,name+" / Cabinet","bevel","stone",[x,0.51,z-0.18],[3.66*q,0.50,1.57])
   _place(r,name+" / Reveal","box","copper",[x,0.78,z-0.18],[3.60*q,0.04,1.53])
   _place(r,name+" / Counter","bevel","dark",[x,0.86,z-0.18],[3.92*q,0.12,1.72],{"physics":"static","shape":"box"})
   def list shots=r["cameras"]
   r["cameras"]=shots.append({"name":"Museum / "+name,"eye":[x,2.0,z+3.46],
      "target":[x,1.66,z-0.17],"fov":43.0})
}

fn _surface(dict r,f64 x,f64 z,f64 q) {
   def dict m=r["materials"]
   def dict g=r["geometry"]
   m["brushed"]=_material("Surface / Brushed brass",[0.86,0.53,0.17,1.0],0.27,1.0,
      {"KHR_materials_anisotropy":{"anisotropyStrength":0.93,"anisotropyRotation":0.34}})
   m["film"]=_material("Surface / Thin film",[0.16,0.32,0.38,1.0],0.19,0.62,
      {"KHR_materials_iridescence":{"iridescenceFactor":1.0,"iridescenceIor":1.36,
         "iridescenceThicknessMinimum":100.0,"iridescenceThicknessMaximum":426.0}})
   ;; Matching silhouettes isolate the BRDF response on both convex and
   ;; concave surfaces. The lip rolls over a recessed opening.
   g["flask"]=shapes.revolve([[0.0,0.0],[0.155,0.0],[0.164,0.025],[0.143,0.065],
      [0.20,0.106],[0.249,0.176],[0.267,0.265],[0.252,0.350],[0.212,0.418],
      [0.126,0.506],[0.103,0.578],[0.103,0.625],[0.125,0.656],[0.119,0.672],
      [0.082,0.672],[0.074,0.643],[0.074,0.566],[0.0,0.486]],32)
   _place(r,"Surface / Reference panel","bevel","dark",[x,1.776,z-1.10],[3.91*q,1.74,0.13])
   def list finishes=["chrome","coat","fabric","brushed","film"]
   for col in range(5) {
      def f64 u=x+(float(col)-2.0)*0.748*q
      def str finish=to_str(finishes[col])
      _place(r,"Surface / "+finish,"flask",finish,[u,0.92,z+0.14],[q,1.0,q])
      for row in range(2) {
         def f64 rough=0.05+0.225*float(col)
         def str key="pbr_"+to_str(row)+"_"+to_str(col)
         def str name=(row==0 ? "Dielectric" : "Metal")+" / Roughness "+to_str(rough)
         m[key]=_material(name,[0.56,0.60,0.65,1.0],rough,float(row))
         _place(r,name,"sphere",key,[u,1.741+float(row)*0.565,z-1.025],[0.47*q,0.47,0.47])
      }
   }
}

fn _lens(str name,f64 ior,f64 dispersion) dict {
   def dict ext={"KHR_materials_transmission":{"transmissionFactor":1.0},
      "KHR_materials_volume":{"thicknessFactor":0.42,"attenuationDistance":8.0,
         "attenuationColor":[0.96,0.98,1.0]},"KHR_materials_ior":{"ior":ior}}
   if dispersion>0.0 { ext["KHR_materials_dispersion"]={"dispersion":dispersion} }
   _material(name,[1.0,1.0,1.0,1.0],0.035,0.0,ext)
}

fn _panel(f64 u,f64 v) dict {
   ;; +Z face with V down. The tangent handedness is negative for this UV set.
   {"positions":[-0.5,-0.5,0.0, 0.5,-0.5,0.0, 0.5,0.5,0.0, -0.5,0.5,0.0],
    "normals":[0,0,1, 0,0,1, 0,0,1, 0,0,1],"indices":[0,1,2,0,2,3],
    "uv":[0.0,v,u,v,u,0.0,0.0,0.0],"min":[-0.5,-0.5,0.0],"max":[0.5,0.5,0.0]}
}

fn _optics(dict r,f64 x,f64 z,f64 q) {
   def dict m=r["materials"]
   def dict g=r["geometry"]
   m["water"]=_lens("Optics / Water 1.33",1.33,0.0)
   m["flint"]=_lens("Optics / Flint 1.72 · dispersion 1.5",1.72,1.5)
   def dict mask=_material("Optics / Ruled mask",[0.85,0.80,0.66,1.0],0.65)
   mask["alphaMode"]="MASK"
   mask["alphaCutoff"]=0.5
   m["ruling"]=mask
   g["ruler"]=_panel(3.0,1.0)
   _place(r,"Optics / Ground","bevel","dark",[x,1.742,z-0.98],[3.91*q,1.73,0.14])
   _place(r,"Optics / Ruled target","ruler","ruling",[x,1.77,z-0.89],[3.58*q,1.32,1.0])
   def list glass=["water","glass","flint"]
   for i in range(3) {
      def f64 u=x+float(i-1)*1.21*q
      def str id=to_str(glass[i])
      _place(r,"Optics / "+id+" mount","cylinder","copper",[u,1.035,z-0.25],[0.11,0.23,0.11])
      _place(r,"Optics / "+id+" socket","cylinder","dark",[u,1.172,z-0.25],[0.43*q,0.055,0.32])
      _place(r,"Optics / "+id,"sphere",id,[u,1.697,z-0.25],[0.994*q,1.0,0.45])
   }
   for side in [-1,1] {
      def str key=side<0 ? "amber" : "cyan"
      def list tint=side<0 ? [1.0,0.32,0.043,0.62] : [0.02,0.70,0.91,0.62]
      def dict filter=_material("Optics / "+key+" gel",tint,0.31)
      filter["alphaMode"]="BLEND"
      m[key]=filter
      _place(r,"Optics / "+key+" overlay","sphere",key,[x+float(side)*0.175*q,1.205,z+0.31+float(side)*0.064],[0.57*q,0.57,0.065])
   }
}

;; Parametric tubular wave with exact endpoint normals. Both the ring radius
;; and depth oscillate, so changing the morph weight changes the silhouette.
fn _wave(f64 phase) dict {
   mut list pos=[],norm=[],ix=[]
   def int rings=64
   def int sides=12
   def f64 amp=0.034+0.122*phase
   def f64 depth=0.21-0.34*phase
   for i in range(rings) {
      def f64 a=_tau*float(i)/float(rings)
      def f64 c=cos(a),s=sin(a)
      def f64 radius=0.627+amp*cos(3.0*a)
      def f64 dr= -3.0*amp*sin(3.0*a)
      def f64 dz=2.0*depth*cos(2.0*a)
      for j in range(sides) {
         def f64 b=_tau*float(j)/float(sides)
         def f64 u=cos(b),v=sin(b)
         def f64 t=radius+0.105*u
         def f64 tangent= -(dr*u+dz*v)/t
         def f64 inv=1.0/sqrt(1.0+tangent*tangent)
         pos=pos.append(t*c).append(t*s).append(depth*sin(2.0*a)+0.105*v)
         norm=norm.append((c*u-s*tangent)*inv).append((s*u+c*tangent)*inv).append(v*inv)
         def int k=i*sides+j
         def int l=((i+1)%rings)*sides+j
         def int next=(j+1)%sides-j
         ix=ix.append(k).append(l).append(l+next).append(k).append(l+next).append(k+next)
      }
   }
   {"positions":pos,"normals":norm,"indices":ix}
}

fn _bounds(list values) dict {
   mut list low=[1e6,1e6,1e6],high=[-1e6,-1e6,-1e6]
   for i in range(values.len) {
      def f64 value=float(values[i])
      low[i%3]=min(float(low[i%3]),value)
      high[i%3]=max(float(high[i%3]),value)
   }
   {"min":low,"max":high}
}

fn _kinetics(dict r,f64 x,f64 z,f64 q) {
   def dict m=r["materials"]
   def dict g=r["geometry"]
   m["tide"]=_material("Kinetics / Tidal glaze",[0.015,0.46,0.55,1.0],0.2,0.45,
      {"KHR_materials_clearcoat":{"clearcoatFactor":0.8,"clearcoatRoughnessFactor":0.14}})
   def dict geo=_wave(0.0)
   def dict bounds=_bounds(geo["positions"])
   geo["min"]=bounds["min"]
   geo["max"]=bounds["max"]
   g["tidal"]=geo
   def f64 center=x-0.804*q
   _place(r,_loop_name,"tidal","tide",[center,1.87,z-0.21],[q,1.0,1.0])
   _place(r,"Kinetics / Pivot","cylinder","chrome",[center,1.086,z-0.21],[0.084,0.332,0.084])
   _place(r,"Kinetics / Bearing","cylinder","copper",[center,0.977,z-0.21],[0.52*q,0.114,0.52])
   ;; Rebound gauges use actual engine bodies. The catches sit above the
   ;; spheres. Pressing Physics Play releases all three into the static tray.
   _place(r,"Kinetics / Drop gauge","bevel","dark",[x+0.955*q,1.764,z-0.651],[1.84*q,1.728,0.112])
   _place(r,"Kinetics / Release bar","bevel","copper",[x+0.955*q,2.588,z-0.332],[1.84*q,0.1,0.58])
   def list finishes=["fabric","coat","chrome"]
   for i in range(3) {
      def f64 u=x+(0.365+0.59*float(i))*q
      def f64 diameter=min(0.382*q,0.408)
      def f64 bounce=0.03+0.41*float(i)
      def str id=to_str(i+1)
      _place(r,"Kinetics / Gauge "+id,"box","stone",[u,1.651,z-0.57],[0.018,1.24,0.028])
      _place(r,"Kinetics / Magnet "+id,"cylinder","dark",[u,2.492,z-0.214],[0.15,0.092,0.15])
      _place(r,"Kinetics / Rebound "+id,"sphere",to_str(finishes[i]),[u,2.445-diameter*0.5,z-0.214],
         [diameter,diameter,diameter],{"physics":{"mode":1,"shape":"sphere","mass":0.42,"friction":0.5,"bounce":bounce}})
   }
}
