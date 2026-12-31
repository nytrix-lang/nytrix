;; Input and renderer diagnostics for the widget gallery. A host calls frame
;; between completed GUI frames, before gui.begin_frame clears its tree.
module core.os.render.viewer.apps.gallery.diagnostics(create,frame,event,draw)
use core
use core.math (min,max)
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

def int node_limit=512
def int log_limit=48
def int history_limit=90

fn create() dict {
   {"tab":0,"clicks":0,"checked":false,"level":0.4,"sample":"Sample text",
      "payload":"","drops":0,"targets":[],"query":"","selected":"","selected_node":{},
      "nodes":[],"node_total":0,"node_omitted":0,"events":[],"event_seq":0,"counts":{},
      "snapshot":false,"focus":"","hot":"","active":"","mouse":[0.0,0.0],
      "mouse_down":false,"wants_mouse":false,"wants_keyboard":false,"editing":false,
      "stats":{},"caps":{},"delta":0.0,"history":[],"action_status":"Choose a demo control."}
}

fn _bounded(list rows,any value,int limit) list {
   def int n=rows.len
   if n<limit { return rows.append(value) }
   mut out=[]
   mut int i=n-limit+1
   while i<n {
      out=out.append(rows[i])
      i+=1
   }
   out.append(value)
}

fn _log(dict st,str message) {
   st["event_seq"]=int(st["event_seq"])+1
   st["events"]=_bounded(st["events"],to_str(st["event_seq"])+"  "+message,log_limit)
}

fn event(dict st,int typ,dict data) {
   "Observe already delivered events. Never consumes input or stores key codes, text, file names, or touch IDs."
   mut str name=""
   if typ==key.EVENT_KEY_PRESSED { name="Key pressed" }
   elif typ==key.EVENT_KEY_RELEASED { name="Key released" }
   elif typ==key.EVENT_KEY_CHAR || typ==key.EVENT_KEY_CHAR_MODS { name="Text committed (redacted)" }
   elif typ==key.EVENT_TEXT_PREEDIT { name="IME composition (redacted)" }
   elif typ==key.EVENT_TEXT_DELETE_SURROUNDING { name="IME delete" }
   elif typ==key.EVENT_MOUSE_BUTTON_PRESSED { name="Pointer pressed" }
   elif typ==key.EVENT_MOUSE_BUTTON_RELEASED { name="Pointer released" }
   elif typ==key.EVENT_MOUSE_POS_CHANGED { name="Pointer moved" }
   elif typ==key.EVENT_MOUSE_SCROLL { name="Pointer scrolled" }
   elif typ==key.EVENT_MOUSE_ENTER { name="Pointer entered" }
   elif typ==key.EVENT_MOUSE_LEAVE { name="Pointer left" }
   elif typ==key.EVENT_FOCUS_IN { name="Window focus in" }
   elif typ==key.EVENT_FOCUS_OUT { name="Window focus out" }
   elif typ==key.EVENT_TOUCH_BEGIN { name="Touch began" }
   elif typ==key.EVENT_TOUCH_MOVE { name="Touch moved" }
   elif typ==key.EVENT_TOUCH_END { name="Touch ended" }
   elif typ==key.EVENT_TOUCH_CANCEL { name="Touch cancelled" }
   elif typ==key.EVENT_DATA_DRAG { name="Data drag (redacted)" }
   elif typ==key.EVENT_DATA_DROP { name="Data drop (redacted)" }
   if name=="" { return }
   def counts=st["counts"]
   counts[name]=int(counts.get(name,0))+1
   ;; High-frequency motion is counted without drowning out lifecycle events.
   if typ!=key.EVENT_MOUSE_POS_CHANGED && typ!=key.EVENT_TOUCH_MOVE { _log(st,name) }
}

fn _own_row(dict node) bool {
   ;; Do not feed the inspector's generated row names back into itself.
   def id=to_str(node.get("id",""))
   str.str_contains(id,"diag_nodes#row") || str.str_contains(id,"diag_log#row")
}

