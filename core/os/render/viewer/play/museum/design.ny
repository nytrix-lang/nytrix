;; Editable procedural Museum scene. Units are metres; Y is up.
;; All exhibits are generated in Ny. Architecture and displays
;; are described here as instances of reusable native primitive meshes.
module core.os.render.viewer.play.museum.design(model_names,model_path,create)
use core
use core.os.render.viewer.play.museum.exhibition as exhibition
use core.os.render.viewer.play.museum.effectshall as effectshall
use core.os.render.viewer.play.museum.halls as halls
use core.math (clamp,min,max,sin,cos,sqrt,abs,atan2)
use core.math.parse.3d.gltf.primitives as mesh
use core.common as cmn
use core.os.render.viewer.graphics.geometry.ladder as ladder
use core.os.render.viewer.graphics.geometry.lettering as lettering
use core.os.render.viewer.play.museum.labs as labs
use core.os.render.viewer.play.museum.collection as collection
use core.os.render.viewer.play.museum.studies as studies
use core.os.render.viewer.play.museum.comparators as comparators
use core.os.render.viewer.play.museum.bay as contact_bay
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.play.museum.course as course
use core.os.render.viewer.play.museum.prototype as prototype

fn model_names() list {
   ["Mannequin","Katana","Target","Medkit"]
}

;; Retain the public lookup contract. None of the exhibits have disk paths.
fn model_path(str root,str name) str { "" }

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

fn _label(dict r,str text,list pos,f64 height,bool reverse=false,f64 width=0.0) {
   exhibition.label(r,text,pos,height,reverse,width)
}

fn _stencil(dict r,str text,list pos,f64 height) {
   _label(r,text,pos,height)
   def decal=r["objects"][r["objects"].len-1]
   decal["rotation"]=[-0.707106781,0.0,0.0,0.707106781]
   decal["material"]="ink"
   decal["scale"][2]=0.005
}

fn _view(dict r,str name,list eye,list target,f64 fov) {
   def list cameras=r["cameras"]
   r["cameras"]=cameras.append(_camera(name,eye,target,fov))
}

;; Keep the rig and physics fixtures at metre scale. The broad central
;; avenue runs along X at Z=32. The two collection aisles flank the labs.
;; The gallery: one box x -27..27.2 plus the corridor strip to x 36, z
;; -13..50.65 before the 8 m shift. The statue bays back its west side and
;; wings A, C and E its south side.
fn _hall() list { [-27.0,36.0,-13.0,42.65] }

fn _slab(dict r,str name,str finish,f64 x,f64 z,f64 width,f64 depth) {
   def f64 inset=name=="Range / Floor" || name=="Yard / Floor" ? 0.02 : 0.0
   _place(r,name,"box",finish,[x,0.0,z],[width-inset,0.2,depth-inset],[],true)
}

fn _display_bay(dict r,str name,f64 z,f64 spacing) {
   def f64 span=min(3.96,spacing-0.44)
   _place(r,name+" / Reveal","box","concrete",[-26.79,1.94,z],[0.32,3.68,span],[],true)
   _place(r,name+" / Inset","bevel","dark",[-26.60,1.94,z],[0.08,3.18,span-0.37])
   _place(r,name+" / Cornice","box","wall",[-25.79,3.83,z],[2.36,0.14,span])
   _place(r,name+" / Diffuser","box","cove",[-25.80,3.75,z],[0.64,0.026,span-0.55])
}

;; The sword is horizontal with its guard 248 mm toward the handle
;; from the bounds centre. Scale both saddles with the authored blade.
fn _sword_stand(dict r,f64 z,f64 y,f64 size) {
   def f64 k=size/1.04
   _place(r,"Katana / Rack","bevel","dark",[-25.46,y+0.026*k,z],[0.30*k,0.052*k,0.84*k])
   for pick in [[0.37,0.0245],[-0.23,0.054]] {
      def f64 u=z+float(pick[0])*k,h=(0.17+float(pick[1]))*k
      _place(r,"Katana / Rest","bevel","bronze",[-25.46,y+0.5*h,u],[0.105*k,h,0.04*k])
      for side in [-1.0,1.0] {
         _place(r,"Katana / Saddle","box","dark",[-25.46+0.037*k*float(side),y+h+0.018*k,u],[0.026*k,0.052*k,0.052*k])
      }
   }
}

fn _course(dict r) {
   r["materials"]["ghost"]={"name":"Motion / Unseen","alphaMode":"MASK","alphaCutoff":0.5,"pbrMetallicRoughness":{"baseColorFactor":[0.0,0.0,0.0,0.0]}}
   for p in course.pieces() { _place(r,p[0],p[1],p[2],p[3],p[4],[],p[5]) }
}

fn _workyard(dict r) {
   ;; Built in its old museum frame, then moved whole into the training
   ;; hall's north-east corner (island.LAB_DX/LAB_DZ; the engine's cubes
   ;; and crates use the same shift). It stands on the
   ;; proving floor. Facing panels have clear 2 m landing zones and the
   ;; header doubles as a grapple rail.
   def int first=r["objects"].len,views=r["cameras"].len
   for z in [11.4,24.6] {
      _place(r,"Field Lab / Gate panel","box","wall",[29.5,1.67,z],[7.5,3.14,0.28],[],true)
      _place(r,"Field Lab / Light","box","cove",[29.5,3.27,z],[7.6,0.065,0.38])
      _place(r,"Field Lab / Cap","box","dark",[29.5,3.70,z],[7.6,0.78,0.35],[],true)
      _label(r,"6   Linked gates",[29.5,3.55,z+(z<18.0 ? 0.18 : -0.18)],0.22,z>18.0)
   }
   for z in [14.0,22.0] {
      _place(r,"Field Lab / Support","box","concrete",[33.3,2.7,z],[0.44,5.2,0.44],[],true)
      _place(r,"Field Lab / Hook rail","box","bronze",[31.7,5.36,z],[3.72,0.26,0.4],[],true)
   }
   ;; A canopy for ceiling gates: underside 3.4 m over the deck, too high
   ;; to jump into, so a ring there is an exit that drops you from above.
   ;; Suspend the roof from the two existing gantries, clear of the gate lane.
   for edge in [14.0,22.0] {
      def f64 end=edge<18.0 ? 15.65 : 19.35
      _place(r,"Field Lab / Cantilever","box","dark",[33.16,3.54,(end+float(edge))*0.5],[0.2,0.16,abs(end-float(edge))+0.2])
      _place(r,"Field Lab / Bracket","box","dark",[32.94,3.54,end],[0.42,0.16,0.2])
   }
   _place(r,"Field Lab / Canopy","box","dark",[31.0,0.1+3.3+0.11,17.5],[4.0,0.22,4.0],[],true)
   _place(r,"Field Lab / Sign","box","dark",[27.8,1.22,24.785],[4.0,1.65,0.10],[],true)
   _label(r,"Field Lab",[27.8,1.47,24.84],0.26)
   _label(r,"5  Lift    6  Gates    7  Hook",[27.8,0.91,24.84],0.12)
   _view(r,"Field Lab",[25.4,2.3,19.5],[30.4,1.2,17.4],66.0)
   def f64 dx=island.LAB_DX,dz=island.LAB_DZ
   def list objs=r["objects"]
   for i in range(first,objs.len) {
      def o=objs[i]
      def p=o["translation"]
      o["translation"]=[float(p[0])+dx,p[1],float(p[2])+dz]
   }
   def list cams=r["cameras"]
   for i in range(views,cams.len) {
      def c=cams[i]
      def e=c["eye"],t=c["target"]
      c["eye"]=[float(e[0])+dx,e[1],float(e[2])+dz]
      c["target"]=[float(t[0])+dx,t[1],float(t[2])+dz]
   }
}

;; Modular wall kit: two-tone panels with window and door openings.
fn _kit_wall(dict r,str name,f64 x,f64 z,f64 length,f64 height,bool along_x,int opening) {
   ;; opening 0 solid, 1 window, 2 door (2.2 m high, 1.1 m wide).
   ;; Windows are made to go through: a 0.9 m sill, 1.4 m wide, with the
   ;; head at 2.9 m or 0.3 m under the cap, so a crouched body (1.08 m)
   ;; dives through any of them and a full one stands in the tall ones.
   if opening==0 { _open_wall(r,name,x,z,length,height,along_x,0.0,0.0,0.0) }
   elif opening==1 { _open_wall(r,name,x,z,length,height,along_x,0.9,low(2.9,height-0.3),1.4) }
   else { _open_wall(r,name,x,z,length,height,along_x,0.0,2.2,1.1) }
}

;; Runnable walls carry a teal band at running height on both faces, so a
;; wall-run surface reads from across the yard. Drawn only, no collision;
;; solid panels only (a band would cross a window).
fn _run_band(dict r,str name,f64 x,f64 z,f64 length,bool along_x,list rot) {
   _place(r,name+" / Run band","box","kit_run",[x,0.1+1.72,z],along_x ? [length+0.03,0.20,0.27] : [0.27,0.20,length+0.03],rot)
}

;; A kit panel with one centred opening `gap` wide from `sill` to `head`
;; (heights above the floor). gap 0 is a solid panel. Thickness 0.24 m.
fn _open_wall(dict r,str name,f64 x,f64 z,f64 length,f64 height,bool along_x,f64 sill,f64 head,f64 gap) {
   def f64 t=0.24,base=0.1
   def int opening=gap<=0.0 ? 0 : (sill>0.0 ? 1 : 2)
   mut list spans=[]
   if opening==0 { spans=[[0.0,length,0.0,height]] }
   else {
      def f64 side=(length-gap)*0.5
      spans=[[-(gap+side)*0.5,side,0.0,height],[(gap+side)*0.5,side,0.0,height]]
      if head<height { spans=spans.append([0.0,gap,head,height-head]) }
      if sill>0.0 { spans=spans.append([0.0,gap,0.0,sill]) }
   }
   for sp in spans {
      def f64 c=float(sp[0]),w=float(sp[1]),y0=float(sp[2]),h=float(sp[3])
      def pos=along_x ? [x+c,base+y0+h*0.5,z] : [x,base+y0+h*0.5,z+c]
      def size=along_x ? [w,h,t] : [t,h,w]
      _place(r,name,"box",y0>0.0 ? "kit_b" : "kit_a",pos,size,[],true)
   }
   ;; Cap trim and a darker plinth band, as on the kit panels.
   _place(r,name+" / Cap","box","dark",along_x ? [x,base+height+0.03,z] : [x,base+height+0.03,z],along_x ? [length+0.02,0.06,t+0.04] : [t+0.04,0.06,length+0.02])
   if opening!=2 { _place(r,name+" / Plinth","box","kit_b",[x,base+0.10,z],along_x ? [length+0.04,0.18,t+0.04] : [t+0.04,0.18,length+0.04]) }
}

fn _block(dict r,str name,f64 x,f64 z,f64 w,f64 d,f64 height,str finish="kit_a") {
   _place(r,name,"box",finish,[x,0.1+height*0.5,z],[w,height,d],[],true)
}

fn _ramp(dict r,str name,f64 top_x,f64 top_z,f64 rise,f64 degrees,bool along_x,f64 width) {
   ;; A 0.3 m slab whose high edge meets (top_x, rise, top_z). Positive
   ;; degrees climb toward +X (along_x) and a negative slope falls toward
   ;; +Z; the slab runs down and away from the top edge.
   def f64 a=abs(degrees)*0.01745329252,length=rise/sin(a),half=length*0.5
   def f64 run=cos(a)*half,drop=sin(a)*half
   if along_x {
      def f64 c=sin(a*0.5),w=cos(a*0.5)
      _place(r,name,"box","kit_b",[top_x-run,0.1+rise-drop-0.15,top_z],[length,0.3,width],[0.0,0.0,c,w],true)
   } else {
      def f64 c=sin(a*0.5),w=cos(a*0.5)
      _place(r,name,"box","kit_b",[top_x,0.1+rise-drop-0.15,top_z+run],[width,0.3,length],[c,0.0,0.0,w],true)
   }
}

;; A rope beam along x at height top, carried at each end by a portal of
;; two posts 1.4 m either side of the rope line, so a swing along the line
;; never meets a post.
fn _gantry(dict r,f64 x0,f64 x1,f64 z,f64 top) {
   for x in [x0,x1] {
      for dz in [-1.4,1.4] { _place(r,"Proving / Rope post","box","dark",[x,0.1+top*0.5,z+dz],[0.2,top,0.2],[],true) }
      _place(r,"Proving / Rope portal","box","dark",[x,top,z],[0.22,0.22,3.02],[],true)
   }
   _place(r,"Proving / Rope beam","box","bronze",[0.5*(x0+x1),top,z],[x1-x0+0.2,0.24,0.24],[],true)
}

fn _kit_materials(dict r) {
   r["materials"]["kit_a"]=_surface("Kit / plaster",[0.80,0.76,0.68,1.0],0.84)
   r["materials"]["kit_b"]=_surface("Kit / slate band",[0.27,0.33,0.36,1.0],0.78)
   r["materials"]["kit_run"]=_surface("Kit / run band",[0.22,0.62,0.60,1.0],0.70)
   r["materials"]["kit_vault"]=_surface("Kit / vault cap",[0.90,0.62,0.20,1.0],0.70)
   r["materials"]["kit_climb"]=_surface("Kit / climb lip",[0.42,0.68,0.30,1.0],0.70)
   ;; Each station has its own plaster tint and a painted floor pad, so the
   ;; ground reads as places rather than one grey field.
   r["materials"]["kit_sand"]=_surface("Kit / sand plaster",[0.86,0.74,0.56,1.0],0.84)
   r["materials"]["kit_sage"]=_surface("Kit / sage plaster",[0.62,0.72,0.60,1.0],0.84)
   r["materials"]["kit_clay"]=_surface("Kit / clay plaster",[0.78,0.52,0.42,1.0],0.84)
   r["materials"]["kit_sky"]=_surface("Kit / sky plaster",[0.56,0.66,0.78,1.0],0.84)
   r["materials"]["kit_rose"]=_surface("Kit / rose plaster",[0.80,0.60,0.64,1.0],0.84)
   r["materials"]["pad_sand"]=_surface("Pad / sand",[0.66,0.56,0.42,1.0],0.92)
   r["materials"]["pad_sage"]=_surface("Pad / sage",[0.46,0.54,0.45,1.0],0.92)
   r["materials"]["pad_clay"]=_surface("Pad / clay",[0.58,0.38,0.31,1.0],0.92)
   r["materials"]["pad_sky"]=_surface("Pad / sky",[0.40,0.48,0.58,1.0],0.92)
   r["materials"]["pad_rose"]=_surface("Pad / rose",[0.60,0.44,0.47,1.0],0.92)
}

