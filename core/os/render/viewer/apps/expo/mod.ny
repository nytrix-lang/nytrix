;; Studio's tour uses the game's own stations, physics state and options.
module core.os.render.viewer.apps.expo(draw,labs,visit,step,sample,search,focus)
use core
use core.os.render.viewer.engine.world.exhibits.suite as suite
use core.os.render.viewer.engine.world.ground.sculpt as sculpt
use core.os.render.viewer.engine.world.player.savegame as savegame
use core.os.render.viewer.graphics.voxel.stamps as stamps
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.engine.world.parts.glass as glass
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.ui.tweak as tweak
use core.os.render.viewer.engine.ui.options as options
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.apps.editor.project.packaging as exporter
use core.os.render.viewer.engine.editor.motion as motion
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.window.input as key

;; Title, stations, live controls, command buttons, guide.
fn labs() list {
   [
      ["Graphics A/B",["gallery"],["ao","ao_gain","bloom","reflections"],[["Debug views","properties 12"]],"Store two lighting mixes and switch between them in the same view."],
      ["Liquid Lab",["float","pool"],["waves","foam","spectral","swim_speed"],[["Ocean island","museum island"]],"Test buoyancy at the pool. Sea controls affect the ocean and voxel shores."],
      ["Physics",["stack","ccd","tumble","ragdoll","sand","rope"],[],[["Colliders","physics colliders"],["BVH / SDF","physics bvh"],["Hide","physics hide"],["Record","physics record"],["Replay","physics replay"]],"Compare contacts, falling props and traversal."],
      ["Audio room",["effects"],["volume","ambience","effects_volume"],[["Open DAW","studio_audio"]],"Monitor the mix here or open the audio workspace."],
      ["Terrain",[],["w_shape","w_seed","w_relief","w_woods"],[["Open island","museum island"],["River valley","terrain valley"],["Crater lake","terrain caldera"],["Next seed","terrain next"],["Copy recipe","terrain copy"]],"World settings apply to generated land. The scene buttons replace the current scene."],
      ["Voxel",[],["w_style","w_caves","w_mirror","fog"],[["Open block world","museum voxel"],["Freeze streaming","museum freeze"],["Voxelize mesh","voxel build"],["Gravity","voxel gravity"],["Restore mesh","voxel reset"]],"Open the world for building or voxelize a static scene in place."],
      ["Time trial",["rally","circuit","suspension","city"],[],[["Game controls","game"]],"Enter the car at the pit. Use H for handling."],
      ["Range",["range","yard","key"],["effects_volume"],[["Step","physics step"],["Game controls","game"]],"Visit the firing line and drill yard."],
      ["Shaders",["gallery","hologram","dissolve","wireframe","shield","portalring","blackhole","sonar","storm"],[],[["Material graph","window materials"],["Effects","properties 11"],["Mix","effects mix"],["Reset","effects off"]],"Inspect the gallery or design a fragment shader."],
      ["Dynamics",["water","cloth","hair"],[],[["Live controls","game"],["Debug views","properties 12"]],"Step on a coloured pad or shoot a sample. Inspect shows the solver."],
      ["Render tests",["emission","roughness","filters","forms","jets","metals"],[],[["Screen effects","game"],["Debug views","properties 12"]],"Stand on a lit pad for half a second and step off to compare."]
   ]
}

fn visit(dict scene,str station) bool {
   "Move only an on-foot Lab player. Unknown stations leave the body untouched."
   if scene.get("procedural_spec","")!=route.lab { return false }
   def state=scene.get("physics",0),p=plan.station(station)
   if p.len!=5 || !is_dict(state) || state.get("driving",false) || !state.get("walk",false) { return false }
   def b=state.get("player",0)
   if !is_dict(b) || !b.contains("x") { return false }
   b["x"]=p[0] b["y"]=p[1] b["z"]=p[2]
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0
   b["ground"]=false b["placed"]=false
   b["yaw"]=p[3] b["feet"]=p[3]
   state["expo_station"]=station
   state["expo_sample"]={}
   state["spawn_yaw"]=[p[3],2] state["spawn_pitch"]=p[4]
   true
}

fn step(dict scene,list route_names,int direction) bool {
   "Follow the displayed order, including wraparound in either direction."
   if route_names.len==0 || (direction!=1 && direction!= -1) { return false }
   def physics=scene.get("physics",0)
   if !is_dict(physics) { return false }
   def str current=to_str(physics.get("expo_station",""))
   mut int at=direction==1 ? -1 : 0
   for i in range(route_names.len) { if route_names[i]==current { at=i break } }
   visit(scene,route_names[(at+direction+route_names.len)%route_names.len])
}

