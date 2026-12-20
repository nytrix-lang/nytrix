;; Independent GTK3 receiver for the private external file drag regression.
;; GTK negotiates the real X11 or Wayland offer; no Ny window/drag backend
;; is used here. Always finish with delete=false, even for MOVE offers.
use core
use core.os (args,exit,file_append,file_read,file_write,file_rename)
use core.str as str
use core.encoding as encoding
use core.math.parse.data.json (json_encode)

#link "libgtk-3.so.0"
#link "libgdk-3.so.0"
#link "libgobject-2.0.so.0"
#link "libglib-2.0.so.0"
extern "gtk-3" {
   fn gtk_init_check(ptr argc,ptr argv) i32
   fn gtk_window_new(i32 kind) ptr
   fn gtk_window_set_title(ptr window,ptr title)
   fn gtk_window_set_default_size(ptr window,i32 w,i32 h)
   fn gtk_window_move(ptr window,i32 x,i32 y)
   fn gtk_label_new(ptr text) ptr
   fn gtk_container_add(ptr container,ptr widget)
   fn gtk_drag_dest_set(ptr widget,u32 flags,ptr targets,i32 count,u32 actions)
   fn gtk_target_list_new(ptr targets,u32 count) ptr
   fn gtk_target_list_add(ptr targets,ptr atom,u32 flags,u32 info)
   fn gtk_target_list_unref(ptr targets)
   fn gtk_drag_dest_set_target_list(ptr widget,ptr targets)
   fn gtk_drag_get_data(ptr widget,ptr context,ptr target,u32 time)
   fn gtk_drag_finish(ptr context,i32 success,i32 delete_source,u32 time)
   fn gtk_selection_data_get_data(ptr data) ptr
   fn gtk_selection_data_get_data_type(ptr data) ptr
   fn gtk_selection_data_get_length(ptr data) i32
   fn gtk_selection_data_get_format(ptr data) i32
   fn gtk_selection_data_get_uris(ptr data) ptr
   fn gtk_widget_show_all(ptr widget)
   fn gtk_main()
   fn gtk_main_quit()
}

extern "gdk-3" {
   fn gdk_display_get_default() ptr
   fn gdk_atom_intern(ptr name,i32 only_if_exists) ptr
   fn gdk_atom_name(ptr atom) ptr
   fn gdk_drag_context_list_targets(ptr context) ptr
   fn gdk_drag_context_get_actions(ptr context) u32
   fn gdk_drag_context_get_suggested_action(ptr context) u32
   fn gdk_drag_context_get_selected_action(ptr context) u32
   fn gdk_drag_status(ptr context,u32 action,u32 time)
}

extern "gobject-2.0" {
   fn g_signal_connect_data(ptr instance,ptr signal,ptr callback,ptr user_data,ptr destroy_data,u32 flags) u64
   fn g_type_name_from_instance(ptr instance) ptr
}

extern "glib-2.0" {
   fn g_free(ptr memory)
   fn g_strfreev(ptr vector)
   fn g_getenv(ptr name) ptr
   fn g_mkdir_with_parents(ptr name,i32 mode) i32
   fn g_filename_from_uri(ptr uri,ptr hostname_out,ptr error_out) ptr
   fn g_file_set_contents(ptr filename,ptr contents,i64 length,ptr error_out) i32
}

def int COPY=2
def int MOVE=4
def int DEST_HIGHLIGHT=2
def int DEST_ALL=7
mut str output=""
mut str mode="copy"
mut ptr uri_atom=0
mut bool dropped=false
mut bool metadata_requested=false
mut bool metadata_ready=false

fn atom_name(ptr atom) str {
   if !atom { return "" }
   def ptr name=gdk_atom_name(atom)
   if !name { return "" }
   def str value=str.cstr_to_str(name)
   g_free(name)
   value
}

;; gdk_drag_context_list_targets returns a borrowed GList; its nodes and
;; atoms remain owned by GDK. gdk_atom_name returns an allocated string.
fn targets(ptr context) list {
   mut list values=[]
   mut ptr node=gdk_drag_context_list_targets(context)
   while node {
      values=values.append(atom_name(ptr_add(load64_h(node,0),0)))
      node=ptr_add(load64_h(node,8),0)
   }
   values
}

fn record(str event,ptr context=0,dict fields={}) {
   mut dict data=dict(16)
   data["event"]=event
   for k in dict_keys(fields) { data[k]=fields[k] }
   if context {
      data["targets"]=targets(context)
      data["actions"]=int(gdk_drag_context_get_actions(context))
      data["suggested"]=int(gdk_drag_context_get_suggested_action(context))
      data["selected"]=int(gdk_drag_context_get_selected_action(context))
   }
   def str line=json_encode(data)
   assert(is_ok(file_append(output+"/events.jsonl",line+"\n")),"append receiver event")
   print(line)
}

