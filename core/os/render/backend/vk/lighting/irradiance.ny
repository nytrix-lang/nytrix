;; Native Vulkan hierarchical irradiance budget allocator. Three dispatches
;; are recorded outside a render pass, with GPU memory barriers between them:
;;   0. 64-lane bottom-up occupancy/radiance deltas and subtree demands;
;;   1. GPU root budget + sibling weighted prefix-clamped allocation;
;;   2. GPU top-down compact node emission, including parent fallback links.
;; Input is a conventional 48-byte-header RGBA8 atlas, but all tree metrics,
;; quotas and live node topology are computed by GPU shader, not by CPU.
;; The readback is a 64-byte-per-node cache owned by the caller and compatible
;; with framework.irradiance_cache.atlas and the ordinary Vulkan material GI.
module core.os.render.backend.vk.lighting.irradiance(create,run,release,available)
use core
use core.os (ticks)
use core.os.render.viewer.diagnostics.dump as profile
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_graphics_queue,_frame_open)
use core.os.render.backend.vk.buffers (mapped_commands,_ensure_upload_cb,_begin_upload_cb,_submit_upload_cb)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.viewer.lighting.irradiance as cpu

def int METRIC_BYTES=40
def int LIVE_BYTES=64
def int MAX_BUDGET=513

fn available() bool { bool(_device) && !_frame_open }

fn _node_count(int depth) int {
   mut int total=1
   mut int level=1
   mut int breadth=1
   while level<=depth { breadth*=8 total+=breadth level+=1 }
   total
}