;; Firing range south of the drill yard. Four lanes 4 m wide shoot
;; west from a firing line at x = 74 toward a backstop at x = 39. The
;; mannequins themselves come from training.setup; this only builds the
;; lanes they stand in. Signs face the shooter (+X).
fn _stairs(dict r,str name,f64 x,f64 z0,f64 dir,f64 width,int steps,f64 rise,f64 run) {
   ;; A straight flight along z: the first riser at z0, climbing toward
   ;; dir (+1 or -1). Each step is a solid block from the floor.
   for i in range(steps) {
      def f64 h=rise*float(i+1),z=z0+dir*(run*(float(i)+0.5))
      _place(r,name,"box",i%2==0 ? "kit_a" : "kit_b",[x,0.1+h*0.5,z],[width,h,run],[],true)
   }
}

;; Move what was placed since `first`; returns the new end.
fn _shift(dict r,int first,f64 dx,f64 dz) int {
   def list items=r["objects"]
   for i in range(first,items.len) {
      def p=items[i]["translation"]
      items[i]["translation"]=[float(p[0])+dx,p[1],float(p[2])+dz]
   }
   items.len
}

;; The east half of Basics, across the spine from the move course: the
;; climbing course (x 36..54) and the stations below (x 55..78), north to
;; south: slide lane, slopes, wall jump, window jumps, vault, climb, gaps.
;; Each is authored round its own old origin, then shifted into its row.
fn _moves(dict r) {
   _place(r,"Lab / East slab","box","stone",[57.0,0.05,-51.0],[42.0,0.1,66.0],[],true)
   mut int first=r["objects"].len
   ;; Slide lane, run west: off a 1.5 m deck, down a 15 degree ramp, through
   ;; a 4 m tunnel (1.3 m clear) and under a bar (1.35 m clear).
   def f64 lz= -27.0,dx=74.0
   _block(r,"Moves / Slide deck",dx,lz,1.6,2.4,1.5,"kit_sky")
   _ramp(r,"Moves / Slide ramp",dx-0.8,lz,1.5,15.0,true,2.4)
   for z in [lz-1.35,lz+1.35] { _place(r,"Moves / Tunnel wall","box","kit_b",[63.0,0.7,z],[4.0,1.2,0.3],[],true) }
   _place(r,"Moves / Tunnel roof","box","kit_a",[63.0,1.55,lz],[4.0,0.5,3.0],[],true)
   for z in [lz-1.3,lz+1.3] { _place(r,"Moves / Bar post","box","dark",[57.0,0.78,z],[0.14,1.36,0.14],[],true) }
   _place(r,"Moves / Slide bar","box","bronze",[57.0,1.41,lz],[0.12,0.12,2.6],[],true)
   _stencil(r,"Slide lane",[dx-6.5,0.109,lz+1.8],0.3)
   first=_shift(r,first,0.0,-51.0)
   ;; Slope fan: six ramps side by side up to one 2 m deck. The walker
   ;; stands on ground up to about 49 degrees (normal y 0.65), so 10 to 40
   ;; can be walked up and 50 and 60 slide you back down.
   _block(r,"Moves / Slope deck",76.0,-18.0,2.0,12.0,2.0,"kit_sage")
   def list fan=[10.0,20.0,30.0,40.0,50.0,60.0]
   for i in range(fan.len) {
      def f64 z=-23.0+2.0*float(i),deg=float(fan[i])
      _ramp(r,"Moves / Slope "+to_str(int(deg)),75.0,z,2.0,deg,true,1.9)
      def f64 foot=75.0-2.0/(sin(deg*0.01745329252)/cos(deg*0.01745329252))
      _stencil(r,to_str(int(deg)),[foot-0.4,0.109,z+0.6],0.26)
   }
   _stencil(r,"Slopes",[64.0,0.109,-11.6],0.3)
   first=_shift(r,first,0.0,-47.0)
   ;; Wall jumps: a chimney 1.6 m wide and 6 m tall, a ledge at the top.
   for x in [63.6,66.0] { _kit_wall(r,"Moves / Chimney",x,11.0,4.0,6.0,false,0) }
   _block(r,"Moves / Chimney ledge",64.8,13.6,2.6,1.0,6.0)
   _stencil(r,"Wall jump",[64.8,0.11,7.8],0.3)
   first=_shift(r,first,-6.6,-76.0)
   ;; Window jumps: the sills sit level with the platform before them, so
   ;; a running jump lands in the opening on a 0.6 m ledge, and the next
   ;; jump carries on through. The opening is 2.6 m tall: a level jump
   ;; rises about 0.7 m, so a 2.1 m opening stopped the head on the lintel.
   def list hops=[[41.0,1.6],[47.0,1.6],[53.0,2.0]]
   for h in hops { _block(r,"Moves / Hop platform",float(h[0]),-14.5,2.0,2.4,float(h[1]),"kit_sand") }
   def list frames=[[44.0,1.6],[50.0,2.0]]
   for f in frames {
      def f64 x=float(f[0]),sill=float(f[1])
      _open_wall(r,"Moves / Window frame",x,-14.5,4.0,sill+3.1,false,sill,sill+2.6,1.6)
      _place(r,"Moves / Window ledge","box","bronze",[x,0.1+sill-0.025,-14.5],[0.6,0.06,1.64],[],true)
   }
   _stencil(r,"Window jumps",[47.0,0.109,-12.4],0.3)
   first=_shift(r,first,16.5,-35.5)
   ;; Vault row: low walls and window walls across the lane.
   def list vault=[[41.0,0.9,0],[44.5,3.2,1],[48.0,1.1,0],[51.5,3.2,1]]
   for v in vault {
      def f64 h=float(v[1])
      if int(v[2])==1 { _kit_wall(r,"Moves / Window wall",float(v[0]),2.0,2.6,h,false,1) }
      else {
         _block(r,"Moves / Low wall",float(v[0]),2.0,0.3,2.6,h,"kit_sand")
         ;; Vaultable tops are amber, as runnable walls are teal.
         _place(r,"Moves / Low wall / Vault cap","box","kit_vault",[float(v[0]),0.1+h+0.012,2.0],[0.32,0.024,2.62])
      }
   }
   _place(r,"Moves / Vault pad","box","pad_sand",[46.2,0.104,2.0],[13.6,0.008,4.0])
   _stencil(r,"Vault",[38.4,0.11,2.0],0.3)
   first=_shift(r,first,16.5,-43.0)
   ;; Climb: blocks to scramble and mantle, each a little taller.
   def list climb=[[41.0,1.2],[44.5,1.8],[48.0,2.4],[51.5,3.0]]
   for c in climb {
      def f64 h=float(c[1])
      _block(r,"Moves / Climb "+to_str(c[1]),float(c[0]),10.0,2.4,3.0,h,"kit_sage")
      ;; Mantle ledges carry a green lip band (runnable teal, vaultable amber).
      _place(r,"Moves / Climb "+to_str(c[1])+" / Lip","box","kit_climb",[float(c[0]),0.1+h-0.07,10.0],[2.44,0.12,3.04])
   }
   _place(r,"Moves / Climb pad","box","pad_sage",[46.2,0.104,10.0],[13.6,0.008,4.4])
   _stencil(r,"Climb",[38.4,0.11,10.0],0.3)
   first=_shift(r,first,16.5,-42.0)
   ;; Gap jumps along Z: a step up, then gaps of 1.5, 2.5 and 3.5 m.
   _block(r,"Moves / Gap step",60.0,-8.4,2.0,1.2,0.8,"kit_clay")
   mut f64 z=-6.6
   for gap in [0.0,1.5,2.5,3.5] {
      z+=float(gap)
      _block(r,"Moves / Gap",60.0,z,2.0,2.0,1.6,"kit_clay")
      z+=2.0
   }
   _place(r,"Moves / Gap pad","box","pad_clay",[60.0,0.104,-0.7],[3.4,0.008,17.4])
   _stencil(r,"Gaps",[57.6,0.11,-8.4],0.3)
   first=_shift(r,first,14.5,-40.3)
   _view(r,"Basics / Moves",[78.0,12.0,-22.0],[64.0,0.5,-52.0],64.0)
}

fn _yard(dict r) {
   ;; The drill yard: hazards, the capture point under the sentries, the
   ;; vault and the field lab. The firing range lies south of it.
   def f64 north=float(plan.zone("training")[2][2]),south=16.0
   def f64 cx=58.0,cz=(north+south)*0.5
   _slab(r,"Yard / Floor","floor",cx,cz,40.0,south-north)
   ;; The strip burns whoever stands on it (engine/world/player/pickups.ny, HAZARDS).
   _place(r,"Yard / Fall strip","box","dark",[44.5,0.104,-4.5],[11.0,0.006,2.4])
   _stencil(r,"Burn",[44.5,0.109,-2.7],0.26)
   ;; Shock plate and tar patch (drawn and run by engine/world/player/pickups.ny):
   ;; time the plate's off beats; wade the tar at half pace.
   _stencil(r,"Shock",[55.0,0.109,-4.9],0.26)
   _stencil(r,"Tar",[58.3,0.109,-4.9],0.26)
   _view(r,"Training yard",[46.0,7.0,-14.0],[60.0,0.5,4.0],64.0)
}

fn _sign_east(dict r,str text,list pos,f64 height,str finish="letter") {
   def key="Sign / "+text
   r["geometry"][key]=lettering.sign(text)
   def f64 unit=height/6.0
   _place(r,key,key,finish,pos,[unit,unit,unit],[0.0,0.7071067812,0.0,0.7071067812])
}

fn _firing(dict r) {
   def f64 cx=58.0,cz=26.0
   _slab(r,"Range / Floor","floor",cx,cz,40.0,20.0)
   ;; Backstop: a tall wall with a dark band where the rounds land.
   ;; It covers the lanes (dividers z 17.5..33.5) from z 16 to 33.8.
   def f64 bz1=33.8
   _kit_wall(r,"Range / Backstop",39.2,(16.0+bz1)*0.5,bz1-16.0,4.6,false,0)
   _place(r,"Range / Backstop band","box","dark",[39.34,1.7,(16.0+bz1)*0.5],[0.06,2.2,bz1-16.2])
   ;; Lane dividers on the floor, baffles between the shooting bays and a
   ;; header beam over the firing line.
   for z in [17.5,21.5,25.5,29.5,33.5] {
      _place(r,"Range / Divider","box","bronze",[56.0,0.104,float(z)],[32.0,0.006,0.05])
   }
   for z in [21.5,25.5,29.5] { _kit_wall(r,"Range / Baffle",74.0,float(z),4.0,2.4,true,0) }
   ;; The firing line crosses the divider ends: lift it clear of their tops.
   _place(r,"Range / Firing line","box","bronze",[72.0,0.109,25.5],[0.06,0.006,16.0])
   _place(r,"Range / Header","box","dark",[74.0,3.55,25.5],[0.3,0.3,16.4],[],true)
   for z in [17.4,33.6] { _place(r,"Range / Header post","box","dark",[74.0,1.8,float(z)],[0.22,3.4,0.22],[],true) }
   ;; Benches in the first three bays; the fourth is a walk-in lane.
   for z in [19.5,23.5,27.5] { _block(r,"Range / Bench",73.0,float(z),0.6,2.2,0.95) }
   ;; Distance posts on the dividers: 10, 20 and 30 m from the line, each
   ;; label clear of the post beside it.
   for m in [10,20,30] {
      def f64 x=72.0-float(m)
      for z in [17.5,21.5,25.5,29.5,33.5] {
         _place(r,"Range / Distance post","box","kit_b",[x,0.35,float(z)],[0.12,0.5,0.12],[],true)
      }
      for z in [19.5,23.5,27.5,31.5] { _sign_east(r,to_str(m)+" m",[x,0.12,float(z)+1.15],0.22,"ink") }
   }
   ;; Lane titles hang under the header, readable from the bays.
   def list lanes=[["Precision",19.5],["Steel row",23.5],["Movers",27.5],["Close quarters",31.5]]
   for lane in lanes { _sign_east(r,to_str(lane[0]),[74.16,3.47,float(lane[1])],0.13) }
   ;; Start mats behind the bays: stand on one to run that lane's timed
   ;; drill (engine/world/range/drill.ny keeps the same x and lane centres).
   for lane in lanes {
      _place(r,"Range / Start mat","box","bronze",[76.4,0.108,float(lane[1])],[1.1,0.016,1.1])
      _sign_east(r,"Start",[77.1,0.12,float(lane[1])-0.45],0.2,"ink")
   }
   ;; Close quarters: a door wall, then a window wall, with the mannequins
   ;; standing out of the direct line behind each.
   _kit_wall(r,"Range / CQB door",66.0,31.5,4.0,2.8,false,2)
   _kit_wall(r,"Range / CQB window",60.0,31.5,4.0,2.8,false,1)
   ;; An unlocked exit behind the last target lets the player loop back
   ;; along the outside of the lane without backtracking through the vault puzzle.
   _kit_wall(r,"Range / Exit",43.5,31.5,4.0,2.8,false,2)
   _place(r,"Range / Exit light","box","kit_run",[43.64,2.39,31.5],[0.036,0.07,1.14])
   _stencil(r,"Exit",[45.1,0.109,31.5],0.18)
   _view(r,"Firing range",[77.4,1.75,23.5],[50.0,1.0,23.5],60.0)
}

