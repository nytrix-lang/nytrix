;; Interactive voxel landscapes on two reachable Museum tables. The meshless
;; anchors survive authoring unchanged; the engine reads their final world
;; transforms after the hall is lowered beneath the island.
module core.os.render.viewer.museum.miniatures(populate)
use core
use core.common as common
use core.os.render.viewer.geometry.lettering as lettering

fn _place(dict r,str name,str shape,str finish,list p,list size,dict extra={}) {
   def list items=r["objects"]
   r["objects"]=items.append({"name":name,"primitive":shape,"material":finish,
         "translation":p,"scale":size,"extras":extra})
}

fn _label(dict r,str name,str text,list p,f64 height) {
   def str key="Miniatures / Lettering / "+name
   r["geometry"][key]=lettering.sign(text)
   def f64 unit=height/6.0
   _place(r,key,key,"miniature_letter",p,[unit,unit,unit],{"collide":false})
}

fn _table(dict r,str title,str recipe,f64 x,f64 z,f64 width,f64 depth,f64 cell) {
   def str name="Miniatures / "+title
   def dict solid={"physics":"static","shape":"box"}
   ;; A thin slab and two inset supports keep the landscape readable from
   ;; standing height. The yard's foundation sits two centimetres proud of
   ;; the slab, avoiding coplanar faces at the permanent tabletop.
   def f64 top=recipe=="yard" ? 0.84 : 0.86
   def f64 leg_height=top-0.20
   _place(r,name+" / Top","bevel","miniature_slate",[x,top-0.05,z],[width,0.10,depth],solid)
   for side in [-1.0,1.0] {
      _place(r,name+" / Support "+to_str(side),"box","miniature_frame",
         [x+float(side)*width*0.29,0.10+leg_height*0.5,z],[0.10,leg_height,depth*0.52],solid)
   }
   ;; Controls appear in the aimed miniature's HUD. Only its title belongs
   ;; on the stand, set into the front edge rather than a separate billboard.
   _label(r,title,title,[x,top-0.073,z+depth*0.5+0.003],0.045)
   ;; Canonical build bounds, palette and occupied cells belong to diorama's
   ;; named recipe. Keeping them out of the marker prevents stale duplicate
   ;; dimensions when a recipe changes. The node TRS is authoritative.
   _place(r,name+" / Anchor","group","miniature_slate",[x,0.86,z],[cell,cell,cell],
      {"miniature":{"version":1,"recipe":recipe,"seed":24681357,"title":title}})
   def list views=r["cameras"]
   r["cameras"]=views.append({"name":name,"eye":[x+1.85,2.15,z+3.0],
         "target":[x,1.18,z],"fov":51.0,
         "expected":"Point at the miniature to build. Break a support, place blocks, or reset this miniature."})
}

fn populate(dict r) {
   r["materials"]["miniature_slate"]={"name":"Miniatures / warm slate","pbrMetallicRoughness":{
         "baseColorFactor":[0.25,0.27,0.25,1.0],"roughnessFactor":0.78,"metallicFactor":0.0}}
   r["materials"]["miniature_frame"]={"name":"Miniatures / charcoal stand","pbrMetallicRoughness":{
         "baseColorFactor":[0.12,0.14,0.13,1.0],"roughnessFactor":0.78,"metallicFactor":0.0}}
   r["materials"]["miniature_letter"]={"name":"Miniatures / warm ivory lettering","pbrMetallicRoughness":{
         "baseColorFactor":[0.76,0.74,0.66,1.0],"roughnessFactor":0.76,"metallicFactor":0.0}}
   ;; Align both visitor edges 0.7 m behind the eight-metre promenade.
   ;; The central sightline and the crossings at x +/-11 remain open. The
   ;; wider hall uses the same arrangement eight metres further south.
   def f64 front=common.env_toggle("NY_MUSEUM_COMPACT",true) ? 19.3 : 27.3
   _table(r,"River Crossing","river",-5.3,front-1.34,3.16,2.68,0.06)
   _table(r,"Construction Yard","yard",5.3,front-1.04,2.68,2.08,0.15)
}
