;; Weapon attachments, after the FPS Engine and NeoFPS designs: each gun has
;; mounts, each mount takes one attachment from its compatible list, and an
;; attachment changes the gun's numbers while it is fitted (damage, recoil,
;; muzzle flash, report, aim speed, hip spread). The utility muzzles turn any
;; gun into the gravity gun, the gate gun or the grapple: while one is
;; fitted the trigger drives that tool instead of firing rounds.
module core.os.render.viewer.engine.world.attachments(MOUNTS,GRAVITY,GATES,GRAPPLE,LAUNCHER,options,fitted,fit,mode,stat,length,model_name,mount_point,describe,mag_shape,price,owned,buy,optic_kind,stock,optic_point,sight_height,optic_file,stock_optic,scope_lift)
use core

;; Tool modes a utility muzzle gives the held gun. Not slot numbers.
def int GRAVITY=10
def int GATES=11
def int GRAPPLE=12

;; Launcher: the trigger fires rockets (training._rockets) instead of rounds.
def int LAUNCHER=13

;; Every mount takes real models or changes numbers only. The code-drawn
;; Grip and Stock add-ons are gone; the utility muzzles (Gravity, Gates,
;; Grapple, Launcher) are the only devices still drawn in code.
fn MOUNTS() list { ["Optic","Muzzle","Rail","Magazine","Stock"] }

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
;; (stock_optic). `dot` is the height of the
;; reflex window above the optic's base; scopes do not fit the pistol.
fn _optic() list {
   [{"name":"Iron sights","file":"","tool":0,"len":0.0,"kind":0,"aim":0.06},
      {"name":"Red dot","price":40,"file":"OpticDot","tool":0,"len":0.0,"kind":1,"dot":0.022,"aim":0.03},
      {"name":"Mini reflex","price":40,"file":"OpticMini","tool":0,"len":0.0,"kind":1,"dot":0.027,"aim":0.04},
      {"name":"Holo","price":50,"file":"OpticBox","tool":0,"len":0.0,"kind":1,"dot":0.040,"aim":0.01,"spread":-0.05},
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
   if slot<0 || slot>3 { return [1.0,1.0] }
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

fn _takes(dict o,int slot) bool {
   if slot==0 && o.get("rifle",false) { return false }
   if !o.contains("guns") { return true }
   for g in o["guns"] { if int(g)==slot { return true } }
   false
}

mut dict _cache={}

fn options(str mount) list {
   "Every attachment a mount takes, in menu order."
   ;; Filled on first use: a module-level list literal can read back empty
   ;; on the AOT route.
   if !_cache.contains(mount) { _cache[mount]=mount=="Muzzle" ? _muzzle() : mount=="Rail" ? _rail() : mount=="Optic" ? _optic() : mount=="Magazine" ? _magazine() : mount=="Stock" ? _stock() : [] }
   _cache[mount]
}

fn fitted(dict d,int slot,str mount) dict {
   "The attachment on one mount of a gun ({} when the slot is not a gun)."
   if slot<0 || slot>3 { return {} }
   def all=d.get("fit",{})
   def mine=all.get(to_str(slot),{})
   def str name=to_str(mine.get(mount,mount=="Optic" ? stock_optic(slot) : mount=="Magazine" ? "Standard" : "None"))
   for o in options(mount) { if o["name"]==name { return o } }
   options(mount)[0]
}

fn fit(dict d,int slot,str mount,str name) bool {
   "Fit `name` on a mount of gun `slot`. False when it does not belong there."
   if slot<0 || slot>3 { return false }
   mut bool known=false
   for o in options(mount) {
      if o["name"]==name && _takes(o,slot) { known=true }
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
   if o.len==0 || slot<0 || slot>3 || !_takes(o,slot) { return "Does not fit this gun" }
   def int cost=price(o,slot)
   mut str said=name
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
;; (Mk23, Mk18, FAL): under the slide or the handguard.
fn mount_point(int slot) list {
   slot==0 ? [0.0,-0.040,0.090] : slot==1 ? [0.0,-0.004,0.270] : [0.0,-0.011,0.360]
}

fn stock_optic(int slot) str {
   "The optic a gun comes with: Relay a holo sight, Ridge the 5x scope."
   slot==1 ? "Holo" : slot==3 ? "5x scope" : "Iron sights"
}

fn optic_kind(dict d,int slot) int {
   "0 iron, 1 reflex, 2 the 2.8x scope, 3 the 5x scope, for the optic on a gun."
   if slot<0 || slot>3 { return 0 }
   int(fitted(d,slot,"Optic").get("kind",0))
}

fn scope_lift(int slot) f64 {
   "How far a scope sits above where it sits on the FAL receiver (0.063)."
   float(optic_point(slot)[1])-0.063
}

;; Top of the slide or the receiver rail, in the receiver frame [right, up,
;; ahead], measured from the meshes (Mk23 slide 0.031, Mk18 rail 0.053,
;; FAL receiver 0.063).
fn optic_point(int slot) list {
   slot==0 ? [0.0,0.031,-0.010] : slot==1 ? [0.0,0.053,0.020] : [0.0,0.063,-0.050]
}

fn sight_height(dict d,int slot) f64 {
   "Height of the aiming axis above the receiver origin, for the first-person ADS."
   def int k=optic_kind(d,slot)
   if k>=2 { return 0.118+scope_lift(slot) }
   if k==1 {
      mut f64 dot=float(fitted(d,slot,"Optic").get("dot",0.0))
      if dot<=0.0 { dot=0.024 }
      return float(optic_point(slot)[1])+dot
   }
   slot==0 ? 0.044 : 0.069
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