;; Glowing strips and plaster for the vault room.
fn _bunker_materials(dict r) {
   def light=_surface("Bunker / light strip",[1.0,1.0,1.0,1.0],0.5)
   light["emissiveFactor"]=[1.0,0.92,0.80]
   r["materials"]["bunker_light"]=light
}

;; The vault: the one closed room left, a key puzzle in the drill yard
;; (doors.ny lock 1 in its north wall; the key comes from a vault.ny crate).
fn _vault_room(dict r) {
   ;; The vault: a closed room, x 41..47, z 6..11. Its door (doors.ny, lock 1) is in
   ;; the north wall at x 44.05; the key comes from a crate (vault.ny).
   _place(r,"Vault / North","box","concrete",[42.175,1.6,6.0],[2.65,3.0,0.3],[],true)
   _place(r,"Vault / North","box","concrete",[45.875,1.6,6.0],[2.55,3.0,0.3],[],true)
   _place(r,"Vault / Lintel","box","concrete",[44.05,2.7,6.0],[1.1,0.8,0.3],[],true)
   _place(r,"Vault / South","box","concrete",[44.0,1.6,11.0],[6.3,3.0,0.3],[],true)
   for x in [41.0,47.0] { _place(r,"Vault / Side","box","concrete",[float(x),1.6,8.5],[0.3,3.0,4.7],[],true) }
   _place(r,"Vault / Roof","box","concrete",[44.0,3.2,8.5],[6.3,0.2,5.3],[],true)
   _place(r,"Vault / Light","box","bunker_light",[44.0,3.08,8.5],[3.0,0.04,0.2])
   _place(r,"Vault / Door light","box","bunker_light",[44.05,2.44,5.84],[1.1,0.04,0.04])
   ;; The range's close-quarters door has a keypad (doors.ny CODE); its
   ;; code is on the vault's back wall.
   _label(r,"CQB door code 4172",[44.0,1.7,10.78],0.16,true)
   ;; The hall lamps sit above the roof: a lamp under it lights the room.
   mut list vault_lamps=r["lights"]
   r["lights"]=vault_lamps.append({"name":"Vault / Lamp","type":"point","color":[1.0,0.88,0.70],
         "translation":[44.0,2.85,8.5],"intensity":9.0,"range":6.0})
}

;; Everything in Training: vault, field lab, firing range and drill yard.
fn _training_wing(dict r) {
   _bunker_materials(r)
   _vault_room(r)
   _workyard(r)
   _firing(r)
   _yard(r)
}

;; Lettering is decoration: the walker passes through it (world.build
;; skips nodes whose extras say collide false).
fn _ghost_letters(dict r) {
   for o in r["objects"] {
      def str prim=to_str(o["primitive"]),mat=to_str(o.get("material",""))
      if (prim.len>7 && prim[0:7]=="Sign / ") || (prim.len>9 && prim[0:9]=="Legend / ") || mat=="letter" {
         def ex=o.get("extras",{})
         def dict e=is_dict(ex) ? ex : {}
         e["collide"]=false
         o["extras"]=e
      }
   }
}

;; True for what stays on the meadow: the meadow itself, the coast course
;; and its platforms and springs.
fn _surface_item(str name) bool {
   ;; The bronze sculpture and the park sign stay up on the meadow.
   for pre in ["Landscape /","Prism / Sculpture base","Park / Museum marker","Sign / Nytrix Museum","Sign / Sculpture Park","Garden / Bronze"] {
      if name.len>=pre.len && name[0:pre.len]==pre { return true }
   }
   false
}

fn _island(dict r) {
   r["geometry"]["ridge"]=island.mesh()
   _place(r,"Landscape / Meadow","ridge","meadow",[0.0,0.0,0.0],[1.0,1.0,1.0])
}

;; +Z points towards the visitor in both rows. Rotate a complete study,
;; including its lamps and camera targets, around its display table.
fn _world(list p,f64 side,f64 x) list {
   [x-side*float(p[0]),p[1],32.0+side*(3.52-float(p[2]))]
}

fn _wing(dict r,int bay,f64 pitch,f64 aisle) {
   def f64 side=bay%2==0 ? 1.0 : -1.0
   def f64 x=float(1-(bay>>1))*pitch
   def wing=exhibition.wing(bay)
   def str key="Wing "+wing[0]
   def local={"objects":[],"lights":[],"cameras":[],"materials":r["materials"],"geometry":r["geometry"]}
   labs.populate(local,bay,aisle)
   _view(r,key,_world([4.13,6.25,1.07],side,x),_world([0.0,1.15,-7.76],side,x),51.0)
   for cam in local["cameras"] {
      def placed=_camera(cam["name"],_world(cam["eye"],side,x),_world(cam["target"],side,x),float(cam["fov"]))
      placed["pavilion"]=wing[0]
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

fn _calibration(dict r) {
   ;; Camera faces +Z. Swatches are linear reflectances converted from the
   ;; sRGB patch chart. Equal diameter probes share the same illumination.
   def m=r["materials"]
   def patches=[
      [0.171,0.084,0.058],[0.54,0.305,0.223],[0.122,0.194,0.337],[0.095,0.15,0.049],[0.235,0.216,0.44],[0.097,0.509,0.381],
      [0.8,0.212,0.026],[0.065,0.105,0.392],[0.578,0.059,0.087],[0.111,0.043,0.15],[0.337,0.503,0.048],[0.83,0.381,0.014],
      [0.038,0.05,0.287],[0.044,0.235,0.062],[0.456,0.025,0.038],[0.888,0.589,0.007],[0.533,0.059,0.275],[0.007,0.194,0.352],
      [0.896,0.896,0.888],[0.578,0.578,0.578],[0.352,0.352,0.352],[0.195,0.195,0.195],[0.09,0.09,0.09],[0.035,0.035,0.035]]
   _place(r,"Calibration / Frame foot","box","dark",[-0.41,0.19,-2.86],[2.30,0.18,0.44])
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
         r["rigs"]=stations.append({"variant":"motion","position":[x,0.26,0.0],"exhibit":true})
      }
   }
   _place(r,"Silhouette / Backdrop","box","walkway",[13.84,1.66,3.0],[0.22,3.12,5.0],[],true)
   _place(r,"Silhouette / Dais","box","stone",[12.0,0.18,3.0],[2.0,0.16,2.0],[],true)
   _place(r,"Silhouette / Vessel","flask","brushed",[12.0,0.26,3.0],[3.17,3.17,3.17])
   _calibration(r)
   contact_bay.populate(r,0.10,true)
}

fn _collision_pair(dict r) {
   ;; The same sphere falls on a closed convex pyramid and a hollow bowl.
   def g=r["geometry"]
   ;; Use the fine sphere only for the two balls viewed at arm's length.
   ;; Keep the radius in node scale for both authored and simulated motion.
   g["contact_ball"]=mesh.sphere(64,32)
   r["materials"]["glaze"]=_surface("Dynamics / sea glass",[0.055,0.205,0.244,1.0],0.34,0.09)
   r["materials"]["enamel"]=_surface("Dynamics / saffron",[0.93,0.315,0.044,1.0],0.28,0.06)
   g["pyramid"]=mesh.revolve([[0,0],[0.93,0],[0,0.66]],4)
   g["receiver"]=mesh.revolve([[0,0],[0.68,0],[0.80,0.075],[0.90,0.34],[0.94,0.47],
         [0.945,0.485],[0.939,0.498],[0.925,0.504],[0.908,0.501],[0.89,0.488],
         [0.86,0.45],[0.74,0.27],[0.65,0.178],[0.57,0.13],[0.46,0.096],[0.36,0.085],[0,0.085]],96,true)
   for i in range(2) {
      def f64 z=24.55+3.44*float(i)
      def str key=i==0 ? "Convex" : "Concave"
      _place(r,key+" / Base","bevel","stone",[-30.67,0.19,z],[2.52,0.18,2.8],[],true)
      _place(r,key+" / Profile",i==0 ? "pyramid" : "receiver",i==0 ? "bronze" : "glaze",
         [-30.67,0.28,z],[1,1,1])
      def list objects=r["objects"]
      r["objects"]=objects.append(_object(key+" / Contact sphere","contact_ball","enamel",
            [-30.67,1.82,z+(i==0 ? -0.30 : 0.0)],[0.4,0.4,0.4],
            {"physics":{"mode":1,"shape":"sphere","mass":0.65,"friction":0.62,"bounce":0.025}}))
   }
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
   ;; The graded hill path by the workshop was removed: it blocked the
   ;; walk out to the meadow and taught nothing the terrain does not.
   _place(r,"Range / Prism bed","bevel","stone",[-35.84,0.23,32.0],[3.46,0.26,3.46],[],true)
   for j in range(7) {
      def f64 a=6.28318530718*float(j)/7.0
      def f64 h=1.65+0.65*cos(a)
      _place(r,"Prism Court / Spire","prism",j%2==0 ? "film" : "glass",
         [-35.84+0.81*cos(a),0.36+h*0.5,32.0+0.81*sin(a)],[0.55,h,0.55],[0.0,sin(a*0.5),0.0,cos(a*0.5)])
   }
   for j in range(2) {
      def f64 z=37.0+float(j)*2.1
      def tilt=[0.0,0.0,-0.184,0.982926]
      _place(r,"Range / Incline","box","walkway",[-35.84,0.83,z],[3.6,0.15,1.53],tilt,true)
      ;; All pieces in this family follow the same court relocation.
      ;; Trestles meet the underside of the deck, never the sliding face.
      def str stripe=j==0 ? "copper" : "coat"
      for offset in [-1.46,0.03,1.22] {
         def f64 x= -35.84+float(offset),top=0.83-0.0804-0.388*float(offset)
         _place(r,"Range / Incline foot","box","dark",[x,0.133,z],[0.26,0.066,1.57])
         for side in [-1.0,1.0] {
            _place(r,"Range / Incline support","box","stone",[x,(top+0.15)*0.5,z+0.61*float(side)],[0.14,top-0.15,0.16])
         }
         _place(r,"Range / Incline crossbar","box","dark",[x-0.010,top-0.025,z],[0.15,0.067,1.43],tilt)
      }
      for sign in [-1.0,1.0] {
         def f64 edge=z+0.785*float(sign)
         _place(r,"Range / Incline rail","box","dark",[-35.84,0.83,edge],[3.60,0.17,0.048],tilt)
         _place(r,"Range / Incline stripe","box",stripe,[-35.807,0.917,edge],[3.58,0.019,0.051],tilt)
      }
      ;; The block runs off the lip and lands on the catch bed.
      _place(r,"Range / Incline catch","box","steel",[-33.71,0.166,z],[0.87,0.132,1.53],[],true)
      _place(r,"Range / Incline buffer","box",stripe,[-33.26,0.58,z],[0.03,0.70,1.34],[],true)
      _place(r,"Range / Stop","box","dark",[-33.18,0.66,z],[0.13,1.12,1.53],[],true)
      def obj=_object("Range / Slider","box",j==0 ? "copper" : "stone",[-36.74,1.59,z],[0.58,0.58,0.58],
         {"physics":{"mode":1,"shape":"box","mass":1.0,"friction":j==0 ? 0.02 : 0.94}})
      obj["rotation"]=[0.0,0.0,-0.184,0.982926]
      def list items=r["objects"]
      r["objects"]=items.append(obj)
   }
}

fn _cascade(dict r) {
   ;; The tiles stand on the floor. They
   ;; are animated scenery (kinetics.ny), so they do not collide: a static
   ;; collider kept standing where the tiles had fallen.
   ;; One shared metric mesh. Its bounds match the pivots in kinetics.
   r["geometry"]["cascade_tile"]=mesh.chamfer_box(0.58,1.08,0.10,0.009)
   def f64 ty=0.64
   for i in range(10) {
      mut dict ex={"test":"edgePivot","delaySeconds":0.50+float(i)*0.14}
      ex["collide"]=false
      def tile=_object("Cascade / Tile "+to_str(i+1),"cascade_tile",i==0 || i==9 ? "enamel" : i%2==0 ? "wall" : "glaze",
         [-31.12,ty,37.42+0.30*float(i)],[1,1,1],ex)
      def list items=r["objects"]
      r["objects"]=items.append(tile)
   }
   _view(r,"Cascade",[-27.45,2.66,41.65],[-31.12,0.86,39.17],46.0)
   _view(r,"Dynamics court",[-27.3,6.54,32.50],[-35.58,0.98,32.5],67.0)
}

;; The dynamics court (orrery, prisms, contact pair, friction ramps,
;; cascade and its legend wall) moved from the crowded west end of the
;; avenue (z 24..40) to the empty south-west floor of the hall, on one grid:
;; columns x -35, -28.5, -22, rows z -7.5 and 0.5. [prefix, dx, dz]; the
;; first match wins. Children of a parent keep their local offsets.
fn _court_moves() list {
   [["Range / Legend wall",0.0,-34.5],["Range / Upper reveal",0.0,-34.5],
      ["Range / terrace",0.0,0.0],
      ["Range / Orrery base",0.84,-33.0],["Orrery / ",0.84,-33.0],
      ["Convex / ",2.17,-33.79],["Concave / ",2.17,-33.79],
      ["Range / Prism bed",0.84,-31.5],["Prism Court / ",0.84,-31.5],
      ["Range / Incline",7.34,-37.5],["Range / Stop",7.34,-37.5],["Range / Slider",7.34,-37.5],
      ["Cascade / ",9.12,-46.68]]
}

fn _starts(str name,str pre) bool { name.len>=pre.len && name[0:pre.len]==pre }

;; Compact hall: the court fills the north-west corner, x -27..-8.3 and
;; z -12.6..-2.2, in four columns: orrery over prisms (x -23.5), convex
;; over concave (-19), the friction ramps (-14.4) and the cascade (-9.6).
fn _court_extra(str name) list {
   for pre in ["Range / Orrery base","Orrery / "] { if _starts(name,pre) { return [11.5,-2.1] } }
   for pre in ["Range / Prism bed","Prism Court / "] { if _starts(name,pre) { return [11.5,-5.5] } }
   for pre in ["Convex / ","Concave / "] { if _starts(name,pre) { return [9.5,-0.46] } }
   for pre in ["Range / Incline","Range / Stop","Range / Slider"] { if _starts(name,pre) { return [14.1,-7.55] } }
   if _starts(name,"Cascade / ") { return [12.4,0.0] }
   [0.0,0.0]
}

