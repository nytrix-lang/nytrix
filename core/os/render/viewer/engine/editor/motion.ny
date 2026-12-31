;; Drafts stay separate from the player's active library. Apply validates
;; the entire versioned document before advancing its undo history.
module core.os.render.viewer.engine.editor.motion(draw,preview,library,commit,travel,pose,insert_key,save)
use core
use core.math (abs)
use core.os.render.viewer.play.player.rig.geometry as rig
use core.os.render.viewer.play.player.rig.gait as gait
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qrotate)
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.interface.toolkit.graph as graph
use core.dict (dict_del)
use core.os (file_read,file_exists)
use core.os.render.viewer.play.player.motion_graph as motion
use core.os.render.viewer.base.shared.sessionfile as files
use core.os.render.viewer.engine.ui.tweak as tweak
use core.os.render.viewer.interface.toolkit.gui as gui

fn library(dict doc) dict {
   def text=motion.encode(doc)
   if text=="" || text.len>1048576 { return {} }
   {"draft":motion.decode(text),"history":[text],"cursor":0}
}

fn commit(dict state) bool {
   def text=motion.encode(state["draft"])
   if text=="" || text.len>1048576 { return false }
   def list items=state["history"]
   def int at=state["cursor"]
   if text==items[at] { return true }
   def next=items[max(0,at-14):at+1].append(own(text))
   state["history"]=next state["cursor"]=next.len-1
   true
}

fn travel(dict state,int step) bool {
   def int at=state["cursor"]+step
   if at<0 || at>=state["history"].len { return false }
   state["draft"]=motion.decode(state["history"][at])
   state["cursor"]=at
   true
}

fn pose(dict clip,f64 phase) dict {
   mut list tracks=[]
   for row in clip["tracks"] {
      tracks=tracks.append([row[0],row[1],[[0.0,motion.sample(row[2],phase)]]])
   }
   {"name":clip["name"]+" pose","seconds":1.0,"tracks":tracks}
}

fn insert_key(list points,f64 phase,f64 value) list {
   mut list out=[]
   mut bool placed=false
   for point in points {
      if !placed && phase<=float(point[0]) {
         out=out.append([phase,value])
         placed=true
         if phase==float(point[0]) { continue }
      }
      out=out.append(point)
   }
   if !placed { out=out.append([phase,value]) }
   out
}

fn save(dict state) str {
   if !commit(state) { return "" }
   def file="build/motion/clip-"+to_str(ticks())+".json"
   if file_exists(file) || !files.write_text(file,state["history"][state["cursor"]]) { return "" }
   file
}

mut dict _state={}
mut str _path="etc/assets/models/kelp.json"
mut str _note=""
mut int _clip=0
mut int _track=0
mut int _section=0
mut f64 _phase=0.5
mut f64 _value=0.0
mut bool _playing=false
mut int _last=0
mut f64 _axis=0.0
mut list _layout=[]

fn preview(dict doc,int index,f64 phase,f64 axis=0.0) list {
   "Evaluate the same additive tracks and blend weights used in play."
   def runner=motion.create(doc)
   if runner.len==0 || index<0 || index>=doc["clips"].len { return [] }
   runner["index"]=index runner["phase"]=phase runner["axis"]=axis
   def piv=rig.joint_pivots(),parents=rig.joint_parents()
   def records={}
   mut list ids=[]
   for j in range(piv.len) {
      ids=ids.append(j)
      records[j]={"R":gait.rest_rotation(j),"T":[0.0,0.0,0.0]}
   }
   motion.apply(runner,records,ids,0)
   mut list positions=[],rotations=[]
   for i in range(piv.len) {
      def int parent=parents[i]
      def rec=records.get(i,{})
      def local=parent<0 ? rec["T"] : vec.vsub(piv[i],piv[parent])
      positions=positions.append(parent<0 ? local : vec.vadd(positions[parent],qrotate(rotations[parent],local)))
      rotations=rotations.append(parent<0 ? rec["R"] : qmul(rotations[parent],rec["R"]))
   }
   positions
}

