;; Editable procedural Museum scene. Units are metres; Y is up.
;; Only the named stock GLBs are imported. All architecture and displays
;; are described here as instances of reusable native primitive meshes.
module core.os.render.viewer.museum.design(model_names,model_path,create)
use core
use core.math (clamp,min,max,sin,cos,sqrt,abs,atan2)
use core.math.parse.3d.gltf.primitives as mesh
use core.common as cmn
use core.os.render.viewer.geometry.ladder as ladder
use core.os.render.viewer.geometry.lettering as lettering
use core.os.path as path
use core.os.render.viewer.museum.labs as labs
use core.os.render.viewer.museum.collection as collection
use core.os.render.viewer.museum.studies as studies
use core.os.render.viewer.museum.comparators as comparators
use core.os.render.viewer.museum.chamber as chamber
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.museum.course as course
use core.os.render.viewer.museum.prototype as prototype
use core.os.render.viewer.museum.miniatures as miniatures

fn model_names() list {
   ["Cow","Dragon","Milky","Suzanne","Teapot"]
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
;; Compact hall (NY_MUSEUM_COMPACT, default on): one box x -27..27.2 plus
;; the corridor strip to x 36, z -13..50.65 inside. Its west wall is the
;; back of the statue bays and its south wall the back of wings A, C and E,
;; so the wall-mounted displays stand on real walls; the old west strip
;; and the dead strip behind the wings are gone.
fn _compact() bool { cmn.env_toggle("NY_MUSEUM_COMPACT",true) }

fn _hall() list { _compact() ? [-27.0,36.0,-13.0,42.65] : [-42.0,36.0,-13.0,56.0] }

fn _slab(dict r,str name,str finish,f64 x,f64 z,f64 width,f64 depth) {
   _place(r,name,"box",finish,[x,0.0,z],[width,0.2,depth],[],true)
}

fn _courts(dict r) {
   ;; Crossings at x = +/-11 stay open. A colonnade of piers and beams
   ;; lines the outer edges of the spine.
   ;; The compact hall has no colonnade: piers and beams were clutter
   ;; across the avenue.
   if _compact() { return }
   for k in [-1.0,1.0] {
      def f64 side=float(k)
      def f64 z=32.0+side*3.59
      for x in [-22.64,-13.36,-8.64,8.64,13.36,22.64] {
         _place(r,"Loggia / Pier","box","concrete",[x,2.34,z],[0.42,4.48,0.58],[],true)
      }
      _place(r,"Loggia / Beam","box","concrete",[0,4.91,z],[46.9,0.66,0.70])
   }
   ;; The canopy eaves, light strips and baffles went when the museum moved
   ;; under the meadow: below the coffered ceiling they were a second roof
   ;; that only the lamps above could light, so from the avenue they read
   ;; as black slabs and shaded the exhibits.
}

fn _display_bay(dict r,str name,f64 z,f64 spacing) {
   def f64 span=min(3.96,spacing-0.44)
   _place(r,name+" / Reveal","box","concrete",[-26.79,1.94,z],[0.32,3.68,span],[],true)
   _place(r,name+" / Cornice","box","wall",[-25.51,3.91,z],[2.88,0.26,span])
   _place(r,name+" / Diffuser","box","cove",[-25.80,3.765,z],[1.22,0.021,span-0.28])
}

fn _course(dict r) {
   r["materials"]["ghost"]={"name":"Motion / Unseen","alphaMode":"MASK","alphaCutoff":0.5,"pbrMetallicRoughness":{"baseColorFactor":[0.0,0.0,0.0,0.0]}}
   for p in course.pieces() { _place(r,p[0],p[1],p[2],p[3],p[4],[],p[5]) }
}

fn _workyard(dict r) {
   ;; Built in its old museum frame, then moved whole into the training
   ;; hall's north-east corner (island.LAB_DX/LAB_DZ; the engine's cubes,
   ;; crates and emitter effect use the same shift). It stands on the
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
   _place(r,"Field Lab / Canopy","box","dark",[31.0,0.1+3.3+0.11,17.5],[4.0,0.22,4.0],[],true)
   for i in range(3) {
      def f64 z=16.0+2.0*float(i)
      _place(r,"Field Lab / Emitter","cylinder","dark",[32.8,0.31,z],[0.74,0.42,0.74],[],true)
      _place(r,"Field Lab / Lens","cylinder","cove",[32.8,0.55,z],[0.6,0.065,0.6])
   }
   _place(r,"Field Lab / Sign","box","dark",[27.8,1.22,24.79],[4.0,1.65,0.08],[],true)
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

;; Proving ground, after the NeoFPS parkour and feature demo scenes and the
;; modular wall kit look: two-tone wall panels with window and door
;; openings, each station signed on the floor. Every move the controller
;; knows has a place to try it: wall run, vault, climb, gap jumps, wall
;; jumps, slide and the hook.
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
   _place(r,name+" / Run band","box","kit_run",[x,0.1+1.72,z],along_x ? [length+0.01,0.20,0.27] : [0.27,0.20,length+0.01],rot)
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
   if opening!=2 { _place(r,name+" / Plinth","box","kit_b",along_x ? [x,base+0.09,z] : [x,base+0.09,z],along_x ? [length+0.01,0.18,t+0.02] : [t+0.02,0.18,length+0.01]) }
}

fn _block(dict r,str name,f64 x,f64 z,f64 w,f64 d,f64 height,str finish="kit_a") {
   _place(r,name,"box",finish,[x,0.1+height*0.5,z],[w,height,d],[],true)
   _place(r,name+" / Edge","box","bronze",[x,0.105+height,z],[w+0.02,0.012,d+0.02])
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
      _place(r,"Proving / Rope portal","box","dark",[x,top,z],[0.22,0.22,3.0],[],true)
   }
   _place(r,"Proving / Rope beam","box","bronze",[0.5*(x0+x1),top,z],[x1-x0+0.2,0.24,0.24],[],true)
}

fn _proving(dict r) {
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
   def f64 cx=58.0,cz=3.0
   _place(r,"Proving / Footing","box","mineral",[cx,-0.68,cz],[39.42,0.6,25.42])
   _place(r,"Proving / limestone","box","stone",[cx,-0.27,cz],[40.0,0.42,26.0],[],true)
   _slab(r,"Proving / Floor","floor",cx,cz,40.0,26.0)
   ;; Wall running lives in the yard gauntlet; this ground keeps the
   ;; stations the yard has not: vault, climb, gaps, chimney, hook, ropes.
   ;; Vault row: low walls and window walls across the lane.
   def list vault=[[41.0,0.9,0],[44.5,3.2,1],[48.0,1.1,0],[51.5,3.2,1]]
   for v in vault {
      def f64 h=float(v[1])
      if int(v[2])==1 { _kit_wall(r,"Proving / Window wall",float(v[0]),2.0,2.6,h,false,1) }
      else {
         _block(r,"Proving / Low wall",float(v[0]),2.0,0.3,2.6,h,"kit_sand")
         ;; Vaultable tops are amber, as runnable walls are teal.
         _place(r,"Proving / Low wall / Vault cap","box","kit_vault",[float(v[0]),0.1+h+0.012,2.0],[0.32,0.024,2.62])
      }
   }
   _place(r,"Proving / Vault pad","box","pad_sand",[46.2,0.102,2.0],[13.6,0.004,4.0])
   _label(r,"Vault",[39.0,0.11,2.0],0.3)
   ;; Climb: blocks to scramble and mantle, each a little taller.
   def list climb=[[41.0,1.2],[44.5,1.8],[48.0,2.4],[51.5,3.0]]
   for c in climb {
      def f64 h=float(c[1])
      _block(r,"Proving / Climb "+to_str(c[1]),float(c[0]),10.0,2.4,3.0,h,"kit_sage")
      ;; Mantle ledges carry a green lip band (runnable teal, vaultable amber).
      _place(r,"Proving / Climb "+to_str(c[1])+" / Lip","box","kit_climb",[float(c[0]),0.1+h-0.07,10.0],[2.42,0.12,3.02])
   }
   _place(r,"Proving / Climb pad","box","pad_sage",[46.2,0.102,10.0],[13.6,0.004,4.4])
   _label(r,"Climb",[39.0,0.11,10.0],0.3)
   ;; Gap jumps along Z: a step up, then gaps of 1.5, 2.5 and 3.5 m.
   _block(r,"Proving / Gap step",60.0,-8.4,2.0,1.2,0.8,"kit_clay")
   mut f64 z=-6.6
   for gap in [0.0,1.5,2.5,3.5] {
      z+=float(gap)
      _block(r,"Proving / Gap",60.0,z,2.0,2.0,1.6,"kit_clay")
      z+=2.0
   }
   _place(r,"Proving / Gap pad","box","pad_clay",[60.0,0.102,-0.7],[3.4,0.004,17.4])
   _label(r,"Gaps",[57.6,0.11,-8.4],0.3)
   ;; Wall jumps: a chimney 1.6 m wide and 6 m tall, a ledge at the top.
   for x in [63.6,66.0] { _kit_wall(r,"Proving / Chimney",x,11.0,4.0,6.0,false,0) }
   _block(r,"Proving / Chimney ledge",64.8,13.6,2.6,1.0,6.0)
   _label(r,"Wall jump",[64.8,0.11,7.8],0.3)
   ;; Hook: a mast with a rail at 8.5 m.
   _place(r,"Proving / Hook mast","box","concrete",[56.0,4.35,3.0],[0.5,8.5,0.5],[],true)
   _place(r,"Proving / Hook rail","box","bronze",[56.0,8.7,3.0],[3.6,0.26,0.4],[],true)
   _label(r,"Hook",[56.0,0.11,5.0],0.3)
   ;; Rope swing: two decks 9 m apart, two ropes from a beam between them.
   _block(r,"Proving / Rope deck",67.6,-6.0,2.4,2.4,1.6,"kit_sky")
   _block(r,"Proving / Rope deck",76.4,-6.0,2.4,2.4,1.6,"kit_sky")
   _gantry(r,69.4,74.6,-6.0,7.1)
   _place(r,"Proving / Rope pad","box","pad_sky",[72.0,0.102,-6.0],[12.0,0.004,3.6])
   _label(r,"Rope swing",[72.0,0.11,-9.0],0.3)
   ;; Poles (engine/world/ropes.ny, poles): three 6 m steel posts 2.8 m
   ;; apart off a 1.6 m deck. Climb with W/S, circle with A/D, Space kicks
   ;; off the way you face away from the pole.
   _block(r,"Proving / Pole deck",42.5,-6.0,1.6,1.6,1.6,"kit_rose")
   for x in [45.0,47.8,50.6] {
      _place(r,"Proving / Pole","cylinder","brushed",[x,3.1,-6.0],[0.1,6.0,0.1],[],true)
      _place(r,"Proving / Pole cap","cylinder","bronze",[x,6.12,-6.0],[0.16,0.05,0.16])
   }
   _place(r,"Proving / Pole pad","box","pad_rose",[47.0,0.102,-6.0],[10.6,0.004,3.0])
   _label(r,"Poles",[44.0,0.11,-3.8],0.3)
   _view(r,"Proving ground",[40.0,9.0,20.0],[60.0,0.8,1.0],64.0)
}

