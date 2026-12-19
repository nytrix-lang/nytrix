;; A scene owns its edit sessions. A live drag previews a single transaction,
;; separate from the authored buffers, object transforms and pose undo stack.
module core.os.render.viewer.engine.editor.inspect.mesh(catalog, describe, panel, overlay, pick, key, motion, finish, save, session, dragging, begin_handle, handle_dragging)
use core
use core.math (min,max,clamp,sqrt)
use core.str as str
use core.os.path as path
use core.os (file_exists)
use core.os.render.window.consts
use core.math.parse.3d.gltf.vertices as vertices
use core.math.parse.3d.gltf.source as source
use core.math.parse.3d.gltf.animation as animation
use core.os.render as gfx
use core.os.render.viewer.shared (color_u32)
use core.os.render.viewer.geometry.matrix as mat
use core.os.render.viewer.geometry.snapping as grid
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.toolkit.gizmo as gizmo

fn session(dict scene) dict { scene.get("vertex_edit",{}) }

fn dragging(dict edit) bool { edit.contains("preview") && is_list(edit.get("preview")) }

fn handle_dragging(dict edit) bool {
   "True for a pointer-held axis handle, rather than a modal G move."
   dragging(edit) && is_list(edit.get("handle_drag",0))
}

fn _point(dict edit,int i) list {
   if i == edit.get("selected") && dragging(edit) { return edit.get("preview") }
   vertices.position(edit,i)
}

