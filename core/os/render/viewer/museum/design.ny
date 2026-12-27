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
use core.os.render.viewer.museum.bay as contact_bay
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.plan as plan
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

fn _label(dict r,str text,list pos,f64 height,bool reverse=false,f64 width=0.0) {
   "Cap height `height`; a `width` above 0 shrinks a long label to fit it."
   def key="Sign / "+text
   def geo=r["geometry"]
   def mesh=lettering.sign(text)
   geo[key]=mesh
   mut f64 unit=height/6.0
   if width>0.0 {
      ;; The mesh is centered on x: its widest point is the half width.
      def list ps=mesh.get("positions",[])
      mut f64 half=0.0
      mut int i=0
      while i<ps.len { half=max(half,abs(float(ps[i]))) i+=3 }
      if half>0.0 && 2.0*half*unit>width { unit=width/(2.0*half) }
   }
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

fn _proving(dict r) {
   _kit_materials(r)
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
   _place(r,"Proving / Vault pad","box","pad_sand",[46.2,0.104,2.0],[13.6,0.008,4.0])
   _label(r,"Vault",[39.0,0.11,2.0],0.3)
   ;; Climb: blocks to scramble and mantle, each a little taller.
   def list climb=[[41.0,1.2],[44.5,1.8],[48.0,2.4],[51.5,3.0]]
   for c in climb {
      def f64 h=float(c[1])
      _block(r,"Proving / Climb "+to_str(c[1]),float(c[0]),10.0,2.4,3.0,h,"kit_sage")
      ;; Mantle ledges carry a green lip band (runnable teal, vaultable amber).
      _place(r,"Proving / Climb "+to_str(c[1])+" / Lip","box","kit_climb",[float(c[0]),0.1+h-0.07,10.0],[2.42,0.12,3.02])
   }
   _place(r,"Proving / Climb pad","box","pad_sage",[46.2,0.104,10.0],[13.6,0.008,4.4])
   _label(r,"Climb",[39.0,0.11,10.0],0.3)
   ;; Gap jumps along Z: a step up, then gaps of 1.5, 2.5 and 3.5 m.
   _block(r,"Proving / Gap step",60.0,-8.4,2.0,1.2,0.8,"kit_clay")
   mut f64 z=-6.6
   for gap in [0.0,1.5,2.5,3.5] {
      z+=float(gap)
      _block(r,"Proving / Gap",60.0,z,2.0,2.0,1.6,"kit_clay")
      z+=2.0
   }
   _place(r,"Proving / Gap pad","box","pad_clay",[60.0,0.104,-0.7],[3.4,0.008,17.4])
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
   _place(r,"Proving / Rope pad","box","pad_sky",[72.0,0.104,-6.0],[12.0,0.008,3.6])
   _label(r,"Rope swing",[72.0,0.11,-9.0],0.3)
   ;; Poles (engine/world/ropes.ny, poles): three 6 m steel posts 2.8 m
   ;; apart off a 1.6 m deck. Climb with W/S, circle with A/D, Space kicks
   ;; off the way you face away from the pole.
   _block(r,"Proving / Pole deck",42.5,-6.0,1.6,1.6,1.6,"kit_rose")
   for x in [45.0,47.8,50.6] {
      _place(r,"Proving / Pole","cylinder","brushed",[x,3.1,-6.0],[0.1,6.0,0.1],[],true)
      _place(r,"Proving / Pole cap","cylinder","bronze",[x,6.12,-6.0],[0.16,0.05,0.16])
   }
   _place(r,"Proving / Pole pad","box","pad_rose",[47.0,0.104,-6.0],[10.6,0.008,3.0])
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
   def yard=plan.zone("yard")[2]
   def f64 north=float(yard[2]),south=float(yard[3])
   _slab(r,"Yard / Floor","floor",cx,(north+south)*0.5,40.0,south-north)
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
   ;; window jumps and the long run, to a post that holds it at 3.0 m. The
   ;; post stands beside the line with its arm reaching over, so a rider
   ;; letting go at the end flies on past it instead of into it.
   _place(r,"Yard / Zip mast","box","dark",[69.0,0.1+4.5+1.1,-17.5],[0.16,2.2,0.16],[],true)
   _place(r,"Yard / Zip arm","box","dark",[69.0,0.1+4.5+2.12,-17.5],[0.5,0.12,0.12],[],true)
   _place(r,"Yard / Zip post","box","dark",[45.6,0.1+1.51,-17.95],[0.2,3.02,0.2],[],true)
   _place(r,"Yard / Zip post arm","box","dark",[45.6,3.05,-17.74],[0.12,0.12,0.48],[],true)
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
      _place(r,"Yard / Window ledge","box","bronze",[x,0.1+sill-0.025,-14.5],[0.6,0.06,1.6],[],true)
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
      for z in [lz-1.35,lz+1.35] { _place(r,"Yard / Tunnel wall","box","kit_b",[x,0.7,z],[4.0,1.2,0.3],[],true) }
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
   ;; The firing line crosses the divider ends: lift it clear of their tops.
   _place(r,"Range / Firing line","box","bronze",[72.0,0.109,25.5],[0.06,0.006,16.0])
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
   ;; An unlocked exit behind the last target lets the player loop back
   ;; along the outside of the lane without backtracking through the vault puzzle.
   _kit_wall(r,"Range / Exit",43.5,31.5,4.0,2.8,false,2)
   _place(r,"Range / Exit light","box","kit_run",[43.64,2.39,31.5],[0.036,0.07,1.14])
   _label(r,"Exit",[45.1,0.119,31.5],0.18)
   _view(r,"Firing range",[76.5,1.7,25.5],[50.0,1.0,25.5],60.0)
}

;; The proving ground, firing range and parkour yard share one concrete
;; hall 12.6 m under the meadow (island.ny DEPTH, isle.glsl hall). It is
;; built here at ground level, then create() lowers it and gives its
;; materials a dark occlusion so no skylight fills it: rows of ceiling
;; strips and lamps light it. Hall x 36..82, z -37..39, ceiling 10.6 m.
fn _bunker_materials(dict r) {
   r["materials"]["bunker_ceiling"]=_surface("Bunker / plaster ceiling",[0.80,0.78,0.74,1.0],0.90)
   def glow=_surface("Bunker / ceiling glow",[0.96,0.94,0.90,1.0],0.6)
   glow["emissiveFactor"]=[0.62,0.58,0.50]
   r["materials"]["bunker_glow"]=glow
   def light=_surface("Bunker / light strip",[1.0,1.0,1.0,1.0],0.5)
   light["emissiveFactor"]=[1.0,0.92,0.80]
   r["materials"]["bunker_light"]=light
}

;; The vault: the one closed room left, a key puzzle on the course pad
;; (doors.ny lock 1 in its north wall; the key comes from a vault.ny crate).
fn _vault_room(dict r) {
   ;; The vault: a closed room on the course floor, x 88.5..94.5, z 12..17,
   ;; clear of the Tide and Tern paths. Its door (doors.ny, lock 1) is in
   ;; the north wall at x 91.55; the key comes from a crate (vault.ny).
   _place(r,"Vault / North","box","concrete",[89.675,1.6,12.0],[2.65,3.0,0.3],[],true)
   _place(r,"Vault / North","box","concrete",[93.375,1.6,12.0],[2.55,3.0,0.3],[],true)
   _place(r,"Vault / Lintel","box","concrete",[91.55,2.7,12.0],[1.1,0.8,0.3],[],true)
   _place(r,"Vault / South","box","concrete",[91.5,1.6,17.0],[6.3,3.0,0.3],[],true)
   for x in [88.5,94.5] { _place(r,"Vault / Side","box","concrete",[float(x),1.6,14.5],[0.3,3.0,4.7],[],true) }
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
}

;; Everything in the training column: field lab, proving ground, firing
;; range, parkour yard and climbing course, with the vault on the course.
fn _training_wing(dict r) {
   _bunker_materials(r)
   _vault_room(r)
   _workyard(r)
   _proving(r)
   _firing(r)
   _yard(r)
   _course(r)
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
   _label(local,to_str(ids[bay])+"  "+to_str(titles[bay]),[0.0,2.61,-14.353],0.284,false,5.0)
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
         r["rigs"]=stations.append({"variant":"motion","position":[x,0.26,0.0],"exhibit":true})
      }
   }
   _place(r,"Silhouette / Backdrop","box","walkway",[13.84,1.66,3.0],[0.22,3.12,5.0],[],true)
   _place(r,"Silhouette / Dais","box","stone",[12.0,0.18,3.0],[2.0,0.16,2.0],[],true)
   _place(r,"Silhouette / Vessel","flask","brushed",[12.0,0.26,3.0],[3.17,3.17,3.17])
   _lightwell(r)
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
   ;; One shared metric mesh. Its bounds match the pivots in kinetics.
   r["geometry"]["cascade_tile"]=mesh.chamfer_box(0.58,1.08,0.10,0.009)
   def f64 ty=_compact() ? 0.64 : 1.0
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
         if _starts(nm[6:nm.len]," / Fin") || _starts(nm[6:nm.len]," / Hood") || _starts(nm[6:nm.len]," / Slot") { continue }
         ;; The frieze hung on the hall's north wall; with the halls gone the
         ;; wing keeps a full-height screen right behind it.
         if _starts(nm[6:nm.len]," / Wall") { o["translation"]=[x,1.99,z1+0.115] o["scale"]=[float(sc[0]),3.98,float(sc[2])] keep=keep.append(o) continue }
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
      "Yard / Footing","Yard / limestone","Range / Footing","Range / limestone","Proving / Footing","Proving / limestone",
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
      def f64 base=bool(row[3]) || mark[0]=="range" || mark[0]=="yard" || mark[0]=="proving" ? plan.PAD_TOP : 0.0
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
   _view(r,"Lab / Plan",[33.0,131.0,-17.0],[33.0,0.0,-17.5],60.0)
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

