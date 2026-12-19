;; A public window-facade drag source. A real seat press starts the
;; gesture; crossing the window edge hands it to the native backend.
use core
use core.common as common
use core.os (file_read,file_write,file_exists,file_rename,msleep,now_ms)
use core.os.render.window as window
use core.os.render.window.platform as platform
use core.os.render.window.platform.state as ps
use core.os.render.window.platform.linux.wayland as wl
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
fn map_wayland(any win) any {
   def globals=ps._get_platform_dict("platform",{}).get("wayland_globals",{})
   def lib=ffi.dlopen("libwayland-client.so.0",ffi.RTLD_NOW())
   assert(lib,"Wayland client library")
   def pi=ffi.dlsym(lib,"wl_shm_pool_interface")
   def bi=ffi.dlsym(lib,"wl_buffer_interface")
   def fd=memfd_create(cstr("external-drag-fixture"),1)
   assert(fd>=0 && ftruncate(fd,480*300*4)==0,"shared buffer allocation")
   def shm=globals["shm"]
   def pool=pool_new(shm,0,pi,wl.get_proxy_version(shm),0,0,fd,480*300*4)
   _=close(fd)
   assert(pool,"shared memory pool")
   def buffer=buffer_new(pool,0,bi,wl.get_proxy_version(pool),0,0,0,480,300,480*4,1)
   assert(buffer,"shared buffer")
   _=request(pool,1,0,wl.get_proxy_version(pool),1)
   def surface=window.id(win)
   _=attach(surface,1,0,wl.get_proxy_version(surface),0,buffer,0,0)
   _=request(surface,6,0,wl.get_proxy_version(surface),0)
   assert(wl.roundtrip(platform.get_wayland_display())>=0,"mapped Wayland surface")
   buffer
}

fn ack(str path,str content) {
   assert(is_ok(file_write(path+".tmp",content)),"fixture acknowledgement")
   assert(is_ok(file_rename(path+".tmp",path)),"publish fixture acknowledgement")
}

@effects(all)
fn exercise() {
   def str dir=common.env_trim("NY_EXTERNAL_DRAG_DIR")
   def str payload=unwrap(file_read(dir+"/uris"))
   def str backend=common.env_trim("NY_UI_BACKEND")
   assert(dir!="" && (backend=="x11" || backend=="wayland"),"private backend fixture")
   window.window_hint(window.CLIENT_API,window.NO_API)
   def win=window.open_window("Ny external drag source",40,80,480,300,window.WINDOW_ALLOW_DND)
   assert(win && window.backend()==backend,"native public window")
   mut buffer=0
   if backend=="wayland" { buffer=map_wayland(win) }
   ack(dir+"/ready",to_str(window.id(win)))
   mut bool held=false,started=false
   def app_poll=common.env_truthy("NY_EXTERNAL_DRAG_APP_POLL")
   def deadline=now_ms()+60000
   while !file_exists(dir+"/quit") && now_ms()<deadline {
      if !app_poll { window.poll_events() }
      mut any e=window.check_event(win)
      while !is_nil(e) && !(is_int(e) && int(e)==0) {
         def typ=window.event_type(e)
         def d=window.event_data(e)
         if typ==window.EVENT_MOUSE_POS_CHANGED && !held && !started {
            ack(dir+"/pointer","1")
         }
         if typ==window.EVENT_MOUSE_BUTTON_PRESSED && int(d.get("button",-1))==0 {
            held=true
            ack(dir+"/press","1")
         } elif typ==window.EVENT_MOUSE_BUTTON_RELEASED && int(d.get("button",-1))==0 {
            held=false
            ack(dir+"/release","1")
         }
         if held && !started {
            def size=window.size(win)
            def x=float(d.get("x",0)),y=float(d.get("y",0))
            def outside=typ==window.EVENT_MOUSE_LEAVE ||
               (typ==window.EVENT_MOUSE_POS_CHANGED && (x<0.0 || y<0.0 || x>=float(size[0]) || y>=float(size[1])))
            if outside {
               if backend=="x11" && typ==window.EVENT_MOUSE_LEAVE {
                  assert(is_dict(d) && d.get("left_down",false),"native held-button leave carries drag handoff data")
               }
               print("outside handoff",typ,x,y,window.mouse_down(win,0))
               assert(window.mouse_down(win,0),"native held-button state at handoff")
               started=window.start_file_drag(win,payload)
               ack(dir+"/started",to_str(started))
               if started { held=false }
            }
         }
         e=window.check_event(win)
      }
      if app_poll {
         ;; A real Manager frame updates the same native window record with
         ;; direct-save hit areas and live pointer samples between polls.
         _=window.set_direct_save_targets(win,[])
         _=window.cursor_pos(win)
         _=window.mouse_down(win,0)
      }
      msleep(8)
   }
   ;; The compositor consumes the physical release during native DnD. Its
   ;; completion must restore the source's local button state, otherwise a
   ;; Manager gesture remains armed when it next receives pointer input.
   def settle=now_ms()+2000
   while started && window.mouse_down(win,0) && now_ms()<settle {
      window.poll_events()
      while true {
         def pending=window.check_event(win)
         if is_nil(pending) || (is_int(pending) && int(pending)==0) { break }
      }
      msleep(8)
   }
   assert(!window.mouse_down(win,0),"primary button released after native DnD completion")
   if buffer { _=request(buffer,0,0,wl.get_proxy_version(buffer),1) }
   _=window.close(win)
   assert(file_exists(dir+"/quit") && started,"source started native drag and completed test")
   print("EXTERNAL-FILE-DRAG-SOURCE-OK")
   0
}
exercise()
