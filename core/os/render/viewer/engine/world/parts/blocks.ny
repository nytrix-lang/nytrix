;; Museum construction adapter. Authored marker transforms, player interaction
;; and resource ownership meet here; the editable lattice and rigid fragments
;; remain reusable viewer.graphics.voxel components with no application/window state.
module core.os.render.viewer.engine.world.parts.blocks(initialize,anchors,collision,step,aim,edit,reset,materials,draw)
use core
use core.math (abs,sqrt)
use core.math.physics.bvh as tri
use core.math.physics.trace as trace
use core.math.physics.storage as arena
use core.math.physics.world as worlds
use core.math.parse.3d.gltf.scene as transforms
use core.math.parse.3d.gltf.math as matrices
use core.os.render.viewer.graphics.voxel.diorama as diorama
use core.os.render.viewer.graphics.voxel.construction as construction
use core.os.render.viewer.graphics.geometry.quaternion (qrotate)
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render as gfx

mut list _materials=[]

fn materials() list {
   if _materials.len>0 { return _materials }
   def list palette=diorama.palette(),ids=[17,15,12,13,1]
   def list names=["Timber","Stone","Sandstone","Terracotta","Slate"]
   mut list result=[]
   for i in range(ids.len) {
      def int color=int(palette[int(ids[i])])
      result=result.append({"id":ids[i],"name":names[i],"color":[
               float(color&255)/255.0,float((color>>8)&255)/255.0,float((color>>16)&255)/255.0,1.0]})
   }
   _materials=result
   result
}

fn anchors(dict data) list {
   "Read final glTF placement, including parents and the buried hall transform."
   def dict doc=data.get("gltf",data)
   def list nodes=doc.get("nodes",[]),scenes=doc.get("scenes",[])
   def int selected=int(data.get("scene_index",doc.get("scene",0)))
   if selected<0 || selected>=scenes.len { return [] }
   mut dict world={}
   for root in scenes[selected].get("nodes",[]) {
      world=transforms._gltf_build_node_world_mats(doc,int(root),matrices.mat4_identity(),world)
   }
   mut list result=[]
   for i in range(nodes.len) {
      def dict node=nodes[i],extras=node.get("extras",{})
      def record=extras.get("miniature",0)
      if !is_dict(record) || int(record.get("version",0))!=1 { continue }
      def str recipe=to_str(record.get("recipe",""))
      if recipe!="river" && recipe!="yard" { continue }
      def list m=world.get(i,[])
      ;; glTF matrices include two trailing type tags after the numeric lanes.
      if m.len<16 { continue }
      ;; The editable lattice is axis-aligned. Reject a malformed/sheared
      ;; marker rather than drawing a scene at one transform and hitting another.
      def f64 h=float(m[0])
      if !(h>=0.02 && h<=1.0) || abs(float(m[5])-h)>1e-8 || abs(float(m[10])-h)>1e-8 { continue }
      mut bool aligned=true
      for k in [1,2,3,4,6,7,8,9,11] { if abs(float(m[int(k)]))>1e-8 { aligned=false } }
      if !aligned { continue }
      result=result.append({"node":i,"kind":recipe,"seed":int(record.get("seed",diorama.SEED)),
            "name":to_str(record.get("title",node.get("name","Miniature"))),
            "origin":[float(m[12]),float(m[13]),float(m[14])],"cell":h})
   }
   result
}

fn _activate(dict owner) {
   if !owner.get("base",0) { return }
   def list items=owner.get("items",[])
   mut ptr tail=owner.get("previous",0)
   mut int i=items.len
   while i>0 {
      i-=1
      def ptr fixed=construction.collision(items[i]["state"])
      assert(tri.attach(fixed,tail),"construction static collision links")
      tail=fixed
   }
   assert(tri.attach(owner["base"],tail),"world borrows construction geometry")
   tail=owner["base"] i=items.len
   while i>0 {
      i-=1
      def ptr moving=construction.dynamic_collision(items[i]["state"])
      assert(tri.attach(moving,tail),"player borrows moving block geometry")
      tail=moving
   }
   assert(tri.attach(owner["player_tree"],tail),"player collision extension")
}

fn _release(dict owner) {
   def list items=owner.get("items",[])
   def ptr base=owner.get("base",0)
   if base && items.len>0 && tri.attachment(base)==construction.collision(items[0]["state"]) {
      _=tri.attach(base,owner.get("previous",0))
   }
   def ptr player_tree=owner.get("player_tree",0)
   if player_tree { _=tri.attach(player_tree,0) tri.destroy(player_tree) owner["player_tree"]=0 }
   for item in items {
      def dict s=item["state"]
      _=tri.attach(construction.collision(s),0)
      _=tri.attach(construction.dynamic_collision(s),0)
   }
   for item in items { _=construction.release(item["state"]) }
   def ptr q=owner.get("query",0)
   if q { free(q) owner["query"]=0 }
   owner["items"]=[] owner["base"]=0 owner["target"]={}
}