fn _record_node(dict st,dict node) {
   st["node_total"]=int(st["node_total"])+1
   if _own_row(node) || st["nodes"].len>=node_limit {
      st["node_omitted"]=int(st["node_omitted"])+1
      return
   }
   ;; Keep metadata but remove editable text values. The demo field itself
   ;; remains editable; the inspector never copies its contents into history.
   def item=clone(node)
   if item.contains("children") { item["children"]=[] }
   if item.get("role","")=="textbox" { item["value"]="(editable text redacted)" }
   st["nodes"]=st["nodes"].append(item)
}

fn frame(dict st,f64 dt=-1.0) {
   "Sample the completed GUI tree and renderer at the frame boundary, before gui.begin_frame. dt is the host's measured frame delta in seconds; omit it to use get_frame_time."
   def tree=gui.accessibility_tree()
   st["nodes"]=[]
   st["node_total"]=0
   st["node_omitted"]=0
   for window in tree.get("children",[]) {
      _record_node(st,window)
      for node in window.get("children",[]) { _record_node(st,node) }
   }
   for node in tree.get("orphans",[]) { _record_node(st,node) }
   def focus=gui.focused_id(),active=gui.active_id()
   if st["snapshot"] {
      if focus!=st["focus"] { _log(st,focus=="" ? "Widget focus cleared" : "Widget focus changed") }
      if active!=st["active"] { _log(st,active=="" ? "Widget capture ended" : "Widget capture began") }
   }
   st["snapshot"]=true
   st["focus"]=focus
   st["hot"]=gui.hovered_id()
   st["active"]=active
   st["mouse"]=gui.mouse_xy()
   st["mouse_down"]=gui.mouse_down()
   st["wants_mouse"]=gui.wants_mouse()
   st["wants_keyboard"]=gui.wants_keyboard()
   st["editing"]=gui.editing_text()
   st["stats"]=gfx.renderer_frame_stats()
   st["caps"]=gfx.backend_capabilities()
   def seconds=dt<0.0 ? gfx.get_frame_time() : dt
   st["delta"]=seconds
   if seconds>0.0 { st["history"]=_bounded(st["history"],seconds*1000.0,history_limit) }
}

fn _pair(f64 width=250.0) {
   if gui.remaining_w()>=width*gui.scale() { gui.layout_row([0.0,0.0],8.0*gui.scale()) }
}

fn _wide(f64 width=620.0) bool { gui.remaining_w()>=width*gui.scale() }

fn _section(str title) {
   gui.spacer_px(8.0*gui.scale())
   gui.text_colored(title,"accent")
   gui.separator()
   gui.spacer_px(4.0*gui.scale())
}

mut dict _WRAPPED_CACHE = dict(64)

fn _wrapped_cache() dict {
   if !is_dict(_WRAPPED_CACHE) { _WRAPPED_CACHE = dict(64) }
   _WRAPPED_CACHE
}

fn _wrapped(str value,str tone="text_dim") {
   ;; Use the toolkit's font metrics, with a conservative fallback for the
   ;; mock font. Keep arbitrary widget IDs and metadata readable on narrow UI.
   if value.len==0 { return }
   def adv=max(9.0*gui.scale(),gui.text_line_height()*0.72)
   def int cells=max(8,int(max(1.0,gui.remaining_w()-6.0*gui.scale())/adv))
   def cache=_wrapped_cache()
   def hit=cache.get(value,nil)
   if is_list(hit) && int(hit[0])==cells {
      for cached_line in hit[1] { gui.text_colored(cached_line,tone) }
      return
   }
   mut lines=[]
   mut str line=""
   mut int line_len=0
   for raw in str.split(value," ") {
      def word=to_str(raw)
      def int n=str.utf8_len(word)
      if line_len>0 && line_len+1+n>cells {
         lines=__append(lines, line)
         line=""
         line_len=0
      }
      if n>cells {
         mut int first=0
         while n-first>cells {
            lines=__append(lines, str.utf8_slice(word,first,first+cells))
            first+=cells
         }
         line=str.utf8_slice(word,first,n)
         line_len=n-first
      } else {
         if line_len>0 {
            line=line+" "+word
            line_len+=1+n
         } else {
            line=word
            line_len=n
         }
      }
   }
   if line.len>0 { lines=__append(lines, line) }
   if cache.len>=128 { cache=dict(64) _WRAPPED_CACHE=cache }
   cache[value]=[cells,lines]
   for cached_line in lines { gui.text_colored(cached_line,tone) }
}

