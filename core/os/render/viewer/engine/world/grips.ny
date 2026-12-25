;; Hand holds for carried tools, solved from the meshes and kept on disk.
;; Drop in another weapon or another humanoid and the hands follow.
module core.os.render.viewer.engine.world.grips(load,load_holds,hold_specs,solve)
use core
use core.common as cmn
use core.os (file_read,file_write,file_exists)
use core.os.path as path
use core.tbuf (f64buf_load,f64buf_store)
use core.math.parse.data.json as json
use core.math.hash as hashing
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.geometry as geometry
use core.math.physics.grasp as grasp
use core.math.physics.bvh as tri
use core.tbuf (i32buf_load,i32buf_store)
use core.os.render.viewer.engine.world.service as service

;; Raise when the solver changes its answers.
def int EDITION=8

;; Callers ask again every few frames: keep sizes and answers in memory.
;; Reading both GLBs whole to size them was 70 MB of garbage in 40 s idle.
mut any _sizes=0
mut any _memo=0

fn _size(str file) int {
   if !is_dict(_sizes) { _sizes=dict(16) }
   if _sizes.contains(file) { return int(_sizes[file]) }
   mut int n=0
   match file_read(file) { ok(text) -> { n=len(text) } err(e) -> { _=e } }
   _sizes[file]=n
   n
}

fn _recall(str key) any {
   if !is_dict(_memo) { _memo=dict(16) }
   _memo.get(key,0)
}

fn _keep(str key,dict v) dict {
   if !is_dict(_memo) { _memo=dict(16) }
   if v.contains("contacts") { _memo[key]=v }
   v
}

fn _wrist(list nodes,str name) int {
   for i in range(nodes.len) { if to_str(nodes[i].get("name",""))==name { return i } }
   -1
}

;; `pivot` is the receiver origin in the mesh and `sign` +1 when it faces -Z.
fn load(str tool,str rig,dict data,list pivot,f64 sign) dict {
   def str key="grip-"+path.basename(tool)+"-"+to_str(_size(tool))+"-"+to_str(_size(rig))+"-"+to_str(EDITION)+".json"
   def known=_recall(key)
   if is_dict(known) { return known }
   _keep(key,_load(key,tool,rig,data,pivot,sign))
}

fn _load(str key,str tool,str rig,dict data,list pivot,f64 sign) dict {
   def str file=path.join(path.cache_dir(),key)
   ;; Every model is solved on first use and cached; nothing ships prebaked.
   if file_exists(file) {
      match file_read(file) {
         ok(text) -> {
            def saved=json.json_decode(text)
            if is_dict(saved) && saved.contains("contacts") { return saved }
         }
         err(e) -> { _=e }
      }
   }
   def body=gltf.load_gltf_file(rig)
   if !is_dict(body) || !body.contains("gltf") { return {} }
   def nodes=body["gltf"]["nodes"]
   def int a=_wrist(nodes,"Hand.R"),b=_wrist(nodes,"Hand.L")
   def right=a<0 ? {} : grasp.hand(nodes,a),left=b<0 ? {} : grasp.hand(nodes,b)
   mut dict out={}
   if right.len>0 && left.len>0 {
      def s=geometry.soup(data)
      def ptr p=s["points"]
      for i in range(int(s["count"])) {
         f64buf_store(p,i*3,sign*(f64buf_load(p,i*3)-float(pivot[0])))
         f64buf_store(p,i*3+1,f64buf_load(p,i*3+1)-float(pivot[1]))
         f64buf_store(p,i*3+2,sign*(f64buf_load(p,i*3+2)-float(pivot[2])))
      }
      def ptr tree=geometry.collide(s)
      def g=grasp.trigger_hold(right,left,tree,geometry.bounds(s),cmn.env_truthy("NY_GRIP_TRACE"))
      if g.contains("right") && cmn.env_truthy("NY_GRIP_TRACE") {
         print("[grip]",path.basename(tool),"right clips",grasp.clips(right,tree,g["right"]),"left clips",grasp.clips(left,tree,g["left"]))
         for side in ["right","left"] { for i in range(g[side]["bends"].len) { print("[grip]",side,"digit",i,"bend",g[side]["bends"][i]) } }
      }
      if g.contains("right") {
         mut list contacts=[]
         for side in [["left",1.0],["right",-1.0]] {
            def h=g[side[0]]
            def f64 k=float(side[1])
            ;; Receiver axes are right, up, forward.
            contacts=contacts.extend(_receiver(h["position"])).extend(_receiver(grasp.turn(h["rotation"],[k*0.082,-0.081,0.067])))
         }
         for side in [["left",-1.0],["right",1.0]] { contacts=contacts.extend(_receiver(grasp.turn(g[side[0]]["rotation"],[float(side[1])*0.038,-0.008,0.052]))) }
         out={"contacts":contacts,"left":g["left"]["joints"],"right":g["right"]["joints"]}
         _magazine(out,data,s,left)
         _=file_write(file,json.json_encode(out))
      }
      tri.destroy(tree)
      geometry.release(s)
   }
   grasp.release(right) grasp.release(left)
   gltf.gltf_free_data(body)
   _=__heap_collect(0)
   out
}