fn _move_court(dict r) {
   def moves=_court_moves()
   def dict parents=r.get("parents",{})
   for obj in r["objects"] {
      def str name=to_str(obj["name"])
      if parents.contains(name) { continue }
      for m in moves {
         if !_starts(name,to_str(m[0])) { continue }
         def t=obj["translation"]
         if name=="Range / terrace" {
            ;; The floor pad goes with the court, sized to the new grid.
            obj["translation"]=[-17.65,float(t[1]),-7.4]
            obj["scale"]=[18.7,0.2,10.4]
         } else {
            def list ex=_court_extra(name)
            obj["translation"]=[float(t[0])+float(m[1])+float(ex[0]),float(t[1]),float(t[2])+float(m[2])+float(ex[1])]
            if name=="Range / Legend wall" { def sc=obj["scale"] obj["scale"]=[float(sc[0]),float(sc[1]),15.0] }
            if name=="Range / Upper reveal" { def sc=obj["scale"] obj["scale"]=[float(sc[0]),float(sc[1]),11.0] }
         }
         break
      }
   }
   ;; The views that frame these exhibits move with them.
   for cam in r["cameras"] {
      def str name=to_str(cam["name"])
      mut f64 dx=0.0,dz=0.0
      mut bool hit=true
      if name=="Orrery" { dx=12.34 dz= -35.1 }
      elif name=="Friction ramps" { dx=21.44 dz= -45.05 }
      elif name=="Cascade" { dx=21.52 dz= -46.68 }
      elif name=="Dynamics court" { dx=15.0 dz= -41.0 }
      else { hit=false }
      if hit {
         def e=cam["eye"],g=cam["target"]
         cam["eye"]=[float(e[0])+dx,float(e[1]),float(e[2])+dz]
         cam["target"]=[float(g[0])+dx,float(g[1]),float(g[2])+dz]
      }
   }
}

;; Rotate the display groups that stood behind wings A, C and E (they
;; faced the dead strip past the wing walls) half a turn about their own
;; centre so they face the hall, all flush on the south wall. Wings A, C
;; and E lose their freestanding back wall (0.6 m in front of the box wall,
;; a second wall): fins, hood and glow slot go, the title band moves up
;; onto the box wall above the panels.
;; Then clip the floor slabs to the box and drop what is left outside it.
fn _turn(list p,f64 z) list {
   ;; Comparator groups sit on axes x -17.85/-5.3/0/5.3/17.85; the three on
   ;; wing axes move to free wall between the wings (x -11.5, 11.5, 23).
   def list from=[-17.85,-5.3,0.0,5.3,17.85]
   def list to=[-11.5,-5.3,11.5,5.3,23.0]
   mut int k=0
   mut f64 best=1.0e9
   for i in range(5) { def f64 d=abs(float(p[0])-float(from[i])) if d<best { best=d k=i } }
   def f64 cx=float(from[k])
   ;; Half a turn about the group axis, panel back flush on the wall.
   def f64 zm=z>51.5 ? 51.28 : 50.4
   [2.0*cx-float(p[0])+float(to[k])-cx,p[1],2.0*zm-float(p[2])]
}

;; A wall study of wing A, C or E that hung on the wing's back wall.
fn _on_wing_wall(f64 x,f64 y,f64 z) bool {
   if z<48.6 || z>=50.05 || y>4.5 || y< -1.5 { return false }
   for c in [-exhibition.PITCH,0.0,exhibition.PITCH] { if abs(x-float(c))<3.2 { return true } }
   false
}

fn _behind_wing(f64 x,f64 y,f64 z,f64 x0) bool { z>50.1 && z<53.5 && x>x0+1.0 && x<22.5 && y<4.5 && y> -1.5 }

fn _fit_hall(dict r) {
   def list hb=_hall()
   ;; Stage one works in the old frame (south wall at z 50.65); stage two
   ;; (_cube) moves the workshop onto the north wall and everything south
   ;; of it 8 m north.
   def f64 x0=float(hb[0]),z1=float(hb[3])+8.0
   mut list keep=[]
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      def list t=o["translation"]
      def f64 x=float(t[0]),y=float(t[1]),z=float(t[2])
      def list sc=o["scale"]
      def bool slab=y<0.2 && float(sc[1])<=0.7 && min(float(sc[0]),float(sc[2]))>=1.5 && max(float(sc[0]),float(sc[2]))>=3.0
      def bool hall_item=x<27.3 && x>x0-17.0 && z<z1+8.0 && z> -14.0 && y> -1.5 && y<9.0 && !_starts(nm,"Museum hall /")
      if hall_item && !slab && !_starts(nm,"Wing ") && !_starts(nm,"Sign / ") && _on_wing_wall(x,y,z) {
         o["translation"]=[x,y,z+0.7]
         keep=keep.append(o)
         continue
      }
      if hall_item && !slab && _behind_wing(x,y,z,x0) {
         o["translation"]=_turn(t,z)
         def q=o.get("rotation",[0.0,0.0,0.0,1.0])
         o["rotation"]=[q[2],q[3],0.0-float(q[0]),0.0-float(q[1])]
         keep=keep.append(o)
         continue
      }
      ;; Floor tiling: the workshop foundation starts where the court
      ;; terrace ends (they were coplanar over x -17..-9.9), and the east
      ;; concourse runs on to the west wall under the court's edge.
      if nm=="Foundation" { o["translation"]=[0.2,y,-7.5] o["scale"]=[54.4,float(sc[1]),11.0] keep=keep.append(o) continue }
      if nm=="East concourse" { o["translation"]=[0.1,y,z] o["scale"]=[54.2,float(sc[1]),float(sc[2])] keep=keep.append(o) continue }
      if hall_item && slab {
         ;; Clip west and south edges to the box.
         def f64 w=float(sc[0]),d=float(sc[2])
         mut f64 a=x-w*0.5
         def f64 b=x+w*0.5
         def f64 c=z-d*0.5
         mut f64 e=z+d*0.5
         if b<=x0 || c>=z1 { continue }
         if a<x0 { a=x0 }
         if e>z1 { e=z1 }
         o["translation"]=[(a+b)*0.5,y,(c+e)*0.5]
         o["scale"]=[b-a,float(sc[1]),e-c]
         keep=keep.append(o)
         continue
      }
      if hall_item && (x<x0 || z>z1) { continue }
      keep=keep.append(o)
   }
   r["objects"]=keep
   for section in ["cameras","details"] {
      for cam in r[section] {
         if cam.get("compact_turned",false) { continue }
         def g=cam["target"]
         def f64 tz=float(g[2])
         if _behind_wing(float(g[0]),float(g[1]),tz,x0) {
            cam["target"]=_turn(g,tz)
            cam["eye"]=_turn(cam["eye"],tz)
            cam["compact_turned"]=true
         } elif _on_wing_wall(float(g[0]),float(g[1]),tz) {
            def e=cam["eye"]
            cam["target"]=[g[0],g[1],tz+0.7]
            cam["eye"]=[e[0],e[1],float(e[2])+0.7]
            cam["compact_turned"]=true
         }
      }
   }
   for light in r["lights"] {
      if !light.contains("translation") { continue }
      def p=light["translation"]
      def f64 tz=float(p[2])
      if _on_wing_wall(float(p[0]),float(p[1]),tz) { light["translation"]=[p[0],p[1],tz+0.7] continue }
      if !_behind_wing(float(p[0]),float(p[1]),tz,x0) { continue }
      light["translation"]=_turn(p,tz)
      if light.contains("rotation") { def q=light["rotation"] light["rotation"]=[q[2],q[3],0.0-float(q[0]),0.0-float(q[1])] }
   }
   _cube(r)
}

fn _rect_minus(list a,list h) list {
   def f64 ax0=float(a[0]),ax1=float(a[1]),az0=float(a[2]),az1=float(a[3])
   def f64 hx0=float(h[0]),hx1=float(h[1]),hz0=float(h[2]),hz1=float(h[3])
   if hx1<=ax0 || hx0>=ax1 || hz1<=az0 || hz0>=az1 { return [a] }
   mut list out=[]
   def f64 mz0=max(az0,hz0),mz1=min(az1,hz1)
   if hz0-az0>0.05 { out=out.append([ax0,ax1,az0,hz0]) }
   if az1-hz1>0.05 { out=out.append([ax0,ax1,hz1,az1]) }
   if hx0-ax0>0.05 { out=out.append([ax0,hx0,mz0,mz1]) }
   if ax1-hx1>0.05 { out=out.append([hx1,ax1,mz0,mz1]) }
   out
}

;; Pieces that only backed a display that now hangs on a real wall. The
;; open lab has no hall walls, so the workshop backdrops (under the
;; Surface / Motion / Contacts lintels and signs), the sample wall, the
;; silhouette screen and the statue bays' reveal slabs (under the west
;; cornices) stay: without them those pieces float.
fn _backing(str nm,f64 x) bool {
   _=x
   for k in ["Calibration / Back","Range / Legend wall","Range / Upper reveal"] { if nm==k { return true } }
   false
}

;; Where a hall piece goes in stage two: [dx, dz, turn] where turn 1 means
;; half a turn first (see _cube_place). Name rules first, then regions.
fn _cube_rule(str nm,f64 x,f64 z) list {
   if _starts(nm,"Calibration / ") || _starts(nm,"Patch ") || nm=="Reflectance chart" { return [0.0,0.0,2.0] }
   if _starts(nm,"Silhouette / ") || nm=="Museum / Silhouette" { return [13.47,-10.0,0.0] }
   if x> -9.0 && x<21.0 && z> -6.8 && z<5.5 {
      if nm=="Sign / Surface" || nm=="Sign / Motion" || nm=="Sign / Contacts" { return [6.2,-11.22,0.0] }
      if _starts(nm,"Sample / ") { return [6.2,-11.405,0.0] }
      return [6.2,-11.0,0.0]
   }
   if z>5.5 { return [0.0,-8.0,0.0] }
   [0.0,0.0,0.0]
}

fn _cube_place(list p,list rule,bool probe=false) list {
   def f64 x=float(p[0]),z=float(p[2])
   def int turn=int(float(rule[2]))
   if turn==2 {
      ;; Calibration: on the north wall's east end, facing the hall; the
      ;; patch frame flush, the probes 0.45 m out.
      def f64 zm=probe ? -7.755 : -7.9
      return [25.45-x,p[1],2.0*zm-z]
   }
   [x+float(rule[0]),p[1],z+float(rule[1])]
}

fn _cube_piece(str nm,f64 x,f64 y,f64 z) bool {
   x<27.3 && x> -44.0 && z> -14.0 && z<62.0 && y> -1.5 && y<9.0 && !_starts(nm,"Museum hall /") && !_starts(nm,"Entrance /") &&
   !_surface_item(nm) && !_starts(nm,"Course /") && !_starts(nm,"Spring /")
}

fn _cube(dict r) {
   def dict parents=r.get("parents",{})
   mut list keep=[]
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      def list t=o["translation"]
      def f64 x=float(t[0]),y=float(t[1]),z=float(t[2])
      if parents.contains(nm) || !_cube_piece(nm,x,y,z) { keep=keep.append(o) continue }
      if _backing(nm,x) { continue }
      def list sc=o["scale"]
      def bool slab=y<0.2 && float(sc[1])<=0.7 && min(float(sc[0]),float(sc[2]))>=1.5 && max(float(sc[0]),float(sc[2]))>=3.0
      if nm=="Foundation" { keep=keep.append(o) continue }
      mut list rule=_cube_rule(nm,x,z)
      ;; Floor slabs under the workshop stay; only the south shift moves slabs.
      if slab && float(rule[1])!= -8.0 { keep=keep.append(o) continue }
      def bool probe=_starts(nm,"Calibration / ") && !_starts(nm,"Calibration / Frame")
      o["translation"]=_cube_place(t,rule,probe)
      if float(rule[2])>1.5 {
         def q=o.get("rotation",[0.0,0.0,0.0,1.0])
         o["rotation"]=[q[2],q[3],0.0-float(q[0]),0.0-float(q[1])]
      }
      keep=keep.append(o)
   }
   r["objects"]=keep
   for section in ["cameras","details"] {
      for cam in r[section] {
         if cam.get("cube_moved",false) { continue }
         def g=cam["target"]
         def str cn=to_str(cam["name"])
         if float(cam["eye"][1])>20.0 || cn.len>=9 && cn[0:9]=="Island / " { continue }
         if !_cube_piece(cn,float(g[0]),float(g[1]),float(g[2])) { continue }
         def list rule=_cube_rule(cn,float(g[0]),float(g[2]))
         cam["target"]=_cube_place(g,rule,false)
         cam["eye"]=_cube_place(cam["eye"],rule,false)
         cam["cube_moved"]=true
      }
   }
   for light in r["lights"] {
      if !light.contains("translation") { continue }
      def p=light["translation"]
      if !_cube_piece(to_str(light.get("name","")),float(p[0]),float(p[1]),float(p[2])) { continue }
      light["translation"]=_cube_place(p,_cube_rule(to_str(light.get("name","")),float(p[0]),float(p[2])),false)
   }
   for list_name in ["exhibits","rigs"] {
      for item in r[list_name] {
         def p=item["position"]
         if !_cube_piece("",float(p[0]),float(p[1]),float(p[2])) { continue }
         item["position"]=_cube_place(p,_cube_rule("",float(p[0]),float(p[2])),false)
      }
   }
}

