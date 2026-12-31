;; Hand holds for carried tools, solved from the meshes and kept on disk.
;; Drop in another weapon or another humanoid and the hands follow.
module core.os.render.viewer.engine.world.weapons.grips(load,hold_specs,solve,solve_prop,solve_lever)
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
use core.os.render.viewer.engine.world.weapons.service as service
use core.os.render.viewer.play.player.rig.player as player

;; Raise when the solver changes its answers.
def int EDITION=30

;; Callers ask again every few frames: keep sizes and answers in memory.
;; Reading the models whole to size them was 70 MB of garbage in 40 s idle.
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

fn _cached(str file) dict {
   if !file_exists(file) { return {} }
   match file_read(file) {
      ok(text) -> {
         def saved=json.json_decode(text)
         if is_dict(saved) && saved.contains("contacts") { return saved }
      }
      err(e) -> { _=e }
   }
   {}
}

;; Both of the player's hands on `tool`, solved from its spec (`hold_specs`, or read from
;; its silhouette when it has none) and cached on disk by the tool, the
;; rig, EDITION and the spec, so retuning one weapon re-solves only it.
;; `pivot` is the receiver origin in the mesh and `sign` +1 when it faces -Z.
fn load(str tool,dict data,list pivot,f64 sign) dict {
   def spec=hold_specs(path.basename(tool))
   ;; Version built-in geometry independently of external files.
   def str source=["Katana","Mk23","Mk18","FAL","Ak12"].contains(tool) ? "ny2" : to_str(_size(tool))
   def str key="grip-"+path.basename(tool)+"-"+source+"-"+to_str(player.EDITION)+"-"+to_str(EDITION)+"-"+to_str(hashing.fnv1a(json.json_encode([spec,pivot,sign])))+".json"
   def known=_recall(key)
   if is_dict(known) { return known }
   _keep(key,_load(key,tool,data,pivot,sign,spec))
}

fn _spec_or_silhouette(ptr tree,dict s,dict spec) dict { spec.len>0 ? spec : grasp.silhouette_spec(tree,geometry.bounds(s)) }

fn _load(str key,str tool,dict data,list pivot,f64 sign,dict spec) dict {
   def str file=path.join(path.cache_dir(),key)
   ;; Every model is solved on first use and cached; nothing ships prebaked.
   def saved=_cached(file)
   if saved.len>0 { return saved }
   def nodes=player.nodes()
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
      def bool trace=cmn.env_truthy("NY_GRIP_TRACE")
      def spec_in=_spec_or_silhouette(tree,s,spec)
      if spec_in.len>0 {
         def g=grasp.spec_hold(right,left,tree,spec_in,trace)
         if trace {
            print("[grip]",path.basename(tool),"right clips",grasp.clips(right,tree,g["right"]),"left clips",grasp.clips(left,tree,g["left"]))
            for side in ["right","left"] { print("[grip]",side,"at",g[side]["position"],"turn",g[side]["rotation"]) for i in range(g[side]["bends"].len) { print("[grip]",side,"digit",i,"bend",g[side]["bends"][i]) } }
         }
         out=_contacts(g)
         ;; Guns carry a magazine to change: hold its spare too.
         if spec_in.contains("grip") { _magazine(out,data,s,left) }
         _=file_write(file,json.json_encode(out))
      }
      tri.destroy(tree)
      geometry.release(s)
   }
   grasp.release(right) grasp.release(left)
   _=__heap_collect(0)
   out
}

;; The solved hold as the receiver-space contacts the arm IK reads (wrist,
;; palm and knuckle-line points per hand; receiver axes are right, up,
;; forward) plus each hand's finger joints.
fn _contacts(dict g) dict {
   mut list contacts=[]
   for side in [["left",1.0],["right",-1.0]] {
      def h=g[side[0]]
      contacts=contacts.extend(_receiver(h["position"])).extend(_receiver(grasp.turn(h["rotation"],[float(side[1])*0.082,-0.081,0.067])))
   }
   for side in [["left",-1.0],["right",1.0]] { contacts=contacts.extend(_receiver(grasp.turn(g[side[0]]["rotation"],[float(side[1])*0.038,-0.008,0.052]))) }
   {"contacts":contacts,"left":g["left"]["joints"],"right":g["right"]["joints"],
      "trigger":g["right"].get("trigger",[])}
}

