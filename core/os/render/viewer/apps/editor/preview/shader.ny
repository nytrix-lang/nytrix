;; A single opt-in preview borrows the editor's renderer and texture cache.
;; The host drains its packet worker before replacing or releasing pipelines.
module core.os.render.viewer.apps.editor.preview.shader(rebuild, release, queue, valid, control_label, start, poll, pending, completed, diagnostic_rows)
use core
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.graphics.gpu.shader as shader
use core.os.render.backend.vk.state as vk
use core.os.render.backend.vk.vulkan as vulkan
use core.os.render.viewer.base.host.batch as batch
use core.os.render.backend.vk.pipeline as pipeline
use core.os (thread_spawn,thread_join,file_read,file_remove)
use core.os.atomic as atom
use core.os.path as path
use core.os.fs as fs
use core.os.subprocess (run_capture)

def vertex="""#version 450
layout(location=0) in vec3 position;
layout(location=1) in vec2 uv;
layout(location=0) out vec2 previewUV;
layout(push_constant) uniform View { mat4 vp; } view;
void main() {
    gl_Position = view.vp * vec4(position,1.0);
    previewUV = uv;
}
"""
mut ?handle pipe=0
mut ?handle device=0
mut ?handle pass_id=0
mut list controls=[]
mut str vertex_binary=""
mut int worker=0
mut dict job={}

fn diagnostic_rows(str log) list {
   mut rows=[]
   for line in str.split(log,"\n") {
      def prefix=str.find(line,"<stdin>:")
      if prefix<0 {
         if str.find(line," generated.")<0 && str.strip(line)!="" { rows=rows.append([line,-1]) }
         continue
      }
      def start=prefix+8
      def end=str.find_from(line,":",start)
      if end<0 { continue }
      def number=str.str_slice(line,start,end)
      def row=str.ascii_all_digit(number) ? int(number)-1 : -1
      rows=rows.append(["L"+number+"  "+str.strip(str.str_slice(line,end+1,line.len)),row])
   }
   rows
}

fn _join() dict {
   if !worker { return {} }
   _=thread_join(worker)
   atom.atomic_free(job["done"])
   def result=job.get("result",{})
   job={}
   worker=0
   result
}

fn pending() bool { worker>0 }

fn completed() bool { pending() && atom.atomic_load(job["done"])!=0 }

fn control_label(int i) str { controls.get(i,i==0 ? "X" : "Y") }

fn valid() bool { !!pipe && device==vk._device && pass_id==vk._render_pass }

fn _drop_pipeline() {
   if pipe && device && device==vk._device {
      gfx.renderer_wait_idle()
      vulkan.destroy_pipeline(device,pipe,0)
   }
   pipe=0
   device=0
   pass_id=0
   controls=[]
}

fn release() {
   _=_join()
   _drop_pipeline()
}

fn _compile(str source,str stage,str dest) dict {
   def result=run_capture("glslc",["-fshader-stage="+stage,"-o",dest,"-"],source,false)
   if !result.get("ok",false) {
      def log=str.strip(to_str(result.get("stdout","")))
      return {"error":log!="" ? log : "Could not run glslc"}
   }
   def binary=file_read(dest)
   is_ok(binary) ? {"binary":unwrap(binary)} : {"error":"Could not read the shader compiler output"}
}

fn _compile_program(str source,bool need_vertex) dict {
   def program=shader.preview_program(source)
   def mk=run_capture("mktemp",["-d",path.join(path.temp_dir(),"ny-preview-XXXXXX")],nil,false)
   def folder=str.strip(to_str(mk.get("stdout","")))
   if !mk.get("ok",false) || folder=="" { return {"error":"Could not create shader compiler scratch space"} }
   def dest=path.join(folder,"preview.spv")
   defer { _=file_remove(dest) _=fs.remove_dir(folder) }
   def fragment=_compile(program[0],"frag",dest)
   if fragment.contains("error") { return fragment }
   def result={"fragment":fragment["binary"],"controls":program[1]}
   if need_vertex {
      def base=_compile(vertex,"vert",dest)
      if base.contains("error") { return {"error":"Preview vertex compilation failed"} }
      result["vertex"]=base["binary"]
   }
   result
}

fn _compile_worker(dict request) {
   request["result"]=_compile_program(request["source"],request["need_vertex"])
   atom.atomic_store(request["done"],1)
}

fn _validate(str source) str {
   if !gfx.vk_available() || !vk._device || !vk._render_pass { return "Preview requires Vulkan" }
   if !str.str_contains(source,"mainImage") || str.str_contains(source,"#version") {
      return "Use void mainImage(out vec4 color, in vec2 pixel) without #version"
   }
   if str.str_contains(source,"layout") || str.str_contains(source,"#include") {
      return "Preview uses the built-in layout and inline source only"
   }
   ""
}

fn _install(dict result) str {
   if result.contains("error") { return result["error"] }
   if result.contains("vertex") { vertex_binary=result["vertex"] }
   def fs=pipeline.create_shader_module_from_binary(result.get("fragment",""))
   if !fs { return "Could not create the fragment module" }
   defer { vulkan.destroy_shader_module(vk._device,fs,0) }
   def vs=pipeline.create_shader_module_from_binary(vertex_binary)
   if !vs { return "Could not create the preview vertex module" }
   defer { vulkan.destroy_shader_module(vk._device,vs,0) }
   def next=gfx.create_pipeline(vs,fs,3,0,0,0)
   if !next { return "Vulkan pipeline creation failed" }
   _drop_pipeline()
   device=vk._device
   pass_id=vk._render_pass
   controls=result["controls"]
   pipe=next
   ""
}

fn rebuild(str path,str source) str {
   def error=_validate(source)
   if error!="" { return error }
   _install(_compile_program(source,vertex_binary==""))
}

fn start(str source,int revision) str {
   def error=_validate(source)
   if error!="" { return error }
   if pending() { return "A preview compile is already running" }
   def done=atom.atomic_i64()
   if !done { return "Could not start the shader compiler" }
   job={"source":source,"need_vertex":vertex_binary=="","done":done,"revision":revision}
   worker=thread_spawn(_compile_worker,job)
   if worker>0 { return "" }
   atom.atomic_free(done)
   job={}
   worker=0
   "Could not start the shader compiler"
}

fn poll(int revision) list {
   "Poll between frames after the host has drained any pending draw that references the old pipeline."
   if !completed() { return [] }
   def current=int(job["revision"])==revision
   def result=_join()
   current ? [_install(result)] : []
}

fn queue(f64 x,f64 y,f64 w,f64 h,f64 time,f64 a,f64 b,int texture,bool alpha) bool {
   if !valid() { return false }
   def any data=bytes_new_raw(32)
   if !data { return false }
   store32_f32(data,w,0)
   store32_f32(data,h,4)
   store32_f32(data,1.0,8)
   store32_f32(data,time,12)
   store32_f32(data,a,16)
   store32_f32(data,b,20)
   store32(data,texture>0 && texture<1024 ? texture : 0,24)
   store32(data,alpha ? 1 : 0,28)
   batch.queue_shader_rect(x,y,w,h,pipe,data,32)
}
