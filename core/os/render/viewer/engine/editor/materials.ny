;; A feed-forward fragment graph. The last pin is the fragment result.
module core.os.render.viewer.engine.editor.materials(publish,compile,preset,draw,edit,travel,close)
use core
use core.os.render.viewer.engine.editor.material_gpu as gpu
use core.os.render.backend.vk.pipeline.cache as spv
use core.os.render.viewer.base.shared.sessionfile as files
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.graph as graph
use core.os.render.viewer.engine.ui.tweak as tweak

fn preset(int index) list {
   if index==1 { return [["RGB",1.0,0.42,0.08],["RGB",0.7,0.06,0.01],["Multiply",0,1,1.0]] }
   if index==2 { return [["RGB",0.14,0.34,0.9],["RGB",0.25,0.5,0.44],["Add",0,1,1.0]] }
   [["RGB",0.03,0.15,0.28],["RGB",0.12,0.96,0.65],["Mix",0,1,0.55]]
}

fn _literal(f64 v) str { f"{v:.6f}" }

fn _error(int i,str why) dict { {"error":"Node "+to_str(i+1)+" · "+why} }

fn _combine(str op,f64 u,f64 v,f64 t,bool odd) f64 {
   if op=="Check" { return odd ? v : u }
   op=="Mix" ? u+(v-u)*t : op=="Add" ? min(1.0,u+v) : u*v
}

fn compile(list nodes) dict {
   "Generate both sources and a linear RGBA swatch from the same validated pins."
   if nodes.len==0 || nodes.len>12 { return {"error":"Expected 1 to 12 nodes"} }
   mut str gl="#version 450\nlayout(location=0) out vec4 outColor;\nvoid main() {\n"
   mut str wg="@fragment fn main() -> @location(0) vec4<f32> {\n"
   mut list values=[],alternate=[],links=[]
   mut bool pattern=false
   mut str name=""
   for i in range(nodes.len) {
      def row=nodes[i]
      if !is_list(row) || row.len!=4 { return _error(i,"Expected four fields") }
      def op=row[0]
      mut list out=[],other=[]
      mut str expr=""
      name="c"+to_str(i)
      if op=="RGB" {
         for k in range(1,4) {
            if !is_float(row[k]) && !is_int(row[k]) { return _error(i,"Expected numeric RGB") }
            def f64 v=float(row[k])
            if !(v>=0.0 && v<=1.0) { return _error(i,"Color outside 0 to 1") }
            out=out.append(v)
         }
         expr="("+_literal(out[0])+", "+_literal(out[1])+", "+_literal(out[2])+")"
      } else {
         if !["Mix","Multiply","Add","Check"].contains(op) { return _error(i,"Unknown operator") }
         if !is_int(row[1]) || !is_int(row[2]) { return _error(i,"Expected pin indices") }
         def int a=int(row[1]),b=int(row[2])
         if a<0 || b<0 || a>=i || b>=i { return _error(i,"Connect an earlier node") }
         if !is_float(row[3]) && !is_int(row[3]) { return _error(i,"Expected a factor") }
         def f64 t=float(row[3])
         if !(t>=0.0 && t<=1.0) { return _error(i,"Factor outside 0 to 1") }
         def x="c"+to_str(a),y="c"+to_str(b)
         expr=op=="Mix" ? "mix("+x+", "+y+", "+_literal(t)+")" : op=="Add" ? "min("+x+" + "+y+", ONE)" : x+" * "+y
         if op=="Check" {
            pattern=true
            expr="mix("+x+", "+y+", TILE)"
         }
         links=links.append([a,0,i,0]).append([b,0,i,1])
         for k in range(3) {
            out=out.append(_combine(op,float(values[a][k]),float(values[b][k]),t,false))
            other=other.append(_combine(op,float(alternate[a][k]),float(alternate[b][k]),t,true))
         }
      }
      alternate=alternate.append(op=="RGB" ? out[0:3] : other)
      values=values.append(out.append(1.0))
      gl+="  vec3 "+name+" = "+(op=="RGB" ? "vec3"+expr : str_replace(expr,"ONE","vec3(1.0)"))+";\n"
      wg+="  let "+name+" = "+(op=="RGB" ? "vec3<f32>"+expr : str_replace(expr,"ONE","vec3<f32>(1.0)"))+";\n"
   }
   if pattern {
      gl=str_replace(gl,"TILE","mod(floor(gl_FragCoord.x/8.0)+floor(gl_FragCoord.y/8.0),2.0)")
      wg=str_replace(wg,"fn main()","fn main(@builtin(position) pos: vec4<f32>)")
      wg=str_replace(wg,"TILE","(floor(pos.x/8.0)+floor(pos.y/8.0)) % 2.0")
   }
   {"error":"","links":links,"pattern":pattern,"alternate":alternate[nodes.len-1].append(1.0),"rgba":values[nodes.len-1],"glsl":gl+"  outColor = vec4("+name+", 1.0);\n}\n",
      "wgsl":wg+"  return vec4<f32>("+name+", 1.0);\n}\n"}
}