;; One hold spec per weapon and tool, by model file name, in the format
;; grasp `spec_hold` documents. Gun trigger points and handle slants were
;; measured from each mesh's silhouette (grasp `anchors`) and are kept here
;; so each weapon is tuned on its own. A model missing here is read from
;; its silhouette.
fn hold_specs(str file) dict {
   def specs=_specs()
   specs.get(file,specs.get(file+".glb",{}))
}

fn _specs() dict {
   ;; Whole-hand poses. Thumbs lie along the left side of every gun: over the
   ;; grip for the firing hand, along the handguard for the support hand. On
   ;; the pistol both wrists sit low behind the backstrap and slant up into
   ;; the grip, the support fingers layered over the firing ones. Solved one
   ;; hand at a time, every thumb had ended bent back at its limit.
   def pistol_right={"at":[0.0031,-0.0862,0.1387],"turn":[0.3825,0.6937,0.6098,-0.0230],
      "bends":[[5.5,0.3,17.3],[-13.5,12.6,7.7],[27.2,40.3,9.6],[18.6,39.1,-1.7],[17.0,26.9,-9.3]]}
   def pistol_left={"at":[-0.0230,-0.1008,0.1300],"turn":[0.7028,-0.5777,-0.3991,0.1146],
      "bends":[[-6.7,0.4,0.4],[25.3,12.5,-12.7],[30.9,10.7,-8.2],[28.6,5.0,-1.8],[29.1,1.5,7.4]]}
   def ak_right={"at":[0.0167,-0.1031,0.1366],"turn":[0.4778,0.6918,0.5401,-0.0382],
      "bends":[[14.8,1.2,16.8],[-14.9,-0.1,-2.2],[25.2,46.6,2.2],[22.0,36.8,-5.5],[20.4,24.1,-4.8]]}
   def ak_left={"at":[-0.0451,-0.0185,-0.1834],"turn":[0.7836,-0.5564,-0.2272,0.1577],
      "bends":[[11.7,0.5,9.0],[-3.5,18.0,-14.1],[23.4,14.4,-3.4],[35.6,2.2,3.4],[53.1,40.1,-4.3]]}
   def relay_right={"at":[0.0169,-0.0919,0.1497],"turn":[0.4932,0.7082,0.5051,-0.0078],
      "bends":[[10.6,2.8,11.4],[-14.8,2.2,-5.9],[31.9,37.4,2.9],[28.8,32.7,-0.3],[34.2,15.6,-12.1]]}
   def relay_left={"at":[-0.0525,-0.0029,-0.1082],"turn":[0.7698,-0.5808,-0.2506,0.0860],
      "bends":[[-5.5,5.0,-13.1],[-14.8,18.3,-16.2],[17.4,10.6,-2.0],[29.1,5.6,4.8],[46.0,1.6,15.9]]}
   def fal_right={"at":[0.0230,-0.0869,0.1038],"turn":[0.4909,0.7395,0.4606,0.0016],
      "bends":[[20.4,0.0,12.4],[-15.0,19.5,-6.4],[32.9,35.9,5.4],[28.6,30.6,-3.0],[39.1,6.2,-3.6]]}
   def fal_left={"at":[-0.0547,-0.0147,-0.2047],"turn":[0.8011,-0.5566,-0.2024,0.0860],
      "bends":[[1.7,0.0,-0.8],[-14.8,4.1,-12.6],[11.9,10.6,-0.7],[24.5,4.6,3.2],[42.5,42.7,7.6]]}
   def blade_right={"at":[0.0260,0.0556,0.1035],"turn":[0.5197,0.7993,-0.0144,0.3014],
      "bends":[[7.3,5.6,-1.7],[18.0,53.0,0.0],[47.0,47.0,0.0],[44.0,35.0,0.0],[28.0,41.0,0.0]]}
   def blade_left={"at":[-0.0324,0.0547,0.2182],"turn":[-0.5184,0.8002,-0.0502,-0.2975],
      "bends":[[4.0,3.4,6.4],[31.0,53.0,0.0],[45.0,47.0,0.0],[44.0,35.0,0.0],[25.0,41.0,0.0]]}
   ;; The blade's guard is at z=0 and its pommel at 0.26 m; 119 mm between
   ;; the hands lets both wrists follow a full turn of the blade.
   {"Mk23.glb":{"grip":{"trigger":[0.0,-0.02949,0.01748],"slant":-0.371},"right":{"key":"trigger","pose":pistol_right},"left":{"key":"cup","pose":pistol_left}},
      "Ak12.glb":{"grip":{"trigger":[0.0,-0.045,0.005],"slant":-0.31},"right":{"key":"trigger","pose":ak_right},"left":{"key":"guard","pose":ak_left}},
      "Mk18.glb":{"grip":{"trigger":[0.0,-0.04234,0.01530],"slant":-0.6625},"right":{"key":"trigger","pose":relay_right},"left":{"key":"guard","pose":relay_left}},
      "FAL.glb":{"grip":{"trigger":[0.0,-0.05268,-0.02098],"slant":-0.4004},"right":{"key":"trigger","pose":fal_right},"left":{"key":"guard","pose":fal_left}},
      "Katana":{"right":{"key":"palm","pose":blade_right},"left":{"key":"palm","pose":blade_left}}}
}

