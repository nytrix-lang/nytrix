;; Keywords: grip hold hand finger weapon preview contact sheet audit
;; Solved weapon holds on their own: each weapon's mesh with both hands posed
;; by the grasp solver (the same solve the game caches), from five sides.
;; Shows what the hand solver itself does, apart from the arm and wrist IK,
;; with finger-through-mesh clips counted per hand.
module core.os.render.viewer.player.diagnostics.holdsheet(draw,WEAPONS)
use core
use core.math (sqrt)
use core.str as cstr
use core.common as cmn
use core.math.parse.3d.gltf.animation as anim
use core.os.path as path
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i32buf_new,i32buf_load,i32buf_store)
use core.os.render.viewer.diagnostics.sheet as sheet
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.geometry as geometry
use core.math.physics.grasp as grasp
use core.math.physics.bvh as tri
use core.os.render.viewer.engine.world.grips as grips

def WEAPONS=["Mk23","Mk18","FAL","Katana","Ak12"]

;; NY_HOLD_WEAPONS=Mk23,Katana draws only those rows.
fn _weapons() list {
   def str pick=cmn.env_trim("NY_HOLD_WEAPONS")
   if pick.len==0 { return WEAPONS }
   mut list out=[]
   for w in pick.split(",") { if to_str(w).len>0 { out=out.append(to_str(w)) } }
   out
}

fn _model(str stem) str { path.resolve_repo_asset("etc/assets/models/"+stem+".glb") }

;; Hand and finger triangles of the rig, posed by the solved hands. Returns
;; [points ptr, index ptr, faces, paint ptr] (paint 1 left, 2 right).
fn _hands(dict body,dict solved) list {
   def g=solved["grip"]
   mut dict mats={}
   for side in ["right","left"] {
      ;; .get, not [side]: indexing a dict by this loop variable panicked.
      def dict hh=solved.get(side,{})
      def dict gg=g.get(side,{})
      def m=grasp.matrices(hh,gg)
      for k in m.keys() { mats[int(k)]=m[k] }
   }
   def s=geometry.soup(body)
   def ids=geometry.skin_joints(body)
   def nodes=body["gltf"]["nodes"]
   ;; Skin joint index -> 1 left hand, 2 right hand, 0 other.
   mut list side_of=[]
   for i in range(ids.len) {
      def str n=to_str(nodes[int(ids[i])].get("name",""))
      mut int v=0
      ;; By name: hand or finger joints only.
      def bool handish=cstr.startswith(n,"Hand.") || cstr.startswith(n,"Thumb") || cstr.startswith(n,"Index") || cstr.startswith(n,"Middle") || cstr.startswith(n,"Ring") || cstr.startswith(n,"Pinky")
      if handish {
         v=2
         if cstr.endswith(n,".L") { v=1 }
      }
      side_of=side_of.append(v)
   }
   ;; Skin with the hand joints only, weights renormalised over them, so a
   ;; wrist vertex shared with the forearm does not stretch to the origin.
   def rows=anim.gltf_skin_joint_mats(body,int(s["skin"]),mats,0)
   def int n=int(s["count"])
   def ptr src=s["points"]
   def ptr js0=s["joints"]
   def ptr ws0=s["weights"]
   def ptr posed=f64buf_new(n*3+3)
   for i in range(n) {
      def f64 x=f64buf_load(src,i*3),y=f64buf_load(src,i*3+1),z=f64buf_load(src,i*3+2)
      mut f64 a0=0.0,b0=0.0,c0=0.0,tw=0.0
      for k in range(4) {
         def f64 w=f64buf_load(ws0,i*4+k)
         def int j=int(f64buf_load(js0,i*4+k))
         if w<=0.0 || j<0 || j>=side_of.len || int(side_of[j])==0 { continue }
         def m=rows[j]
         a0=a0+w*(float(m[0])*x+float(m[4])*y+float(m[8])*z+float(m[12]))
         b0=b0+w*(float(m[1])*x+float(m[5])*y+float(m[9])*z+float(m[13]))
         c0=c0+w*(float(m[2])*x+float(m[6])*y+float(m[10])*z+float(m[14]))
         tw=tw+w
      }
      if tw>0.0 { a0=a0/tw b0=b0/tw c0=c0/tw }
      f64buf_store(posed,i*3,a0) f64buf_store(posed,i*3+1,b0) f64buf_store(posed,i*3+2,c0)
   }
   def ptr ix=s["index"]
   def ptr js=s["joints"]
   def ptr ws=s["weights"]
   def int faces=int(s["faces"])
   def ptr out=i32buf_new(faces*3+3)
   def ptr paint=i32buf_new(faces+1)
   mut int kept=0
   for f in range(faces) {
      mut int side= -1
      mut bool ok=true
      for c in range(3) {
         def int v=i32buf_load(ix,f*3+c)
         ;; The dominant joint of the vertex decides.
         mut int best=0
         mut f64 bw= -1.0
         for k in range(4) { def f64 w=f64buf_load(ws,v*4+k) if w>bw { bw=w best=int(f64buf_load(js,v*4+k)) } }
         def int sd=best>=0 && best<side_of.len ? int(side_of[best]) : 0
         if sd==0 { ok=false break }
         if side<0 { side=sd }
      }
      if !ok { continue }
      for c in range(3) { i32buf_store(out,kept*3+c,i32buf_load(ix,f*3+c)) }
      i32buf_store(paint,kept,side)
      kept+=1
   }
   geometry.release(s)
   [posed,out,kept,paint]
}