fn edit(dict state,list next) bool {
   if next.len==state["nodes"].len {
      mut bool same=true
      for i in range(next.len) { if next[i]!=state["nodes"][i] { same=false break } }
      if same { return false }
   }
   def result=compile(next)
   state["error"]=result["error"]
   if result["error"]!="" { return false }
   mut list past=state.get("past",[])
   if past.len>=48 { past=past[1:past.len] }
   state["past"]=past.append(state["nodes"])
   state["future"]=[]
   state["nodes"]=next
   true
}

fn travel(dict state,bool redo) bool {
   def take=redo ? "future" : "past",save=redo ? "past" : "future"
   def list items=state.get(take,[])
   if items.len==0 { return false }
   state[save]=state.get(save,[]).append(state["nodes"])
   state["nodes"]=items[items.len-1]
   state[take]=items[0:items.len-1]
   state["error"]=""
   true
}

fn publish(list nodes) str {
   "Write the two sources before publishing the matching SPIR-V binary."
   def result=compile(nodes)
   if result["error"]!="" { return result["error"] }
   def report={}
   def bytes=spv.compile_source(result["glsl"],"frag",report)
   if !bytes || bytes.len<20 || load32(bytes,0)!=0x07230203 { return report.get("error","SPIR-V failed. Check glslc and the output log.") }
   def base="build/materials/m"+to_str(ticks())
   if !files.write_text(base+".frag",result["glsl"]) || !files.write_text(base+".wgsl",result["wgsl"]) ||
   !files.write_text(base+".spv",bytes) { return "Cannot write "+base }
   base+".spv"
}

mut str _status=""
mut dict _state={}
mut list _layout=[]
mut int _chosen=2
mut bool _live=false
mut int _bound= -1
mut int _format=0
mut str _last_shader=""

fn close() {
   gpu.close()
   _live=false
   _bound= -1
   _last_shader=""
   _status=""
}

