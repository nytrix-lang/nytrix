;; A bounded mono sampler take. The UI pumps a nonblocking capture stream.
;; File I/O is only done after closing the device.
module core.os.sound.daw.take(create,open,append_pcm,pump,stop,save,release)
use core
use core.os (file_exists)
use core.os.sound.backend.alsa as alsa
use core.os.sound.source as source

fn create(int lane,int seconds=30) dict {
   if lane<0 || seconds<1 || seconds>120 { return {} }
   def ptr pcm=malloc(seconds*96000)
   if !pcm { return {} }
   {"pcm":pcm,"input":0,"frames":0,"limit":48000*seconds,"lane":lane,"peak":0,"max_peak":0,"clips":0,"power":0.0,"error":false}
}

fn stop(dict take) {
   if take.get("input",0) { alsa.input_close(take["input"]) take["input"]=0 }
}

fn release(dict take) {
   stop(take)
   if take.get("pcm",0) { free(take["pcm"]) take["pcm"]=0 }
}

fn open(int lane) dict {
   def take=create(lane)
   if take.len==0 { return {} }
   take["input"]=alsa.input_open("default",48000)
   if !take["input"] { release(take) return {} }
   take
}

fn append_pcm(dict take,ptr src,int frames) bool {
   "Append signed 16-bit mono samples from an input block."
   if !src || !take.get("pcm",0) || frames<1 || frames>int(take["limit"])-int(take["frames"]) { return false }
   def ptr dest=take["pcm"]+2*int(take["frames"])
   if src!=dest { memcpy(dest,src,frames*2) }
   mut int i=0,peak=0,clips=0
   mut f64 power=0.0
   while i<frames {
      def int sample=load16(src,2*i)&65535
      def int level=sample>32767 ? 65536-sample : sample
      power+=float(level)*float(level)
      if level>=32767 { clips+=1 }
      if level>peak { peak=level }
      i+=1
   }
   take["frames"]=int(take["frames"])+frames
   take["peak"]=peak
   if peak>int(take["max_peak"]) { take["max_peak"]=peak }
   take["clips"]=int(take["clips"])+clips
   take["power"]=float(take["power"])+power
   true
}

fn pump(dict take) {
   if !take.get("input",0) { return }
   mut int blocks=0,peak=0
   while blocks<32 {
      def int left=int(take["limit"])-int(take["frames"])
      def ptr buffer=take["pcm"]+2*int(take["frames"])
      def int n=alsa.input_read(take["input"],buffer,left<320 ? left : 320)
      if n==0 { break }
      if n<0 || !append_pcm(take,buffer,n) { take["error"]=true stop(take) break }
      if int(take["peak"])>peak { peak=int(take["peak"]) }
      if left==n { stop(take) break }
      blocks+=1
   }
   take["peak"]=peak
}

fn save(dict take,str file) bool {
   stop(take)
   if !take.get("pcm",0) || int(take["frames"])<2 || file=="" || file_exists(file) { return false }
   source.write_wav(source.make_memory_source(take["pcm"],int(take["frames"])*2,1,48000,16),file)
}
