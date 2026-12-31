;; Screen-driven surfel pool. All allocation/recycling and position updates
;; occur in queue order on the GPU. The host only stages draw transforms.
module core.os.render.backend.vk.lighting.gibs(prepare,begin_capture,owner_id,single_bone,single_bone_raw,joint_ptr,texture_id,record,snapshot,trace,release)
use core
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.pipeline as pipeline
use core.os.render.backend.vk.texture as tex
use core.os.render.viewer.graphics.geometry.skin as skin_data
use core.math.simd as simmd
use core.os.render.viewer.base.diagnostics.dump as profile

;; std430 layout: 16 uints, 4096 stack entries, 4096 80-byte surfels,
;; 4 x 256 80-byte transforms, per-surfel outgoing RGB, 20480 cell heads,
;; one link per surfel, then one uint per 16x16 tile.
def int _gibs_max_pool=4096
def int _gibs_stack_off=64
def int _gibs_surfel_off=64+4096*4
def int _gibs_transform_off=64+4096*4+4096*80

;; Four frame slots x 256 owner transforms, written directly by the host into
;; the coherent pool buffer so no per-owner compute dispatch is needed.
def int _gibs_transform_slots=1024
def int _gibs_radiance_off=_gibs_transform_off+_gibs_transform_slots*80
def int _gibs_heads_off=_gibs_radiance_off+4096*16
def int _gibs_next_off=_gibs_heads_off+20480*4
def int _gibs_tile_off=_gibs_next_off+4096*4
def _gibs_shader="""#version 450
layout(local_size_x=16,local_size_y=16) in;
layout(set=0,binding=0) uniform sampler2D geometry;
struct Surfel { vec4 localPos; vec4 localNormal; vec4 worldPos; vec4 worldNormal; uvec4 meta; };
struct Transform { mat4 model; uvec4 meta; };
layout(set=0,binding=1,std430) buffer Pool {
    uint top, liveCount, spawned, recycled, retained, dropped, moved, frame;
    uint capacity, ownerCount, errors, innerCount, outerCount, gatherCount, skinCount, overflowCount;
    uint stack[4096];
    Surfel surfels[4096];
    Transform transforms[1024];
    vec4 radiance[4096];
    uint heads[20480];
    uint next[4096];
    uint tiles[];
} pool;
layout(set=0,binding=2,std430) buffer Gather { uvec2 pixels[]; } gather;
layout(set=0,binding=3) uniform sampler2D sourceRadiance;
layout(push_constant) uniform Params { mat4 matrix; uvec4 args; uvec4 info; vec4 camera; } pc;
shared uint candidate;
const uint NONE=0xffffffffu;
vec3 normalOf(uint b) {
    vec2 f=vec2(b>>4u,b&15u)/15.0*2.0-1.0;
    vec3 n=vec3(f,1.0-abs(f.x)-abs(f.y));
    n.xy+=(step(vec2(0),n.xy)*-2.0+1.0)*max(-n.z,0.0);
    return normalize(n);
}
uvec4 sampleAt(ivec2 p) { return uvec4(round(clamp(texelFetch(geometry,p,0),0.0,1.0)*255.0)); }
vec3 worldAt(ivec2 p,float depth,mat4 inv) {
    vec2 ndc=(vec2(p)+0.5)/vec2(pc.args.yz)*2.0-1.0;
    vec4 h=inv*vec4(ndc.x,-ndc.y,depth,1.0);
    return h.xyz/h.w;
}
bool finite3(vec3 p) {return !any(isnan(p))&&!any(isinf(p));}
// Near the eye use regular world cells; beyond the cube use logarithmic
// view-depth slices with expanding perspective frustum cross sections.
const ivec3 INNER=ivec3(16);
const ivec3 OUTER=ivec3(32,32,16);
const uint OUTER_BASE=4096u;
ivec3 innerCoord(vec3 p) {
    return ivec3(floor((p-pc.camera.xyz)/(pc.camera.w/8.0)+8.0));
}
ivec3 outerCoord(vec3 p) {
    vec4 clip=pc.matrix*vec4(p,1);
    vec2 uv=clip.xy/max(abs(clip.w),1e-6)*0.5+0.5;
    bool perspective=length(vec3(pc.matrix[0].w,pc.matrix[1].w,pc.matrix[2].w))>0.000001;
    float depth=(perspective?abs(clip.w):length(p-pc.camera.xyz))/pc.camera.w;
    return ivec3(clamp(floor(uv*32.0),vec2(0),vec2(31)),
                 clamp(floor(log2(1.0+depth)*2.0),0.0,15.0));
}
bool inside(ivec3 p,ivec3 size) {
    return all(greaterThanEqual(p,ivec3(0)))&&all(lessThan(p,size));
}
uint cellId(ivec3 q,ivec3 dim,uint base) {
    return base+uint(q.x+dim.x*(q.y+dim.y*q.z));
}
vec3 readRadiance(ivec2 p) {
    if(pc.info.z==0u) return vec3(0);
    vec3 encoded=clamp(texelFetch(sourceRadiance,p,0).rgb,vec3(0),vec3(16.0/17.0));
    return encoded/(1.0-encoded);
}
void atlasWrite(uint i,vec4 v) {
    gather.pixels[i]=uvec2(packHalf2x16(v.xy),packHalf2x16(v.zw));
}
vec3 gatherGrid(vec3 pos,vec3 normal,float radius,ivec3 center,ivec3 reach,ivec3 dim,uint base,inout float support) {
    vec3 sum=vec3(0);
    for(int z=-reach.z;z<=reach.z;z++)for(int y=-reach.y;y<=reach.y;y++)for(int x=-reach.x;x<=reach.x;x++){
        ivec3 q=center+ivec3(x,y,z);
        if(!inside(q,dim)) continue;
        uint link=pool.heads[cellId(q,dim,base)];
        uint n=0u;
        while(link!=0u && n<128u){
            uint id=link-1u;
            if(id>=pool.capacity) { atomicAdd(pool.errors,1); break; }
            Surfel s=pool.surfels[id];
            vec3 delta=s.worldPos.xyz-pos;
            float dist2=dot(delta,delta);
            float maxRadius=max(radius,s.worldPos.w);
            if(dist2>maxRadius*maxRadius*0.04 && dist2<maxRadius*maxRadius*64.0){
                vec3 dir=delta*inversesqrt(dist2);
                float form=max(dot(normal,dir),0.0)*max(dot(s.worldNormal.xyz,-dir),0.0);
                form*=s.worldPos.w*s.worldPos.w/(dist2+s.worldPos.w*s.worldPos.w);
                sum+=pool.radiance[id].rgb*form;
                support+=form;
            }
            link=pool.next[id];n++;
        }
        if(link!=0u) atomicAdd(pool.overflowCount,1);
    }
    return sum;
}
uint popSlot() {
    for(;;) {
        uint n=atomicAdd(pool.top,0);
        if(n==0u) return NONE;
        if(n>pool.capacity){atomicAdd(pool.errors,1);return NONE;}
        if(atomicCompSwap(pool.top,n,n-1u)==n) return pool.stack[n-1u];
    }
}
void pushSlot(uint slot) {
    for(;;) {
        uint n=atomicAdd(pool.top,0);
        if(n>=pool.capacity){atomicAdd(pool.errors,1);return;}
        if(atomicCompSwap(pool.top,n,n+1u)==n) {pool.stack[n]=slot;return;}
    }
}
void main() {
    uint lane=gl_LocalInvocationIndex;
    uint op=pc.args.x;
    uint tbase=(pool.frame&3u)*256u;
    if(op==0u) {
        if(lane==0u) {
            pool.spawned=0u;pool.recycled=0u;pool.retained=0u;pool.dropped=0u;
            pool.moved=0u;pool.frame=pc.info.x;pool.ownerCount=pc.info.y;
            pool.innerCount=0u;pool.outerCount=0u;pool.gatherCount=0u;
            pool.skinCount=0u;pool.overflowCount=0u;
        }
        return;
    }
    if(op==4u) {
        uint i=gl_WorkGroupID.x*256u+lane;
        if(i<20480u) pool.heads[i]=0u;
        return;
    }
    if(op==5u) {
        uint i=gl_WorkGroupID.x*256u+lane;
        if(i>=pool.capacity || pool.surfels[i].meta.x==0u) return;
        Surfel s=pool.surfels[i];
        ivec3 inner=innerCoord(s.worldPos.xyz);
        bool near=inside(inner,INNER);
        uint cell=near?cellId(inner,INNER,0u):cellId(outerCoord(s.worldPos.xyz),OUTER,OUTER_BASE);
        pool.next[i]=atomicExchange(pool.heads[cell],i+1u);
        if(near) atomicAdd(pool.innerCount,1); else atomicAdd(pool.outerCount,1);
        if(pool.transforms[tbase+s.meta.x].meta.z==1u) atomicAdd(pool.skinCount,1);
        return;
    }
    if(lane==0u) candidate=NONE;
    barrier();
    ivec2 pixel=ivec2(gl_GlobalInvocationID.xy);
    if(all(lessThan(pixel,ivec2(pc.args.yz)))) {
        uvec4 g=sampleAt(pixel);
        if(g.a>0u && pool.transforms[tbase+g.a].meta.x==pc.info.x) {
            ivec2 delta=ivec2(gl_LocalInvocationID.xy)*2-15;
            uint score=uint(dot(vec2(delta),vec2(delta)))*256u+lane;
            atomicMin(candidate,score);
        }
    }
    barrier();
    if(lane!=0u) return;
    uint tile=gl_WorkGroupID.x+gl_NumWorkGroups.x*gl_WorkGroupID.y;
    uint old=pool.tiles[tile]; // slot+1, zero for empty
    bool valid=candidate!=NONE;
    uint owner=0u;
    vec3 pos=vec3(0),normal=vec3(0);
    float radius=0.0, depth=1.0;
    vec3 outgoing=vec3(0);
    if(valid) {
        uint index=candidate&255u;
        ivec2 p=ivec2(gl_WorkGroupID.xy)*16+ivec2(index&15u,index>>4u);
        uvec4 g=sampleAt(p);
        owner=g.a;
        float z=float(g.r*256u+g.g)/65535.0;
        depth=z;
        outgoing=readRadiance(p);
        mat4 inv=inverse(pc.matrix);
        pos=worldAt(p,z,inv);
        normal=normalOf(g.b);
        // Fixed eight-pixel projected radius; world radius scales with depth.
        radius=max(length(worldAt(p+ivec2(8,0),z,inv)-pos),
                   length(worldAt(p+ivec2(0,8),z,inv)-pos));
        valid=finite3(pos)&&radius>0.0&&radius<1e10&&abs(determinant(mat3(pool.transforms[tbase+owner].model)))>1e-12;
    }
    if(op==6u) {
        uint pitch=gl_NumWorkGroups.x*2u;
        uint i=gl_WorkGroupID.x+gl_WorkGroupID.y*pitch;
        if(!valid){atlasWrite(i,vec4(0));atlasWrite(i+gl_NumWorkGroups.x,vec4(0));return;}
        float support=0.0;
        // The neighbourhood scales with the projected footprint; tiny
        // viewports still reach adjacent tiles, with bounded query work.
        int reachInner=int(clamp(ceil(radius*2.5/(pc.camera.w/8.0)),1.0,4.0));
        ivec2 reachOuter=ivec2(clamp(ceil(vec2(32.0*24.0)/vec2(pc.args.yz)),vec2(1),vec2(4)));
        vec3 energy=gatherGrid(pos,normal,radius,innerCoord(pos),ivec3(reachInner),INNER,0u,support);
        energy+=gatherGrid(pos,normal,radius,outerCoord(pos),ivec3(reachOuter,1),OUTER,OUTER_BASE,support);
        energy=clamp(energy/max(1.0,support),vec3(0),vec3(16));
        // Preserve the actual winning receiver pixel. The centre of a
        // partially covered tile can belong to a different depth layer.
        atlasWrite(i,vec4(energy,float(1u+(candidate&255u))));
        atlasWrite(i+gl_NumWorkGroups.x,vec4(normal,depth));
        if(any(greaterThan(energy,vec3(0.00001)))) atomicAdd(pool.gatherCount,1);
        return;
    }
    if(op==2u) { // recycle pass; no concurrent pops
        if(old==0u) return;
        uint slot=old-1u;
        Surfel s=pool.surfels[slot];
        if(valid && s.meta.x==owner && s.meta.y==pool.transforms[tbase+owner].meta.y) {
            mat4 model=pool.transforms[tbase+owner].model;
            vec3 movedPos=(model*vec4(s.localPos.xyz,1)).xyz;
            vec3 movedNormal=normalize(transpose(inverse(mat3(model)))*s.localNormal.xyz);
            if(finite3(movedPos)&&length(movedPos-pos)<=radius&&
               abs(dot(movedPos-pos,normal))<=max(radius*0.2,0.0001)&&dot(movedNormal,normal)>0.8) {
                if(length(movedPos-s.worldPos.xyz)>1e-5) atomicAdd(pool.moved,1);
                pool.surfels[slot].worldPos=vec4(movedPos,radius);
                pool.surfels[slot].worldNormal=vec4(movedNormal,0);
                pool.radiance[slot]=vec4(outgoing,0);
                atomicAdd(pool.retained,1);
                return;
            }
        }
        pool.tiles[tile]=0u;
        pool.surfels[slot].meta=uvec4(0);
        pushSlot(slot);
        atomicAdd(pool.recycled,1);
        atomicAdd(pool.liveCount,0xffffffffu);
    } else if(op==3u && old==0u && valid) { // spawn; no concurrent pushes
        uint slot=popSlot();
        if(slot==NONE){atomicAdd(pool.dropped,1);return;}
        if(slot>=pool.capacity){atomicAdd(pool.errors,1);return;}
        mat4 model=pool.transforms[tbase+owner].model;
        pool.surfels[slot].localPos=vec4((inverse(model)*vec4(pos,1)).xyz,0);
        pool.surfels[slot].localNormal=vec4(normalize(transpose(mat3(model))*normal),0);
        pool.surfels[slot].worldPos=vec4(pos,radius);
        pool.surfels[slot].worldNormal=vec4(normal,0);
        pool.radiance[slot]=vec4(outgoing,0);
        pool.surfels[slot].meta=uvec4(owner,pool.transforms[tbase+owner].meta.y,tile+1u,pc.info.x);
        pool.tiles[tile]=slot+1u;
        atomicAdd(pool.spawned,1);
        atomicAdd(pool.liveCount,1);
    }
}
"""
mut ?handle _gibs_device=0
mut ?handle _gibs_view=0
mut ?handle _gibs_source=0
mut ?handle _gibs_radiance_view=0
mut ?handle _gibs_radiance_image=0
mut ?handle _gibs_atlas_buffer=0
mut ?handle _gibs_atlas_memory=0
mut ?handle _gibs_atlas_image=0
mut int _gibs_atlas_slot=-1
mut ?handle _gibs_dsl=0
mut ?handle _gibs_layout=0
mut ?handle _gibs_pipe=0
mut ?handle _gibs_descriptors=0
mut ?handle _gibs_set=0
mut ?handle _gibs_buffer=0
mut ?handle _gibs_memory=0
mut ptr _gibs_mapped=0
mut ptr _gibs_scratch=0
mut ptr _gibs_owners=0
mut int _gibs_w=0
mut int _gibs_h=0
mut int _gibs_tw=0
mut int _gibs_th=0
mut int _gibs_cap=0
mut int _gibs_epoch=0
mut int _gibs_count=0
mut int _gibs_last_trace=0
mut bool _gibs_ready=false
mut bool _gibs_recorded=false
mut bool _gibs_attempted=false