fn _lab_floor(dict r) {
   def tiles=_floor_tiles(plan.paths())
   for i in range(2) {
      for q in tiles[i] {
         def f64 x0=float(q[0]),x1=float(q[1]),z0=float(q[2]),z1=float(q[3])
         _place(r,i==0 ? "Lab / Floor" : "Plaza / Walk","box",i==0 ? "white" : "dark",
            [(x0+x1)*0.5,-0.17,(z0+z1)*0.5],[x1-x0,0.34,z1-z0])
      }
   }
}

fn _halls(dict r,f64 spacing,f64 aisle,f64 pedestal,f64 model_size,f64 pitch) {
   _view(r,"Museum Overlook",[58.0,51.5,57.0],[-2.2,0.5,27.0],50.0)
   _view(r,"Museum hall / Entry",[24.65,2.2,32.0],[-18.0,1.39,32.0],54.0)
   _view(r,"Museum / East concourse",[-12.0,2.2,6.7],[0.3,1.25,1.7],56.0)
   _view(r,"Museum / Materials laboratory",[-5.0,1.74,3.08],[-5.0,1.78,-1.55],49.0)
   _bunker_materials(r)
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
   _view(r,"Stair / Formwork",[-11.55,2.15,0.12],[-13.94,3.98,-3.15],56.0)
   _training_wing(r)
   ;; What once stood up on the meadow over the halls (sculpture, park
   ;; sign) has no place in the lab.
   ;; The Optics wing bench (labs.populate bay 2) is caught by the optics
   ;; counter's turn rule (_cube_place turn 3) and lands outside the hall's
   ;; north wall (z < -14); the counter by the contacts lab is the optics
   ;; station, so the stray bench goes.
   mut list keep=[]
   for o in r["objects"] {
      def str nm=to_str(o["name"])
      if _surface_item(nm) { continue }
      if _starts(nm,"Optics / ") && float(o["translation"][2])< -14.0 { continue }
      if _hall_leftover(o) { continue }
      ;; The workshop's samples, signs and lintels sit on the plane the hall
      ;; wall had (z -13.0); stand the backdrops right behind them, and the
      ;; sample wall (which stood in front of that plane) would bury the
      ;; sample spheres.
      if nm=="Sample wall" { continue }
      if nm=="Surface / Backdrop" || nm=="Motion / Backdrop" || nm=="Contacts / Backdrop" {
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
      if chained.contains(to_str(obj["name"])) || obj["name"]=="Lab / Floor" || obj["name"]=="Plaza / Walk" { continue }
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
   for pre in ["Museum hall /","Bunker /","Lab / Grid ","Lab / Floor","Plaza / Walk","Plaza / Edge","Sign /","Proving /","Course hall /","Yard /","Gallery /","Entrance /","Calibration /","Island /","Field Lab /","Vault /","Silhouette /"] {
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
   ;; A flat floor 960 m across (author caps a piece under 1 km): in practice
   ;; the lab never ends.
   _lab_floor(r)
   def int paint=r["objects"].len
   for i in range(41) {
      def f64 k=float(i)-20.0
      def bool bold=i%5==0
      def str ink=bold ? "grey" : "concrete"
      def f64 w=bold ? 0.035 : 0.012
      ;; No coplanar faces (z-fighting flicker at range without reverse-Z):
      ;; x lines float 8 mm over the floor, z lines 12 mm above them.
      _place(r,"Lab / Grid x","box",ink,[k,0.010,bz+3.5],[w,0.004,33.0])
      if k< -13.0 { continue }
      _place(r,"Lab / Grid z","box",ink,[0.0,0.022,bz+k],[40.0,0.004,w])
   }
   ;; Axis marks: +X red, -Z (forward at yaw 0) blue.
   _place(r,"Lab / Axis X","box","copper",[2.5,0.034,bz],[5.0,0.006,0.06])
   _place(r,"Lab / Axis Z","box","coat",[0.0,0.034,bz-2.5],[0.06,0.006,5.0])
   ;; These are registration marks, not tiny ledges under the feet.
   for i in range(paint,r["objects"].len) { r["objects"][i]["extras"]={"collide":false} }
   def heights=[0.15,0.3,0.5,0.8,1.2]
   for i in range(heights.len) {
      def f64 h=float(heights[i])
      _place(r,"Lab / Step","box","stone",[4.0+1.4*float(i),h*0.5,bz-4.0],[1.0,h,1.6],[],true)
   }
   _place(r,"Lab / Vault","box","dark",[-4.0,0.5,bz-4.0],[3.0,1.0,0.3],[],true)
   _place(r,"Lab / Climb wall","box","kit_b",[0.0,1.75,bz-9.0],[6.0,3.5,0.4],[],true)
   _place(r,"Lab / Cube","box","grey",[-4.0,0.5,bz+3.0],[1.0,1.0,1.0],[],true)
   _lab_course(r)
   _entry_marks(r,bz,heights)
   _wayfinding(r)
   _lab_pool(r)
   _lab_sand(r)
   _lab_stair(r)
   _view(r,"Lab Entry",[0.0,1.7,bz+5.0],[0.0,1.2,bz],60.0)
   _view(r,"Lab / Overview",[12.0,9.0,bz+12.0],[0.0,0.5,bz-2.0],55.0)
   _view(r,"Lab / Move course",[0.5,14.0,bz-4.0],[0.5,0.5,bz-28.0],62.0)
   _view(r,"Lab / Pool",[20.0,5.5,bz+12.0],[28.0,1.5,bz],55.0)
   _view(r,"Lab / Halls",[60.0,40.0,-30.0],[30.0,0.0,10.0],60.0)
   _view(r,"Lab / Stair",[plan.STAIR_X-3.5,1.7,plan.STAIR_Z+5.5],[plan.STAIR_X,0.6,plan.STAIR_Z+0.5],55.0)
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
      for level in [2.50,2.80] {
         _place(r,"Calibration / Ascent","box","kit_climb",[0.197*float(side),level,z],
            [0.52,0.10,0.012],[0.0,0.0,-0.34202014*float(side),0.93969262])
      }
      for i in range(1,7) {
         def f64 w=i%2==0 ? 0.39 : 0.18
         _place(r,"Calibration / Half metre","box","kit_climb",[(2.94-w*0.5)*float(side),0.5*float(i),z],[w,0.045,0.012])
      }
   }
   _place(r,"Calibration / Vault lip","box","kit_vault",[-4.0,0.89,bz-3.84],[2.91,0.085,0.012])
   _label(r,"VAULT",[-4.0,0.35,bz-3.84],0.26)
   for i in range(heights.len) {
      def f64 h=float(heights[i])
      _place(r,"Calibration / Step edge","box","kit_run",[4.0+1.4*float(i),h-0.058,bz-3.19],[0.93,0.053,0.012])
   }
   for i in range(first,r["objects"].len) { r["objects"][i]["extras"]={"collide":false} }
}

;; The move course: the park's yard and proving stations the body checks
;; need (stairs, long wall run, lookout ladder and zipline, rope swing,
;; poles, hook rail), at their park positions plus plan.MOVES_DX/DZ on a
;; 0.1 m slab, so they stand at the park's design heights (floor 0.1) and
;; engine/world/ropes.ny moves its fixtures by the same offset. A park
;; spawn (x, y, z) is (x-58, y+12.6, z-57) here.
fn _lab_course(dict r) {
   _kit_materials(r)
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
   _label(r,"Stairs",[60.0+dx,0.12,-10.3+dz],0.26)
   ;; Long wall run: 11 m of teal-banded wall between two decks.
   for x in [41.0,56.0] { _block(r,"Lab / Run deck",x+dx,-21.5+dz,2.0,2.4,1.6,"kit_rose") }
   _kit_wall(r,"Lab / Run wall",48.5+dx,-22.9+dz,11.0,4.2,true,0)
   _run_band(r,"Lab / Run wall",48.5+dx,-22.9+dz,11.0,true,[])
   _place(r,"Lab / Run pad","box","pad_rose",[48.5+dx,0.104,-21.5+dz],[11.0,0.008,2.4])
   _label(r,"Wall run",[48.5+dx,0.12,-20.0+dz],0.3)
   ;; Lookout with its east ladder, and the zipline from its roof mast.
   _block(r,"Lab / Lookout",68.0+dx,-17.0+dz,2.4,2.4,4.5,"kit_clay")
   r["geometry"]["Lab / Ladder"]=ladder.mesh(5.5,0.48,0.3,0.4)
   _place(r,"Lab / Ladder","Lab / Ladder","wood",[69.26+dx,0.1,-17.0+dz],[1.0,1.0,1.0],[0.0,0.70710678,0.0,0.70710678])
   _place(r,"Lab / Zip mast","box","dark",[69.0+dx,0.1+4.5+1.1,-17.5+dz],[0.16,2.2,0.16],[],true)
   _place(r,"Lab / Zip arm","box","dark",[69.0+dx,0.1+4.5+2.12,-17.5+dz],[0.5,0.12,0.12],[],true)
   _place(r,"Lab / Zip post","box","dark",[45.6+dx,0.1+1.51,-17.95+dz],[0.2,3.02,0.2],[],true)
   _place(r,"Lab / Zip post arm","box","dark",[45.6+dx,3.05,-17.74+dz],[0.12,0.12,0.48],[],true)
   _label(r,"Ladder  Zipline",[68.0+dx,0.12,-15.2+dz],0.24)
   ;; Rope swing: two decks 9 m apart, the ropes from a gantry between.
   for x in [67.6,76.4] { _block(r,"Lab / Rope deck",x+dx,-6.0+dz,2.4,2.4,1.6,"kit_sky") }
   _gantry(r,69.4+dx,74.6+dx,-6.0+dz,7.1)
   _place(r,"Lab / Rope pad","box","pad_sky",[72.0+dx,0.104,-6.0+dz],[12.0,0.008,3.6])
   _label(r,"Rope swing",[72.0+dx,0.12,-9.0+dz],0.3)
   ;; Poles: three 6 m posts 2.8 m apart off a 1.6 m deck.
   _block(r,"Lab / Pole deck",42.5+dx,-6.0+dz,1.6,1.6,1.6,"kit_rose")
   for x in [45.0,47.8,50.6] {
      _place(r,"Lab / Pole","cylinder","chrome",[x+dx,3.1,-6.0+dz],[0.1,6.0,0.1],[],true)
      _place(r,"Lab / Pole cap","cylinder","bronze",[x+dx,6.12,-6.0+dz],[0.16,0.05,0.16])
   }
   _place(r,"Lab / Pole pad","box","pad_rose",[47.0+dx,0.104,-6.0+dz],[10.6,0.008,3.0])
   _label(r,"Poles",[44.0+dx,0.12,-3.8+dz],0.3)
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
   _label(r,"Roll under",[x-1.2,0.12,z+0.4],0.26)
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
   _label(r,"Hook",[x-2.2,0.022,z+9.0],0.3)
}

;; The swim tank east of the spawn: 0.3 m walls 2.6 m high on a 0.1 m deck
;; around an 8 by 10 m basin, water at plan.LAB_POOL_LEVEL (museum/game.ny
;; _lab_water), and steps up the south side to the rim.
fn _lab_pool(dict r) {
   def f64 x=plan.LAB_POOL_X,z=plan.LAB_POOL_Z,hx=plan.LAB_POOL_HX,hz=plan.LAB_POOL_HZ
   ;; Double sided: a swimmer inside the volume sees its surface and sides.
   r["materials"]["lab_water"]={"name":"Lab / Water","alphaMode":"BLEND","doubleSided":true,"pbrMetallicRoughness":{
         "baseColorFactor":[0.12,0.40,0.55,0.30],"roughnessFactor":0.06,"metallicFactor":0.0}}
   _place(r,"Lab / Pool deck","box","stone",[x,0.05,z+2.4],[2.0*hx+0.6,0.1,2.0*hz+5.4],[],true)
   for sx in [-1.0,1.0] { _block(r,"Lab / Pool wall",x+sx*(hx+0.15),z,0.3,2.0*hz+0.6,2.6,"kit_sky") }
   for sz in [-1.0,1.0] { _block(r,"Lab / Pool wall",x,z+sz*(hz+0.15),2.0*hx,0.3,2.6,"kit_sky") }
   _stairs(r,"Lab / Pool steps",x,z+hz+0.3+15.0*0.30,-1.0,1.6,15,0.17,0.30)
   ;; The water fills the basin and is drawn only: the body passes through
   ;; it (collide off), or the swimmer walked on the water (2026-12-25).
   def f64 level=plan.LAB_POOL_LEVEL
   ;; Its underside stays 1 cm above the deck (top 0.1 m): coplanar, the two
   ;; fought over the basin floor.
   _place(r,"Lab / Water","box","lab_water",[x,0.5*(level+0.11),z],[2.0*hx-0.02,level-0.11,2.0*hz-0.02])
   r["objects"][r["objects"].len-1]["extras"]={"collide":false}
   _label(r,"Pool",[x-2.2,0.12,z+hz+1.2],0.3)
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
   _label(r,"Sand",[x-2.2,0.022,z+h+1.6],0.3)
}
