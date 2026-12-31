;; A scene owns its edit sessions. A live drag previews a single transaction,
;; separate from the authored buffers, object transforms and pose undo stack.
module core.os.render.viewer.engine.editor.inspect.mesh(catalog, push_face, describe, panel, overlay, pick, key, motion, finish, save, session, dragging, begin_handle, handle_dragging, can, history)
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
use core.os.render.viewer.base.shared (color_u32)
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.geometry.snapping as grid
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.gizmo as gizmo

fn session(dict scene) dict { scene.get("vertex_edit",{}) }

fn dragging(dict edit) bool { edit.contains("preview") && is_list(edit.get("preview")) }

fn handle_dragging(dict edit) bool {
   "True for a pointer-held axis handle, rather than a modal G move."
   dragging(edit) && is_list(edit.get("handle_drag",0))
}

fn _selection(dict edit) list {
   def ids=edit.get("group",[])
   def int id=int(edit.get("selected",0))
   ids.len>1 && ids[0]==id ? ids : [id]
}

fn _move(dict edit,list next,bool begin=true) bool {
   def ids=_selection(edit)
   if ids.len==1 { return vertices.change(edit,ids[0],next,begin) }
   def a=vertices.position(edit,ids[0])
   mut list points=[]
   for i in ids {
      def p=vertices.position(edit,i)
      points=points.append([p[0]+next[0]-a[0],p[1]+next[1]-a[1],p[2]+next[2]-a[2]])
   }
   vertices.transform(edit,ids,points,false,begin)
}

fn _point(dict edit,int i) list {
   if i == edit.get("selected") && dragging(edit) { return edit.get("preview") }
   if dragging(edit) && edit.get("group",[]).len>1 && edit["group"][0]==edit["selected"] && edit["group"].contains(i) {
      def p=vertices.position(edit,i),a=vertices.position(edit,edit["selected"]),b=edit["preview"]
      return [p[0]+b[0]-a[0],p[1]+b[1]-a[1],p[2]+b[2]-a[2]]
   }
   vertices.position(edit,i)
}

fn _pivot(dict edit) list {
   def ids=_selection(edit)
   if ids.len==1 { return _point(edit,ids[0]) }
   mut f64 x=0.0,y=0.0,z=0.0
   for id in ids {
      def p=_point(edit,id)
      x+=p[0] y+=p[1] z+=p[2]
   }
   [x/ids.len,y/ids.len,z/ids.len]
}

fn push_face(dict edit,f64 distance) bool {
   "Move all corners along the selected triangle's local winding normal."
   def ids=_selection(edit)
   if ids.len!=3 || dragging(edit) { return false }
   def a=vertices.position(edit,ids[0]),b=vertices.position(edit,ids[1]),c=vertices.position(edit,ids[2])
   def ux=b[0]-a[0],uy=b[1]-a[1],uz=b[2]-a[2]
   def vx=c[0]-a[0],vy=c[1]-a[1],vz=c[2]-a[2]
   def x=uy*vz-uz*vy,y=uz*vx-ux*vz,z=ux*vy-uy*vx
   def len=sqrt(x*x+y*y+z*z)
   if len<1e-14 { return false }
   def s=distance/len
   _move(edit,[a[0]+x*s,a[1]+y*s,a[2]+z*s])
}

