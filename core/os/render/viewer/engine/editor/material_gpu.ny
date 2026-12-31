;; Keep the optional WebGPU adapter alive across edits. The generated graphs
;; depend only on fragment position, so one UV tile serves every mesh instance.
module core.os.render.viewer.engine.editor.material_gpu(render_tile,close)
use core
use core.encoding as encoding
use core.os.io as pipe
use core.os.render.backend.vk.pipeline.cache as spv
use core.str as strings

;; Pass the worker directly to Python. Never import scripts from an open project.
def str _worker="""
import faulthandler, os, sys
# The host merges stderr into the response pipe. Isolate driver diagnostics.
with open(os.devnull, "wb") as null:
    os.dup2(null.fileno(), 2)
# Exit on a hung adapter or driver. The host sees EOF and can retry.
faulthandler.dump_traceback_later(15, exit=True)
try:
    import wgpu
    adapter = wgpu.gpu.request_adapter_sync(power_preference="low-power")
    device = adapter.request_device_sync()
    target = device.create_texture(size=(64,64,1), format="rgba8unorm",
        usage=wgpu.TextureUsage.RENDER_ATTACHMENT | wgpu.TextureUsage.COPY_SRC)
    vertex = device.create_shader_module(code='''
        @vertex fn main(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
            let p = array(vec2f(-1,-1),vec2f(3,-1),vec2f(-1,3));
            return vec4f(p[i],0,1);
        }''')
except Exception as exc:
    print("Unavailable", str(exc).splitlines()[0][:140], flush=True)
    sys.exit(1)
faulthandler.cancel_dump_traceback_later()
print("Ready", flush=True)
for line in sys.stdin.buffer:
    try:
        faulthandler.dump_traceback_later(10, exit=True)
        fmt, data = line.split()
        code = bytes.fromhex(data.decode())
        frag = device.create_shader_module(label="fragment",
            code=code if fmt == b"SPIR-V" else code.decode())
        pipeline = device.create_render_pipeline(layout="auto",
            vertex={"module":vertex,"entry_point":"main"},
            fragment={"module":frag,"entry_point":"main","targets":[{"format":"rgba8unorm"}]})
        encoder = device.create_command_encoder()
        render = encoder.begin_render_pass(color_attachments=[{
            "view":target.create_view(),"clear_value":(0,0,0,0),
            "load_op":"clear","store_op":"store"}])
        render.set_pipeline(pipeline)
        render.draw(3)
        render.end()
        device.queue.submit([encoder.finish()])
        pixels = device.queue.read_texture({"texture":target},
            {"bytes_per_row":256,"rows_per_image":64},(64,64,1))
        sys.stdout.buffer.write(b"RGBA"+bytes([10])+bytes(pixels))
        sys.stdout.buffer.flush()
    except Exception as exc:
        print("Shader rejected", str(exc).splitlines()[0][:140], flush=True)
    finally:
        faulthandler.cancel_dump_traceback_later()
"""
mut dict _child={}

fn close() {
   if _child.len>0 { _=pipe.close(_child) _child={} }
}

fn _failed(str reason) dict {
   close()
   {"error":reason=="" ? "GPU preview stopped. Check Python and wgpu." : reason}
}

fn render_tile(dict graph,str mode) dict {
   if graph.get("error","")!="" { return {"error":graph["error"]} }
   if !["WGSL","GLSL","SPIR-V"].contains(mode) { return {"error":"Unknown shader format"} }
   mut any code=graph.get(mode=="WGSL" ? "wgsl" : "glsl","")
   if !is_str(code) || code.len==0 || code.len>16384 { return {"error":"Invalid shader source"} }
   if mode=="SPIR-V" {
      def report={}
      code=spv.compile_source(code,"frag",report)
      if !code || code.len<20 || load32(code,0)!=0x07230203 {
         return {"error":report.get("error","SPIR-V requires glslc")}
      }
   }
   if _child.len==0 {
      def proc=pipe.spawn("python3",["python3","-P","-u","-c",_worker])
      if !is_dict(proc) { return {"error":"GPU preview requires Python and wgpu"} }
      _child=own(proc)
      def hello=strings.strip(pipe.recv_line(_child))
      if hello!="Ready" { return _failed(hello) }
   }
   if !is_ok(pipe.sendline(_child,mode+" "+encoding.hex_encode(code,code.len))) { return _failed("") }
   def reply=strings.strip(pipe.recv_line(_child))
   if reply!="RGBA" { return _failed(reply) }
   def pixels=bytes(16384)
   mut int off=0
   while off<16384 {
      def chunk=pipe.recv(_child,16384-off)
      if !is_str(chunk) || chunk.len==0 { return _failed("") }
      memcpy(ptr_add(pixels,off),chunk,chunk.len)
      off+=chunk.len
   }
   {"error":"","pixels":pixels}
}
