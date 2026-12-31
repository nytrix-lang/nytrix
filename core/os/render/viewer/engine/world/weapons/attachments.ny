;; Weapon attachments, after the FPS Engine and NeoFPS designs: each gun has
;; mounts, each mount takes one attachment from its compatible list, and an
;; attachment changes the gun's numbers while it is fitted (damage, recoil,
;; muzzle flash, report, aim speed, hip spread). The utility muzzles turn any
;; gun into the gravity gun, the gate gun or the grapple: while one is
;; fitted the trigger drives that tool instead of firing rounds.
module core.os.render.viewer.engine.world.weapons.attachments(SMG,is_gun,can_inspect,takes,MOUNTS,GRAVITY,GATES,GRAPPLE,LAUNCHER,options,fitted,fit,mode,stat,length,model_name,mount_point,describe,mag_shape,price,owned,buy,optic_kind,stock,optic_point,sight_height,optic_file,stock_optic,scope_lift,scope_ahead,optic_side,cheek,bore_side,SCOPE_AXIS,OBJECTIVE_AHEAD,OCULAR_AHEAD,EYE_RELIEF)
use core

;; Slot four remains the katana, including in old saves.
def int SMG=5

fn is_gun(int slot) bool { (slot>=0 && slot<=3) || slot==SMG }

fn can_inspect(dict drill) bool {
   "Only a firearm in the hand has a fitting screen. A pending pickup is still on the ground."
   !drill.contains("pickup_pending") && is_gun(int(drill.get("held",-1)))
}

;; Tool modes a utility muzzle gives the held gun. Not slot numbers.
def int GRAVITY=10
def int GATES=11
def int GRAPPLE=12

;; Launcher: the trigger fires rockets (training._rockets) instead of rounds.
def int LAUNCHER=13

;; Every mount takes real models or changes numbers only. The code-drawn
;; Grip and Stock add-ons are gone; the utility muzzles (Gravity, Gates,
;; Grapple, Launcher) are the only devices still drawn in code.
fn MOUNTS() list { ["Optic","Muzzle","Rail","Magazine","Stock","Finish"] }

;; name, model file stem ("" when drawn), tool mode (0 none), length along
;; the bore in metres, then the stat deltas as fractions.
fn _muzzle() list {
   [{"name":"None","file":"","tool":0,"len":0.0},
      {"name":"Suppressor","price":80,"file":"Suppressor","tool":0,"len":0.170,"damage":-0.08,"recoil":-0.15,"flash":-0.90,"noise":-0.70,"aim":-0.06},
      {"name":"Short suppressor","price":60,"file":"SuppressorShort","tool":0,"len":0.130,"damage":-0.04,"recoil":-0.08,"flash":-0.75,"noise":-0.50,"aim":-0.03},
      {"name":"Muzzle brake","price":50,"file":"Brake","tool":0,"len":0.058,"recoil":-0.30,"flash":0.15,"noise":0.10},
      {"name":"Flash hider","price":30,"file":"FlashHider","tool":0,"len":0.060,"recoil":-0.05,"flash":-0.60},
      {"name":"Gravity","file":"","tool":GRAVITY,"len":0.086,"aim":-0.04},
      {"name":"Gates","file":"","tool":GATES,"len":0.094,"aim":-0.04},
      {"name":"Grapple","file":"","tool":GRAPPLE,"len":0.110,"aim":-0.04},
      {"name":"Launcher","file":"","tool":LAUNCHER,"len":0.160,"aim":-0.10}]
}

;; Optic kinds: 0 iron sights, 1 reflex (no zoom), 2 the 2.8x tube, 3 the
;; 5x scope, both drawn with the Scope model. Each gun starts with its own
;; (stock_optic). `dot` is the height of the centre of the reflex window
;; above the optic's base and `x` moves the optic sideways so that window
;; sits over the bore (both measured from the meshes: the Holo's lens is
;; 1.7 mm right of its body); scopes do not fit the pistol.
fn _optic() list {
   [{"name":"Iron sights","file":"","tool":0,"len":0.0,"kind":0,"aim":0.06},
      {"name":"Red dot","price":40,"file":"OpticDot","tool":0,"len":0.0,"kind":1,"dot":0.022,"aim":0.03},
      {"name":"Mini reflex","price":40,"file":"OpticMini","tool":0,"len":0.0,"kind":1,"dot":0.031,"aim":0.04},
      {"name":"Holo","price":50,"file":"OpticBox","tool":0,"len":0.0,"kind":1,"dot":0.037,"x":-0.0017,"aim":0.01,"spread":-0.05},
      {"name":"2.8x scope","price":90,"file":"","tool":0,"len":0.0,"kind":2,"aim":-0.08,"rifle":true},
      {"name":"5x scope","price":140,"file":"","tool":0,"len":0.0,"kind":3,"aim":-0.16,"rifle":true}]
}

