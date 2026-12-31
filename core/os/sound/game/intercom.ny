;; Explicit push-to-talk input and bounded spatial playback.
module core.os.sound.game.intercom(capture,silence,playback,close)
use core
use core.os.sound.backend.alsa as alsa
use core.os.sound.backend as audio
use core.os.sound.source as source
use core.os.net.presence as presence

fn silence(dict state) {
   if state.get("input",0) { alsa.input_close(state["input"]) state["input"]=0 }
   if state.get("buffer",0) { free(state["buffer"]) state["buffer"]=0 }
   state["samples"]=0 state["blocked"]=false
}

fn capture(dict state,dict room,bool held) int {
   if !held || room.get("remote",[]).len==0 {
      if state.get("input",0) || state.get("blocked",false) { silence(state) }
      return 0
   }
   if state.get("blocked",false) { return 0 }
   if !state.get("input",0) {
      state["input"]=alsa.input_open()
      state["buffer"]=malloc(640)
      state["samples"]=0
      if !state["input"] || !state["buffer"] { silence(state) state["blocked"]=true return 0 }
   }
   mut int sent=0
   for i in range(4) {
      def int have=int(state["samples"])
      def ptr buf=state["buffer"]
      def int got=alsa.input_read(state["input"],buf+2*have,320-have)
      if got<0 { silence(state) state["blocked"]=true break }
      if got==0 { break }
      state["samples"]=have+got
      if have+got==320 {
         def ptr packet=malloc(641)
         if packet {
            memcpy(packet,buf,640)
            store8(packet,0,640)
            sent+=presence.talk(room,true,init_str(packet,640))
         }
         state["samples"]=0
      }
   }
   sent
}

fn _stop(dict peer) {
   if peer.get("pcm",0) {
      audio.stop(peer["playing"])
      free(peer["pcm"])
      peer["pcm"]=0 peer["playing"]=0
   }
}

fn playback(dict room,int zone,list pos,f64 yaw,f64 volume) {
   for p in room.get("remote",[]) {
      if p["zone"]!=zone || p["mute"] || volume<=0.0 { _stop(p) p["voice"]=[] continue }
      if p.get("pcm",0) {
         if audio.is_playing(p["playing"]) { continue }
         _stop(p)
      }
      if p["voice"].len==0 { continue }
      def mix=presence.spatial(pos,yaw,p["p"])
      if float(mix[0])<0.005 { p["voice"]=[] continue }
      ;; Coalesce queued frames at low game frame rates. Each mixer
      ;; instance keeps its buffer until completion or explicit stop.
      def int count=p["voice"].len
      def ptr buf=malloc(640*count)
      if !buf { continue }
      for i in range(count) {
         def packet=p["voice"][i]
         memcpy(buf+i*640,packet,640)
      }
      p["voice"]=[]
      def sound=source.make_memory_source(buf,640*count,1,16000,16)
      def playing=audio.play(sound,1.0,volume*float(mix[0]),false,float(mix[1]))
      if !is_list(playing) { free(buf) continue }
      p["playing"]=playing p["pcm"]=buf
   }
}

fn close(dict state,dict room) {
   silence(state)
   for p in room.get("remote",[]) { _stop(p) }
}
