;; Studies in a local gallery frame, facing +Z. All positions are
;; metres. Geometry belongs to the editable recipe. Baking adds only glTF data
;; that depends on resolved node, material and attribute indices.
module core.os.render.viewer.play.museum.labs(populate,finish,bury,dark)
use core
use core.os.render.viewer.play.museum.exhibition as exhibition
use core.math (sin,cos,acos,sqrt,min,max)
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.primitives as shapes
use core.math.parse.img.png as png
use core.os.render.viewer.graphics.geometry.lettering as lettering
use core.str as str
use core.os.render.viewer.play.museum.collection as collection
use core.os.render.viewer.play.museum.comparators as comparators
use core.os.render.viewer.play.museum.kinetics as kinetics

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
   r["cameras"]=shots.append({"name":(x<0.0 ? "Museum / "+name : name),"eye":[x,2.10,z+3.66],
         "target":[x,1.88,z-0.17],"fov":47.0})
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
   g["flask"]=shapes.revolve(shapes.spline([[0.0,0.0],[0.120,0.0],[0.158,0.004],[0.166,0.020],[0.152,0.040],[0.150,0.054],
            [0.196,0.100],[0.245,0.170],[0.267,0.262],[0.254,0.350],[0.208,0.432],
            [0.142,0.500],[0.107,0.560],[0.101,0.606],[0.112,0.644],[0.129,0.664],[0.127,0.676],
            [0.112,0.678],[0.096,0.660],[0.084,0.610],[0.090,0.550],[0.0,0.500]],5),72,true)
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
   def f64 center=x-1.339*q
   _place(r,_loop_name,"tidal","tide",[center,1.68,z-0.21],[0.69*q,0.69,0.69])
   _place(r,"Kinetics / Pivot","cylinder","chrome",[center,1.122,z-0.21],[0.084,0.404,0.084])
   _place(r,"Kinetics / Bearing","cylinder","copper",[center,0.977,z-0.21],[0.52*q,0.114,0.52])
   _place(r,"Elastic / Socket","cylinder","bronze",[x-0.39*q,0.99,z-0.21],[0.52,0.14,0.52])
   _rebound(r,x+0.955*q,z)
}

;; Rebound gauges: three drop towers on one white base. Each ball hangs
;; under its magnet inside a cage of four steel rods (static colliders), so
;; it can only fall straight onto its anvil and bounce back up along the
;; graduated board: the rebound height reads directly as e^2 of the drop.
;; The balls are live engine bodies; the console's reset re-hangs them.
def f64 _anvil=0.98
def f64 _drop=1.10

fn _rebound(dict r,f64 c,f64 z) {
   def dict solid={"physics":"static","shape":"box"}
   def f64 lane=z-0.214
   def f64 d=0.382
   def f64 top=_anvil+_drop+d
   _place(r,"Kinetics / Gauge base","bevel","white",[c,0.94,z-0.19],[1.86,0.04,0.62],solid)
   ;; The board: white, with a minor line every 10 cm and a heavy line
   ;; every 50 cm from the anvil face up to the release height.
   _place(r,"Kinetics / Drop gauge","bevel","white",[c,1.80,z-0.43],[1.86,1.68,0.04],solid)
   for k in range(11) {
      def f64 y=_anvil+0.1*float(k)
      def bool major=k%5==0
      _place(r,"Kinetics / Graduation","box",major ? "ink" : "grey",[c+0.07,y,z-0.405],[1.62,major ? 0.008 : 0.003,0.010])
   }
   _place(r,"Kinetics / Release line","box","copper",[c+0.07,_anvil+_drop,z-0.404],[1.62,0.012,0.012])
   for k in range(3) {
      def str text=to_str(["0","0.5","1.0"][k])
      def str key="Sign / Kinetics "+text
      r["geometry"][key]=lettering.sign(text)
      def f64 unit=0.05/6.0
      _place(r,"Kinetics / Scale "+text,key,"ink",[c-0.82,_anvil+0.5*float(k)-0.025,z-0.41],[unit,unit,unit])
   }
   _place(r,"Kinetics / Release bar","bevel","chrome",[c,top+0.075,lane],[1.40,0.05,0.38],solid)
   def list finishes=["fabric","coat","chrome"]
   for i in range(3) {
      def f64 u=c+0.5*float(i-1)
      def str id=to_str(i+1)
      _place(r,"Kinetics / Anvil "+id,"cylinder","dark",[u,_anvil-0.01,lane],[0.27,0.02,0.27],solid)
      _place(r,"Kinetics / Gauge "+id,"box","ink",[u,_anvil+0.5*_drop,z-0.4035],[0.004,_drop,0.013])
      for a in [-1.0,1.0] {
         for b in [-1.0,1.0] {
            _place(r,"Kinetics / Cage rod","cylinder","chrome",[u+0.15*a,0.5*(0.96+top+0.05),lane+0.15*b],[0.02,top+0.05-0.96,0.02],solid)
         }
      }
      _place(r,"Kinetics / Magnet "+id,"cylinder","dark",[u,top+0.025,lane],[0.13,0.05,0.13])
      _place(r,"Kinetics / Rebound "+id,"sphere",to_str(finishes[i]),[u,top-d*0.5,lane],[d,d,d],
         {"rest":_anvil,"physics":{"mode":1,"shape":"sphere","mass":0.42,"friction":0.5,"bounce":0.03+0.41*float(i)}})
   }
}

