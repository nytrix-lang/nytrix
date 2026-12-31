;; The guide indexes the same destinations as NY_LAB_STATION and the tour.
;; Search includes the descriptions on the physical Effects hall labels.
module core.os.render.viewer.play.museum.guide(draw,find_stops)
use core
use core.str (lower,str_contains,split_words)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.graphics.effects.style as style
use core.os.render.viewer.play.museum.lenses as lenses
use core.os.render.viewer.play.museum.dynamics as lab

def list _menu_order=[0,1,2,6,3,4,5,7,8]
def list _groups=["Visitor route","01 Basics","02 Gallery","03 Training","04 Effects","Physics","Live simulations","Driving","All stations"]
def list _routes=[
   ["basics","water","moves","gallery","emission","metals","yard","range","effects","hologram","lasers"],
   ["basics","treads","moves","stairs","wallrun","ladder","balance","swing","rope","grapple","city","pool","course","proving"],
   ["gallery","emission","roughness","filters","metals","stack","domino","pendulum","sparring","ragdoll"],
   ["effects","jets","particlefx","forms"],
   ["stack","drop","ccd","bowl","domino","slide","roll","pendulum","ragdoll","tumble","float","sand","rope","suspension"],
   ["water","cloth","hair","float","sand","ragdoll","sparring"],
   ["yard","range","key","vault","keypad","tumble"],
   ["rally","circuit","suspension"]]
def dict _names={"sparring":"Sparring","circuit":"New course","rally":"Rally pit","stack":"Box stacks","drop":"Drop test","ccd":"Fast impacts","bowl":"Contact bowl",
   "domino":"Dominoes","key":"Vault key","vault":"Vault","keypad":"Keypad","slide":"Slide","roll":"Rolling balls","tumble":"Field lab",
   "rope":"Rope swing","float":"Pool and jets","suspension":"Suspension","city":"Swing city","basics":"Spawn grid","treads":"Foot placement",
   "proving":"Mantle lanes","swing":"Swing bar","stairs":"Stairs","wallrun":"Wall run","ladder":"Zipline","pool":"Swim tank"}
def list _tests=[["test_light","Exposure","emission","light","Find clipped highlights on the emission bench"],
   ["test_normal","Facing","roughness","facing","Compare surface directions across the roughness samples"],
   ["test_edge","Edges","cloth","edges","Watch outlines follow folds in the hanging cloth"],
   ["test_grid","Grid","treads","grid","Compare step height against a one metre grid"],
   ["test_detail","Detail","wireframe","detail","Find high contrast edges in the wireframe reveal"],
   ["test_split","Four views","metals","split","Compare picture, distance, facing and exposure on the metal samples"]]
def list _actions=["Splash","Gust","Comb"]
def list _meters=["Peak","Billow","Tip drift"]
def int PAGE=6
mut dict _index={}
mut list _all=[],_hall=[],_hits=[]
mut int _group=0,_page=0
mut str _query=""

fn _catalogue() {
   if _all.len>0 { return }
   mut dict cards={}
   for e in plan.hall() { cards[e[0]]=e _hall=_hall.append(e[0]) }
   for station in plan.stations() {
      def str id=station[0]
      def str title=cards.contains(id) ? cards[id][1] : _names.get(id,station[1])
      def str note=cards.contains(id) ? cards[id][2] : station[1]
      _index[id]=[title,note,station[2],"study_"+id,lower(id+" "+title+" "+note)]
      _all=_all.append(id)
   }
}

fn find_stops(int group,str query) list {
   _catalogue()
   if query=="" {
      if group==3 { return [].extend(_routes[3]).extend(_hall) }
      if group>=0 && group<_routes.len { return _routes[group] }
      return _all
   }
   def list words=split_words(lower(query))
   mut list hits=[]
   for id in _all {
      def str label=_index[id][4]
      mut bool keep=true
      for word in words { if !str_contains(label,word) { keep=false break } }
      if keep { hits=hits.append(id) }
   }
   hits
}

fn _move(dict state,dict b,list p) {
   b["x"]=p[0] b["y"]=p[1] b["z"]=p[2]
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0
   b["ground"]=false b["placed"]=false
   b["yaw"]=p[3] b["feet"]=p[3] b["pitch"]=p[4]
   state["spawn_yaw"]=[p[3],2] state["spawn_pitch"]=p[4]
   lab.advance(float(p[0]),float(p[1]),float(p[2]),0.0)
}

fn _restore(dict state) {
   if int(state.get("guide_test",-1))==style.view() {
      def int prior=int(state.get("guide_view",0))
      if prior!=style.view() { _=style.set_view(style.VIEWS[prior][0]) }
   }
   state["guide_test"]= -1
}

fn _go(dict state,dict b,str id,str view="") {
   if !_index.contains(id) { return }
   def list p=_index[id][2]
   if p.len!=5 { return }
   lenses.leave()
   _restore(state)
   state["guide_back"]=[b["x"],b["y"],b["z"],b.get("yaw",0.0),b.get("pitch",0.0)]
   state["guide_last"]=state.get("guide_here","")
   state["guide_here"]=id
   _move(state,b,p)
   if view!="" {
      state["guide_view"]=style.view()
      if style.VIEWS[style.view()][0]!=view { _=style.set_view(view) }
      state["guide_test"]=style.view()
   }
}