fn reset_drag() {
   dropped=false metadata_requested=false metadata_ready=false
}

fn motion(ptr widget,ptr context,i32 x,i32 y,u32 timestamp,ptr user_data) i32 {
   record("motion",context,{"x":int(x),"y":int(y),"time":int(timestamp)})
   def int actions=int(gdk_drag_context_get_actions(context))
   if mode=="move-only" {
      def bool allowed=(actions&MOVE)!=0
      gdk_drag_status(context,allowed ? MOVE : 0,timestamp)
      if !allowed { record("move-rejected",context,{"time":int(timestamp)}) }
      return 1
   }
   if mode=="metadata" {
      if !metadata_requested {
         metadata_requested=true
         gtk_drag_get_data(widget,context,uri_atom,timestamp)
      }
      gdk_drag_status(context,metadata_ready ? COPY : 0,timestamp)
      if metadata_ready { record("copy-accepted",context,{"time":int(timestamp)}) }
      return 1
   }
   if (actions&COPY)!=0 {
      gdk_drag_status(context,COPY,timestamp)
      record("copy-accepted",context,{"time":int(timestamp)})
   }
   0
}

fn leave(ptr widget,ptr context,u32 timestamp,ptr user_data) {
   record("leave",context,{"time":int(timestamp)})
   if !dropped { metadata_requested=false metadata_ready=false }
}

fn drop(ptr widget,ptr context,i32 x,i32 y,u32 timestamp,ptr user_data) i32 {
   dropped=true
   record("drop",context,{"x":int(x),"y":int(y),"time":int(timestamp)})
   if mode=="metadata" {
      gtk_drag_get_data(widget,context,uri_atom,timestamp)
      return 1
   }
   0
}

fn selection_uris(ptr data) list {
   def ptr vector=gtk_selection_data_get_uris(data)
   mut list values=[]
   if !vector { return values }
   mut int i=0
   while true {
      def ptr uri=ptr_add(load64_h(vector,8*i),0)
      if !uri { break }
      values=values.append(str.cstr_to_str(uri))
      i+=1
   }
   g_strfreev(vector)
   values
}

;; GLib's own URI decoder is independent of the source's percent encoding.
;; Accept only local file URIs, as the original GTK receiver did.
fn local_path(str uri) str {
   def ptr host=zalloc(8)
   def ptr name=g_filename_from_uri(cstr(uri),host,0)
   def ptr hostname=ptr_add(load64_h(host),0)
   def str authority=hostname ? str.cstr_to_str(hostname) : ""
   def str path=name && (authority=="" || authority=="localhost") ? str.cstr_to_str(name) : ""
   if hostname { g_free(hostname) }
   if name { g_free(name) }
   free(host)
   path
}

fn receive(ptr widget,ptr context,i32 x,i32 y,ptr data,u32 info,u32 timestamp,ptr user_data) {
   def ptr raw=gtk_selection_data_get_data(data)
   def int length=int(gtk_selection_data_get_length(data))
   def str mime=atom_name(gtk_selection_data_get_data_type(data))
   def list uris=selection_uris(data)
   record(dropped ? "data" : "metadata",context,{"mime":mime,"length":length,
         "format":int(gtk_selection_data_get_format(data)),"uris":uris,"time":int(timestamp)})
   if !dropped && mode=="metadata" {
      metadata_ready=uris.len>0
      gdk_drag_status(context,metadata_ready ? COPY : 0,timestamp)
      if metadata_ready { record("copy-accepted",context,{"time":int(timestamp)}) }
      return
   }
   mut list files=[]
   for uri in uris {
      def str path=local_path(to_str(uri))
      if path=="" {
         gtk_drag_finish(context,0,0,timestamp)
         reset_drag()
         panic("Invalid local file URI: "+to_str(uri))
      }
      def content=file_read(path)
      if !is_ok(content) {
         gtk_drag_finish(context,0,0,timestamp)
         reset_drag()
         panic("Cannot read received file: "+path)
      }
      def str bytes=unwrap(content)
      def str hex=encoding.hex_encode(ptr_add(bytes,0),bytes.len)
      assert(hex.len==2*bytes.len,"complete file hex")
      files=files.append({"path":path,"bytes":hex})
   }
   ;; Use the selection's explicit byte length, not strlen. A GDK payload
   ;; may contain a trailing NUL or other bytes; the regression checks it.
   def int n=raw && length>0 ? length : 0
   assert(g_file_set_contents(cstr(output+"/payload"),n>0 ? raw : cstr(""),n,0)!=0,"write MIME payload")
   def str result=json_encode({"mime":mime,"uris":uris,"files":files,
         "actions":int(gdk_drag_context_get_actions(context)),"selected":int(gdk_drag_context_get_selected_action(context))})
   assert(is_ok(file_write(output+"/result.tmp",result)),"write receiver result")
   assert(is_ok(file_rename(output+"/result.tmp",output+"/result.json")),"publish receiver result")
   gtk_drag_finish(context,files.len>0 ? 1 : 0,0,timestamp)
   reset_drag()
}