fn _rail() list {
   [{"name":"None","file":"","tool":0,"len":0.0},
      {"name":"Laser","price":60,"file":"Laser","tool":0,"len":0.0,"spread":-0.35,"aim":0.05},
      {"name":"Light","price":30,"file":"Light","tool":0,"len":0.0,"aim":-0.02}]
}

;; A magazine scales the gun's capacity by 1 + capacity (fit() rescales the
;; tool), and the heavier ones cost aim speed.
fn _magazine() list {
   [{"name":"Standard","file":"","tool":0,"len":0.0},
      {"name":"Extended","price":70,"file":"","tool":0,"len":0.0,"capacity":0.5,"aim":-0.04},
      {"name":"Drum","price":120,"file":"","tool":0,"len":0.0,"capacity":1.0,"aim":-0.10,"spread":0.05}]
}

fn mag_shape(dict d,int slot) list {
   "How the fitted magazine is drawn: [along its long axis, across it]. Extended is longer, the Drum fat."
   if !is_gun(slot) { return [1.0,1.0] }
   def str n=to_str(fitted(d,slot,"Magazine").get("name","Standard"))
   n=="Extended" ? [1.45,1.0] : (n=="Drum" ? [1.05,1.85] : [1.0,1.0])
}

;; The rifles' own stocks, cut out of the gun meshes behind the grip
;; (rangeview._stock): the Mk18's slides up its buffer tube, the FAL's
;; Para stock folds along the receiver, and either comes off. A shorter
;; stock raises faster and kicks harder. `guns` limits an option to those
;; slots; the pistol has no stock to change.
fn _stock() list {
   [{"name":"Fixed","file":"","tool":0,"len":0.0},
      {"name":"Collapsed","price":30,"file":"","tool":0,"len":0.0,"aim":0.06,"recoil":0.12,"guns":[1]},
      {"name":"Folded","price":30,"file":"","tool":0,"len":0.0,"aim":0.10,"recoil":0.25,"spread":0.05,"guns":[2,3]},
      {"name":"Stockless","price":20,"file":"","tool":0,"len":0.0,"aim":0.14,"recoil":0.35,"spread":0.10,"guns":[1,2,3]}]
}

;; Receiver and handguard paint. Linear RGB, applied only to the
;; designated material slots, so sights, rounds and moving steel stay legible.
fn _finishes() list {
   [{"name":"Factory"},
      {"name":"Lagoon","price":65,"paint":[0.031,0.235,0.252,1.0]},
      {"name":"Ochre","price":75,"paint":[0.62,0.227,0.045,1.0]},
      {"name":"Frost","price":90,"paint":[0.57,0.66,0.73,1.0]}]
}

fn takes(dict o,int slot) bool {
   if !is_gun(slot) { return false }
   ;; The AK-12's rail starts just ahead of its rear sight: a scope there
   ;; seats the eye so close to the grip that the shoulder fills the lens.
   if (slot==0 || slot==SMG) && o.get("rifle",false) { return false }
   if !o.contains("guns") { return true }
   for g in o["guns"] { if int(g)==slot { return true } }
   false
}

mut dict _cache={}

fn options(str mount) list {
   "Every attachment a mount takes, in menu order."
   ;; Filled on first use: a module-level list literal can read back empty
   ;; on the AOT route.
   if !_cache.contains(mount) { _cache[mount]=mount=="Muzzle" ? _muzzle() : mount=="Rail" ? _rail() : mount=="Optic" ? _optic() : mount=="Magazine" ? _magazine() : mount=="Stock" ? _stock() : mount=="Finish" ? _finishes() : [] }
   _cache[mount]
}