fn sample(dict state,dict stats,int frame) dict {
   "One sample per refreshed renderer snapshot while near the selected station."
   def str name=to_str(state.get("expo_station",""))
   if name=="" || frame<0 || !state.get("walk",false) || state.get("driving",false) { return {} }
   def b=state.get("player",0),p=plan.station(name)
   if !is_dict(b) || p.len!=5 { return {} }
   def f64 x=float(b["x"])-float(p[0]),z=float(b["z"])-float(p[2])
   if x*x+z*z>16.0 { return {} }
   def meter=state["expo_sample"]
   ;; The snapshot on arrival still belongs to the previous station.
   if !meter.contains("frame") { meter["frame"]=frame return meter }
   if int(meter["frame"])>=frame { return meter }
   meter["frame"]=frame
   def f64 cpu=float(stats.get("cpu_ms",0.0)),gpu=float(stats.get("gpu_ms",0.0))
   def int n=int(meter.get("samples",0))+1
   meter["samples"]=n
   meter["draws"]=int(meter.get("draws",0))+int(stats.get("draws",0))
   meter["cpu"]=float(meter.get("cpu",0.0))+cpu
   if gpu>0.0 {
      meter["gpu"]=float(meter.get("gpu",0.0))+gpu
      meter["timed"]=int(meter.get("timed",0))+1
   }
   meter
}

fn _station_stats(dict state,dict stats,int frame) {
   def meter=sample(state,stats,frame)
   def int n=int(meter.get("samples",0))
   if n==0 { return }
   def f64 cpu=float(meter["cpu"])/float(n)
   def int count=int(meter.get("timed",0))
   def f64 gpu=float(meter.get("gpu",0.0))/float(max(1,count))
   def str label=count>0 ? f"{gpu:.2f} ms" : "—"
   gui.text(to_str(state["expo_station"])+" · "+to_str(n)+" samples · "+to_str(int(int(meter["draws"])/n))+" draws avg")
   gui.text(f"Host {cpu:.2f} ms   GPU "+label)
   gui.tooltip("Mean renderer begin/end time and available GPU timings within 4 m of this stop.")
}

fn search(list rows,str query) list {
   def words=str.split_words(str.lower(query))
   mut list hits=[]
   for r in rows {
      def text=str.lower(to_str(r[1])+" "+to_str(r[2])+" "+to_str(r[3]))
      mut bool keep=true
      for word in words { if str.find(text,to_str(word))<0 { keep=false break } }
      if keep { hits=hits.append(r) }
   }
   hits
}

mut int _lab=0
mut int _tab=0
mut str _query=""
mut bool _focus=false
mut list _slots=[[],[]]
mut int _cursor=0

fn focus() { _focus=true _tab=1 _query="" _cursor=0 }

fn _palette(list catalog) str {
   def next=gui.query_field("expo_search",_query,"Find tools or shortcuts",_focus)
   _focus=false
   if next!=_query { _cursor=0 _query=own(next) }
   def hits=search(catalog,_query)
   if hits.len==0 { gui.text_colored("No matching commands","text_dim") return "" }
   def bool typing=str.endswith(gui.focused_id(),"expo_search")
   if typing && gui.key_pressed(key.KEY_DOWN) { _cursor=(_cursor+1)%hits.len }
   if typing && gui.key_pressed(key.KEY_UP) { _cursor=(_cursor+hits.len-1)%hits.len }
   if typing && gui.key_pressed(key.KEY_ENTER) { return to_str(hits[_cursor][2]) }
   def int start=int(_cursor/10)*10
   gui.text_colored(to_str(start+1)+" – "+to_str(min(start+10,hits.len))+"  /  "+to_str(hits.len),"text_dim")
   for i in range(start,min(start+10,hits.len)) {
      def r=hits[i]
      if gui.selectable("expo_item_"+to_str(i),r[1],i==_cursor,0.0,0.0,r[3]) { return to_str(r[2]) }
      gui.tooltip(to_str(r[2]))
   }
   if hits.len>10 {
      def turn=tweak.button_row("expo_page",["Previous","Next"],-1,70.0)
      if turn==0 { _cursor=start==0 ? int((hits.len-1)/10)*10 : start-10 }
      if turn==1 { _cursor=start+10<hits.len ? start+10 : 0 }
   }
   ""
}