fn draw(dict change,int selected= -1) {
   if _state.len==0 { _state=own({"nodes":preset(0)}) }
   def pick=tweak.button_row("mat_preset",["Lagoon","Ember","Ice"],-1,58.0)
   if pick>=0 { _=edit(_state,preset(pick)) _chosen=2 }
   def history=tweak.button_row("mat_history",["Undo","Redo"],-1,58.0)
   if history>=0 { _=travel(_state,history==1) }
   def list rows=_state["nodes"]
   def result=compile(rows)
   _chosen=min(_chosen,rows.len-1)
   def f64 z=gui.scale(),width=gui.remaining_w()
   def f64 w=min(142.0*z,max(80.0*z,(width-38.0*z)*0.5))
   mut list boxes=[]
   for i in range(rows.len) {
      def prior=_layout.get(i,{})
      def str op=to_str(rows[i][0])
      def bool source=op=="RGB"
      def bool pair=rows.len==3 && rows[2][0]!="RGB"
      def left=pair ? source : i%2==0
      def f64 y=pair ? (source ? float(i)*92.0 : 44.0) : float(i>>1)*96.0
      boxes=boxes.append({"title":to_str(i+1)+"  "+op,"x":prior.get("x",left ? 5.0*z : width-w-5.0*z),
            "y":prior.get("y",(6.0+y)*z),"min_w":80.0,"w":w,"inputs":op=="RGB" ? [] : ["A","B"],"outputs":[""],"selected":i==_chosen})
   }
   _layout=own(gui.node_canvas("mat_graph",boxes,result["links"],0.0,(14.0+96.0*float((rows.len+1)>>1))*z,16.0*z))
   for i in range(_layout.len) { if _layout[i]["selected"] { _chosen=i } }
   def r=rows[_chosen]
   mut list next=rows[0:rows.len]
   if r[0]=="RGB" {
      def c=gui.color_edit4("mat_rgb_"+to_str(_chosen),"Color "+to_str(_chosen+1),[r[1],r[2],r[3],1.0])
      next[_chosen]=["RGB",c[0],c[1],c[2]]
   } else {
      def list ops=["Mix","Add","Multiply","Check"]
      def int kind=r[0]=="Mix" ? 0 : r[0]=="Add" ? 1 : r[0]=="Multiply" ? 2 : 3
      def i=tweak.button_row("mat_op",ops,kind,55.0)
      def op=ops[i<0 ? kind : i]
      mut list pins=[]
      for k in range(_chosen) { pins=pins.append(to_str(k+1)) }
      gui.text_colored("Input A","text_dim")
      def a=tweak.button_row("mat_a",pins,r[1],26.0)
      gui.text_colored("Input B","text_dim")
      def b=tweak.button_row("mat_b",pins,r[2],26.0)
      def t=op=="Mix" ? gui.slider_float("mat_mix","Blend",r[3],0.0,1.0) : r[3]
      next[_chosen]=[op,a<0 ? r[1] : a,b<0 ? r[2] : b,t]
   }
   def action=tweak.button_row("mat_stack",["+ RGB","+ Mix","Pop"],-1,52.0)
   if action==0 || action==1 {
      next=next.append(action==0 ? ["RGB",0.5,0.5,0.5] : ["Mix",max(0,rows.len-2),rows.len-1,0.5])
   } elif action==2 { next=next[0:next.len-1] }
   if edit(_state,next) && action>=0 { _chosen=next.len-1 }
   if _state.get("error","")!="" { tweak.note(_state["error"]) }
   def live=next==rows || _state["nodes"]==rows ? result : compile(_state["nodes"])
   gui.text("Output "+to_str(_state["nodes"].len)+"   ·   Linear RGB")
   gui.spacer_px(34.0*z)
   def rect=gui.last_item_rect()
   _=graph.panel([rect[0],rect[1],width,30.0*z],live["rgba"])
   if live["pattern"] {
      def tile=10.0*z
      for y in range(3) {
         mut f64 x=float(1-y%2)*tile
         while x<width {
            _=graph.panel([rect[0]+x,rect[1]+float(y)*tile,min(tile,width-x),tile],live["alternate"])
            x+=2.0*tile
         }
      }
      tweak.note("8 px tiles in the shader. Apply color uses the first tile.")
   }
   if selected!=_bound {
      if _live { change["clear_shader"]=true gpu.close() _status="" }
      _bound=selected
      _live=false
   }
   if selected>=0 {
      def formats=["WGSL","GLSL","SPIR-V"]
      def pick_format=tweak.button_row("mat_format",formats,_format,68.0)
      if pick_format>=0 { _format=pick_format }
      def bool before=_live
      _live=gui.checkbox("mat_live","Live GPU · material "+to_str(selected+1),_live)
      def apply=gui.button("mat_apply","Apply color to selection")
      if apply {
         _live=false
         change["material_changed"]=true
         change["material_tweak"]={"mat_idx":selected,"base_color":live["rgba"][0:3]}
      }
      if before && !_live { change["clear_shader"]=true gpu.close() _status="" }
      if _live {
         def key=formats[_format]+live["glsl"]
         def retry=gui.button("mat_retry","Reload shader")
         if !before || key!=_last_shader || retry {
            _last_shader=own(key)
            def tile=gpu.render_tile(live,formats[_format])
            _status=own(tile["error"])
            if _status=="" {
               change["shader_pixels"]=tile["pixels"]
               change["shader_material"]=selected
            }
         }
      }
   } else { tweak.note("Select a scene material to preview its shader.") }
   def copy=tweak.button_row("mat_source",["Copy GLSL","Copy WGSL"],-1,85.0)
   if copy>=0 { change["copy_text"]=live[copy==0 ? "glsl" : "wgsl"] }
   if gui.button("mat_export","Export GLSL + WGSL + SPIR-V") { _status=own(publish(_state["nodes"])) }
   if _status!="" { tweak.note(_status) }
}