;; Firing range south of the proving ground. Four lanes 4 m wide shoot
;; west from a firing line at x = 74 toward a backstop at x = 39. The
;; mannequins themselves come from training.setup; this only builds the
;; lanes they stand in. Signs face the shooter (+X).
;; Parkour yard north of the proving ground: harder versions of each
;; move, laid out as lines to run. Signs face south (+Z), toward the
;; proving ground.
fn _stairs(dict r,str name,f64 x,f64 z0,f64 dir,f64 width,int steps,f64 rise,f64 run) {
   ;; A straight flight along z: the first riser at z0, climbing toward
   ;; dir (+1 or -1). Each step is a solid block from the floor.
   for i in range(steps) {
      def f64 h=rise*float(i+1),z=z0+dir*(run*(float(i)+0.5))
      _place(r,name,"box",i%2==0 ? "kit_a" : "kit_b",[x,0.1+h*0.5,z],[width,h,run],[],true)
   }
}

fn _yard(dict r) {
   def f64 cx=58.0,cz=-22.0
   _place(r,"Yard / Footing","box","mineral",[cx,-0.68,cz],[39.42,0.6,23.42])
   _place(r,"Yard / limestone","box","stone",[cx,-0.27,cz],[40.0,0.42,24.0],[],true)
   _slab(r,"Yard / Floor","floor",cx,cz,40.0,24.0)
   ;; Wall-run gauntlet: decks 34 m apart, walls switching sides every
   ;; 7.5 m so each run ends in a jump to the opposite wall. The last
   ;; wall turns 12 degrees across the line.
   for x in [40.6,75.4] { _block(r,"Yard / Run deck",x,-27.5,2.0,4.6,1.6,"kit_sky") }
   def list sides=[[47.0,-29.8],[54.5,-25.2],[62.0,-29.8]]
   for w in sides {
      _kit_wall(r,"Yard / Gauntlet wall",float(w[0]),float(w[1]),7.0,4.0,true,0)
      _run_band(r,"Yard / Gauntlet wall",float(w[0]),float(w[1]),7.0,true,[])
   }
   def f64 yaw=0.1047197551
   _place(r,"Yard / Angled wall","box","kit_a",[69.5,2.1,-25.6],[7.0,4.0,0.24],[0.0,sin(yaw),0.0,cos(yaw)],true)
   _place(r,"Yard / Angled cap","box","dark",[69.5,4.13,-25.6],[7.02,0.06,0.28],[0.0,sin(yaw),0.0,cos(yaw)])
   _run_band(r,"Yard / Angled wall",69.5,-25.6,7.0,true,[0.0,sin(yaw),0.0,cos(yaw)])
   _label(r,"Wall run gauntlet",[44.0,0.12,-24.8],0.3)
   ;; Long wall run: 11 m between two decks over a dark strip, the wall
   ;; along the north side.
   for x in [41.0,56.0] { _block(r,"Yard / Long deck",x,-21.5,2.0,2.4,1.6,"kit_rose") }
   _kit_wall(r,"Yard / Long wall",48.5,-22.9,11.0,4.2,true,0)
   _run_band(r,"Yard / Long wall",48.5,-22.9,11.0,true,[])
   ;; The strip burns whoever lands on it (engine/world/pickups.ny, HAZARDS).
   _place(r,"Yard / Fall strip","box","dark",[48.5,0.104,-21.5],[11.0,0.006,2.4])
   for x in [43.2,53.8] { _place(r,"Yard / Hazard edge","box","bronze",[x,0.108,-21.5],[0.12,0.012,2.4]) }
   _label(r,"Long run",[48.5,0.12,-20.0],0.3)
   ;; Shock plate and tar patch (drawn and run by engine/world/pickups.ny):
   ;; time the plate's off beats; wade the tar at half pace.
   _label(r,"Shock",[59.0,0.12,-21.9],0.26)
   _label(r,"Tar",[62.3,0.12,-21.9],0.26)
   ;; Lookout: a 4.5 m tower with a ladder up its east face
   ;; (engine/world/ropes.ny, ladders: face x 69.2, z -17, top 4.6).
   _block(r,"Yard / Lookout",68.0,-17.0,2.4,2.4,4.5,"kit_clay")
   ;; A procedural wooden ladder (geometry/ladder.ny): stiles 0.48 m apart,
   ;; rungs every 0.3 m from 0.4 m, as the climb's hands and feet expect.
   ;; Turned so its rungs run along Z and its face looks east.
   r["geometry"]["Yard / Ladder"]=ladder.mesh(5.5,0.48,0.3,0.4)
   _place(r,"Yard / Ladder","Yard / Ladder","wood",[69.26,0.1,-17.0],[1.0,1.0,1.0],[0.0,0.70710678,0.0,0.70710678])
   ;; Labels are small standing letters: keep them out of the approach.
   _label(r,"Lookout",[68.0,0.12,-15.2],0.24)
   ;; Zipline (engine/world/ropes.ny, zips): a mast on the lookout roof holds
   ;; the cable 2.1 m over the deck, and it runs 23 m west, clear of the
   ;; window jumps and the long run, to a post that holds it at 2.4 m.
   _place(r,"Yard / Zip mast","box","dark",[69.0,0.1+4.5+1.1,-17.5],[0.16,2.2,0.16],[],true)
   _place(r,"Yard / Zip arm","box","dark",[69.0,0.1+4.5+2.12,-17.5],[0.5,0.12,0.12],[],true)
   _place(r,"Yard / Zip post","box","dark",[45.3,0.1+1.3,-17.5],[0.2,2.6,0.2],[],true)
   _place(r,"Yard / Zip post arm","box","dark",[45.5,0.1+2.42,-17.5],[0.5,0.12,0.12],[],true)
   _label(r,"Zipline",[64.5,0.12,-16.0],0.24)
   ;; Slope fan: six ramps side by side up to one 2 m deck. The walker
   ;; stands on ground up to about 49 degrees (normal y 0.65), so 10 to 40
   ;; can be walked up and 50 and 60 slide you back down.
   _block(r,"Yard / Slope deck",76.0,-18.0,2.0,12.0,2.0,"kit_sage")
   def list fan=[10.0,20.0,30.0,40.0,50.0,60.0]
   for i in range(fan.len) {
      def f64 z=-23.0+2.0*float(i),deg=float(fan[i])
      _ramp(r,"Yard / Slope "+to_str(int(deg)),75.0,z,2.0,deg,true,1.9)
      def f64 foot=75.0-2.0/(sin(deg*0.01745329252)/cos(deg*0.01745329252))
      _label(r,to_str(int(deg)),[foot-0.4,0.12,z+0.6],0.26)
   }
   _label(r,"Slopes",[64.0,0.12,-11.6],0.3)
   ;; Window jumps: the sills sit level with the platform before them, so
   ;; a running jump lands in the opening on a 0.6 m ledge, and the next
   ;; jump carries on through. The opening is 2.6 m tall: a level jump
   ;; rises about 0.7 m, so a 2.1 m opening stopped the head on the lintel.
   def list hops=[[41.0,1.6],[47.0,1.6],[53.0,2.0]]
   for h in hops { _block(r,"Yard / Hop platform",float(h[0]),-14.5,2.0,2.4,float(h[1]),"kit_sand") }
   def list frames=[[44.0,1.6],[50.0,2.0]]
   for f in frames {
      def f64 x=float(f[0]),sill=float(f[1])
      _open_wall(r,"Yard / Window frame",x,-14.5,4.0,sill+3.1,false,sill,sill+2.6,1.6)
      _place(r,"Yard / Window ledge","box","bronze",[x,0.1+sill-0.03,-14.5],[0.6,0.06,1.6],[],true)
   }
   _label(r,"Window jumps",[47.0,0.12,-12.4],0.3)
   ;; Slide lane, run west: off a 1.5 m deck, down a 15 degree ramp, under
   ;; two bars (1.35 m clear) and through two 4 m tunnels (1.3 m clear).
   ;; The compact layout runs the lane along the north wall and starts it
   ;; 2.5 m further west, so the course hall door (x 80, z -33..-29) opens
   ;; on a clear vestibule instead of the deck's side.
   def f64 lz=_compact() ? -33.4 : -32.4
   def f64 dx=_compact() ? 74.0 : 76.5
   _block(r,"Yard / Slide deck",dx,lz,1.6,2.4,1.5,"kit_sky")
   _ramp(r,"Yard / Slide ramp",dx-0.8,lz,1.5,15.0,true,2.4)
   for x in [58.0,52.0] {
      for z in [lz-1.3,lz+1.3] { _place(r,"Yard / Bar post","box","dark",[x,0.78,z],[0.14,1.36,0.14],[],true) }
      _place(r,"Yard / Slide bar","box","bronze",[x,1.41,lz],[0.12,0.12,2.6],[],true)
   }
   for x in [64.0,46.0] {
      for z in [lz-1.35,lz+1.35] { _place(r,"Yard / Tunnel wall","box","kit_b",[x,0.75,z],[4.0,1.3,0.3],[],true) }
      _place(r,"Yard / Tunnel roof","box","kit_a",[x,1.55,lz],[4.0,0.5,3.0],[],true)
   }
   _label(r,"Slide lane",[dx-6.5,0.12,lz+1.8],0.3)
   ;; Switchback stairs: 12 risers of 0.17 m (under the 0.19 m step the
   ;; walker climbs) and 0.30 m treads up to a 2.04 m landing, then back.
   _stairs(r,"Yard / Stairs up",59.0,-11.0,-1.0,1.6,12,0.17,0.30)
   _block(r,"Yard / Stair landing",60.0,-15.6,4.0,2.0,2.04)
   _stairs(r,"Yard / Stairs down",61.0,-11.0,-1.0,1.6,12,0.17,0.30)
   ;; The flights leave a 0.4 m slot between them (x 59.8..60.2) that a
   ;; walker drifting sideways fell into, 1.3 m to the floor. A stepped
   ;; balustrade fills it, 0.9 m over each tread, as a rail for both.
   for i in range(12) {
      def f64 h=0.17*float(i+1)+0.9,z=-11.0-0.30*(float(i)+0.5)
      _place(r,"Yard / Stair rail","box",i%2==0 ? "kit_b" : "kit_a",[60.0,0.1+h*0.5,z],[0.4,h,0.30],[],true)
   }
   _label(r,"Stairs",[60.0,0.12,-10.3],0.26)
   _view(r,"Parkour yard",[58.0,8.5,-2.0],[58.0,0.5,-22.0],64.0)
}