fn _mix(dict change,list ids) {
   for i in range(2) {
      def str name=i==0 ? "A" : "B"
      gui.layout_row([0.0,0.0],3.0*gui.scale())
      if gui.button("expo_store_"+name,"Store "+name) {
         mut list values=[]
         for id in ids { values=values.append(options.value(id)) }
         _slots[i]=own(values)
      }
      gui.begin_disabled(_slots[i].len==0)
      if gui.button("expo_recall_"+name,"Recall "+name) && _slots[i].len==ids.len {
         for k in range(ids.len) { _=tweak.tune(change,ids[k],float(_slots[i][k])) }
      }
      gui.end_disabled()
   }
}

mut int _panel=0
mut f64 _damage=45.0

fn _tools(dict state) {
   if _lab==2 {
      gui.text("Contacts  "+to_str(state.get("contacts",0))+"   Asleep  "+to_str(state.get("sleeping",0)))
      for line in suite.diagnostics(state) { gui.text(line) }
   }
   if _lab==6 {
      state["traffic_enabled"]=gui.checkbox("expo_fleet","City couriers",state.get("traffic_enabled",true))
      state["traffic_seed"]=gui.slider_int("expo_seed","Traffic seed",int(state.get("traffic_seed",17)),0,255)
   }
   if _lab==6 && state.get("driving",false) {
      if gui.button("expo_pilot",state.get("pilot_on",false) ? "Take the wheel" : "Run circuit pilot") {
         state["pilot_request"]=true
      }
      gui.tooltip("The pilot starts a new lap. Steer or use the pedals to take over.")
   }
   def d=state.get("drill",0)
   if !is_dict(d) { return }
   if _lab==4 && state.get("landscape",false) && !state.get("lan_build",false) {
      def int layer=gui.combo_box("expo_layer","Layer",["Ground","Detail","Foliage"],int(d.get("sculpt_layer",0)))
      d["sculpt_layer"]=layer
      if layer==2 { tweak.note("Left clears grass. Right adds grass and flowers.") }
      else {
         def modes=sculpt.modes
         def int pick=gui.combo_box("expo_sculpt","Stroke",modes,int(d.get("sculpt_index",0)))
         d["sculpt_index"]=pick d["sculpt_mode"]=modes[pick]
      }
      d["brush_radius"]=gui.slider_float("expo_size","Radius (m)",float(d.get("brush_radius",4.0)),2.0,12.0)
      d["sculpt_mirror"]=gui.combo_box("expo_mirror","Mirror",["Off","Across X","Across Z"],int(d.get("sculpt_mirror",0)))
      def actions=["Undo","Redo","Save","Load"]
      def op=tweak.button_row("expo_sculpt_actions",actions,-1,54.0)
      if op>=0 {
         def root=state.get("tree",0)
         def file=savegame.file()
         def path=file=="" ? "" : file+".meadow.json"
         mut bool applied=false
         if op<2 { applied=sculpt.history(root,d.get("sculpt_history",{}),op==1,layer) }
         elif op==2 { applied=path!="" && sculpt.save(path) }
         else {
            applied=sculpt.load(root,path)
            if applied { d["sculpt_history"]={"record":true} }
         }
         if applied && op!=2 && is_dict(state.get("player",0)) { _=sculpt.carry(root,state["player"]) }
         d["sculpt_notice"]=actions[op]+(applied ? " complete" : " unavailable")
      }
      if d.contains("sculpt_notice") { tweak.note(d["sculpt_notice"]) }
   }
   if _lab==5 && terrain.live(state.get("tree",0)) {
      def bool local=!state.get("lan_build",false)
      def tools=local ? stamps.tools+["Blueprint"] : stamps.tools
      mut int index=0
      for i in range(tools.len) { if d.get("brush","Block")==tools[i] { index=i } }
      def int pick=gui.combo_box("expo_tool","Brush",tools,index)
      d["brush"]=tools[pick]
      tweak.note(pick==stamps.tools.len ? "Left copies built blocks. Right pastes into empty space." : stamps.hints[pick])
      if local {
         def action=tweak.button_row("expo_blocks",["Undo","Redo","Save","Load"],-1,54.0)
         if action>=0 {
            def file=savegame.file()
            def path=terrain.block_file(file)
            mut bool applied=false
            if action==0 { applied=terrain.block_undo() }
            elif action==1 { applied=terrain.block_redo() }
            elif action==2 { applied=terrain.block_save(path) }
            else { applied=terrain.block_load(path) }
            d["quarry_notice"]=applied ? "Done" : "Unavailable for this world"
         }
         if d.contains("quarry_notice") { tweak.note(d["quarry_notice"]) }
      }
      if stamps.sized(d["brush"]) { d["brush_radius"]=gui.slider_int("expo_radius","Radius",int(d.get("brush_radius",2)),1,3) }
   }
   def all=d.get("walls",[])
   if (_lab==7 || _lab==2) && all.len>0 {
      _panel=min(_panel,all.len-1)
      if all.len>1 { _panel=gui.slider_int("expo_panel","Wall",_panel+1,1,all.len)-1 }
      def wall=all[_panel]
      gui.text("Integrity  "+to_str(max(0,int(wall["hp"]))))
      _damage=gui.slider_float("expo_damage","Damage",_damage,5.0,250.0)
      def action=tweak.button_row("expo_break",["Strike","Blast","Rebuild"],-1,62.0)
      if action==0 { _=glass.wall_damage(d,_panel,wall["c"],wall["n"],_damage) }
      if action==1 { glass.blast(d,wall["c"],_damage*0.04) }
      if action==2 { wall["broken"]=0.001 }
   }
}

