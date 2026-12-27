;; Native screen-space renderer oracle. Run with:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_VK_VALIDATION=1 VK_LAYER_VALIDATE_SYNC=1 build/release/ny-full --run=jit --no-progress <this file>
use core
use core.os.render as gfx
use core.os.render.viewer.geometry.matrix as mat
use core.os.render.viewer.shared.utils as ru
use core.os.render.backend.vk.renderer as vr
use core.os.render.backend.vk.depth.hiz as hiz
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan as vk

def int W=161
def int H=119
def list ID=mat.mat4_identity()
def list VP=mat.mat4_perspective(1.04719755,float(W)/float(H),0.1,50.0)
def int WHITE=gfx.color_pack(1.0,1.0,1.0,1.0)
def int RED=gfx.color_pack(1.0,0.0,0.0,1.0)
def int BLACK=gfx.color_pack(0.0,0.0,0.0,1.0)
mut list allocated=[]

fn quad(list center,list right,list normal,f64 half_height,int color,int material,bool unlit=false) dict {
   def p=zalloc(6*64)
   def corners=[[-1.0,-1.0],[1.0,-1.0],[1.0,1.0],[-1.0,-1.0],[1.0,1.0],[-1.0,1.0]]
   for i in range(6) {
      def f64 u=float(corners[i][0]), v=float(corners[i][1])
      gfx.push_vertex(p+i*64,float(center[0])+u*float(right[0]),
         float(center[1])+v*half_height,float(center[2])+u*float(right[2]),
         0.0,0.0,WHITE,0,float(normal[0]),float(normal[1]),float(normal[2]))
   }
   mut m=gfx.mesh_create_cpu(p,6,false,{"unlit":unlit,"no_cull":true,"vc_mode":0})
   m["material_slab"]=ru.pack_material_slab({"base_color_u32":color,"material_u32":material,
         "double_sided":true,"unlit":unlit})
   allocated=allocated.append(m)
   m
}