fn release() {
   if _gibs_device && _gibs_device==vks._device {
      _=device_wait_idle(_gibs_device)
      if _gibs_pipe { destroy_pipeline(_gibs_device,_gibs_pipe,0) }
      if _gibs_descriptors { destroy_descriptor_pool(_gibs_device,_gibs_descriptors,0) }
      if _gibs_layout { destroy_pipeline_layout(_gibs_device,_gibs_layout,0) }
      if _gibs_dsl { destroy_descriptor_set_layout(_gibs_device,_gibs_dsl,0) }
      if _gibs_mapped { unmap_memory(_gibs_device,_gibs_memory) }
      if _gibs_buffer { destroy_buffer(_gibs_device,_gibs_buffer,0) }
      if _gibs_memory { free_memory(_gibs_device,_gibs_memory,0) }
      if _gibs_atlas_buffer { destroy_buffer(_gibs_device,_gibs_atlas_buffer,0) }
      if _gibs_atlas_memory { free_memory(_gibs_device,_gibs_atlas_memory,0) }
      if _gibs_atlas_slot>=0 { tex.set_texture_protected(_gibs_atlas_slot,false) tex.destroy_texture(_gibs_atlas_slot) }
   }
   if _gibs_scratch { free(_gibs_scratch) }
   if _gibs_owners { free(_gibs_owners) }
   _gibs_radiance_view=0 _gibs_radiance_image=0 _gibs_atlas_buffer=0
   _gibs_atlas_memory=0 _gibs_atlas_image=0 _gibs_atlas_slot=-1
   _gibs_device=0 _gibs_view=0 _gibs_source=0 _gibs_dsl=0 _gibs_layout=0 _gibs_pipe=0 _gibs_descriptors=0 _gibs_set=0
   _gibs_buffer=0 _gibs_memory=0 _gibs_mapped=0 _gibs_scratch=0 _gibs_owners=0
   _gibs_w=0 _gibs_h=0 _gibs_tw=0 _gibs_th=0 _gibs_cap=0 _gibs_epoch=0 _gibs_count=0 _gibs_last_trace=0
   _gibs_ready=false _gibs_recorded=false _gibs_attempted=false
}