;; Pendulum wave: five simple pendulums whose lengths make exactly 6..10
;; full swings in one loop, so they leave in step, drift through travelling
;; waves and meet again as the clip wraps. Lengths follow T = 2 pi sqrt(L/g)
;; with the finite amplitude correction (1 + theta^2/16).
def f64 _wave_loop=12.0
def f64 _swing=0.20
def f64 _pivot=2.50

fn _pendulum_length(int i) f64 {
   def f64 period=_wave_loop/float(6+i)
   def f64 k=period/(_tau*(1.0+_swing*_swing/16.0))
   9.81*k*k
}

fn _pendulum(f64 length) dict {
   ;; Brass bob on a thin rod, hung from the node origin (the pivot).
   def f64 rod=0.007,bob=0.068
   mut list profile=[]
   def f64 top=acos(rod/bob)
   for j in range(17) {
      def f64 a= -1.5707963267948966+(top+1.5707963267948966)*float(j)/16.0
      profile=profile.append([j==0 ? 0.0 : bob*cos(a),bob*sin(a)-length])
   }
   profile=profile.append([rod,0.0]).append([0.0,0.0])
   shapes.revolve(profile,24,true)
}

fn _pendulums(dict r,f64 x) {
   def dict m=r["materials"]
   m["kin_brass"]=_material("Kinetics / Polished brass",[0.90,0.66,0.33,1.0],0.22,1.0)
   _place(r,"F / Base","bevel","white",[x,0.94,0.0],[3.74,0.04,0.86],{"physics":"static","shape":"box"})
   _place(r,"F / Screen","bevel","white",[x,1.72,-0.38],[3.40,1.52,0.03])
   for u in [-1.80,1.80] {
      _place(r,"F / Foot","cylinder","dark",[x+float(u),0.975,0.0],[0.16,0.03,0.16])
      _place(r,"F / Upright","cylinder","chrome",[x+float(u),1.78,0.0],[0.05,1.62,0.05])
   }
   _place(r,"F / Head beam","bevel","chrome",[x,_pivot+0.06,0.0],[3.70,0.07,0.08])
   for i in range(5) {
      def f64 u=x+float(i-2)*0.70
      def f64 length=_pendulum_length(i)
      def str key="Pendulum "+to_str(i)
      r["geometry"][key]=_pendulum(length)
      ;; A faint plumb line on the backdrop marks each rest position. It
      ;; stops at the bob's rest height, so it reads as a reference mark
      ;; and not as a second, detached wire.
      _place(r,key+" / Plumb","box","grey",[u,_pivot-0.5*length,-0.362],[0.003,length,0.003])
      _place(r,key,key,"kin_brass",[u,_pivot,0.0],[1.0,1.0,1.0],{"collide":false})
      _place(r,key+" / Anchor","bevel","dark",[u,_pivot+0.005,0.0],[0.05,0.045,0.10])
      def str text=to_str(int(_wave_loop*100.0/float(6+i)+0.5))
      def str label=text[0:text.len-2]+"."+text[text.len-2:text.len]+" s"
      def str sign="Sign / Kinetics "+label
      r["geometry"][sign]=lettering.sign(label)
      def f64 unit=0.045/6.0
      _place(r,key+" / Period",sign,"ink",[u,1.04,-0.36],[unit,unit,unit])
   }
}

