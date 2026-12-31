;; Rebindable play keys for the practice game. Every action keeps its
;; default key as its name inside the game code (the walker reads
;; KEY_SPACE for jump whatever is bound), and this table only changes which
;; physical key stands for it. Binding a key that already belongs to
;; another action swaps the two, so the table stays a permutation and no
;; key ever does two things. The runtime applies it only during play:
;; `event` turns a pressed key into the action's key, `keys` turns the
;; window's key states into the action view, `physical` serves polls.
;; Stored in the pause menu's options file as `bind=<default>:<key>` lines.
;; The pad's play buttons (A B X Y LB RB L3 R3) swap the same way, stored as
;; `padbind=<button>:<button>`; world/pad applies them during play only.
module core.os.render.viewer.engine.ui.bindings(ACTIONS,action_count,PAD_ACTIONS,pad_count,pad_label,pad_button,pad_physical,pad_assign,pad_layout,pad_remappable,pad_option_line,play_hint,action_label,physical,from_key,key_view,assign,reset_all,is_bound,key_label,option_lines,option_line)
use core
use core.str as str
use core.os.render.window.consts as key

;; [label, default key]
mut list ACTIONS=[]
mut dict _map={}
mut dict _inverse={}

fn _actions() list {
   if ACTIONS.len==0 {
      ACTIONS=[["Forward",key.KEY_W],["Back",key.KEY_S],["Left",key.KEY_A],["Right",key.KEY_D],
         ["Jump",key.KEY_SPACE],["Sprint",key.KEY_LEFT_SHIFT],["Crouch / slide",key.KEY_LEFT_CONTROL],
         ["Prone",key.KEY_C],["Roll",key.KEY_Z],["Reload",key.KEY_R],["Use / pick up",key.KEY_F],
         ["Quick melee",key.KEY_X],["Frag grenade",key.KEY_V],["Stun grenade",key.KEY_Y],["Smoke grenade",key.KEY_L],
         ["Lean left",key.KEY_Q],["Lean right",key.KEY_E],["Drop",key.KEY_G],["Weapon wheel",key.KEY_TAB]]
   }
   ACTIONS
}

;; [label, pad button] in the standard mapping (A 0, B 1, X 2, Y 3, LB 4,
;; RB 5, L3 9, R3 10).
def list PAD_ACTIONS=[["Pad: Jump",0],["Pad: Crouch / slide",1],["Pad: Use / throw",2],["Pad: Reload",3],
   ["Pad: Hands / wheel",4],["Pad: Frag / shift up",5],["Pad: Sprint / dash",9],["Pad: Roll / melee",10]]
mut dict _pad={}

fn pad_count() int { 8 }

fn pad_button(int i) int { int(PAD_ACTIONS[i][1]) }

fn pad_remappable(int b) bool { b==0 || b==1 || b==2 || b==3 || b==4 || b==5 || b==9 || b==10 }

fn pad_physical(int b) int { int(_pad.get(b,b)) }

fn pad_label(int b,bool sony=false) str {
   "Physical button name, including the text fallback when icons are unavailable."
   if sony { return ["Cross","Circle","Square","Triangle","L1","R1","Create","Options","PS","L3","R3","Up","Right","Down","Left"].get(b,"?") }
   ["A","B","X","Y","LB","RB","Back","Start","Guide","L3","R3","Up","Right","Down","Left"].get(b,"?")
}

fn play_hint(int key_code,int pad_code,bool controller) str {
   "The actual keyboard or remapped play-pad button shown on a HUD hint."
   if controller { return pad_label(pad_physical(pad_code)) }
   key_label(physical(key_code))
}

fn _pad_owner(int p) int {
   for k in _pad.keys() { if int(_pad[k])==p { return int(k) } }
   p
}

fn pad_assign(int i,int p) bool {
   "Put pad action i on physical button p, swapping with the action that had it."
   if i<0 || i>=pad_count() || !pad_remappable(p) { return false }
   def int own=pad_button(i)
   def int old=pad_physical(own)
   if old==p { return true }
   def int other=_pad_owner(p)
   _pad[own]=p
   _pad[other]=old
   mut dict m={}
   for k in _pad.keys() { if int(_pad[k])!=int(k) { m[int(k)]=int(_pad[k]) } }
   _pad=m
   true
}