fn finish(dict edit, bool cancel) bool {
   if !dragging(edit) { return false }
   if !cancel { vertices.change(edit,int(edit.get("selected")),edit.get("preview")) }
   edit["preview"] = 0
   edit["handle_drag"] = 0
   edit["handles"] = []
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
   def previous=session(scene)
   if int(previous.get("node",-1))!=node || int(previous.get("primitive",-1))!=part {
      if dragging(previous) { finish(previous,true) }
      if cache.get(id).len>0 { cache.get(id)["handles"]=[] }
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
   def prefix = (source.is_memory(src) ? to_str(scene.get("scene_name","Museum")) : str.str_slice(src,0,src.len-ext.len))+".mesh"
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
   def moving=dragging(session(scene))
   gui.begin_disabled(moving)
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
   gui.end_disabled()
   scene["mesh_node"]=node
   scene["mesh_part"]=primitive
   def edit = _configure(scene,node,primitive)
   if edit.len==0 {
      gui.text_colored("Choose a rigid triangle primitive.","text_dim")
      gui.text_colored("Requires uncompressed float positions.","text_dim")
      return st
   }
   def count = int(edit.get("count"))
   def live=dragging(edit)
   def z=gui.scale()
   def wide=gui.remaining_w()>=240.0*z
   gui.text_colored(to_str(count)+" vertices    "+to_str(int(edit.get("corners")/3))+(edit.get("corners")==3 ? " triangle" : " triangles"),"text_dim")
   if !edit.contains("model") { gui.text_colored("Outside active scene","warn") }
   if live {
      def axis=int(edit.get("axis",-1))
      gui.text_colored("Moving vertex · "+(axis>=0 ? ["X","Y","Z"].get(axis,"Free") : "Free"),"accent")
      gui.text_colored(handle_dragging(edit) ? "Release to apply · Esc cancels" : "Enter to apply · Esc cancels","text_dim")
   }
   gui.begin_disabled(live)
   def old = int(edit.get("selected"))
   mut id = int(gui.drag_float("mesh_index","Vertex",float(old),1.0,0.0,float(count-1),0))
   gui.layout_row([0.0,0.0])
   if gui.button("vertex_prev","Previous") { id=(old+count-1)%count }
   if gui.button("vertex_next","Next") { id=(old+1)%count }
   if id!=old && !live { edit["selected"]=int(clamp(id,0,count-1)) edit["handles"]=[] edit["scrub"]=false }
   id=int(edit.get("selected"))
   def xyz = _point(edit,id)
   mut next = [float(xyz[0]),float(xyz[1]),float(xyz[2])]
   gui.end_disabled()
   gui.text_colored("Local position","text_dim")
   mut fine=bool(st.get("gizmo_precise",false))
   mut snap=bool(st.get("gizmo_snap",false))
   ;; Studio's shared viewport toolbar owns the same snap/precision policy
   ;; for object and vertex editing. The standalone legacy inspector
   ;; continues to provide its local controls.
   if !bool(st.get("compact_studio",false)) {
      if wide { gui.layout_row([0.0,0.0]) }
      fine=gui.checkbox("vertex_fine","Precision",fine)
      st["gizmo_precise"]=fine
      snap=gui.checkbox("vertex_snap","Snap",snap)
      st["gizmo_snap"]=snap
      if snap { st["move_grid"]=gui.combo_box("vertex_spacing","Spacing",grid.move_labels,int(st.get("move_grid",2))) }
   }
   def step = snap ? grid.increment(0,int(st.get("move_grid",2))) : fine ? 0.0001 : 0.005
   mut changed = false
   mut a = 0
   gui.begin_disabled(live)
   if wide { gui.layout_row([0.0,0.0,0.0]) }
   for label in ["X","Y","Z"] {
      def value = gui.drag_float("vertex_"+to_str(a),label,float(xyz[a]),step,0.0,0.0,fine ? 5 : 3,0.0,axis_drag)
      if abs(value-float(xyz[a]))>1e-12 {
         next[a] = grid.component(st,0,float(xyz[a]),value)
         changed = true
      }
      a+=1
   }
   if !gui.mouse_down() { edit["scrub"]=false }
   if changed && !live && vertices.change(edit,id,next,!edit.get("scrub",false)) { edit["scrub"]=gui.mouse_down() edit["handles"]=[] }
   def position=vertices.position(edit,id)
   def original=vertices.original(edit,id)
   gui.begin_disabled(abs(float(position[0])-float(original[0]))<=1e-12 &&
      abs(float(position[1])-float(original[1]))<=1e-12 && abs(float(position[2])-float(original[2]))<=1e-12)
   if gui.button("vertex_reset","Reset point",gui.remaining_w()) { vertices.change(edit,id,original) edit["handles"]=[] }
   gui.end_disabled()
   gui.separator()
   gui.layout_row([0.0,0.0])
   gui.begin_disabled(edit.get("undo",[]).len==0)
   if gui.button("vertex_undo","Undo") { vertices.history(edit,false) edit["handles"]=[] }
   gui.end_disabled()
   gui.begin_disabled(edit.get("redo",[]).len==0)
   if gui.button("vertex_redo","Redo") { vertices.history(edit,true) edit["handles"]=[] }
   gui.end_disabled()
   if gui.button("vertex_save","Save mesh copy",gui.remaining_w()) { save(scene) }
   if edit.get("message","").len>0 { gui.text_colored(edit.get("message"),"accent") }
   if edit.get("saved_path","").len>0 && gui.button("vertex_open","Open shaded copy",gui.remaining_w()) {
      st["action"]="open_mesh_copy"
      st["mesh_path"]=edit.get("saved_path")
   }
   if count>256 {
      def first=int(edit.get("first",0))
      gui.text_colored("Visible points   "+to_str(first)+" – "+to_str(min(first+255,count-1)),"text_dim")
      gui.layout_row([0.0,0.0])
      if gui.button("vertex_back","−128") { edit["selected"]=max(0,id-128) edit["handles"]=[] }
      if gui.button("vertex_fwd","+128") { edit["selected"]=min(count-1,id+128) edit["handles"]=[] }
   }
   gui.end_disabled()
   if !live {
      gui.text_colored("Drag a handle or press G","text_dim")
      gui.text_colored("X / Y / Z lock the move axis","text_dim")
      gui.text_colored("Double-click values to type","text_dim")
   }
   gui.text_colored("Save exports one primitive","text_dim")
   st
}

fn _project(list m, f64 w, f64 h, list xyz) list {
   def point = gizmo.project_point(m,w,h,xyz[0],xyz[1],xyz[2])
   is_list(point) ? point : []
}

fn _vertex_handles(list m,f64 w,f64 h,list xyz,list center) list {
   if center.len!=3 || w<=0.0 || h<=0.0 { return [] }
   ;; Differentiate the perspective divide at the vertex. This is the
   ;; projected direction of one LOCAL unit, including its node transform.
   def cw=float(m[5])*float(xyz[0])+float(m[9])*float(xyz[1])+float(m[13])*float(xyz[2])+float(m[17])
   if cw<=0.000001 { return [] }
   def nx=2.0*float(center[0])/w-1.0
   def ny=1.0-2.0*float(center[1])/h
   mut slopes=[]
   mut largest=0.0
   for axis in range(3) {
      def i=axis*4+2
      def wx=float(m[i+3])
      def dx=w*0.5*(float(m[i])-nx*wx)/cw
      def dy=-h*0.5*(float(m[i+1])-ny*wx)/cw
      def length=sqrt(dx*dx+dy*dy)
      slopes=slopes.append([dx,dy,length,wx])
      largest=max(largest,length)
   }
   def size=clamp(48.0*gui.scale(),32.0,64.0)
   mut handles=[]
   for axis in range(3) {
      def s=slopes[axis]
      def length=float(s[2])
      ;; An axis pointing at the camera has no screen direction to drag.
      if length<=max(0.000001,largest*0.04) { continue }
      def ux=float(s[0])/length
      def uy=float(s[1])/length
      def x=float(center[0]), y=float(center[1])
      def span=size*clamp(length/largest,0.65,1.0)
      def ex=x+span*ux
      def ey=y+span*uy
      if ex<0.0 || ex>w || ey<0.0 || ey>h { continue }
      ;; [local axis, origin, tip, unit tangent, units/pixel, clip W, dW/daxis]
      handles=handles.append([axis,x,y,ex,ey,ux,uy,1.0/length,cw,float(s[3])])
   }
   handles
}

fn _draw_handles(list handles,int shadow,int locked) {
   for row in handles {
      def axis=int(row[0])
      if locked>=0 && axis!=locked { continue }
      def x=float(row[1]), y=float(row[2]), ex=float(row[3]), ey=float(row[4])
      def ux=float(row[5]), uy=float(row[6])
      def col=color_u32(gui.theme_axis(axis,1.0))
      def arrow=clamp(8.0*gui.scale(),6.0,12.0)
      gfx.draw_line_2d(x,y,ex,ey,shadow,4.0)
      gfx.draw_line_2d(x,y,ex,ey,col,2.0)
      for sign in [-1.0,1.0] {
         def bx=ex-arrow*ux+sign*arrow*0.5*uy
         def by=ey-arrow*uy-sign*arrow*0.5*ux
         gfx.draw_line_2d(ex,ey,bx,by,shadow,4.0)
         gfx.draw_line_2d(ex,ey,bx,by,col,2.0)
      }
   }
}

fn overlay(dict edit, list vp, f64 w, f64 h,bool show_handles=true) {
   if !edit.contains("model") {
      if edit.contains("handles") { edit["handles"]=[] }
      return
   }
   edit["handles"]=[]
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
   def accent=gui.theme_color_u32("accent",1.0)
   def teal=gui.theme_color_u32("text",1.0)
   def line=gui.theme_color_u32("accent",0.64)
   def shadow=gui.theme_color_u32("bg_canvas",0.96)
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
      if show_handles {
         def handles=_vertex_handles(m,w,h,_point(edit,id),p)
         if !dragging(edit) { edit["handles"]=handles }
         _draw_handles(handles,shadow,dragging(edit) ? int(edit.get("axis",-1)) : -1)
      }
   }
}