fn _light(dict r,f64 x,f64 z,f64 q) {
   def dict m=r["materials"]
   def dict g=r["geometry"]
   def dict diffuser=_material("Light / opal diffuser",[0.96,0.82,0.64,1.0],0.4)
   diffuser["emissiveFactor"]=[1.0,0.74,0.45]
   diffuser["extensions"]={"KHR_materials_emissive_strength":{"emissiveStrength":3.0}}
   m["diffuser"]=diffuser
   m["tile"]=_material("Light / glazed relief",[0.91,0.93,0.91,1.0],0.53)
   g["tile"]=_panel(8.0,4.0)
   _place(r,"Light / tiled field","tile","tile",[x,1.99,z-0.98],[3.82*q,2.14,1.0])
   mut list lights=r["lights"]
   for i in range(2) {
      def f64 u=x+(float(i)-0.5)*1.8*q
      def str id=i==0 ? "Amber" : "Ice"
      def list color=i==0 ? [1.0,0.47,0.15] : [0.28,0.69,1.0]
      _place(r,id+" / flex","cylinder","dark",[u,3.8,z],[0.021,1.26,0.021])
      _place(r,id+" / pendant","cylinder","copper",[u,3.05,z],[0.34,0.32,0.34])
      _place(r,id+" / diffuser","cylinder","diffuser",[u,2.874,z],[0.28,0.032,0.28])
      _place(r,id+" / cast","flask","stone",[u,0.92,z-0.28],[1.42*q,1.44,1.42])
      lights=lights.append({"name":id+" / aperture","type":"spot","color":color,"intensity":24.0,"range":3.6,
            "translation":[u,2.84,z],"rotation":[-0.608761429,0.0,0.0,0.79335334],
            "spot":{"innerConeAngle":0.21,"outerConeAngle":0.53}})
   }
   lights=lights.append({"name":"Optics / softbox","type":"point","color":[0.85,0.94,1.0],"intensity":12.0,
         "translation":[0.0,2.72,z+0.9],"range":4.3})
   r["lights"]=lights
}

fn _textiles(dict r,f64 x) {
   ;; Shared cloth topology under three reflectance models. Analytic
   ;; derivatives of the pleats keep the highlights smooth at each fold.
   mut list p=[],n=[],ix=[],uv=[]
   for i in range(65) {
      def f64 u=float(i)/64.0
      def f64 a=4.0*_tau*u
      def f64 dz=0.084*4.0*_tau*cos(a)
      def f64 inv=1.0/sqrt(1.0+dz*dz)
      for j in range(2) {
         p=p.append(u-0.5).append(float(j)-0.5).append(0.084*sin(a))
         n=n.append(0.0-dz*inv).append(0.0).append(inv)
         uv=uv.append(u).append(1.0-float(j))
      }
      def int a0=i*2
      if i<64 { ix=ix.extend([a0,a0+2,a0+1,a0+1,a0+2,a0+3]) }
   }
   r["geometry"]["drape"]={"positions":p,"normals":n,"indices":ix,"uv":uv}
   def surfaces=["fabric","brushed","coat"]
   for i in range(3) {
      def f64 u=x+1.23*float(i-1)
      _place(r,"D / Pleated swatch","drape",to_str(surfaces[i]),[u,1.97,-0.52],[1.14,1.92,1.13])
   }
   for u in [-1.86,1.86] { _place(r,"D / Support","box","dark",[x+float(u),1.93,-0.52],[0.07,2.02,0.07]) }
   _place(r,"D / Track","box","copper",[x,2.994,-0.52],[3.86,0.12,0.22])
}

fn _samples(dict r,f64 x) {
   def m=r["materials"]
   r["geometry"]["uvChart"]=_panel(8.0,12.0)
   for i in range(3) {
      def f64 u=x+1.24*float(i-1)
      def str key="Filter "+to_str(i)
      m[key]=_material(key,[1.0,1.0,1.0,1.0],0.76)
      _place(r,"B / sampler "+to_str(i),"uvChart",key,[u,1.964,-0.43],[1.16,1.87,1.0])
      _place(r,"B / mount","bevel","dark",[u,1.942,-0.51],[1.219,2.04,0.11])
   }
}