;; Both hands from explicit holds, for tools without a trigger guard (a
;; sword handle). `specs` maps "right" and "left" to
;; [at, edge, fingers, wrap] in tool space (x right, y up, working end -Z):
;; the palm point, the little-to-index line and the open-finger direction.
;; The fingers close on the mesh as for the guns; cached the same way.
fn load_holds(str tool,str rig,dict data,dict specs) dict {
   ;; Keyed by a hash of the specs: their length alone let two specs of the
   ;; same size (a changed angle) read back each other's cached hold.
   def str key="grip-"+path.basename(tool)+"-"+to_str(_size(tool))+"-"+to_str(_size(rig))+"-h"+to_str(EDITION)+"-"+to_str(hashing.fnv1a(json.json_encode(specs)))+".json"
   def known=_recall(key)
   if is_dict(known) { return known }
   _keep(key,_load_holds(key,tool,rig,data,specs))
}

fn _load_holds(str key,str tool,str rig,dict data,dict specs) dict {
   def str file=path.join(path.cache_dir(),key)
   if file_exists(file) {
      match file_read(file) {
         ok(text) -> {
            def saved=json.json_decode(text)
            if is_dict(saved) && saved.contains("contacts") { return saved }
         }
         err(e) -> { _=e }
      }
   }
   def body=gltf.load_gltf_file(rig)
   if !is_dict(body) || !body.contains("gltf") { return {} }
   def nodes=body["gltf"]["nodes"]
   def int a=_wrist(nodes,"Hand.R"),b=_wrist(nodes,"Hand.L")
   def right=a<0 ? {} : grasp.hand(nodes,a),left=b<0 ? {} : grasp.hand(nodes,b)
   mut dict out={}
   if right.len>0 && left.len>0 {
      def s=geometry.soup(data)
      def ptr tree=geometry.collide(s)
      def r=specs["right"],l=specs["left"]
      def one=grasp.hold(right,tree,r[0],r[1],r[2],[],[],float(r[3]))
      def two=grasp.hold(left,tree,l[0],l[1],l[2],one["spheres"],[],float(l[3]))
      def g={"right":one,"left":two}
      if cmn.env_truthy("NY_GRIP_TRACE") { print("[grip]",path.basename(tool),"right clips",grasp.clips(right,tree,one),"left clips",grasp.clips(left,tree,two)) }
      mut list contacts=[]
      for side in [["left",1.0],["right",-1.0]] {
         def h=g[side[0]]
         contacts=contacts.extend(_receiver(h["position"])).extend(_receiver(grasp.turn(h["rotation"],[float(side[1])*0.082,-0.081,0.067])))
      }
      for side in [["left",-1.0],["right",1.0]] { contacts=contacts.extend(_receiver(grasp.turn(g[side[0]]["rotation"],[float(side[1])*0.038,-0.008,0.052]))) }
      out={"contacts":contacts,"left":two["joints"],"right":one["joints"]}
      _=file_write(file,json.json_encode(out))
      tri.destroy(tree)
      geometry.release(s)
   }
   grasp.release(right) grasp.release(left)
   gltf.gltf_free_data(body)
   _=__heap_collect(0)
   out
}

