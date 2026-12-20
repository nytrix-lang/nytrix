;; Real platform audio API smoke test. Silent PCM, no default-device changes.
;; On Windows exercise both WinMM and WASAPI, on macOS exercise AudioQueue.
use core
use core.os.sound.backend.winmm as winmm
use core.os.sound.backend.wasapi as wasapi
use core.os.sound.backend.coreaudio as coreaudio

def ptr pcm=zalloc(256*8)
assert(pcm,"allocate PCM")
for format in [1,2] {
   def int stride=format==1 ? 4 : 8
   #windows {
      assert(winmm.is_available() && wasapi.is_available(),"Windows backends available")
      def w=winmm.stream_open({"sample_rate":48000,"channels":2,"format":format})
      assert(w && winmm.stream_start(w),"WinMM open/start")
      for i in range(8) { assert(winmm.write(w.get("handle"),pcm,256*stride),"WinMM write") }
      assert(winmm.stream_stop(w),"WinMM stop")
      print("WINMM-OK",format)
      def s=wasapi.stream_open({"sample_rate":48000,"channels":2,"format":format})
      assert(s && wasapi.stream_start(s),"WASAPI open/start")
      for i in range(8) { assert(wasapi.write(s.get("handle"),pcm,256,stride),"WASAPI write") }
      wasapi.stream_stop(s)
      print("WASAPI-OK",format)
   } #elif macos {
      assert(coreaudio.is_available(),"Core Audio backend available")
      def s=coreaudio.stream_open({"sample_rate":48000,"channels":2,"format":format})
      assert(s && coreaudio.stream_start(s),"Core Audio open/start")
      for i in range(8) { assert(coreaudio.write(s.get("handle"),pcm,256*stride),"Core Audio write") }
      coreaudio.stream_stop(s)
      print("COREAUDIO-OK",format)
   } #else {
      assert(false,"requires Windows or macOS")
   } #endif
}

free(pcm)
exit(0)