fn pick(dict edit, f64 x, f64 y) bool {
   if dragging(edit) { return false }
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
   edit["handles"]=[]
   true
}

fn _begin_move(dict edit,f64 x,f64 y,int axis=-1,list handle=[]) bool {
   if dragging(edit) || !edit.contains("mvp") { return false }
   def xyz=vertices.position(edit,int(edit.get("selected")))
   if xyz.len!=3 { return false }
   def m=edit.get("mvp")
   def p=_project(m,edit.get("width"),edit.get("height"),xyz)
   if p.len!=3 { return false }
   edit["anchor"]=[x,y,p[0],p[1],p[2]]
   edit["inverse"]=mat.mat4_inverse(m)
   edit["axis"]=axis
   edit["handle_drag"]=handle.len>0 ? handle : 0
   edit["preview"]=xyz
   edit["scrub"]=false
   true
}

fn begin_handle(dict edit,f64 x,f64 y) bool {
   "Starts a local-axis move from a rendered vertex handle; motion and finish own its transaction."
   if dragging(edit) { return false }
   def tolerance=clamp(7.0*gui.scale(),6.0,10.0)
   mut best=tolerance*tolerance
   mut list hit=[]
   for row in edit.get("handles",[]) {
      def dx=x-float(row[1]), dy=y-float(row[2])
      def ux=float(row[5]), uy=float(row[6])
      def lx=float(row[3])-float(row[1]), ly=float(row[4])-float(row[2])
      def length=sqrt(lx*lx+ly*ly)
      def t=dx*ux+dy*uy
      ;; The center stays a vertex-selection target, not a handle.
      if t<12.0 { continue }
      def along=clamp(t,12.0,length)
      def ex=dx-along*ux, ey=dy-along*uy
      def d=ex*ex+ey*ey
      if d<best { best=d hit=row }
   }
   hit.len>0 && _begin_move(edit,x,y,int(hit[0]),hit)
}

