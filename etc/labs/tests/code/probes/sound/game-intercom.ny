;; A disabled session never opens a device. Exercise ALSA only with its
;; synthetic null device, independent of the desktop and microphone.
use core
use core.os.sound.backend.alsa as alsa
use core.os.sound.game.intercom as voice

def state={}
assert(voice.capture(state,{},true)==0 && !state.contains("input"),"no peers")
assert(voice.capture(state,{"remote":[{}]},false)==0 && !state.contains("input"),"key up")
#linux {
   def pcm=alsa.input_open("null")
   if pcm {
      def ptr buffer=zalloc(640)
      assert(alsa.input_read(pcm,buffer,321)== -1,"reject invalid frame length")
      assert(alsa.input_read(pcm,buffer,320)==320,"20 ms capture")
      state["input"]=pcm state["samples"]=0 state["buffer"]=buffer
      assert(voice.capture(state,{"remote":[{}]},false)==0 && !state["input"] && !state["buffer"],"release")
   }
} #endif
voice.close(state,{})
voice.close(state,{})
print("INTERCOM-OK")