mut int _last_meter= -1,_sample= -1,_last_tick= -1
mut str _readout=""

fn _controls(int i,f64 col) {
   def int sample=lab.steps()/9
   if i!=_last_meter || sample!=_sample || lab.paused() && lab.steps()!=_last_tick {
      _sample=sample _last_tick=lab.steps() _last_meter=i
      _readout=_meters[i]+"  "+to_str(int(1000.0*lab.reading(i)))+" mm    /    "+to_str(_last_tick)+" ticks"
   }
   gui.text_colored(_readout,"text_dim")
   if gui.button("live_action",_actions[i],col) { lab.trigger(i) lab.pause(false) }
   gui.same_line()
   if gui.segment("live_debug","Inspect",lab.debug(i),col) { lab.inspect(i) }
   gui.same_line()
   if gui.button("live_pause",lab.paused() ? "Resume" : "Pause",col) { lab.pause(!lab.paused()) }
   if lab.paused() {
      if gui.button("live_step","Step 1/90 s") { lab.step_once() }
      gui.same_line()
      if gui.button("live_reset","Reset all") { lab.reset() }
   }
   lab.tune(gui.slider_float("live_power","Impulse",lab.strength(),0.1,2.0))
   lab.auto_drive(gui.checkbox("live_auto","Automatic motion",lab.automatic()))
}

fn _browse(dict state,dict b,f64 col) {
   def str query=gui.input_text("guide_search","",_query,"Search every exhibit")
   if query!=_query { _query=query _page=0 _hits=find_stops(_menu_order[_group],_query) }
   if _query=="" {
      def int group=gui.combo_box("guide_group","Route",_groups,_group)
      if group!=_group || _hits.len==0 { _group=group _page=0 _hits=find_stops(_menu_order[_group],"") }
   } elif gui.button("guide_clear","Clear search") { _query="" _page=0 _hits=find_stops(_menu_order[_group],"") }
   def list back=state.get("guide_back",[])
   gui.begin_disabled(back.len!=5)
   if gui.button("guide_back","Return",col) && back.len==5 {
      lenses.leave()
      _restore(state)
      _move(state,b,back)
      state["guide_back"]=[]
      state["guide_here"]=state.get("guide_last","")
   }
   gui.end_disabled()
   if _hits.len==0 { gui.text_colored("No matching stations","text_dim") return }
   gui.same_line()
   if gui.button("guide_next","Next stop",col*2.0) {
      def str here=state.get("guide_here","")
      mut int next=0
      for i in range(_hits.len) { if _hits[i]==here { next=(i+1)%_hits.len break } }
      _page=next/PAGE
      _go(state,b,_hits[next])
   }
   if _hits.len>PAGE {
      def int pages=1+(_hits.len-1)/PAGE
      if gui.button("guide_prev","Previous",col) { _page=(_page+pages-1)%pages }
      gui.same_line()
      if gui.button("guide_more","More",col) { _page=(_page+1)%pages }
      gui.same_line()
      gui.text(to_str(_page+1)+" / "+to_str(pages))
   }
   def bool wide=gui.remaining_w()>=290.0*gui.scale()
   def f64 width=wide ? (gui.remaining_w()-10.0*gui.scale())*0.5 : gui.remaining_w()
   mut int j=_page*PAGE
   while j<_hits.len && j<(_page+1)*PAGE {
      def str id=_hits[j]
      def list item=_index[id]
      if wide && j%2==1 { gui.same_line() }
      if gui.segment(item[3],item[0],state.get("guide_here","")==id,width) { _go(state,b,id) }
      _=gui.tooltip(item[1])
      j+=1
   }
}

fn draw(dict state,dict b,dict d) {
   if gui.collapsing_header("game_guide","Museum guide",true) {
      if state.get("driving",false) || !state.get("walk",false) {
         gui.text_colored("Enter on foot to visit exhibits","text_dim")
      } else {
         def f64 col=gui.remaining_w()/3.0-5.0*gui.scale()
         _browse(state,b,col)
         if lab.active()>=0 { _controls(lab.active(),col) }
         if gui.collapsing_header("guide_tests","Rendering tests",false) {
            for i in range(_tests.len) {
               def list test=_tests[i]
               if i%3!=0 { gui.same_line() }
               if gui.button(test[0],test[1],col) { _go(state,b,test[2],test[3]) }
               _=gui.tooltip(test[4])
            }
            if gui.button("test_picture","Show picture",gui.remaining_w()) { _=style.set_view("") state["guide_test"]= -1 }
         }
      }
   }
   if gui.collapsing_header("guide_rigs","Jets and particles",false) {
      d["show_rate"]=gui.slider_float("show_rate","Emitter rate",float(d.get("show_rate",1.0)),0.0,2.0)
      d["pool_pressure"]=gui.slider_float("pool_pressure","Fountain pressure",float(d.get("pool_pressure",0.85)),0.0,1.0)
   }
}