fn _clone(dict source) any {
   def dict copy={"base":source["base"],"previous":source["previous"],"items":[],
      "player_tree":tri.create(1),"query":trace.query(),"target":{},"ui":{}}
   if !copy["player_tree"] || !copy["query"] { _release(copy) return 0 }
   for item in source["items"] {
      def dict state=construction.duplicate(item["state"],source["base"])
      if state.len==0 { _release(copy) return 0 }
      copy["items"]=copy["items"].append({"name":item["name"],"kind":item["kind"],"state":state})
   }
   copy
}

fn initialize(dict state,dict data) bool {
   "Build once per physics owner; normal scene release and play snapshots own cleanup."
   if state.contains("blocks_initialized") { return is_dict(state.get("blocks",0)) }
   state["blocks_initialized"]=true
   def list places=anchors(data)
   def ptr base=state.get("tree",0)
   if places.len==0 || !base { return false }
   def dict owner={"base":base,"previous":tri.attachment(base),"items":[],
      "player_tree":tri.create(1),"query":trace.query(),"target":{},"ui":{}}
   if !owner["player_tree"] || !owner["query"] { _release(owner) return false }
   for place in places {
      def dict recipe=diorama.recipe(place["kind"],int(place["seed"]))
      if recipe.len==0 { _release(owner) return false }
      def dict built=construction.create(recipe,place["origin"],float(place["cell"]),base)
      _=diorama.release(recipe)
      if built.len==0 { _release(owner) return false }
      owner["items"]=owner["items"].append({"name":place["name"],"kind":place["kind"],"state":built})
   }
   if !worlds.own(state,"blocks",owner,_clone,_release,_activate) { _release(owner) return false }
   true
}

fn collision(dict state) ptr {
   def owner=state.get("blocks",0)
   is_dict(owner) ? owner.get("player_tree",state.get("tree",0)) : state.get("tree",0)
}

fn step(dict state,f64 dt) bool {
   def owner=state.get("blocks",0)
   if !is_dict(owner) { return false }
   mut bool ok=true
   for item in owner["items"] { if !construction.step(item["state"],dt) { ok=false } }
   ok
}

fn _allowed(dict state) bool {
   def dict d=state.get("drill",{}),b=state.get("player",{})
   d.get("mine_active",false) && d.get("mine_ready",false) && state.get("walk",false) && !state.get("ghost",false) &&
   !state.get("fall",{}).get("arena",0) && !b.get("swimming",false) && !b.get("recovery",0)
}

fn _visible(dict owner,list eye,list forward,f64 reach,f64 distance) bool {
   def ptr q=owner["query"]
   !trace.ray(q,owner["player_tree"],float(eye[0]),float(eye[1]),float(eye[2]),
      float(forward[0])*reach,float(forward[1])*reach,float(forward[2])*reach) ||
   trace.fraction(q)*reach>=distance-0.0001
}

fn _placeable(dict s,dict hit) bool {
   if int(hit.get("root",0))!=0 { return false }
   def list c=hit.get("adjacent",[])
   if c.len!=3 { return false }
   def int x=int(c[0]),y=int(c[1]),z=int(c[2])
   x>=0 && y>=0 && z>=0 && x<int(s["nx"]) && y<int(s["ny"]) && z<int(s["nz"]) && construction.get(s,x,y,z)==0
}

fn aim(dict state,dict body,list eye,list forward,f64 reach=6.0) dict {
   def dict ui={"name":"","can_break":false,"can_place":false,"can_reset":false,
      "hint":"Aim at a miniature's blocks or building foundation"}
   def owner=state.get("blocks",0)
   if !is_dict(owner) { return ui }
   owner["target"]={} owner["ui"]=ui
   if eye.len!=3 || forward.len!=3 || !(reach>0.0 && reach<=6.0) { return ui }
   def f64 norm=sqrt(float(forward[0])*float(forward[0])+float(forward[1])*float(forward[1])+float(forward[2])*float(forward[2]))
   if !(norm>1e-9) { return ui }
   def list direction=[float(forward[0])/norm,float(forward[1])/norm,float(forward[2])/norm]
   def list items=owner["items"]
   mut f64 distance=reach
   mut int selected= -1
   mut dict nearest={}
   for i in range(items.len) {
      def dict s=items[i]["state"]
      if !s.get("arena",0) { continue }
      ;; Reject miniatures whose bounds cannot meet the aim ray within reach
      ;; before walking their voxel cells.
      def list low=s.get("lower",0)
      if is_list(low) && low.len>=3 {
         def f64 cell=float(s.get("cell",1.0)),pad=0.5
         def list hi=[float(low[0])+float(s.get("nx",0))*cell+pad,float(low[1])+float(s.get("ny",0))*cell+pad,
            float(low[2])+float(s.get("nz",0))*cell+pad]
         mut f64 tmin=0.0,tmax=distance
         mut bool miss=false
         for axis in range(3) {
            def f64 o=float(eye[axis]),dir=float(direction[axis])
            def f64 lo=float(low[axis])-pad
            if abs(dir)<1e-9 {
               if o<lo || o>hi[axis] { miss=true break }
            } else {
               def f64 a=(lo-o)/dir,b=(hi[axis]-o)/dir
               if a>b { a,b=b,a }
               if a>tmin { tmin=a }
               if b<tmax { tmax=b }
               if tmin>tmax { miss=true break }
            }
         }
         if miss { continue }
      }
      def dict hit=construction.aim(s,eye,direction,distance)
      if hit.get("hit",false) { distance=float(hit["distance"]) selected=i nearest=hit }
   }
   if selected<0 { return ui }
   if !_visible(owner,eye,direction,reach,distance) { ui["hint"]="The miniature is behind another surface" return ui }
   def dict item=items[selected],s=item["state"]
   owner["target"]={"index":selected,"hit":nearest,"body":body,"eye":eye,"forward":direction,"reach":reach}
   ui["name"]=item["name"] ui["can_reset"]=true
   ui["can_break"]=!nearest.get("foundation",false)
   ui["material"]=nearest.get("material",0)
   ui["can_place"]=_placeable(s,nearest)
   ui["hint"]=int(nearest.get("root",0))!=0 ? "Break loose blocks; place on the foundation" :
   nearest.get("foundation",false) ? "Build on this foundation" : "Break this block or place on its face"
   ui
}