fn _study(dict r,int bay,f64 x) {
   def dict m=r["materials"]
   if bay==0 {
      ;; Faceted and smooth surfaces sharing material and screen area.
      r["geometry"]["low"]=shapes.revolve([[0.0,-0.5],[0.36,-0.34],[0.50,0.0],[0.36,0.34],[0.0,0.5]],8)
      for i in range(3) {
         def f64 u=x+float(i-1)*1.21
         def list kinds=["low","sphere","torus"]
         ;; Stand the torus on its edge like the other two samples. Its
         ;; thickness alone would leave it almost half a metre in the air.
         _place(r,"A / Orientation "+to_str(i),to_str(kinds[i]),"coat",[u,1.475,-0.13],[1.11,1.11,1.11])
         if i==2 { r["objects"][r["objects"].len-1]["rotation"]=[0.70710678,0,0,0.70710678] }
      }
   } elif bay==1 {
      for i in range(5) {
         def str key="Layer "+to_str(i)
         m[key]=_material(key,[0.09+0.19*float(i),0.69,0.9-0.19*float(i),0.52],0.38)
         m[key]["alphaMode"]="BLEND"
         _place(r,"B / Layer "+to_str(i),"bevel",key,[x+0.64*float(i-2),1.81,-0.74+0.27*float(i)],[1.08,1.78,0.052])
      }
   } elif bay==2 {
      r["geometry"]["prism"]=shapes.extrude([[-0.50,-0.33],[0.50,-0.33],[0.0,0.53]],1.0,0.019)
      _place(r,"C / Grating rail","box","dark",[x,0.945,-1.03],[3.91,0.05,0.11])
      _place(r,"C / Grating","ruler","ruling",[x,1.94,-1.03],[3.86,1.98,1.0])
      for i in range(3) {
         def f64 h=1.0+0.37*float(i)
         _place(r,"C / Prism "+to_str(i),"prism","flint",[x+float(i-1)*1.15,0.92+0.5*h,0.0],[0.97,h,0.97])
      }
   } elif bay==3 || bay==4 {
      for i in range(6) {
         def str key=(bay==3 ? "Brushing " : "Film ")+to_str(i)
         def f64 t=100.0+140.0*float(i)
         def ext=bay==3 ? {"KHR_materials_anisotropy":{"anisotropyStrength":0.19*float(i),"anisotropyRotation":0.5*float(i)}} :
         {"KHR_materials_iridescence":{"iridescenceFactor":1.0,"iridescenceThicknessMinimum":t,"iridescenceThicknessMaximum":t}}
         m[key]=_material(key,bay==3 ? [0.83,0.42,0.09,1.0] : [0.18,0.27,0.38,1.0],0.24,0.72,ext)
         def f64 u=x+float(i%3-1)*1.16
         def f64 y=i<3 ? 1.44 : 2.45
         _place(r,key,"sphere",key,[u,y,-0.31],[0.99,0.99,0.99])
      }
      _place(r,"Sample fixture","box","dark",[x,1.96,-0.83],[3.65,2.11,0.27])
   } else {
      _pendulums(r,x)
   }
}

fn _bake_scale(dict unit,list size) dict {
   ;; Apply S to positions and inverse transpose(S) to the normal field.
   mut list p=[],n=[],low=[],high=[]
   for k in range(3) {
      low=low.append(float(unit["min"][k])*float(size[k]))
      high=high.append(float(unit["max"][k])*float(size[k]))
   }
   def list xyz=unit["positions"],normals=unit["normals"]
   for i in range(0,xyz.len,3) {
      def f64 x=float(normals[i])/float(size[0])
      def f64 y=float(normals[i+1])/float(size[1])
      def f64 z=float(normals[i+2])/float(size[2])
      def f64 inv=1.0/sqrt(x*x+y*y+z*z)
      n=n.extend([x*inv,y*inv,z*inv])
      for k in range(3) { p=p.append(float(xyz[i+k])*float(size[k])) }
   }
   {"positions":p,"normals":n,"indices":unit["indices"],"min":low,"max":high}
}