fn _property(str label,any value,str tone="text") {
   def z=gui.scale()
   def w=gui.remaining_w()
   def label_w=max(104.0*z,min(200.0*z,w*0.46))
   def adv=max(8.5*z,gui.text_line_height()*0.64)
   def shown=to_str(value)
   if w>=242.0*z && float(str.utf8_len(shown))*adv<=w-label_w-8.0*z {
      gui.property_row(label,label,shown,tone)
   }
   else {
      gui.text_colored(label,"text_dim")
      _wrapped(shown,tone)
   }
}

fn _yes(bool value) str { value ? "Yes" : "No" }

fn _target(dict st) { st["targets"]=st["targets"].append(gui.last_item_id()) }

fn _sandbox(dict st,bool expanded) {
   st["targets"]=[]
   _section(expanded ? "Practice controls" : "Live action targets")
   def z=gui.scale()
   def compact=!expanded && _wide(500.0)
   if compact { gui.layout_row([0.0,0.0,0.0],8.0*z) }
   else { _pair() }
   if gui.button("diag_target_button","Activate ("+to_str(st["clicks"])+(st["clicks"]==1 ? " click)" : " clicks)"),gui.remaining_w(),28.0*z) {
      st["clicks"]=int(st["clicks"])+1
      _log(st,"Demo button activated")
   }
   _target(st)
   st["checked"]=gui.checkbox("diag_target_check","Toggle selection",st["checked"])
   _target(st)
   if compact {
      gui.begin_disabled()
      _=gui.button("diag_target_disabled","Disabled action",gui.remaining_w(),28.0*z)
      _target(st)
      gui.end_disabled()
      gui.layout_row([0.0,0.0],8.0*z)
   }
   st["level"]=gui.slider_float("diag_target_level","Level",float(st["level"]),0.0,1.0)
   _target(st)
   st["sample"]=gui.input_text("diag_target_text","Practice text",st["sample"],"Type here")
   _target(st)
   if !compact {
      gui.begin_disabled()
      _=gui.button("diag_target_disabled","Disabled action",gui.remaining_w(),28.0*z)
      _target(st)
      gui.end_disabled()
   }
   if expanded {
      gui.progress_bar("diag_readonly",float(st["level"]),"Read-only mirror")
      _section("Typed drag & drop")
      _wrapped("Drag the item onto its matching target.")
      _pair()
      _=gui.button("diag_drag_source","Sample item",gui.remaining_w(),30.0*z)
      _=gui.drag_source("gallery_diagnostics_item",{"name":"Sample item","count":1},"Sample item")
      _=gui.button("diag_drop_target",st["payload"]=="" ? "Drop here" : "Accepted: "+to_str(st["payload"]),gui.remaining_w(),30.0*z)
      def value=gui.drop_target("gallery_diagnostics_item")
      if is_dict(value) {
         st["payload"]=to_str(value.get("name",""))
         st["drops"]=int(st["drops"])+1
         _log(st,"Typed demo item dropped")
      }
      _property("Accepted drops",st["drops"],int(st["drops"])>0 ? "ok" : "text_dim")
   }
}

