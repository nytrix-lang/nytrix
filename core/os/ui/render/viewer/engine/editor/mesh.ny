;; A scene owns its edit sessions. A live drag previews a single transaction,
;; separate from the authored buffers, object transforms and pose undo stack.
module core.os.ui.render.viewer.engine.editor.mesh(catalog, describe, panel, overlay, pick, key, motion, finish, save, session, dragging)
use core
use core.math (min,max,clamp)
use core.str as str
use core.os.path as path
use core.os (file_exists)
use core.os.ui.window.consts
use core.math.parse.3d.gltf.vertices as vertices
use core.math.parse.3d.gltf.animation as animation
use core.os.ui.render as gfx
use core.os.ui.render.matrix as mat
use core.os.ui.render.snapping as grid
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.gizmo as gizmo

fn session(dict scene) dict { scene.get("vertex_edit",{}) }

fn dragging(dict edit) bool { edit.contains("preview") && is_list(edit.get("preview")) }

fn _point(dict edit,int i) list {
   if i == edit.get("selected") && dragging(edit) { return edit.get("preview") }
   vertices.position(edit,i)
}

fn finish(dict edit, bool cancel) bool {
   if !dragging(edit) { return false }
   if !cancel { vertices.change(edit,int(edit.get("selected")),edit.get("preview")) }
   edit["preview"] = 0
   true
}

fn _configure(dict scene, int node, int part) dict {
   def cache = scene.get("vertex_sessions",{})
   def id = to_str(node)+"/"+to_str(part)
   if !cache.contains(id) {
      def data = scene.get("gltf_data")
      def edit = vertices.open_mesh(data,node,part)
      if edit.len > 0 {
         def world = scene.get("vertex_world").get(node,0)
         if is_list(world) && world.len>=16 {
            mut model = mat.mat4_identity()
            mut i = 0
            while i<16 { model[i+2]=world[i] i+=1 }
            edit["model"] = model
         }
      }
      cache[id] = edit
      scene["vertex_sessions"] = cache
   }
   scene["vertex_edit"] = cache.get(id)
   session(scene)
}

fn catalog(dict scene) dict {
   if scene.contains("mesh_choices") { return scene.get("mesh_choices") }
   def data = scene.get("gltf_data",{})
   def g = data.get("gltf",{})
   ;; Only nodes reached from the chosen glTF scene have a world matrix.
   ;; Resolve before opening a mesh so an unrelated scene cannot be edited.
   if !scene.contains("vertex_world") {
      scene["vertex_world"] = animation.gltf_rebuild_animated_mats(data,{}).get("__world_list",[])
   }
   def world = scene.get("vertex_world")
   def nodes = g.get("nodes",[])
   def meshes = g.get("meshes",[])
   mut names = []
   mut ids = []
   mut rows = {}
   mut i = 0
   for node in nodes {
      def id = int(node.get("mesh",-1))
      if id>=0 && id<meshes.len && !node.contains("skin") && is_list(world.get(i,0)) {
         def label = node.get("name",meshes[id].get("name","Mesh"))
         rows[to_str(i)] = names.len
         ids=ids.append(i)
         names=names.append(to_str(i)+"   "+to_str(label))
      }
      i+=1
   }
   scene["mesh_choices"] = {"names":names,"ids":ids,"rows":rows}
   scene.get("mesh_choices")
}

fn save(dict scene) bool {
   def edit = session(scene)
   if edit.len==0 || dragging(edit) { return false }
   def src = to_str(scene.get("gltf_path",""))
   def ext = str.endswith(str.lower(src),".glb") ? ".glb" : ".gltf"
   if src.len<=ext.len { return false }
   def prefix = str.str_slice(src,0,src.len-ext.len)+".mesh"
   mut dest = prefix+ext
   mut i = 2
   while file_exists(dest) { dest=prefix+"-"+to_str(i)+ext i+=1 }
   def ok = vertices.save_copy(edit,src,dest)
   edit["message"] = ok ? "Saved "+path.basename(dest) : "Could not write mesh copy"
   if ok { edit["saved_path"]=dest print("[viewer] Saved mesh to "+dest) }
   ok
}