fn destroy(ptr widget,ptr user_data) { gtk_main_quit() }

fn usage() {
   print("usage: external-file-drag-receiver --out DIR [--mode copy|move-only|metadata] [--title TITLE]")
}

fn cli_error(str message) {
   usage()
   eprint(message)
   exit(2)
}

@effects(all)
fn run_receiver() {
   def list cli=args()
   mut str title="Independent GTK File Receiver"
   mut int i=1
   while i<cli.len {
      def str arg=to_str(cli[i])
      if arg=="--help" || arg=="-h" { usage() return }
      mut str option=arg,value=""
      def int eq=str.find(arg,"=")
      if eq>=0 {
         option=str.str_slice(arg,0,eq)
         value=str.str_slice(arg,eq+1,arg.len)
      } else {
         if i+1>=cli.len { cli_error("Missing value: "+option) }
         i+=1
         value=to_str(cli[i])
      }
      if option=="--out" { output=value }
      elif option=="--mode" { mode=value }
      elif option=="--title" { title=value }
      else { cli_error("Unknown argument: "+option) }
      i+=1
   }
   if output=="" { cli_error("--out is required") }
   if !["copy","move-only","metadata"].contains(mode) { cli_error("Invalid mode: "+mode) }
   assert(g_mkdir_with_parents(cstr(output),493)==0,"create output directory")
   assert(gtk_init_check(0,0)!=0,"GTK display unavailable")
   def ptr window=gtk_window_new(0)
   assert(window,"GTK receiver window")
   gtk_window_set_title(window,cstr(title))
   gtk_window_set_default_size(window,360,320)
   gtk_window_move(window,740,100)
   gtk_container_add(window,gtk_label_new(cstr("Drop files here ("+mode+")")))
   uri_atom=gdk_atom_intern(cstr("text/uri-list"),0)
   assert(uri_atom,"URI target atom")
   gtk_drag_dest_set(window,mode=="copy" ? DEST_ALL : DEST_HIGHLIGHT,0,0,mode=="move-only" ? MOVE : COPY)
   def ptr target_list=gtk_target_list_new(0,0)
   assert(target_list,"GTK target list")
   gtk_target_list_add(target_list,uri_atom,0,1)
   gtk_drag_dest_set_target_list(window,target_list)
   gtk_target_list_unref(target_list)
   ;; Use the native callback memory ABI (also exercised by the sigaction
   ;; probe). The foreign fnptr argument path can carry a Ny callable token,
   ;; which GTK cannot call as a C address. Each direct symbol store exports
   ;; its native address; GTK copies that address when connecting a signal.
   def ptr callback=zalloc(8)
   assert(callback,"callback address slot")
   store64_h(callback,motion)
   assert(g_signal_connect_data(window,cstr("drag-motion"),ptr_add(load64_h(callback),0),0,0,0)!=0,"motion signal")
   store64_h(callback,leave)
   assert(g_signal_connect_data(window,cstr("drag-leave"),ptr_add(load64_h(callback),0),0,0,0)!=0,"leave signal")
   store64_h(callback,drop)
   assert(g_signal_connect_data(window,cstr("drag-drop"),ptr_add(load64_h(callback),0),0,0,0)!=0,"drop signal")
   store64_h(callback,receive)
   assert(g_signal_connect_data(window,cstr("drag-data-received"),ptr_add(load64_h(callback),0),0,0,0)!=0,"receive signal")
   store64_h(callback,destroy)
   assert(g_signal_connect_data(window,cstr("destroy"),ptr_add(load64_h(callback),0),0,0,0)!=0,"destroy signal")
   free(callback)
   gtk_widget_show_all(window)
   def ptr display=gdk_display_get_default()
   def ptr backend=g_type_name_from_instance(display)
   mut ptr env=g_getenv(cstr("WAYLAND_DISPLAY"))
   if !env { env=g_getenv(cstr("DISPLAY")) }
   record("ready",0,{"backend":str.cstr_to_str(backend),"display":env ? str.cstr_to_str(env) : nil})
   assert(is_ok(file_write(output+"/ready","")),"ready marker")
   gtk_main()
}

run_receiver()
