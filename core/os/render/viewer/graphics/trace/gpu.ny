;; Studio GPU path tracer. Traversal uses the same preorder BVH as the
;; reference tracer, including on devices without ray-query extensions.
module core.os.render.viewer.graphics.trace.gpu(features,create,upload,advance,release)
use core
use core.math.physics.bvh as tri
use core.os.render.backend.vk.compute.triangles as compute
use core.os.render.backend.vk.renderer (compute_available)
use core.os.render.backend.vk.state (_device,_physical_device)
use core.os.render.backend.vk.vulkan (get_physical_device_features2)
use core.os.render.viewer.graphics.trace.buckets as bucket

fn features() dict {
   "Physical-device support only. No optional feature is required by the compute kernel."
   if !_physical_device || !_device { return {} }
   def ptr p=zalloc(352)
   if !p { return {} }
   defer { free(p) }
   store32(p,1000059000,0) store64(p,p+256,8)
   store32(p,1000348013,256) store64(p,p+288,264)
   store32(p,1000150013,288)
   get_physical_device_features2(_physical_device,p)
   {"ray_query":load32(p,272)!=0,"acceleration_structure":load32(p,304)!=0}
}

fn _bytes(ptr tree) int { 4*(tri.nodes(tree)*9+tri.face_count(tree)*13) }

fn release(ptr ctx) {
   if !ctx { return }
   compute.release(load64(ctx,0))
   free(ctx)
}

fn upload(ptr ctx,ptr tree) bool {
   "Replace a posed snapshot without rebuilding the compute pipeline."
   if !ctx || !tree || tri.nodes(tree)<1 || _bytes(tree)>load64(ctx,8) { return false }
   def ptr buf=compute.triangles(load64(ctx,0))
   def int nodes=tri.nodes(tree)
   for i in range(nodes) {
      def int a=tri.BVH_ROOT+tri.stride*i
      for j in range(8) { store32_f32(buf,tri.read_f(tree,a+j),36*i+4*j) }
      def int skip=int((int(tri.read_f(tree,a+8))-tri.BVH_ROOT)/tri.stride)
      if skip<=i || skip>nodes { return false }
      store32_f32(buf,float(skip),36*i+32)
   }
   def ptr faces=buf+36*nodes
   for i in range(tri.face_count(tree)) {
      def int a=tri.face(tree,i)
      for j in range(12) { store32_f32(faces,tri.read_f(tree,a+j),52*i+4*j) }
      store32_f32(faces,float(int(tri.read_f(tree,a+12))&0xffffff),52*i+48)
   }
   store32(ctx,nodes,32+112)
   store64(ctx,tree,24)
   true
}

fn create(ptr tree,int w,int h) ptr {
   if !compute_available() || !tree || w<1 || h<1 || w>8192 || h>8192 || w*h>2097152 { return 0 }
   def ptr ctx=zalloc(160)
   if !ctx { return 0 }
   def int capacity=_bytes(tree)
   def ptr pair=compute.create_pair("etc/assets/shaders/studio_trace.comp.glsl",capacity,w*h*64)
   if !pair { free(ctx) return 0 }
   store64(ctx,pair,0) store64(ctx,capacity,8)
   store32(ctx,w,16) store32(ctx,h,20)
   if !upload(ctx,tree) { release(ctx) return 0 }
   ctx
}

fn advance(ptr ctx,ptr job) bool {
   "One progressive wave, starting from scratch after a camera or geometry reset."
   if !ctx || !job || bucket.finished(job) || bucket.filtering(job) || bucket.emissive_count(job)>0 || bucket.radiance_enabled(job) { return false }
   def int w=load32(ctx,16),h=load32(ctx,20)
   if w!=int(tri.read_f(job,6)) || h!=int(tri.read_f(job,7)) || load64(ctx,24)!=load64(job,40) { return false }
   def int wave=int(bucket.completed(job)/bucket.tiles(job))
   def ptr pc=ctx+32
   for i in range(16) { store32_f32(pc,tri.read_f(job,16+i),4*i) }
   for i in range(3) {
      store32_f32(pc,tri.read_f(job,48+i),64+4*i)
      store32_f32(pc,tri.read_f(job,57+i),80+4*i)
   }
   store32_f32(pc,tri.read_f(job,15),76)
   store32(pc,w,96) store32(pc,h,100) store32(pc,wave,104)
   store32(pc,int(tri.read_f(job,14)),108)
   store32(pc,int(tri.read_f(job,13)),116)
   def ptr pair=load64(ctx,0)
   if !compute.dispatch_pair(pair,pc,w,h) { return false }
   bucket.import_wave(job,compute.pixels(pair),wave)
}