fn panel(dict st) dict {
   def scene = st.get("scene",{})
   if !is_dict(scene.get("gltf_data",0)) {
      gui.text_colored("Load a glTF model to edit vertices.","text_dim")
      return st
   }
   def choices = catalog(scene)
   def names = choices.get("names")
   if names.len==0 {
      gui.text_colored("No rigid meshes. Use Pose for skinning.","text_dim")
      return st
   }
   def selected = int(st.get("selected_node",-1))
   if selected!=scene.get("tree_last",-2) {
      scene["tree_last"]=selected
      scene["node_row"]=choices.get("rows").get(to_str(selected),0)
   }
   def row = gui.combo_box("mesh_node","Mesh node",names,int(scene.get("node_row",0)),0.0,9)
   scene["node_row"]=row
   def node = int(choices.get("ids")[row])
   def g = scene.get("gltf_data").get("gltf")
   def index = int(g.get("nodes")[node].get("mesh"))
   def parts = g.get("meshes")[index].get("primitives",[]).len
   mut primitive = 0
   if parts>1 {
      def last = scene.get("mesh_node",-1)==node ? int(scene.get("mesh_part",0)) : 0
      primitive = gui.slider_int("mesh_primitive","Primitive",last+1,1,parts)-1
   }
   scene["mesh_node"]=node
   scene["mesh_part"]=primitive
   def edit = _configure(scene,node,primitive)
   if edit.len==0 {
      gui.text_colored("Choose a rigid triangle primitive.","text_dim")
      gui.text_colored("Requires uncompressed float positions.","text_dim")
      return st
   }
   def count = int(edit.get("count"))
   gui.text_colored(to_str(count)+" vertices    "+to_str(int(edit.get("corners")/3))+(edit.get("corners")==3 ? " triangle" : " triangles"),"text_dim")
   if !edit.contains("model") { gui.text_colored("Outside active scene","warn") }
   def old = int(edit.get("selected"))
   mut id = int(gui.drag_float("mesh_index","Vertex",float(old),1.0,0.0,float(count-1),0))
   if gui.button("vertex_prev","Previous",88.0) { id=(old+count-1)%count }
   gui.same_line()
   if gui.button("vertex_next","Next",68.0) { id=(old+1)%count }
   gui.same_line()
   if gui.button("vertex_reset","Reset point",102.0) { vertices.change(edit,old,vertices.original(edit,old)) }
   if id!=old && !dragging(edit) { edit["selected"]=int(clamp(id,0,count-1)) }
   id=int(edit.get("selected"))
   def xyz = _point(edit,id)
   mut next = [float(xyz[0]),float(xyz[1]),float(xyz[2])]
   def fine = gui.checkbox("vertex_fine","Precision",bool(st.get("gizmo_precise",false)))
   st["gizmo_precise"]=fine
   gui.same_line()
   def snap = gui.checkbox("vertex_snap","Snap",bool(st.get("gizmo_snap",false)))
   st["gizmo_snap"]=snap
   if snap { st["move_grid"]=gui.combo_box("vertex_spacing","Spacing",grid.move_labels,int(st.get("move_grid",2))) }
   def step = snap ? grid.increment(0,int(st.get("move_grid",2))) : fine ? 0.0001 : 0.005
   mut changed = false
   mut a = 0
   gui.text_colored("Local position","text_dim")
   def cell=(gui.remaining_w()-10.0)/3.0
   for label in ["X","Y","Z"] {
      if a>0 { gui.same_line(5.0) }
      def value = gui.drag_float("vertex_"+to_str(a),label,float(xyz[a]),step,0.0,0.0,cell<110.0*gui.scale() ? 3 : 5,cell,axis_drag)
      if abs(value-float(xyz[a]))>1e-12 {
         next[a] = grid.component(st,0,float(xyz[a]),value)
         changed = true
      }
      a+=1
   }
   if !gui.mouse_down() { edit["scrub"]=false }
   if changed && !dragging(edit) && vertices.change(edit,id,next,!edit.get("scrub",false)) { edit["scrub"]=gui.mouse_down() }
   gui.separator()
   if gui.button("vertex_undo","Undo",64.0) { vertices.history(edit,false) }
   gui.same_line()
   if gui.button("vertex_redo","Redo",64.0) { vertices.history(edit,true) }
   gui.same_line()
   if gui.button("vertex_save","Save mesh copy",136.0) { save(scene) }
   if edit.get("message","").len>0 { gui.text_colored(edit.get("message"),"accent") }
   if edit.get("saved_path","").len>0 && gui.button("vertex_open","Open shaded copy",166.0) {
      st["action"]="open_mesh_copy"
      st["mesh_path"]=edit.get("saved_path")
   }
   if dragging(edit) {
      gui.text_colored("Enter to apply    Esc to cancel","accent")
   } else {
      gui.text_colored("G moves · X / Y / Z locks","text_dim")
      gui.text_colored("Double-click a value to type","text_dim")
   }
   gui.text_colored("Save exports one primitive","text_dim")
   if count>256 {
      def first=int(edit.get("first",0))
      gui.text_colored("Visible points   "+to_str(first)+" – "+to_str(min(first+255,count-1)),"text_dim")
      if gui.button("vertex_back","−128",75.0) { edit["selected"]=max(0,id-128) }
      gui.same_line()
      if gui.button("vertex_fwd","+128",75.0) { edit["selected"]=min(count-1,id+128) }
   }
   st
}