fn create(dict options={}) dict {
   "Build an editable island or lab with generated exhibits, in metres."
   def f64 spacing=clamp(float(options.get("spacing",5.65)),3.6,6.15)
   def f64 aisle=clamp(float(options.get("aisle",5.2)),4.9,5.75)
   def f64 pedestal=clamp(float(options.get("pedestal_height",0.72)),0.2,1.2)
   def f64 model_size=clamp(float(options.get("exhibit_size",1.56)),0.5,2.1)
   def f64 pitch=exhibition.PITCH
   def dict materials={
      "floor":_surface("Porcelain / warm mineral",[0.39,0.37,0.34,1.0],0.85),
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
   materials["concrete"]=_surface("Cast concrete",[0.70,0.69,0.66,1.0],0.87)
   materials["cove"]=_surface("Opal glass",[0.94,0.91,0.84,1.0],0.56)
   materials["cove"]["emissiveFactor"]=[1.0,0.94,0.82]
   materials["white"]=_surface("White / 90 percent",[0.9,0.9,0.9,1.0],0.61)
   materials["grey"]=_surface("Grey / 18 percent",[0.18,0.18,0.18,1.0],0.61)
   materials["ink"]=_surface("Carbon / 2 percent",[0.02,0.02,0.02,1.0],0.56)
   ;; One quiet palette: warm whites, pale stone, graphite. The gallery
   ;; panels were a dark teal slate that broke it up.
   materials["mineral"]=_surface("Gallery / honed stone",[0.44,0.42,0.39,1.0],0.86)
   materials["meadow"]=_surface("Landscape / Meadow",[0.13,0.22,0.05,1.0],0.96)
   if options.get("live_ground",false) {
      ;; The grass shader paints this surface; keep the mesh for collision.
      materials["meadow"]["alphaMode"]="MASK"
      materials["meadow"]["pbrMetallicRoughness"]["baseColorFactor"]=[0.0,0.0,0.0,0.0]
   }
   materials["wood"]=_surface("Ladder / oiled pine",[0.62,0.40,0.21,1.0],0.68)
   materials["bronze"]=_surface("Prism / Satin bronze",[0.47,0.21,0.092,1.0],0.32,0.82)
   materials["letter"]=_surface("Wayfinding / ivory",[0.98,0.94,0.81,1.0],0.42)
   materials["letter"]["emissiveFactor"]=[0.35,0.29,0.19]
   def dict r={"name":"Museum","version":3,"materials":materials,"objects":[],"exhibits":[],"rigs":[],"cameras":[],"details":[],"geometry":{},
      "lights":[{"name":"Sun / south west","type":"directional","color":[1.0,0.945,0.84],"intensity":3.4,
            "rotation":[-0.46194,-0.331414,-0.191342,0.800103]}]}
   if options.get("lab",false) {
      ;; Light across the calibration lane. At 60 degrees the camera
      ;; looked straight down the shadow of each successive riser.
      r["lights"][0]["rotation"]=[-0.3276947, -0.50134288, -0.21280742, 0.77200033]
      _halls(r,spacing,aisle,pedestal,model_size,pitch)
      _lab(r)
      _finish(r,options)
      return r
   }
   ;; The terrain scene: the island and its meadow, nothing built on it.
   ;; Play starts where the hatch path used to, looking south over it.
   ;; A playable island still needs a walker. Terrain has no exhibit rig.
   r["terrain"]=true
   r["rigs"]=[{"variant":"motion","position":[-3.0,0.0,-20.0]}]
   _island(r)
   _view(r,"Terrain Entry",[-3.0,1.0,-20.0],[-3.0,-0.8,-10.1],54.0)
   _view(r,"Island / Beach",[-58.0,1.6,62.0],[-80.0,-1.6,86.0],62.0)
   _view(r,"Island / Shoreline",[62.0,3.0,70.0],[20.0,1.0,86.0],62.0)
   _view(r,"Island / Course",[25.0,7.5,58.0],[11.0,2.0,88.0],64.0)
   _view(r,"Island / Air",[95.0,62.0,150.0],[0.0,0.0,22.0],52.0)
   _finish(r,options)
   r
}

;; The test halls, unburied on the lab floor: the museum hall (rendering,
;; materials and physics exhibits) and, through its east portals, the
;; training wing (_training_wing).
;; What the open plan drops from the old hall builders: their architecture
;; (loggia, skylight frames, footings) and the patchwork of floor slabs the
;; exhibits stood on; the zone pads (_plaza) replace the floors.
fn _hall_leftover(dict o) bool {
   def str nm=to_str(o["name"])
   for pre in ["Museum hall /","Bunker /","Course hall /","Island /","Loggia /","Gallery / Skylight",
      "Crossing","Foundation","East concourse","Central promenade","Park / Concrete terrace","Arcade / terrace",
      "Forms / terrace","Range / terrace","Arrival / landing","Inset guide","Route lane"] {
      if _starts(nm,pre) { return true }
   }
   false
}

fn _wayfinding(dict r) {
   ;; Both faces read in the direction of approach. Keep the signs on
   ;; the shoulders of the lanes, outside the takeoff and landing areas.
   for mark in plan.markers() {
      def row=plan.zone(to_str(mark[0]))
      def str code=mark[1],label=row[1],ink=mark[4]
      def f64 x=float(mark[2]),z=float(mark[3])
      def f64 base=bool(row[3]) || mark[0]=="training" ? plan.PAD_TOP : 0.0
      def f64 y=base+1.50
      _place(r,"Plaza / Marker "+code,"box","dark",[x,y,z],[4.4,1.24,0.12],[],true)
      for side in [-1.0,1.0] {
         _place(r,"Plaza / Leg","box","kit_b",[x+1.91*float(side),base+0.44,z],[0.12,0.88,0.12],[],true)
         _label(r,label,[x+0.40*float(side),y-0.115,z+0.068*float(side)],0.26,float(side)<0.0,3.18)
         _label(r,code,[x-1.74*float(side),y-0.14,z+0.068*float(side)],0.31,float(side)<0.0)
         _place(r,"Calibration / Marker divider","box",ink,[x-1.35*float(side),y,z+0.067*float(side)],[0.034,0.74,0.01])
      }
      _place(r,"Calibration / Marker cap","box",ink,[x,y+0.66,z],[4.4,0.08,0.13])
   }
}

;; Pads, approach lanes and kerbs share the same boundaries as the
;; station map. Open a gate wherever a walkway meets a raised pad.
fn _kerb(dict r,list strip) {
   mut list parts=[strip]
   for w in plan.paths() {
      mut list next=[]
      for q in parts { next=next.extend(_rect_minus(q,w)) }
      parts=next
   }
   ;; Sunk 5 cm: at floor level the bevelled foot showed a line of floor.
   for q in parts {
      def f64 x0=float(q[0]),x1=float(q[1]),z0=float(q[2]),z1=float(q[3])
      _place(r,"Plaza / Kerb","box","dark",[(x0+x1)*0.5,0.06,(z0+z1)*0.5],[x1-x0,0.22,z1-z0],[],true)
   }
}

fn _verges(dict r) {
   ;; Paving in the gaps between pads and walkways. Bare white floor showed
   ;; there as slivers and made the plan read as loose sheets of paper.
   for rect in [[-33.88,-32.12,16.12,43.62],[28.12,30.5,-14.12,43.62],[34.5,37.88,-14.12,43.62],[-28.12,-20.0,-23.0,-18.0]] {
      mut list parts=[rect]
      for w in plan.paths() {
         mut list next=[]
         for q in parts { next=next.extend(_rect_minus(q,w)) }
         parts=next
      }
      for q in parts {
         def f64 x0=float(q[0]),x1=float(q[1]),z0=float(q[2]),z1=float(q[3])
         _place(r,"Plaza / Edge","box","mineral",[(x0+x1)*0.5,-0.015,(z0+z1)*0.5],[x1-x0,0.07,z1-z0])
      }
   }
}

fn _plaza(dict r) {
   def f64 top=plan.PAD_TOP
   for z in plan.zones() {
      def list b=z[2]
      def f64 x0=float(b[0]),x1=float(b[1]),z0=float(b[2]),z1=float(b[3])
      def f64 cx=(x0+x1)*0.5,cz=(z0+z1)*0.5,w=x1-x0,d=z1-z0
      def str label=to_str(z[1])
      if bool(z[3]) {
         _place(r,"Plaza / "+label+" / Pad","box","floor",[cx,top-0.1,cz],[w,0.2,d],[],true)
         for edge in [z0-0.06,z1+0.06] { _kerb(r,[x0-0.12,x1+0.12,edge-0.06,edge+0.06]) }
         for edge in [x0-0.06,x1+0.06] { _kerb(r,[edge-0.06,edge+0.06,z0,z1]) }
      }
   }
   _verges(r)
   ;; Recessed shoulders stop at each threshold. Keep the centre clear.
   for door in [[0.0,-14.0,2.0,-1.0],[8.4,43.5,1.25,1.0]] {
      for side in [-1.0,1.0] {
         def f64 x=float(door[0])+float(side)*(float(door[2])-0.10)
         _place(r,"Plaza / Gallery approach","box","kit_climb",[x,0.005,float(door[1])+float(door[3])*1.0],[0.12,0.01,2.0])
      }
   }
   for side in [-1.0,1.0] {
      _place(r,"Plaza / Hall approach","box","kit_run",[-33.08,0.005,31.5+float(side)*1.90],[1.84,0.01,0.12])
   }
   _view(r,"Lab / Plan",[6.0,125.0,-18.0],[6.0,0.0,-18.5],60.0)
}

;; Partition the floor instead of laying a 15 mm decal over it. At a
;; 40 mm near plane the two depths already quantise together at 124 m.
;; Each tile owns its top face and its collision surface, including every
;; crossing. Keep the edges square so the partition cannot open a seam.
fn _floor_tiles(list ways) list {
   mut list floor=[[-480.0,480.0,-480.0,480.0]],walk=[]
   for w in ways {
      mut list next=[]
      for q in floor {
         def f64 x0=max(float(q[0]),float(w[0])),x1=min(float(q[1]),float(w[1]))
         def f64 z0=max(float(q[2]),float(w[2])),z1=min(float(q[3]),float(w[3]))
         if x0<x1 && z0<z1 { walk=walk.append([x0,x1,z0,z1]) }
         next=next.extend(_rect_minus(q,w))
      }
      floor=next
   }
   [floor,walk]
}

def f64 PLAIN=6000.0

fn _lab_floor(dict r) {
   def tiles=_floor_tiles(plan.paths())
   ;; Basics is a pad like the others, but level with the floor: the spawn,
   ;; steps and pool keep their heights.
   def list pad=plan.zone("basics")[2]
   mut list open=[],basics=[]
   for q in tiles[0] {
      open=open.extend(_rect_minus(q,pad))
      def f64 x0=max(float(q[0]),float(pad[0])),x1=min(float(q[1]),float(pad[1]))
      def f64 z0=max(float(q[2]),float(pad[2])),z1=min(float(q[3]),float(pad[3]))
      ;; The pool is sunk through the pad.
      if x0<x1 && z0<z1 { basics=basics.extend(_rect_minus([x0,x1,z0,z1],plan.pool_pit())) }
   }
   ;; These rectangles have their own driveable top triangles. Recess
   ;; the backup floor instead of drawing two almost coplanar surfaces.
   def city=plan.CITY()
   for rect in plan.driving_pads() {
      mut list rest=[]
      for q in open { rest=rest.extend(_rect_minus(q,rect)) }
      open=rest
      def f64 x0=float(rect[0]),x1=float(rect[1]),z0=float(rect[2]),z1=float(rect[3])
      ;; The static spawn solver can see this bed before it borrows
      ;; the road tree. Keep the lower cap above the city deck then.
      def f64 bed=x0==float(city[0]) && z0==float(city[2]) ? -0.075 : -0.295
      _place(r,"Lab / Road bed","box","dark",[(x0+x1)*0.5,bed,(z0+z1)*0.5],[x1-x0,0.09,z1-z0])
   }
   for q in basics {
      def f64 x0=float(q[0]),x1=float(q[1]),z0=float(q[2]),z1=float(q[3])
      _place(r,"Plaza / Basics / Pad","box","floor",[(x0+x1)*0.5,-0.17,(z0+z1)*0.5],[x1-x0,0.34,z1-z0])
   }
   ;; Past the partition the same floor runs on to the horizon in a few huge
   ;; slabs: same finish, light and collision, so the plain has no edge to
   ;; see or to fall off. effectshall.horizon fades it into the sky.
   mut list plain=[[-PLAIN,PLAIN,-PLAIN,-480.0],[-PLAIN,PLAIN,480.0,PLAIN],[-PLAIN,-480.0,-480.0,480.0],[480.0,PLAIN,-480.0,480.0]]
   for rect in plan.driving_pads() {
      mut list rest=[]
      for q in plain { rest=rest.extend(_rect_minus(q,rect)) }
      plain=rest
   }
   for q in plain {
      def f64 x0=float(q[0]),x1=float(q[1]),z0=float(q[2]),z1=float(q[3])
      _place(r,"Lab / Plain","box","walkway",[(x0+x1)*0.5,-0.17,(z0+z1)*0.5],[x1-x0,0.34,z1-z0])
   }
   for i in range(2) {
      def list part=i==0 ? open : tiles[1]
      for q in part {
         def f64 x0=float(q[0]),x1=float(q[1]),z0=float(q[2]),z1=float(q[3])
         _place(r,i==0 ? "Lab / Floor" : "Plaza / Walk","box",i==0 ? "walkway" : "dark",
            [(x0+x1)*0.5,-0.17,(z0+z1)*0.5],[x1-x0,0.34,z1-z0])
      }
   }
}

fn _halls(dict r,f64 spacing,f64 aisle,f64 pedestal,f64 model_size,f64 pitch) {
   _view(r,"Museum Overlook",[58.0,51.5,57.0],[-2.2,0.5,27.0],50.0)
   _view(r,"Museum hall / Entry",[24.65,2.2,22.2],[-24.5,1.39,22.2],54.0)
   _view(r,"Museum / East concourse",[-12.0,2.2,6.7],[0.3,1.25,1.7],56.0)
   _view(r,"Museum / Materials laboratory",[-5.0,1.74,3.08],[-5.0,1.78,-1.55],49.0)
   _bunker_materials(r)
   def list names=model_names()
   ;; Face the visitors. The sword runs across the plinth, broadside.
   def list angles=[-0.29,-1.570796327,-0.23,0.27]
   for i in range(names.len) {
      def str name=to_str(names[i])
      def f64 z=32.0+(float(i)-0.5*float(names.len-1))*spacing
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
      if name=="Katana" { _sword_stand(r,z,y,model_size) }
      def f64 bottom=name=="Katana" ? y+0.17*model_size/1.04 : y
      r["exhibits"]=exhibits.append({"name":name,"asset":"ny:"+name,"position":[-25.46,bottom,z],
            "size":model_size,"yaw":1.570796327+yaw})
      def f64 focus=name=="Katana" ? 0.055 : (name=="Medkit" ? 0.32 : 0.48)
      _view(r,name+" / Exhibit",[-22.85,bottom+model_size*(focus+0.29),z+0.24],[-25.46,bottom+model_size*focus,z],name=="Katana" ? 32.0 : 46.0)
   }
   for bay in range(6) { _wing(r,bay,pitch,aisle) }
   _range(r)
   _workshop(r)
   _view(r,"Orrery",[-33.11,2.8,27.2],[-35.84,1.73,25.5],45.0)
   _view(r,"Rebound gauges",[-pitch+0.955,1.91,25.89],[-pitch+0.955,1.74,23.30],43.0)
   _view(r,"Layered promenade",[22.5,1.54,30.2],[-21.0,1.56,30.2],53.0)
   _view(r,"Classic Forms",[-3.5,10.36,32.0],[-25.46,1.0,32.0],63.0)
   _view(r,"Museum / Campus",[49.5,49.5,2.0],[0.25,0.0,26.0],53.0)
   ;; Through the ladder-axis doorway into the B/D/F gallery.
   _view(r,"Museum / From the lab",[2.35,1.64,4.0],[-5.2,1.6,20.0],51.0)
   _view(r,"Museum / Silhouette",[8.93,1.48,3.0],[12.0,1.35,3.0],47.0)
   _view(r,"Friction ramps",[-32.15,2.75,38.0],[-35.84,0.97,38.0],54.0)
   _view(r,"Museum / South terrace",[25.2,1.62,30.6],[0.0,1.2,32.0],52.0)
   _view(r,"Motion Lab",[1.91,1.36,3.1],[1.55,1.17,0.0],43.0)
   _view(r,"Motion / Portrait",[2.28,1.64,1.35],[1.55,1.62,0.0],35.0)
   def list gallery=r["cameras"]
   r["cameras"]=gallery.extend(r["details"])
   _cascade(r)
   _move_court(r)
   _view(r,"Skin and morph study",[-pitch-0.92,1.78,25.52],[-pitch-0.92,1.56,23.30],49.0)
   _view(r,"Cam_07_Park_Walk",[11.0,1.68,6.6],[11.0,1.32,32.0],54.0)
   _view(r,"Contacts",[10.0,1.91,3.54],[10.32,1.67,-0.65],57.0)
   _view(r,"Reflectance chart",[1.67,1.56,-8.25],[1.67,1.08,-2.91],44.0)
   _view(r,"Material library",[-1.88,1.62,0.07],[-5.33,1.56,-1.42],49.0)
   _view(r,"Skylight gallery",[-7.24,1.72,2.85],[8.8,1.66,0.08],61.0)
   collection.populate(r)
   comparators.populate(r)
   studies.populate(r)
   ;; On the A/C/E side of the z 24.1 partition (32.1 before the 8 m shift).
   _view(r,"Promenade / Shadow intervals",[16.6,1.53,33.0],[-7.0,2.1,34.2],58.0)
   _view(r,"Forms / Oblique light",[-22.28,1.60,9.17],[-25.12,1.66,17.92],54.0)
   _fit_hall(r)
   _view(r,"Prism Court",[-20.2,2.1,-2.3],[-23.5,1.0,-5.0],50.0)
   _view(r,"Convex and concave",[-21.4,2.3,-4.2],[-19.0,0.7,-8.0],57.0)
   _training_wing(r)
   ;; What once stood up on the meadow over the halls (sculpture, park
   ;; sign) has no place in the lab.
   mut list keep=[]
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      if _surface_item(nm) { continue }
      if _hall_leftover(o) { continue }
      ;; The workshop's samples, signs and lintels sit on the plane the hall
      ;; wall had (z -13.0); stand the backdrops right behind them, and the
      ;; sample wall (which stood in front of that plane) would bury the
      ;; sample spheres.
      if nm=="Sample wall" { continue }
      if nm=="Surface / Backdrop" || nm=="Motion / Backdrop" || nm=="Contacts / Backdrop" ||
      nm=="Surface / Lintel" || nm=="Motion / Lintel" || nm=="Contacts / Lintel" {
         def list t=o["translation"]
         if float(t[2])< -12.0 { o["translation"]=[t[0],t[1],-13.17] }
      }
      if _surface_bay(nm,o["translation"]) {
         def list t=o["translation"]
         o["translation"]=[float(t[0])+SURFACE_DX,t[1],t[2]]
      }
      keep=keep.append(o)
   }
   r["objects"]=keep
   for section in ["cameras","details"] {
      for cam in r[section] {
         if !_surface_bay("",cam["target"]) { continue }
         def e=cam["eye"],g=cam["target"]
         cam["eye"]=[float(e[0])+SURFACE_DX,e[1],e[2]]
         cam["target"]=[float(g[0])+SURFACE_DX,g[1],g[2]]
      }
   }
   _plaza(r)
   exhibition.install(r,float(_hall()[3]))
   effectshall.install(r)
   halls.install(r)
}