fn _timeline(dict clip) {
   def int now=ticks()
   def f64 seconds=float(clip["seconds"])
   if _playing && _last>0 {
      _phase+=min(0.1,float(now-_last)*1e-9)/seconds
      if _phase>=1.0 { _phase-=1.0 }
   }
   _last=now
   if gui.button("motion_play",_playing ? "Pause" : "Play") { _playing=!_playing }
   def f64 seek=gui.slider_float("curve_phase","Time (s)",_phase*seconds,0.0,seconds)
   if abs(seek-_phase*seconds)>0.00001 { _phase=seek/seconds _playing=false }
   if clip.contains("blend") {
      def leaves=clip["blend"][1]
      def f64 a=leaves[0][0],b=leaves[leaves.len-1][0]
      if a<b { _axis=gui.slider_float("motion_axis",clip["blend"][0],_axis,a,b) }
   }
   def points=preview(_state["draft"],_clip,_phase,_axis)
   if points.len==0 { tweak.note("Check the draft to resume preview.") return }
   def f64 z=gui.scale(),width=gui.remaining_w(),h=142.0*z
   gui.spacer_px(h)
   def rect=gui.last_item_rect()
   def box=[rect[0],rect[1],width,h]
   graph.begin_clip(box)
   _=graph.panel(box,[0.055,0.075,0.105,1.0])
   def parents=rig.joint_parents(),ink=gui.accent()
   def f64 x=rect[0],y=rect[1],s=min(width*0.29,65.0*z)
   for view in range(2) {
      def f64 mid=x+width*(view==0 ? 0.25 : 0.75),base=y+h-20.0*z
      for j in range(1,points.len) {
         def a=points[j],b=points[parents[j]]
         def int k=view==0 ? 0 : 2
         def f64 u=mid+s*float(a[k]),v=base-s*float(a[1])
         if j>1 { _=graph.line(u,v,mid+s*float(b[k]),base-s*float(b[1]),[0.8,0.88,0.96,1.0],2.0*z) }
         _=graph.handle(u,v,(j==13 ? 5.0 : 2.0)*z,ink)
      }
   }
   def f64 row=y+h-9.0*z
   _=graph.line(x,row,x+width,row,[0.32,0.4,0.5,1.0],z)
   for event in clip.get("events",[]) { _=graph.handle(x+width*float(event[0]),row,3.0*z,[1.0,0.72,0.28,1.0]) }
   _=graph.line(x+width*_phase,row-6.0*z,x+width*_phase,row+6.0*z,ink,2.0*z)
   graph.end_clip()
}

fn _events(dict clip) {
   def cues=clip.get("events",[])
   if gui.button("motion_mark","Add event at playhead") && cues.len<64 {
      clip["events"]=cues.append([min(_phase,0.999999),"step"])
      _playing=false
   }
   for i in range(cues.len) {
      def id="cue_"+to_str(i),row=cues[i]
      row[1]=own(gui.input_text(id+"name","",row[1],"Event"))
      row[0]=gui.slider_float(id+"phase","Time (s)",float(row[0])*float(clip["seconds"]),0.0,float(clip["seconds"])*0.999999)/float(clip["seconds"])
      def act=tweak.button_row(id+"edit",["Seek","Remove"],-1,65.0)
      if act==0 { _phase=row[0] _playing=false }
      elif act==1 { clip["events"]=cues[0:i]+cues[i+1:cues.len] return }
   }
}

fn _connections(list clips) {
   mut list boxes=[],links=[]
   def f64 z=gui.scale(),w=max(82.0*z,(gui.remaining_w()-40.0*z)*0.5)
   for i in range(clips.len) {
      def row=clips[i],prior=_layout.get(i,{})
      boxes=boxes.append({"title":row["name"],"inputs":[""],"outputs":["State","Blend"],"w":w,"min_w":80.0,
            "x":prior.get("x",5.0*z+float(i%2)*(w+26.0*z)),"y":prior.get("y",(6.0+94.0*float(i>>1))*z),"selected":i==_clip})
      for edge in row.get("edges",[]) { links=links.append([i,0,edge[0],0]) }
      if row.contains("blend") { for leaf in row["blend"][1] { links=links.append([i,1,leaf[1],0]) } }
   }
   _layout=own(gui.node_canvas("motion_graph",boxes,links,0.0,(14.0+94.0*float((clips.len+1)>>1))*z,16.0*z))
   for i in range(_layout.len) { if _layout[i]["selected"] { _clip=i } }
}