fn _project(list m, f64 w, f64 h, list xyz) list {
   def point = gizmo.project_point(m,w,h,xyz[0],xyz[1],xyz[2])
   is_list(point) ? point : []
}

fn overlay(dict edit, list vp, f64 w, f64 h) {
   if !edit.contains("model") { return }
   def m = mat.mat4_mul(vp,edit.get("model"))
   edit["mvp"]=m
   edit["width"]=w
   edit["height"]=h
   def id=int(edit.get("selected"))
   def count=int(edit.get("count"))
   def start=int(max(0,min(id-id%128-64,count-256)))
   def end=int(min(count,start+256))
   mut points=[]
   mut i=start
   while i<end {
      points=points.append(_project(m,w,h,_point(edit,i)))
      i+=1
   }
   edit["screen"]=points
   edit["first"]=start
   def accent=gfx.color_pack(1.0,0.68,0.28,1.0)
   def teal=gfx.color_pack(0.39,0.95,0.88,1.0)
   def line=gfx.color_pack(0.31,0.88,0.82,0.64)
   def shadow=gfx.color_pack(0.03,0.06,0.08,0.96)
   ;; Build each page incrementally, capped at 512 triangle reads per frame.
   if edit.get("edge_page",-1)!=start {
      edit["edges"]=[]
      edit["edge_page"]=start
      edit["edge_cursor"]=0
   }
   mut edges=edit.get("edges")
   i=int(edit.get("edge_cursor"))
   def limit=int(min(edit.get("corners"),i+1536))
   while i<limit && edges.len<768 {
      def a=vertices.index_at(edit,i)
      def b=vertices.index_at(edit,i+1)
      def c=vertices.index_at(edit,i+2)
      if a>=start && b>=start && c>=start && a<end && b<end && c<end {
         edges=edges.append([a-start,b-start]).append([b-start,c-start]).append([c-start,a-start])
      }
      i+=3
   }
   edit["edges"]=edges
   edit["edge_cursor"]=i
   for edge in edges {
      def a=points[edge[0]]
      def b=points[edge[1]]
      if a.len==3 && b.len==3 { gfx.draw_line_2d(a[0],a[1],b[0],b[1],line,1.3) }
   }
   i=start
   for p in points {
      if p.len==3 && i!=id {
         gfx.draw_circle(p[0],p[1],3.7,shadow,8)
         gfx.draw_circle(p[0],p[1],2.2,teal,8)
      }
      i+=1
   }
   def p=points[id-start]
   if p.len==3 {
      gfx.draw_circle(p[0],p[1],7.0,shadow,16)
      gfx.draw_circle(p[0],p[1],5.0,accent,16)
   }
}

