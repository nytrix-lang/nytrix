;; Run only from the private compositor harness wayland-file-clipboard.py.
use core
use core.common as common
use core.os (file_read,file_write,file_exists,file_remove,file_rename,msleep,now_ms)
use core.os.render.window.platform.linux.wayland as window
use core.os.render.window.consts as event
use core.os.render.window.event as ev
use core.os.render.window.fileuri as uri
use core.os.ffi as ffi

extern "wayland-client" {
   fn pool_new(ptr proxy,i32 op,ptr iface,u32 ver,u32 flags,ptr id,i32 fd,i32 bytes) ptr as "wl_proxy_marshal_flags"
   fn buffer_new(ptr proxy,i32 op,ptr iface,u32 ver,u32 flags,ptr id,i32 offset,i32 w,i32 h,i32 stride,u32 format) ptr as "wl_proxy_marshal_flags"
   fn attach(ptr proxy,i32 op,ptr iface,u32 ver,u32 flags,ptr buf,i32 x,i32 y) ptr as "wl_proxy_marshal_flags"
   fn request(ptr proxy,i32 op,ptr iface,u32 ver,u32 flags) ptr as "wl_proxy_marshal_flags"
}

extern "" {
   fn memfd_create(ptr name,u32 flags) i32
   fn ftruncate(i32 fd,i64 length) i32
   fn close(i32 fd) i32
}

@effects(all)
fn map_window(dict globals,dict win) any {
   ;; A plain wl_shm XRGB buffer maps an actual native surface without
   ;; requiring a GPU or Vulkan presentation extension in the compositor.
   def lib=ffi.dlopen("libwayland-client.so.0",ffi.RTLD_NOW())
   assert(lib,"Wayland client library")
   def pi=ffi.dlsym(lib,"wl_shm_pool_interface")
   def bi=ffi.dlsym(lib,"wl_buffer_interface")
   def fd=memfd_create(cstr("ny-clipboard-fixture"),1)
   assert(fd>=0 && ftruncate(fd,480*300*4)==0,"shared buffer allocation")
   def shm=globals["shm"]
   def pool=pool_new(shm,0,pi,window.get_proxy_version(shm),0,0,fd,480*300*4)
   _=close(fd)
   assert(pool,"shared memory pool")
   def buffer=buffer_new(pool,0,bi,window.get_proxy_version(pool),0,0,0,480,300,480*4,1)
   assert(buffer,"shared buffer")
   _=request(pool,1,0,window.get_proxy_version(pool),1)
   def surface=win["handle"]
   _=attach(surface,1,0,window.get_proxy_version(surface),0,buffer,0,0)
   _=request(surface,6,0,window.get_proxy_version(surface),0)
   buffer
}

fn ack(str path,str content) {
   assert(is_ok(file_write(path+".tmp",content)),"fixture acknowledgement")
   assert(is_ok(file_rename(path+".tmp",path)),"publish fixture acknowledgement")
}