fn _gibs_init_pipeline(handle sampler,handle radiance_sampler,int bytes,int atlas_bytes) bool {
   def ptr p=zalloc(512)
   if !p { return false }
   defer { free(p) }
   def a=VkDescriptorSetLayoutBinding(0,1,1,32,0)
   def b=VkDescriptorSetLayoutBinding(1,7,1,32,0)
   def c=VkDescriptorSetLayoutBinding(2,7,1,32,0)
   def d=VkDescriptorSetLayoutBinding(3,1,1,32,0)
   memcpy(p,a,24) memcpy(p+24,b,24) memcpy(p+48,c,24) memcpy(p+72,d,24)
   free(a,b,c,d)
   def ci=VkDescriptorSetLayoutCreateInfo(4,p)
   def created=create_descriptor_set_layout(_gibs_device,ci,0,p+96)
   free(ci)
   if created!=0 { return false }
   _gibs_dsl=load64_h(p,96)
   store64_h(p,_gibs_dsl,0)
   store32(p,32,8) store32(p,0,12) store32(p,112,16)
   def li=VkPipelineLayoutCreateInfo(1,p,1,p+8)
   def result=create_pipeline_layout(_gibs_device,li,0,p+48)
   free(li)
   if result!=0 { return false }
   _gibs_layout=load64_h(p,48)
   def shader=pipeline.create_shader_module_from_source(_gibs_shader,"comp")
   if !shader { return false }
   memset(p,0,256)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0)
   memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,_gibs_layout,72)
   store32(p,-1,88)
   def rc=create_compute_pipelines(_gibs_device,0,1,p,0,p+136)
   destroy_shader_module(_gibs_device,shader,0)
   if rc!=0 { return false }
   _gibs_pipe=load64_h(p,136)
   memset(p,0,256)
   store32(p,33,0) store32(p,1,20) store32(p,2,24)
   store64_h(p,p+40,32)
   store32(p,1,40) store32(p,2,44)
   store32(p,7,48) store32(p,2,52)
   if create_descriptor_pool(_gibs_device,p,0,p+56)!=0 { return false }
   _gibs_descriptors=load64_h(p,56)
   memset(p,0,256)
   store32(p,34,0) store64_h(p,_gibs_descriptors,16) store32(p,1,24)
   store64_h(p,p+40,32) store64_h(p,_gibs_dsl,40)
   if allocate_descriptor_sets(_gibs_device,p,p+48)!=0 { return false }
   _gibs_set=load64_h(p,48)
   memset(p,0,512)
   store32(p,35,0) store64_h(p,_gibs_set,16) store32(p,1,32)
   store32(p,1,36) store64_h(p,p+256,40)
   store64_h(p,sampler,256) store64_h(p,_gibs_view,264) store32(p,5,272)
   store32(p,35,64) store64_h(p,_gibs_set,80) store32(p,1,88)
   store32(p,1,96) store32(p,7,100) store64_h(p,p+280,112)
   store64_h(p,_gibs_buffer,280) store64_h(p,bytes,296)
   store32(p,35,128) store64_h(p,_gibs_set,144) store32(p,2,152)
   store32(p,1,160) store32(p,7,164) store64_h(p,p+304,176)
   store64_h(p,_gibs_atlas_buffer,304) store64_h(p,atlas_bytes,320)
   store32(p,35,192) store64_h(p,_gibs_set,208) store32(p,3,216)
   store32(p,1,224) store32(p,1,228) store64_h(p,p+328,232)
   store64_h(p,radiance_sampler,328) store64_h(p,_gibs_radiance_view,336) store32(p,5,344)
   update_descriptor_sets(_gibs_device,4,p,0,0)
   true
}