fn _id_line(str label,any id) {
   def value=to_str(id)
   if value=="" { _property(label,"None","text_dim") }
   else {
      gui.text_colored(label,"text_dim")
      _wrapped(value,"text")
   }
}

fn _input_state(dict st) {
   _section("Input state")
   _wrapped("Sampled at the end of the previous frame.")
   if !st["snapshot"] {
      _=gui.panel_state("loading","Waiting for input state","Complete a GUI frame to inspect its state.",100.0*gui.scale())
      return
   }
   _id_line("Keyboard focus",st["focus"])
   _id_line("Hovered (hot)",st["hot"])
   _id_line("Active capture",st["active"])
   def pos=st["mouse"]
   _property("Pointer position",str.to_fixed(float(pos.get(0,0.0)),1)+", "+str.to_fixed(float(pos.get(1,0.0)),1)+" px")
   _property("Primary button",st["mouse_down"] ? "Down" : "Up",st["mouse_down"] ? "accent" : "text")
   _property("Mouse claimed",_yes(bool(st["wants_mouse"])))
   _property("Keyboard claimed",_yes(bool(st["wants_keyboard"])))
   _property("Text editing",_yes(bool(st["editing"])),st["editing"] ? "accent" : "text")
   _section("Try it")
   _wrapped("Tab / Shift+Tab: move focus. Space or Enter: activate.")
   _wrapped("Try pointer or touch capture, then inspect the event log.")
}

fn _selected(dict st) dict {
   for node in st["nodes"] { if node.get("id","")==st["selected"] { return node } }
   {}
}

fn _supports(dict st,dict node,str action) bool {
   st["targets"].contains(node.get("id","")) && !node.get("disabled",false) && node.get("actions",[]).contains(action)
}

fn _action(dict st,dict node,str action,any value=nil) {
   if !_supports(st,node,action) { return }
   ;; The public API validates the target again against this frame's tree.
   ;; The allowlist contains exact ids from our own submitted sandbox only.
   def ok=gui.accessibility_action(node["id"],action,value)
   st["action_status"]=ok ? "Queued: "+action+" (next frame)" : "Target is not currently visible or available."
   if ok { _log(st,"Accessibility action queued: "+action) }
}

fn _action_button(dict st,dict node,str action,str label,any value=nil) {
   gui.begin_disabled(!_supports(st,node,action))
   if gui.button("diag_action_"+action,label,gui.remaining_w(),28.0*gui.scale()) { _action(st,node,action,value) }
   gui.end_disabled()
}

fn _node_name(dict node) str {
   def name=to_str(node.get("name",""))
   if name.len>0 { return name }
   def id=to_str(node.get("id",""))
   if str.startswith(id,"window:") { return str.str_slice(id,7,id.len) }
   id.len>0 ? id : "Unnamed node"
}