fn _target(dict state) dict {
   def owner=state.get("blocks",0)
   if !is_dict(owner) || !_allowed(state) { return {} }
   def dict target=owner.get("target",{})
   if !target.contains("hit") { return {} }
   def dict hit=target["hit"]
   if !_visible(owner,target["eye"],target["forward"],float(target["reach"]),float(hit["distance"])) { return {} }
   target
}

fn edit(dict state,bool place,int material) bool {
   def dict target=_target(state)
   if target.len==0 { return false }
   def dict owner=state["blocks"],item=owner["items"][int(target["index"])]
   def dict result=construction.edit(item["state"],target["hit"],place,material,target["body"])
   if !result.get("ok",false) { owner["ui"]["hint"]=result.get("reason","Edit rejected") }
   result.get("changed",false)
}

fn reset(dict state) bool {
   def dict target=_target(state)
   if target.len==0 { return false }
   def dict owner=state["blocks"],item=owner["items"][int(target["index"])]
   def bool restored=construction.reset(item["state"],target["body"])
   if !restored { owner["ui"]["hint"]="Reset blocked: move clear of the miniature and try again" }
   restored
}

fn _outline(list center,list rotation,f64 half,list color) {
   mut list corners=[]
   for i in range(8) {
      def list local=[(i&1)==0 ? -half : half,(i&2)==0 ? -half : half,(i&4)==0 ? -half : half]
      def list moved=rotation.len==4 ? qrotate(rotation,local) : local
      corners=corners.append([float(center[0])+float(moved[0]),float(center[1])+float(moved[1]),float(center[2])+float(moved[2])])
   }
   for i in range(8) { for bit in [1,2,4] {
         if (i&int(bit))==0 { solid.line(corners[i],corners[i|int(bit)],color,0.0025) }
      } }
}

fn draw(dict state,list world) {
   def owner=state.get("blocks",0)
   if !is_dict(owner) { return }
   solid.flush()
   for item in owner["items"] { _=construction.draw(item["state"],world) }
   if !_allowed(state) { return }
   def dict target=owner.get("target",{})
   if !target.contains("hit") { return }
   def dict s=owner["items"][int(target["index"])]["state"],hit=target["hit"]
   def list low=s["lower"],c=hit["cell"]
   def f64 h=float(s["cell"])
   mut list center=[float(low[0])+(float(c[0])+0.5)*h,float(low[1])+(float(c[1])+0.5)*h,float(low[2])+(float(c[2])+0.5)*h]
   mut list rotation=[]
   if int(hit.get("root",0))!=0 {
      def ptr w=s["arena"]
      def int row=arena.resolve(w,int(hit["handle"]))
      if !row { return }
      center=[tri.read_f(w,row),tri.read_f(w,row+1),tri.read_f(w,row+2)]
      rotation=[tri.read_f(w,row+23),tri.read_f(w,row+24),tri.read_f(w,row+25),tri.read_f(w,row+26)]
   }
   _=gfx.set_model_matrix(world)
   if !hit.get("foundation",false) { _outline(center,rotation,h*0.515,[0.95,0.86,0.48,1.0]) }
   if _placeable(s,hit) {
      def list next=hit["adjacent"]
      _outline([float(low[0])+(float(next[0])+0.5)*h,float(low[1])+(float(next[1])+0.5)*h,float(low[2])+(float(next[2])+0.5)*h],[],h*0.515,[0.44,0.88,0.77,1.0])
   }
}
