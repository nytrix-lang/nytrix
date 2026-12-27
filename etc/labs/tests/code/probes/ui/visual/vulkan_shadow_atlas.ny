;; Native directional shadow atlas and cascade oracle. Run with:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_VK_VALIDATION=1 VK_LAYER_VALIDATE_SYNC=1 build/release/ny-full --run=jit --no-progress <this file>
use core
use core.os.render as gfx
use core.os.render.viewer.geometry.matrix as mat
use core.os.render.viewer.shared.utils as ru
use core.os.render.backend.vk.renderer as vr
use core.os.render.backend.vk.lighting.shadows as atlas
use core.os.render.viewer.lighting.cascades as cascades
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
   fn expected_depth(int x,int y,int c) f64 {
      ((x+3*y+c*7)%17)<8 ? 0.25 : 0.75
   }
   fn verify_tile(handle verify,int c,bool variance,bool opened) {
      def step=1
      def dw=int((W+step-1)/step),dh=int((H+step-1)/step)
      def ptr pc=zalloc(8)
      store32(pc,atlas.texture_id(),0) store32(pc,c,4)
      if !opened { assert(gfx.begin_frame_clear(BLACK),"verify atlas tile frame") }
      assert(gfx.draw_shader_rect(0.0,0.0,float(W),float(H),verify,pc,8,64),"GPU atlas moment read")
      def ptr pixels=read_pixels()
      mut int bad=0, mixed=0
      for y in range(dh) {
         for x in range(dw) {
            def qx=int(min(x*step+int(step/2),W-1)),qy=int(min(y*step+int(step/2),H-1))
            mut f64 mean=expected_depth(qx,qy,c),mean2=mean*mean
            if variance {
               mean=0.0 mean2=0.0
               mut f64 sum=0.0
               for j in range(-2,3) {
                  for i in range(-2,3) {
                     def px=int(clamp(qx+i*step,0,W-1)),py=int(clamp(qy+j*step,0,H-1))
                     def f64 d=expected_depth(px,py,c)
                     def f64 weight=float((3-abs(i))*(3-abs(j)))
                     mean+=d*weight mean2+=d*d*weight sum+=weight
                  }
               }
               mean/=sum mean2/=sum
            }
            if mean2-mean*mean>0.01 { mixed+=1 }
            def off=(y*W+x)*4
            if abs(int(load8(pixels,off))-int(mean*255.0+0.5))>1 ||
            abs(int(load8(pixels,off+1))-int(mean2*255.0+0.5))>1 { bad+=1 }
         }
      }
      print(["SHADOW atlas tile",c,dw,dh,variance,bad,mixed])
      assert(bad==0,"GPU depth moments equal the filtered CPU reference")
      if variance { assert(mixed>0,"second moment preserves real depth variance") }
      free(pc,pixels)
   }
   fn check_atlas(bool variance) {
      def src=compile_rect("""#version 450
layout(push_constant) uniform Params {layout(offset=64) int cascade;} pc;
layout(location=0) out vec4 color;
void main(){
   ivec2 p=ivec2(gl_FragCoord.xy);
   float z=(p.x+3*p.y+7*pc.cascade)%17<8?0.25:0.75;
   uint d=uint(z*16777215.0+0.5);
   color=vec4(vec3(d>>16u,(d>>8u)&255u,d&255u)/255.0,1);
}
""")
         def verify=compile_rect("""#version 450
#extension GL_EXT_nonuniform_qualifier : require
layout(set=0,binding=0) uniform sampler2D texSamplers[1024];
layout(push_constant) uniform Params {layout(offset=64) uint slot; int cascade;} pc;
layout(location=0) out vec4 color;
void main(){
   ivec2 p=ivec2(gl_FragCoord.xy);
   ivec2 sz=ivec2(161,119);
   int row=pc.cascade*119;
   int planeHeight=3*119;
   if(any(greaterThanEqual(p,sz))){color=vec4(0,0,0,1);return;}
   float mean=texelFetch(texSamplers[nonuniformEXT(pc.slot)],p+ivec2(0,row),0).r;
   float mean2=texelFetch(texSamplers[nonuniformEXT(pc.slot)],p+ivec2(0,row+planeHeight),0).r;
   color=vec4(mean,mean2,0,1);
}
""")
            def ptr pc=zalloc(4)
            assert(gfx.begin_frame_clear(BLACK),"atlas geometry frame")
            for c in range(3) {
               assert(vr.begin_geometry_pass(1),"shadow capture")
               store32(pc,c,0)
               assert(gfx.draw_shader_rect(0.0,0.0,float(W),float(H),src,pc,4,64),"deterministic packed caster depth")
               assert(vr.finish_geometry_pass(0,false,c,variance),"cascade captured")
            }
            assert(atlas.texture_id()>=0,"all cascade tiles ready")
            verify_tile(verify,0,variance,true)
            verify_tile(verify,1,variance,false)
            verify_tile(verify,2,variance,false)
            free(pc)
            _=vk.device_wait_idle(vks._device)
            vk.destroy_pipeline(vks._device,src,0)
            vk.destroy_pipeline(vks._device,verify,0)
         }
         fn draw_pair(list vp,dict plane,dict block) {
            setup_view()
            gfx.set_view_proj(vp)
            assert(gfx.draw_mesh(plane),"receiver")
            assert(gfx.draw_mesh(block),"caster")
         }
         fn shadow_frame(dict plane,dict block,list light_vp,int mode,any plan,f64 diameter=0.0) ptr {
            assert(gfx.begin_frame_clear(BLACK),"shadow pixel frame")
            if mode>=0 {
               if mode>0 {
                  for c in range(3) {
                     assert(vr.begin_geometry_pass(1),"directional cascade")
                     def vp=c==0 ? plan["near"] : c==1 ? plan["mid"] : light_vp
                     draw_pair(vp,plane,block)
                     assert(vr.finish_geometry_pass(0,false,c,mode==2),"cascade complete")
                  }
                  assert(atlas.texture_id()>=0,"native cascade atlas published")
               } else {
                  assert(vr.begin_geometry_pass(1),"single shadow")
                  draw_pair(light_vp,plane,block)
                  assert(vr.finish_geometry_pass(),"single shadow captured")
               }
            }
            gfx.clear_background(BLACK)
            setup_view()
            assert(vr.configure_lighting(light_vp,mode>=0,false,0.0,0.0,0.0,0,0,0.6,0.0,0.8,2.0,
                  1.0,1.0,1.0,false,false,0.0,false,1.0,diameter,2,plan,int(max(0,mode))),"shadow scene binding")
            draw_pair(VP,plane,block)
            read_pixels()
         }
         fn verify_shadow(ptr clear,ptr shadow,int mode) {
            mut int dark=0,flat=0
            for y in range(20,99) {
               for x in range(12,75) {
                  def off=(y*W+x)*4
                  if int(load8(clear,off))-int(load8(shadow,off))>20 { dark+=1 }
                  if x<23&&abs(int(load8(clear,off))-int(load8(shadow,off)))>3 { flat+=1 }
               }
            }
            print(["SHADOW lit pixels",mode,dark,flat])
            assert(dark>70,"actual directional caster darkens receiver")
            assert(flat<15,"distant lit receiver stays lit")
         }
         gfx.set_backend_type(gfx.BACKEND_VK)
         assert(gfx.init_window(W,H,"Cascaded variance shadow pixels",0,false,false,1),"native Vulkan")
         assert(gfx.vk_available(),"no mock fallback")
         check_atlas(false)
         check_atlas(true)
         def plane=quad([0.0,0.0,-5.0],[3.5,0.0,0.0],[0.0,0.0,1.0],2.7,WHITE,0xff00)
         def block=quad([0.35,0.0,-3.6],[0.45,0.0,0.0],[0.0,0.0,1.0],0.65,WHITE,0xff00)
         def light_view=mat.mat4_look_at_xyz(6.0,0.0,3.0,0.0,0.0,-5.0,0.0,1.0,0.0)
         def light_vp=mat.mat4_mul(mat.mat4_ortho(-5.0,5.0,-5.0,5.0,1.0,20.0),light_view)
         def plan=cascades.plan(light_vp,VP,[-3.5,-2.7,-9.0],[3.5,2.7,-3.6],W,H)
         assert(is_dict(plan)&&float(plan["split0"])<float(plan["split1"]),"perspective split plan")
         print(["SHADOW splits",plan["split0"],plan["split1"],plan["blend0"],plan["blend1"]])
         ;; A software driver can spend more than the capture fence timeout
         ;; compiling the first lit pipeline. Warm it without a pending read.
         assert(gfx.begin_frame_clear(BLACK),"warm directional lighting")
         draw_pair(VP,plane,block)
         assert(gfx.end_frame(),"submit warmup")
         _=vk.device_wait_idle(vks._device)
         def ptr clear=shadow_frame(plane,block,light_vp,-1,0)
         def ptr single=shadow_frame(plane,block,light_vp,0,0)
         def ptr pcf=shadow_frame(plane,block,light_vp,1,plan)
         def ptr vsm=shadow_frame(plane,block,light_vp,2,plan)
         def ptr natural=shadow_frame(plane,block,light_vp,1,plan,0.53)
         def ptr wide=shadow_frame(plane,block,light_vp,0,0,8.0)
         verify_shadow(clear,natural,3)
         verify_shadow(clear,wide,4)
         verify_shadow(clear,single,0)
         verify_shadow(clear,pcf,1)
         verify_shadow(clear,vsm,2)
         mut int different=0
         for i in range(W*H) {
            if abs(int(load8(pcf,i*4))-int(load8(vsm,i*4)))>4 { different+=1 }
         }
         print(["SHADOW PCF vs variance pixels",different])
         assert(different>50,"variance and comparison filters differ on real penumbra")
         free(natural,wide)
         free(clear,single,pcf,vsm)
         _=vk.device_wait_idle(vks._device)
         for m in allocated {
            def ptr slab=m["material_slab"]
            free(slab)
            m["material_slab"]=0
            gfx.mesh_destroy(m)
         }
         gfx.shutdown()
         print("VULKAN-CASCADED-SHADOW-PIXELS-OK")