fn _shader() str {
   "
   #version 450
   layout(local_size_x=64,local_size_y=1,local_size_z=1) in;
   layout(push_constant) uniform PC { uint phase; } pc;
   layout(std430,binding=0) buffer Source {
      uint res, depth, budget, total;
      uint voxels[];
   } src;
   struct Metric {
      uint quota, count;
      float r,g,b,coverage,delta,demand;
      uint childIndex, mapped;
   };
   layout(std430,binding=1) buffer Metrics { Metric nodes[]; } tree;
   struct Live {
      uint depth,ix,iy,iz,child,source;
      float r,g,b,coverage;
      uint spare0,spare1,spare2,spare3,spare4,spare5;
   };
   layout(std430,binding=2) buffer Result {
      uint used, capacity, stageMask, status;
      Live live[];
   } result;

   uint pow8(uint exp) {
      uint n=1u;
      for(uint k=0u;k<exp;k++) n*=8u;
      return n;
   }
   uint levelStart(uint level) {
      uint first=0u, width=1u;
      for(uint k=0u;k<level;k++){first+=width;width*=8u;}
      return first;
   }
   uvec3 coords(uint local,uint level) {
      uvec3 c=uvec3(0u);
      for(uint k=0u;k<level;k++) {
         uint oct=(local >> (3u*(level-1u-k)))&7u;
         c=c*2u+uvec3(oct&1u,(oct>>1u)&1u,(oct>>2u)&1u);
      }
      return c;
   }
   void metrics() {
      uint lane=gl_LocalInvocationID.x;
      for(int level=int(src.depth);level>=0;level--) {
         uint first=levelStart(uint(level)), width=pow8(uint(level));
         for(uint local=lane;local<width;local+=64u) {
            uint id=first+local;
            tree.nodes[id].quota=0u;
            tree.nodes[id].childIndex=0xffffffffu;
            tree.nodes[id].mapped=0xffffffffu;
            if(level==int(src.depth)) {
               uvec3 cell=coords(local,uint(level));
               uint scale=1u<<uint(level);
               uvec3 lo=cell*src.res/scale;
               uvec3 hi=(cell+uvec3(1u))*src.res/scale;
               uint volume=(hi.x-lo.x)*(hi.y-lo.y)*(hi.z-lo.z);
               vec4 sum=vec4(0.0);
               for(uint z=lo.z;z<hi.z;z++) {
                  for(uint y=lo.y;y<hi.y;y++) {
                     for(uint x=lo.x;x<hi.x;x++) {
                        uint word=src.voxels[x+src.res*(y+src.res*z)];
                        if((word>>24u)!=0u) {
                           vec3 rgb=vec3(float(word&255u),float((word>>8u)&255u),
                              float((word>>16u)&255u))*(1.0/255.0);
                           sum+=vec4(rgb*rgb,1.0);
                        }
                     }
                  }
               }
               sum/=float(max(1u,volume));
               tree.nodes[id].count=volume;
               tree.nodes[id].r=sum.r;
               tree.nodes[id].g=sum.g;
               tree.nodes[id].b=sum.b;
               tree.nodes[id].coverage=sum.a;
               tree.nodes[id].delta=0.0;
               tree.nodes[id].demand=0.0;
            } else {
               uint child=8u*id+1u, count=0u;
               vec4 sum=vec4(0.0);
               float downstream=0.0;
               for(uint k=0u;k<8u;k++) {
                  Metric c=tree.nodes[child+k];
                  count+=c.count;
                  sum+=vec4(c.r,c.g,c.b,c.coverage)*float(c.count);
                  downstream+=c.demand;
               }
               sum/=float(max(count,1u));
               float delta=0.0;
               for(uint k=0u;k<8u;k++) {
                  Metric c=tree.nodes[child+k];
                  vec4 diff=abs(vec4(c.r,c.g,c.b,c.coverage)-sum);
                  delta+=float(c.count)/float(max(count,1u)) *
                     (diff.r+diff.g+diff.b+0.24*diff.a);
               }
               tree.nodes[id].count=count;
               tree.nodes[id].r=sum.r;
               tree.nodes[id].g=sum.g;
               tree.nodes[id].b=sum.b;
               tree.nodes[id].coverage=sum.a;
               tree.nodes[id].delta=delta;
               tree.nodes[id].demand=delta+0.7*downstream;
            }
         }
         memoryBarrierBuffer();
         barrier();
      }
      if(lane==0u) {
         result.used=0u;
         result.capacity=min(src.budget,src.total);
         result.stageMask=1u;
         result.status=0u;
      }
   }

   uint potentialCount(uint depth) {
      uint total=1u, width=1u;
      for(uint k=0u;k<depth;k++) {width*=8u;total+=width;}
      return total;
   }
   void plan() {
      if(gl_LocalInvocationID.x!=0u) return;
      uint budget=min(src.budget,src.total);
      budget=1u+8u*((budget-1u)/8u);
      tree.nodes[0].quota=budget;
      uint breadth=1u, end=1u, level=0u;
      for(uint node=0u;node<src.total;node++) {
         while(node>=end) {breadth*=8u;end+=breadth;level++;}
         uint grant=tree.nodes[node].quota;
         if(grant<9u || level>=src.depth) continue;
         uint splitSlots=(grant-9u)/8u;
         uint capacity=(potentialCount(src.depth-level-1u)-1u)/8u;
         uint first=8u*node+1u;
         float sum=0.0;
         for(uint oct=0u;oct<8u;oct++) {
            sum+=max(0.000001,tree.nodes[first+oct].demand);
         }
         float prefix=0.0;
         uint allotted=0u;
         uint quotas[8];
         for(uint oct=0u;oct<8u;oct++) {
            prefix+=max(0.000001,tree.nodes[first+oct].demand);
            uint next=uint(float(splitSlots)*prefix/sum);
            uint slots=min(capacity,next>allotted ? next-allotted : 0u);
            quotas[oct]=slots;
            allotted+=slots;
         }
         uint spare=splitSlots-allotted;
         for(uint attempt=0u;attempt<splitSlots && spare>0u;attempt++) {
            bool progress=false;
            for(uint oct=0u;oct<8u;oct++) {
               if(spare>0u && quotas[oct]<capacity) {
                  quotas[oct]++;
                  spare--;
                  progress=true;
               }
            }
            if(!progress) break;
         }
         for(uint oct=0u;oct<8u;oct++) {
            tree.nodes[first+oct].quota=1u+8u*quotas[oct];
         }
      }
      result.capacity=budget;
      result.stageMask|=2u;
   }

   void outputNode(uint liveIndex,uint potentialIndex,uint depth,uvec3 cell) {
      Metric m=tree.nodes[potentialIndex];
      result.live[liveIndex].depth=depth;
      result.live[liveIndex].ix=cell.x;
      result.live[liveIndex].iy=cell.y;
      result.live[liveIndex].iz=cell.z;
      result.live[liveIndex].child=0xffffffffu;
      result.live[liveIndex].source=potentialIndex;
      result.live[liveIndex].r=m.r;
      result.live[liveIndex].g=m.g;
      result.live[liveIndex].b=m.b;
      result.live[liveIndex].coverage=m.coverage;
      tree.nodes[potentialIndex].mapped=liveIndex;
   }
   void emit() {
      if(gl_LocalInvocationID.x!=0u) return;
      result.used=1u;
      outputNode(0u,0u,0u,uvec3(0u));
      uint breadth=1u,end=1u,level=0u;
      for(uint node=0u;node<src.total;node++) {
         while(node>=end) {breadth*=8u;end+=breadth;level++;}
         if(tree.nodes[node].quota<9u || level>=src.depth) continue;
         uint next=result.used;
         if(next+8u>result.capacity) {result.status=1u;break;}
         result.used=next+8u;
         uint mapping=tree.nodes[node].mapped;
         result.live[mapping].child=next;
         uint local=node-levelStart(level);
         uvec3 cell=coords(local,level);
         uint first=8u*node+1u;
         for(uint oct=0u;oct<8u;oct++) {
            uvec3 childCell=2u*cell+uvec3(oct&1u,(oct>>1u)&1u,(oct>>2u)&1u);
            outputNode(next+oct,first+oct,level+1u,childCell);
         }
      }
      result.stageMask|=4u;
      if(result.used!=result.capacity) result.status=2u;
   }
   void main() {
      if(pc.phase==0u) metrics();
      else if(pc.phase==1u) plan();
      else if(pc.phase==2u) emit();
   }
   "
}