;; The third row is the demonstration strip below each wing title.
;; Shelves face the visitor, leaving the full centre of the plaza walkable.
fn _niche(dict r,int bay) {
   def m=r["materials"]
   def g=r["geometry"]
   def titles=["Normal matrix","Independent UVs","Optical path length","Coat Normal / Carbon Fibre","Radiance ladder","Tessellation"]
   def str title=to_str(titles[bay])
   def list shots=r["cameras"]
   r["cameras"]=shots.append({"name":title,"detail":true,"eye":[0.0,1.79,-11.36],"target":[0.0,1.81,-13.80],"fov":51.0})
   ;; The shelf sits proud of the wall. Carry it on a recessed cabinet
   ;; so the rear studies stay grounded in both hall widths.
   _place(r,title+" / Support","bevel","dark",[0.0,0.48,-14.01],[4.08,0.76,0.69])
   _place(r,title+" / Shelf","bevel","stone",[0.0,0.93,-13.89],[4.36,0.14,0.91])
   if bay==0 {
      def unit=shapes.sphere(32,16)
      g["normal control"]=unit
      r["cameras"][r["cameras"].len-1]["expected"]="Compare node scale above with baked inverse-transpose normals below."
      for j in range(3) {
         def dims=[[0.70,1.40,0.91],[0.90,0.80,1.12],[0.95,1.17,0.54]][j]
         def size=[0.49*float(dims[0]),0.39*float(dims[1]),0.49*float(dims[2])]
         def str key="Baked / "+to_str(j+1)
         g[key]=_bake_scale(unit,size)
         def f64 u=0.78*float(j-1)
         for level in [1.34,1.94] {
            _place(r,"Normal / Stud","box","dark",[u,level,-14.00],[0.08,0.08,0.36])
         }
         _place(r,"Node scale / "+to_str(j+1),"normal control","brushed",[u,1.94,-13.88],size,{"test":"normalMatrix","baked":false})
         _place(r,key,key,"brushed",[u,1.34,-13.88],[1,1,1],{"test":"normalMatrix","baked":true})
         _place(r,"Normal / Recess","bevel","dark",[u,1.63,-14.21],[0.73,1.25,0.10])
      }
   } elif bay==1 {
      g["uvSquare"]=_panel(1.0,1.0)
      g["drum"]=shapes.revolve([[0, -0.08],[0.36,-0.08],[0.44,-0.02],[0.42,0.08],[0.0,0.08]],40)
      for j in range(3) {
         def str key="UV set "+to_str(j)
         m[key]=_material(key,[1.0,1.0,1.0,1.0],0.54)
         def f64 u=1.01*float(j-1)
         _place(r,key+" / Housing","drum","brushed",[u,1.56,-13.98],[1.08,1,1.08])
         r["objects"][r["objects"].len-1]["rotation"]=[0.70710678,0,0,0.70710678]
         _place(r,key,"uvSquare",key,[u,1.56,-13.88],[0.59,0.59,1.0])
      }
   } elif bay==2 {
      _place(r,"Thickness / Target","ruler","ruling",[0.0,1.62,-14.29],[3.32,1.22,1.0])
      for j in range(5) {
         def str key="Thickness "+to_str(j)
         def f64 depth=0.06+0.15*float(j)
         m[key]=_material(key,[1.0,1.0,1.0,1.0],0.06,0.0,
            {"KHR_materials_transmission":{"transmissionFactor":1.0},"KHR_materials_ior":{"ior":1.51},
               "KHR_materials_volume":{"thicknessFactor":depth,"attenuationDistance":0.44,"attenuationColor":[0.18,0.65,0.75]}})
         _place(r,key,"bevel",key,[float(j-2)*0.595,1.55,-13.91],[0.52,1.10,depth])
      }
   } elif bay==3 {
      r["cameras"][r["cameras"].len-1]["expected"]="Compare clearcoat roughness over the same woven base."
      for j in range(3) {
         def str key=title+" / "+to_str(j)
         def f64 u=1.16*float(j-1)
         m[key]=_material(key,[0.085,0.09,0.11,1.0],0.56,0.04,
            {"KHR_materials_clearcoat":{"clearcoatFactor":1.0,"clearcoatRoughnessFactor":0.04+0.39*float(j)}})
         _place(r,"Coat / Recess","box","dark",[u,1.66,-13.93],[1.05,1.25,0.10])
         _place(r,key,"uvSquare",key,[u,1.66,-13.875],[1.0,1.20,1.0])
      }
   } elif bay==4 {
      for j in range(6) {
         def str key="Radiance "+to_str(j)
         def light=_material(key,[0.012,0.015,0.016,1.0],0.52)
         light["emissiveFactor"]=[0.36,0.23,0.12]
         light["extensions"]={"KHR_materials_emissive_strength":{"emissiveStrength":0.25*float(1<<j)}}
         m[key]=light
         _place(r,key,"cylinder",key,[0.49*(float(j)-2.5),1.53,-13.84],[0.38,1.06,0.38])
      }
   } else {
      ;; Compare the same silhouette at progressively finer tessellations.
      for i in range(4) {
         def str key="Profile / "+to_str(6<<i)
         g[key]=shapes.torus(0.27,0.087,6<<i,6<<i)
         def f64 u=0.87*float(i)-1.305
         ;; The hexagonal ring has a flat bottom and needs a taller foot.
         def f64 h=i==0 ? 0.095 : 0.05
         _place(r,"Profile / Stand","box","dark",[u,1.0+h*0.5,-13.84],[0.44,h,0.21])
         _place(r,key,key,"brushed",[u,1.4,-13.84],[1,1,1])
         r["objects"][r["objects"].len-1]["rotation"]=[0.70710678,0,0,0.70710678]
      }
   }
}