fn _sign_east(dict r,str text,list pos,f64 height) {
   def key="Sign / "+text
   r["geometry"][key]=lettering.sign(text)
   def f64 unit=height/6.0
   _place(r,key,key,"letter",pos,[unit,unit,unit],[0.0,0.7071067812,0.0,0.7071067812])
}

fn _firing(dict r) {
   def f64 cx=58.0,cz=26.0
   _place(r,"Range / Footing","box","mineral",[cx,-0.68,cz],[39.42,0.6,19.42])
   _place(r,"Range / limestone","box","stone",[cx,-0.27,cz],[40.0,0.42,20.0],[],true)
   _slab(r,"Range / Floor","floor",cx,cz,40.0,20.0)
   ;; Backstop: a tall wall with a dark band where the rounds land.
   ;; It covers the lanes (dividers z 17.5..33.5) from z 16 to 33.8; the
   ;; compact halls' loop door comes in north of it at z 35.3.
   def f64 bz1=_compact() ? 33.8 : 36.0
   _kit_wall(r,"Range / Backstop",39.2,(16.0+bz1)*0.5,bz1-16.0,4.6,false,0)
   _place(r,"Range / Backstop band","box","dark",[39.36,1.7,(16.0+bz1)*0.5],[0.06,2.2,bz1-16.2])
   ;; Lane dividers on the floor, baffles between the shooting bays and a
   ;; header beam over the firing line.
   for z in [17.5,21.5,25.5,29.5,33.5] {
      _place(r,"Range / Divider","box","bronze",[56.0,0.104,float(z)],[32.0,0.006,0.05])
   }
   for z in [21.5,25.5,29.5] { _kit_wall(r,"Range / Baffle",74.0,float(z),4.0,2.4,true,0) }
   _place(r,"Range / Firing line","box","bronze",[72.0,0.104,25.5],[0.06,0.006,16.0])
   _place(r,"Range / Header","box","dark",[74.0,3.55,25.5],[0.3,0.3,16.4],[],true)
   for z in [17.4,33.6] { _place(r,"Range / Header post","box","dark",[74.0,1.8,float(z)],[0.22,3.4,0.22],[],true) }
   ;; Benches in the first three bays; the fourth is a walk-in lane.
   for z in [19.5,23.5,27.5] { _block(r,"Range / Bench",73.0,float(z),0.6,2.2,0.95) }
   ;; Distance posts on the dividers: 10, 20 and 30 m from the line.
   for m in [10,20,30] {
      def f64 x=72.0-float(m)
      for z in [17.5,21.5,25.5,29.5,33.5] {
         _place(r,"Range / Distance post","box","kit_b",[x,0.35,float(z)],[0.12,0.5,0.12],[],true)
      }
      for z in [19.5,23.5,27.5,31.5] { _sign_east(r,to_str(m)+" m",[x,0.12,float(z)+1.7],0.22) }
   }
   ;; Lane titles hang under the header, readable from the bays.
   def list lanes=[["Precision",19.5],["Steel row",23.5],["Movers",27.5],["Close quarters",31.5]]
   for lane in lanes { _sign_east(r,to_str(lane[0]),[74.16,3.47,float(lane[1])],0.13) }
   ;; Start mats behind the bays: stand on one to run that lane's timed
   ;; drill (engine/world/drill.ny keeps the same x and lane centres).
   for lane in lanes {
      _place(r,"Range / Start mat","box","bronze",[76.4,0.108,float(lane[1])],[1.1,0.016,1.1])
      _sign_east(r,"Start",[77.1,0.12,float(lane[1])-0.45],0.2)
   }
   ;; Close quarters: a door wall, then a window wall, with the mannequins
   ;; standing out of the direct line behind each.
   _kit_wall(r,"Range / CQB door",66.0,31.5,4.0,2.8,false,2)
   _kit_wall(r,"Range / CQB window",60.0,31.5,4.0,2.8,false,1)
   _view(r,"Firing range",[76.5,1.7,25.5],[50.0,1.0,25.5],60.0)
}