fn finish(dict edit, bool cancel) bool {
   if !dragging(edit) { return false }
   if !cancel { _move(edit,edit.get("preview")) }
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
            edit["authored_model"] = model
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
   def current=cache.get(id)
   if current.contains("authored_model") && (scene.get("parts_moved",false) || current.get("offset_active",false)) {
      ;; Avoid applying another primitive's transform to a shared node.
      mut offset=0
      for p in scene.get("parts",[]) {
         if p.get("node_idx",-1)!=node { continue }
         if current.get("parts",1)>1 && p.get("mat_idx",-1)!=current.get("material",-1) { continue }
         if is_list(offset) || offset== -1 { offset= -1 break }
         def trans=p.get("editor_transform",0)
         offset=is_list(trans) ? trans : -1
      }
      def base=current["authored_model"]
      current["model"]=is_list(offset) ? mat.mat4_mul(offset,base) : base
      current["offset_active"]=is_list(offset)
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

fn _components(dict edit) {
   def old=int(edit.get("component",0))
   def next=gui.tab_strip("mesh_select_mode",["Vertex","Edge","Face"],old,0.0,25.0*gui.scale())
   if next>=0 && old!=next { edit["component"]=next edit["group"]=[] edit["handles"]=[] }
   def ids=_selection(edit)
   if ids.len==1 && next>0 { gui.text_colored(next==1 ? "Pick a wire segment" : "Pick inside a triangle","text_dim") }
   if ids.len<2 { return }
   if ids.len==3 {
      gui.layout_row([0.0,0.0,0.0],3.0*gui.scale())
      def distance=gui.drag_float("mesh_push_distance","Step",float(edit.get("push_distance",0.1)),0.005,0.0001,10000.0,3)
      edit["push_distance"]=distance
      for label in ["Push","Pull"] {
         if gui.button("mesh_normal_"+label,label) {
            edit["message"]=push_face(edit,label=="Pull" ? distance : -distance) ? "" : "Face has no area"
            edit["handles"]=[]
         }
         gui.tooltip("Offset the three shared vertices along the face normal")
      }
   }
   def p=vertices.position(edit,ids[0])
   gui.layout_row([0.0,0.0,0.0],3.0*gui.scale())
   for axis in range(3) {
      if gui.button("mesh_flat_"+to_str(axis),"Align "+["X","Y","Z"][axis]) {
         mut list points=[]
         for id in ids {
            def q=clone(vertices.position(edit,id))
            q[axis]=p[axis]
            points=points.append(q)
         }
         _=vertices.transform(edit,ids,points)
      }
      gui.tooltip("Align selected points to the first vertex on this axis")
   }
}

fn _uv_panel(dict edit,dict scene) {
   if !gui.collapsing_header("mesh_uv","UV editor",true) { return }
   def int id=int(edit.get("selected",0))
   gui.layout_row([0.0,0.0,0.0],3.0*gui.scale())
   for axes in [["XY",0,1],["XZ",0,2],["YZ",1,2]] {
      if gui.button("project_"+axes[0],"Map "+axes[0]) {
         if !vertices.project_uv(edit,axes[1],axes[2]) { edit["message"]="No area on this plane" }
      }
      gui.tooltip("Project the original primitive onto "+axes[0]+" · replaces UV0")
   }
   def pair=vertices.uv(edit,id)
   if pair.len!=2 { gui.text_colored("Pick a plane to create UV0.","text_dim") return }
   def scale=gui.scale()
   def width=min(gui.remaining_w(),215.0*scale)
   def materials=scene.get("mat_records",[])
   def int slot=int(edit.get("material",-1))
   def matrec=slot>=0 && slot<materials.len ? materials[slot] : {}
   def int tex=is_dict(matrec) ? int(matrec.get("base",-1)) : -1
   def rect=tex>0 && gfx.texture_size(tex)[0]>0 ? gui.image("uv_image",tex,width,width) :
   gui.grid_canvas("uv_area","",width,width,width/8.0,4)
   def x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def mouse=gui.mouse_xy(),press=gui.mouse_press_xy()
   def inside=gui.item_hovered() && !gui.any_popup_open()
   def int first=int(edit.get("first",0))
   def int count=min(256,int(edit["count"])-first)
   mut list dots=[]
   mut int closest= -1
   mut f64 best=100.0*scale*scale
   for j in range(count) {
      def point=vertices.uv(edit,first+j)
      def f64 px=x+clamp(point[0],0.0,1.0)*w,py=y+clamp(point[1],0.0,1.0)*h
      dots=dots.append([px,py])
      def f64 dx=px-float(press[0]),dy=py-float(press[1])
      if dx*dx+dy*dy<best { best=dx*dx+dy*dy closest=j+first }
   }
   def col=gui.theme_color_u32("text",0.80)
   def ink=gui.theme_color_u32("bg_canvas",0.90)
   def accent=gui.theme_color_u32("accent",1.0)
   def selection=_selection(edit)
   mut list strokes=[],hi=[],under=[],markers=[]
   for e in edit.get("wires",[]) {
      if e[0]>=count || e[1]>=count { continue }
      def a=dots[e[0]],b=dots[e[1]]
      def selected=selection.contains(first+e[0]) && selection.contains(first+e[1])
      under=under.append([a[0],a[1],b[0],b[1],ink,(selected ? 4.0 : 2.4)*scale])
      if selected { hi=hi.append([a[0],a[1],b[0],b[1],accent,2.3*scale]) }
      else { strokes=strokes.append([a[0],a[1],b[0],b[1],col,1.0*scale]) }
   }
   gui.paint_lines(under)
   gui.paint_lines(strokes)
   gui.paint_lines(hi)
   for j in range(count) {
      def p=dots[j]
      def selected=selection.contains(first+j)
      def radius=(selected ? 3.8 : 1.5)*scale
      def px=clamp(p[0],x+radius,x+w-radius),py=clamp(p[1],y+radius,y+h-radius)
      markers=markers.append([px-radius,py,px+radius,py,ink,2.0*radius])
      markers=markers.append([px-radius+scale,py,px+radius-scale,py,selected ? accent : col,2.0*(radius-scale)])
   }
   gui.paint_lines(markers)
   if !gui.mouse_down() { edit["uv_drag"]=false edit["uv_scrub"]=false }
   elif inside && edit.get("uv_press",-1)!=gui.mouse_press_seq() {
      edit["uv_press"]=gui.mouse_press_seq()
      if closest>=0 && press[0]>=x && press[0]<=x+w && press[1]>=y && press[1]<=y+h {
         edit["selected"]=closest edit["group"]=[] edit["handles"]=[] edit["uv_drag"]=true
      }
   }
   gui.layout_row([0.0,0.0])
   mut f64 u=gui.drag_float("mesh_u","U",float(pair[0]),0.002,0.0,0.0,4)
   mut f64 v=gui.drag_float("mesh_v","V",float(pair[1]),0.002,0.0,0.0,4)
   if edit.get("uv_drag",false) && id==edit["selected"] && (abs(mouse[0]-press[0])>1.0 || abs(mouse[1]-press[1])>1.0) {
      u=clamp((float(mouse[0])-x)/w,0.0,1.0)
      v=clamp((float(mouse[1])-y)/h,0.0,1.0)
   }
   if (abs(u-pair[0])>1e-8 || abs(v-pair[1])>1e-8) && vertices.transform(edit,[id],[[u,v]],true,!edit.get("uv_scrub",false)) {
      edit["uv_scrub"]=gui.mouse_down()
   }
   gui.layout_row([0.0,0.0,0.0])
   for mode in ["Flip U","Flip V","90°"] {
      if gui.button("uv_"+mode,mode) {
         def ids=_selection(edit)
         mut list points=[]
         for i in ids {
            def q=vertices.uv(edit,i)
            points=points.append(mode=="Flip U" ? [1.0-q[0],q[1]] : mode=="Flip V" ? [q[0],1.0-q[1]] : [1.0-q[1],q[0]])
         }
         _=vertices.transform(edit,ids,points,true)
      }
      gui.tooltip("Transform selection about the UV tile centre")
   }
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
   _components(edit)
   def old = int(edit.get("selected"))
   mut id = int(gui.drag_float("mesh_index","Vertex",float(old),1.0,0.0,float(count-1),0))
   gui.layout_row([0.0,0.0])
   if gui.button("vertex_prev","Previous") { id=(old+count-1)%count }
   if gui.button("vertex_next","Next") { id=(old+1)%count }
   if id!=old && !live { edit["group"]=[] edit["selected"]=int(clamp(id,0,count-1)) edit["handles"]=[] edit["scrub"]=false }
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
   if changed && !live && _move(edit,next,!edit.get("scrub",false)) { edit["scrub"]=gui.mouse_down() edit["handles"]=[] }
   def position=vertices.position(edit,id)
   def original=vertices.original(edit,id)
   gui.begin_disabled(abs(float(position[0])-float(original[0]))<=1e-12 &&
      abs(float(position[1])-float(original[1]))<=1e-12 && abs(float(position[2])-float(original[2]))<=1e-12)
   if gui.button("vertex_reset","Reset anchor",gui.remaining_w()) { _move(edit,original) edit["handles"]=[] }
   gui.end_disabled()
   gui.separator()
   gui.layout_row([0.0,0.0])
   gui.begin_disabled(!can(edit,false))
   if gui.button("vertex_undo","Undo") { _=history(edit,false) }
   gui.end_disabled()
   gui.begin_disabled(!can(edit,true))
   if gui.button("vertex_redo","Redo") { _=history(edit,true) }
   gui.end_disabled()
   _uv_panel(edit,scene)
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
      if gui.button("vertex_back","−128") { edit["group"]=[] edit["edge_page"]= -1 edit["selected"]=max(0,id-128) edit["handles"]=[] }
      if gui.button("vertex_fwd","+128") { edit["group"]=[] edit["edge_page"]= -1 edit["selected"]=min(count-1,id+128) edit["handles"]=[] }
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
   ;; Preserve the visible neighbourhood when a face near a page boundary
   ;; is picked. Recentring on its first corner could hide its other two.
   def prev=int(edit.get("edge_page",-1))
   def start=prev>=0 && id>=prev && id<prev+256 ? prev : int(max(0,min(id-id%128-64,count-256)))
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
      edit["wires"]=[]
      edit["seen_edges"]={}
      edit["edge_page"]=start
      edit["edge_cursor"]=0
   }
   mut edges=edit.get("edges")
   i=int(edit.get("edge_cursor"))
   def limit=int(min(edit.get("corners"),i+1536))
   def old_size=edges.len
   while i<limit && edges.len<3072 {
      def a=vertices.index_at(edit,i)
      def b=vertices.index_at(edit,i+1)
      def c=vertices.index_at(edit,i+2)
      if a>=start && b>=start && c>=start && a<end && b<end && c<end {
         edges=edges.append([a-start,b-start]).append([b-start,c-start]).append([c-start,a-start])
      }
      i+=3
   }
   ;; Picking uses oriented triangles. Render each common edge just once
   ;; so the wire opacity and the UV chart agree across adjacent faces.
   mut wires=edit["wires"]
   if edges.len>old_size {
      def seen=edit["seen_edges"]
      mut int e=old_size
      while e<edges.len {
         def edge=edges[e]
         def key=to_str(min(edge[0],edge[1])*256+max(edge[0],edge[1]))
         if !seen.contains(key) { seen[key]=true wires=wires.append(edge) }
         e+=1
      }
      edit["wires"]=wires
   }
   edit["edges"]=edges
   edit["edge_cursor"]=i
   def ids=_selection(edit)
   for edge in wires {
      def a=points[edge[0]]
      def b=points[edge[1]]
      if a.len==3 && b.len==3 { def chosen=ids.contains(edge[0]+start) && ids.contains(edge[1]+start)
         if chosen { gfx.draw_line_2d(a[0],a[1],b[0],b[1],shadow,5.0) }
         gfx.draw_line_2d(a[0],a[1],b[0],b[1],chosen ? accent : line,chosen ? 3.0 : 1.3) }
   }
   i=start
   for p in points {
      if p.len==3 && (i!=id || ids.len>1) {
         gfx.draw_circle(p[0],p[1],ids.contains(i) ? 5.2 : 3.7,shadow,8)
         gfx.draw_circle(p[0],p[1],ids.contains(i) ? 3.8 : 2.2,ids.contains(i) ? accent : teal,8)
      }
      i+=1
   }
   def center=_pivot(edit)
   def p=_project(m,w,h,center)
   if ids.len==3 {
      def a=points.get(ids[0]-start,[]),b=points.get(ids[1]-start,[]),c=points.get(ids[2]-start,[])
      if a.len==3 && b.len==3 && c.len==3 {
         def tint=gui.theme_color_u32("accent",0.24)
         gui.paint_triangles([a[0],a[1],tint,b[0],b[1],tint,c[0],c[1],tint])
      }
   }
   if p.len==3 {
      gfx.draw_circle(p[0],p[1],7.0,shadow,16)
      gfx.draw_circle(p[0],p[1],5.0,accent,16)
      if show_handles {
         def handles=_vertex_handles(m,w,h,center,p)
         if !dragging(edit) { edit["handles"]=handles }
         _draw_handles(handles,shadow,dragging(edit) ? int(edit.get("axis",-1)) : -1)
      }
   }
}

fn pick(dict edit, f64 x, f64 y) bool {
   if dragging(edit) { return false }
   def int mode=int(edit.get("component",0))
   if mode>0 {
      def list points=edit.get("screen",[]),edges=edit.get("edges",[])
      def int first=int(edit.get("first",0))
      mut f64 best=81.0,depth=1e30
      mut list picked=[]
      for k in range(edges.len) {
         if mode==2 && (k%3!=0 || k+2>=edges.len) { continue }
         def a=edges[k][0],b=edges[k][1]
         def p=points[a],q=points[b]
         if p.len!=3 || q.len!=3 { continue }
         def f64 dx=q[0]-p[0],dy=q[1]-p[1],rx=x-p[0],ry=y-p[1]
         if mode==1 {
            def t=clamp((rx*dx+ry*dy)/max(1e-10,dx*dx+dy*dy),0.0,1.0)
            def d=(dx*t-rx)*(dx*t-rx)+(dy*t-ry)*(dy*t-ry)
            def z=p[2]+t*(q[2]-p[2])
            if d<best || (d==best && z<depth) { best=d depth=z picked=[a+first,b+first] }
         } else {
            def c=edges[k+1][1],r=points[c]
            if r.len!=3 { continue }
            def f64 ux=r[0]-p[0],uy=r[1]-p[1],area=dx*uy-dy*ux
            if abs(area)<1e-8 { continue }
            def f64 s=(rx*uy-ry*ux)/area,t=(dx*ry-dy*rx)/area
            def z=p[2]+s*(q[2]-p[2])+t*(r[2]-p[2])
            if s>=0.0 && t>=0.0 && s+t<=1.0 && z<depth { depth=z picked=[a+first,b+first,c+first] }
         }
      }
      if picked.len==0 { return false }
      edit["selected"]=picked[0] edit["group"]=picked edit["handles"]=[] edit["scrub"]=false
      return true
   }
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
   edit["group"]=[]
   edit["selected"]=hit
   edit["handles"]=[]
   true
}

fn _begin_move(dict edit,f64 x,f64 y,int axis=-1,list handle=[]) bool {
   if dragging(edit) || !edit.contains("mvp") { return false }
   def xyz=vertices.position(edit,int(edit.get("selected")))
   if xyz.len!=3 { return false }
   def m=edit.get("mvp")
   def pivot=_pivot(edit)
   edit["pivot"]=pivot
   def p=_project(m,edit.get("width"),edit.get("height"),pivot)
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

fn can(dict edit,bool redo) bool { !dragging(edit) && edit.get(redo ? "redo" : "undo",[]).len>0 }

fn history(dict edit,bool redo) bool {
   "Step through this mesh's own edits, as Ctrl+Z does while modelling."
   if !can(edit,redo) { return false }
   vertices.history(edit,redo)
   edit["handles"]=[]
   true
}

fn key(dict edit,int k,int mods,f64 x,f64 y) bool {
   if edit.len==0 { return false }
   if dragging(edit) {
      if k==KEY_ESCAPE || k==KEY_ENTER { return finish(edit,k==KEY_ESCAPE) }
      def a=k==KEY_X ? 0 : k==KEY_Y ? 1 : k==KEY_Z ? 2 : -1
      if a>=0 && !handle_dragging(edit) { edit["axis"]=edit.get("axis")==a ? -1 : a }
      return true
   }
   if mods==0 && (k==KEY_1 || k==KEY_2 || k==KEY_3) {
      edit["component"]=k==KEY_1 ? 0 : (k==KEY_2 ? 1 : 2)
      edit["group"]=[] edit["handles"]=[]
      return true
   }
   if mods==MOD_CONTROL && (k==KEY_Z || k==KEY_Y) { _=history(edit,k==KEY_Y) return true }
   if mods==(MOD_CONTROL | MOD_SHIFT) && k==KEY_Z { _=history(edit,true) return true }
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
   def center=edit.get("pivot",xyz)
   def depth=float(m[5])*float(center[0])+float(m[9])*float(center[1])+float(m[13])*float(center[2])+float(m[17])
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