fn populate(dict r,int bay,f64 aisle) {
   def primary=["Surface","Texture","Optics","Microstructure","Light","Kinetics"]
   def secondary=["Primitives / Orientation","Layered Alpha / Sorting","Dispersion prisms","Brushed & Coated Finishes","Film Thickness / 100–800 Nm","Pendulum Wave / Length & Period"]
   ;; Two parallel tables per wing. Keep the four metre study coordinate
   ;; frame independent of the width and depth of the plaza.
   for row in range(2) {
      def int first=r["objects"].len
      def f64 z=exhibition.bench_z(row,aisle)
      def str name=to_str((row==0 ? primary : secondary)[bay])
      _bench(r,name,0.0,0.0,1.0)
      exhibition.caption(r,bay,row,0.0)
      def cam=r["cameras"][row]
      if row==0 { cam["name"]="Museum / "+name }
      cam["eye"]=[0.0,2.15,z+3.72]
      cam["target"]=[0.0,1.84,z-0.17]
      if row==1 { _study(r,bay,0.0) }
      elif bay==0 { _surface(r,0.0,0.0,1.0) }
      elif bay==1 { _samples(r,0.0) }
      elif bay==2 { _optics(r,0.0,0.0,1.0) }
      elif bay==3 { _textiles(r,0.0) }
      elif bay==4 {
         _light(r,0.0,0.0,1.0)
         _place(r,"Light / Rail","box","dark",[0.0,4.4,0.0],[3.77,0.12,0.14])
         for x in [-1.81,1.81] { _place(r,"Light / Upright","box","dark",[x,2.64,0.0],[0.076,3.44,0.09]) }
         for light in r["lights"] { light["translation"][2]=float(light["translation"][2])+z }
      } else { _kinetics(r,0.0,0.0,1.0) }
      def list items=r["objects"]
      for i in range(first,items.len) {
         def p=items[i]["translation"]
         p[2]=float(p[2])+z
      }
   }
   _niche(r,bay)
}

fn _chart(dict ctx,int kind) int {
   ;; Repeatable sRGB tile, matching linear tangent normals, and a binary mask.
   def int edge=kind==5 ? 256 : 64
   def bytes pixels=bytes(edge*edge*4)
   def ptr data=pixels
   for y in range(edge) {
      for x in range(edge) {
         def int u=min(x,edge-1-x)
         def int v=min(y,edge-1-y)
         mut int rgba=0xffffffff
         if kind==0 {
            if x%16>4 && y%32>2 { rgba=0x00ffffff }
         } elif kind==1 {
            rgba=min(u,v)<3 ? 0xff514339 : ((x/16+y/16)%2==0 ? 0xffebd5ac : 0xffb19365)
         } elif kind==7 { rgba=0xffffff00|(31+(219*x)/63) }
         elif kind==8 { rgba=0xff000000 }
         elif kind==4 {
            def int band=(x/4+y/4)%2
            def int shade=band==0 ? 121+26*(x%4) : 167+25*(y%4)
            rgba=0xff000000|(shade<<16)|(shade<<8)|shade
         } elif kind==3 || kind==5 {
            mut int grey=254-((x*29+y*17+x*y*3)%11)
            if kind==5 {
               ;; Smooth cast concrete: a faint, tile-seamless mottle and a
               ;; one-step grain. No form ties or joints, so large walls
               ;; read as calm planes instead of a repeating grid.
               def f64 t=6.28318530718/256.0
               def f64 fx=float(x)*t,fy=float(y)*t
               def f64 m=0.5*sin(fx+1.3*sin(2.0*fy))+0.3*sin(2.0*fx+fy+0.7)+0.2*sin(3.0*fy-fx)
               grey=240+int(m*4.0)-((x*811+y*367+x*y*89)%173)%2
            } elif min(u,v)==0 { grey=226 }
            rgba=0xff000000|(grey<<16)|(grey<<8)|grey
         } else {
            if u<5 && u<v { rgba=x<32 ? 0xffe68034 : 0xffe680cc }
            elif v<5 { rgba=y<32 ? 0xffe6cc80 : 0xffe63480 }
            else { rgba=0xffff8080 }
         }
         if kind==6 { rgba=(rgba&0xffff00ff)|((255-((rgba>>8)&255))<<8) }
         store32(data,rgba,(y*edge+x)*4)
      }
   }
   def image=png.encode({"width":edge,"height":edge,"channels":4,"data":pixels,"filter":2})
   if !image || len(image)==0 { return -1 }
   def doc=gb.json_doc(ctx)
   def view=gb.append_buffer(ctx,image)
   def source=gb.push(doc,"images",{"mimeType":"image/png","bufferView":view})
   gb.push(doc,"textures",{"source":source,"sampler":0})
}

