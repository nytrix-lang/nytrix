;; Integer brush footprints. The local depth axis points out of the hit
;; face for construction and into it for excavation.
module core.os.render.viewer.graphics.voxel.stamps(tools,hints,sized,cells,edges)
use core
use core.math (abs)

def list tools=["Block","Paint","Ignite","Pillar","Beam","Panel","Disc","Sphere","Cube","Ring","Frame","Cylinder","Tube","Shell","Pyramid"]
def list hints=["One block","Replace the hit material","Light wood or leaves","Upright column with a crystal cap","Line normal to the face","Square flush with the face","Round plate on the face","Solid ball","Solid box","Hollow rim on the face",
   "Square border with an open centre","Round column or tunnel","Hollow pipe along the face normal","Hollow box with one-block walls","Stepped pyramid pointing along the normal"]

fn sized(str tool) bool { tool!="Block" && tool!="Paint" && tool!="Ignite" }

fn cells(str tool,bool place,list hit,list next,int radius) list {
   def bool surface=tool=="Paint" || tool=="Ignite"
   def c=place && !surface ? next : hit
   if !sized(tool) { return [c] }
   def int r=radius==1 ? 1 : (radius==3 ? 3 : 2)
   def int axis=next[1]!=hit[1] ? 1 : (next[0]!=hit[0] ? 0 : 2)
   def int dir=(next[axis]>hit[axis] ? 1 : -1)*(place ? 1 : -1)
   def int a=(axis+1)%3,b=(axis+2)%3
   def bool volume=tool=="Cube" || tool=="Sphere"
   def bool round=tool=="Cylinder" || tool=="Tube"
   def bool extrude=round || tool=="Shell"
   def bool line=tool=="Pillar" || tool=="Beam"
   if !volume && !line && !extrude && tool!="Frame" && tool!="Pyramid" && tool!="Panel" && tool!="Disc" && tool!="Ring" { return [] }
   def int spread=line ? 0 : r
   def int depth=volume || line || extrude ? 2*r : (tool=="Pyramid" ? r : 0)
   mut list out=[]
   for u in range(-spread,spread+1) {
      for v in range(-spread,spread+1) {
         def int d=u*u+v*v
         def int rim=abs(u)>abs(v) ? abs(u) : abs(v)
         if tool=="Frame" && rim!=r { continue }
         if (round || tool=="Disc" || tool=="Ring") && d>r*r+1 { continue }
         if (tool=="Ring" || tool=="Tube") && d<= (r-1)*(r-1) { continue }
         for j in range(depth+1) {
            ;; Sit a new volume on its support. A cut is centred on the
            ;; struck cell so an exposed hemisphere is easy to scoop out.
            if tool=="Shell" && j>0 && j<depth && rim<r { continue }
            if tool=="Pyramid" && rim>r-j { continue }
            def int k=volume ? j-r : j
            if tool=="Sphere" && d+k*k>r*r+1 { continue }
            def p=[c[0],c[1],c[2]]
            if tool=="Pillar" { p[1]=int(c[1])+(place ? j : -j) }
            else {
               p[a]=int(c[a])+u p[b]=int(c[b])+v
               p[axis]=int(c[axis])+dir*(volume && !place ? j-r : j)
            }
            out=out.append(p)
         }
      }
   }
   out
}

;; Use local coordinates. Stamps span at most seven cells and compact
;; keys stay exact through dynamic dictionary iteration at any world origin.
fn _key(list p,list origin) int {
   (int(p[0])-int(origin[0])+16)*1024+(int(p[2])-int(origin[2])+16)*32+int(p[1])-int(origin[1])+16
}

fn edges(list selected) list {
   "Only the creases and silhouette of the union, with no internal grid."
   if selected.len==0 { return [] }
   def origin=selected[0]
   def occupied={}
   for p in selected { occupied[_key(p,origin)]=true }
   def step=[1024,1,32]
   def runs=[{},{},{}]
   mut list units=[]
   for p in selected {
      def int key=_key(p,origin)
      for axis in range(3) {
         def int a=(axis+1)%3,b=(axis+2)%3
         for i in [-1,1] { for j in [-1,1] {
               def int u=step[a]*i,v=step[b]*j
               def bool one=occupied.contains(key+u),two=occupied.contains(key+v)
               if one!=two || (one && occupied.contains(key+u+v)) { continue }
               if !one && i<0 && occupied.contains(key+u+v) { continue }
               def start=[p[0],p[1],p[2]]
               if i>0 { start[a]+=1 }
               if j>0 { start[b]+=1 }
               runs[axis][_key(start,origin)]=true
               units=units.append([start,axis])
            } }
      }
   }
   ;; Emit one segment per straight run. A solid seven-wide box needs
   ;; twelve lines, just like a single cell.
   mut list out=[]
   for unit in units {
      def int axis=unit[1],key=_key(unit[0],origin),stride=step[axis]
      def row=runs[axis]
      if row.contains(key-stride) { continue }
      mut int count=1
      while row.contains(key+stride*count) { count+=1 }
      out=out.append([unit[0],axis,count])
   }
   out
}