fn _node_list(dict st,bool side_by_side) {
   def z=gui.scale()
   def prior=to_str(st["query"])
   def wide=_wide(280.0)
   if wide { gui.begin_columns([4.0,1.0],6.0*z) }
   st["query"]=gui.input_text("diag_filter","Filter nodes",prior,"Find name, role or ID")
   if wide {
      gui.next_column()
      gui.spacer_px(gui._label_h())
   }
   gui.begin_disabled(to_str(st["query"]).len==0)
   if gui.button("diag_clear_filter","Clear",gui.remaining_w(),gui._field_h()) { st["query"]="" }
   gui.end_disabled()
   if wide { gui.end_columns() }
   if prior!=st["query"] { _=gui.set_scroll_area_content_hint("diag_nodes#scroll",0.0) }
   def needle=str.lower(str.strip(to_str(st["query"])))
   mut rows=[],ids=[]
   mut int selected=-1
   for node in st["nodes"] {
      def id=to_str(node.get("id","")),role=to_str(node.get("role","")),name=_node_name(node)
      if needle.len>0 && !str.str_contains(str.lower(name+" "+role+" "+id),needle) { continue }
      if id==st["selected"] { selected=ids.len }
      ids=ids.append(id)
      def detail=role+(node.get("disabled",false) ? " / disabled" : node.get("focused",false) ? " / focus" : "")
      rows=rows.append({"label":name,"detail":detail})
   }
   gui.text_colored(to_str(rows.len)+" of "+to_str(st["node_total"])+" nodes", "text_dim")
   if int(st["node_omitted"])>0 { _wrapped(to_str(st["node_omitted"])+" excluded (inspector rows or limit)") }
   def int prior_index=selected
   def h=max(92.0*z,min(side_by_side ? 240.0*z : 132.0*z,gui.remaining_h(48.0*z)))
   if rows.len==0 {
      st["selected"]=""
      st["selected_node"]={}
      _=gui.panel_state("empty",needle.len>0 ? "No matching nodes" : "No nodes yet",needle.len>0 ? "Try a different name, role or ID." : "Waiting for a completed GUI frame.",100.0*z)
      return
   }
   def index=gui.list_view("diag_nodes",rows,0.0,h,selected)
   ;; list_view can leave its child layout open when fully clipped.
   if gui._scroll_area_active { gui.end_scroll_area() }
   if index>=0 && index<ids.len { st["selected"]=ids[index] }
   else { st["selected"]="" }
   if index!=prior_index { st["action_status"]="Choose an action." }
   st["selected_node"]=_selected(st)
}

fn _node_details(dict st,bool interactive) {
   def node=_selected(st)
   st["selected_node"]=node
   gui.text_colored("Node details","accent")
   gui.separator()
   if node.len==0 {
      _=gui.panel_state("empty","Select a node","Its identity, state and supported actions appear here.",114.0*gui.scale())
      return
   }
   _wrapped(_node_name(node),"text")
   _property("Role",node.get("role",""))
   ;; Keep dispatch controls near the live targets above the list. The full
   ;; metadata can extend farther down the window on a small viewport.
   if interactive && st["targets"].contains(node.get("id","")) && !node.get("disabled",false) {
      if node.get("actions",[]).contains("activate") {
         _pair()
         _action_button(st,node,"focus","Focus")
         _action_button(st,node,"activate","Activate")
      } else {
         if node.get("actions",[]).contains("set_value") { _pair() }
         _action_button(st,node,"focus","Focus")
      }
      if node.get("actions",[]).contains("set_value") {
         if node.get("role")=="textbox" { _action_button(st,node,"set_value","Set sample text","Accessible sample") }
         else { _action_button(st,node,"set_value","Set to 75%",0.75) }
      }
      if node.get("actions",[]).contains("increment") {
         _pair()
         _action_button(st,node,"increment","Increment")
         _action_button(st,node,"decrement","Decrement")
      }
      _wrapped(to_str(st["action_status"]),"accent")
   } elif node.get("disabled",false) { _wrapped("Disabled: actions cannot be dispatched.") }
   else { _wrapped("Inspect only. Actions are limited to enabled demo targets.") }
   gui.spacer_px(5.0*gui.scale())
   _id_line("ID",node.get("id",""))
   if node.contains("parent") { _id_line("Parent",node.get("parent","")) }
   def b=node.get("bounds",[])
   if b.len==4 {
      _property("Bounds (px)",to_str(int(b[0]))+", "+to_str(int(b[1]))+" | "+to_str(int(b[2]))+" x "+to_str(int(b[3])))
   }
   if node.contains("value") && to_str(node.get("value")).len>0 { _property("Value",node.get("value")) }
   mut flags=node.get("disabled",false) ? "Disabled" : "Enabled"
   if node.get("focused",false) { flags+=" / focused" }
   if node.get("hovered",false) { flags+=" / hovered" }
   if node.get("pressed",false) { flags+=" / pressed" }
   if node.get("checked",false) { flags+=" / checked" }
   if node.get("selected",false) { flags+=" / selected" }
   if node.get("expanded",false) { flags+=" / expanded" }
   gui.text_colored("State","text_dim")
   _wrapped(flags,"text")
   gui.text_colored("Supported actions","text_dim")
   _wrapped(node.get("actions",[]).len>0 ? str.join(node.get("actions",[]),", ") : "None","text")
}

