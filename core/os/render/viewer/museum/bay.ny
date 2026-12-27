;; The lab's contact bay (design._workshop): hollow rings on a peg, balls
;; dropped into an open vessel, a box stack and a 12 mm CCD barrier.
;; Metres, Y up. The physics probes find the pieces by their test tags.
module core.os.render.viewer.museum.bay(populate)
use core
use core.math.parse.3d.gltf.primitives as mesh

fn _put(dict r,str name,str shape,str surface,list p,list scale,str test="",list q=[]) {
   p[1]=float(p[1])+float(r["grade"])
   def item={"name":name,"primitive":shape,"material":surface,"translation":p,"scale":scale}
   if q.len==4 { item["rotation"]=q }
   if test!="" { item["extras"]={"test":test} }
   def list items=r["objects"]
   r["objects"]=items.append(item)
}

fn populate(dict r,f64 elevation,bool live=false) {
   "Build the contact bay. Live (the walk museum): the rings, drop balls and
   stack are unseen colliders, drawn from their bodies every frame by the
   bay's console (engine/world/controls.ny), since the walk publishes no
   exhibit poses ; elsewhere they are ordinary nodes."
   r["grade"]=elevation
   if live && !r["materials"].contains("ghost") {
      r["materials"]["ghost"]={"name":"Motion / Unseen","alphaMode":"MASK","alphaCutoff":0.5,"pbrMetallicRoughness":{"baseColorFactor":[0.0,0.0,0.0,0.0]}}
   }
   def g=r["geometry"]
   def ring=mesh.torus(0.348,0.074,48,16)
   ;; The solver fits hollow shapes in mesh space. Bake the bore along Z.
   for key in ["positions","normals"] {
      def list a=ring[key]
      mut int i=0
      while i<a.len {
         def f64 y=float(a[i+1])
         a[i+1]=0.0-float(a[i+2])
         a[i+2]=y
         i+=3
      }
   }
   ring["min"]=[-0.422,-0.422,-0.074]
   ring["max"]=[0.422,0.422,0.074]
   g["drop_ring"]=ring
   g["vessel"]=mesh.revolve([[0,0],[0.5,0],[0.603,0.93],[0.544,0.93],[0.446,0.091],[0,0.091]],48)
   ;; The peg and its mount stand on the wall behind: in the lab the
   ;; hall wall's plane (face z -2.0), as the bay's own backdrop is not
   ;; built there (they floated off it); elsewhere a fixture wall with its
   ;; face at z -1.78. The peg is satin steel: polished chrome mirrored the
   ;; dark bay and read as a black bar. The mount is a slim white flange
   ;; (a metal one mirrored the warm hall and read brown).
   ;; It backs the whole upper half of a ring pressed to it: a narrower one
   ;; met the ring's tube with its rim above the peg and wedged it up.
   def f64 back=live ? -2.0 : -1.78
   if !r["materials"].contains("steel") {
      r["materials"]["steel"]={"name":"Fixture / Satin steel","pbrMetallicRoughness":
         {"baseColorFactor":[0.70,0.72,0.75,1.0],"roughnessFactor":0.34,"metallicFactor":0.45}}
   }
   def axis=[0.70710678,0.0,0.0,0.70710678]
   _put(r,"Fixture / peg","cylinder","steel",[8.24,1.87,0.5*(back-0.01)],[0.184,-0.01-back,0.184],"",axis)
   _put(r,"Fixture / mount","cylinder","white",[8.24,1.87,back+0.03],[0.80,0.06,0.80],"",axis)
   def finishes=["coat","bronze","wall","copper"]
   def drops=[[9.6,1.22,-0.49],[9.99,1.48,-0.36],[9.855,1.86,-0.67]]
   for i in range(3) {
      _put(r,"Drop ring "+to_str(i+1),"drop_ring",live ? "ghost" : finishes[i],[8.24,2.002,-1.34+float(i)*0.472],[1,1,1],"ring")
      _put(r,"Drop ball "+to_str(i),"sphere",live ? "ghost" : finishes[i+1],drops[i],[0.33,0.33,0.33],"drop")
   }
   _put(r,"Open vessel","vessel","coat",[9.82,0.0,-0.49],[1,1,1],"vessel")
   for row in range(4) {
      for col in range(4-row) {
         _put(r,"Stack "+to_str(row)+"."+to_str(col),"box",live ? "ghost" : finishes[3-row],
            [10.97+float(col)*0.487+float(row)*0.2435,0.23+float(row)*0.46,-0.57],[0.46,0.46,0.46],"stack")
      }
   }
   _put(r,"CCD / 12 mm barrier","box","bronze",[13.02,1.15,-0.44],[0.012,2.3,1.95],"barrier")
}
