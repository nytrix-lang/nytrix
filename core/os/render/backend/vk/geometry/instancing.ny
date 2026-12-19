;; Immutable instance transforms for contiguous, equivalent packed glTF draws.
;; The ordinary records remain the source of truth for edits and other passes.
module core.os.render.backend.vk.geometry.instancing(create,release,draw,run_count,instance_count)
use core
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.pipeline as pipeline
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.state as state
use core.os.render.backend.vk.vulkan as vk

fn _eligible(list rec,ptr base) bool {
   ;; Opaque triangle primitives only; original fragment pipeline is cloned.
   int(rec.get(36,0))!=0 && (int(rec.get(8,0))&17)==0 &&
      (int(rec.get(17,0))&3)==0 && int(rec.get(7,0))>0 &&
      load32_h(base,228)!=0 && load64(base,16)!=0 && load64(base,32)!=0
}

fn _same(ptr a,ptr b) bool {
   ;; Geometry, pipeline, texture, flags and material must all agree. The
   ;; model and visibility slots are checked separately at draw time.
   memcmp(a,b,64)==0 && memcmp(a+128,b+128,100)==0 && memcmp(a+232,b+232,20)==0
}

fn _destroy_buffer(dict b) {
   def handle=int(b.get("handle",0))
   def memory=int(b.get("memory",0))
   if handle { vk.destroy_buffer(state._device,handle,0) }
   if memory { vk.free_memory(state._device,memory,0) }
}

fn release(dict plan) {
   for run in plan.get("runs",[]) {
      def raw=run.get("matrices",0)
      if raw { free(raw) }
      _destroy_buffer(run.get("buffer",{}))
      def pipe=int(run.get("pipeline",0))
      if pipe { vk.destroy_pipeline(state._device,pipe,0) }
   }
   plan["runs"]=[]
}

fn run_count(dict plan) int { plan.get("runs",[]).len }
fn instance_count(dict plan) int { int(plan.get("instances",0)) }

fn create(list records,ptr slab) dict {
   if !slab || records.len<2 || records.len>65536 { return {} }
   mut list runs=[]
   mut int instances=0
   mut int i=0
   while i<records.len {
      def ptr base=slab+i*256
      def rec=records[i]
      if !_eligible(rec,base) { i+=1 continue }
      mut int end=i+1
      while end<records.len && _eligible(records[end],slab+end*256) && _same(base,slab+end*256) {
         end+=1
      }
      def int count=end-i
      if count>=2 {
         def ptr raw=malloc(256+count*64)
         if raw {
            memcpy(raw,base,256)
            mut int j=0
            while j<count { memcpy(raw+256+j*64,base+j*256+64,64) j+=1 }
            def buffer=buffers.create_gpu_storage_buffer(raw+256,count*64,vk.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT)
            if is_dict(buffer) && buffer.get("handle",0) {
               def pipe=pipeline.create_instanced_pipeline(int(load64(base,8)))
               if pipe {
                  runs=runs.append({"start":i,"count":count,"matrices":raw,"buffer":buffer,"pipeline":int(pipe)})
                  instances+=count
               } else { _destroy_buffer(buffer) free(raw) }
            } else { free(raw) }
         }
      }
      i=end
   }
   if !runs.len { return {} }
   {"runs":runs,"instances":instances,"count":records.len,"slab":int(slab)}
}

fn draw(dict plan,ptr slab,int count) bool {
   "Submit a complete opaque range, with ordinary draws for ineligible runs."
   if !run_count(plan) || int(slab)!=int(plan.get("slab",0)) || count!=int(plan.get("count",0)) || !renderer.instancing_allowed() { return false }
   mut int at=0
   for run in plan.get("runs",[]) {
      def int start=run.get("start",0), n=run.get("count",0)
      if at<start { _=renderer.draw_parts_flat_range_no_restore(slab,at,start,0) }
      def ptr base=slab+start*256
      def ptr raw=__ffi_untag_ptr(run.get("matrices",0))
      mut bool valid=bool(raw) && _same(raw,base)
      mut int j=0
      while valid && j<n {
         def ptr next=base+j*256
         if load32_h(next,228)==0 || !_same(base,next) || memcmp(next+64,raw+256+j*64,64)!=0 { valid=false }
         j+=1
      }
      def buffer=run.get("buffer",{})
      if !valid || !renderer.draw_flat_instanced(base,int(buffer.get("handle",0)),n,int(run.get("pipeline",0))) {
         _=renderer.draw_parts_flat_range_no_restore(slab,start,start+n,0)
      }
      at=start+n
   }
   if at<count { _=renderer.draw_parts_flat_range_no_restore(slab,at,count,0) }
   true
}