fn prepare(int source,int w,int h,int radiance) bool {
   if !vks._device || w<1 || h<1 || w>8192 || h>8192 { return false }
   def src=vks._textures.get(source,0)
   if !is_dict(src) { return false }
   def view=src.get("view",0)
   def image=src.get("image",0)
   def sampler=src.get("sampler",0)
   if !view || !image || !sampler { return false }
   def rad=vks._textures.get(radiance,0)
   if !is_dict(rad) { return false }
   def rv=rad.get("view",0), ri=rad.get("image",0), rs=rad.get("sampler",0)
   if !rv || !ri || !rs { return false }
   if _gibs_device!=vks._device || _gibs_w!=w || _gibs_h!=h || _gibs_view!=view || _gibs_radiance_view!=rv {
      release()
      _gibs_device=vks._device _gibs_view=view _gibs_source=image _gibs_w=w _gibs_h=h
      _gibs_radiance_view=rv _gibs_radiance_image=ri
   }
   if _gibs_attempted { return _gibs_ready }
   _gibs_attempted=true
   _gibs_tw=int((w+15)/16) _gibs_th=int((h+15)/16)
   _gibs_cap=profile.env_int_cached("NY_UI_GIBS_CAPACITY",_gibs_max_pool,1,_gibs_max_pool)
   def bytes=_gibs_tile_off+4*_gibs_tw*_gibs_th
   def storage=buffers.mapped_commands(bytes)
   if !storage { return false }
   _gibs_buffer=load64_h(storage,0) _gibs_memory=load64_h(storage,8) _gibs_mapped=load64(storage,16)
   free(storage)
   _gibs_scratch=zalloc(272)
   ;; Each owner has key, subkey, previous epoch, generation, and matrix.
   _gibs_owners=zalloc(256*96)
   if !_gibs_mapped || !_gibs_scratch || !_gibs_owners { return false }
   memset(_gibs_mapped,0,bytes)
   store32(_gibs_mapped,_gibs_cap,0) store32(_gibs_mapped,_gibs_cap,32)
   for i in range(_gibs_cap) { store32(_gibs_mapped,i,_gibs_stack_off+4*i) }
   def int atlas_bytes=_gibs_tw*_gibs_th*16
   def atlas=buffers.create_gpu_storage_buffer(0,atlas_bytes,1)
   if !is_dict(atlas) { return false }
   _gibs_atlas_buffer=atlas.get("handle",0)
   _gibs_atlas_memory=atlas.get("memory",0)
   def props=zalloc(12)
   if !props { return false }
   get_physical_device_format_properties(vks._physical_device,97,props)
   def supported=(load32(props,4)&0x8001)==0x8001
   free(props)
   if !supported { return false }
   _gibs_atlas_slot=tex.create_texture_ex(2*_gibs_tw,_gibs_th,0,97,0,33071,33071,false)
   if _gibs_atlas_slot<0 || _gibs_atlas_slot>=1024 || !tex.bindless_sync_texture_slot(_gibs_atlas_slot) { return false }
   tex.set_texture_protected(_gibs_atlas_slot,true)
   _gibs_atlas_image=tex._texture_meta(_gibs_atlas_slot,"image",0)
   if !_gibs_atlas_image { return false }
   _gibs_ready=_gibs_init_pipeline(sampler,rs,bytes,atlas_bytes)
   _gibs_ready
}