fn _morph(dict ctx,dict mesh,dict geo) {
   def target=_wave(1.0)
   def dict delta={}
   for field in ["positions","normals"] {
      def list base=geo[field]
      def list end=target[field]
      mut list values=[]
      for i in range(base.len) { values=values.append(float(end[i])-float(base[i])) }
      def str attr=field=="positions" ? "POSITION" : "NORMAL"
      delta[attr]=gb.add_accessor(ctx,gb.pack_f32(values),5126,"VEC3",base.len/3,_bounds(values),{"target":34962})
   }
   ;; Two local shape keys, on opposite arcs, use sparse storage. Keep
   ;; the full-wave target so the original native silhouette survives.
   mut list targets=[delta]
   for center in [14,46] {
      mut list indices=[],values=[]
      for i in range(-7,8) {
         def f64 c=cos(3.14159265*float(i)/16.0)
         for j in range(12) {
            indices=indices.append((center+i)*12+j)
            values=values.extend([0.0,(center==14 ? 0.22 : -0.22)*c*c,0.1*c*c])
         }
      }
      def ix=gb.append_buffer(ctx,gb.pack_uint(indices,2))
      def v=gb.append_buffer(ctx,gb.pack_f32(values))
      def acc=_bounds(values)
      acc["min"][2]=0.0
      if center==14 { acc["min"][1]=0.0 } else { acc["max"][1]=0.0 }
      acc["componentType"]=5126
      acc["type"]="VEC3"
      acc["count"]=geo["positions"].len/3
      acc["sparse"]={"count":indices.len,"indices":{"bufferView":ix,"componentType":5123},"values":{"bufferView":v}}
      targets=targets.append({"POSITION":gb.push(gb.json_doc(ctx),"accessors",acc)})
   }
   mesh["primitives"][0]["targets"]=targets
   mesh["weights"]=[0.0,0.0,0.0]
   mesh["extras"]={"targetNames":["Tide","Lift","Pinch"]}
}

fn dark(dict ctx) int {
   "A black texture for occlusion maps under the meadow, or -1."
   _chart(ctx,8)
}

fn bury(dict ctx,dict ids) bool {
   "Finishes under the meadow (design.ny _bury) take their original's final textures and a black occlusion map: a tenth of the sky fill stays, lamps light the rest."
   def doc=gb.json_doc(ctx)
   def materials=doc["materials"]
   def int dim=_chart(ctx,8)
   if dim<0 { return false }
   for key in ids.keys() {
      def str k=to_str(key)
      if !str.endswith(k," / under") { continue }
      def str base=k[0:k.len-8]
      if !ids.contains(base) { continue }
      def dict src=materials[ids[base]]
      def dict dst=materials[ids[k]]
      for f in src.keys() { if to_str(f)!="name" { dst[f]=src[f] } }
      dst["occlusionTexture"]={"index":dim,"strength":0.9}
   }
   true
}