fn _inspector(dict st,bool interactive) {
   _section("Accessibility tree")
   _wrapped("Previous completed frame. Editable text values are redacted.")
   if !st["snapshot"] {
      _=gui.panel_state("loading","Waiting for a completed frame","The semantic tree will appear here.",120.0*gui.scale())
      return
   }
   def wide=_wide()
   if wide { gui.begin_columns([1.0,1.0],14.0*gui.scale()) }
   _node_list(st,wide)
   if wide { gui.next_column() }
   else { gui.spacer_px(10.0*gui.scale()) }
   _node_details(st,interactive)
   if wide { gui.end_columns() }
}

fn _events(dict st) {
   _section("Event history")
   _wrapped("Newest first. Key codes, text, touch IDs and file data are never recorded.")
   def z=gui.scale()
   def counts=st["counts"]
   if _wide(320.0) { gui.layout_row([0.0,126.0*z],8.0*z) }
   gui.text_colored(to_str(st["events"].len)+" / "+to_str(log_limit)+" recent events","accent")
   gui.begin_disabled(st["events"].len==0 && counts.len==0)
   if gui.button("diag_clear_log","Clear log",0.0,28.0*z) {
      st["events"]=[]
      st["counts"]={}
      st["event_seq"]=0
   }
   gui.end_disabled()
   gui.separator()
   def wide=_wide(510.0)
   if wide { gui.begin_columns(3,10.0*z) }
   _property("Pointer moves",st["counts"].get("Pointer moved",0))
   if wide { gui.next_column() }
   _property("Touch moves",st["counts"].get("Touch moved",0))
   if wide { gui.next_column() }
   _property("Key presses",st["counts"].get("Key pressed",0))
   if wide { gui.end_columns() }
   gui.spacer_px(8.0*z)
   mut rows=[]
   for i in range(st["events"].len) { rows=rows.append(st["events"][st["events"].len-i-1]) }
   if rows.len==0 {
      _=gui.panel_state("empty","No events recorded","Use the practice controls or move focus to start recording.",150.0*z)
      return
   }
   def row_h=gui._small_item_h()+gui.layout_gap()
   def h=max(120.0*z,min(340.0*z,min(float(rows.len)*row_h+6.0*z,gui.remaining_h(48.0*z))))
   _=gui.list_view("diag_log",rows,0.0,h)
   if gui._scroll_area_active { gui.end_scroll_area() }
}

fn _metric(dict stats,str key,str label) {
   def value=stats.contains(key) ? (str.endswith(key,"_ms") ? str.to_fixed(float(stats[key]),2)+" ms" : to_str(stats[key])) : "Unavailable"
   _property(label,value,stats.contains(key) ? "text" : "text_dim")
}

fn _history_summary(list history) dict {
   ;; plot_lines expects normalized values. Preserve the measured data in ms
   ;; and use a labeled, zero-based scale that never clips a real sample.
   mut f64 total=0.0,peak=0.0
   for v in history {
      def ms=float(v)
      total+=ms
      peak=max(peak,ms)
   }
   def f64 axis=max(20.0,float(int(peak/10.0)+1)*10.0)
   mut values=[]
   for v in history { values=values.append(float(v)/axis) }
   {"axis":axis,"mean":history.len>0 ? total/float(history.len) : 0.0,"peak":peak,"values":values}
}