fn _curve(dict clip,list clips) {
   def rows=clip["tracks"]
   if gui.button("curve_track","Add joint track") && rows.len<96 {
      clip["tracks"]=rows.append([0,0,[[0.0,0.0]]])
      _track=clip["tracks"].len-1
      return
   }
   if rows.len==0 { return }
   _track=min(_track,rows.len-1)
   if rows.len>1 { _track=gui.slider_int("curve_pick","Track",_track+1,1,rows.len)-1 }
   def row=rows[_track],points=row[2]
   row[0]=gui.slider_int("curve_joint","Joint",row[0],-1,51)
   row[1]=gui.combo_box("curve_axis","Axis",["X","Y","Z"],row[1])
   mut list samples=[]
   for i in range(49) { samples=samples.append(motion.sample(points,float(i)/48.0)) }
   _=gui.plot_lines("curve_plot",samples,row[0]== -1 ? "Root · m" : "Rotation · degrees",0.0,76.0*gui.scale())
   _value=gui.slider_float("curve_value","Value",_value,-180.0,180.0)
   gui.text("Sample "+f"{motion.sample(points,_phase):.3f}"+"   ·   "+to_str(points.len)+" keys")
   def pick=tweak.button_row("curve_keys",["Set key","Nearest","Remove"],-1,62.0)
   if pick==0 {
      def next=insert_key(points,_phase,_value)
      if next.len<=256 { row[2]=next } else { _note="Track has 256 keys" }
   } elif pick>0 {
      mut int near=0
      for i in range(points.len) {
         if abs(float(points[i][0])-_phase)<abs(float(points[near][0])-_phase) { near=i }
      }
      if pick==1 { _phase=float(points[near][0]) _value=float(points[near][1]) }
      elif points.len>1 { row[2]=points[0:near]+points[near+1:points.len] }
   }
   if gui.button("curve_pose","Save sampled pose as clip") && clips.len<64 {
      _state["draft"]["clips"]=clips.append(pose(clip,_phase))
   }
}

fn _rules(dict clip,list names) {
   def list rules=clip.get("edges",[])
   for i in range(rules.len) {
      def row=rules[i],id="rule"+to_str(i)
      row[0]=gui.combo_box(id+"to","To",names,row[0])
      row[1]=own(gui.input_text(id+"field","",row[1],"Body field"))
      row[2]=gui.slider_float(id+"test","Threshold",row[2],min(-10.0,float(row[2])),max(10.0,float(row[2])))
      row[3]=gui.checkbox(id+"rising","At least",row[3])
      row[4]=gui.slider_float(id+"fade","Fade (s)",row[4],0.0,max(2.0,float(row[4])))
      if gui.button(id+"remove","Remove transition") { clip["edges"]=rules[0:i]+rules[i+1:rules.len] return }
   }
   if gui.button("rule_add","Add transition") && rules.len<32 { clip["edges"]=rules.append([0,"swim",0.5,true,0.2]) }
}

fn _ik(dict clip) {
   def list links=clip.get("ik",[])
   for i in range(links.len) {
      def row=links[i],id="limb"+to_str(i)
      def joints=[5,9,14,18]
      def index=row[0]==5 ? 0 : row[0]==9 ? 1 : row[0]==14 ? 2 : 3
      row[0]=joints[gui.combo_box(id+"joint","Joint",["5","9","14","18"],index)]
      row[1]=own(gui.input_text(id+"name","",row[1],"Target name"))
      row[2]=gui.slider_float(id+"weight","Weight",row[2],min(0.0,float(row[2])),max(1.0,float(row[2])))
      if gui.button(id+"delete","Remove target") { clip["ik"]=links[0:i]+links[i+1:links.len] return }
   }
   if gui.button("ik_add","Add target") && links.len<4 { clip["ik"]=links.append([5,"left",1.0]) }
   tweak.note("Target names must match the player's motion_targets.")
}