fn pick(dict edit, f64 x, f64 y) bool {
   mut best=121.0
   mut depth=1e9
   mut hit=-1
   mut i=int(edit.get("first",0))
   for p in edit.get("screen",[]) {
      if p.len==3 {
         def dx=x-float(p[0])
         def dy=y-float(p[1])
         def d=dx*dx+dy*dy
         if d<best || (d==best && p[2]<depth) { hit=i best=d depth=p[2] }
      }
      i+=1
   }
   if hit<0 { return false }
   edit["selected"]=hit
   true
}

fn key(dict edit,int k,int mods,f64 x,f64 y) bool {
   if edit.len==0 { return false }
   if dragging(edit) {
      if k==KEY_ESCAPE || k==KEY_ENTER { return finish(edit,k==KEY_ESCAPE) }
      def a=k==KEY_X ? 0 : k==KEY_Y ? 1 : k==KEY_Z ? 2 : -1
      if a>=0 { edit["axis"]=edit.get("axis")==a ? -1 : a }
      return true
   }
   if mods==MOD_CONTROL && (k==KEY_Z || k==KEY_Y) { vertices.history(edit,k==KEY_Y) return true }
   if mods==(MOD_CONTROL | MOD_SHIFT) && k==KEY_Z { vertices.history(edit,true) return true }
   if k!=KEY_G || mods!=0 || !edit.contains("mvp") { return false }
   def xyz=vertices.position(edit,int(edit.get("selected")))
   def m=edit.get("mvp")
   def p=_project(m,edit.get("width"),edit.get("height"),xyz)
   if p.len!=3 { return true }
   edit["anchor"]=[x,y,p[0],p[1],p[2]]
   edit["inverse"]=mat.mat4_inverse(m)
   edit["axis"]=-1
   edit["preview"]=xyz
   true
}

fn motion(dict edit, f64 x, f64 y, bool fine, bool snap, int spacing) bool {
   if !dragging(edit) { return false }
   def a=edit.get("anchor")
   ;; Displacements have homogeneous w=0. Inverting just the delta avoids
   ;; cancellation when a distant fitted scene has depth close to one.
   def xyz=vertices.position(edit,int(edit.get("selected")))
   def m=edit.get("mvp")
   def inv=edit.get("inverse")
   def depth=float(m[5])*float(xyz[0])+float(m[9])*float(xyz[1])+float(m[13])*float(xyz[2])+float(m[17])
   def u=2.0*(x-float(a[0]))*depth/float(edit.get("width"))
   def v=2.0*(float(a[1])-y)*depth/float(edit.get("height"))
   mut next=[float(xyz[0]),float(xyz[1]),float(xyz[2])]
   def axis=int(edit.get("axis"))
   mut i=0
   while i<3 {
      if axis<0 || i==axis {
         def delta=float(inv[2+i])*u+float(inv[6+i])*v
         def value=float(xyz[i])+delta*(fine ? 0.1 : 1.0)
         mut f64 result=value
         if snap && abs(delta)>0.0000001 { result=grid.quantize(value,grid.increment(0,spacing)) }
         next[i]=result
      }
      i+=1
   }
   edit["preview"]=next
   true
}

def dict axis_drag={"axis":true}

fn describe(dict edit) str {
   if edit.len==0 { return "" }
   def id=int(edit.get("selected"))
   def point=edit.get("screen",[]).get(id-int(edit.get("first",0)),[])
   " vertex="+to_str(id)+" local="+to_str(_point(edit,id))+" pixel="+to_str(point)+" moving="+to_str(dragging(edit))+" history="+to_str(edit.get("undo").len)
}