fn fitted(dict d,int slot,str mount) dict {
   "The attachment on one mount of a gun ({} when the slot is not a gun)."
   if !is_gun(slot) { return {} }
   def all=d.get("fit",{})
   def mine=all.get(to_str(slot),{})
   def str name=to_str(mine.get(mount,mount=="Optic" ? stock_optic(slot) : mount=="Magazine" ? "Standard" : "None"))
   def list choices=options(mount)
   for o in choices { if o["name"]==name { return o } }
   choices.len>0 ? choices[0] : {}
}

fn fit(dict d,int slot,str mount,str name) bool {
   "Fit `name` on a mount of gun `slot`. False when it does not belong there."
   if !is_gun(slot) { return false }
   mut bool known=false
   for o in options(mount) {
      if o["name"]==name && takes(o,slot) { known=true }
   }
   if !known { return false }
   if !d.contains("fit") { d["fit"]={} }
   def str key=to_str(slot)
   if !d["fit"].contains(key) { d["fit"][key]={} }
   d["fit"][key][mount]=name
   if mount=="Magazine" && d.contains("tools") && slot<d["tools"].len {
      ;; Rescale the tool: rounds above the new size are dropped.
      def tool=d["tools"][slot]
      if !tool.contains("base_capacity") { tool["base_capacity"]=int(tool["capacity"]) }
      def int size=int(float(tool["base_capacity"])*stat(d,slot,"capacity")+0.5)
      tool["capacity"]=size
      if int(tool["rounds"])>size { tool["rounds"]=size }
   }
   true
}

fn stock(dict d,int slot) str {
   "The stock on a gun: Fixed, Collapsed (Mk18), Folded (FAL) or Stockless."
   to_str(fitted(d,slot,"Stock").get("name","Fixed"))
}

fn price(dict o,int slot) int {
   "Credits to unlock an attachment: 0 for a gun's own parts (the bare mounts, its stock optic) and the utility muzzles."
   if int(o.get("tool",0))>0 { return 0 }
   def str n=to_str(o["name"])
   if n==stock_optic(slot) { return 0 }
   int(o.get("price",0))
}

fn owned(dict d,str name) bool {
   "True once an attachment is unlocked (bought, found fitted in a save)."
   d.get("owned_parts",{}).contains(name)
}

fn buy(dict d,int slot,str mount,str name) str {
   "Fit `name` on gun `slot`, unlocking it first for its price in credits. Returns the notice to show."
   mut dict o={}
   for c in options(mount) { if to_str(c["name"])==name { o=c } }
   if o.len==0 || !is_gun(slot) || !takes(o,slot) { return "Does not fit this gun" }
   def int cost=price(o,slot)
   mut str said=name=="None" ? mount+" removed" : name
   if cost>0 && !owned(d,name) {
      def int have=int(d.get("credits",0))
      if have<cost { return name+" needs "+to_str(cost)+" credits, you have "+to_str(have) }
      d["credits"]=have-cost
      if !d.contains("owned_parts") { d["owned_parts"]={} }
      d["owned_parts"][name]=1
      said="Unlocked "+name+", -"+to_str(cost)+" credits"
   }
   if !fit(d,slot,mount,name) { return "Does not fit this gun" }
   said
}

fn mode(dict d) int {
   "What the trigger drives: a tool mode from a utility muzzle, else the held slot."
   def int held=int(d.get("held",-1))
   def int tool=int(fitted(d,held,"Muzzle").get("tool",0))
   tool>0 ? tool : held
}

fn stat(dict d,int slot,str key) f64 {
   "Multiplier for one stat of a gun: 1 plus the fitted deltas."
   mut f64 k=1.0
   for m in MOUNTS() { k+=float(fitted(d,slot,m).get(key,0.0)) }
   k<0.0 ? 0.0 : k
}

fn length(dict d,int slot) f64 {
   "How far the fitted muzzle device moves the crown forward."
   float(fitted(d,slot,"Muzzle").get("len",0.0))
}

fn model_name(dict d,int slot,str mount) str { to_str(fitted(d,slot,mount).get("file","")) }

