;; One live master insert. Loading and callbacks belong to the control thread;
;; start, processing and stop belong to the device worker.
module core.os.sound.daw.plugin.insert(open,close,start,stop,process,service,parameter,save_state,event,prepare_parameter,automatic,parameters,send_ump,reset_ump)
use core
use core.str as str
use core.os.sound.daw.plugin.clap as clap
use core.os.sound.daw.plugin.vst3 as vst

fn open(str file,str id,int rate,str state="",bool instrument=false) dict {
   def bool is_vst=str.endswith(file,".vst3")
   if is_vst && (state!="" || instrument) { return {} }
   def dict handle=is_vst ? vst.open(file,id,rate) : clap.open(file,id,rate,state,-1,0.0,instrument)
   if handle.get("instance",0) { handle["vst"]=is_vst }
   handle
}

fn start(ptr instance,bool vst_format) bool {
   vst_format ? vst.start(instance) : clap.start(instance)
}

fn stop(ptr instance,bool vst_format) {
   if vst_format { vst.stop(instance) }
   else { clap.stop(instance) }
}

fn process(ptr instance,bool vst_format,ptr pcm,int count,ptr captured=0,int block_offset=0) bool {
   vst_format ? vst.process(instance,pcm,count) : clap.process(instance,pcm,count,captured,block_offset)
}

fn service(dict handle) {
   def ptr instance=handle.get("instance",0)
   if instance && !handle.get("vst",false) { clap.service(instance) }
}

fn close(dict handle) {
   if handle.get("vst",false) { vst.close(handle) }
   else { clap.close(handle) }
}

fn parameter(dict handle,int id,f64 value) bool {
   def ptr instance=handle.get("instance",0)
   if !instance { return false }
   if handle.get("vst",false) { return vst.parameter(instance,id,value) }
   clap.parameter(instance,id,value)
}

fn save_state(dict handle,str path) bool {
   def ptr instance=handle.get("instance",0)
   instance && !handle.get("vst",false) && clap.save_state(instance,path)
}

fn event(dict handle) dict {
   def ptr instance=handle.get("instance",0)
   if !instance || handle.get("vst",false) { return {} }
   clap.event(instance)
}

fn prepare_parameter(dict handle,ptr dest,int id,f64 value) bool {
   def ptr instance=handle.get("instance",0)
   if !instance { return false }
   if handle.get("vst",false) { return vst.prepare_parameter(dest,id,value) }
   clap.prepare_parameter(instance,dest,id,value)
}

fn automatic(ptr instance,bool vst_format,ptr point) {
   if vst_format { vst.automatic(instance,point) }
   else { clap.automatic(instance,point) }
}

fn parameters(dict handle) list {
   def ptr instance=handle.get("instance",0)
   if !instance { return [] }
   if handle.get("vst",false) { return vst.parameters(instance) }
   clap.parameters(instance)
}

fn send_ump(dict handle,list words) bool {
   !handle.get("vst",false) && clap.send_ump(handle.get("instance",0),words)
}

fn reset_ump(dict handle) {
   if !handle.get("vst",false) { clap.reset_ump(handle.get("instance",0)) }
}