;; The proving ground, firing range and parkour yard share one concrete
;; hall 12.6 m under the meadow (island.ny DEPTH, isle.glsl hall). It is
;; built here at ground level, then create() lowers it and gives its
;; materials a dark occlusion so no skylight fills it: rows of ceiling
;; strips and lamps light it. Hall x 36..82, z -37..39, ceiling 10.6 m.
fn _bunker(dict r) {
   r["materials"]["bunker_ceiling"]=_surface("Bunker / plaster ceiling",[0.80,0.78,0.74,1.0],0.90)
   def glow=_surface("Bunker / ceiling glow",[0.96,0.94,0.90,1.0],0.6)
   glow["emissiveFactor"]=[0.62,0.58,0.50]
   r["materials"]["bunker_glow"]=glow
   def light=_surface("Bunker / light strip",[1.0,1.0,1.0,1.0],0.5)
   light["emissiveFactor"]=[1.0,0.92,0.80]
   r["materials"]["bunker_light"]=light
   ;; West wall: it divides the training hall from the museum hall, with
   ;; one portal (z -2.3..0.7) between them. The way in is the ladder.
   ;; The compact hall adds a second portal (z -11.5..-8.5) from the
   ;; museum's north court, so the two halls make a loop.
;; A third (compact) comes in at z 35.3 from the museum's A/C/E gallery
   ;; through a vestibule behind the arcade, past the shortened backstop.
   def list west=_compact() ? [[-37.0,-11.5],[-8.5,-2.3],[0.7,34.1],[36.5,39.0]] : [[-37.0,-2.3],[0.7,39.0]]
   for sp in west {
      def f64 z0=float(sp[0]),z1=float(sp[1])
      _place(r,"Bunker / West","box","concrete",[37.1,5.0,(z0+z1)*0.5],[2.2,11.2,z1-z0],[],true)
   }
   if _compact() {
      _place(r,"Bunker / Lintel","box","concrete",[37.1,7.25,-10.0],[2.2,6.7,3.0],[],true)
      _place(r,"Bunker / Threshold","box","walkway",[37.1,0.0,-10.0],[2.2,0.2,3.0],[],true)
      _place(r,"Bunker / Lintel","box","concrete",[37.1,7.25,35.3],[2.2,6.7,2.4],[],true)
      _place(r,"Bunker / Threshold","box","walkway",[37.1,0.0,35.3],[2.2,0.2,2.4],[],true)
   }
   _place(r,"Bunker / Lintel","box","concrete",[37.1,7.25,-0.8],[2.2,6.7,3.0],[],true)
   _place(r,"Bunker / Threshold","box","walkway",[37.1,0.0,-0.8],[2.2,0.2,3.0],[],true)
   ;; The museum hall: x -42..36, z -13..56 inside (compact: _hall()).
   def list hb=_hall()
   def f64 hx0=float(hb[0]),hx1=float(hb[1]),hz0=float(hb[2]),hz1=float(hb[3])
   _place(r,"Museum hall / West","box","concrete",[hx0-1.0,4.6,(hz0+hz1)*0.5],[2.0,12.0,hz1-hz0+4.0],[],true)
   _place(r,"Museum hall / North","box","concrete",[(hx0+hx1)*0.5,5.0,hz1+1.0],[hx1-hx0+2.0,11.2,2.0],[],true)
   _place(r,"Museum hall / South","box","concrete",[(hx0+hx1)*0.5,5.0,hz0-1.0],[hx1-hx0+2.0,11.2,2.0],[],true)
   _place(r,"Museum hall / East","box","concrete",[37.1,5.0,48.5],[2.2,11.2,19.0],[],true)
   ;; Base floors under both halls, just below the exhibit slabs.
   _place(r,"Museum hall / Base","box","floor",[(hx0+hx1)*0.5,-0.05,(hz0+hz1)*0.5],[hx1-hx0,0.2,hz1-hz0],[],true)
   _place(r,"Bunker / Base","box","floor",[59.1,-0.05,1.0],[41.8,0.2,72.0],[],true)
   ;; East wall, shared with the climbing course hall, with a portal at
   ;; the yard end (z -33..-29) next to the sentries and a second one at
   ;; the range end (z 27..31, behind the firing line), so the training
   ;; hall and the course hall make one loop.
   for sp in [[-37.0,-33.0],[-29.0,27.0],[31.0,39.0]] {
      def f64 z0=float(sp[0]),z1=float(sp[1])
      _place(r,"Bunker / East","box","concrete",[81.0,4.6,(z0+z1)*0.5],[2.0,12.0,z1-z0],[],true)
   }
   _place(r,"Bunker / Lintel","box","concrete",[81.0,7.25,-31.0],[2.0,6.7,4.0],[],true)
   _place(r,"Bunker / Course door","box","walkway",[81.0,0.0,-31.0],[2.0,0.2,4.0],[],true)
   _place(r,"Bunker / Door light","box","bunker_light",[79.96,3.95,-31.0],[0.06,0.08,3.6])
   _place(r,"Bunker / Lintel","box","concrete",[81.0,7.25,29.0],[2.0,6.7,4.0],[],true)
   _place(r,"Bunker / Range door","box","walkway",[81.0,0.0,29.0],[2.0,0.2,4.0],[],true)
   _place(r,"Bunker / Door light","box","bunker_light",[79.96,3.95,29.0],[0.06,0.08,3.6])
   for z in [-36.0,38.0] { _place(r,"Bunker / End","box","concrete",[59.1,5.0,z],[41.8,11.2,2.0],[],true) }
   for z in [-34.5,36.5] { _slab(r,"Bunker / Floor","floor",59.1,z,41.8,1.0) }
   _slab(r,"Bunker / Floor","floor",79.0,1.0,2.0,72.0)
   ;; The climbing course hall, east of the training hall: x 82..100 and
   ;; z -35..32 inside (island COURSE_DX/DZ), its floor level with the other
   ;; halls (top 0.1). The ways in are the training hall's east portals at
   ;; z -31 and z 29, flat thresholds.
   _place(r,"Course hall / East","box","concrete",[101.0,4.6,-1.5],[2.0,12.0,71.0],[],true)
   _place(r,"Course hall / North","box","concrete",[91.0,4.6,33.0],[18.0,12.0,2.0],[],true)
   _place(r,"Course hall / South","box","concrete",[91.0,4.6,-36.0],[18.0,12.0,2.0],[],true)
   _place(r,"Course hall / Base","box","floor",[91.0,0.0,-1.5],[18.0,0.2,67.0],[],true)
   ;; The vault: a closed room on the course floor, x 88.5..94.5, z 12..17,
   ;; clear of the Tide and Tern paths. Its door (doors.ny, lock 1) is in
   ;; the north wall at x 91.55; the key comes from a crate (vault.ny).
   _place(r,"Vault / North","box","concrete",[89.75,1.6,12.0],[2.5,3.0,0.3],[],true)
   _place(r,"Vault / North","box","concrete",[93.3,1.6,12.0],[2.4,3.0,0.3],[],true)
   _place(r,"Vault / Lintel","box","concrete",[91.55,2.7,12.0],[1.1,0.8,0.3],[],true)
   _place(r,"Vault / South","box","concrete",[91.5,1.6,17.0],[6.3,3.0,0.3],[],true)
   for x in [88.5,94.5] { _place(r,"Vault / Side","box","concrete",[float(x),1.6,14.5],[0.3,3.0,5.0],[],true) }
   _place(r,"Vault / Roof","box","concrete",[91.5,3.2,14.5],[6.3,0.2,5.3],[],true)
   _place(r,"Vault / Light","box","bunker_light",[91.5,3.08,14.5],[3.0,0.04,0.2])
   _place(r,"Vault / Door light","box","bunker_light",[91.55,2.44,11.84],[1.1,0.04,0.04])
   ;; The range's close-quarters door has a keypad (doors.ny CODE); its
   ;; code is on the vault's back wall.
   _label(r,"CQB door code 4172",[91.5,1.7,16.78],0.16,true)
   ;; The hall lamps sit above the roof: a lamp under it lights the room.
   mut list vault_lamps=r["lights"]
   r["lights"]=vault_lamps.append({"name":"Vault / Lamp","type":"point","color":[1.0,0.88,0.70],
         "translation":[91.5,2.85,14.5],"intensity":9.0,"range":6.0})
   ;; The museum ends at x = 27.2: the arcade studies stand against this
   ;; wall, and the strip behind it is closed off except for a corridor
   ;; (z -2.3..0.7) to the training hall's portal.
   def list east=_compact() ? [[-13.0,-11.5],[-8.5,-2.3],[0.7,24.8],[27.2,hz1]] : [[-13.0,-2.3],[0.7,hz1]]
   for sp in east {
      def f64 z0=float(sp[0]),z1=float(sp[1])
      _place(r,"Museum hall / East wall","box","wall",[27.4,5.3,(z0+z1)*0.5],[0.4,10.6,z1-z0],[],true)
   }
   ;; The north-court portal (compact hall): the same corridor 9.2 m north.
   if _compact() {
      def f64 nz= -10.0
      _place(r,"Museum hall / East wall","box","wall",[27.4,7.1,nz],[0.4,7.0,3.0],[],true)
      _place(r,"Museum hall / Portal light","box","bunker_light",[27.17,3.57,nz],[0.04,0.04,2.6])
      for z in [nz-1.7,nz+1.7] { _place(r,"Museum hall / Corridor","box","wall",[31.8,5.3,z],[8.6,10.6,0.4],[],true) }
      _place(r,"Museum hall / Corridor roof","box","wall",[31.8,3.8,nz],[8.6,0.2,3.8],[],true)
      _place(r,"Museum hall / Corridor light","box","bunker_light",[31.8,3.68,nz],[7.8,0.04,0.2])
      _slab(r,"Crossing","walkway",31.8,nz,8.6,3.0)
      ;; The loop door: from the A/C/E gallery (z 24.8..27.2, in the gap of
      ;; the arcade) into a vestibule over the strip behind the east wall
      ;; (x 27.6..36, z 24.8..36.5), out through the training hall's west
      ;; wall at z 35.3, behind the backstop's north end.
      _place(r,"Museum hall / East wall","box","wall",[27.4,7.1,26.0],[0.4,7.0,2.4],[],true)
      _place(r,"Museum hall / Portal light","box","bunker_light",[27.17,3.57,26.0],[0.04,0.04,2.0])
      _place(r,"Museum hall / Corridor","box","wall",[31.8,5.3,24.6],[8.6,10.6,0.4],[],true)
      _place(r,"Museum hall / Corridor","box","wall",[31.8,5.3,36.7],[8.6,10.6,0.4],[],true)
      _place(r,"Museum hall / Corridor roof","box","wall",[31.8,4.0,30.65],[8.6,0.2,11.7],[],true)
      for z in [27.5,30.65,33.8] { _place(r,"Museum hall / Corridor light","box","bunker_light",[31.8,3.88,float(z)],[7.8,0.04,0.2]) }
      _slab(r,"Crossing","walkway",31.8,30.65,8.6,11.7)
      ;; The hall lamps hang above its roof: one lamp under it.
      mut list loop_lamps=r["lights"]
      r["lights"]=loop_lamps.append({"name":"Museum hall / Vestibule lamp","type":"point","color":[1.0,0.9,0.76],
            "translation":[31.8,3.5,30.65],"intensity":24.0,"range":10.0})
   }
   _place(r,"Museum hall / East wall","box","wall",[27.4,7.1,-0.8],[0.4,7.0,3.0],[],true)
   _place(r,"Museum hall / Portal light","box","bunker_light",[27.17,3.57,-0.8],[0.04,0.04,2.6])
   for z in [-2.5,0.9] { _place(r,"Museum hall / Corridor","box","wall",[31.8,5.3,z],[8.6,10.6,0.4],[],true) }
   _place(r,"Museum hall / Corridor roof","box","wall",[31.8,3.8,-0.8],[8.6,0.2,3.8],[],true)
   _place(r,"Museum hall / Corridor light","box","bunker_light",[31.8,3.68,-0.8],[7.8,0.04,0.2])
   _ceiling(r,"Museum hall",hx0,hx1,hz0,hz1)
   _ceiling(r,"Bunker",38.2,80.0,-35.0,37.0)
   _ceiling(r,"Course hall",82.0,100.0,-35.0,32.0)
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

;; A coffered ceiling over x0..x1, z0..z1 at 10.6 m: warm plaster, bevelled
;; beams every 6 m both ways, a soft glowing panel in each bay and a lamp
;; over every other bay. Reads as a gallery, not a hangar.
fn _ceiling(dict r,str key,f64 x0,f64 x1,f64 z0,f64 z1) {
   def f64 w=x1-x0,d=z1-z0
   _place(r,key+" / Soffit","box","bunker_ceiling",[(x0+x1)*0.5,10.9,(z0+z1)*0.5],[w+0.4,0.6,d+0.4],[],true)
   def int nx=int(w/6.0+0.5),nz=int(d/6.0+0.5)
   def f64 sx=w/float(nx),sz=d/float(nz)
   for i in range(1,nx) { _place(r,key+" / Beam","bevel","concrete",[x0+sx*float(i),10.15,(z0+z1)*0.5],[0.5,0.9,d],[]) }
   for j in range(1,nz) { _place(r,key+" / Beam","bevel","concrete",[(x0+x1)*0.5,10.15,z0+sz*float(j)],[w,0.9,0.5],[]) }
   ;; No light coves: the thin glowing strip under a ledge round each room
   ;; aliased into a jagged line, and without it the ledge was a dark band.
   mut list all=r["lights"]
   for i in range(nx) {
      for j in range(nz) {
         def f64 cx=x0+sx*(float(i)+0.5),cz=z0+sz*(float(j)+0.5)
         _place(r,key+" / Panel","bevel","bunker_glow",[cx,10.58,cz],[sx-1.6,0.04,sz-1.6])
         if i%2==0 && j%2==0 {
            ;; A dimmer omni lamp for the walls and a downlight whose pool
            ;; and the shade between pools give the floor depth; one bright
            ;; omni lamp lit every face the same.
            all=all.append({"name":key+" / Lamp","type":"point","color":[1.0,0.92,0.80],
                  "translation":[cx+0.5*sx,9.4,cz+0.5*sz],"intensity":55.0,"range":17.0})
            all=all.append({"name":key+" / Downlight","type":"spot","color":[1.0,0.90,0.76],
                  "translation":[cx+0.5*sx,9.3,cz+0.5*sz],"intensity":220.0,"range":15.0,
                  "rotation":[-0.7071067811865476,0.0,0.0,0.7071067811865476],
                  "spot":{"innerConeAngle":0.25,"outerConeAngle":0.72}})
         }
      }
   }
   r["lights"]=all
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

;; The climbing course is built in its hall already (course.ny moves it).
fn _course_item(str name) bool {
   for pre in ["Course /","Spring /"] {
      if name.len>=pre.len && name[0:pre.len]==pre { return true }
   }
   name=="Motion / Ferry" || name=="Motion / Lift" || name=="Motion / Tern" || name=="Motion / Tide"
}

;; Lower everything else by depth and move its finishes to "/ under"
;; copies (author.ny gives them the originals' textures and a dark
;; occlusion: no sky reaches under the meadow). Aerial and island views
;; stay where they are.
fn _bury(dict r,f64 depth) {
   r["buried"]=true r["depth"]=depth
   def dict mats=r["materials"]
   def dict parents=r.get("parents",{})
   for obj in r["objects"] {
      def str nm=to_str(obj["name"])
      if _surface_item(nm) { continue }
      ;; A child's translation is local to its parent, which moves it.
      def p=obj["translation"]
      if parents.contains(nm) || _course_item(nm) { p[1]=float(p[1])-depth }
      p[1]=float(p[1])+depth
      def str m=to_str(obj["material"])
      if m!="bunker_light" && m!="bunker_glow" && m!="lamp_core" && m!="letter" && mats.contains(m) {
         def str key=m+" / under"
         if !mats.contains(key) {
            def dict copy={}
            def dict src=mats[m]
            for k in src.keys() { copy[k]=src[k] }
            copy["name"]=to_str(src.get("name",m))+" / under"
            mats[key]=copy
         }
         obj["material"]=key
      }
   }
   for light in r["lights"] {
      if to_str(light.get("type",""))=="directional" || !light.contains("translation") { continue }
      def p=light["translation"]
      p[1]=float(p[1])+depth
   }
   for cam in r["cameras"] {
      def e=cam["eye"],t=cam["target"]
      def str cn=to_str(cam["name"])
      if float(e[1])>20.0 || _surface_item(cn) || (cn.len>=9 && cn[0:9]=="Island / ") { continue }
      e[1]=float(e[1])+depth t[1]=float(t[1])+depth
   }
   for list_name in ["exhibits","rigs"] {
      for item in r[list_name] { def p=item["position"] p[1]=float(p[1])+depth }
   }
}

;; The way down from the meadow: a frame at x 6, a 26 degree ramp to a
;; lobby at x 30..36 that opens north into the museum hall and east into
;; the training hall. Open to the sky above x 14, roofed below it.
fn _entrance(dict r,f64 depth) {
   ;; The way down is a ladder: a 2 m hatch in the arrival plaza drops
   ;; through the museum hall's first ceiling bay (x -4..-2, z -11.1..-9.1)
   ;; onto its floor. The ladder hangs on a slim column along the shaft's
   ;; west side, its face looking east (engine/world/ropes.ny ladders).
   ;; The hatch sits at meadow level: the ground over the halls is -0.93.
   def f64 floor=0.1+depth,top= -0.93
   def f64 hx0= -4.0,hx1= -2.0,hz0= -11.1,hz1= -9.1
   ;; Open the soffit and drop the glow panel over the hatch bay.
   mut list keep=[]
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      if nm=="Museum hall / Soffit" { continue }
      if nm=="Museum hall / Panel" || nm=="Museum hall / Beam" {
         ;; The ceiling grid follows the hall size, so the hatch need not sit
         ;; in one bay: drop glow panels over it and cut beams around it.
         def p=o["translation"],s=o["scale"]
         def f64 px=float(p[0]),pz=float(p[2]),hw=float(s[0])*0.5,hd=float(s[2])*0.5
         def f64 m=0.3
         def bool hit=px+hw>hx0-m && px-hw<hx1+m && pz+hd>hz0-m && pz-hd<hz1+m
         if hit && nm=="Museum hall / Panel" { continue }
         if hit {
            def bool along_x=hw>hd
            def f64 c=along_x ? px : pz,h=along_x ? hw : hd
            def f64 a0=c-h,a1=c+h
            def f64 g0=along_x ? hx0-m : hz0-m,g1=along_x ? hx1+m : hz1+m
            for seg in [[a0,g0],[g1,a1]] {
               def f64 s0=float(seg[0]),s1=float(seg[1])
               if s1-s0<0.3 { continue }
               def piece=dict_clone(o)
               piece["translation"]=along_x ? [(s0+s1)*0.5,p[1],pz] : [px,p[1],(s0+s1)*0.5]
               piece["scale"]=along_x ? [s1-s0,s[1],s[2]] : [s[0],s[1],s1-s0]
               keep=keep.append(piece)
            }
            continue
         }
      }
      keep=keep.append(o)
   }
   r["objects"]=keep
   def f64 sy=10.9+depth
   def list hb=_hall()
   def f64 ax0=float(hb[0])-0.2,ax1=float(hb[1])+0.2,az0=float(hb[2])-0.2,az1=float(hb[3])+0.2
   for piece in [[ax0,hx0,az0,az1],[hx1,ax1,az0,az1],[hx0,hx1,az0,hz0],[hx0,hx1,hz1,az1]] {
      def f64 a0=float(piece[0]),a1=float(piece[1]),b0=float(piece[2]),b1=float(piece[3])
      _place(r,"Museum hall / Soffit","box","bunker_ceiling / under",[(a0+a1)*0.5,sy,(b0+b1)*0.5],[a1-a0,0.6,b1-b0],[],true)
   }
   ;; Shaft lining from the beams' underside (they hang 0.9 m below the
   ;; soffit) up to 3 cm under the meadow, so the ground covers its top and
   ;; the opening reads as one clean well with no rim.
   def f64 ly0=sy-1.2,ly1=top-0.03
   def f64 lc=(ly0+ly1)*0.5,lh=ly1-ly0
   _place(r,"Entrance / Shaft","box","bunker_ceiling / under",[hx0-0.1,lc,(hz0+hz1)*0.5],[0.2,lh,hz1-hz0+0.4],[],true)
   _place(r,"Entrance / Shaft","box","bunker_ceiling / under",[hx1+0.1,lc,(hz0+hz1)*0.5],[0.2,lh,hz1-hz0+0.4],[],true)
   _place(r,"Entrance / Shaft","box","bunker_ceiling / under",[(hx0+hx1)*0.5,lc,hz0-0.1],[hx1-hx0,lh,0.2],[],true)
   _place(r,"Entrance / Shaft","box","bunker_ceiling / under",[(hx0+hx1)*0.5,lc,hz1+0.1],[hx1-hx0,lh,0.2],[],true)
   _place(r,"Entrance / Shaft light","box","bunker_light",[hx1+0.005,ly0+0.4,(hz0+hz1)*0.5],[0.02,0.06,1.6])
   ;; Column and ladder, floor to plaza; the rails stand 0.85 m proud of
   ;; the hatch as hand holds.
   def f64 cx=hx0+0.12
   _place(r,"Entrance / Ladder column","bevel","concrete / under",[cx-0.08,(floor+top)*0.5,(hz0+hz1)*0.5],[0.24,top-floor,0.7],[],true)
   def f64 tall=top-floor+0.85
   r["geometry"]["Entrance / Ladder"]=ladder.mesh(tall,0.48,0.3,0.4)
   _place(r,"Entrance / Ladder","Entrance / Ladder","bronze / under",[cx+0.14,floor,(hz0+hz1)*0.5],[1.0,1.0,1.0],[0.0,0.70710678,0.0,0.70710678])
   ;; A lamp over the ladder's foot so the way up reads from the hall.
   mut list all=r["lights"]
   all=all.append({"name":"Entrance / Ladder lamp","type":"point","color":[1.0,0.90,0.76],
         "translation":[-1.5,floor+3.2,-10.1],"intensity":60.0,"range":10.0})
   r["lights"]=all
   ;; No plaza and no collar (user, 2026-12-24): the hatch is a bare 2 m
   ;; opening in the meadow. The ground meets the shaft lining at its top
   ;; (isle.glsl plots and entrancePad keep grass just off the edge), and
   ;; isle.glsl rampCut opens the terrain over the shaft. Play starts north
   ;; of it facing the hatch; the park sign stands west of the path, the
   ;; bronze sculpture east of it. Collision is four invisible blocks round
   ;; the opening (the island mesh leaves out the cells under them).
   for piece in [[-5.0,hx0,-13.0,-8.9],[hx1,-1.0,-13.0,-8.9],[hx0,hx1,-13.0,hz0],[hx0,hx1,hz1,-8.9]] {
      def f64 a0=float(piece[0]),a1=float(piece[1]),b0=float(piece[2]),b1=float(piece[3])
      _place(r,"Entrance / Ground block","box","ghost",[(a0+a1)*0.5,top-0.14,(b0+b1)*0.5],[a1-a0,0.3,b1-b0],[],true)
   }
   ;; No railing: the hatch reads as a clean opening in the meadow.
   def f64 lift=top-0.1
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      if nm.len>8 && nm[0:8]=="Prism / " {
         def p=o["translation"]
         def f64 sink=0.0
         if nm=="Prism / Sculpture base" { o["material"]="mineral" }
         o["translation"]=[float(p[0])-26.9,float(p[1])+lift+sink,float(p[2])-54.15]
      } elif nm=="Park / Museum marker" || nm=="Sign / Nytrix Museum" || nm=="Sign / Sculpture Park" {
         ;; Turned to face north, toward the visitor walking to the hatch.
         def p=o["translation"]
         def f64 front=nm=="Park / Museum marker" ? 0.0 : -0.072
         o["translation"]=[-6.3,float(p[1])+lift,-15.0+front]
         o["rotation"]=[0.0,1.0,0.0,0.0]
      }
   }
   for cam in r["cameras"] {
      def str nm=to_str(cam["name"])
      if nm=="Museum Entry" { cam["eye"]=[-3.0,1.0,-20.0] cam["target"]=[-3.0,-0.8,-10.1] }
      elif nm=="Garden / Meadow" { cam["eye"]=[-2.0,0.9,-19.5] cam["target"]=[1.0,0.4,-14.0] }
   }
}