;; Explicit hold specs by model file name, for tools without a trigger
;; guard: [at, edge, fingers, wrap] per hand in tool space.
fn hold_specs(str file) dict {
   if file=="Katana.glb" {
      ;; Two hands on the handle, right behind the guard, left at the pommel.
      ;; The handle runs diagonally across each palm (little finger root to
      ;; index), so the hand's long axis carries on from the forearm, 45
      ;; degrees toward the blade, instead of standing square to the handle.
      def edge=[0.0,0.0,-1.0],fingers=[0.0,-0.7071,-0.7071]
      ;; The pommel hand turns the other way, 45 degrees back toward the
      ;; pommel: at +45 its wrist folded 105 degrees (median) through every
      ;; guard. Pose matrix at -45: katana Hand.L WRIST 141 -> 47 frames,
      ;; katana_down TORSO 73 -> 23. NY_KAT_LEFT_DEG overrides (-60..90).
      def int deg=cmn.env_int_clamped("NY_KAT_LEFT_DEG",-45,-60,90)
      def f64 a=float(deg)*0.017453292519943295
      def left_fingers=[0.0,-cos(a),-sin(a)]
      return {"right":[[0.0,0.0,0.075],edge,fingers,0.0],"left":[[0.0,0.0,0.235],edge,left_fingers,0.0]}
   }
   {}
}

;; Solve both hands on a tool without caching, for previews: returns
;; {"right","left"} grips (position, rotation, joints) plus the hands and
;; the tool soup; free with grasp.release on each hand and
;; geometry.release on the soup.
fn solve(str tool,str rig,dict data) dict {
   def body=gltf.load_gltf_file(rig)
   if !is_dict(body) || !body.contains("gltf") { return {} }
   def nodes=body["gltf"]["nodes"]
   def int a=_wrist(nodes,"Hand.R"),b=_wrist(nodes,"Hand.L")
   if a<0 || b<0 { return {} }
   def right=grasp.hand(nodes,a),left=grasp.hand(nodes,b)
   def s=geometry.soup(data)
   def ptr tree=geometry.collide(s)
   def specs=hold_specs(path.basename(tool))
   mut dict g={}
   if specs.len>0 {
      def r=specs["right"],l=specs["left"]
      def one=grasp.hold(right,tree,r[0],r[1],r[2],[],[],float(r[3]))
      def two=grasp.hold(left,tree,l[0],l[1],l[2],one["spheres"],[],float(l[3]))
      g={"right":one,"left":two}
   } else {
      g=grasp.trigger_hold(right,left,tree,geometry.bounds(s),false)
   }
   tri.destroy(tree)
   {"grip":g,"right":right,"left":left,"soup":s,"body":body}
}

fn _receiver(list a) list { [float(a[0]),float(a[1]),-float(a[2])] }

;; The hold on a spare magazine: its lower half, from the left and behind,
;; index finger along the front. Kept with what the mesh says about the well.
fn _magazine(dict out,dict data,dict s,dict left) {
   def a=service.anatomy(data,s)
   out["box"]=geometry.bounds(s)
   if a.len==0 { return }
   out["anatomy"]=a
   def pick=geometry.part(data,s,a["mag"])
   def ptr ix=pick[0]
   def ptr p=s["points"]
   def alone={"points":p,"index":ix,"faces":int(pick[1]),"count":int(s["count"])}
   def ptr tree=geometry.collide(alone)
   def axis=a["axis"],c=a["centre"]
   ;; A slim box shows only its foot outside the grip.
   def f64 low_end=float(a["half"][1])*(float(a["half"][2])<0.022 ? 0.62 : 0.30)
   def list at=[float(c[0]),float(c[1])-float(axis[1])*low_end,-(float(c[2])-float(axis[2])*low_end)]
   def h=grasp.hold(left,tree,at,[0.0,float(axis[1]),-float(axis[2])],[0.42,0.0,-1.0])
   def where=_receiver(h["position"]),palm=_receiver(grasp.turn(h["rotation"],[0.082,-0.081,0.067])),width=_receiver(grasp.turn(h["rotation"],[-0.038,-0.008,0.052]))
   mut list spare=[]
   for v in [where,palm,width] { for k in range(3) { spare=spare.append(float(v[k])) } }
   out["mag"]=spare
   out["mag_at"]=_receiver(at)
   out["fingers_mag"]=h["joints"]
   tri.destroy(tree)
   free(ix)
}