fn finish(dict ctx,dict ids,dict recipe,dict named) bool {
   def doc=gb.json_doc(ctx)
   def int mask=_chart(ctx,0),tile=_chart(ctx,1),normal=_chart(ctx,2)
   if mask<0 || tile<0 || normal<0 { return false }
   def materials=doc["materials"]
   def form=_chart(ctx,5)
   if form<0 { return false }
   materials[ids["concrete"]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":form}
   for i in range(3) {
      def filter=i==0 ? 9728 : 9729
      def sampler=gb.push(doc,"samplers",{"magFilter":filter,"minFilter":i==2 ? 9987 : filter,"wrapS":10497,"wrapT":10497})
      def index=gb.push(doc,"textures",{"source":doc["textures"][tile]["source"],"sampler":sampler})
      materials[ids["Filter "+to_str(i)]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":index}
   }
   _=gb.extension(doc,"KHR_texture_transform")
   for j in range(3) {
      def key="UV set "+to_str(j)
      materials[ids[key]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":tile,
         "extensions":{"KHR_texture_transform":{"rotation":float(j)*0.39,"scale":[1.0+float(j),1.0+float(j)],"offset":[0.18*float(j),0.0]}}}
   }
   def dict panel=materials[ids["tile"]]
   panel["pbrMetallicRoughness"]["baseColorTexture"]={"index":tile}
   panel["normalTexture"]={"index":normal,"scale":0.67}
   panel["occlusionTexture"]={"index":tile,"strength":0.45}
   materials[ids["ruling"]]["pbrMetallicRoughness"]["baseColorTexture"]={"index":mask}
   def nodes=doc["nodes"]
   mut int wave= -1
   mut list pendulums=[]
   for i in range(nodes.len) {
      def dict node=nodes[i]
      if node.get("name","")=="Pendulum "+to_str(pendulums.len) { pendulums=pendulums.append(i) }
      if node.get("name","")==_loop_name {
         wave=i
         _morph(ctx,doc["meshes"][node["mesh"]],recipe["geometry"]["tidal"])
      }
   }
   def int inverse=_chart(ctx,6),weave=_chart(ctx,4)
   def int occlusion=_chart(ctx,7)
   if inverse<0 || weave<0 || occlusion<0 { return false }
   collection.finish(ctx,ids,tile,normal,inverse,weave,occlusion)
   if wave<0 || pendulums.len!=5 { return false }
   ;; The pendulum wave, sampled at 30 Hz over one exact loop. Pendulum i
   ;; swings 6+i times per loop: theta = theta0 cos(2 pi n t / loop), a
   ;; rotation about the node's own z after its placed orientation.
   def int frames=int(_wave_loop*30.0)+1
   mut list stamps=[]
   for k in range(frames) { stamps=stamps.append(float(k)/30.0) }
   def keys=gb.add_accessor(ctx,gb.pack_f32(stamps),5126,"SCALAR",frames,{"min":[0.0],"max":[_wave_loop]})
   def ends=gb.add_accessor(ctx,gb.pack_f32([0.0,_wave_loop]),5126,"SCALAR",2,{"min":[0.0],"max":[_wave_loop]})
   mut list samplers=[],channels=[]
   for i in range(pendulums.len) {
      def int index=int(pendulums[i])
      def list basis=nodes[index].get("rotation",[0.0,0.0,0.0,1.0])
      def f64 bx=float(basis[0]),by=float(basis[1]),bz=float(basis[2]),bw=float(basis[3])
      def f64 rate=_tau*float(6+i)/_wave_loop
      mut list values=[]
      for k in range(frames) {
         def f64 half=0.5*_swing*cos(rate*float(stamps[k]))
         def f64 c=cos(half),s=sin(half)
         values=values.extend([bx*c+by*s,by*c-bx*s,bw*s+bz*c,bw*c-bz*s])
      }
      def curve=gb.add_accessor(ctx,gb.pack_f32(values),5126,"VEC4",frames)
      samplers=samplers.append({"input":keys,"output":curve,"interpolation":"LINEAR"})
      channels=channels.append({"sampler":samplers.len-1,"target":{"node":index,"path":"rotation"}})
      ;; The pivot stays put. A held translation keeps samplers that pose
      ;; whole nodes (the live gallery) from dropping it to the origin.
      def p=nodes[index]["translation"]
      def at=gb.add_accessor(ctx,gb.pack_f32([p[0],p[1],p[2],p[0],p[1],p[2]]),5126,"VEC3",2)
      samplers=samplers.append({"input":ends,"output":at,"interpolation":"STEP"})
      channels=channels.append({"sampler":samplers.len-1,"target":{"node":index,"path":"translation"}})
   }
   def time=gb.add_accessor(ctx,gb.pack_f32([0,2,4,6,8]),5126,"SCALAR",5,{"min":[0.0],"max":[8.0]})
   def weights=gb.add_accessor(ctx,gb.pack_f32([0,0,0, 0.5,1,0.1, 1,0.1,1, 0.5,0,0, 0,0,0]),5126,"SCALAR",15)
   def color=gb.add_accessor(ctx,gb.pack_f32([0.015,0.46,0.55,1.0, 0.1,0.26,0.82,1.0, 0.83,0.26,0.08,1.0,
            0.1,0.26,0.82,1.0, 0.015,0.46,0.55,1.0]),5126,"VEC4",5)
   _=gb.extension(doc,_pointer)
   def pointer="/materials/"+to_str(ids["tide"])+"/pbrMetallicRoughness/baseColorFactor"
   _=gb.push(doc,"animations",{"name":"Kinetics / Eight second tide","samplers":[{"input":time,"output":weights},{"input":time,"output":color}],
         "channels":[{"sampler":0,"target":{"node":wave,"path":"weights"}},
            {"sampler":1,"target":{"path":"pointer","extensions":{"KHR_animation_pointer":{"pointer":pointer}}}}]})
   _=gb.push(doc,"animations",{"name":"Kinetics / Pendulum wave","samplers":samplers,"channels":channels})
   kinetics.animate(ctx,named,float(recipe.get("depth",0.0)))
   comparators.finish(ctx,ids,tile,time,color,recipe["lights"])
}
