;; Bounded capture of profiler samples, independent of world simulation replay.
module core.os.render.viewer.engine.ui.traceview(begin,append,reset,recording,draw,frames)
use core
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.ui.tweak as tweak

mut list frames=[]
mut bool _record=false
mut int _index=0
mut int _previous=0
mut int _reallocs=0

fn reset() { frames=[] _index=0 _record=false }

fn recording() bool { _record }

fn begin() {
   reset()
   _previous=__runtime_alloc_count()
   _reallocs=__runtime_realloc_count()
   _record=true
}

fn append(dict renderer,any scene,f64 update,f64 world,f64 ui,f64 sim,f64 cpu) {
   if !_record { return }
   def int alloc=__runtime_alloc_count(),reallocs=__runtime_realloc_count()
   def state=is_dict(scene) ? scene.get("physics",0) : 0
   def contacts=is_dict(state) ? int(state.get("contacts",0)) : 0
   def row=[cpu,update,world,ui,sim,float(renderer.get("gpu_ms",0.0)),
      alloc-_previous,reallocs-_reallocs,__gc_stat(0),__gc_stat(4),__gc_stat(5),__gc_stat(10),contacts]
   frames=frames.append(own(row))
   _index=frames.len-1
   _previous=__runtime_alloc_count()
   _reallocs=__runtime_realloc_count()
   if frames.len>=120 { _record=false }
}

fn _memory(int alloc,int reallocs,int heap,int minor,int major,int pause) {
   gui.property_row("trace_alloc","Alloc / realloc",to_str(alloc)+" / "+to_str(reallocs))
   gui.property_row("trace_heap","Heap bytes",to_str(heap))
   gui.property_row("trace_gc","Minor / major",to_str(minor)+" / "+to_str(major))
   gui.property_row("trace_pause","Last GC (µs)",to_str(pause/1000))
}

fn draw() {
   if gui.button("trace_toggle",_record ? "Stop capture" : "Capture 120 frames") {
      if _record { _record=false } else { begin() }
   }
   if frames.len==0 {
      gui.text_colored("Runtime totals","text_dim")
      _memory(__runtime_alloc_count(),__runtime_realloc_count(),__gc_stat(0),__gc_stat(4),__gc_stat(5),__gc_stat(10))
      return
   }
   if !_record {
      def step=tweak.button_row("trace_step",["Back","Next","Clear"],-1,53.0)
      if step==0 && _index>0 { _index-=1 }
      if step==1 && _index+1<frames.len { _index+=1 }
      if step==2 { reset() return }
      if frames.len>1 { _index=int(gui.slider_float("trace_frame","Frame",float(_index+1),1.0,float(frames.len))+0.5)-1 }
   }
   def row=frames[_index]
   gui.text_colored("Frame "+to_str(_index+1)+" of "+to_str(frames.len),"accent")
   def labels=["CPU","Update","World","UI","Sim","GPU"]
   for i in range(labels.len) {
      def f64 v=float(row[i])
      if i==5 && !(v>0.0) { gui.text_colored("GPU time unavailable","text_dim") continue }
      gui.progress_bar("trace_time_"+to_str(i),v/16.666667,labels[i]+"  "+f"{v:.2f}"+" ms")
   }
   tweak.note("Bars use a 60 Hz budget. Timings can overlap. Allocation deltas include profiling.")
   gui.property_row("trace_contacts","Contacts",to_str(row[12]))
   _memory(row[6],row[7],row[8],row[9],row[10],row[11])
}