;; Solve both hands on a tool without caching, for previews: returns
;; {"right","left"} grips (position, rotation, joints) plus the hands and
;; the tool soup; free with grasp.release on each hand and
;; geometry.release on the soup.
fn solve(str tool,dict data) dict {
   def body=player.load()
   if !is_dict(body) || !body.contains("gltf") { return {} }
   def nodes=body["gltf"]["nodes"]
   def int a=_wrist(nodes,"Hand.R"),b=_wrist(nodes,"Hand.L")
   if a<0 || b<0 { return {} }
   def right=grasp.hand(nodes,a),left=grasp.hand(nodes,b)
   def s=geometry.soup(data)
   def ptr tree=geometry.collide(s)
   def spec_in=_spec_or_silhouette(tree,s,hold_specs(path.basename(tool)))
   def g=spec_in.len>0 ? grasp.spec_hold(right,left,tree,spec_in,cmn.env_truthy("NY_GRIP_TRACE")) : {}
   tri.destroy(tree)
   {"grip":g,"right":right,"left":left,"soup":s,"body":body}
}

;; Solve arbitrary props and lever handles without an authored hold spec.
;; Returns the same raw shape as `solve` so previews and runtime callers can
;; share the wrist, finger and contact conversion.
fn solve_prop(str tool,dict data) dict {
   def body=player.load()
   if !is_dict(body) || !body.contains("gltf") { return {} }
   def nodes=body["gltf"]["nodes"]
   def int a=_wrist(nodes,"Hand.R"),b=_wrist(nodes,"Hand.L")
   if a<0 || b<0 { return {} }
   def right=grasp.hand(nodes,a),left=grasp.hand(nodes,b)
   def s=geometry.soup(data)
   def ptr tree=geometry.collide(s)
   def box=geometry.bounds(s)
   def g={"right":grasp.prop_hold(right,tree,box),"left":grasp.prop_hold(left,tree,box, {"side":-1.0})}
   tri.destroy(tree)
   {"grip":g,"right":right,"left":left,"soup":s,"body":body}
}

fn solve_lever(str tool,dict data,list pivot,list axis,list arm,f64 angle) dict {
   def body=player.load()
   if !is_dict(body) || !body.contains("gltf") { return {} }
   def nodes=body["gltf"]["nodes"]
   def int a=_wrist(nodes,"Hand.R"),b=_wrist(nodes,"Hand.L")
   if a<0 || b<0 { return {} }
   def right=grasp.hand(nodes,a),left=grasp.hand(nodes,b)
   def s=geometry.soup(data)
   def ptr tree=geometry.collide(s)
   def g={"right":grasp.lever_hold(right,tree,pivot,axis,arm,angle),"left":grasp.lever_hold(left,tree,pivot,axis,arm,angle,{"side":-1.0})}
   tri.destroy(tree)
   {"grip":g,"right":right,"left":left,"soup":s,"body":body,"point":grasp.lever_point(pivot,axis,arm,angle)}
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