fn begin_capture() {
   _gibs_count=0
   _gibs_epoch+=1
}

fn texture_id() int { _gibs_ready && _gibs_recorded ? _gibs_atlas_slot : -1 }

fn single_bone(ptr skin) int {
   "Certify the entire immutable part has one common nonzero joint. Mixed parts fail closed."
   if !skin { return -1 }
   single_bone_raw(skin_data.joints(skin),skin_data.weights(skin),skin_data.vertex_count(skin))
}

fn single_bone_raw(ptr ids,ptr weights,int count) int {
   if !ids || !weights || count<=0 { return -1 }
   mut int common=-1
   for v in range(count) {
      mut int joint=-1
      for k in range(4) {
         if load32_f32(weights,v*16+k*4)>0.000001 {
            def int candidate=load32(ids,v*16+k*4)
            if joint>=0 && candidate!=joint { return -1 }
            joint=candidate
         }
      }
      if joint<0 || (common>=0 && joint!=common) { return -1 }
      common=joint
   }
   common
}

fn joint_ptr(any pose) ?ptr {
   "Temporary joint matrix consumed by owner_id during this draw."
   if !_gibs_ready || !is_list(pose) || pose.len!=16 { return 0 }
   def ptr p=_gibs_scratch+96
   for k in range(16) { store32_f32(p,float(pose[k]),k*4) }
   p
}

