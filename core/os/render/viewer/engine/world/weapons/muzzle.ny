;; Where things are on a gun: muzzle, ejection port, scope and lens, in the
;; axes the gun is held in.
module core.os.render.viewer.engine.world.weapons.muzzle(model_index, model_mesh, along, KATANA_SLOT, nose, place, muzzle, port, scope_origin, objective)
use core
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.os.render.viewer.graphics.geometry.vector as vec

;; Separate inventory identity from the imported receiver and its reload rig.
fn model_index(int slot) int { slot==attach.SMG ? 1 : slot<0 || slot>4 ? -1 : slot==KATANA_SLOT ? 1 : slot==3 ? 2 : slot }

;; The range's model for a slot (rangeview `_models`). The katana holds
;; like a rifle (model_index 1) but draws its own mesh.
fn model_mesh(int slot) int { slot==attach.SMG ? 20 : slot==KATANA_SLOT ? 18 : model_index(slot) }

fn along(list p,list axis,f64 length) list { vec.vadd(p,vec.vscale(axis,length)) }

;; The katana (guard at the origin, blade toward -Z) is held in
;; both hands through the gun grip IK: the swing moves the blade frame
;; through key poses and the wrists follow the handle. A press cuts,
;; alternating a diagonal and a flat cut; a wound-up press is an overhead
;; cut with a lunge. The edge leads each cut.
def int KATANA_SLOT=4

fn nose(int i,bool imported) f64 {
   i==attach.SMG ? 0.559 : i>=4 ? 0.200 : i==0 ? 0.145 : imported ? (i==1 ? 0.402 : 0.603) : (i==1 ? 0.245 : 0.19)
}

;; Centre of the bore at the crown, as right, up and ahead of the receiver
;; frame. Measured from the front ring of each mesh.
fn _bore(int i,bool imported) list {
   if i==attach.SMG { return [0.0,0.00607,nose(i,imported)] }
   if i>=4 { return [0.0,0.018,nose(i,imported)] }
   if !imported { return [0.0,0.0,nose(i,false)] }
   [[0.0,0.0206,0.145],[attach.bore_side(1),0.0271,0.402],[0.0,0.0103,0.603]][model_index(i)]
}

fn place(list axes,list at) list {
   along(along(along(axes[0],axes[1],float(at[0])),axes[2],float(at[1])),axes[3],float(at[2]))
}

;; World position of the muzzle and of the ejection port for a weapon frame.
fn muzzle(list axes,int i,bool imported) list { place(axes,_bore(i,imported)) }

fn port(list axes,int i) list { place(axes,i==attach.SMG ? [-0.018,0.018,0.095] : ([[0.014,0.024,-0.012],[0.024,0.030,0.010],[0.024,0.018,0.030]][model_index(i)])) }

;; The mesh, PIP and target query share the final post-IK receiver frame.
fn scope_origin(list axes,int slot) list {
   place(axes,[attach.bore_side(slot),attach.scope_lift(slot),attach.scope_ahead(slot)])
}

fn objective(list axes,int slot) list {
   along(along(scope_origin(axes,slot),axes[2],attach.SCOPE_AXIS),axes[3],attach.OBJECTIVE_AHEAD+0.004)
}