fn pad_layout() list {
   "The 15-button remap for world/pad, or [] when nothing is moved."
   if _pad.len==0 { return [] }
   mut list out=[]
   mut dict seen={}
   for b in range(15) {
      def int p=pad_physical(b)
      ;; A hand-edited file that is not a permutation is dropped whole.
      if seen.get(p,false) { _pad={} return [] }
      seen[p]=true
      out=out.append(p)
   }
   out
}

fn action_count() int { _actions().len }

fn action_label(int i) str { to_str(_actions()[i][0]) }

fn _default(int i) int { int(_actions()[i][1]) }

fn is_bound() bool { _map.len>0 }

fn physical(int k) int {
   "The physical key that stands for action key k."
   if _map.len==0 { return k }
   int(_map.get(k,k))
}

fn from_key(int k) int {
   "The action key a pressed physical key k stands for."
   if _inverse.len==0 { return k }
   int(_inverse.get(k,k))
}

fn key_view(any raw) any {
   "Key states seen through the bindings: action key -> its physical key's state."
   if _map.len==0 || !is_dict(raw) { return raw }
   def dict src=raw
   mut dict out=dict(64)
   for k in src.keys() { out[k]=src[k] }
   for k in _map.keys() { out[k]=src.get(int(_map[k]),false) }
   out
}

fn _rebuild() {
   mut dict m={}
   mut dict inv={}
   for k in _map.keys() {
      def int p=int(_map[k])
      if p!=int(k) { m[int(k)]=p inv[p]=int(k) }
   }
   _map=m _inverse=inv
}

fn assign(int i,int k) bool {
   "Bind action i to physical key k, swapping with the action that had k."
   if i<0 || i>=action_count() || k<=0 || k==key.KEY_ESCAPE { return false }
   def int own=_default(i)
   def int old=physical(own)
   if old==k { return true }
   ;; Whoever stands on k now gives it up for our old key.
   def int other=from_key(k)
   _map[own]=k
   _map[other]=old
   _rebuild()
   true
}

fn reset_all() { _map={} _inverse={} _pad={} }

fn key_label(int k) str {
   "A short label for a key code."
   if k==key.KEY_SPACE { return "Space" }
   if k==key.KEY_TAB { return "Tab" }
   if k==key.KEY_LEFT_SHIFT { return "L Shift" }
   if k==key.KEY_RIGHT_SHIFT { return "R Shift" }
   if k==key.KEY_LEFT_CONTROL { return "L Ctrl" }
   if k==key.KEY_RIGHT_CONTROL { return "R Ctrl" }
   if k==key.KEY_LEFT_ALT { return "L Alt" }
   if k==key.KEY_RIGHT_ALT { return "R Alt" }
   if k==key.KEY_ENTER { return "Enter" }
   if k==key.KEY_BACKSPACE { return "Backspace" }
   if k==key.KEY_UP { return "Up" }
   if k==key.KEY_DOWN { return "Down" }
   if k==key.KEY_LEFT { return "Left" }
   if k==key.KEY_RIGHT { return "Right" }
   if k>=key.KEY_KP_0 && k<=key.KEY_KP_9 { return "Num "+to_str(k-key.KEY_KP_0) }
   if k>=key.KEY_F1 && k<=key.KEY_F12 { return "F"+to_str(k-key.KEY_F1+1) }
   if k>32 && k<127 { return chr(k) }
   "Key "+to_str(k)
}

fn option_lines() str {
   "The overrides as options-file lines."
   mut str t=""
   for k in _map.keys() { t=t+"bind="+to_str(int(k))+":"+to_str(int(_map[k]))+"\n" }
   for k in _pad.keys() { t=t+"padbind="+to_str(int(k))+":"+to_str(int(_pad[k]))+"\n" }
   t
}

fn pad_option_line(str v) {
   "One `padbind=` value, `<button>:<button>`, from the options file."
   def int c=str.find(v,":")
   if c<=0 { return }
   def int a=str.atoi(v[0:c]),b=str.atoi(v[c+1:v.len])
   if !pad_remappable(a) || !pad_remappable(b) || a==b { return }
   _pad[a]=b
}

fn option_line(str v) {
   "One `bind=` value, `<default>:<key>`, from the options file."
   def int c=str.find(v,":")
   if c<=0 { return }
   def int a=str.atoi(v[0:c]),b=str.atoi(v[c+1:v.len])
   if a<=0 || b<=0 { return }
   _map[a]=b
   _rebuild()
}