fn owner_id(int key,int subkey,ptr model,?ptr joint=0,bool deforming=false) int {
   ;; Draw ordinal disambiguates repeated instances of the same mesh. A
   ;; changed draw key invalidates the slot generation before GPU reuse.
   if !_gibs_ready || !key || !model || _gibs_count>=255 { return 0 }
   _gibs_count+=1
   def id=_gibs_count
   def ptr p=_gibs_owners+96*id
   if load64(p,0)!=key || load64(p,8)!=subkey || load32(p,16)!=_gibs_epoch-1 ||
   load32(p,24)!=(joint ? 1 : 0) || (deforming && !joint) {
      store32(p,load32(p,20)+1,20)
   }
   store64(p,key,0) store64(p,subkey,8)
   store32(p,_gibs_epoch,16)
   store32(p,joint ? 1 : 0,24)
   if joint { simmd.mat4_mul_ptr(model,joint,p+32) }
   else { memcpy(p+32,model,64) }
   id
}

fn _gibs_barrier(any cb,int src,int dst,int src_access,int dst_access) {
   def ptr p=_gibs_scratch+72
   memset(p,0,24)
   store32(p,46,0) store32(p,src_access,16) store32(p,dst_access,20)
   cmd_pipeline_barrier(cb,src,dst,0,1,p,0,0,0,0)
}