;; The Surface backdrop stood across the walkway from the spawn grid
;; (plan.paths, x -2 .. 2), so the north entry ran into its back. It moves
;; west onto the open wall line: the walk now enters between the Surface
;; and Motion backdrops.
def f64 SURFACE_DX= -6.5

fn _surface_bay(str nm,list t) bool {
   def f64 x=float(t[0]),z=float(t[2])
   if z> -12.0 || z< -13.6 || x< -2.0 || x>4.2 { return false }
   nm=="" || nm=="Surface / Backdrop" || nm=="Surface / Lintel" || nm=="Sign / Surface" || _starts(nm,"Sample / ")
}

fn _finish(dict r,dict options) {
   ;; Thin floor decals (pads, stripes, grid lines) authored lying on a floor
   ;; plane (0 or the 0.1 pad top) share that plane with it and z-fight
   ;; without reverse-Z: lift each so its bottom clears the plane by 4 mm.
   for o in r["objects"] {
      if to_str(o["primitive"])!="box" { continue }
      def list sc=o["scale"]
      def f64 h=float(sc[1])
      if h>0.012 || float(sc[0])<0.2 && float(sc[2])<0.2 { continue }
      def list t=o["translation"]
      def f64 bottom=float(t[1])-h*0.5
      for plane in [0.0,0.1] {
         if bottom>plane-0.003 && bottom<plane+0.004 { o["translation"]=[t[0],plane+0.004+h*0.5,t[2]] }
      }
   }
   ;; Grid and cast-form textures read only on flat faces: concrete beams
   ;; are plain boxes, and the projected UVs are baked before the chamfer
   ;; and the merge see the pieces (both skip them, the merge keeps UVs).
   for o in r["objects"] {
      def str m=to_str(o.get("material",""))
      if to_str(o["primitive"])=="bevel" && (m=="concrete" || m=="concrete / under") { o["primitive"]="box" }
   }
   prototype.prepare(r)
   r["prepared"]=true
   _chamfer(r)
   _ghost_letters(r)
   ;; museum:pieces (options.merge false) keeps every piece its own node.
   if options.get("merge",true)!=false { _merge(r) }
}