fn draw(str out,int tile=260) bool {
   "One row per weapon: the solved hold from left, right, top, front and three-quarter."
   def str rig=_model("Player")
   def list views=["left","right","top","front","three"]
   def list weapons=_weapons()
   def s=sheet.create(views.len,weapons.len,tile,tile,[0.075,0.08,0.10])
   for row in range(weapons.len) {
      def str stem=to_str(weapons[row])
      def data=gltf.load_gltf_file(_model(stem))
      if !is_dict(data) || !data.contains("gltf") { continue }
      def solved=grips.solve(_model(stem),rig,data)
      if solved.len==0 { continue }
      def g=solved["grip"]
      if !g.contains("right") { continue }
      def ws=solved["soup"]
      def box=geometry.bounds(ws)
      def hands=_hands(solved["body"],solved)
      def ptr tree=geometry.collide(ws)
      def int cr=grasp.clips(solved["right"],tree,g["right"]),cl=grasp.clips(solved["left"],tree,g["left"])
      tri.destroy(tree)
      ;; Frame the hands and the part of the weapon around them.
      def rp=g["right"]["position"],lp=g["left"]["position"]
      def centre=[(float(rp[0])+float(lp[0]))*0.5,(float(rp[1])+float(lp[1]))*0.5,(float(rp[2])+float(lp[2]))*0.5]
      def f64 dz=float(rp[2])-float(lp[2])
      mut f64 reach=0.16+0.5*sqrt(dz*dz)
      if reach>0.40 { reach=0.40 }
      for v in range(views.len) {
         sheet.view(s,row*views.len+v,views[v],centre,reach)
         sheet.mesh(s,ws["points"],ws["index"],int(ws["faces"]),[[0.30,0.33,0.38]])
         sheet.mesh(s,hands[0],hands[1],int(hands[2]),[[0.9,0.9,0.9],[0.45,0.75,1.0],[1.0,0.66,0.32]],hands[3])
         if v==0 {
            sheet.text(s,4,4,stem)
            sheet.text(s,4,14,"clips r"+to_str(cr)+" l"+to_str(cl),cr+cl>0 ? [1.0,0.35,0.3] : [0.5,0.9,0.5])
         } else { sheet.text(s,4,4,to_str(views[v]),[0.5,0.55,0.65]) }
      }
      print("[hold]",stem,"clips right",cr,"left",cl)
      def ptr hp=hands[0]
      def ptr hi=hands[1]
      def ptr pp=hands[3]
      free(hp) free(hi) free(pp)
      grasp.release(solved["right"]) grasp.release(solved["left"])
      geometry.release(ws)
      gltf.gltf_free_data(solved["body"])
      gltf.gltf_free_data(data)
   }
   def bool ok=sheet.save(s,out)
   sheet.destroy(s)
   ok
}