fn record(any cb,ptr vp,bool radiance,f64 cx,f64 cy,f64 cz,f64 inner_half) bool {
   if !_gibs_ready || !cb || !vp { return false }
   ;; Stage all owner transforms directly into this frame's coherent slot. The
   ;; pipeline barrier below makes host writes visible to compute; batching
   ;; them here replaces up to 255 tiny 1x1x1 transform dispatches per frame.
   def ptr tslot = _gibs_mapped + _gibs_transform_off + (_gibs_epoch & 3) * (256 * 80)
   for id in range(1,_gibs_count+1) {
      def ptr owner=_gibs_owners+96*id
      def ptr dst=tslot + id * 80
      memcpy(dst,owner+32,64)
      store32(dst,_gibs_epoch,64)
      store32(dst,load32(owner,20),68)
      store32(dst,load32(owner,24),72)
      store32(dst,0,76)
   }
   def ptr pc=_gibs_scratch+96
   ;; The prior frame's compute and the color capture are on the graphics queue.
   _gibs_barrier(cb,0x800|0x4000|0x1000,0x800,0x40|0x4000|0x800,0x60)
   VkImageMemoryBarrierColor(_gibs_scratch,_gibs_source,0x1000,0x20,5,5)
   cmd_pipeline_barrier(cb,0x1000,0x800,0,0,0,0,0,1,_gibs_scratch)
   if radiance {
      VkImageMemoryBarrierColor(_gibs_scratch,_gibs_radiance_image,0x1000|0x800,0x20,5,5)
      cmd_pipeline_barrier(cb,0x1000,0x800,0,0,0,0,0,1,_gibs_scratch)
   }
   cmd_bind_pipeline(cb,1,_gibs_pipe)
   store64_h(pc,_gibs_set,0)
   cmd_bind_descriptor_sets(cb,1,_gibs_layout,0,1,pc,0,0)
   memset(pc,0,112)
   store32(pc,_gibs_epoch,80) store32(pc,_gibs_count,84)
   cmd_push_constants(cb,_gibs_layout,32,0,112,pc)
   cmd_dispatch(cb,1,1,1)
   _gibs_barrier(cb,0x800,0x800,0x40,0x60)
   memcpy(pc,vp,64)
   store32(pc,2,64) store32(pc,_gibs_w,68) store32(pc,_gibs_h,72)
   store32(pc,radiance ? 1 : 0,88)
   store32_f32(pc,cx,96) store32_f32(pc,cy,100) store32_f32(pc,cz,104)
   store32_f32(pc,max(0.01,inner_half),108)
   cmd_push_constants(cb,_gibs_layout,32,0,112,pc)
   cmd_dispatch(cb,_gibs_tw,_gibs_th,1)
   _gibs_barrier(cb,0x800,0x800,0x40,0x60)
   store32(pc,3,64)
   cmd_push_constants(cb,_gibs_layout,32,0,112,pc)
   cmd_dispatch(cb,_gibs_tw,_gibs_th,1)
   _gibs_barrier(cb,0x800,0x800,0x40,0x60)
   store32(pc,4,64)
   cmd_push_constants(cb,_gibs_layout,32,0,112,pc)
   cmd_dispatch(cb,80,1,1)
   _gibs_barrier(cb,0x800,0x800,0x40,0x60)
   store32(pc,5,64)
   cmd_push_constants(cb,_gibs_layout,32,0,112,pc)
   cmd_dispatch(cb,16,1,1)
   _gibs_barrier(cb,0x800,0x800,0x40,0x60)
   store32(pc,6,64)
   cmd_push_constants(cb,_gibs_layout,32,0,112,pc)
   cmd_dispatch(cb,_gibs_tw,_gibs_th,1)
   _gibs_barrier(cb,0x800,0x1000|0x4000,0x40,0x800|0x2000)
   def ptr region=_gibs_scratch+208
   VkImageMemoryBarrierColor(_gibs_scratch,_gibs_atlas_image,0x20,0x1000,5,7)
   cmd_pipeline_barrier(cb,0x80,0x1000,0,0,0,0,0,1,_gibs_scratch)
   memset(region,0,56)
   store32(region,1,16) store32(region,1,28)
   store32(region,_gibs_tw*2,44) store32(region,_gibs_th,48) store32(region,1,52)
   cmd_copy_buffer_to_image(cb,_gibs_atlas_buffer,_gibs_atlas_image,7,1,region)
   VkImageMemoryBarrierColor(_gibs_scratch,_gibs_atlas_image,0x1000,0x20,7,5)
   cmd_pipeline_barrier(cb,0x1000,0x80,0,0,0,0,0,1,_gibs_scratch)
   _gibs_recorded=true
   true
}