fn _drop_buffer(ptr storage) {
   def mem=load64_h(storage,8)
   if mem && load64(storage,16) { unmap_memory(_device,mem) }
   def buf=load64_h(storage,0)
   if buf { destroy_buffer(_device,buf,0) }
   if mem { free_memory(_device,mem,0) }
}

fn release(ptr ctx) {
   "Releases the persistent compute pipeline and three mapped GPU buffers."
   if !ctx { return }
   if _device {
      def pool=load64_h(ctx,24)
      if pool { destroy_descriptor_pool(_device,pool,0) }
      def pipe=load64_h(ctx,16)
      if pipe { destroy_pipeline(_device,pipe,0) }
      def pipeline_layout=load64_h(ctx,8)
      if pipeline_layout { destroy_pipeline_layout(_device,pipeline_layout,0) }
      def dsl=load64_h(ctx,0)
      if dsl { destroy_descriptor_set_layout(_device,dsl,0) }
      _drop_buffer(ctx+40)
      _drop_buffer(ctx+64)
      _drop_buffer(ctx+88)
   }
   free(ctx)
}

fn _init(ptr ctx) bool {
   def ptr p=zalloc(512)
   if !p { return false }
   defer { free(p) }
   for i in range(3) {
      def b=VkDescriptorSetLayoutBinding(i,7,1,32,0)
      if !b { return false }
      memcpy(p+i*24,b,24)
      free(b)
   }
   def di=VkDescriptorSetLayoutCreateInfo(3,p)
   def dr=create_descriptor_set_layout(_device,di,0,ctx)
   free(di)
   if dr!=0 { return false }
   store32(p,32,176) store32(p,0,180) store32(p,4,184)
   def li=VkPipelineLayoutCreateInfo(1,ctx,1,p+176)
   def lr=create_pipeline_layout(_device,li,0,ctx+8)
   free(li)
   if lr!=0 { return false }
   def bool timing=profile.env_truthy_cached("NY_UI_BAKE_PROFILE")
   def int started=timing ? ticks() : 0
   def shader=create_shader_module_from_source(_shader(),"comp")
   def int compiled=timing ? ticks() : 0
   if !shader { return false }
   memset(p,0,512)
   strcpy(p+448,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+448)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,load64_h(ctx,8),72) store32(p,-1,88)
   def built=create_compute_pipelines(_device,0,1,p,0,ctx+16)
   destroy_shader_module(_device,shader,0)
   if built!=0 { return false }
   if timing { print("[bake:gpu] shader",float(compiled-started)/1e6,"pipeline",float(ticks()-compiled)/1e6) }

   def int res=int(load32(ctx,112))
   def int total=int(load32(ctx,116))
   def int capacity=int(load32(ctx,120))
   def input=mapped_commands(16+4*res*res*res)
   if !input { return false }
   memcpy(ctx+40,input,24) free(input)
   def metrics=mapped_commands(METRIC_BYTES*total)
   if !metrics { return false }
   memcpy(ctx+64,metrics,24) free(metrics)
   def output=mapped_commands(16+LIVE_BYTES*capacity)
   if !output { return false }
   memcpy(ctx+88,output,24) free(output)

   memset(p,0,512)
   ;; One VkDescriptorPoolSize entry, containing three STORAGE_BUFFER
   ;; descriptors. poolSizeCount=1, NOT 3 (which would read uninitialized
   ;; poolSizes[1..2] and trip Vulkan validation VUID-00302).
   store32(p,33,0) store32(p,1,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,3,44)
   if create_descriptor_pool(_device,p,0,ctx+24)!=0 { return false }
   memset(p,0,512)
   store32(p,34,0) store64_h(p,load64_h(ctx,24),16)
   store32(p,1,24) store64_h(p,ctx,32)
   if allocate_descriptor_sets(_device,p,ctx+32)!=0 { return false }
   memset(p,0,512)
   for i in range(3) {
      def ptr write=p+i*64
      def ptr info=p+256+i*24
      store32(write,35,0)
      store64_h(write,load64_h(ctx,32),16)
      store32(write,i,24) store32(write,1,32) store32(write,7,36)
      store64_h(write,info,48)
      store64_h(info,load64_h(ctx,40+i*24),0)
      store64_h(info,i==0 ? 16+4*res*res*res : i==1 ? METRIC_BYTES*total : 16+LIVE_BYTES*capacity,16)
   }
   update_descriptor_sets(_device,3,p,0,0)
   true
}