fn draw(dict scene,dict stats,list commands,dict change,int frame= -1) str {
   def tab=tweak.button_row("expo_tab",["Modes","Commands","Labs","Binary","Motion"],_tab,48.0)
   if tab>=0 { _tab=tab _focus=tab==1 }
   if _tab==1 { return _palette(commands) }
   if _tab==3 { exporter.draw_analysis() return "" }
   if _tab==4 { motion.draw() return "" }
   if _tab==0 {
      def cmd=exporter.draw_export()
      if cmd!="" { return cmd }
      for r in [["Model / Mesh","mesh"],["Terrain","terrain"],["Voxel","voxel"],["Material graph","window materials"],["Animation clips","motion"],["Pose inspector","properties 5"],["Audio / DAW","studio_audio"],["Scene / Level","properties 0"],["Code View","codeview"],["Frame Profiler","stats details"]] {
         if gui.selectable("expo_mode_"+r[1],r[0]) {
            if r[1]=="motion" { _tab=4 }
            elif r[1]=="terrain" || r[1]=="voxel" { _lab=r[1]=="terrain" ? 4 : 5 _tab=2 }
            else { return to_str(r[1]) }
         }
         gui.tooltip(to_str(r[0])+" · "+to_str(r[1]))
      }
      return ""
   }
   def all=labs()
   mut list names=[]
   for row in all { names=names.append(row[0]) }
   def pick=tweak.button_row("expo_lab",names,_lab,78.0)
   if pick>=0 { _lab=pick }
   def row=all[_lab]
   def state=scene.get("physics",{})
   gui.text_colored(to_str(stats.get("draws","—"))+" draws   "+to_str(stats.get("triangles","—"))+" tris","accent")
   if is_dict(state) {
      if _lab==6 {
         gui.text("Lap ticks  "+to_str(state.get("race_ticks","—"))+"   Best  "+to_str(state.get("race_best","—")))
         if state.get("driving",false) { state["rally_debug"]=gui.checkbox("expo_vectors","Tire forces",state.get("rally_debug",false)) }
      }
      _tools(state)
   }
   tweak.note(to_str(row[4]))
   if row[1].len>0 {
      if scene.get("procedural_spec","")!=route.lab {
         if gui.button("expo_open_lab","Load Museum Lab") { return "museum lab" }
      } elif !is_dict(state) || !state.get("walk",false) {
         if gui.button("expo_walk","Enter walk mode") { return "physics walk" }
      } elif state.get("driving",false) {
         tweak.note("Leave the car to change stations.")
      } else {
         def turn=tweak.button_row("expo_step",["Previous stop","Next stop"],-1,86.0)
         if turn>=0 && step(scene,row[1],turn==0 ? -1 : 1) { change["lighting_changed"]=true }
         mut int active= -1
         for i in range(row[1].len) { if row[1][i]==state.get("expo_station","") { active=i } }
         def station=tweak.button_row("expo_visit",row[1],active,62.0)
         if station>=0 && visit(scene,row[1][station]) { change["lighting_changed"]=true }
         if active>=0 || station>=0 { _station_stats(state,stats,frame) }
      }
   }
   if _lab==0 { _mix(change,row[2]) }
   if row[2].len>0 { tweak.rows(change,row[2]) }
   for action in row[3] {
      if gui.button("expo_do_"+action[1],action[0]) { return to_str(action[1]) }
   }
   ""
}