fn _island(dict r) {
   ;; Recess the dark footing below the cut limestone.
   ;; Contiguous slabs meet edge to edge, with no overlapping top faces.
   r["geometry"]["ridge"]=island.mesh()
   _place(r,"Landscape / Meadow","ridge","meadow",[0.0,0.0,0.0],[1.0,1.0,1.0])
   for block in [[0,32,54,48],[0,1,34,14],[-33,32,12,28],[29,32,4,14],[29,42,4,6],[34,36.5,6,17]] {
      def f64 x=float(block[0]),z=float(block[1]),w=float(block[2]),d=float(block[3])
      _place(r,"Island / Footing","box","mineral",[x,-0.68,z],[w-0.58,0.6,d-0.58])
      _place(r,"Island / limestone","box","stone",[x,-0.27,z],[w,0.42,d],[],true)
   }
   _slab(r,"Foundation","floor",0.0,0.0,34.0,12.0)
   _slab(r,"East concourse","walkway",0.0,7.0,34.0,2.0)
   _slab(r,"Central promenade","walkway",0.0,32.0,50.0,8.0)
   _slab(r,"Forms / terrace","floor",-26.0,32.0,2.0,48.0)
   ;; The compact hall lays one foundation under the court too (seamless).
   if !_compact() { _slab(r,"Range / terrace","floor",-33.0,32.0,12.0,28.0) }
   ;; The compact box ends at x 27.4: the old landing would straddle its wall.
   if !_compact() { _slab(r,"Arrival / landing","floor",28.0,35.0,6.0,20.0) }
   for side in [-1,1] {
      def f64 k=float(side)
      for z in [18.0,46.0] {
         _slab(r,"Crossing","walkway",11.0*k,float(z),4.0,20.0)
         _slab(r,"Park / Concrete terrace","floor",19.0*k,float(z),12.0,20.0)
      }
      ;; The compact hall lays one plain floor: no bronze guide lines.
      if !_compact() { _place(r,"Inset guide","box","bronze",[0.0,0.102,32.0+3.86*k],[49.94,0.004,0.025]) }
      _slab(r,"Park / Concrete terrace","floor",0.0,32.0+14.0*k,18.0,20.0)
   }
   ;; Parkour practice lives in the training hall only; the museum floor stays clear.
   ;; No bronze arcs (user, 2026-12-24): the meadow stays bare round the hatch.
   ;; No park marker: the hatch alone marks the way down.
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
   ;; The stair landing and its lightwell are gone; the hall floor runs through.
   ;; Thin fins shaded the collection under a skylight; underground there is
   ;; none, so the compact hall drops them as clutter.
   if !_compact() {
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
   chamber.populate(r,0.10,true)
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
   ;; The compact hall drops the shelf: the tiles stand on the floor. They
   ;; are animated scenery (kinetics.ny), so they do not collide: a static
   ;; collider kept standing where the tiles had fallen.
   if !_compact() { _place(r,"Cascade / Shelf","bevel","mineral",[-31.12,0.28,39.18],[1.78,0.36,5.03],[],true) }
   def f64 ty=_compact() ? 0.64 : 1.0
   for i in range(10) {
      mut dict ex={"test":"edgePivot","delaySeconds":0.50+float(i)*0.14}
      if _compact() { ex["collide"]=false }
      def tile=_object("Cascade / Tile "+to_str(i+1),"box",i==0 || i==9 ? "copper" : i%2==0 ? "wall" : "mineral",
         [-31.12,ty,37.42+0.30*float(i)],[0.58,1.08,0.10],ex)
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
   if !_compact() { return [0.0,0.0] }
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
            obj["translation"]=_compact() ? [-17.65,float(t[1]),-7.4] : [-29.0,float(t[1]),-3.5]
            obj["scale"]=_compact() ? [18.7,0.2,10.4] : [22.0,0.2,17.0]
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
      def f64 extra=_compact() ? 1.0 : 0.0
      if name=="Orrery" { dx=0.84+11.5*extra dz= -33.0-2.1*extra }
      elif name=="Friction ramps" { dx=7.34+14.1*extra dz= -37.5-7.55*extra }
      elif name=="Cascade" { dx=9.12+12.4*extra dz= -46.68 }
      elif name=="Dynamics court" { dx=4.0+11.0*extra dz= -36.0-5.0*extra }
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
   for c in [-17.85,0.0,17.85] { if abs(x-float(c))<3.2 { return true } }
   false
}

fn _behind_wing(f64 x,f64 y,f64 z,f64 x0) bool { z>50.1 && z<53.5 && x>x0+1.0 && x<22.5 && y<4.5 && y> -1.5 }

fn _compact_hall(dict r) {
   if !_compact() { return }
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
      if _starts(nm,"Wing A / ") || _starts(nm,"Wing C / ") || _starts(nm,"Wing E / ") {
         if _starts(nm[6:nm.len]," / Wall") || _starts(nm[6:nm.len]," / Fin") || _starts(nm[6:nm.len]," / Hood") || _starts(nm[6:nm.len]," / Slot") { continue }
         if _starts(nm[6:nm.len]," / Frieze") { o["translation"]=[x,3.62,z1-0.03] keep=keep.append(o) continue }
      }
      ;; North-row wings keep their display wall (shelves hang on it) but lose
      ;; the hood, slot and fins that framed it as a freestanding portal.
      if _starts(nm,"Wing B / ") || _starts(nm,"Wing D / ") || _starts(nm,"Wing F / ") {
         if _starts(nm[6:nm.len]," / Fin") || _starts(nm[6:nm.len]," / Hood") || _starts(nm[6:nm.len]," / Slot") { continue }
         ;; A 2.7 m display screen instead of a 3.5 m monolith: the shelves
         ;; (exhibits up to 2.1 m) still hang on it, the hall reads open above.
         if _starts(nm[6:nm.len]," / Wall") { o["translation"]=[x,1.45,z] o["scale"]=[float(sc[0]),2.7,float(sc[2])] keep=keep.append(o) continue }
         if _starts(nm[6:nm.len]," / Frieze") { o["translation"]=[x,2.5,z] o["scale"]=[float(sc[0]),0.5,float(sc[2])] keep=keep.append(o) continue }
      }
      if nm=="Sign / B  Texture" || nm=="Sign / D  Microstructure" || nm=="Sign / F  Kinetics" {
         o["translation"]=[x,2.42,z]
         keep=keep.append(o)
         continue
      }
      if nm=="Sign / A  Surface" || nm=="Sign / C  Optics" || nm=="Sign / E  Spectrum" {
         o["translation"]=[x,y+0.84,z1-0.077]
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
   _coves(r)
   _route(r)
   _rooms(r)
}

;; The compact hall in rooms: the workshop court (z < 1), the B/D/F gallery
;; (z 1..24.1) and the A/C/E gallery (z > 24.1). The rooms are open plan
;; from wall to wall: no partition screens, so the route lanes (x 0, +/-11,
;; +/-23.4) and sight lines run clear and the ceiling grid reads across
;; every room. The room names hang over the ladder axis on a white board on
;; two rods from the soffit, named on both faces.
fn _partition(dict r,f64 z,str south,str north) {
   def f64 sy=4.8
   _place(r,"Museum hall / Room sign","bevel","white",[0.0,sy,z],[7.4,0.72,0.08])
   _place(r,"Museum hall / Room sign / Edge","box","dark",[0.0,sy-0.38,z],[7.4,0.04,0.09])
   for x in [-3.1,3.1] {
      _place(r,"Museum hall / Room sign / Rod","cylinder","chrome",[float(x),(sy+0.36+10.6)*0.5,z],[0.03,10.6-sy-0.36,0.03])
   }
   _label(r,north,[0.0,sy-0.13,z-0.052],0.30,true)
   _label(r,south,[0.0,sy-0.13,z+0.052],0.30)
}

fn _rooms(dict r) {
   if cmn.env_falsey("NY_MUSEUM_ROOMS") { return }
   _partition(r,1.0,"Workshop","Texture   Microstructure   Kinetics")
   ;; Read facing +z the wings run B D F (A C E) from left to right, facing
   ;; -z the other way round.
   _partition(r,24.1,"Kinetics   Microstructure   Texture","Surface   Optics   Spectrum")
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

fn _slab_rect(dict o) list {
   def p=o["translation"]
   def sc=o["scale"]
   def f64 x=float(p[0]),z=float(p[2]),w=float(sc[0])*0.5,d=float(sc[2])*0.5
   [x-w,x+w,z-d,z+d]
}

fn _floor_slab(dict o) bool {
   if to_str(o["primitive"])!="box" { return false }
   def p=o["translation"]
   def sc=o["scale"]
   abs(float(p[1]))<0.01 && abs(float(sc[1])-0.2)<0.01 && float(p[0])<27.3
}

;; One dark route lane: the light floor under it is cut away (no two slabs
;; share a plane, so nothing flickers) and the parts already dark are
;; skipped.
fn _lane(dict r,list rect) {
   mut list pieces=[rect]
   mut list keep=[]
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      if !_floor_slab(o) { keep=keep.append(o) continue }
      def list b=_slab_rect(o)
      if nm=="Crossing" || nm=="East concourse" || nm=="Central promenade" {
         mut list next=[]
         for q in pieces { for e in _rect_minus(q,b) { next=next.append(e) } }
         pieces=next
         keep=keep.append(o)
         continue
      }
      if to_str(o["material"])!="floor" { keep=keep.append(o) continue }
      def list rest=_rect_minus(b,rect)
      if rest.len==1 && float(rest[0][0])==float(b[0]) && float(rest[0][1])==float(b[1]) && float(rest[0][2])==float(b[2]) && float(rest[0][3])==float(b[3]) { keep=keep.append(o) continue }
      def f64 y=float(o["translation"][1])
      for e in rest {
         def piece=dict_clone(o)
         piece["translation"]=[(float(e[0])+float(e[1]))*0.5,y,(float(e[2])+float(e[3]))*0.5]
         piece["scale"]=[float(e[1])-float(e[0]),0.2,float(e[3])-float(e[2])]
         keep=keep.append(piece)
      }
   }
   r["objects"]=keep
   for e in pieces {
      _slab(r,"Crossing","walkway",(float(e[0])+float(e[1]))*0.5,(float(e[2])+float(e[3]))*0.5,float(e[1])-float(e[0]),float(e[3])-float(e[2]))
   }
}

;; The compact hall's route grid: lanes on a 2 m module that reach every
;; exhibit group. Rows run along z -6 (north court), the concourse (z -1)
;; and the promenade (z 24); columns along the west statues (x -23.4), the
;; crossings (x +/-11) and the arcade (x 23.4). A spur meets the ladder,
;; another the north-court portal to the training hall, a third the loop
;; door at z 26.
fn _route(dict r) {
   if !_compact() { return }
   for rect in [[-4.0,-2.0,-11.1,-7.0],[-17.0,22.4,-7.0,-5.0],[-12.0,-10.0,-5.0,-2.0],[10.0,12.0,-5.0,-2.0],
      [22.4,24.4,-11.0,41.0],[24.4,27.2,-11.0,-9.0],[-24.4,-22.4,0.0,41.0],[24.4,27.2,25.0,27.0]] {
      _lane(r,rect)
   }
}

;; A concave quarter-round that fills a 90 degree room corner: radius `rad`,
;; `tall` high from y 0, the walls along +x and +z from the origin, the face
;; looking into the room. UVs run in metres (arc length, height) / 2.4.
fn _cove_mesh(f64 rad,f64 tall) dict {
   def int seg=8
   mut list p=[],n=[],uv=[],ix=[]
   for i in range(seg+1) {
      def f64 t=1.5707963268*float(i)/float(seg)
      def f64 c=cos(t),s=sin(t)
      def f64 x=rad-rad*c,z=rad-rad*s
      for y in [0.0,tall] {
         p=p.append(x).append(y).append(z)
         n=n.append(c).append(0.0).append(s)
         uv=uv.append(rad*t/2.4).append(-y/2.4)
      }
   }
   for i in range(seg) {
      def int a=2*i,b=2*i+1,c2=2*i+2,d=2*i+3
      ix=ix.append(a).append(c2).append(b).append(b).append(c2).append(d)
   }
   {"positions":p,"normals":n,"indices":ix,"uv":uv,"min":[0.0,0.0,0.0],"max":[rad,tall,rad]}
}

;; Rounded vertical corners in the compact box: a 0.45 m cove in each, floor
;; to soffit, in the wall finish.
fn _coves(dict r) {
   def f64 rad=0.45,y0=0.1,y1=10.6
   r["geometry"]["Museum hall / Cove"]=_cove_mesh(rad,y1-y0)
   ;; The calibration chart ran into the north-east corner: slide it clear.
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      def p=o["translation"]
      if (nm=="Calibration / Frame" || _starts(nm,"Patch ")) && float(p[0])>24.0 && float(p[2])< -12.4 { p[0]=float(p[0])-0.35 }
   }
   for cam in r["cameras"] {
      if to_str(cam["name"])=="Reflectance chart" { cam["eye"][0]=float(cam["eye"][0])-0.35 cam["target"][0]=float(cam["target"][0])-0.35 }
   }
   def f64 x0= -27.0,x1=27.19,z0= -13.0,z1=float(_hall()[3])
   ;; The strip behind the arcade along the east wall had no finish slab
   ;; (the old arrival landing covered part of it): one light terrace.
   _slab(r,"Arcade / terrace","floor",26.2,0.5*z1,2.38,z1)
   def f64 h=0.70710678
   for c in [[x0,z0,0.0,1.0],[x1,z0,-h,h],[x1,z1,1.0,0.0],[x0,z1,h,h]] {
      _place(r,"Museum hall / Cove","Museum hall / Cove","concrete",[float(c[0]),y0,float(c[1])],[1.0,1.0,1.0],[0.0,float(c[2]),0.0,float(c[3])],true)
   }
}

;; Pieces that only backed a display that now hangs on a real wall.
fn _backing(str nm,f64 x) bool {
   for k in ["Surface / Backdrop","Motion / Backdrop","Contacts / Backdrop","Sample wall","Silhouette / Backdrop",
      "Calibration / Back","Range / Legend wall","Range / Upper reveal"] { if nm==k { return true } }
   ;; The statue bays' reveal slab stood 0.2 m off the west wall.
   x< -26.0 && nm.len>9 && nm[nm.len-9:nm.len]==" / Reveal"
}

;; Where a hall piece goes in stage two: [dx, dz, turn] where turn 1 means
;; half a turn first (see _cube_place). Name rules first, then regions.
fn _cube_rule(str nm,f64 x,f64 z) list {
   if _starts(nm,"Calibration / ") || _starts(nm,"Patch ") || nm=="Reflectance chart" { return [0.0,0.0,2.0] }
   if _starts(nm,"Optics / ") || nm=="Optical Balls / Ior & Transmission" { return [0.0,0.0,3.0] }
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
   if turn==3 {
      ;; Optics counter: turned to face the hall, in front of the contacts lab.
      return [20.7-x+6.2,p[1],-5.82-z-5.49]
   }
   [x+float(rule[0]),p[1],z+float(rule[1])]
}

fn _cube_piece(str nm,f64 x,f64 y,f64 z) bool {
   x<27.3 && x> -44.0 && z> -14.0 && z<62.0 && y> -1.5 && y<9.0 && !_starts(nm,"Museum hall /") && !_starts(nm,"Entrance /") &&
   !_surface_item(nm) && !_course_item(nm)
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
      _lab(r)
      return r
   }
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
   _workyard(r)
   _proving(r)
   _firing(r)
   _yard(r)
   _bunker(r)
   _course(r)
   _courts(r)
   def list names=model_names()
   def list angles=[-0.85,1.3,0.24,-0.31,0.34]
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
      r["exhibits"]=exhibits.append({"name":name,"asset":name+".glb","position":[-25.46,y,z],
            "size":model_size,"yaw":1.570796327+yaw})
      _view(r,name+" / Exhibit",[-22.54,y+1.02,z+(i==0 || i==names.len-1 ? -0.44 : 0.44)],[-25.46,y+model_size*0.24,z],54.5)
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
   ;; On the A/C/E side of the z 24.1 partition (32.1 before the 8 m shift).
   _view(r,"Promenade / Shadow intervals",[16.6,1.53,33.0],[-7.0,2.1,34.2],58.0)
   _view(r,"Forms / Oblique light",[-22.28,1.60,9.17],[-25.12,1.66,17.92],54.0)
   _view(r,"Garden / Meadow",[24.43,1.71,34.35],[28.2,2.54,40.5],55.0)
   _compact_hall(r)
   miniatures.populate(r)
   _view(r,"Island / Beach",[-58.0,1.6,62.0],[-80.0,-1.6,86.0],62.0)
   _view(r,"Island / Shoreline",[62.0,3.0,70.0],[20.0,1.0,86.0],62.0)
   _view(r,"Island / Course",[25.0,7.5,58.0],[11.0,2.0,88.0],64.0)
   _view(r,"Island / Air",[95.0,62.0,150.0],[0.0,0.0,22.0],52.0)
   _view(r,"Stair / Formwork",[-11.55,2.15,0.12],[-13.94,3.98,-3.15],56.0)
   ;; The museum and the training halls lie under the meadow (island.ny
   ;; DEPTH). Only the meadow and the coast course stay up;
   ;; the way down is built at its true height afterwards.
   _bury(r,-12.6)
   _entrance(r,-12.6)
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
   r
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
      if chained.contains(to_str(obj["name"])) { continue }
      if _flat_finish(to_str(obj["material"])) { continue }
      def sc=obj["scale"]
      def f64 w=float(sc[0]),h=float(sc[1]),d=float(sc[2])
      def f64 low=w<h ? (w<d ? w : d) : (h<d ? h : d)
      if low<0.04 { continue }
      def f64 c=low*0.18<0.035 ? low*0.18 : 0.035
      def str key="Chamfer / "+to_str(int(w*100.0+0.5))+" "+to_str(int(h*100.0+0.5))+" "+to_str(int(d*100.0+0.5))
      if !geo.contains(key) { geo[key]=mesh.chamfer_box(float(int(w*100.0+0.5))/100.0,float(int(h*100.0+0.5))/100.0,float(int(d*100.0+0.5))/100.0,c) }
      obj["primitive"]=key
      obj["scale"]=[1.0,1.0,1.0]
   }
}

