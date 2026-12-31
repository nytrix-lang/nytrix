;; Read-only neural graph and tensor inspection, inspired by nnview (MIT,
;; https://github.com/lighttransport/nnview). Original Nytrix implementation.
;; Native schema: {"name":str,"nodes":[{"id":str,"name":str,"op":str,
;; "inputs":[tensor ID...],"outputs":[tensor ID...]}],
;; "tensors":[{"id":str,"name":str,"dtype":str,"shape":[int...],
;; "values":[row-major numbers...]}]}. Omit values for metadata-only tensors.
;; prepare() validates and snapshots; draw() consumes the prepared result.
;; No execution, implicit file access, pickle or unsupported model import.
module core.os.render.viewer.interface.toolkit.neural(prepare,valid,decode_weights,from_nnview,shape_count,tensor_cell,demo,draw,draw_demo)
use core
use core.math (min,max,abs,clamp,pow)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.plot as plot
use core.os.render.window.consts as key

def int MAX_NODES=48
def int MAX_TENSORS=96
def int MAX_PORTS=8
def int MAX_VALUES=8192
def int MAX_TOTAL=32768
def int MAX_RANK=6

fn _imin(int a,int b) int { a<b ? a : b }

fn _imax(int a,int b) int { a>b ? a : b }

fn _iclamp(int v,int lo,int hi) int { v<lo ? lo : (v>hi ? hi : v) }

fn _error(str message) dict { {"ok":false,"error":message} }

fn _name(any value) bool { is_str(value) && value.len>0 && value.len<=128 }

fn shape_count(any shape) int {
   "Element count, or zero for an invalid/over-budget shape. [] is scalar."
   if !is_list(shape) || shape.len>MAX_RANK { return 0 }
   mut int n=1
   for dim in shape {
      if !is_int(dim) || int(dim)<1 || int(dim)>MAX_VALUES/n { return 0 }
      n*=int(dim)
   }
   n
}

fn _dtype(any dtype) bool {
   is_str(dtype) && ["float32","float64","int32","int8","uint8","bool"].contains(dtype)
}

fn _value(any x,str dtype) bool {
   if dtype=="bool" { return is_bool(x) || (is_int(x) && (int(x)==0 || int(x)==1)) }
   if !is_int(x) && !is_float(x) { return false }
   def f64 v=float(x)
   if __flt_is_nan(v) || __flt_is_inf(v) { return false }
   if dtype=="float32" { return abs(v)<=3.4028234663852886e38 }
   if dtype=="float64" { return true }
   if !is_int(x) { return false }
   if dtype=="int32" { return int(x)>= -2147483648 && int(x)<=2147483647 }
   if dtype=="int8" { return int(x)>= -128 && int(x)<=127 }
   int(x)>=0 && int(x)<=255
}

fn _number(any x) f64 { is_bool(x) ? (bool(x) ? 1.0 : 0.0) : float(x) }

fn _shape_text(list shape) str {
   if shape.len==0 { return "scalar" }
   mut list parts=[]
   for dim in shape { parts=parts.append(to_str(dim)) }
   "["+str.join(parts," × ")+"]"
}

fn _tensor(any input) dict {
   if !is_dict(input) || !_name(input.get("id")) || !_name(input.get("name",input.get("id"))) || !_dtype(input.get("dtype")) { return _error("Invalid tensor ID, name or dtype") }
   def int n=shape_count(input.get("shape"))
   if n==0 { return _error("Invalid or oversized tensor shape: "+input["id"]) }
   def list shape=slice(input["shape"],0,input["shape"].len)
   def str dtype=input["dtype"]
   def bool loaded=input.contains("values")
   mut list values=[]
   mut f64 low=0.0,high=0.0,mean=0.0
   if loaded {
      if !is_list(input["values"]) || input["values"].len!=n { return _error("Shape/value count mismatch: "+input["id"]) }
      for i in range(n) {
         def any x=input["values"][i]
         if !_value(x,dtype) { return _error("Invalid "+dtype+" value in "+input["id"]) }
         def f64 v=_number(x)
         if i==0 { low=v high=v }
         else { low=min(low,v) high=max(high,v) }
         ;; Avoid overflow from summing finite large float64 values.
         mean=mean*(float(i)/float(i+1))+v/float(i+1)
      }
      values=slice(input["values"],0,n)
   }
   def int rank=shape.len
   def int cols=rank>0 ? int(shape[rank-1]) : 1
   def int rows=rank>1 ? int(shape[rank-2]) : 1
   {"ok":true,"id":input["id"],"name":input.get("name",input["id"]),"dtype":dtype,"shape":shape,
      "count":n,"loaded":loaded,"values":values,"min":low,"max":high,"mean":mean,
      "rows":rows,"cols":cols,"slices":n/(rows*cols)}
}

fn prepare(any model) dict {
   "Validate a caller-owned DAG and make a bounded snapshot. Tensor IDs connect producer and consumer slots. Re-prepare after editing model data."
   if !is_dict(model) || !is_list(model.get("nodes")) || !is_list(model.get("tensors")) || !_name(model.get("name","Neural graph")) { return _error("Expected a graph dictionary with nodes and tensors") }
   def list source=model["nodes"],raw=model["tensors"]
   if source.len<1 || source.len>MAX_NODES || raw.len<1 || raw.len>MAX_TENSORS { return _error("Graph exceeds node or tensor budget") }
   mut list tensors=[]
   mut dict index={}
   mut int total=0,loaded=0
   for item in raw {
      def dict t=_tensor(item)
      if !t.get("ok",false) { return t }
      def str id=t["id"]
      if index.contains(id) { return _error("Duplicate tensor ID: "+id) }
      total+=int(t["count"])
      if total>MAX_TOTAL { return _error("Graph exceeds total tensor element budget") }
      if t["loaded"] { loaded+=1 }
      index[id]=tensors.len tensors=tensors.append(t)
   }
   mut list nodes=[]
   mut dict ids={},producers={}
   for item in source {
      if !is_dict(item) || !_name(item.get("id")) || !_name(item.get("name",item.get("id"))) || !_name(item.get("op")) ||
      !is_list(item.get("inputs")) || !is_list(item.get("outputs")) { return _error("Invalid node definition") }
      def str id=item["id"]
      if ids.contains(id) { return _error("Duplicate node ID: "+id) }
      def list ins=item["inputs"],outs=item["outputs"]
      if ins.len>MAX_PORTS || outs.len>MAX_PORTS || ins.len+outs.len==0 { return _error("Invalid port count: "+id) }
      mut list a=[],b=[]
      for ref in ins {
         if !_name(ref) || !index.contains(ref) { return _error("Unknown input tensor on "+id) }
         a=a.append(int(index[ref]))
      }
      for ref in outs {
         if !_name(ref) || !index.contains(ref) { return _error("Unknown output tensor on "+id) }
         if producers.contains(ref) { return _error("Multiple producers for tensor "+ref) }
         producers[ref]=nodes.len b=b.append(int(index[ref]))
      }
      ids[id]=nodes.len
      nodes=nodes.append({"id":id,"name":item.get("name",id),"op":item["op"],"inputs":a,"outputs":b})
   }
   ;; Resolve every consumer to a unique producing node. External inputs
   ;; (including weights) are legitimate, and appear in the tensor inspector.
   mut list links=[]
   for i in range(nodes.len) {
      def list ins=nodes[i]["inputs"]
      for slot in range(ins.len) {
         def int ti=int(ins[slot])
         def str ref=tensors[ti]["id"]
         if producers.contains(ref) {
            def int from=int(producers[ref])
            if from==i { return _error("Self-referencing node: "+nodes[i]["id"]) }
            def list outs=nodes[from]["outputs"]
            mut int os=0
            for j in range(outs.len) { if int(outs[j])==ti { os=j } }
            links=links.append([from,os,i,slot,ti])
         }
      }
   }
   ;; Bounded topological relaxation, independent of input ordering. Reject
   ;; cycles instead of inventing layout depths or dropping real links.
   mut list depth=[]
   for i in range(nodes.len) { depth=depth.append(-1) }
   mut int done=0
   for pass in range(nodes.len) {
      mut int changed=0
      for i in range(nodes.len) {
         if int(depth[i])>=0 { continue }
         mut int layer_depth=0
         mut bool ready=true
         for j in range(links.len) {
            def list edge=links[j]
            if int(edge[2])!=i { continue }
            def int from=int(edge[0])
            def int parent=int(depth[from])
            if parent<0 { ready=false }
            elif parent+1>layer_depth { layer_depth=parent+1 }
         }
         if ready { depth[i]=layer_depth done+=1 changed+=1 }
      }
      if changed==0 || done==nodes.len { break }
   }
   if done!=nodes.len { return _error("Graph contains a cycle") }
   mut list rows=[]
   for i in range(nodes.len) { rows=rows.append(0) }
   mut int cols=0,maxrows=0
   for i in range(nodes.len) {
      def int d=int(depth[i]),r=int(rows[d])
      nodes[i]["depth"]=d nodes[i]["row"]=r
      rows[d]=r+1
      if d+1>cols { cols=d+1 }
      if r+1>maxrows { maxrows=r+1 }
   }
   {"ok":true,"name":model.get("name","Neural graph"),"format":model.get("format","Native tensor graph"),
      "nodes":nodes,"tensors":tensors,"links":links,"columns":cols,"rows":maxrows,"elements":total,"loaded":loaded}
}

fn valid(any model) bool { bool(prepare(model).get("ok",false)) }

fn tensor_cell(dict tensor,int plane,int row,int col) dict {
   "Read a real row-major element using the final two axes and a flattened leading-axis slice."
   if !tensor.get("ok",false) || !tensor.get("loaded",false) { return {} }
   def int rows=int(tensor.get("rows",0)),cols=int(tensor.get("cols",0)),planes=int(tensor.get("slices",0))
   if row<0 || row>=rows || col<0 || col>=cols || plane<0 || plane>=planes { return {} }
   def int index=plane*rows*cols+row*cols+col
   def list values=tensor["values"],shape=tensor["shape"]
   if index<0 || index>=values.len { return {} }
   mut list coordinates=[]
   mut int stride=int(tensor["count"]),left=index
   for d in shape {
      stride/=int(d)
      coordinates=coordinates.append(left/stride)
      left%=stride
   }
   {"index":index,"coordinates":coordinates,"value":values[index],"row":row,"column":col,"slice":plane}
}

;; Upstream nnview's weight sidecar is an ASCII byte-size line (4),
;; then a CSV of positive dimensions, then native float32 data. Accept
;; little-endian payload only. The caller supplies already bounded bytes;
;; this module never opens a path. Exact-length and digit checks precede
;; decoding. No implicit reshape of 1-D tensors.
fn decode_weights(str id,any data) dict {
   "Decode a bounded nnview float32 sidecar from bytes/string, or return an error."
   if !_name(id) || (!is_bytes(data) && !is_str(data)) { return _error("Expected a named weight byte buffer") }
   def int size=data.len
   if size<7 || size>MAX_VALUES*4+128 { return _error("Weight buffer outside budget") }
   if load8(data,0)!=52 || load8(data,1)!=10 { return _error("Only nnview float32 sidecars (4 newline) are supported") }
   mut int end=2
   while end<size && end<128 && load8(data,end)!=10 { end+=1 }
   if end>=size || end>=128 || end==2 { return _error("Missing weight shape line") }
   mut list shape=[]
   mut int dim=0,digits=0
   for i in range(2,end+1) {
      def int ch=load8(data,i)
      if ch==44 || ch==10 {
         if digits==0 || dim<1 || shape.len>=5 { return _error("Invalid nnview shape") }
         shape=shape.append(dim) dim=0 digits=0
      } elif ch>=48 && ch<=57 {
         dim=dim*10+ch-48 digits+=1
         if dim>MAX_VALUES || digits>6 { return _error("Weight dimension exceeds budget") }
      } else { return _error("Invalid weight shape character") }
   }
   def int n=shape_count(shape),offset=end+1
   if n<1 || size!=offset+4*n { return _error("Weight payload does not match shape") }
   mut list values=[]
   for i in range(n) {
      def f64 v=float(load32_f32(data,offset+4*i))
      if !_value(v,"float32") { return _error("Non-finite weight value") }
      values=values.append(v)
   }
   {"ok":true,"id":id,"name":id,"dtype":"float32","shape":shape,"values":values}
}

fn _sidecar(dict blobs,str file,str id) dict {
   if !_name(file) || !blobs.contains(file) { return _error("Missing supplied sidecar for "+id) }
   decode_weights(id,blobs[file])
}

fn from_nnview(any graph,any blobs) dict {
   "Adapt decoded Chainer-TRT JSON and a caller-provided filename-to-bytes dictionary. Supports input, LinearFunction and ReLU; rejects unknown operations, missing weights and unsupported graph encodings. Returns prepare() result."
   if !is_dict(graph) || !is_list(graph.get("layers")) || !is_dict(blobs) || graph["layers"].len<1 ||
   graph["layers"].len>MAX_NODES || blobs.len>MAX_TENSORS { return _error("Invalid nnview graph or sidecar map") }
   mut list nodes=[],tensors=[]
   mut dict seen={},weights={}
   mut int total=0
   def list layers=graph["layers"]
   for i in range(layers.len) {
      if !is_dict(layers[i]) { return _error("Invalid nnview layer") }
      def dict layer=layers[i]
      if !is_dict(layer) || !_name(layer.get("name")) || !is_list(layer.get("output_names")) ||
      layer["output_names"].len!=1 || !_name(layer["output_names"][0]) { return _error("Expected single-output named nnview layer") }
      def str name=layer["name"],op=to_str(layer.get("type","")),out=layer["output_names"][0]
      if !["input","LinearFunction","ReLU"].contains(op) { return _error("Unsupported nnview operation: "+op) }
      if seen.contains(out) { return _error("Duplicate nnview tensor: "+out) }
      mut list ins=[]
      if op!="input" {
         if !_name(layer.get("source")) { return _error("Missing nnview source: "+name) }
         ins=ins.append(layer["source"])
      }
      if op=="LinearFunction" {
         def list fields=[layer.get("kernel_weights_file",""),layer.get("bias_weights_file","")]
         for j in range(2) {
            def any filename=fields[j]
            if j==1 && !layer.contains("bias_weights_file") { continue }
            if !_name(filename) { return _error("Missing nnview weights: "+name) }
            def str file=to_str(filename)
            if seen.contains(file) && !weights.contains(file) { return _error("Weight ID collides with graph tensor: "+file) }
            if !weights.contains(file) {
               def dict t=_sidecar(blobs,file,file)
               if !t.get("ok",false) { return t }
               total+=shape_count(t["shape"])
               if total>MAX_TOTAL || tensors.len>=MAX_TENSORS { return _error("nnview exceeds tensor budget") }
               tensors=tensors.append(t) seen[file]=true weights[file]=true
            }
            ins=ins.append(file)
         }
      }
      def str file=to_str(layer.get(op=="input" ? "input_tensor" : "output_tensor",""))
      mut dict t={}
      if file!="" {
         t=_sidecar(blobs,file,out)
         if !t.get("ok",false) { return t }
      } elif op=="input" && shape_count(layer.get("shape"))>0 {
         t={"id":out,"name":out,"dtype":"float32","shape":layer["shape"]}
      } else { return _error("Missing output tensor sidecar: "+out) }
      if seen.contains(out) { return _error("Duplicate nnview tensor: "+out) }
      total+=shape_count(t["shape"])
      if total>MAX_TOTAL || tensors.len>=MAX_TENSORS { return _error("nnview exceeds tensor budget") }
      tensors=tensors.append(t) seen[out]=true
      nodes=nodes.append({"id":name,"name":name,"op":op,"inputs":ins,"outputs":[out]})
   }
   prepare({"name":"Chainer-TRT graph","format":"nnview sidecars · float32 LE","nodes":nodes,"tensors":tensors})
}

fn _dense(list x,list weights,list bias) list {
   mut list y=[]
   for i in range(bias.len) {
      mut f64 sum=float(bias[i])
      for j in range(x.len) { sum+=float(x[j])*float(weights[i*x.len+j]) }
      y=y.append(sum)
   }
   y
}

fn _example_tensor(str id,str name,list shape,list values) dict {
   {"id":id,"name":name,"shape":shape,"dtype":"float64","values":values}
}

fn demo() dict {
   "A small actual forward evaluation, not an imported or trained model."
   def list x=[0.6,-0.2,0.9,0.1]
   def list w1=[0.8,-0.3,0.2,-0.6, -0.5,0.2,-0.8,0.4, 0.1,0.7,0.9,-0.2,
      -0.4,-0.6,0.5,0.8, 0.2,-0.9,0.3,0.6, -0.8,0.3,0.2,-0.5]
   def list b1=[0.1,-0.2,0.0,0.15,-0.1,0.05]
   def list h=_dense(x,w1,b1)
   mut list relu=[]
   for value in h { relu=relu.append(max(0.0,float(value))) }
   def list w2=[0.4,-0.5,0.8,0.2,-0.4,0.7, -0.6,0.2,0.1,-0.7,0.9,0.3, 0.5,0.8,-0.4,0.6,0.2,-0.9]
   def list b2=[0.05,-0.1,0.2]
   def list y=_dense(relu,w2,b2)
   prepare({"name":"MLP · 4 → 6 → 3","format":"Native example · computed forward pass",
         "nodes":[{"id":"input","name":"Features","op":"Input","inputs":[],"outputs":["x"]},
            {"id":"hidden","name":"Hidden","op":"Linear 4→6","inputs":["x","w1","b1"],"outputs":["h"]},
            {"id":"relu","name":"Activation","op":"ReLU","inputs":["h"],"outputs":["a"]},
            {"id":"output","name":"Logits","op":"Linear 6→3","inputs":["a","w2","b2"],"outputs":["y"]}],
         "tensors":[_example_tensor("x","Input features",[4],x),_example_tensor("w1","Hidden weights",[6,4],w1),
            _example_tensor("b1","Hidden bias",[6],b1),_example_tensor("h","Hidden preactivation",[6],h),
            _example_tensor("a","ReLU activation",[6],relu),_example_tensor("w2","Output weights",[3,6],w2),
            _example_tensor("b2","Output bias",[3],b2),_example_tensor("y","Output logits",[3],y)]})
}

;; Graph geometry is in logical units; projected rectangles stay in physical
;; framebuffer pixels. The caller owns pan/zoom and selection only.
fn _inside(list r,f64 x,f64 y) bool {
   r.len==4 && x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn _overlap(list a,list b) bool {
   float(a[0])<float(b[0])+float(b[2]) && float(b[0])<float(a[0])+float(a[2]) &&
   float(a[1])<float(b[1])+float(b[3]) && float(b[1])<float(a[1])+float(a[3])
}

fn _layout_size(dict graph) list {
   [float(int(graph["columns"])-1)*198.0+158.0,float(int(graph["rows"])-1)*106.0+78.0]
}

fn _fit(dict state,dict graph,list rect) {
   def list size=_layout_size(graph)
   def f64 w=float(rect[2]),h=float(rect[3])
   def f64 zoom=min(gui.scale()*1.20,min(max(1.0,w-32.0)/float(size[0]),max(1.0,h-28.0)/float(size[1])))
   state["zoom"]=max(0.005,zoom)
   state["pan"]=[(w-float(size[0])*zoom)*0.5,(h-float(size[1])*zoom)*0.5]
}

fn _bounded_view(dict state,dict graph,list rect) {
   def list size=_layout_size(graph),p=state.get("pan",[0.0,0.0])
   def f64 z=float(state["zoom"]),w=float(rect[2]),h=float(rect[3])
   state["pan"]=[clamp(float(p[0]),-float(size[0])*z+16.0,w-16.0),
      clamp(float(p[1]),-float(size[1])*z+16.0,h-16.0)]
}

fn _zoom(dict state,dict graph,list rect,f64 factor,f64 x,f64 y) {
   def f64 old=float(state["zoom"])
   def list size=_layout_size(graph)
   def f64 minzoom=max(0.005,min(float(rect[2])/float(size[0]),float(rect[3])/float(size[1]))*0.25)
   def f64 next=clamp(old*factor,minzoom,3.0*gui.scale())
   def list pan=state["pan"]
   def f64 a=x-float(rect[0]),b=y-float(rect[1])
   state["pan"]=[a-(a-float(pan[0]))*next/old,b-(b-float(pan[1]))*next/old]
   state["zoom"]=next
   _bounded_view(state,graph,rect)
}

fn _rects(dict state,list nodes,list r) list {
   def list pan=state["pan"]
   def f64 z=float(state["zoom"]),x=float(r[0])+float(pan[0]),y=float(r[1])+float(pan[1])
   mut list out=[]
   for n in nodes {
      out=out.append([x+float(n["depth"])*198.0*z,y+float(n["row"])*106.0*z,158.0*z,78.0*z])
   }
   out
}

fn _port(list rect,int index,int count,bool output) list {
   [float(rect[0])+(output ? float(rect[2]) : 0.0),
      float(rect[1])+float(rect[3])*(0.36+0.52*float(index+1)/float(count+1))]
}

fn _node_ink(str op) list {
   if op=="Input" || op=="input" { return [0.30,0.76,0.75,1.0] }
   if op=="ReLU" { return [0.96,0.67,0.35,1.0] }
   if startswith(op,"Linear") { return [0.56,0.61,0.98,1.0] }
   [0.46,0.74,0.95,1.0]
}

fn _choose(dict state,list nodes,int n) {
   state["node"]=n
   def list outs=nodes[n]["outputs"],ins=nodes[n]["inputs"]
   state["tensor"]=outs.len>0 ? int(outs[0]) : int(ins[0])
   state["plane"]=0 state["row"]=0 state["column"]=0
}

fn _graph(dict graph,dict state,f64 height) {
   def list nodes=graph["nodes"],tensors=graph["tensors"],links=graph["links"]
   def f64 z=gui.scale()
   def f64 w=gui.remaining_w()
   gui.layout_row([0.0,0.0,0.0,0.0,0.0],4.0*z)
   def bool fit=gui.button("fit","Fit")
   def bool zin=gui.button("zoomIn","+")
   def bool zout=gui.button("zoomOut","−")
   def bool left=gui.button("panLeft","←")
   def bool right=gui.button("panRight","→")
   gui.spacer_px(max(106.0,height)*z)
   def list r=gui.last_item_rect()
   state["graphRect"]=r
   def f64 x=float(r[0]),y=float(r[1]),rw=float(r[2]),rh=float(r[3])
   if rw<8.0 || rh<8.0 { return }
   def list oldsize=state.get("viewport",[])
   def bool resize=oldsize.len!=2 || float(oldsize[0])!=rw || float(oldsize[1])!=rh
   if fit || resize || !state.contains("zoom") || !state.contains("pan") { _fit(state,graph,r) }
   state["viewport"]=[rw,rh]
   if zin || zout { _zoom(state,graph,r,zin ? 1.25 : 0.8,x+rw*0.5,y+rh*0.5) }
   if left || right {
      def list p=state["pan"]
      state["pan"]=[float(p[0])+(left ? 48.0*z : -48.0*z),float(p[1])]
   }
   _bounded_view(state,graph,r)
   def list mouse=gui.mouse_xy(),press=gui.mouse_press_xy()
   def f64 mx=float(mouse[0]),my=float(mouse[1])
   mut list rs=_rects(state,nodes,r)
   mut int under=-1
   for i in range(rs.len) { if _inside(rs[i],mx,my) { under=i } }
   def bool inview=_inside(r,mx,my) && !gui.any_popup_open()
   gui.push_clip_rect(r)
   ;; Draw an accessible canvas only over blank space, not over node hit
   ;; targets. This avoids claiming the primary press intended for a node.
   mut bool canvas_hover=false
   mut str canvas_focus=state.get("canvasFocus","")
   if under<0 || !inview || state.get("drag",false) {
      _=gui.button_at("canvas","",r,nil,false,false,false,"Graph canvas: drag empty space to pan, wheel to zoom, F to fit")
      canvas_hover=gui.item_hovered() && inview
      canvas_focus=gui.last_item_id()
      state["canvasFocus"]=canvas_focus
   }
   def int seq=gui.mouse_press_seq()
   if seq!=int(state.get("press",-1)) {
      state["press"]=seq
      state["drag"]=canvas_hover && gui.mouse_down() && _inside(r,float(press[0]),float(press[1]))
      state["last"]=press
   }
   if !gui.mouse_down() { state["drag"]=false }
   if state.get("drag",false) {
      def list p=state["pan"],last=state.get("last",mouse)
      state["pan"]=[float(p[0])+mx-float(last[0]),float(p[1])+my-float(last[1])]
      state["last"]=mouse
   }
   if inview && canvas_hover {
      def list wheel=gui.mouse_scroll_delta()
      if float(wheel[1])!=0.0 { _zoom(state,graph,r,float(pow(1.2,clamp(float(wheel[1]),-6.0,6.0))),mx,my) }
   }
   if canvas_focus!="" && gui.focused_id()==canvas_focus && !gui.editing_text() {
      if gui.key_pressed(key.KEY_F) { _fit(state,graph,r) }
      def f64 dx=(gui.key_pressed(key.KEY_LEFT) ? 36.0*z : 0.0)-(gui.key_pressed(key.KEY_RIGHT) ? 36.0*z : 0.0)
      def f64 dy=(gui.key_pressed(key.KEY_UP) ? 36.0*z : 0.0)-(gui.key_pressed(key.KEY_DOWN) ? 36.0*z : 0.0)
      if dx!=0.0 || dy!=0.0 {
         def list p=state["pan"]
         state["pan"]=[float(p[0])+dx,float(p[1])+dy]
      }
   }
   _bounded_view(state,graph,r)
   rs=_rects(state,nodes,r)
   state["nodeRects"]=rs
   gui.paint_rounded_rect(x,y,rw,rh,4.0*z,gui.theme_color("window"))
   def f64 cell=32.0*z
   def list pan=state["pan"]
   mut f64 gx=x+float(pan[0])-float(int(float(pan[0])/cell))*cell
   if gx<x { gx+=cell }
   while gx<x+rw { gui.paint_rect(gx,y,1.0,rh,gui.theme_color_alpha("border",0.24)) gx+=cell }
   mut f64 gy=y+float(pan[1])-float(int(float(pan[1])/cell))*cell
   if gy<y { gy+=cell }
   while gy<y+rh { gui.paint_rect(x,gy,rw,1.0,gui.theme_color_alpha("border",0.24)) gy+=cell }
   def int selected=int(state.get("node",-1)),ti=int(state.get("tensor",-1))
   ;; Render real graph links before the opaque node bodies.
   for link in links {
      def int a=int(link[0]),b=int(link[2])
      def list p0=_port(rs[a],int(link[1]),nodes[a]["outputs"].len,true)
      def list p1=_port(rs[b],int(link[3]),nodes[b]["inputs"].len,false)
      def bool active=ti==int(link[4]) || a==selected || b==selected
      def list ink=gui.theme_color(active ? "accent" : "text_dim")
      def f64 x0=float(p0[0]),y0=float(p0[1]),x1=float(p1[0]),y1=float(p1[1]),mid=(x0+x1)*0.5
      gui.paint_line(x0,y0,mid,y0,ink,active ? 2.0*z : 1.2*z)
      gui.paint_line(mid,y0,mid,y1,ink,active ? 2.0*z : 1.2*z)
      gui.paint_line(mid,y1,x1,y1,ink,active ? 2.0*z : 1.2*z)
   }
   for i in range(nodes.len) {
      def list q=rs[i]
      if !_overlap(q,r) { continue }
      def dict n=nodes[i]
      def f64 nx=float(q[0]),ny=float(q[1]),nw=float(q[2]),nh=float(q[3])
      def bool picked=selected==i
      def list ink=_node_ink(n["op"])
      def dict style={"active":{"background":gui.theme_color("surface"),"border":picked ? ink : gui.theme_color("border")},
         "hovered":{"background":gui.theme_color("surface_hover"),"border":ink},
         "pressed":{"background":gui.theme_color("surface_active"),"border":ink}}
      if gui.button_at("node/"+n["id"],"",q,style,false,picked,false,n["name"]+" · "+n["op"]) { _choose(state,nodes,i) }
      def bool hover=gui.item_hovered() && inview
      gui.push_clip_rect(q)
      gui.paint_rounded_rect(nx+3.0,ny+3.0,max(1.0,nw-6.0),min(4.0*z,nh*0.10),2.0*z,ink)
      if nh>=24.0*z && nw>=44.0*z {
         ;; A fitted compact graph still identifies its nodes. Reserve the
         ;; additional metadata lines for larger cards rather than hiding
         ;; every label at the first small zoom level.
         gui.paint_text(nx+5.0*z,ny+8.0*z,n["name"],gui.theme_color("text"),true)
         if nh>=54.0*z { gui.paint_text(nx+8.0*z,ny+27.0*z,n["op"],ink,true) }
         if nh>=70.0*z {
            def list outs=n["outputs"],ins=n["inputs"]
            def int t=outs.len>0 ? int(outs[0]) : int(ins[0])
            gui.paint_text(nx+8.0*z,ny+46.0*z,_shape_text(tensors[t]["shape"]),gui.theme_color("text_dim"),true)
         }
      }
      gui.pop_clip_rect()
      for direction in range(2) {
         def list slots=direction==0 ? n["inputs"] : n["outputs"]
         for slot in range(slots.len) {
            def list p=_port(q,slot,slots.len,direction==1)
            def f64 rad=max(1.0,min(3.2*z,nh/(float(slots.len)+4.0)*0.32))
            gui.paint_rounded_rect(float(p[0])-rad,float(p[1])-rad,rad*2.0,rad*2.0,rad,ink)
         }
      }
      if hover { _=gui.tooltip(n["name"]+" · "+n["op"]+" · "+to_str(n["inputs"].len)+" in / "+to_str(n["outputs"].len)+" out") }
   }
   gui.pop_clip_rect()
   def str hint=w<460.0*z ? "Drag to pan · Zoom +/− · Fit" : "Drag empty space to pan · Zoom +/− · Fit"
   gui.text_colored(hint+"  |  "+to_str(int(float(state["zoom"])*100.0/z+0.5))+"%","text_dim")
}

fn _value_text(any v) str {
   if is_bool(v) { return bool(v) ? "true" : "false" }
   if is_int(v) { return to_str(v) }
   to_str(v)
}

fn _heat_color(f64 v,f64 peak) int {
   def f64 t=peak>0.0 ? clamp(v/peak,-1.0,1.0) : 0.0
   def f64 a=abs(t)
   ;; Cool negative, neutral zero, warm positive. Same symmetric scale
   ;; across all slices/pages of a tensor.
   def list base=[0.16,0.19,0.25]
   def list target=t<0.0 ? [0.25,0.69,0.97] : [1.0,0.60,0.30]
   gui.pack_rgba(float(base[0])*(1.0-a)+float(target[0])*a,
      float(base[1])*(1.0-a)+float(target[1])*a,
      float(base[2])*(1.0-a)+float(target[2])*a,1.0)
}

fn _heatmap(dict tensor,dict state,f64 height) {
   def f64 z=gui.scale(),w=gui.remaining_w()
   def int rows=int(tensor["rows"]),cols=int(tensor["cols"]),planes=int(tensor["slices"])
   state["hover"]={}
   if !tensor["loaded"] {
      gui.text_colored("Metadata only · No values supplied","text_dim")
      state["heatRect"]=[]
      return
   }
   def int nr=_iclamp(int(height/22.0),1,12),nc=_iclamp(int((w-54.0*z)/(28.0*z)),1,20)
   def int vr=_imin(rows,nr),vc=_imin(cols,nc)
   mut int plane=_iclamp(int(state.get("plane",0)),0,planes-1)
   mut int row=_iclamp(int(state.get("row",0)),0,rows-vr)
   mut int col=_iclamp(int(state.get("column",0)),0,cols-vc)
   if planes>1 || rows>vr || cols>vc {
      gui.layout_row([0.0,0.0,0.0,0.0,0.0,0.0],3.0*z)
      gui.begin_disabled(plane==0)
      if gui.button("slicePrev","Slice −") { plane-=1 }
      gui.end_disabled()
      gui.begin_disabled(plane+1>=planes)
      if gui.button("sliceNext","Slice +") { plane+=1 }
      gui.end_disabled()
      gui.begin_disabled(row==0)
      if gui.button("rowPrev","Row ↑") { row=_imax(0,row-vr) }
      gui.end_disabled()
      gui.begin_disabled(row+vr>=rows)
      if gui.button("rowNext","Row ↓") { row=_imin(rows-vr,row+vr) }
      gui.end_disabled()
      gui.begin_disabled(col==0)
      if gui.button("colPrev","Col ←") { col=_imax(0,col-vc) }
      gui.end_disabled()
      gui.begin_disabled(col+vc>=cols)
      if gui.button("colNext","Col →") { col=_imin(cols-vc,col+vc) }
      gui.end_disabled()
      gui.text_colored("Slice "+to_str(plane+1)+"/"+to_str(planes)+" · Rows "+to_str(row)+"–"+to_str(row+vr-1)+" · Cols "+to_str(col)+"–"+to_str(col+vc-1),"text_dim")
   }
   state["plane"]=plane state["row"]=row state["column"]=col
   def f64 unit=min(54.0*z,max(2.0,(w-44.0*z)/float(vc)))
   def f64 rh=min(34.0*z,max(9.0,height*z/float(vr)))
   def f64 head=20.0*z
   gui.spacer_px(head+float(vr)*rh+6.0*z)
   def list box=gui.last_item_rect()
   def f64 x=float(box[0])+36.0*z,y=float(box[1])+head
   def list rect=[x,y,float(vc)*unit,float(vr)*rh]
   state["heatRect"]=rect
   _=gui.button_at("heat","",rect,nil,false,false,false,"Tensor heatmap: hover or use arrow keys to inspect actual values")
   def bool hover=gui.item_hovered() && !gui.any_popup_open()
   def str focus=gui.last_item_id()
   def list m=gui.mouse_xy()
   def f64 mx=float(m[0]),my=float(m[1])
   mut int cr=-1,cc=-1
   if hover && _inside(rect,mx,my) {
      cr=int((my-y)/rh) cc=int((mx-x)/unit)
      state["heatCursor"]=[cr,cc]
   }
   if gui.focused_id()==focus {
      def list cursor=state.get("heatCursor",[0,0])
      cr=_iclamp(int(cursor[0])+(gui.key_pressed(key.KEY_DOWN) ? 1 : 0)-(gui.key_pressed(key.KEY_UP) ? 1 : 0),0,vr-1)
      cc=_iclamp(int(cursor[1])+(gui.key_pressed(key.KEY_RIGHT) ? 1 : 0)-(gui.key_pressed(key.KEY_LEFT) ? 1 : 0),0,vc-1)
      state["heatCursor"]=[cr,cc]
   }
   def f64 peak=max(abs(float(tensor["min"])),abs(float(tensor["max"])))
   def list values=tensor["values"]
   gui.push_clip_rect(box)
   for c in range(vc) {
      if unit>=20.0*z || c%4==0 { gui.paint_text(x+float(c)*unit+3.0*z,y-head+2.0*z,to_str(col+c),gui.theme_color("text_dim"),true) }
   }
   for a in range(vr) {
      def f64 top=y+float(a)*rh
      gui.paint_text(float(box[0])+4.0*z,top+(rh-14.0*z)*0.5,to_str(row+a),gui.theme_color("text_dim"),true)
      for b in range(vc) {
         def f64 left=x+float(b)*unit
         def int index=plane*rows*cols+(row+a)*cols+col+b
         def any actual=values[index]
         def f64 value=_number(actual)
         gui.paint_rect(left,top,max(1.0,unit-1.0),max(1.0,rh-1.0),_heat_color(value,peak))
         if a==cr && b==cc {
            def list ink=gui.theme_color("text")
            gui.paint_rect(left,top,unit,1.0,ink)
            gui.paint_rect(left,top+rh-2.0,unit,1.0,ink)
            gui.paint_rect(left,top,1.0,rh,ink)
            gui.paint_rect(left+unit-2.0,top,1.0,rh,ink)
         }
         if unit>=45.0*z && rh>=22.0*z {
            def str caption=plot.format_value(value)
            if caption.len<=6 {
               gui.push_clip_rect(left,top,unit-1.0,rh-1.0)
               gui.paint_text(left+4.0*z,top+(rh-14.0*z)*0.5,caption,peak>0.0 && abs(value/peak)>0.70 ? [0.06,0.08,0.13,1.0] : [0.95,0.96,1.0,1.0],true)
               gui.pop_clip_rect()
            }
         }
      }
   }
   gui.pop_clip_rect()
   gui.spacer_px(16.0*z)
   def list legend=gui.last_item_rect()
   def f64 lx=float(legend[0]),ly=float(legend[1]),lw=min(132.0*z,float(legend[2])*0.35),step=lw/24.0
   for i in range(24) {
      gui.paint_rect(lx+float(i)*step,ly+3.0*z,step+0.5,10.0*z,_heat_color((float(i)/23.0*2.0-1.0)*peak,peak))
   }
   gui.paint_text(lx+lw+8.0*z,ly,plot.format_value(-peak)+"  /  0  /  +"+plot.format_value(peak),gui.theme_color("text_dim"),true)
   if cr>=0 && cc>=0 {
      def dict hit=tensor_cell(tensor,plane,row+cr,col+cc)
      state["hover"]=hit
      if hit.len>0 {
         def list coordinates=hit["coordinates"]
         mut str caption="["
         for i in range(coordinates.len) {
            if i>0 { caption+=", " }
            caption+=to_str(int(coordinates[i]))
         }
         def any actual=hit["value"]
         caption+="] = "+_value_text(actual)
         gui.text_colored(caption,"text")
         if hover { _=gui.tooltip(caption+" · flat index "+to_str(hit["index"])) }
      }
   } else { gui.text_colored("Hover a cell for its exact value and index","text_dim") }
}

fn draw(str id,dict state,dict graph,f64 height=420.0) dict {
   "Render a prepared graph. Keep one state per instance; replace state or re-prepare when changing model. Graph canvas supports selection, fit, zoom, blank-space pan and keyboard navigation."
   gui.push_id(id)
   if !graph.get("ok",false) {
      gui.text_colored("Neural graph unavailable","warn")
      gui.text_colored(to_str(graph.get("error","Call neural.prepare before draw")),"text_dim")
      gui.pop_id()
      return state
   }
   def list nodes=graph["nodes"],tensors=graph["tensors"]
   if nodes.len<1 || nodes.len>MAX_NODES || tensors.len<1 || tensors.len>MAX_TENSORS {
      gui.text_colored("Invalid prepared graph","warn") gui.pop_id() return state
   }
   def str identity=graph["name"]+"|"+to_str(nodes.len)+"|"+to_str(tensors.len)+"|"+to_str(graph["columns"])+"|"+to_str(graph["rows"])
   if state.get("graphIdentity","")!=identity {
      state["graphIdentity"]=identity state["viewport"]=[] state["drag"]=false
      _choose(state,nodes,0)
   }
   if int(state.get("node",-1))<0 || int(state["node"])>=nodes.len { _choose(state,nodes,0) }
   gui.text(graph["name"])
   gui.text_colored(to_str(nodes.len)+" nodes · "+to_str(graph["links"].len)+" links · "+to_str(graph["loaded"])+"/"+to_str(tensors.len)+" tensors with values","text_dim")
   def f64 z=gui.scale()
   _graph(graph,state,max(112.0,min(300.0,height*0.48)))
   def int selected=int(state["node"])
   def dict n=nodes[selected]
   gui.text_colored(n["name"]+"  /  "+n["op"],_node_ink(n["op"]))
   mut list labels=[],indices=[]
   ;; Selected node's outputs and input/weight tensors first, with every
   ;; other tensor still reachable via the same accessible picker.
   def list outputs=n["outputs"],inputs=n["inputs"]
   for i in outputs { if !indices.contains(i) { indices=indices.append(i) } }
   for i in inputs { if !indices.contains(i) { indices=indices.append(i) } }
   for i in range(tensors.len) { if !indices.contains(i) { indices=indices.append(i) } }
   mut int picked=0
   for i in range(indices.len) {
      def int ti=int(indices[i])
      def dict t=tensors[ti]
      labels=labels.append((n["outputs"].contains(ti) ? "Out · " : (n["inputs"].contains(ti) ? "In · " : ""))+t["name"]+" "+_shape_text(t["shape"]))
      if int(state.get("tensor",-1))==ti { picked=i }
   }
   def int choice=gui.combo_box("tensor","Tensor",labels,picked,gui.remaining_w(),8)
   def int ti=int(indices[_iclamp(choice,0,indices.len-1)])
   if ti!=int(state.get("tensor",-1)) {
      state["tensor"]=ti state["plane"]=0 state["row"]=0 state["column"]=0 state["heatCursor"]=[0,0]
   }
   def dict tensor=tensors[ti]
   gui.text_colored(tensor["dtype"]+" · "+_shape_text(tensor["shape"])+" · "+to_str(tensor["count"])+" elements","text")
   if tensor["loaded"] {
      gui.text_colored("Min "+plot.format_value(float(tensor["min"]))+"   Max "+plot.format_value(float(tensor["max"]))+"   Mean "+plot.format_value(float(tensor["mean"])),"text_dim")
   }
   _heatmap(tensor,state,max(80.0,min(180.0,height*0.37)))
   gui.text_colored(to_str(graph["format"])+" · Read-only tensor values","text_dim")
   gui.pop_id()
   state
}

fn draw_demo(dict state) {
   "Native 4→6→3 MLP with real computed activation and logit tensors."
   if !state.contains("model") {
      state["model"]=demo()
      state["graphIdentity"]=""
   }
   def dict graph=state["model"]
   if !state.get("demoInitialized",false) {
      state["graphIdentity"]=graph["name"]+"|"+to_str(graph["nodes"].len)+"|"+to_str(graph["tensors"].len)+"|"+to_str(graph["columns"])+"|"+to_str(graph["rows"])
      state["node"]=1 state["tensor"]=1 state["demoInitialized"]=true
   }
   _=draw("neural",state,graph,420.0)
}