fn snapshot(bool inspect=false) dict {
   "Read GPU-completed counters. Explicit diagnostic only; never waits in the render pass."
   if !_gibs_recorded || vks.frame_open() || device_wait_idle(_gibs_device)!=0 { return {} }
   mut dict out={"free":load32(_gibs_mapped,0),"active":load32(_gibs_mapped,4),"spawned":load32(_gibs_mapped,8),
      "recycled":load32(_gibs_mapped,12),"retained":load32(_gibs_mapped,16),"dropped":load32(_gibs_mapped,20),
      "moved":load32(_gibs_mapped,24),"frame":load32(_gibs_mapped,28),"capacity":load32(_gibs_mapped,32),
      "owners":load32(_gibs_mapped,36),"errors":load32(_gibs_mapped,40),"tiles":_gibs_tw*_gibs_th,
      "inner":load32(_gibs_mapped,44),"outer":load32(_gibs_mapped,48),
      "gathered":load32(_gibs_mapped,52),"skinned":load32(_gibs_mapped,56),
      "overflow":load32(_gibs_mapped,60)}
   if inspect {
      mut list entries=[]
      mut list available=[]
      for i in range(load32(_gibs_mapped,0)) { available=available.append(load32(_gibs_mapped,_gibs_stack_off+4*i)) }
      for t in range(_gibs_tw*_gibs_th) {
         def slot=load32(_gibs_mapped,_gibs_tile_off+4*t)-1
         if slot<0 || slot>=_gibs_cap { continue }
         def ptr p=_gibs_mapped+_gibs_surfel_off+80*slot
         entries=entries.append({"tile":t,"slot":slot,"owner":load32(p,64),"birth":load32(p,76),
               "local":[load32_f32(p,0),load32_f32(p,4),load32_f32(p,8)],
               "world":[load32_f32(p,32),load32_f32(p,36),load32_f32(p,40)],
               "normal":[load32_f32(p,48),load32_f32(p,52),load32_f32(p,56)],"radius":load32_f32(p,44)})
      }
      mut list indexed=[]
      mut list cells=[]
      for c in range(20480) {
         mut int link=load32(_gibs_mapped,_gibs_heads_off+c*4)
         mut int n=0
         while link>0 && link<=_gibs_cap && n<_gibs_cap {
            indexed=indexed.append(link-1)
            cells=cells.append(c)
            link=load32(_gibs_mapped,_gibs_next_off+(link-1)*4)
            n+=1
         }
      }
      out["entries"]=entries out["available"]=available
      out["indexed"]=indexed out["cells"]=cells
   }
   out
}

fn trace() {
   if _gibs_recorded && _gibs_last_trace!=_gibs_epoch && profile.env_truthy_cached("NY_UI_GIBS_TRACE") {
      print("[studio:gibs]",snapshot())
      _gibs_last_trace=_gibs_epoch
   }
}