@effects(all)
fn exercise() {
   def str dir=common.env_trim("NY_WL_TEST_CLIENT")
   def str file=common.env_trim("NY_WL_TEST_FILE")
   def str title=common.env_trim("NY_WL_TEST_TITLE")
   assert(dir!="" && file!="" && title!="","private Wayland fixture arguments")
   def display=window.connect_display()
   assert(display,"private Wayland display")
   def globals=window.bootstrap_globals(display)
   assert(is_dict(globals),"Wayland globals")
   mut win=window.create_basic_window(globals,title,480,300)
   assert(is_dict(win),"Wayland window")
   def buffer=map_window(globals,win)
   assert(window.roundtrip(display)>=0,"native shm mapped")
   def str url=uri.encode(file)
   def str large=unwrap(file_read(common.env_trim("NY_WL_TEST_LIST")))
   ack(dir+"/ready","1")
   mut str pending_drag=""
   mut bool expect_large=false, done=false
   mut int presses=0, keys=0, releases=0
   def deadline=now_ms()+180000
   while !done && now_ms()<deadline {
      assert(window.wait_events(display,8)>=0,"native Wayland connection")
      def batch=window.poll_window_events(win)
      win=batch[0]
      def list events=batch[1]
      for e in events {
         def typ=ev.event_type(e)
         if typ==event.EVENT_MOUSE_BUTTON_PRESSED {
            presses+=1
            ack(dir+"/press",to_str(presses))
            if pending_drag!="" {
               def payload=pending_drag
               pending_drag=""
               ack(dir+"/started",to_str(bool(window.start_file_drag(win,payload))))
            }
         } elif typ==event.EVENT_MOUSE_BUTTON_RELEASED {
            releases+=1
            ack(dir+"/release",to_str(releases))
         } elif typ==event.EVENT_MOUSE_POS_CHANGED {
            def at=ev.event_data(e)
            ack(dir+"/pointer",to_str(int(at.get("x",-1)))+" "+to_str(int(at.get("y",-1))))
         } elif typ==event.EVENT_KEY_PRESSED {
            keys+=1
            ack(dir+"/key",to_str(keys))
         } elif typ==event.EVENT_FOCUS_IN { ack(dir+"/focus","in") }
         elif typ==event.EVENT_FOCUS_OUT { ack(dir+"/focus","out") }
         elif typ==event.EVENT_DATA_DROP {
            def d=ev.event_data(e)
            def expected=expect_large ? large : url+"\r\n"
            def paths=uri.parse_list(expected)
            assert(d.get("text","")==expected,"exact URI transfer byte count "+to_str(d.get("text","").len)+"/"+to_str(expected.len))
            assert(d.get("paths",[])==paths && paths.len>0,"exact URI paths")
            assert(unwrap(file_read(paths[0]))=="fixture bytes" &&
               unwrap(file_read(paths[paths.len-1]))=="fixture bytes","drag references actual files")
            expect_large=false
            ack(dir+"/drop",to_str(d.get("text","")))
         } elif typ==event.EVENT_QUIT { panic("compositor connection lost") }
      }
      if file_exists(dir+"/cmd") {
         def cmd=unwrap(file_read(dir+"/cmd"))
         _=file_remove(dir+"/cmd")
         mut str result=""
         if cmd=="set-text" { result=to_str(bool(window.set_clipboard(win,"Nytrix text ü"))) }
         elif cmd=="set-cut" { result=to_str(bool(window.set_clipboard(win,"Nytrix file text",[file],true))) }
         elif cmd=="set-copy" { result=to_str(bool(window.set_clipboard(win,"Nytrix copy text",[file],false))) }
         elif cmd=="get-text" { result=window.get_clipboard(win) }
         elif cmd=="get-files" {
            def offer=window.get_file_clipboard(win)
            result=to_str(offer.get("mime",""))+"\n"+to_str(offer.get("text",""))
         } elif cmd=="try-drag" { result=to_str(bool(window.start_file_drag(win,url+"\r\n"))) }
         elif cmd=="seat" {
            assert(window.roundtrip(display)>=0,"seat synchronization")
            def caps=window.get_seat_capabilities(win)
            result=(caps.get("keyboard",false) ? "k" : "-")+(caps.get("pointer",false) ? "p" : "-")
         }
         elif cmd=="arm" { pending_drag=url+"\r\n" result="armed" }
         elif cmd=="arm-large" { pending_drag=large result="armed" }
         elif cmd=="arm-invalid" { pending_drag="file://remote.invalid/path\r\n" result="armed" }
         elif cmd=="expect-large" { expect_large=true result="ready" }
         elif cmd=="quit" { done=true result="quit" }
         else { panic("unknown fixture command: "+cmd) }
         ack(dir+"/reply",result)
      }
      msleep(8)
   }
   _=request(buffer,0,0,window.get_proxy_version(buffer),1)
   _=window.destroy_basic_window(win)
   _=window.destroy_globals(globals)
   _=window.disconnect_display(display)
   assert(done,"fixture client deadline")
   print("WAYLAND-FILE-CLIPBOARD-CLIENT-OK")
   0
}

exercise()