fn setup_view() {
   gfx.set_view_proj(VP)
   gfx.set_model_matrix(ID)
   gfx.set_cam_pos(0.0,0.0,0.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   gfx.set_scene_lights([])
   vr.set_scene_unit_scale(1.0)
}

fn read_pixels() ptr {
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit native frame")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb)&&int(fb.get("width",0))==W&&int(fb.get("height",0))==H,"actual framebuffer extent")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"native pixels")
   p
}

fn compile_rect(str fragment) handle {
   def vs=gfx.compile_shader("""#version 450
layout(location=1) in vec2 uv;
void main(){gl_Position=vec4(uv.x*2.0-1.0,1.0-uv.y*2.0,0.0,1.0);}
""","vert")
      def fs=gfx.compile_shader(fragment,"frag")
      assert(vs&&fs,"compile native probe shader")
      def pipe=gfx.create_pipeline(vs,fs,3,0,0,0)
      vk.destroy_shader_module(vks._device,vs,0)
      vk.destroy_shader_module(vks._device,fs,0)
      assert(pipe,"probe pipeline")
      pipe
   }
   fn source_word(int x,int y) int {
      x==W-1&&y==H-1 ? 6553 : ((x*17+y*31)%257==0 ? 12345 : 50000)
   }
   fn check_hierarchy() {
      def source=compile_rect("""#version 450
layout(location=0) out vec4 color;
void main(){
   ivec2 p=ivec2(gl_FragCoord.xy);
   uint d=(p.x==160&&p.y==118)?6553u:((p.x*17+p.y*31)%257==0?12345u:50000u);
   color=vec4(float(d>>8u)/255.0,float(d&255u)/255.0,0,1);
}
""")
         def verify=compile_rect("""#version 450
#extension GL_EXT_nonuniform_qualifier : require
layout(set=0,binding=0) uniform sampler2D texSamplers[1024];
layout(push_constant) uniform Params {layout(offset=64) uint slot;} pc;
layout(location=0) out vec4 color;
void main(){
   ivec2 p=ivec2(gl_FragCoord.xy);
   int i=p.x+p.y*161;
   ivec2 extent=textureSize(texSamplers[nonuniformEXT(pc.slot)],0);
   if(i>=extent.x*extent.y){color=vec4(0,0,0,1);return;}
   float z=texelFetch(texSamplers[nonuniformEXT(pc.slot)],ivec2(i%extent.x,i/extent.x),0).r;
   color=vec4(z,z,z,1);
}
""")
            def ptr pc=zalloc(4)
            assert(gfx.begin_frame_clear(BLACK),"hierarchy frame")
            assert(vr.begin_geometry_pass(2),"view depth capture")
            assert(gfx.draw_shader_rect(0.0,0.0,float(W),float(H),source),"known packed depth")
            assert(vr.finish_geometry_pass(0,true),"real reduction")
            assert(hiz.texture_id()>=0,"native hierarchy available")
            store32(pc,hiz.texture_id(),0)
            assert(gfx.draw_shader_rect(0.0,0.0,float(W),float(H),verify,pc,4,64),"sample GPU min atlas")
            def ptr pixels=read_pixels()
            def int pitch=int((W+1)/2)
            mut int levels=0
            mut int row=0
            mut int step=1
            mut int w=W,h=H, checked=0, bad=0
            while w>1||h>1 {
               step*=2
               w=int((w+1)/2) h=int((h+1)/2)
               for y in range(h) {
                  for x in range(w) {
                     mut int closest=65535
                     for sy in range(y*step,int(min((y+1)*step,H))) {
                        for sx in range(x*step,int(min((x+1)*step,W))) {
                           closest=int(min(closest,source_word(sx,sy)))
                        }
                     }
                     def int expected=int(float(closest)*255.0/65535.0+0.5)
                     def int i=x+(row+y)*pitch
                     if int(abs(int(load8(pixels,i*4))-expected))>1 { bad+=1 }
                     checked+=1
                  }
               }
               row+=h levels+=1
            }
            print(["SSR min hierarchy cells",checked,levels,bad])
            assert(checked>6000&&levels>=7&&bad==0,"all actual odd-sized min hierarchy cells match the CPU oracle")
            free(pixels,pc)
            _=vk.device_wait_idle(vks._device)
            vk.destroy_pipeline(vks._device,source,0)
            vk.destroy_pipeline(vks._device,verify,0)
         }
         fn draw_pair(dict a,dict b) {
            setup_view()
            assert(gfx.draw_mesh(a),"draw receiver")
            assert(gfx.draw_mesh(b),"draw occluder")
         }
         fn ao_frame(dict plane,dict block,int mode,f64 strength) ptr {
            assert(gfx.begin_frame_clear(BLACK),"AO frame")
            assert(vr.begin_geometry_pass(2),"AO depth pass")
            draw_pair(plane,block)
            assert(vr.finish_geometry_pass(),"AO depth ready")
            gfx.clear_background(BLACK)
            setup_view()
            assert(vr.configure_lighting(ID,false,true,strength,0.0,0.0,0,3,0.0,0.0,1.0,0.0,
                  1.0,1.0,1.0,false,false,0.0,false,1.0,0.0,mode),"select native AO method")
            draw_pair(plane,block)
            read_pixels()
         }
         fn reflection_frame(dict mirror,dict target,bool hierarchy,bool reflect) ptr {
            assert(gfx.begin_frame_clear(BLACK),"reflection frame")
            assert(vr.begin_geometry_pass(2),"reflection depth")
            draw_pair(mirror,target)
            assert(vr.finish_geometry_pass(0,hierarchy),"reflection depth and hierarchy")
            assert((hiz.texture_id()>=0)==hierarchy,"select hierarchy or legacy traversal")
            assert(vr.begin_geometry_pass(3),"opaque radiance pass")
            draw_pair(mirror,target)
            assert(vr.finish_geometry_pass(),"reflection source ready")
            gfx.clear_background(BLACK)
            setup_view()
            assert(vr.configure_lighting(ID,false,true,0.0,0.0,0.0,0,0,0.0,0.0,1.0,0.0,
                  1.0,1.0,1.0,false,true,0.0,reflect,1.0),"reflection material binding")
            draw_pair(mirror,target)
            read_pixels()
         }
         gfx.set_backend_type(gfx.BACKEND_VK)
         assert(gfx.init_window(W,H,"Screen-space Vulkan pixels",0,false,false,1),"initialize native Vulkan")
         assert(gfx.vk_available(),"native Vulkan, no mock fallback")
         check_hierarchy()
         def plane=quad([0.0,0.0,-5.0],[4.5,0.0,0.0],[0.0,0.0,1.0],3.5,WHITE,0xff00)
         def block=quad([0.55,0.0,-4.55],[0.45,0.0,0.0],[0.0,0.0,1.0],0.65,WHITE,0xff00)
         def ptr unoccluded=ao_frame(plane,block,2,0.0)
         fn check_ao(ptr unoccluded,ptr p,int mode) {
            mut int dark=0,flat=0
            for y in range(H) {
               for x in range(W) {
                  def i=(y*W+x)*4
                  if int(load8(unoccluded,i))-int(load8(p,i))>3 { dark+=1 }
                  if x<12&&int(abs(int(load8(unoccluded,i))-int(load8(p,i))))>1 { flat+=1 }
               }
            }
            print(["AO pixels",mode,dark,flat])
            assert(dark>40&&flat==0,"AO darkens contacts, not flat remote receiver")
         }
         fn compare_ao(ptr a,ptr b,int a_mode,int b_mode) {
            mut int changed=0
            for i in range(W*H) {
               if int(abs(int(load8(a,i*4))-int(load8(b,i*4))))>2 { changed+=1 }
            }
            print(["AO methods differ",a_mode,b_mode,changed])
            assert(changed>30,"AO modes are distinct sampling/integration algorithms")
         }
         def ptr ssao=ao_frame(plane,block,0,1.8)
         def ptr hbao=ao_frame(plane,block,1,1.8)
         def ptr gtao=ao_frame(plane,block,2,1.8)
         check_ao(unoccluded,ssao,0)
         check_ao(unoccluded,hbao,1)
         check_ao(unoccluded,gtao,2)
         compare_ao(ssao,hbao,0,1)
         compare_ao(ssao,gtao,0,2)
         compare_ao(hbao,gtao,1,2)
         def mirror=quad([-0.8,0.0,-3.0],[0.30,0.0,-0.60],[0.89442719,0.0,0.4472136],0.85,WHITE,0x0dff)
         def target=quad([1.5,0.0,-4.0],[0.75,0.0,0.0],[0.0,0.0,1.0],1.2,RED,0xff00,true)
         def ptr baseline=reflection_frame(mirror,target,false,false)
         def ptr linear=reflection_frame(mirror,target,false,true)
         def ptr hierarchical=reflection_frame(mirror,target,true,true)
         mut int hits=0,linear_hits=0
         for y in range(20,99) {
            for x in range(25,75) {
               def i=(y*W+x)*4
               def int contrast=int(load8(baseline,i))-int(load8(baseline,i+1))
               if int(load8(hierarchical,i))-int(load8(hierarchical,i+1))-contrast>20 { hits+=1 }
               if int(load8(linear,i))-int(load8(linear,i+1))-contrast>20 { linear_hits+=1 }
            }
         }
         print(["SSR reflected red receiver pixels",hits,linear_hits])
         assert(hits>30,"hierarchical shader finds the actual red radiance target on the mirror")
         assert(linear_hits>0,"legacy reflection fallback remains usable")
         free(unoccluded,ssao,hbao,gtao,baseline,linear,hierarchical)
         _=vk.device_wait_idle(vks._device)
         for m in allocated {
            def ptr slab=m["material_slab"]
            free(slab)
            m["material_slab"]=0
            gfx.mesh_destroy(m)
         }
         gfx.shutdown()
         print("VULKAN-SCREEN-SPACE-PIXELS-OK")