fn create(ptr source) ptr {
   "Create once per source object. Caller must release before Vulkan shutdown."
   if !available() || !source { return 0 }
   def int res=int(load32(source,8)), tiles=int(load32(source,12))
   if res<2 || res>64 || tiles<1 || tiles>8 || tiles*tiles<res ||
      int(load32(source,0))!=tiles*res ||
      int(load32(source,4))!=res*int((res+tiles-1)/tiles) { return 0 }
   mut int depth=0
   while depth<5 && (1<<(depth+1))<=res { depth+=1 }
   def ptr ctx=zalloc(256)
   if !ctx { return 0 }
   store32(ctx,res,112) store32(ctx,_node_count(depth),116)
   store32(ctx,MAX_BUDGET,120) store32(ctx,depth,124)
   if !_init(ctx) { release(ctx) return 0 }
   def ptr mapped=load64(ctx,56)
   memset(mapped,0,16+4*res*res*res)
   store32(mapped,res,0)
   def int width=tiles*res
   def ptr pix=source+48
   for z in range(res) {
      for y in range(res) {
         for x in range(res) {
            def int col=int(load32(pix,4*(x+(z%tiles)*res + width*(y+int(z/tiles)*res))))
            store32(mapped,col,16+4*(x+res*(y+res*z)))
         }
      }
   }
   ctx
}

fn _barrier(ptr scratch,any cb,int dest_stage,int src_access,int dst_access) {
   memset(scratch,0,32)
   store32(scratch,46,0)
   store32(scratch,src_access,16)
   store32(scratch,dst_access,20)
   cmd_pipeline_barrier(cb,2048,dest_stage,0,1,scratch,0,0,0,0)
}

fn run(ptr ctx,ptr source,int budget,int screen_pixels) dict {
   "Runs THREE real Vulkan compute dispatches and returns GPU-built live nodes.
   Results include gpu_stage_mask=7 only when all stages executed on device."
   if !ctx || !source || !available() || budget<1 || budget>MAX_BUDGET { return {} }
   def int res=int(load32(ctx,112))
   if res!=int(load32(source,8)) { return {} }
   def int depth=min(int(load32(ctx,124)),cpu.lod_depth(res,screen_pixels))
   def int count=_node_count(depth)
   def int max_nodes=min(budget,count)
   def int grant=1+8*int((max_nodes-1)/8)
   def ptr mapped=load64(ctx,56)
   store32(mapped,depth,4) store32(mapped,budget,8) store32(mapped,count,12)
   def ptr metrics=load64(ctx,80)
   def ptr output=load64(ctx,104)
   memset(metrics,0,METRIC_BYTES*count)
   memset(output,0,16+LIVE_BYTES*grant)

   def cb=_ensure_upload_cb()
   if !_begin_upload_cb(cb) { return {} }
   def layout_handle=load64_h(ctx,8)
   cmd_bind_pipeline(cb,1,load64_h(ctx,16))
   cmd_bind_descriptor_sets(cb,1,layout_handle,0,1,ctx+32,0,0)
   for phase in range(3) {
      store32(ctx,phase,160)
      cmd_push_constants(cb,layout_handle,32,0,4,ctx+160)
      cmd_dispatch(cb,1,1,1)
      if phase<2 { _barrier(ctx+184,cb,2048,64,32|64) }
   }
   _barrier(ctx+184,cb,16384,64,8192)
   if end_command_buffer(cb)!=0 { return {} }
   if !_submit_upload_cb(cb) { _=queue_wait_idle(_graphics_queue) return {} }
   def int used=int(load32(output,0))
   def int gpu_grant=int(load32(output,4))
   def int stage_mask=int(load32(output,8))
   def int status=int(load32(output,12))
   if status!=0 || stage_mask!=7 || used!=grant || gpu_grant!=grant { return {} }
   def ptr nodes=malloc(LIVE_BYTES*used)
   if !nodes { return {} }
   memcpy(nodes,output+16,LIVE_BYTES*used)
   {"nodes":nodes,"potential":0,"source":source,"budget":grant,
      "used":used,"res":res,"tiles":int(load32(source,12)),"depth":depth,
      "metrics_nodes":count,"root_grant":int(load32(metrics,0)),
      "committed_nodes":used,"demand":load32_f32(metrics,28),
      "gpu_backend":true,"gpu_stage_mask":stage_mask,"gpu_dispatches":3,
      "screen_pixels":screen_pixels}
}
