;; Retained frames for small apps with explicitly enumerated visual state.
;; The renderer's reuse controller owns swapchain epoch/image validation.
module core.os.render.viewer.base.host.cache(create,prepare,present,drawn,enabled,frames)
use core
use core.os.render as gfx
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.viewer.base.host.reuse as reuse

fn enabled() bool {
   profile.env_toggle_cached("NY_UI_APP_FAST_DRAW",true) &&
   profile.env_toggle_cached("NY_UI_GUI_IDLE_REUSE",true) &&
   !profile.env_truthy_cached("NY_UI_DISABLE_GUI_IDLE_REUSE")
}

fn create() dict {
   {"reuse":reuse.make(),"opts":{"gui_frame":true,"revision":0,"win_w":0,"win_h":0},
      "signature":[],"frames":0}
}

fn frames(dict state) int { int(state.get("frames",0)) }

fn _same(list a,list b) bool {
   if a.len!=b.len { return false }
   mut i=0
   while i<a.len {
      if a.get(i)!=b.get(i) { return false }
      i+=1
   }
   true
}

fn prepare(dict state,int w,int h,list signature,bool busy=false,bool capture=false) {
   def opts=state.get("opts")
   if !_same(state.get("signature",[]),signature) {
      opts["revision"]=int(opts.get("revision",0))+1
      state["signature"]=signature
   }
   opts["win_w"]=w opts["win_h"]=h
   opts["enabled"]=enabled()
   opts["dynamic_active"]=busy
   ;; A requested readback must take the ordinary draw route. A diagnostic
   ;; for one specific frame does not disable reuse for an entire benchmark.
   def capture_frame=profile.env_int_cached("NY_UI_FRAME_LOG_CAPTURE_FRAME",30,1,1000000)
   def diagnostic=profile.env_truthy_cached("NY_UI_FRAME_LOG") &&
   profile.env_trim_cached("NY_UI_FRAME_LOG_CAPTURE")!="" && frames(state)+1==capture_frame
   opts["capture_active"]=capture || diagnostic ||
   (profile.env_truthy_cached("NYTRIX_UI_REPLAY") &&
      profile.env_lower_cached("NYTRIX_UI_REPLAY_HASH")!="0")
}

fn present(dict state,any clear_color,any redraw) bool {
   gfx.set_clear_color(clear_color)
   if !enabled() || gfx.get_active_backend()!=int(gfx.BACKEND_VK) { return false }
   if !reuse.try_present(state.get("reuse"),state.get("opts"),redraw) { return false }
   state["frames"]=frames(state)+1
   true
}

fn drawn(dict state) {
   if enabled() && gfx.get_active_backend()==int(gfx.BACKEND_VK) {
      reuse.note_full_draw(state.get("reuse"),state.get("opts"))
   }
   state["frames"]=frames(state)+1
}