fn key(dict edit,int k,int mods,f64 x,f64 y) bool {
   if edit.len==0 { return false }
   if dragging(edit) {
      if k==KEY_ESCAPE || k==KEY_ENTER { return finish(edit,k==KEY_ESCAPE) }
      def a=k==KEY_X ? 0 : k==KEY_Y ? 1 : k==KEY_Z ? 2 : -1
      if a>=0 && !handle_dragging(edit) { edit["axis"]=edit.get("axis")==a ? -1 : a }
      return true
   }
   if mods==MOD_CONTROL && (k==KEY_Z || k==KEY_Y) { vertices.history(edit,k==KEY_Y) edit["handles"]=[] return true }
   if mods==(MOD_CONTROL | MOD_SHIFT) && k==KEY_Z { vertices.history(edit,true) edit["handles"]=[] return true }
   if k!=KEY_G || mods!=0 || !edit.contains("mvp") { return false }
   _begin_move(edit,x,y)
   true
}

fn motion(dict edit, f64 x, f64 y, bool fine, bool snap, int spacing) bool {
   if !dragging(edit) { return false }
   def a=edit.get("anchor")
   ;; Displacements have homogeneous w=0. Inverting just the delta avoids
   ;; cancellation when a distant fitted scene has depth close to one.
   def xyz=vertices.position(edit,int(edit.get("selected")))
   if handle_dragging(edit) {
      def row=edit.get("handle_drag")
      def axis=int(row[0])
      def pixels=(x-float(a[0]))*float(row[5])+(y-float(a[1]))*float(row[6])
      def q=pixels*float(row[7])*(fine ? 0.1 : 1.0)
      def cw=float(row[8])
      ;; Invert the perspective divide along the chosen line exactly. A
      ;; cursor beyond the line's vanishing point cannot be unprojected.
      def denom=cw-q*float(row[9])
      if denom<=0.000001 { return true }
      def delta=q*cw/denom
      def value=float(xyz[axis])+delta
      if is_nan(value) || is_inf(value) || abs(value)>3.4e38 { return true }
      mut next=[float(xyz[0]),float(xyz[1]),float(xyz[2])]
      next[axis]=snap && abs(delta)>0.0000001 ? grid.quantize(value,grid.increment(0,spacing)) : value
      edit["preview"]=next
      return true
   }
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
