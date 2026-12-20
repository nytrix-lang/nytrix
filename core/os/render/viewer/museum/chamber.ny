;; Metres, Y up. Use identical meshes and test tags for the island and replay.
module core.os.render.viewer.museum.chamber(populate)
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

fn populate(dict r,f64 elevation) {
   r["grade"]=elevation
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
   def axis=[0.70710678,0.0,0.0,0.70710678]
   _put(r,"Fixture / peg","cylinder","chrome",[8.24,1.87,-0.895],[0.184,1.77,0.184],"",axis)
   _put(r,"Fixture / mount","cylinder","bronze",[8.24,1.87,-1.69],[0.76,0.17,0.76],"",axis)
   def finishes=["coat","bronze","wall","copper"]
   def drops=[[9.6,1.22,-0.49],[9.99,1.48,-0.36],[9.855,1.86,-0.67]]
   for i in range(3) {
      _put(r,"Drop ring "+to_str(i+1),"drop_ring",finishes[i],[8.24,2.002,-1.34+float(i)*0.472],[1,1,1],"ring")
      _put(r,"Drop ball "+to_str(i),"sphere",finishes[i+1],drops[i],[0.33,0.33,0.33],"drop")
   }
   _put(r,"Open vessel","vessel","coat",[9.82,0.0,-0.49],[1,1,1],"vessel")
   for row in range(4) {
      for col in range(4-row) {
         _put(r,"Stack "+to_str(row)+"."+to_str(col),"box",finishes[3-row],
            [10.97+float(col)*0.487+float(row)*0.2435,0.23+float(row)*0.46,-0.57],[0.46,0.46,0.46],"stack")
      }
   }
   _put(r,"CCD / 12 mm barrier","box","bronze",[13.02,1.15,-0.44],[0.012,2.3,1.95],"barrier")
   _put(r,"Landing","box","wall",[-11.0,0.45,-2.03],[5.5,0.9,4.1])
   for i in range(6) {
      def f64 h=0.15*float(i+1)
      _put(r,"Step "+to_str(i+1),"box","stone",[-12.15,h*0.5,2.2-0.4*float(i)],[2.48,h,0.4])
   }
   g["incline"]=mesh.extrude([[0,0],[0.9,0],[0,4.8]],2.27)
   _put(r,"Accessible ramp","incline","walkway",[-9.625,0.0,0.0],[1,1,1],"",[0,0,0.70710678,0.70710678])
}