;; Finishes whose edges never read: glowing panels and strips, buried
;; footings and the soffit above the beams. They keep the plain box.
fn _flat_finish(str m) bool {
   def str f=m.len>8 && m[m.len-8:m.len]==" / under" ? m[0:m.len-8] : m
   f=="bunker_glow" || f=="bunker_light" || f=="cove" || f=="lamp_core" || f=="mineral" || f=="bunker_ceiling"
}

;; Architecture families that no code looks up by name. Exhibits, labs,
;; studies, kinetics, the range, signs the editor finds, the Loggia the
;; museum-native probe reads: all stay single nodes.
fn _merge_family(str name) bool {
   for pre in ["Museum hall /","Bunker /","Sign /","Proving /","Course hall /","Yard /","Gallery /","Entrance /","Calibration /","Island /","Field Lab /","Vault /","Silhouette /"] {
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
      def str key=to_str(obj["material"])+"|"+(ghost ? "g" : "s")+"|"+(g.get("uv",[]).len>0 ? "t" : "n")+"|"+to_str(cx)+","+to_str(cz)+"|"+(float(p[1])< -4.0 ? "u" : "a")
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
;; their usual places. Built as a chamber (no exhibits), so it generates in
;; a moment.
fn _lab(dict r) {
   r["chamber"]=true
   r["lab"]=true
   r["rigs"]=[{"variant":"motion","position":[0.0,0.0,0.0]}]
   _place(r,"Lab / Floor","box","white",[20.0,-0.17,10.0],[160.0,0.34,160.0],[],true)
   for i in range(41) {
      def f64 k=float(i)-20.0
      def bool bold=i%5==0
      def str ink=bold ? "grey" : "concrete"
      def f64 w=bold ? 0.035 : 0.012
      _place(r,"Lab / Grid x","box",ink,[k,0.002,0.0],[w,0.004,40.0])
      _place(r,"Lab / Grid z","box",ink,[0.0,0.002,k],[40.0,0.004,w])
   }
   ;; Axis marks: +X red, -Z (forward at yaw 0) blue.
   _place(r,"Lab / Axis X","box","copper",[2.5,0.004,0.0],[5.0,0.006,0.06])
   _place(r,"Lab / Axis Z","box","coat",[0.0,0.004,-2.5],[0.06,0.006,5.0])
   def heights=[0.15,0.3,0.5,0.8,1.2]
   for i in range(heights.len) {
      def f64 h=float(heights[i])
      _place(r,"Lab / Step","box","stone",[4.0+1.4*float(i),h*0.5,-4.0],[1.0,h,1.6],[],true)
   }
   _place(r,"Lab / Vault","box","dark",[-4.0,0.5,-4.0],[3.0,1.0,0.3],[],true)
   _place(r,"Lab / Climb wall","box","concrete",[0.0,1.75,-9.0],[6.0,3.5,0.4],[],true)
   _place(r,"Lab / Cube","box","grey",[-4.0,0.5,3.0],[1.0,1.0,1.0],[],true)
   _view(r,"Lab Entry",[0.0,1.7,5.0],[0.0,1.2,0.0],60.0)
   _view(r,"Lab / Overview",[12.0,9.0,12.0],[0.0,0.5,-2.0],55.0)
}