fn _blend(dict clip,list names) {
   if !clip.contains("blend") {
      tweak.note("Select two child clips without blends. Thresholds must increase.")
      if gui.button("blend_create","Add blend axis") { clip["blend"]=["speed",[[0.0,0],[1.0,0]]] }
      return
   }
   def axis=clip["blend"],leaves=axis[1]
   axis[0]=own(gui.input_text("blend_field","",axis[0],"Body field"))
   for i in range(leaves.len) {
      def row=leaves[i],id="leaf"+to_str(i)
      row[1]=gui.combo_box(id+"clip","Clip",names,row[1])
      row[0]=gui.slider_float(id+"level","Threshold",row[0],min(-1.0,float(row[0])),max(10.0,float(row[0])))
   }
   def op=tweak.button_row("blend_edit",["Add","Pop","Clear"],-1,55.0)
   if op==0 && leaves.len<16 { axis[1]=leaves.append([float(leaves[leaves.len-1][0])+1.0,0]) }
   elif op==1 && leaves.len>2 { axis[1]=leaves[0:leaves.len-1] }
   elif op==2 { _=dict_del(clip,"blend") }
}

fn draw(int section= -1) {
   if section>=0 && section<5 { _section=section }
   if _state.len==0 { _state=own(library({"version":1,"clips":[{"name":"Rest","seconds":1.0,"tracks":[[3,0,[[0.0,0.0]]]]}]})) }
   _path=own(gui.input_text("motion_file","",_path,"Library JSON"))
   def file=tweak.button_row("motion_io",["Import","Export"],-1,65.0)
   if file==0 {
      _note="Choose a valid version 1 library"
      match file_read(_path) {
         ok(text) -> {
            def doc=motion.decode(text)
            if doc.len>0 { _state=own(library(doc)) _note="Loaded "+_path _clip=0 _track=0 }
         }
         err(_) -> {}
      }
   } elif file==1 {
      def saved=save(_state)
      _note=saved=="" ? "Check the graph and output directory" : "Saved "+saved
   }
   def edit=tweak.button_row("motion_edit",["Apply","Reset","Undo","Redo"],-1,46.0)
   if edit==0 { _note=commit(_state) ? "Applied draft" : "Invalid keys, blend or transition" }
   if edit>0 { _note=travel(_state,edit==1 ? 0 : edit==2 ? -1 : 1) ? "Restored" : "No history" }
   if _note!="" { tweak.note(_note) }
   def clips=_state["draft"]["clips"]
   mut list names=[]
   for item in clips { names=names.append(item["name"]) }
   _clip=gui.combo_box("motion_clip","Clip",names,min(_clip,clips.len-1))
   if gui.button("motion_new","New clip") && clips.len<64 {
      _state["draft"]["clips"]=clips.append({"name":"Clip "+to_str(clips.len+1),"seconds":1.0,"tracks":[]})
      _clip=_state["draft"]["clips"].len-1
      return
   }
   def clip=clips[_clip]
   clip["name"]=own(gui.input_text("motion_name","",clip["name"],"Clip name"))
   clip["seconds"]=gui.slider_float("motion_duration","Seconds",clip["seconds"],0.05,max(10.0,float(clip["seconds"])))
   _timeline(clip)
   def tab=tweak.button_row("motion_tab",["Curve","States","Blend","IK","Events"],_section,48.0)
   if tab>=0 { _section=tab }
   if _section==1 || _section==2 { _connections(clips) if clips[_clip]!=clip { return } }
   if _section==0 { _curve(clip,clips) }
   elif _section==1 { _rules(clip,names) }
   elif _section==2 { _blend(clip,names) }
   elif _section==3 { _ik(clip) }
   else { _events(clip) }
}