fn _cadence(dict st) {
   _section("Frame cadence")
   def z=gui.scale()
   def dt=float(st["delta"])
   _property("Last frame",dt>0.0 ? str.to_fixed(dt*1000.0,2)+" ms" : "Unavailable",dt>0.0 ? "accent" : "text_dim")
   _property("Frame rate",dt>0.0 ? str.to_fixed(1.0/dt,1)+" fps" : "Unavailable")
   def history=st["history"]
   if history.len==0 {
      _=gui.panel_state("loading","Collecting timing samples","Frame history appears after presentation.",110.0*z)
      return
   }
   def summary=_history_summary(history)
   _property("Mean / peak",str.to_fixed(float(summary["mean"]),1)+" / "+str.to_fixed(float(summary["peak"]),1)+" ms")
   gui.spacer_px(4.0*z)
   _=gui.plot_lines("diag_history",summary["values"],"0 - "+str.to_fixed(float(summary["axis"]),0)+" ms",0.0,128.0*z,gui.theme_color("accent"),true)
   _wrapped(to_str(history.len)+" of "+to_str(history_limit)+" samples  |  Oldest to newest")
}

fn _backend(dict st) {
   _section("Renderer")
   def caps=st["caps"],stats=st["stats"]
   _property("Active backend",caps.get("active","Unknown"),"accent")
   _property("Requested backend",caps.get("requested","Unknown"))
   _property("Software renderer",_yes(bool(caps.get("software",false))))
   _property("Double buffering",_yes(bool(caps.get("double_buffered",false))))
   _property("GPU duration","Not reported","text_dim")
   _section("Backend counters")
   if caps.get("software",false) || (!caps.get("vulkan",false) && !caps.get("opengl",false)) {
      _property("Draw calls","Not instrumented","text_dim")
      _property("Renderer CPU time","Not instrumented","text_dim")
      _wrapped("Frame cadence is measured; this backend does not expose draw counters or CPU timings.")
   } else {
      _metric(stats,"draws","Draw calls")
      _metric(stats,"submitted_vertices","Submitted vertices")
      if caps.get("vulkan",false) {
         _metric(stats,"cpu_ms","Renderer CPU time")
      } else { _property("Renderer CPU time","Not instrumented","text_dim") }
      if gui.collapsing_header("diag_counters","Detailed counters",false) {
         _metric(stats,"dynamic_draws","Dynamic draws")
         _metric(stats,"indexed_draws","Indexed draws")
         _metric(stats,"static_draws","Static draws")
         if caps.get("vulkan",false) {
            _metric(stats,"flushes","Flushes")
            _metric(stats,"pipeline_binds","Pipeline binds")
            _metric(stats,"descriptor_binds","Descriptor binds")
            _metric(stats,"begin_ms","Begin CPU")
            _metric(stats,"end_ms","End CPU")
            _metric(stats,"syncpc_ms","Push constant CPU")
            _metric(stats,"flush_ms","Flush CPU")
         }
      }
   }
}

fn _metrics(dict st) {
   if !st["snapshot"] {
      _=gui.panel_state("loading","Waiting for a completed frame","Renderer statistics and cadence will appear after presentation.",150.0*gui.scale())
      return
   }
   def wide=_wide()
   if wide { gui.begin_columns([1.2,1.0],16.0*gui.scale()) }
   _cadence(st)
   if wide { gui.next_column() }
   _backend(st)
   if wide { gui.end_columns() }
   _inspector(st,false)
}

fn draw(dict st,str page) {
   "Draw inside a gallery window. The frame and event hooks only observe public toolkit state."
   if page=="metrics" { _metrics(st) return }
   st["tab"]=gui.tab_strip("diag_tabs",["Input & focus","Accessibility","Event log"],int(st["tab"]),0.0,0.0)
   if st["tab"]==2 { _events(st) return }
   if st["tab"]==0 {
      def wide=_wide()
      if wide { gui.begin_columns([1.05,1.0],16.0*gui.scale()) }
      _sandbox(st,true)
      if wide { gui.next_column() }
      _input_state(st)
      if wide { gui.end_columns() }
   } else {
      _sandbox(st,false)
      _inspector(st,true)
   }
}