;; Every box and stretched bevel becomes a mesh of its own size with a few
;; centimetres of chamfer on every edge: clean low-poly edges that catch
;; the light, the same on a 70 m wall and a 20 cm block. Thin trims and
;; anything in a parent chain keep the unit box.
fn _chamfer(dict r) {
   def dict parents=r.get("parents",{})
   mut dict chained={}
   for k in parents.keys() { chained[to_str(k)]=1 chained[to_str(parents[k])]=1 }
   def dict geo=r["geometry"]
   for obj in r["objects"] {
      def str kind=to_str(obj["primitive"])
      if kind!="box" && kind!="bevel" { continue }
      if chained.contains(to_str(obj["name"])) || obj["name"]=="Lab / Road bed" || obj["name"]=="Lab / Floor" || obj["name"]=="Lab / Plain" || obj["name"]=="Plaza / Walk" { continue }
      if _flat_finish(to_str(obj["material"])) { continue }
      ;; Tagged physics fixtures (the contact bay's box stack) stay true
      ;; boxes: the solver takes them as boxes, not chamfered hulls.
      def ex=obj.get("extras",{})
      if is_dict(ex) && ex.contains("test") { continue }
      def sc=obj["scale"]
      def f64 w=float(sc[0]),h=float(sc[1]),d=float(sc[2])
      def f64 low=w<h ? (w<d ? w : d) : (h<d ? h : d)
      if low<0.04 { continue }
      def f64 c=low*0.18<0.035 ? low*0.18 : 0.035
      ;; A downward bevel along the floor reads as a heavy black outline
      ;; even with AO disabled. Keep the top and upright edges chamfered.
      def bool seated=!obj.contains("rotation") && abs(float(obj["translation"][1])-0.5*h)<0.0001
      def str key=(seated ? "Seated / " : "Chamfer / ")+to_str(int(w*100.0+0.5))+" "+to_str(int(h*100.0+0.5))+" "+to_str(int(d*100.0+0.5))
      if !geo.contains(key) { geo[key]=mesh.chamfer_box(float(int(w*100.0+0.5))/100.0,float(int(h*100.0+0.5))/100.0,float(int(d*100.0+0.5))/100.0,c,seated) }
      obj["primitive"]=key
      obj["scale"]=[1.0,1.0,1.0]
   }
}

;; Finishes whose edges never read: glowing panels and strips, buried
;; footings and the soffit above the beams. They keep the plain box.
fn _flat_finish(str m) bool {
   def str f=m.len>8 && m[m.len-8:m.len]==" / under" ? m[0:m.len-8] : m
   f=="bunker_light" || f=="cove" || f=="lamp_core" || f=="mineral"
}

;; Architecture families that no code looks up by name. Exhibits, labs,
;; studies, kinetics, the range, signs the editor finds, the Loggia the
;; museum-native probe reads: all stay single nodes.
fn _merge_family(str name) bool {
   for pre in ["Museum hall /","Bunker /","Lab / Grid ","Lab / Floor","Plaza / Walk","Plaza / Edge","Sign /","Moves /","Yard /","Gallery /","Entrance /","Calibration /","Island /","Field Lab /","Vault /","Silhouette /"] {
      if name.len>=pre.len && name[0:pre.len]==pre { return true }
   }
   false
}

fn _merge_geometry(dict geo,dict cache,str kind) dict {
   if geo.contains(kind) { return geo[kind] }
   if !cache.contains(kind) { cache[kind]=mesh.geometry(kind) }
   cache[kind]
}

;; Bake every static, drawn-only piece of those families into one mesh per
;; finish and 24 m cell (above and below ground apart), so the halls draw
;; as a few hundred parts instead of a thousand. Colliders keep their own
;; nodes; the merged meshes still collide triangle for triangle, and the
;; lettering stays out of the collision tree. NY_MUSEUM_MERGE=0 keeps
;; every piece as its own node.
fn _room_of(f64 x,f64 z) str {
   ;; What stands inside a room merges with the rest of that room only, or one
   ;; mesh would reach through the wall and always count as seen.
   def list all=plan.rooms()
   for i in range(all.len) {
      def list b=all[i]
      if x>float(b[0])+0.45 && x<float(b[1])-0.45 && z>float(b[2])+0.45 && z<float(b[3])-0.45 { return "|room "+to_str(i) }
   }
   ""
}

fn _merge(dict r) {
   if cmn.env_falsey("NY_MUSEUM_MERGE") { return }
   def dict parents=r.get("parents",{})
   mut dict chained={}
   for k in parents.keys() { chained[to_str(k)]=1 chained[to_str(parents[k])]=1 }
   def dict geo=r["geometry"]
   mut dict cache={}
   mut dict groups={}
   mut list order=[]
   mut list keep=[]
   for obj in r["objects"] {
      def str nm=to_str(obj["name"])
      def str kind=to_str(obj["primitive"])
      def ex=obj.get("extras",{})
      def dict e=is_dict(ex) ? ex : {}
      def bool ghost=e.get("collide",true)==false
      if kind=="group" || chained.contains(nm) || !_merge_family(nm) || e.len>(ghost ? 1 : 0) {
         keep=keep.append(obj)
         continue
      }
      def dict g=_merge_geometry(geo,cache,kind)
      if g.get("positions",[]).len==0 {
         keep=keep.append(obj)
         continue
      }
      def p=obj["translation"]
      def int cx=int((float(p[0])+2400.0)/24.0),cz=int((float(p[2])+2400.0)/24.0)
      def str key=to_str(obj["material"])+"|"+(ghost ? "g" : "s")+"|"+(g.get("uv",[]).len>0 ? "t" : "n")+"|"+to_str(cx)+","+to_str(cz)+"|"+(float(p[1])< -4.0 ? "u" : "a")+(r.get("lab",false) ? _room_of(float(p[0]),float(p[2])) : "")
      if !groups.contains(key) {
         groups[key]=[]
         order=order.append(key)
      }
      groups[key]=groups[key].append(obj)
   }
   for key in order {
      def list members=groups[key]
      if members.len<2 {
         keep=keep.append(members[0])
         continue
      }
      mut list pos=[],nor=[],uv=[],ix=[]
      mut f64 lx=1e30,ly=1e30,lz=1e30,hx= -1e30,hy= -1e30,hz= -1e30
      for obj in members {
         def dict g=_merge_geometry(geo,cache,to_str(obj["primitive"]))
         def list gp=g["positions"],gn=g["normals"],gi=g["indices"]
         def list gu=g.get("uv",[])
         def sc=obj["scale"],t=obj["translation"]
         def f64 sx=float(sc[0]),sy=float(sc[1]),sz=float(sc[2])
         def f64 tx=float(t[0]),ty=float(t[1]),tz=float(t[2])
         mut f64 qx=0.0,qy=0.0,qz=0.0,qw=1.0
         if obj.contains("rotation") {
            def q=obj["rotation"]
            qx=float(q[0]) qy=float(q[1]) qz=float(q[2]) qw=float(q[3])
         }
         def int base=pos.len/3
         for i in range(gp.len/3) {
            ;; p' = t + q (s p); n' = q (n / s), renormalised.
            def f64 x=float(gp[3*i])*sx,y=float(gp[3*i+1])*sy,z=float(gp[3*i+2])*sz
            def f64 ax=2.0*(qy*z-qz*y),ay=2.0*(qz*x-qx*z),az=2.0*(qx*y-qy*x)
            def f64 px=tx+x+qw*ax+qy*az-qz*ay,py=ty+y+qw*ay+qz*ax-qx*az,pz=tz+z+qw*az+qx*ay-qy*ax
            pos=pos.append(px).append(py).append(pz)
            lx=min(lx,px) ly=min(ly,py) lz=min(lz,pz) hx=max(hx,px) hy=max(hy,py) hz=max(hz,pz)
            def f64 nx=float(gn[3*i])/sx,ny=float(gn[3*i+1])/sy,nz=float(gn[3*i+2])/sz
            def f64 bx=2.0*(qy*nz-qz*ny),by=2.0*(qz*nx-qx*nz),bz=2.0*(qx*ny-qy*nx)
            def f64 mx=nx+qw*bx+qy*bz-qz*by,my=ny+qw*by+qz*bx-qx*bz,mz=nz+qw*bz+qx*by-qy*bx
            def f64 len=sqrt(mx*mx+my*my+mz*mz)
            nor=nor.append(mx/len).append(my/len).append(mz/len)
         }
         for u in gu { uv=uv.append(float(u)) }
         for k in gi { ix=ix.append(base+int(k)) }
      }
      def str gkey="Merged / "+key
      geo[gkey]={"positions":pos,"normals":nor,"indices":ix,"uv":uv,"min":[lx,ly,lz],"max":[hx,hy,hz]}
      def dict first=members[0]
      def dict obj={"name":gkey,"primitive":gkey,"material":first["material"],
         "translation":[0.0,0.0,0.0],"scale":[1.0,1.0,1.0],"extras":first.get("extras",{})}
      keep=keep.append(obj)
   }
   r["objects"]=keep
}

;; The debug lab (museum:lab): a neutral floor 160 m wide with a 1 m grid
;; (every fifth line bold) around the spawn, step blocks from 0.15 to
;; 1.2 m, a vault wall, a 3.5 m climb wall and a 1 m reference cube. The
;; range systems still run on it, so their targets stand on the floor at
;; their usual places. It sits north of the halls (_halls) on the same floor.
fn _lab(dict r) {
   ;; The lab holds the museum exhibits, so the author runs
   ;; their gallery finishes (labs.finish, studies.finish).
   r["lab"]=true
   ;; The test area: spawn grid, steps, move course and pool, north of the
   ;; halls (plan.LAB_BASE_Z). Its rig joins the hall's Motion stage rig.
   def f64 bz=plan.LAB_BASE_Z
   def list rigs=r["rigs"]
   r["rigs"]=rigs.append({"variant":"motion","position":[0.0,0.0,bz]})
   ;; A flat floor, tiled 960 m across round the lab and plain beyond it.
   _lab_floor(r)
   def heights=[0.15,0.3,0.5,0.8,1.2]
   for i in range(heights.len) {
      def f64 h=float(heights[i])
      _place(r,"Lab / Step","box","stone",[4.0+1.4*float(i),h*0.5,bz-4.0],[1.0,h,1.6],[],true)
   }
   _place(r,"Lab / Vault","box","dark",[-4.0,0.5,bz-4.0],[3.0,1.0,0.3],[],true)
   _place(r,"Lab / Climb wall","box","kit_b",[0.0,1.75,bz-9.0],[6.0,3.5,0.4],[],true)
   _place(r,"Lab / Cube","box","grey",[-4.0,0.5,bz+3.0],[1.0,1.0,1.0],[],true)
   _kit_materials(r)
   _lab_course(r)
   _practice_court(r)
   _course(r)
   _moves(r)
   _entry_marks(r,bz,heights)
   _directions(r)
   _wayfinding(r)
   _lab_pool(r)
   _lab_sand(r)
   _lab_stair(r)
   _view(r,"Lab Entry",[0.0,2.1,bz+7.0],[0.0,1.15,bz-5.0],62.0)
   _view(r,"Lab / Gallery approach",[1.2,2.55,-25.5],[1.2,1.55,-9.0],62.0)
   _view(r,"Lab / Overview",[12.0,9.0,bz+12.0],[0.0,0.5,bz-2.0],55.0)
   _view(r,"Lab / Move course",[0.5,14.0,bz-4.0],[0.5,0.5,bz-28.0],62.0)
   _view(r,"Lab / Pool",[17.5,5.0,bz+10.0],[26.0,-1.0,bz],55.0)
   _view(r,"Lab / Halls",[60.0,40.0,-36.0],[24.0,0.0,8.0],62.0)
   _view(r,"Lab / Stair",[plan.STAIR_X-3.5,1.7,plan.STAIR_Z+5.5],[plan.STAIR_X,0.6,plan.STAIR_Z+0.5],55.0)
}

fn _directions(dict r) {
   def first=r["objects"].len
   ;; Pairs of threshold bars mark the entrance to each branch, outside
   ;; the walking collision mesh. Use the same colours as the zone signs.
   for gate in [[plan.HOOK_X,-29.0,2.7,"kit_vault"],[plan.STAIR_X,-29.0,2.2,"kit_vault"],
      [plan.LAB_POOL_X,-29.0,2.7,"kit_run"],[0.0,-18.9,3.65,"kit_climb"],
      [8.4,44.1,2.24,"kit_climb"],[72.0,36.8,3.65,"kit_run"],
      [58.0,-12.8,3.65,"kit_run"],[32.5,-52.0,3.65,"kit_vault"]] {
      for side in [-1.0,1.0] {
         def f64 w=float(gate[2])
         _place(r,"Calibration / Approach","box",gate[3],[float(gate[0])+float(side)*w*0.36,0.004,gate[1]],[w*0.28,0.008,0.093])
      }
   }
   ;; Flush lettering on the dark paths. Opposite approaches read the
   ;; nearest label right side up. No freestanding boards at crossings.
   for mark in [["01   BASICS",0.0,-27.5,false],["02   GALLERY",0.0,-21.0,true],
      ["POOL",plan.LAB_POOL_X,-27.4,false],
      ["GRAPPLE",plan.HOOK_X,-27.4,false],["STAIRS",plan.STAIR_X,-27.4,false],
      ["COURSE",32.5,-50.0,false],["RANGE",80.0,33.0,false],
      ["03   TRAINING",72.0,41.9,false],["03   TRAINING",33.0,7.4,false],
      ["04   EFFECTS",-30.12,24.0,true]] {
      _label(r,mark[0],[mark[1],0.008,mark[2]],0.34,false,3.27)
      def item=r["objects"][r["objects"].len-1]
      item["rotation"]=mark[3] ? [0.0,0.707106781,0.707106781,0.0] : [-0.707106781,0.0,0.0,0.707106781]
      if float(mark[1])==33.0 { item["rotation"]=[-0.5,-0.5,-0.5,0.5] }
      item["scale"][2]=0.005
   }
   ;; Painted glyphs and threshold stripes must not lift feet off the floor.
   for i in range(first,r["objects"].len) { r["objects"][i]["extras"]={"collide":false} }
}

fn _entry_marks(dict r,f64 bz,list heights) {
   ;; All marks face the approach (+Z). Keep paint out of the collision
   ;; tree, especially along lips used by the vault and mantle probes.
   def int first=r["objects"].len
   def f64 z=bz-8.79
   _label(r,"CLIMB",[0.0,1.56,z],0.57,false,3.35)
   _label(r,"350 CM",[0.0,1.02,z],0.22)
   _place(r,"Calibration / Climb lip","box","kit_climb",[0.0,3.39,z],[5.91,0.13,0.012])
   for side in [-1.0,1.0] {
      ;; Each arrow is two halves cut on the middle line, so they meet in
      ;; one clean point and never share a plane.
      def str arm=side<0.0 ? "Ascent left" : "Ascent right"
      r["geometry"][arm]=mesh.extrude(side<0.0 ? [[0.0,0.0],[-0.43,0.36],[-0.43,0.215],[0.0,-0.145]] : [[0.0,-0.145],[0.43,0.215],[0.43,0.36],[0.0,0.0]],0.016,0.0)
      for level in [2.62,2.90] { _place(r,"Calibration / Ascent",arm,"kit_climb",[0.0,level,z],[1.0,1.0,1.0],[0.70710678,0.0,0.0,0.70710678]) }
      for i in range(1,7) {
         def f64 w=i%2==0 ? 0.39 : 0.18
         _place(r,"Calibration / Half metre","box","kit_climb",[(2.94-w*0.5)*float(side),0.5*float(i),z],[w,0.045,0.012])
      }
   }
   _place(r,"Calibration / Vault lip","box","kit_vault",[-4.0,0.89,bz-3.84],[2.91,0.085,0.012])
   _label(r,"VAULT",[-4.0,0.35,bz-3.84],0.26)
   for i in range(heights.len) {
      def f64 h=float(heights[i])
      ;; Read each height on its riser. Floor lettering foreshortens to
      ;; a few scattered pixels and overlaps the next step from spawn.
      def f64 x=4.0+1.4*float(i)
      ;; sign() uses a baseline. Centre the short labels below the edge strip.
      def f64 cap=min(0.14,h*0.42)
      def f64 clear=h-min(0.058,h*0.21)-0.5*min(0.045,h*0.12)
      def f64 base=h<=0.30 ? (clear-cap)*0.5 : 0.5*h-0.03
      _label(r,to_str(int(h*100.0+0.5))+" CM",[x,base,bz-3.195],cap,false,0.82)
      def mark=r["objects"][r["objects"].len-1]
      mark["material"]="ink"
      mark["scale"][2]=0.004
      _place(r,"Calibration / Step edge","box","kit_run",[x,h-min(0.058,h*0.21),bz-3.194],[0.92,min(0.045,h*0.12),0.009])
   }
   for i in range(first,r["objects"].len) { r["objects"][i]["extras"]={"collide":false} }
}

;; The move course: the park's yard and proving stations the body checks
;; need (stairs, long wall run, lookout ladder and zipline, rope swing,
;; poles, hook rail), at their park positions plus plan.MOVES_DX/DZ on a
;; 0.1 m slab, so they stand at the park's design heights (floor 0.1) and
;; engine/world/parts/ropes.ny moves its fixtures by the same offset. A park
;; spawn (x, y, z) is (x-58, y+12.6, z-57) here.
fn _balance_lane(dict r) {
   def beam=plan.beams()[0],bar=plan.bars()[0]
   def f64 x=float(beam[0]),top=float(beam[1]),z=float(beam[2]),half=float(beam[3])
   def f64 span=float(bar[3]),height=float(bar[1]),pivot=float(bar[2])
   r["materials"]["beam_teal"]=_surface("Kit / teal deck",[0.035,0.35,0.36,1.0],0.68)
   def f64 landing=pivot-2.95
   for deck in [z+half+0.9,z-half-0.9,landing] {
      _place(r,"Lab / Balance deck","box","beam_teal",[x,top*0.5,deck],[2.30,top,1.86],[],true)
      _place(r,"Lab / Deck band","box","kit_b",[x,top-0.14,deck],[2.33,0.075,1.83])
      _place(r,"Lab / Takeoff line","box",float(deck)==landing ? "kit_climb" : "kit_vault",[x,top+0.004,float(deck)+(float(deck)==landing ? 0.78 : -0.78)],[2.16,0.008,0.075])
   }
   for i in range(3) {
      def f64 h=top*float(i+1)/4.0
      _place(r,"Lab / Beam approach","box","stone",[x,h*0.5-0.005,z+half+2.80-0.4*float(i)],[1.68,h+0.01,0.40],[],true)
   }
   _place(r,"Lab / Balance beam","box","kit_vault",[x,top-0.11,z],[float(beam[4])*2.0,0.22,half*2.0-0.06],[],true)
   _place(r,"Lab / Beam stripe","box","kit_run",[x,top-0.125,z],[float(beam[4])*2.0+0.020,0.042,half*2.0])
   for side in [-1.0,1.0] {
      def f64 px=float(bar[0])+float(side)*(span+0.05)
      _place(r,"Lab / Swing upright","box","dark",[px,height*0.5,pivot],[0.10,height,0.12],[],true)
      _place(r,"Lab / Swing collar","cylinder","chrome",[px,height,pivot],[0.15,0.15,0.15])
   }
   _place(r,"Lab / Swing bar","cylinder","kit_vault",[bar[0],height,pivot],[0.046,span*2.0+0.10,0.046],[0.0,0.0,0.70710678,0.70710678])
   for side in [-1.0,1.0] {
      _place(r,"Lab / Swing grip","cylinder","kit_b",[float(bar[0])+0.19*float(side),height,pivot],[0.058,0.19,0.058],[0.0,0.0,0.70710678,0.70710678])
   }
   _stencil(r,"BALANCE",[x,0.009,z+half+5.54],0.23)
   _label(r,"SWING",[x,0.32,z-half+0.018],0.21,false,1.86)
   _label(r,"LAND",[x,0.32,landing+0.918],0.21,false,1.86)
}

fn _practice_court(dict r) {
   ;; Unbroken approach on the east, return over the centre wall.
   ;; Only the slab, obstacles and perimeter seats take collision.
   def f64 z=plan.DRILL_Z
   r["materials"]["court_track"]=_surface("Court / basalt",[0.145,0.205,0.23,1.0],0.84)
   r["materials"]["court_lane"]=_surface("Court / mineral blue",[0.19,0.30,0.34,1.0],0.82)
   _slab(r,"Court / Court","court_track",-3.0,z-56.5,34.0,55.0)
   for x in [-19.45,13.45] {
      for along in [36.0,50.0,64.0,78.0] {
         _block(r,"Court / Seat",x,z-along,1.1,9.0,0.46,"kit_a")
         _place(r,"Court / Recess","box","dark",[x,0.22,z-along],[1.12,0.12,9.02])
      }
   }
   for x in [0.0,6.8] {
      def f64 finish=x==0.0 ? 70.0 : 55.0
      def f64 centre=z-(finish+32.0)*0.5
      _place(r,"Court / Lane","box","court_lane",[x,0.103,centre],[4.0,0.006,finish-32.0])
      for side in [-2.0,2.0] {
         _place(r,"Court / Line","box","kit_a",[x+side,0.108,centre],[0.064,0.006,finish-32.0])
      }
   }
   _block(r,"Court / Launch",-17.0,z-78.5,2.0,2.4,1.6,"kit_b")
   _place(r,"Court / Toe line","box","kit_run",[-16.16,1.705,z-78.5],[0.12,0.01,2.36])
   _place(r,"Court / Landing","box","court_lane",[-2.0,0.103,z-78.5],[3.6,0.006,2.4])
   _kit_wall(r,"Court / Sprint",-9.5,z-79.9,11.0,4.2,true,0)
   _run_band(r,"Court / Sprint",-9.5,z-79.9,11.0,true,[])
   _label(r,"RUN",[-12.6,1.12,z-79.76],0.38,false,2.0)
   _label(r,"PRACTICE",[-9.5,2.48,z-80.04],0.54,true,6.0)
   _block(r,"Court / Hurdle",6.8,z-44.0,3.0,1.6,0.5,"kit_b")
   _place(r,"Court / Edge","box","kit_vault",[6.8,0.55,z-44.0],[3.02,0.09,1.62])
   _block(r,"Court / Return",0.0,z-49.0,6.0,0.4,3.5,"kit_b")
   _place(r,"Court / Lip","box","kit_climb",[0.0,3.49,z-49.0],[6.02,0.14,0.42])
   _label(r,"CLIMB",[0.0,2.36,z-48.78],0.42,false,3.8)
   _stencil(r,"Practice",[8.4,0.114,z-82.3],0.45)
}

fn _lab_course(dict r) {
   def f64 dx=plan.MOVES_DX,dz=plan.MOVES_DZ
   _place(r,"Lab / Course slab","box","stone",[58.5+dx,0.05,-11.5+dz],[39.0,0.1,31.0],[],true)
   ;; Stairs: 12 risers of 0.17 m and 0.30 m treads to a 2.04 m landing,
   ;; and back down, a stepped rail between the flights.
   _stairs(r,"Lab / Stairs up",59.0+dx,-11.0+dz,-1.0,1.6,12,0.17,0.30)
   _block(r,"Lab / Stair landing",60.0+dx,-15.6+dz,4.0,2.0,2.04)
   _stairs(r,"Lab / Stairs down",61.0+dx,-11.0+dz,-1.0,1.6,12,0.17,0.30)
   for i in range(12) {
      def f64 h=0.17*float(i+1)+0.9,z=-11.0-0.30*(float(i)+0.5)
      _place(r,"Lab / Stair rail","box",i%2==0 ? "kit_b" : "kit_a",[60.0+dx,0.1+h*0.5,z+dz],[0.4,h,0.30],[],true)
   }
   _stencil(r,"Stairs",[60.0+dx,0.109,-10.3+dz],0.26)
   ;; Long wall run: 11 m of teal-banded wall between two decks.
   for x in [41.0,56.0] { _block(r,"Lab / Run deck",x+dx,-21.5+dz,2.0,2.4,1.6,"kit_rose") }
   _kit_wall(r,"Lab / Run wall",48.5+dx,-22.9+dz,11.0,4.2,true,0)
   _run_band(r,"Lab / Run wall",48.5+dx,-22.9+dz,11.0,true,[])
   _place(r,"Lab / Run pad","box","pad_rose",[48.5+dx,0.104,-21.5+dz],[11.0,0.008,2.4])
   _stencil(r,"Wall run",[48.5+dx,0.109,-20.0+dz],0.3)
   ;; Lookout with its east ladder, and the zipline from its roof mast.
   _block(r,"Lab / Lookout",68.0+dx,-17.0+dz,2.4,2.4,4.5,"kit_clay")
   r["geometry"]["Lab / Ladder"]=ladder.mesh(5.5,0.48,0.3,0.4)
   _place(r,"Lab / Ladder","Lab / Ladder","wood",[69.26+dx,0.1,-17.0+dz],[1.0,1.0,1.0],[0.0,0.70710678,0.0,0.70710678])
   _place(r,"Lab / Zip mast","box","dark",[69.0+dx,0.1+4.5+1.1,-17.5+dz],[0.16,2.2,0.16],[],true)
   _place(r,"Lab / Zip arm","box","dark",[69.0+dx,0.1+4.5+2.12,-17.5+dz],[0.5,0.12,0.12],[],true)
   _place(r,"Lab / Zip post","box","dark",[45.6+dx,0.1+1.51,-17.95+dz],[0.2,3.02,0.2],[],true)
   _place(r,"Lab / Zip post arm","box","dark",[45.6+dx,3.05,-17.74+dz],[0.12,0.12,0.48],[],true)
   _stencil(r,"Ladder  Zipline",[68.0+dx,0.109,-15.2+dz],0.24)
   ;; Rope swing: two decks 9 m apart, the ropes from a gantry between.
   for x in [67.6,76.4] { _block(r,"Lab / Rope deck",x+dx,-6.0+dz,2.4,2.4,1.6,"kit_sky") }
   _gantry(r,69.4+dx,74.6+dx,-6.0+dz,7.1)
   _place(r,"Lab / Rope pad","box","pad_sky",[72.0+dx,0.104,-6.0+dz],[12.0,0.008,3.6])
   _stencil(r,"Rope swing",[72.0+dx,0.109,-9.0+dz],0.3)
   ;; Poles: three 6 m posts 2.8 m apart off a 1.6 m deck.
   _block(r,"Lab / Pole deck",42.5+dx,-6.0+dz,1.6,1.6,1.6,"kit_rose")
   for x in [45.0,47.8,50.6] {
      _place(r,"Lab / Pole","cylinder","chrome",[x+dx,3.1,-6.0+dz],[0.1,6.0,0.1],[],true)
      _place(r,"Lab / Pole cap","cylinder","bronze",[x+dx,6.12,-6.0+dz],[0.16,0.05,0.16])
   }
   _place(r,"Lab / Pole pad","box","pad_rose",[47.0+dx,0.104,-6.0+dz],[10.56,0.008,3.0])
   _stencil(r,"Poles",[44.0+dx,0.109,-3.8+dz],0.3)
   _balance_lane(r)
   _roll_bars(r,54.0+dx,-9.6+dz)
   _hook_gantry(r)
}

;; Roll under: a lane running -z from (x, z) under three cross bars, their
;; undersides 1.15, 0.90 and 0.80 m above the slab. A crouch (1.08 m)
;; clears the first; only a roll (0.76 m, controller ROLL_H) the others.
;; The last is a 1.4 m deep roof, so a roll that ends under it lies prone.
fn _roll_bars(dict r,f64 x,f64 z) {
   def list bars=[[1.15,1.6,0.16],[0.90,3.2,0.16],[0.80,4.8,1.4]]
   for bar in bars {
      def f64 h=float(bar[0]),bz=z-float(bar[1]),deep=float(bar[2])
      for sx in [-1.6,1.6] { _place(r,"Lab / Roll post","box","dark",[x+sx,0.1+h*0.5,bz],[0.12,h,deep],[],true) }
      _place(r,"Lab / Roll bar","box",h<0.85 ? "kit_rose" : "kit_sky",[x,0.1+h+0.06,bz],[3.32,0.12,deep],[],true)
   }
   _place(r,"Lab / Roll pad","box","pad_sky",[x,0.104,z-3.6],[3.0,0.008,7.2])
   _stencil(r,"Roll under",[x-1.2,0.109,z+0.4],0.26)
}

;; Grapple swings: a beam 10.8 m up across x on posts 9 m apart, over the
;; west half of the spawn grid (plan.HOOK_X/Z), so a swing along z under
;; its middle meets nothing taller than the sand bed (pose checks aim
;; NY_HOOK=-14,10.8,-36 at it).
fn _hook_gantry(dict r) {
   def f64 x=plan.HOOK_X,z=plan.HOOK_Z,top=10.8
   for sx in [-4.5,4.5] { _place(r,"Lab / Hook post","box","dark",[x+sx,top*0.5,z],[0.3,top,0.3],[],true) }
   _place(r,"Lab / Hook beam","box","bronze",[x,top+0.15,z],[9.3,0.3,0.3],[],true)
   _place(r,"Lab / Hook pad","box","pad_sky",[x,0.002,z+4.0],[3.0,0.004,14.0])
   _stencil(r,"Hook",[x-2.2,0.009,z+9.0],0.3)
}

;; The swim pool east of the spawn, sunk into the floor (_lab_floor leaves
;; plan.pool_pit open): an 8 by 10 m basin 2.6 m deep, its 0.3 m rim level
;; with the floor, water at plan.LAB_POOL_LEVEL (museum/game.ny _water), and
;; steps out along the east wall.
fn _lab_pool(dict r) {
   def f64 x=plan.LAB_POOL_X,z=plan.LAB_POOL_Z,hx=plan.LAB_POOL_HX,hz=plan.LAB_POOL_HZ
   ;; Double sided: a swimmer inside the volume sees its surface and sides.
   r["materials"]["lab_water"]={"name":"Lab / Water","alphaMode":"BLEND","doubleSided":true,"pbrMetallicRoughness":{
         "baseColorFactor":[0.12,0.40,0.55,0.30],"roughnessFactor":0.06,"metallicFactor":0.0}}
   def f64 deep=plan.LAB_POOL_DEPTH
   _place(r,"Lab / Pool deck","box","stone",[x,-deep-0.05,z],[2.0*hx+0.6,0.1,2.0*hz+0.6],[],true)
   for sx in [-1.0,1.0] { _place(r,"Lab / Pool wall","box","kit_sky",[x+sx*(hx+0.15),-0.5*deep,z],[0.3,deep,2.0*hz+0.6],[],true) }
   for sz in [-1.0,1.0] { _place(r,"Lab / Pool wall","box","kit_sky",[x,-0.5*deep,z+sz*(hz+0.15)],[2.0*hx,deep,0.3],[],true) }
   for i in range(14) {
      def f64 h=0.173*float(i+1)
      _place(r,"Lab / Pool steps","box",i%2==0 ? "kit_a" : "kit_b",[x+hx-0.7,0.5*h-deep,z+hz-0.3*(13.5-float(i))],[1.4,h,0.30],[],true)
   }
   ;; The water fills the basin and is drawn only: the body passes through
   ;; it (collide off), or the swimmer walked on the water (2026-12-25).
   def f64 level=plan.LAB_POOL_LEVEL
   ;; Its underside stays 1 cm above the basin floor: coplanar, the two
   ;; fought over the basin floor.
   _place(r,"Lab / Water","box","lab_water",[x,0.5*(level-deep+0.01),z],[2.0*hx-0.02,level+deep-0.01,2.0*hz-0.02])
   r["objects"][r["objects"].len-1]["extras"]={"collide":false}
   for side in [-1.0,1.0] {
      def f64 jet=x+side*(hx-0.18)
      _place(r,"Lab / Fountain inlet","cylinder","brushed",[jet,0.5*level,z-2.6],[0.24,0.08-level,0.24])
      _place(r,"Lab / Fountain lip","cylinder","kit_sky",[jet,0.055,z-2.6],[0.16,0.03,0.16])
   }
   _stencil(r,"Pool",[x-2.2,0.009,z+hz+1.2],0.3)
}

;; The sand bed on the west half of the spawn grid: a 10 m square raised to
;; the pad height (plan.PAD_TOP, the granular tray's floor, sandpit.ny) with
;; a dark kerb, north of the grapple pad.
;; The calibrated stair for drop and IK measurements (plan.STAIR_X/Z),
;; from the former Physics Chamber: six 0.15 m risers whose tread centres
;; are 0.4 m apart, onto a 0.9 m landing. Honed stone keeps every edge
;; square (no chamfer), so the treads measure true to the nosing.
fn _lab_stair(dict r) {
   def f64 x=plan.STAIR_X,z=plan.STAIR_Z
   for i in range(6) {
      def f64 h=0.15*float(i+1)
      _place(r,"Lab / Stair step "+to_str(i+1),"box","mineral",[x,h*0.5,z+2.2-0.4*float(i)],[1.6,h,0.4],[],true)
   }
   _place(r,"Lab / Stair landing","box","mineral",[x,0.45,z-0.7],[1.6,0.9,1.4],[],true)
}

fn _lab_sand(dict r) {
   def f64 x=plan.SAND_X,z=plan.SAND_Z,h=5.0,top=plan.PAD_TOP
   _place(r,"Lab / Sand bed","box","pad_sand",[x,top-0.1,z],[2.0*h,0.2,2.0*h],[],true)
   for sz in [-1.0,1.0] { _place(r,"Lab / Sand kerb","box","dark",[x,0.08,z+sz*(h+0.06)],[2.0*h+0.24,0.18,0.12],[],true) }
   for sx in [-1.0,1.0] { _place(r,"Lab / Sand kerb","box","dark",[x+sx*(h+0.06),0.08,z],[0.12,0.18,2.0*h],[],true) }
   _stencil(r,"Sand",[x-2.2,0.009,z+h+1.6],0.3)
}