;; Rail mount in the receiver frame [right, up, ahead] of each gun model
;; (Mk23, Mk18, FAL): flush under the dust cover or the handguard, measured
;; from the meshes (Mk23 frame rail -0.0026 just ahead of the trigger
;; guard, Mk18 handguard -0.0012, FAL handguard -0.0084).
fn mount_point(int slot) list {
   slot==SMG ? [0.0,-0.018,0.255] : slot==0 ? [0.0,-0.0026,0.062] : slot==1 ? [0.0,-0.0012,0.270] : [0.0,-0.0084,0.360]
}

fn stock_optic(int slot) str {
   "The optic a gun comes with: Relay a holo sight, Ridge the 5x scope."
   slot==SMG ? "Mini reflex" : slot==1 ? "Holo" : slot==3 ? "5x scope" : "Iron sights"
}

fn optic_kind(dict d,int slot) int {
   "0 iron, 1 reflex, 2 the 2.8x scope, 3 the 5x scope, for the optic on a gun."
   if !is_gun(slot) { return 0 }
   int(fitted(d,slot,"Optic").get("kind",0))
}

;; The variable scope: underside of the ring clamps and the tube axis, in its frame.
def f64 SCOPE_BASE=0.0381984
def f64 SCOPE_AXIS=0.078
def f64 OBJECTIVE_AHEAD=0.115717
def f64 OCULAR_AHEAD= -0.074329
def f64 EYE_RELIEF=0.092

fn scope_ahead(int slot) f64 {
   ;; The scope's clamp feet span 2.02 to 66.46 mm ahead of its origin.
   ;; Centre that footprint on the receiver's actual optic mount.
   float(optic_point(slot)[2])-0.03424
}

fn scope_lift(int slot) f64 {
   "How far the Scope model is raised so its ring clamps (0.0382 in the model) sit on the gun's rail."
   float(optic_point(slot)[1])-SCOPE_BASE
}

;; Top of the slide or the receiver rail, in the receiver frame [right, up,
;; ahead], measured from the meshes (Mk23 slide 0.031, Mk18 rail 0.053,
;; AK-12 dust-cover rail 0.0485, ahead of its rear sight).
;; The FAL has no rail: rangeview draws a short one on its dust cover
;; (0.041) whenever an optic is fitted, top at 0.049, in front of the
;; rear sight.
;; The Mk18 crown spans -13.285 to +9.296 mm across the receiver.
fn bore_side(int slot) f64 { slot==1 ? -0.002 : 0.0 }

fn optic_point(int slot) list {
   slot==SMG ? [0.0,0.0485,0.065] : slot==0 ? [0.0,0.031,-0.010] : slot==1 ? [bore_side(slot),0.053,0.020] : [0.0,0.049,0.050]
}

fn cheek(int slot) f64 {
   "How far behind the receiver origin the eye sits in a cheek weld (rifles behind irons or a reflex sight)."
   ;; The butts end 0.301 (Mk18) and 0.342 (FAL) behind the origin; the
   ;; eye rests over the stock 6 to 8 cm ahead of the butt, so the stock
   ;; stays under the view instead of filling it.
   slot==SMG ? 0.21 : slot==1 ? 0.235 : 0.27
}

fn optic_side(dict d,int slot) f64 {
   "Sideways offset of the fitted reflex optic that centres its window on the bore."
   float(fitted(d,slot,"Optic").get("x",0.0))
}

fn sight_height(dict d,int slot) f64 {
   "Height of the aiming axis above the receiver origin, for the first-person ADS."
   def int k=optic_kind(d,slot)
   if k>=2 { return SCOPE_AXIS+scope_lift(slot) }
   if k==1 {
      mut f64 dot=float(fitted(d,slot,"Optic").get("dot",0.0))
      if dot<=0.0 { dot=0.024 }
      return float(optic_point(slot)[1])+dot
   }
   slot==0 ? 0.044 : slot==SMG ? 0.0605 : 0.069
}

fn optic_file(dict d,int slot) str {
   "Model stem of a fitted reflex sight, empty when there is none."
   optic_kind(d,slot)==1 ? to_str(fitted(d,slot,"Optic").get("file","")) : ""
}

fn describe(dict o) list {
   "Stat changes of an attachment as [label, delta] pairs, largest first."
   mut list out=[]
   for key in ["damage","recoil","spread","flash","noise","aim","capacity"] {
      if o.contains(key) { out=out.append([key,float(o[key])]) }
   }
   out
}
