;; Keywords: render vulkan gpu pipeline os ui
;; Vulkan pipeline creation, binding, cache, and shader-stage setup.
;; References:
;; - core.os.render.backend.vk
;; - core.os.render
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render.backend.vk.pipeline(block_pipeline,block_grass_pipeline, block_tree_pipeline,prepare_shader_reload, release_shader_module_cache, _ensure_meadow_pipeline, meadow_pipelines_ready, warm_meadow_pipeline_step, meadow_pass_pipeline, release_meadow_passes, _shader_ui_source_text, small_triangle_shade_source,create_peel_flip_pipeline, release_blend_pipelines,create_instanced_pipeline,blend_op_pipeline, _ensure_lcd_pipelines, compile_glsl_to_spirv, create_shader_module_from_source, create_shader_module_from_binary, create_pipeline, create_pipeline_no_vertex_input, bind_pipeline, push_constants, shader_pc_bytes, _get_default_pipeline, _get_nocull_pipeline, _get_unlit_nocull_pipeline, _get_flip_pipeline, _get_flip_unlit_pipeline, _get_mesh_opaque_pipeline, _get_mesh_opaque_nocull_pipeline, _get_mesh_opaque_nocull_flip_pipeline, _get_mesh_opaque_unlit_pipeline, _get_mesh_opaque_unlit_nocull_pipeline, _get_mesh_opaque_unlit_nocull_flip_pipeline, _get_mesh_fast_opaque_pipeline, _get_mesh_fast_opaque_nocull_pipeline, _get_mesh_fast_opaque_flip_pipeline, _get_mesh_fast_opaque_nocull_flip_pipeline, _get_mesh_fast_env_opaque_pipeline, _get_mesh_fast_env_opaque_nocull_pipeline, _get_mesh_fast_env_opaque_flip_pipeline, _get_mesh_fast_env_opaque_nocull_flip_pipeline, _get_mesh_alpha_pipeline, _get_mesh_alpha_nocull_pipeline, _get_mesh_alpha_nocull_flip_pipeline, _get_mesh_alpha_unlit_pipeline, _get_mesh_alpha_unlit_nocull_pipeline, _get_mesh_alpha_unlit_nocull_flip_pipeline, _get_mesh_alpha_flip_pipeline, _get_mesh_alpha_unlit_flip_pipeline, _create_shader_module, _ensure_shader_binaries, _create_graphics_pipeline, _ensure_nocull_pipeline, _ensure_line_pipeline, _ensure_sdf_line_pipeline, _ensure_point_pipeline, _ensure_wire_pipeline, _ensure_circle_pipeline, _ensure_ring_pipeline, _ensure_rounded_rect_pipeline, _ensure_skybox_pipeline)
use core
use core.mem
use core.os (file_exists, file_read, file_remove, file_write, file_rename, ticks)
use core.os.path as ospath
use core.os.fs as osfs
use core.os.sys as sys
use core.os.process as proc
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.viewer.graphics.gpu.shader as shader_mod
use core.os.render.backend.vk.pipeline.cache as source_cache
use core.os.render.backend.vk.state
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.renderer (_flush)
use core.os.render.backend.vk.utils (_dbg_handle)
use core.common as common
use core.str (to_hex, strip)
use core.math.hash as shader_hash
use core.os.subprocess as subprocess

def _SHADER_PC_BYTES = 256
def _VK_TOPO_POINTS = 0
def _VK_TOPO_LINES = 1
def _VK_TOPO_TRIANGLES = 3
def _VK_CULL_NONE = 0
def _VK_CULL_BACK = 0x00000002
def _VK_FRONT_DEFAULT = 0
def _VK_FRONT_FLIPPED = 1
def _VK_POLYGON_FILL = 0
def _VK_POLYGON_LINE = 1
def _PIPE_BLEND_OPAQUE = 0
def _PIPE_BLEND_UI = 1
def _PIPE_BLEND_ALPHA = 2
def _PIPE_BLEND_FACTORS = 0x10000

;; With _PIPE_BLEND_FACTORS: blend the color only, keep the destination alpha.
def _PIPE_BLEND_KEEP_ALPHA = 0x100

;; Porter-Duff operator pipelines, built on first use. Typed handles are
;; kept in typed globals: a handle stored in a list can read back mangled.
mut ?handle _blend_pipe_1 = 0
mut ?handle _blend_pipe_2 = 0
mut ?handle _blend_pipe_3 = 0
mut ?handle _blend_pipe_4 = 0
mut ?handle _blend_pipe_5 = 0
mut ?handle _blend_pipe_6 = 0
mut ?handle _blend_pipe_7 = 0
mut ?handle _blend_pipe_8 = 0
mut ?handle _blend_pipe_9 = 0
mut ?handle _blend_pipe_10 = 0

fn _blend_pipe_get(int op) ?handle {
   if op == 1 { return _blend_pipe_1 }
   if op == 2 { return _blend_pipe_2 }
   if op == 3 { return _blend_pipe_3 }
   if op == 4 { return _blend_pipe_4 }
   if op == 5 { return _blend_pipe_5 }
   if op == 6 { return _blend_pipe_6 }
   if op == 7 { return _blend_pipe_7 }
   if op == 8 { return _blend_pipe_8 }
   if op == 9 { return _blend_pipe_9 }
   if op == 10 { return _blend_pipe_10 }
   0
}

fn _blend_pipe_set(int op, ?handle p) any {
   if op == 1 { _blend_pipe_1 = p }
   elif op == 2 { _blend_pipe_2 = p }
   elif op == 3 { _blend_pipe_3 = p }
   elif op == 4 { _blend_pipe_4 = p }
   elif op == 5 { _blend_pipe_5 = p }
   elif op == 6 { _blend_pipe_6 = p }
   elif op == 7 { _blend_pipe_7 = p }
   elif op == 8 { _blend_pipe_8 = p }
   elif op == 9 { _blend_pipe_9 = p }
   elif op == 10 { _blend_pipe_10 = p }
   0
}

fn _vk_blend_factor(int code) int {
   ;; core.os.render.blend_factors codes -> VkBlendFactor.
   if code == 1 { return 1 }
   if code == 2 { return 6 }
   if code == 3 { return 7 }
   if code == 4 { return 8 }
   if code == 5 { return 9 }
   if code == 6 { return 4 }
   if code == 7 { return 5 }
   if code == 8 { return 2 }
   if code == 9 { return 3 }
   0
}

;; Pipelines for set_blend_factors pairs: 100 raw slots indexed by
;; source * 10 + destination (raw memory, so the handles stay untagged).
mut ptr _blend_custom_pipes = 0

fn blend_op_pipeline(int op, int fsrc_code, int fdst_code) ?handle {
   "Returns the unlit 2D triangle pipeline that blends with the given premultiplied factors(codes from core.os.render.blend_factors) for operator `op`, building it once."
   if op == 11 { return _blend_custom_pipeline(fsrc_code, fdst_code) }
   if op <= 0 || op > 10 { return 0 }
   def ?handle have = _blend_pipe_get(op)
   if have { return have }
   if !_mesh_pipeline_ready_basic() { return 0 }
   def int enc = _PIPE_BLEND_FACTORS | (_vk_blend_factor(fsrc_code) << 4) | _vk_blend_factor(fdst_code)
   def ?handle pipe = _create_pipeline_ex(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0, 1.0, enc)
   _blend_pipe_set(op, pipe)
   pipe
}

fn _ensure_lcd_pipelines() bool {
   if _lcd_attenuate_pipeline && _lcd_ink_pipeline { return true }
   if !_mesh_pipeline_ready_basic() { return false }
   if !_lcd_attenuate_pipeline {
      ;; ZERO / ONE_MINUS_SRC_COLOR
      def blend = _PIPE_BLEND_FACTORS | _PIPE_BLEND_KEEP_ALPHA | 3
      _lcd_attenuate_pipeline = _create_pipeline_ex(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0, 1.0, blend)
   }
   if !_lcd_ink_pipeline {
      ;; ONE / ONE
      def blend = _PIPE_BLEND_FACTORS | _PIPE_BLEND_KEEP_ALPHA | (1 << 4) | 1
      _lcd_ink_pipeline = _create_pipeline_ex(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0, 1.0, blend)
   }
   _lcd_attenuate_pipeline && _lcd_ink_pipeline
}

fn _blend_custom_pipeline(int fsrc_code, int fdst_code) ?handle {
   if fsrc_code < 0 || fsrc_code > 9 || fdst_code < 0 || fdst_code > 9 { return 0 }
   if !_blend_custom_pipes {
      _blend_custom_pipes = malloc(100 * 8)
      if !_blend_custom_pipes { return 0 }
      memset(_blend_custom_pipes, 0, 100 * 8)
   }
   def int slot = (fsrc_code * 10 + fdst_code) * 8
   def ?handle have = load64(_blend_custom_pipes, slot)
   if have { return have }
   if !_mesh_pipeline_ready_basic() { return 0 }
   def int enc = _PIPE_BLEND_FACTORS | _PIPE_BLEND_KEEP_ALPHA | (_vk_blend_factor(fsrc_code) << 4) | _vk_blend_factor(fdst_code)
   def ?handle pipe = _create_pipeline_ex(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0, 1.0, enc)
   store64(_blend_custom_pipes, pipe, slot)
   pipe
}

fn release_blend_pipelines(?handle already_destroyed=0) {
   "Destroy lazy Porter-Duff pipelines before VkDevice shutdown. The current
   renderer target can be one of these handles and may already have been
   destroyed by the primary pipeline list. Skip that one to avoid double
   destruction, but release all other cached variants and the raw slab."
   for op in range(1,11) {
      def ?handle p=_blend_pipe_get(op)
      if p && p!=already_destroyed { destroy_pipeline(_device,p,0) }
      _blend_pipe_set(op,0)
   }
   if _blend_custom_pipes {
      for i in range(100) {
         def ?handle p=load64_h(_blend_custom_pipes,i*8)
         if p && p!=already_destroyed { destroy_pipeline(_device,p,0) }
      }
      free(_blend_custom_pipes)
      _blend_custom_pipes=0
   }
}

fn _max_textures_value() int { 4096 }

fn _vk_descriptor_combined_image_sampler() int { 1 }

fn _vk_descriptor_uniform_buffer() int { 6 }

fn _vk_shader_stage_vertex() int { 0x00000001 }

fn _vk_shader_stage_fragment() int { 0x00000010 }

fn shader_pc_bytes() int {
   "Return the Vulkan shader push-constant byte size."
   _SHADER_PC_BYTES
}

fn _pipe_alloc(int size) ?ptr {
   def p = zalloc(size)
   if !p { panic("vulkan pipeline allocation failed") }
   p
}

fn _write_default_vertex_binding_desc(any binding_desc) any {
   store32(binding_desc, 0, 0)
   store32(binding_desc, _VKR_VERT_STRIDE, 4)
   store32(binding_desc, 0, 8)
}

fn _write_vertex_attr(any attr_desc, int loc, int format, int off) any {
   def base = loc * 16
   store32(attr_desc, loc, base)
   store32(attr_desc, 0, base + 4)
   store32(attr_desc, format, base + 8)
   store32(attr_desc, off, base + 12)
}

fn _write_default_vertex_attr_desc(any attr_desc) any {
   _write_vertex_attr(attr_desc, 0, 106, _VKR_OFF_X)
   _write_vertex_attr(attr_desc, 1, 103, _VKR_OFF_U)
   _write_vertex_attr(attr_desc, 2, 37, _VKR_OFF_C)
   _write_vertex_attr(attr_desc, 3, 98, _VKR_OFF_TEX)
   _write_vertex_attr(attr_desc, 4, 106, _VKR_OFF_NX)
   _write_vertex_attr(attr_desc, 5, 109, _VKR_OFF_TX)
   _write_vertex_attr(attr_desc, 6, 103, _VKR_OFF_U2)
}

mut _shader_ui_source_root_cache = ""

fn _pipe_deep_trace_enabled() bool {
   ui_profile.debug_deep_enabled()
}

fn _pipe_log_ms(str stage, any t0) f64 {
   if !_pipe_deep_trace_enabled() { return 0.0 }
   def ms = ui_profile.elapsed_ms(t0)
   ui_profile.print_line("vk:pipe", stage + "=" + to_str(ms) + "ms")
   ms
}

fn _shader_ui_dir() str { "etc/assets/shaders" }

fn _shader_ui_source_root() str {
   if is_str(_shader_ui_source_root_cache) && _shader_ui_source_root_cache.len > 0 { return _shader_ui_source_root_cache }
   def env_dir = common.env_trim("NY_UI_SHADER_DIR")
   if env_dir.len > 0 && osfs.is_dir(env_dir) {
      _shader_ui_source_root_cache = ospath.normalize(env_dir)
      return _shader_ui_source_root_cache
   }
   def repo_dir = ospath.resolve_repo_asset(_shader_ui_dir())
   if osfs.is_dir(repo_dir) {
      _shader_ui_source_root_cache = ospath.normalize(repo_dir)
      return _shader_ui_source_root_cache
   }
   _shader_ui_source_root_cache = repo_dir
   _shader_ui_source_root_cache
}

fn _shader_ui_source_path(str name) str { ospath.join(_shader_ui_source_root(), name) }

fn _shader_ui_source_text(str name) str {
   def path = _shader_ui_source_path(name)
   def trace_shader = _shader_trace_enabled()
   def source_exists = file_exists(path)
   if trace_shader { ui_profile.print_line("vk:shader", "source_probe=" + path + " exists=" + to_str(source_exists)) }
   if source_exists {
      match file_read(path) {
         ok(txt) -> {
            if trace_shader { ui_profile.print_line("vk:shader", "source_read=" + path + " ok=true") }
            if is_str(txt) && txt.len > 0 {
               if trace_shader { ui_profile.print_line("vk:shader", "source=" + path + " bytes=" + to_str(txt.len) + " hash=0x" + to_hex(shader_mod.shader_hash32(txt))) }
               ;; Expand the shared header before hashing. A change to a transfer
               ;; function must invalidate both the sky and material variants.
               if name == "lit.frag.glsl" || name == "sky.frag.glsl" || name == "meadow.glsl" {
                  def display = _shader_ui_source_text("display.glsl")
                  if display.len == 0 { return "" }
                  mut expanded=replace(txt, "#include \"display.glsl\"", display)
                  if name!="lit.frag.glsl" {
                     for part in ["air.glsl","clouds.glsl","isle.glsl"] {
                        def line="#include \""+part+"\""
                        if str_contains(expanded,line) { expanded=replace(expanded,line,_shader_ui_source_text(part)) }
                     }
                  }
                  if name == "lit.frag.glsl" {
                     for part in ["air.glsl","clouds.glsl","sunfilter.glsl","suncascade.glsl","portal.glsl"] {
                        def shared=_shader_ui_source_text(part)
                        if shared.len==0 { return "" }
                        expanded=replace(expanded,"#include \""+part+"\"",shared)
                     }
                     ;; Include the conditional small-raster helpers in the
                     ;; hashed/cached source too, so no unresolved #include
                     ;; remains in the default variant and shader-cache keys
                     ;; can be reused.
                     def small_begin = _shader_ui_source_text("rasterhead.glsl")
                     def small_end = _shader_ui_source_text("rastertail.glsl")
                     if small_begin.len > 0 {
                        expanded = replace(expanded, "#include \"rasterhead.glsl\"", small_begin)
                     }
                     if small_end.len > 0 {
                        expanded = replace(expanded, "#include \"rastertail.glsl\"", small_end)
                     }
                     mut defs=""
                     if common.env_truthy("NY_VK_BRANCHLESS_OFF") { defs+="\n#define NY_VK_BRANCHLESS_OFF 1" }
                     if common.reverse_depth() { defs+="\n#define NY_VK_REVERSE_Z 1" }
                     if common.env_truthy("NYTRIX_VK_STIPPLE") { defs+="\n#define NY_VK_STIPPLE 1" }
                     if common.env_truthy("NYTRIX_VK_DEPTH_PEEL") { defs+="\n#define NY_VK_DEPTH_PEEL 1" }
                     def far=ui_profile.env_int_cached("NYTRIX_VK_FOG_FAR",0,0,1000000)
                     if far>0 {
                        def r=ui_profile.env_int_cached("NYTRIX_VK_FOG_R",100,0,255)
                        def g=ui_profile.env_int_cached("NYTRIX_VK_FOG_G",115,0,255)
                        def b=ui_profile.env_int_cached("NYTRIX_VK_FOG_B",135,0,255)
                        def near=ui_profile.env_int_cached("NYTRIX_VK_FOG_NEAR_PERCENT",75,0,95)
                        defs+="\n#define NY_VK_FOG_FAR float("+to_str(far)+")"
                        defs+="\n#define NY_VK_FOG_NEAR_FRACTION (float("+to_str(near)+")/100.0)"
                        defs+="\n#define NY_VK_FOG_COLOR vec3(float("+to_str(r)+")/255.0,float("+
                        to_str(g)+")/255.0,float("+to_str(b)+")/255.0)"
                     }
                     if defs.len>0 { return replace(expanded,"#version 450","#version 450"+defs) }
                  }
                  if name=="meadow.glsl" && common.reverse_depth() { return replace(expanded,"#version 450","#version 450\n#define NY_VK_REVERSE_Z 1") }
                  return expanded
               }
               return txt
            }
            if trace_shader {
               def source_shape = is_str(txt) ? "string:" + to_str(txt.len) : "non-string"
               ui_profile.print_line("vk:shader", "source_empty_or_non_string=" + path + " value=" + source_shape)
            }
         }
         err(code) -> {
            if trace_shader { ui_profile.print_line("vk:shader", "source_read=" + path + " ok=false error=" + to_str(code)) }
         }
      }
   }
   ui_profile.print_line("vk:shader", "missing source=" + path + " root=" + _shader_ui_source_root())
   ""
}

mut int _shader_trace_gen = -1
mut bool _shader_trace_on = false

fn _shader_trace_enabled() bool {
   def int gen = ui_profile.env_generation()
   if gen != _shader_trace_gen {
      _shader_trace_gen = gen
      _shader_trace_on = ui_profile.env_truthy_cached("NY_UI_SHADER_TRACE")
   }
   _shader_trace_on
}

fn small_triangle_shade_source() str {
   ;; Use the exact same expanded material shader and display transform
   ;; (including runtime shader switches) as the hardware pipeline.
   def material=_shader_ui_source_text("lit.frag.glsl")
   def begin=_shader_ui_source_text("rasterhead.glsl")
   def end=_shader_ui_source_text("rastertail.glsl")
   if material.len==0 || begin.len==0 || end.len==0 { return "" }
   def expanded=replace(replace(material,"#include \"rasterhead.glsl\"",begin),
      "#include \"rastertail.glsl\"",end)
   replace(expanded,"#version 450","#version 450\n#define NY_SMALL_RASTER_SHADE 1")
}

comptime template _shader_cache_path_getter(name, file_name){
   fn ${name}() str { ospath.join(ospath.cache_dir(), file_name) }
}

comptime emit _shader_cache_path_getter(_shader_points_spv, "nytrix_lit.vert.spv")
comptime emit _shader_cache_path_getter(_shader_frag_spv, "nytrix_lit.v29.frag.spv")
comptime emit _shader_cache_path_getter(_shader_fast_frag_spv, "nytrix_lit_fast.v29.frag.spv")
comptime emit _shader_cache_path_getter(_shader_fast_env_frag_spv, "nytrix_lit_fast_env.v29.frag.spv")
comptime emit _shader_cache_path_getter(_shader_block_frag_spv, "nytrix_blocks.frag.spv")
comptime emit _shader_cache_path_getter(_shader_block_vert_spv, "nytrix_blocks.vert.spv")
comptime emit _shader_cache_path_getter(_shader_block_veil_spv, "nytrix_blocks_veil.frag.spv")
comptime emit _shader_cache_path_getter(_shader_block_over_spv, "nytrix_blocks_veil.vert.spv")
comptime emit _shader_cache_path_getter(_shader_block_grass_spv, "nytrix_blocks_grass.vert.spv")
comptime emit _shader_cache_path_getter(_shader_block_tree_vert_spv, "nytrix_blocks_tree.vert.spv")
comptime emit _shader_cache_path_getter(_shader_block_tree_frag_spv, "nytrix_blocks_tree.frag.spv")
comptime emit _shader_cache_path_getter(_shader_block_fade_spv, "nytrix_blocks_fade.frag.spv")
comptime emit _shader_cache_path_getter(_shader_flat_frag_spv, "nytrix_lit_flat.v29.frag.spv")
comptime emit _shader_cache_path_getter(_shader_sdf_spv, "nytrix_sdf.vert.spv")
comptime emit _shader_cache_path_getter(_shader_sky_vert_spv, "nytrix_sky.v3.vert.spv")
comptime emit _shader_cache_path_getter(_shader_sky_frag_spv, "nytrix_sky.v3.frag.spv")
comptime emit _shader_cache_path_getter(_shader_meadow_vert_spv, "nytrix_meadow.vert.spv")
comptime emit _shader_cache_path_getter(_shader_meadow_frag_spv, "nytrix_meadow.frag.spv")
comptime emit _shader_cache_path_getter(_shader_circle_spv, "nytrix_circle.frag.spv")
comptime emit _shader_cache_path_getter(_shader_sdf_line_spv, "nytrix_line.frag.spv")
comptime emit _shader_cache_path_getter(_shader_ring_spv, "nytrix_ring.frag.spv")
comptime emit _shader_cache_path_getter(_shader_rounded_rect_spv, "nytrix_rounded_rect.frag.spv")

fn _shader_temp(str parent) str {
   def r = subprocess.run_capture("mktemp", ["-d", ospath.join(parent, ".ny-shader-XXXXXX")], nil, false)
   if !r.get("ok", false) { return "" }
   strip(to_str(r.get("stdout", "")))
}

fn _read_shader_file(str path) str {
   match file_read(path) {
      ok(bytes) -> { return bytes }
      err(_) -> { return "" }
   }
}

fn _compile_shader_spv(str source, str stage_ext, str out_spv) str {
   if stage_ext != "vert" && stage_ext != "frag" && stage_ext != "comp" && stage_ext != "geom" && stage_ext != "tesc" && stage_ext != "tese" && stage_ext != "rgen" && stage_ext != "rchit" && stage_ext != "rahit" && stage_ext != "rmiss" && stage_ext != "rint" && stage_ext != "rcall" && stage_ext != "task" && stage_ext != "mesh" { return "" }
   def tmp_dir = _shader_temp(ospath.dirname(out_spv))
   if tmp_dir.len == 0 { return "" }
   def tmp_src = ospath.join(tmp_dir, "shader." + stage_ext)
   def tmp_spv = ospath.join(tmp_dir, "shader.spv")
   defer { _ = file_remove(tmp_src)  _ = file_remove(tmp_spv)  _ = osfs.remove_dir(tmp_dir) }
   if !_write_tmp_text_file(tmp_src, source) { return "" }
   def rc = proc.run("glslc", ["glslc", "-fshader-stage=" + stage_ext, tmp_src, "-o", tmp_spv])
   if rc != 0 { return "" }
   def binary = _read_shader_file(tmp_spv)
   if binary.len < 20 { return "" }
   def digest = shader_hash.sha256_hex(binary)
   if !is_ok(file_rename(tmp_spv, out_spv)) { return "" }
   digest
}

fn _shader_recompile_forced() bool {
   ui_profile.env_truthy_cached("NY_UI_SHADER_RECOMPILE")
}

mut str _shader_compiler_version = ""

fn _shader_compile_cached(str source, str stage_ext, str out_spv) bool {
   if _shader_compiler_version.len == 0 {
      def version = subprocess.run_capture("glslc", ["--version"], nil, false)
      if !version.get("ok", false) { return false }
      _shader_compiler_version = to_str(version.get("stdout", ""))
   }
   def sig = shader_hash.sha256_hex("ny-shader-v2|glslc|-fshader-stage=" + stage_ext + "|" + _shader_compiler_version + "|" + source)
   def sig_path = out_spv + ".hash"
   if !_shader_recompile_forced() && file_exists(out_spv) && file_exists(sig_path) {
      def signature = _read_shader_file(sig_path)
      def binary = _read_shader_file(out_spv)
      if binary.len >= 20 && signature == sig + ":" + shader_hash.sha256_hex(binary) { return true }
   }
   def digest = _compile_shader_spv(source, stage_ext, out_spv)
   if digest.len == 0 { return false }
   def tmp_dir = _shader_temp(ospath.dirname(out_spv))
   if tmp_dir.len == 0 { return false }
   def tmp_sig = ospath.join(tmp_dir, "signature")
   defer { _ = file_remove(tmp_sig)  _ = osfs.remove_dir(tmp_dir) }
   if !is_ok(file_write(tmp_sig, sig + ":" + digest)) { return false }
   is_ok(file_rename(tmp_sig, sig_path))
}

mut ?handle _sdf_vert_module_cache = 0
mut ?handle _sdf_vert_module_device = 0
mut ?handle _frag_flat_module = 0
mut ?handle _frag_flat_device = 0

fn _sdf_vert_module() ?handle {
   if _sdf_vert_module_cache && _sdf_vert_module_device == _device { return _sdf_vert_module_cache }
   _sdf_vert_module_cache = _create_shader_module(_shader_sdf_spv())
   _sdf_vert_module_device = _device
   _sdf_vert_module_cache
}

fn _ensure_sdf_shader_binary() bool {
   def _t_sdf = _pipe_deep_trace_enabled() ? ticks() : 0
   def vert_src_sdf = _shader_ui_source_text("sdf.vert.glsl")
   if vert_src_sdf.len <= 0 { return false }
   if !_shader_compile_cached(vert_src_sdf, "vert", _shader_sdf_spv()) { return false }
   _pipe_log_ms("compile_sdf_vert", _t_sdf)
   true
}

fn _ensure_sky_shader_binaries() bool {
   def vert_src_sky = _shader_ui_source_text("sky.vert.glsl")
   if vert_src_sky.len <= 0 { return false }
   def _t_sky_vert = _pipe_deep_trace_enabled() ? ticks() : 0
   if !_shader_compile_cached(vert_src_sky, "vert", _shader_sky_vert_spv()) { return false }
   _pipe_log_ms("compile_sky_vert", _t_sky_vert)
   def frag_src_sky = _shader_ui_source_text("sky.frag.glsl")
   if frag_src_sky.len <= 0 { return false }
   def _t_sky_frag = _pipe_deep_trace_enabled() ? ticks() : 0
   if !_shader_compile_cached(frag_src_sky, "frag", _shader_sky_frag_spv()) { return false }
   _pipe_log_ms("compile_sky_frag", _t_sky_frag)
   true
}

fn _write_tmp_text_file(any path, any content) bool {
   if !path || !is_str(path) { return false }
   is_ok(file_write(str(path), content))
}

fn compile_glsl_to_spirv(str source, str stage_ext) any {
   "Compiles GLSL source string to SPIR-V bytes using glslc."
   source_cache.compile_source(source,stage_ext)
}

fn create_shader_module_from_source(str source, str stage_ext) ?handle {
   "Compiles GLSL source and creates a Vulkan shader module."
   def spirv = compile_glsl_to_spirv(source, stage_ext)
   if !spirv { return 0 }
   def size = spirv.len
   mut ci = _pipe_alloc(128)
   store32(ci, 16, 0)
   store64_h(ci, size, 24)
   store64_h(ci, spirv, 32)
   mut mod_ptr = _pipe_alloc(8)
   def res = create_shader_module(_device, ci, 0, mod_ptr)
   free(ci)
   if res != 0 { free(mod_ptr) return 0 }
   def mod = load64_h(mod_ptr, 0)
   free(mod_ptr)
   mod
}

fn create_shader_module_from_binary(str code) ?handle {
   if code.len<20 || code.len%4!=0 || load32(code,0)!=0x07230203 { return 0 }
   def ci = _pipe_alloc(128)
   store32(ci, 16, 0)
   store64_h(ci, code.len, 24)
   store64_h(ci, code, 32)
   def result = _pipe_alloc(8)
   def rc = create_shader_module(_device, ci, 0, result)
   def mod = rc!=0 ? 0 : load64_h(result, 0)
   free(ci, result)
   mod
}

fn _create_pipeline_ex(?handle vert_mod, ?handle frag_mod, int topology=_VK_TOPO_TRIANGLES, int depth_test=1, int depth_write=1, int cull_mode=_VK_CULL_NONE, int front_face=_VK_FRONT_DEFAULT, int depth_bias=0, int depth_clamp=0, f64 line_width=1.0, int blend_enable=_PIPE_BLEND_UI, int polygon_mode=_VK_POLYGON_FILL, int vertex_input=1) ?handle {
   "Creates a custom graphics pipeline."
   mut main_str = _pipe_alloc(8)
   strcpy(main_str, "main")
   def s1 = VkPipelineShaderStageCreateInfo(1, vert_mod, main_str)
   def s2 = VkPipelineShaderStageCreateInfo(16, frag_mod, main_str)
   mut stages = _pipe_alloc(96)
   memcpy(stages, s1, 48)
   memcpy(stages + 48, s2, 48)
   def pipe_layout = _pipeline_layout
   mut vi = 0
   mut binding_desc = 0
   mut attr_desc = 0
   if vertex_input != 0 {
      def instanced = vertex_input == 2
      binding_desc = _pipe_alloc(instanced ? 24 : 12)
      _write_default_vertex_binding_desc(binding_desc)
      attr_desc = _pipe_alloc(instanced ? 176 : 112)
      _write_default_vertex_attr_desc(attr_desc)
      if instanced {
         store32(binding_desc,1,12) store32(binding_desc,64,16) store32(binding_desc,1,20)
         for i in range(4) {
            _write_vertex_attr(attr_desc,7+i,109,16*i)
            store32(attr_desc,1,(7+i)*16+4)
         }
      }
      vi = VkPipelineVertexInputStateCreateInfo(instanced ? 2 : 1, binding_desc, instanced ? 11 : 7, attr_desc)
   } else {
      vi = VkPipelineVertexInputStateCreateInfo(0, 0, 0, 0)
   }
   def ia = VkPipelineInputAssemblyStateCreateInfo(topology, 0)
   def viewport_state = VkPipelineViewportStateCreateInfo(1, 0, 1, 0)
   def rs = VkPipelineRasterizationStateCreateInfo(depth_clamp, 0, polygon_mode, cull_mode, front_face, depth_bias, 0.0, 0.0, 0.0, float(line_width))
   def ms = VkPipelineMultisampleStateCreateInfo(_cfg_msaa, 0, 0.0, 0, 0, 0)
   mut cba = 0
   if blend_enable >= _PIPE_BLEND_FACTORS {
      ;; Explicit factors: bits 4..7 source, 0..3 destination (VkBlendFactor),
      ;; the same pair for color and alpha.
      def int fsrc = (blend_enable >> 4) & 15
      def int fdst = blend_enable & 15
      if (blend_enable & _PIPE_BLEND_KEEP_ALPHA) != 0 { cba = VkPipelineColorBlendAttachmentState(1, fsrc, fdst, 0, 0, 1, 0, 15) }
      else { cba = VkPipelineColorBlendAttachmentState(1, fsrc, fdst, 0, fsrc, fdst, 0, 15) }
   } elif blend_enable == _PIPE_BLEND_OPAQUE { cba = VkPipelineColorBlendAttachmentState(0, 1, 7, 0, 1, 7, 0, 15) }
   elif blend_enable == _PIPE_BLEND_ALPHA { cba = VkPipelineColorBlendAttachmentState(1, 6, 7, 0, 1, 7, 0, 15) } else {
      cba = VkPipelineColorBlendAttachmentState(blend_enable, 6, 7, 0, 1, 7, 0, 15)
   }
   def cb = VkPipelineColorBlendStateCreateInfo(0, 0, 1, cba, 0)
   def compare=common.reverse_depth() ? 6 : 3
   def dss = VkPipelineDepthStencilStateCreateInfo(depth_test, depth_write, compare, 0, 0, 0, 0, 0.0, 1.0)
   mut dyn_states = _pipe_alloc(12)
   store32(dyn_states, 0, 0)
   store32(dyn_states, 1, 4)
   store32(dyn_states, 2, 8)
   def ds = VkPipelineDynamicStateCreateInfo(3, dyn_states)
   def ci = VkGraphicsPipelineCreateInfo(2,
      stages,
      vi,
      ia,
      0,
      viewport_state,
      rs,
      ms,
      dss,
      cb,
      ds,
      pipe_layout,
      _render_pass,
      0,
      0,
      -1)
   mut pipe_ptr = _pipe_alloc(8)
   if _shader_trace_enabled() {
      ui_profile.print_line("vk:pipe", "ci_stype=" + to_str(load32(ci, 0)) +
         " vert=" + to_str(vert_mod) +
         " frag=" + to_str(frag_mod) +
         " stage0=" + to_str(load32(stages, 0)) +
         " stage1=" + to_str(load32(stages + 48, 0)) +
         " vi=" + to_str(load32(vi, 0)) +
         " ia=" + to_str(load32(ia, 0)) +
         " vp=" + to_str(load32(viewport_state, 0)) +
         " rs=" + to_str(load32(rs, 0)) +
         " ms=" + to_str(load32(ms, 0)) +
         " dss=" + to_str(load32(dss, 0)) +
         " blend=" + to_str(load32(cb, 0)) +
         " dyn=" + to_str(load32(ds, 0)))
   }
   def create_res = create_graphics_pipelines(_device, 0, 1, ci, 0, pipe_ptr)
   def result = load64_h(pipe_ptr, 0)
   free(main_str, s1, s2, stages, vi, ia, viewport_state, rs, ms, cba, cb, dss,
      dyn_states, ds, ci, pipe_ptr)
   if binding_desc { free(binding_desc) }
   if attr_desc { free(attr_desc) }
   if create_res != 0 { return 0 }
   result
}

fn create_instanced_pipeline(?handle original) ?handle {
   "Creates an opaque vertex-rate + instance-rate matrix pipeline; scene owns it."
   if !_device || !_pipeline_layout || !_render_pass || !_frag_module || common.env_trim("NY_UI_SHADER_DIR").len>0 || (is_str(_cfg_vert_spv) && _cfg_vert_spv.len>0) || (is_str(_cfg_frag_spv) && _cfg_frag_spv.len>0) { return 0 }
   ;; Clone the actual opaque pipeline's fragment variant and raster state.
   ;; Unknown/custom/alpha pipelines retain the ordinary draw route.
   mut ?handle frag=0
   mut bool nocull=false, flip=false
   if original==_mesh_opaque_pipeline { frag=_frag_module }
   elif original==_mesh_opaque_nocull_pipeline { frag=_frag_module nocull=true }
   elif original==_mesh_opaque_nocull_flip_pipeline { frag=_frag_module nocull=true flip=true }
   elif original==_mesh_fast_opaque_pipeline { frag=_frag_fast_module }
   elif original==_mesh_fast_opaque_nocull_pipeline { frag=_frag_fast_module nocull=true }
   elif original==_mesh_fast_opaque_flip_pipeline { frag=_frag_fast_module flip=true }
   elif original==_mesh_fast_opaque_nocull_flip_pipeline { frag=_frag_fast_module nocull=true flip=true }
   elif original==_mesh_fast_env_opaque_pipeline { frag=_frag_fast_env_module }
   elif original==_mesh_fast_env_opaque_nocull_pipeline { frag=_frag_fast_env_module nocull=true }
   elif original==_mesh_fast_env_opaque_flip_pipeline { frag=_frag_fast_env_module flip=true }
   elif original==_mesh_fast_env_opaque_nocull_flip_pipeline { frag=_frag_fast_env_module nocull=true flip=true }
   if !original || !frag { return 0 }
   def source=replace(_shader_ui_source_text("lit.vert.glsl"),"#version 450","#version 450\n#define NY_INSTANCE 1")
   def vert=create_shader_module_from_source(source,"vert")
   if !vert { return 0 }
   def pipe=_create_pipeline_ex(vert,frag,_VK_TOPO_TRIANGLES,1,1,nocull ? _VK_CULL_NONE : _VK_CULL_BACK,flip ? _VK_FRONT_FLIPPED : _VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_OPAQUE,_VK_POLYGON_FILL,2)
   destroy_shader_module(_device,vert,0)
   pipe
}

fn create_pipeline(?handle vert_mod, ?handle frag_mod, int topology=_VK_TOPO_TRIANGLES, int depth_test=1, int depth_write=1, int cull_mode=_VK_CULL_NONE, int front_face=_VK_FRONT_DEFAULT, int depth_bias=0, int depth_clamp=0, f64 line_width=1.0) ?handle {
   "Create a Vulkan graphics pipeline from compiled shader modules."
   _create_pipeline_ex(vert_mod,
      frag_mod,
      topology,
      depth_test,
      depth_write,
      cull_mode,
      front_face,
      depth_bias,
      depth_clamp,
      line_width,
      1)
}

fn create_pipeline_no_vertex_input(?handle vert_mod, ?handle frag_mod, int topology=_VK_TOPO_TRIANGLES, int depth_test=1, int depth_write=1, int cull_mode=_VK_CULL_NONE, int front_face=_VK_FRONT_DEFAULT, int depth_bias=0, int depth_clamp=0, f64 line_width=1.0) ?handle {
   "Create a Vulkan graphics pipeline that does not require vertex input bindings."
   _create_pipeline_ex(vert_mod,
      frag_mod,
      topology,
      depth_test,
      depth_write,
      cull_mode,
      front_face,
      depth_bias,
      depth_clamp,
      line_width,
      0,
      _VK_POLYGON_FILL,
      0)
}

fn _vk_eager_pipelines() bool { common.env_truthy("NY_VK_EAGER_PIPELINES") }

fn _create_mesh_pipeline_with_frag(?handle frag_mod, bool alpha, bool nocull=false, bool flip=false) ?handle {
   def cull = nocull ? _VK_CULL_NONE : _VK_CULL_BACK
   def front = flip ? _VK_FRONT_FLIPPED : _VK_FRONT_DEFAULT
   if alpha { return _create_pipeline_ex(_vert_module, frag_mod, _VK_TOPO_TRIANGLES, 1, 0, cull, front, 0, 0, 1.0, _PIPE_BLEND_ALPHA) }
   _create_pipeline_ex(_vert_module, frag_mod, _VK_TOPO_TRIANGLES, 1, 1, cull, front, 0, 0, 1.0, _PIPE_BLEND_OPAQUE)
}

fn create_peel_flip_pipeline() ?handle {
   _create_mesh_pipeline_with_frag(_frag_module,false,false,true)
}

fn _mesh_pipeline_ready_basic() bool { _device && _pipeline_layout && _render_pass && _vert_module && _frag_module }

fn _ensure_unlit_nocull_pipeline() bool {
   if _unlit_nocull_pipeline { return _unlit_nocull_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() {
      if _shader_trace_enabled() {
         ui_profile.print_text("[vk:pipe] unlit prerequisites device=0x" + to_hex(_device) +
            " layout=0x" + to_hex(_pipeline_layout) +
            " render_pass=0x" + to_hex(_render_pass) +
            " vert=0x" + to_hex(_vert_module) +
            " frag=0x" + to_hex(_frag_module))
      }
      return false
   }
   _unlit_pipeline = create_pipeline(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 1, 1, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   _unlit_nocull_pipeline = create_pipeline(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   if _shader_trace_enabled() {
      ui_profile.print_text("[vk:pipe] unlit handles unlit=0x" + to_hex(_unlit_pipeline) +
         " nocull=0x" + to_hex(_unlit_nocull_pipeline))
   }
   _unlit_nocull_pipeline != 0
}

fn _ensure_flip_pipeline() bool {
   if _flip_pipeline { return _flip_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() { return false }
   _flip_pipeline = create_pipeline(_vert_module, _frag_module, _VK_TOPO_TRIANGLES, 1, 1, _VK_CULL_BACK, _VK_FRONT_FLIPPED, 0, 0)
   if !_flip_pipeline { _flip_pipeline = _pipeline }
   _flip_pipeline != 0
}

comptime template _mesh_pipeline_ensure_fn(name, slot, alpha, nocull, flip){
   fn ${name}() bool {
      if slot { return true }
      if !_mesh_pipeline_ready_basic() { return false }
      slot = _create_mesh_pipeline_with_frag(_frag_module, alpha, nocull, flip)
      slot != 0
   }
}

comptime emit _mesh_pipeline_ensure_fn(_ensure_mesh_opaque_pipeline, _mesh_opaque_pipeline, false, false, false)
comptime emit _mesh_pipeline_ensure_fn(_ensure_mesh_opaque_nocull_pipeline, _mesh_opaque_nocull_pipeline, false, true, false)
comptime emit _mesh_pipeline_ensure_fn(_ensure_mesh_opaque_nocull_flip_pipeline, _mesh_opaque_nocull_flip_pipeline, false, true, true)
comptime emit _mesh_pipeline_ensure_fn(_ensure_mesh_alpha_pipeline, _mesh_alpha_pipeline, true, false, false)

fn _ensure_mesh_alpha_flip_pipeline() bool {
   if _mesh_alpha_flip_pipeline { return _mesh_alpha_flip_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() { return false }
   _mesh_alpha_flip_pipeline = _create_mesh_pipeline_with_frag(_frag_module, true, false, true)
   if !_mesh_alpha_flip_pipeline { _mesh_alpha_flip_pipeline = _get_mesh_alpha_pipeline() }
   _mesh_alpha_flip_pipeline != 0
}

comptime emit _mesh_pipeline_ensure_fn(_ensure_mesh_alpha_nocull_pipeline, _mesh_alpha_nocull_pipeline, true, true, false)
comptime emit _mesh_pipeline_ensure_fn(_ensure_mesh_alpha_nocull_flip_pipeline, _mesh_alpha_nocull_flip_pipeline, true, true, true)

fn _pipe_eq(?handle a, ?handle b) bool { a == b }

fn _engine_pipeline_handle(?handle p) bool {
   _pipe_eq(p, _pipeline) ||
   _pipe_eq(p, _nocull_pipeline) ||
   _pipe_eq(p, _unlit_pipeline) ||
   _pipe_eq(p, _unlit_nocull_pipeline) ||
   _pipe_eq(p, _flip_pipeline) ||
   _pipe_eq(p, _flip_unlit_pipeline) ||
   _pipe_eq(p, _line_pipeline) ||
   _pipe_eq(p, _sdf_line_pipeline) ||
   _pipe_eq(p, _point_pipeline) ||
   _pipe_eq(p, _wire_pipeline) ||
   _pipe_eq(p, _circle_pipeline) ||
   _pipe_eq(p, _ring_pipeline) ||
   _pipe_eq(p, _rounded_rect_pipeline) ||
   _pipe_eq(p, _skybox_pipeline) ||
   _pipe_eq(p, _meadow_pipeline) ||
   _pipe_eq(p, _meadow_water_pipeline) ||
   _pipe_eq(p, _meadow_p2) ||
   _pipe_eq(p, _meadow_p4) ||
   _pipe_eq(p, _meadow_p5) ||
   _pipe_eq(p, _meadow_p6) ||
   _pipe_eq(p, _meadow_p7) ||
   _pipe_eq(p, _meadow_p8) ||
   _pipe_eq(p, _meadow_p9) ||
   _pipe_eq(p, _meadow_p10) ||
   _pipe_eq(p, _mesh_opaque_pipeline) ||
   _pipe_eq(p, _mesh_opaque_nocull_pipeline) ||
   _pipe_eq(p, _mesh_opaque_nocull_flip_pipeline) ||
   _pipe_eq(p, _mesh_opaque_unlit_pipeline) ||
   _pipe_eq(p, _block_fade_pipeline) ||
   _pipe_eq(p, _block_veil_pipeline) ||
   _pipe_eq(p, _block_grass_pipeline) ||
   _pipe_eq(p, _block_tree_pipeline) ||
   _pipe_eq(p, _mesh_opaque_unlit_nocull_pipeline) ||
   _pipe_eq(p, _mesh_opaque_unlit_nocull_flip_pipeline) ||
   _pipe_eq(p, _mesh_fast_opaque_pipeline) ||
   _pipe_eq(p, _mesh_fast_opaque_nocull_pipeline) ||
   _pipe_eq(p, _mesh_fast_opaque_flip_pipeline) ||
   _pipe_eq(p, _mesh_fast_opaque_nocull_flip_pipeline) ||
   _pipe_eq(p, _mesh_fast_env_opaque_pipeline) ||
   _pipe_eq(p, _mesh_fast_env_opaque_nocull_pipeline) ||
   _pipe_eq(p, _mesh_fast_env_opaque_flip_pipeline) ||
   _pipe_eq(p, _mesh_fast_env_opaque_nocull_flip_pipeline) ||
   _pipe_eq(p, _mesh_alpha_pipeline) ||
   _pipe_eq(p, _mesh_alpha_nocull_pipeline) ||
   _pipe_eq(p, _mesh_alpha_nocull_flip_pipeline) ||
   _pipe_eq(p, _mesh_alpha_unlit_pipeline) ||
   _pipe_eq(p, _mesh_alpha_unlit_nocull_pipeline) ||
   _pipe_eq(p, _mesh_alpha_unlit_nocull_flip_pipeline) ||
   _pipe_eq(p, _mesh_alpha_flip_pipeline) ||
   _pipe_eq(p, _mesh_alpha_unlit_flip_pipeline)
}

fn bind_pipeline(?handle pipe) any {
   "Selects a graphics pipeline for subsequent draws. Pass 0 to restore default."
   if !frame_open() { return 0 }
   mut ?handle p = pipe
   if p == 0 { p = _pipeline }
   if p == _target_pipeline { return 0 }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   def is_custom = p != 0 && !_engine_pipeline_handle(p)
   def int prev_custom = _use_custom_pc
   _use_custom_pc = is_custom ? 1 : 0
   _target_pipeline = p
   ;; Engine pipelines share one layout, so binding another engine pipeline
   ;; keeps the command buffer's push constants. Only a custom/general switch
   ;; changes which cached push-constant buffer is current.
   if _use_custom_pc != prev_custom { _pc_dirty = true }
}

fn push_constants(any data_ptr, int size, int offset=0) any {
   "Pushes raw data to the current pipeline's push constants and caches it for flushes."
   if !frame_open() || !data_ptr || size <= 0 { return 0 }
   if offset + size > shader_pc_bytes() { return 0 }
   def pc_ptr = _use_custom_pc ? _pc_buffer_custom : _pc_buffer
   memcpy(pc_ptr + offset, data_ptr, size)
   _pc_dirty = true
   def cb = load64(_cmd_bufs_slab, _current_frame * 8)
   cmd_push_constants(cb, _pipeline_layout, 1 | 16, offset, size, data_ptr)
}

fn use_custom_push_constants(any enabled) any {
   "Enables/disables custom push constant mode for custom pipelines."
   _use_custom_pc = enabled ? 1 : 0
}

fn set_custom_push_constants(any data_ptr, int size, int offset=0) any {
   "Sets custom push constant data(call after bind_pipeline with custom pipeline)."
   if !frame_open() || !data_ptr || size <= 0 { return 0 }
   if offset + size > shader_pc_bytes() { return 0 }
   memcpy(_pc_buffer_custom + offset, data_ptr, size)
   _pc_dirty = true
   def cb = load64(_cmd_bufs_slab, _current_frame * 8)
   cmd_push_constants(cb, _pipeline_layout, 1 | 16, offset, size, data_ptr)
}

fn _create_shader_module(str path) ?handle {
   def code = _read_shader_file(path)
   def mod = create_shader_module_from_binary(code)
   if _shader_trace_enabled() {
      ui_profile.print_line("vk:shader", "module path=" + path + " size=" + to_str(code.len) + " handle=" + to_str(mod))
   }
   mod
}

fn _ensure_shader_binaries() bool {
   def _t_total = _pipe_deep_trace_enabled() ? ticks() : 0
   def vert_spv = _shader_points_spv()
   def frag_spv = _shader_frag_spv()
   if is_str(_cfg_vert_spv) && file_exists(_cfg_vert_spv) { proc.run("cp", ["cp", _cfg_vert_spv, vert_spv]) } else {
      def vert_src = _shader_ui_source_text("lit.vert.glsl")
      if vert_src.len <= 0 { return false }
      def _t_vert = _pipe_deep_trace_enabled() ? ticks() : 0
      if !_shader_compile_cached(vert_src, "vert", vert_spv) { return false }
      _pipe_log_ms("compile_main_vert", _t_vert)
      if common.env_truthy("NY_VK_EAGER_AUX_SHADERS") {
         if !_ensure_sdf_shader_binary() { return false }
         if !_ensure_sky_shader_binaries() { return false }
      }
   }
   if is_str(_cfg_frag_spv) && file_exists(_cfg_frag_spv) { proc.run("cp", ["cp", _cfg_frag_spv, frag_spv]) } else {
      def frag_src = _shader_ui_source_text("lit.frag.glsl")
      if frag_src.len <= 0 { return false }
      def _t_frag = _pipe_deep_trace_enabled() ? ticks() : 0
      if !_shader_compile_cached(frag_src, "frag", frag_spv) { return false }
      _pipe_log_ms("compile_main_frag", _t_frag)
   }
   _pipe_log_ms("ensure_shader_binaries_total", _t_total)
   file_exists(vert_spv) && file_exists(frag_spv)
}

fn _ensure_fast_frag_shader_binary() bool {
   def _t0 = _pipe_deep_trace_enabled() ? ticks() : 0
   ;; The fast variants are lit.frag with the extension paths compiled out.
   def fast_src = replace(_shader_ui_source_text("lit.frag.glsl"), "#version 450", "#version 450\n#define NY_LIT_FAST 1")
   if fast_src.len <= 0 { return false }
   if !_shader_compile_cached(fast_src, "frag", _shader_fast_frag_spv()) { return false }
   _pipe_log_ms("compile_fast_frag", _t0)
   true
}

fn _ensure_fast_env_frag_shader_binary() bool {
   def _t0 = _pipe_deep_trace_enabled() ? ticks() : 0
   def fast_src = replace(_shader_ui_source_text("lit.frag.glsl"), "#version 450", "#version 450\n#define NY_LIT_FAST 1\n#define NY_FAST_ENV_ONLY 1")
   if fast_src.len <= 0 { return false }
   if !_shader_compile_cached(fast_src, "frag", _shader_fast_env_frag_spv()) { return false }
   _pipe_log_ms("compile_fast_env_frag", _t0)
   true
}

fn _ensure_flat_frag_shader_binary() bool {
   def flat_src = replace(_shader_ui_source_text("lit.frag.glsl"), "#version 450", "#version 450\n#define NY_LIT_FLAT 1")
   flat_src.len > 0 && _shader_compile_cached(flat_src, "frag", _shader_flat_frag_spv())
}

fn _flat_frag_module() ?handle {
   ;; Text, icons and panels never light anything. Drawing them with the whole
   ;; scene shader made the first frame wait for its compilation.
   if _frag_flat_module && _frag_flat_device == _device { return _frag_flat_module }
   if !_device || (is_str(_cfg_frag_spv) && _cfg_frag_spv.len > 0) || !_ensure_flat_frag_shader_binary() { return _frag_module }
   def ?handle flat = _create_shader_module(_shader_flat_frag_spv())
   if !flat { return _frag_module }
   _frag_flat_module = flat
   _frag_flat_device = _device
   flat
}

fn _ensure_fast_frag_module() bool {
   if _frag_fast_module { return _frag_fast_module != 0 }
   if !_device { return false }
   if !_ensure_fast_frag_shader_binary() { return false }
   _frag_fast_module = _create_shader_module(_shader_fast_frag_spv())
   _frag_fast_module != 0
}

fn _ensure_fast_env_frag_module() bool {
   if _frag_fast_env_module { return _frag_fast_env_module != 0 }
   if !_device { return false }
   if !_ensure_fast_env_frag_shader_binary() { return false }
   _frag_fast_env_module = _create_shader_module(_shader_fast_env_frag_spv())
   _frag_fast_env_module != 0
}

fn _mesh_pipeline_with_frag_ready() bool { _device && _pipeline_layout && _render_pass && _vert_module }

comptime template _mesh_frag_pipeline_ensure_fn(name, slot, ensure_frag, frag_mod, alpha, nocull, flip){
   fn ${name}() bool {
      if slot { return true }
      if !_mesh_pipeline_with_frag_ready() || !ensure_frag() { return false }
      slot = _create_mesh_pipeline_with_frag(frag_mod, alpha, nocull, flip)
      slot != 0
   }
}

comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_opaque_pipeline, _mesh_fast_opaque_pipeline,
   _ensure_fast_frag_module, _frag_fast_module, false, false, false)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_opaque_nocull_pipeline, _mesh_fast_opaque_nocull_pipeline,
   _ensure_fast_frag_module, _frag_fast_module, false, true, false)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_opaque_flip_pipeline, _mesh_fast_opaque_flip_pipeline,
   _ensure_fast_frag_module, _frag_fast_module, false, false, true)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_opaque_nocull_flip_pipeline, _mesh_fast_opaque_nocull_flip_pipeline,
   _ensure_fast_frag_module, _frag_fast_module, false, true, true)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_env_opaque_pipeline, _mesh_fast_env_opaque_pipeline,
   _ensure_fast_env_frag_module, _frag_fast_env_module, false, false, false)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_env_opaque_nocull_pipeline, _mesh_fast_env_opaque_nocull_pipeline,
   _ensure_fast_env_frag_module, _frag_fast_env_module, false, true, false)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_env_opaque_flip_pipeline, _mesh_fast_env_opaque_flip_pipeline,
   _ensure_fast_env_frag_module, _frag_fast_env_module, false, false, true)
comptime emit _mesh_frag_pipeline_ensure_fn(
   _ensure_mesh_fast_env_opaque_nocull_flip_pipeline, _mesh_fast_env_opaque_nocull_flip_pipeline,
   _ensure_fast_env_frag_module, _frag_fast_env_module, false, true, true)

fn _ensure_wire_pipeline() bool {
   if _wire_pipeline { return _wire_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() { return false }
   _wire_pipeline = _create_pipeline_ex(_vert_module,
      _frag_module,
      _VK_TOPO_TRIANGLES,
      1,
      1,
      _VK_CULL_NONE,
      _VK_FRONT_DEFAULT,
      0,
      0,
      1.0,
      _PIPE_BLEND_UI,
      _VK_POLYGON_LINE)
   _wire_pipeline != 0
}

fn _ensure_nocull_pipeline() bool {
   if _nocull_pipeline { return _nocull_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() { return false }
   _nocull_pipeline = create_pipeline(_vert_module, _frag_module, _VK_TOPO_TRIANGLES, 1, 1, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   _nocull_pipeline != 0
}

fn _ensure_line_pipeline() bool {
   if _line_pipeline { return _line_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() { return false }
   _line_pipeline = create_pipeline(_vert_module, _frag_module, _VK_TOPO_LINES, 1, 1, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   _line_pipeline != 0
}

;; The SDF shapes are screen-space interface. They ignore scene depth, so a
;; hand or a weapon close to the lens can not cover the HUD.
fn _ensure_sdf_line_pipeline() bool {
   if _sdf_line_pipeline { return _sdf_line_pipeline != 0 }
   if !_device || !_pipeline_layout || !_render_pass { return false }
   if !_ensure_sdf_shader_binary() { return false }
   def _t0 = _pipe_deep_trace_enabled() ? ticks() : 0
   def frag_src = _shader_ui_source_text("line.frag.glsl")
   if frag_src.len <= 0 { return false }
   if !_shader_compile_cached(frag_src, "frag", _shader_sdf_line_spv()) { return false }
   def vert_sdf_mod = _sdf_vert_module()
   def frag_mod = _create_shader_module(_shader_sdf_line_spv())
   if vert_sdf_mod && frag_mod {
      _sdf_line_pipeline = create_pipeline(vert_sdf_mod, frag_mod, _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   }
   if frag_mod { destroy_shader_module(_device, frag_mod, 0) }
   _pipe_log_ms("ensure_sdf_line_pipeline", _t0)
   _sdf_line_pipeline != 0
}

fn _ensure_point_pipeline() bool {
   if _point_pipeline { return _point_pipeline != 0 }
   if !_mesh_pipeline_ready_basic() { return false }
   _point_pipeline = create_pipeline(_vert_module, _frag_module, _VK_TOPO_POINTS, 1, 1, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   _point_pipeline != 0
}

fn _ensure_circle_pipeline() bool {
   if _circle_pipeline { return _circle_pipeline != 0 }
   if !_device || !_pipeline_layout || !_render_pass { return false }
   if !_ensure_sdf_shader_binary() { return false }
   def frag_circle_src = _shader_ui_source_text("circle.frag.glsl")
   if frag_circle_src.len <= 0 { return false }
   if !_shader_compile_cached(frag_circle_src, "frag", _shader_circle_spv()) { return false }
   def vert_sdf_mod = _sdf_vert_module()
   def frag_circle_mod = _create_shader_module(_shader_circle_spv())
   if vert_sdf_mod && frag_circle_mod {
      _circle_pipeline = create_pipeline(vert_sdf_mod, frag_circle_mod, _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   }
   if frag_circle_mod { destroy_shader_module(_device, frag_circle_mod, 0) }
   _circle_pipeline != 0
}

fn _ensure_ring_pipeline() bool {
   if _ring_pipeline { return _ring_pipeline != 0 }
   if !_device || !_pipeline_layout || !_render_pass { return false }
   if !_ensure_sdf_shader_binary() { return false }
   def _t0 = _pipe_deep_trace_enabled() ? ticks() : 0
   def frag_ring_src = _shader_ui_source_text("ring.frag.glsl")
   if frag_ring_src.len <= 0 { return false }
   if !_shader_compile_cached(frag_ring_src, "frag", _shader_ring_spv()) { return false }
   def vert_sdf_mod = _sdf_vert_module()
   def frag_ring_mod = _create_shader_module(_shader_ring_spv())
   if vert_sdf_mod && frag_ring_mod {
      _ring_pipeline = create_pipeline(vert_sdf_mod, frag_ring_mod, _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   }
   if frag_ring_mod { destroy_shader_module(_device, frag_ring_mod, 0) }
   _pipe_log_ms("ensure_ring_pipeline", _t0)
   _ring_pipeline != 0
}

fn _ensure_rounded_rect_pipeline() bool {
   if _rounded_rect_pipeline { return _rounded_rect_pipeline != 0 }
   if !_device || !_pipeline_layout || !_render_pass { return false }
   if !_ensure_sdf_shader_binary() { return false }
   def _t0 = _pipe_deep_trace_enabled() ? ticks() : 0
   def frag_src = _shader_ui_source_text("rounded.glsl")
   if frag_src.len <= 0 { return false }
   if !_shader_compile_cached(frag_src, "frag", _shader_rounded_rect_spv()) { return false }
   def vert_sdf_mod = _sdf_vert_module()
   def frag_mod = _create_shader_module(_shader_rounded_rect_spv())
   if vert_sdf_mod && frag_mod {
      _rounded_rect_pipeline = create_pipeline(vert_sdf_mod, frag_mod, _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   }
   if frag_mod { destroy_shader_module(_device, frag_mod, 0) }
   _pipe_log_ms("ensure_rounded_rect_pipeline", _t0)
   _rounded_rect_pipeline != 0
}

fn _ensure_skybox_pipeline() bool {
   if _skybox_pipeline { return _skybox_pipeline != 0 }
   if !_device || !_pipeline_layout || !_render_pass { return false }
   def _t0 = _pipe_deep_trace_enabled() ? ticks() : 0
   if !_ensure_sky_shader_binaries() { return false }
   def sky_v_mod = _create_shader_module(_shader_sky_vert_spv())
   def sky_f_mod = _create_shader_module(_shader_sky_frag_spv())
   if !sky_v_mod || !sky_f_mod {
      if sky_v_mod { destroy_shader_module(_device, sky_v_mod, 0) }
      if sky_f_mod { destroy_shader_module(_device, sky_f_mod, 0) }
      return false
   }
   _skybox_pipeline = create_pipeline(sky_v_mod, sky_f_mod, _VK_TOPO_TRIANGLES, 1, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   destroy_shader_module(_device, sky_v_mod, 0)
   destroy_shader_module(_device, sky_f_mod, 0)
   _pipe_log_ms("ensure_skybox_pipeline", _t0)
   _skybox_pipeline != 0
}

;; One pipeline per group of meadow passes (meadow.glsl NY_PASS), built
;; sequentially on the main thread using the shared driver pipeline cache
;; (the proven 16:14 path; parallel uncached creation slowed warm boot and
;; preceded the 16:39-20:04 RDNA4 hangs):
;;   p1  (vg=1, fg=1)  - water (kind 5), alpha blend, discard
;;   p2  (vg=2, fg=2)  - terrain (kind 0), opaque, rampCut discard
;;   p3  (vg=3, fg=3)  - grass (kind 1,15,16,17), opaque, Early-Z, zero discards
;;   p4  (vg=4, fg=4)  - trees (kind 2,4,6,8), opaque, leaf/needle/frond discard
;;   p5  (vg=5, fg=5)  - boulders (kind 7), opaque, Early-Z, zero discards
;;   p6  (vg=6, fg=6)  - ground props (kind 7,13), opaque, Early-Z, zero discards
;;   p8  (vg=5, fg=8)  - sea life (kind 10,11), opaque, kelp/fish discard
;;   p9  (vg=9, fg=9)  - forest props (kind 13..17), opaque, fallen-leaf discard
;;   p10 (vg=10, fg=10)- voxel trees, merged blocks, voxel boulders (depth_greater)
;; _meadow_p7 (far tree templates/stand-ins, vg=7, fg=4) is built lazily on first use.
mut ?handle _meadow_fg4=0
mut str _meadow_src_cache=""

fn _meadow_vert_module(str text,int vg) ?handle {
   def str tag=vg==2 ? ".p2i.vert.spv" : ".p"+to_str(vg)+".vert.spv"
   def str vspv=replace(_shader_meadow_vert_spv(),".vert.spv",tag)
   def str extra=vg==2 ? "\n#define NY_TERRAIN_INDEXED 1" : ""
   def vert=replace(text,"#version 450","#version 450\n#define NY_VERTEX 1\n#define NY_PASS "+to_str(vg)+extra)
   if !_shader_compile_cached(vert,"vert",vspv) { return 0 }
   _create_shader_module(vspv)
}

fn _ensure_meadow_fg4(str text) ?handle {
   if _meadow_fg4 { return _meadow_fg4 }
   _meadow_fg4=_meadow_frag_module(text,4,false,0)
   _meadow_fg4
}

fn meadow_pass_pipeline(int mode) ?handle {
   "The meadow pipeline that draws one pass mode."
   if mode==5 { return _meadow_water_pipeline }
   if mode==13 && _meadow_p2 { return _meadow_p2 }
   if (mode==4 || mode==15 || mode==19) && _meadow_p4 { return _meadow_p4 }
   if (mode==6 || mode==16 || mode==20) && _meadow_p5 { return _meadow_p5 }
   if mode==7 && _meadow_p8 { return _meadow_p8 }
   if mode==8 && _meadow_p6 { return _meadow_p6 }
   if mode==10 && _meadow_p9 { return _meadow_p9 }
   if mode==17 || mode==18 {
      if !_meadow_p7 && _device && _pipeline_layout && _render_pass {
         def text=_shader_ui_source_text("meadow.glsl")
         if text.len>0 {
            def ?handle fg4=_ensure_meadow_fg4(text)
            if fg4 { _meadow_p7=_meadow_group_pipeline(text,7,fg4,false) }
         }
      }
      if _meadow_p7 { return _meadow_p7 }
   }
   if (mode==21 || mode==22 || mode==23 || mode==24) && _meadow_p10 { return _meadow_p10 }
   _meadow_pipeline
}

fn release_meadow_passes() {
   "Destroy the per-group meadow pipelines (the two shared ones go with the rest)."
   if _meadow_p2 { destroy_pipeline(_device,_meadow_p2,0) }
   if _meadow_p4 { destroy_pipeline(_device,_meadow_p4,0) }
   if _meadow_p5 { destroy_pipeline(_device,_meadow_p5,0) }
   if _meadow_p6 { destroy_pipeline(_device,_meadow_p6,0) }
   if _meadow_p7 { destroy_pipeline(_device,_meadow_p7,0) }
   if _meadow_p8 { destroy_pipeline(_device,_meadow_p8,0) }
   if _meadow_p9 { destroy_pipeline(_device,_meadow_p9,0) }
   if _meadow_p10 { destroy_pipeline(_device,_meadow_p10,0) }
   if _meadow_fg4 { destroy_shader_module(_device,_meadow_fg4,0) }
   _meadow_p2=0 _meadow_p4=0 _meadow_p5=0 _meadow_p6=0 _meadow_p7=0 _meadow_p8=0 _meadow_p9=0 _meadow_p10=0 _meadow_fg4=0
   _meadow_src_cache=""
}

fn _meadow_frag_module(str text,int g,bool early_z,?handle fallback) ?handle {
   mut str src=replace(text,"#version 450","#version 450\n#define NY_FRAGMENT 1\n#define NY_PASS "+to_str(g))
   mut str ext=".p"+to_str(g)+".frag.spv"
   if early_z {
      src=replace(src,"#define NY_PASS "+to_str(g),"#define NY_PASS "+to_str(g)+"\n#define NY_EARLY_Z 1\nlayout(early_fragment_tests) in;")
   } elif g==3 {
      ext=".p3.noez.frag.spv"
   }
   def str spv=replace(_shader_meadow_frag_spv(),".frag.spv",ext)
   if !_shader_compile_cached(src,"frag",spv) { return fallback }
   def m=_create_shader_module(spv)
   m ? m : fallback
}

fn _meadow_group_pipeline(str text,int vg,?handle frag,bool alpha_blend) ?handle {
   if !frag { return 0 }
   def ?handle a=_meadow_vert_module(text,vg)
   if !a { return 0 }
   ;; Water composites over the completed scene, tests existing depth and
   ;; leaves it intact. All solid meadow passes keep the opaque state.
   def ?handle pipe=alpha_blend ? _create_pipeline_ex(a,frag,_VK_TOPO_TRIANGLES,1,0,_VK_CULL_NONE,_VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_ALPHA,_VK_POLYGON_FILL,0)
   : _create_pipeline_ex(a,frag,_VK_TOPO_TRIANGLES,1,1,_VK_CULL_NONE,_VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_OPAQUE,_VK_POLYGON_FILL,0)
   destroy_shader_module(_device,a,0)
   pipe
}

fn _meadow_group_pipeline_cached(str text,int vg,int fg,bool early_z,bool alpha_blend) ?handle {
   def ?handle frag=_meadow_frag_module(text,fg,early_z,0)
   if !frag { return 0 }
   def ?handle pipe=_meadow_group_pipeline(text,vg,frag,alpha_blend)
   destroy_shader_module(_device,frag,0)
   pipe
}

fn meadow_pipelines_ready() bool {
   _meadow_pipeline && _meadow_water_pipeline && _meadow_p2 && _meadow_p4 && _meadow_p5 && _meadow_p6 && _meadow_p8 && _meadow_p9 && _meadow_p10
}

fn warm_meadow_pipeline_step() int {
   "Compile/build at most one missing meadow pipeline so callers never stall on frame 0. Returns 1 ready, 0 in progress, -1 unavailable."
   if meadow_pipelines_ready() { return 1 }
   if !_device || !_pipeline_layout || !_render_pass { return -1 }
   if _meadow_src_cache.len==0 { _meadow_src_cache=_shader_ui_source_text("meadow.glsl") }
   def str text=_meadow_src_cache
   if text.len==0 { return -1 }
   def bool ez=!ui_profile.env_present_cached("NY_MEADOW_EARLY_Z") || ui_profile.env_truthy_cached("NY_MEADOW_EARLY_Z")
   if !_meadow_water_pipeline { _meadow_water_pipeline=_meadow_group_pipeline_cached(text,1,1,false,true) }
   elif !_meadow_p2 { _meadow_p2=_meadow_group_pipeline_cached(text,2,2,false,false) }
   elif !_meadow_pipeline { _meadow_pipeline=_meadow_group_pipeline_cached(text,3,3,ez,false) }
   elif !_meadow_p4 {
      def ?handle fg4=_ensure_meadow_fg4(text)
      if fg4 { _meadow_p4=_meadow_group_pipeline(text,4,fg4,false) }
   }
   elif !_meadow_p5 { _meadow_p5=_meadow_group_pipeline_cached(text,5,5,ez,false) }
   elif !_meadow_p6 { _meadow_p6=_meadow_group_pipeline_cached(text,6,6,ez,false) }
   elif !_meadow_p8 { _meadow_p8=_meadow_group_pipeline_cached(text,5,8,false,false) }
   elif !_meadow_p9 { _meadow_p9=_meadow_group_pipeline_cached(text,9,9,false,false) }
   elif !_meadow_p10 { _meadow_p10=_meadow_group_pipeline_cached(text,10,10,false,false) }
   if meadow_pipelines_ready() {
      flush_pipeline_cache(_device)
      return 1
   }
   0
}

fn _ensure_meadow_pipeline() bool {
   "Procedural landscape: build per-pass meadow pipelines sequentially with the shared driver pipeline cache."
   if _meadow_pipeline && _meadow_water_pipeline && _meadow_p2 && _meadow_p4 && _meadow_p5 && _meadow_p6 && _meadow_p8 && _meadow_p9 && _meadow_p10 { return true }
   if !_device || !_pipeline_layout || !_render_pass { return false }
   def text=_shader_ui_source_text("meadow.glsl")
   if text.len==0 { return false }
   def bool ez=!ui_profile.env_present_cached("NY_MEADOW_EARLY_Z") || ui_profile.env_truthy_cached("NY_MEADOW_EARLY_Z")
   if !_meadow_water_pipeline { _meadow_water_pipeline=_meadow_group_pipeline_cached(text,1,1,false,true) }
   if !_meadow_p2 { _meadow_p2=_meadow_group_pipeline_cached(text,2,2,false,false) }
   if !_meadow_pipeline { _meadow_pipeline=_meadow_group_pipeline_cached(text,3,3,ez,false) }
   if !_meadow_p4 {
      def ?handle fg4=_ensure_meadow_fg4(text)
      if fg4 { _meadow_p4=_meadow_group_pipeline(text,4,fg4,false) }
   }
   if !_meadow_p5 { _meadow_p5=_meadow_group_pipeline_cached(text,5,5,ez,false) }
   if !_meadow_p6 { _meadow_p6=_meadow_group_pipeline_cached(text,6,6,ez,false) }
   if !_meadow_p8 { _meadow_p8=_meadow_group_pipeline_cached(text,5,8,false,false) }
   if !_meadow_p9 { _meadow_p9=_meadow_group_pipeline_cached(text,9,9,false,false) }
   if !_meadow_p10 { _meadow_p10=_meadow_group_pipeline_cached(text,10,10,false,false) }
   def ready = _meadow_pipeline && _meadow_water_pipeline && _meadow_p2 && _meadow_p4 && _meadow_p5 && _meadow_p6 && _meadow_p8 && _meadow_p9 && _meadow_p10
   if ready { flush_pipeline_cache(_device) }
   ready
}

fn _create_graphics_layouts() bool {
   def scratch = _pipe_alloc(64)
   defer { free(scratch) }
   def dsl_ptr = scratch
   def ubo_ptr = scratch + 8
   def pc_range = scratch + 16
   def dsl_arr = scratch + 32
   def layout_ptr = scratch + 48
   def int raster_stage=ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES") ? 32 : 0
   def tex_binding = VkDescriptorSetLayoutBinding(0,
      _vk_descriptor_combined_image_sampler(),
      _max_textures_value(),
      _vk_shader_stage_fragment() | 1 | raster_stage, ;; 1: the vertex stage, which plants grass on the streamed heights
      0)
   defer { free(tex_binding) }
   def tex_ci = VkDescriptorSetLayoutCreateInfo(1, tex_binding)
   defer { free(tex_ci) }
   mut binding_flags = 0
   mut binding_info = 0
   if _bindless_enabled {
      binding_flags = zalloc(4)
      binding_info = zalloc(32)
      if !binding_flags || !binding_info {
         if binding_flags { free(binding_flags) }
         if binding_info { free(binding_info) }
         return false
      }
      ;; Features were checked and enabled during device creation. Atlas
      ;; uploads may update unused slots after this set was bound for a draw.
      store32(binding_flags, 7, 0)
      store32(binding_info, VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO, 0)
      store32(binding_info, 1, 16)
      store64_h(binding_info, binding_flags, 24)
      store64_h(tex_ci, binding_info, 8)
      store32(tex_ci, 2, 16)
   }
   if _shader_trace_enabled() {
      ui_profile.print_line("vk:layout", "tex_ci_stype=" + to_str(load32(tex_ci, 0)) +
         " tex_count=" + to_str(load32(tex_binding, 8)))
   }
   def tex_layout_result = create_descriptor_set_layout(_device, tex_ci, 0, dsl_ptr)
   if binding_flags { free(binding_flags) }
   if binding_info { free(binding_info) }
   if tex_layout_result != 0 { return false }
   _descriptor_set_layout = load64_h(dsl_ptr, 0)
   def ubo_binding = VkDescriptorSetLayoutBinding(0,
      _vk_descriptor_uniform_buffer(),
      1,
      _vk_shader_stage_vertex() | _vk_shader_stage_fragment() | raster_stage,
      0)
   defer { free(ubo_binding) }
   ;; Binding 1: static multi-draw-indirect part data (model + material words
   ;; per gl_DrawIndex-style instance). Every lit shader statically declares
   ;; it, so it must exist in this layout even when MDI is disabled.
   def mdi_binding = VkDescriptorSetLayoutBinding(1,
      7, ;; VK_DESCRIPTOR_TYPE_STORAGE_BUFFER
      1,
      _vk_shader_stage_vertex() | _vk_shader_stage_fragment(),
      0)
   defer { free(mdi_binding) }
   ;; pBindings is a contiguous array of VkDescriptorSetLayoutBinding structs.
   def mdi_bindings_arr = _pipe_alloc(48)
   defer { free(mdi_bindings_arr) }
   memcpy(mdi_bindings_arr, ubo_binding, 24)
   memcpy(mdi_bindings_arr + 24, mdi_binding, 24)
   def ubo_ci = VkDescriptorSetLayoutCreateInfo(2, mdi_bindings_arr)
   defer { free(ubo_ci) }
   if _shader_trace_enabled() {
      ui_profile.print_line("vk:layout", "ubo_ci_stype=" + to_str(load32(ubo_ci, 0)) +
         " ubo_type=" + to_str(load32(ubo_binding, 4)) +
         " ubo_stages=" + to_str(load32(ubo_binding, 12)))
   }
   if create_descriptor_set_layout(_device, ubo_ci, 0, ubo_ptr) != 0 { return false }
   _descriptor_set_layout_ubo = load64_h(ubo_ptr, 0)
   store32(pc_range, 1 | 16, 0)
   store32(pc_range, 0, 4)
   store32(pc_range, shader_pc_bytes(), 8)
   store64_h(dsl_arr, _descriptor_set_layout, 0)
   store64_h(dsl_arr, _descriptor_set_layout_ubo, 8)
   def layout_ci = VkPipelineLayoutCreateInfo(2, dsl_arr, 1, pc_range)
   defer { free(layout_ci) }
   if _shader_trace_enabled() {
      ui_profile.print_line("vk:layout", "layout_ci_stype=" + to_str(load32(layout_ci, 0)) +
         " pc_stage=" + to_str(load32(pc_range, 0)) +
         " pc_off=" + to_str(load32(pc_range, 4)) +
         " pc_size=" + to_str(load32(pc_range, 8)))
   }
   def pl_res = create_pipeline_layout(_device, layout_ci, 0, layout_ptr)
   if pl_res != 0 { return false }
   _pipeline_layout = load64_h(layout_ptr, 0)
   true
}

fn _create_default_lit_pipeline() ?handle {
   _create_pipeline_ex(_vert_module,
      _frag_module,
      _VK_TOPO_TRIANGLES,
      1,
      1,
      _VK_CULL_BACK,
      _VK_FRONT_DEFAULT,
      0,
      0,
      1.0,
      _PIPE_BLEND_UI)
}

fn _create_eager_core_pipelines() bool {
   mut _t = _pipe_deep_trace_enabled() ? ticks() : 0
   _flip_pipeline = _create_pipeline_ex(_vert_module,
      _frag_module,
      _VK_TOPO_TRIANGLES,
      1,
      1,
      _VK_CULL_BACK,
      _VK_FRONT_FLIPPED,
      0,
      0,
      1.0,
      _PIPE_BLEND_UI)
   if !_flip_pipeline { _flip_pipeline = _pipeline }
   _pipe_log_ms("create_flip_pipeline", _t)
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   _nocull_pipeline = create_pipeline(_vert_module, _frag_module, _VK_TOPO_TRIANGLES, 1, 1, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   _pipe_log_ms("create_nocull_pipeline", _t)
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   _unlit_pipeline = create_pipeline(_vert_module, _flat_frag_module(), _VK_TOPO_TRIANGLES, 0, 0, _VK_CULL_NONE, _VK_FRONT_DEFAULT, 0, 0)
   if _unlit_pipeline { _unlit_nocull_pipeline = _unlit_pipeline }
   ;; Flip-unlit shares the same shader/layout state as flip (unlit is a
   ;; push-constant flag); reuse the handle instead of compiling a duplicate.
   _flip_unlit_pipeline = _flip_pipeline
   if !_flip_unlit_pipeline { _flip_unlit_pipeline = _unlit_pipeline }
   _pipe_log_ms("create_unlit_pipeline", _t)
   true
}

fn _create_eager_mesh_pipelines() bool {
   def _t = _pipe_deep_trace_enabled() ? ticks() : 0
   _mesh_opaque_pipeline = _create_mesh_pipeline_with_frag(_frag_module, false, false, false)
   _mesh_opaque_nocull_pipeline = _create_mesh_pipeline_with_frag(_frag_module, false, true, false)
   _mesh_opaque_nocull_flip_pipeline = _create_mesh_pipeline_with_frag(_frag_module, false, true, true)
   ;; Unlit uses the same PSOs via push constants, not distinct handles.
   _mesh_opaque_unlit_pipeline = 0
   _block_fade_pipeline = 0
   _block_veil_pipeline = 0
   _block_grass_pipeline = 0
   _block_tree_pipeline = 0
   _mesh_opaque_unlit_nocull_pipeline = _mesh_opaque_nocull_pipeline
   _mesh_opaque_unlit_nocull_flip_pipeline = _mesh_opaque_nocull_flip_pipeline
   _mesh_alpha_pipeline = _create_mesh_pipeline_with_frag(_frag_module, true, false, false)
   _mesh_alpha_flip_pipeline = _create_mesh_pipeline_with_frag(_frag_module, true, false, true)
   if !_mesh_alpha_flip_pipeline { _mesh_alpha_flip_pipeline = _mesh_alpha_pipeline }
   _mesh_alpha_nocull_pipeline = _create_mesh_pipeline_with_frag(_frag_module, true, true, false)
   _mesh_alpha_nocull_flip_pipeline = _create_mesh_pipeline_with_frag(_frag_module, true, true, true)
   _mesh_alpha_unlit_pipeline = _mesh_alpha_pipeline
   _mesh_alpha_unlit_flip_pipeline = _mesh_alpha_flip_pipeline
   _mesh_alpha_unlit_nocull_pipeline = _mesh_alpha_nocull_pipeline
   _mesh_alpha_unlit_nocull_flip_pipeline = _mesh_alpha_nocull_flip_pipeline
   _pipe_log_ms("create_mesh_alpha_opaque_pipelines", _t)
   true
}

fn _create_eager_primitive_pipelines() bool {
   mut _t = _pipe_deep_trace_enabled() ? ticks() : 0
   def _ignored_line = _ensure_line_pipeline()
   _pipe_log_ms("create_line_pipeline", _t)
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   def _ignored_point = _ensure_point_pipeline()
   _pipe_log_ms("create_point_pipeline", _t)
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   def _ignored_wire = _ensure_wire_pipeline()
   _pipe_log_ms("create_wire_pipeline", _t)
   true
}

fn release_shader_module_cache() {
   "Drop the cached SDF vertex and flat fragment modules (shader reload)."
   if _sdf_vert_module_cache && _sdf_vert_module_device == _device { destroy_shader_module(_device, _sdf_vert_module_cache, 0) }
   _sdf_vert_module_cache = 0
   _sdf_vert_module_device = 0
   if _frag_flat_module && _frag_flat_device == _device { destroy_shader_module(_device, _frag_flat_module, 0) }
   _frag_flat_module = 0
   _frag_flat_device = 0
}

fn prepare_shader_reload(bool compute_active=false) bool {
   "Compile replacements before releasing live pipelines. Include the active lazy passes."
   _meadow_src_cache=""
   if !_ensure_shader_binaries() { return false }
   if _skybox_pipeline && !_ensure_sky_shader_binaries() { return false }
   if _sdf_vert_module_cache && !_ensure_sdf_shader_binary() { return false }
   if _frag_flat_module && !_ensure_flat_frag_shader_binary() { return false }
   if _frag_fast_module && !_ensure_fast_frag_shader_binary() { return false }
   if _frag_fast_env_module && !_ensure_fast_env_frag_shader_binary() { return false }
   if _meadow_pipeline || _meadow_water_pipeline || compute_active {
      def str text=_shader_ui_source_text("meadow.glsl")
      if text.len==0 { return false }
      def bool ez=!ui_profile.env_present_cached("NY_MEADOW_EARLY_Z") || ui_profile.env_truthy_cached("NY_MEADOW_EARLY_Z")
      if compute_active {
         def str comp=replace(text,"#version 450","#version 450\n#define NY_VERTEX 1\n#define NY_BLADES 1")
         def ?handle shader=create_shader_module_from_source(comp,"comp")
         if !shader { return false }
         destroy_shader_module(_device,shader,0)
      }
      for group in range(1,11) {
         if group!=8 && (group!=7 || _meadow_p7) {
            def ?handle vert=_meadow_vert_module(text,group)
            if !vert { return false }
            destroy_shader_module(_device,vert,0)
         }
         if group!=7 {
            def ?handle frag=_meadow_frag_module(text,group,ez && (group==3 || group==5 || group==6),0)
            if !frag { return false }
            destroy_shader_module(_device,frag,0)
         }
      }
   }
   true
}

fn _create_graphics_pipeline(bool keep_layouts=false,bool prepared=false) bool {
   def _t_total = _pipe_deep_trace_enabled() ? ticks() : 0
   mut _t = _pipe_deep_trace_enabled() ? ticks() : 0
   if !prepared && !_ensure_shader_binaries() {
      ui_profile.print_line("gfx:vulkan", "shader binaries failed")
      return false
   }
   _pipe_log_ms("ensure_shader_binaries", _t)
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   _vert_module = _create_shader_module(_shader_points_spv())
   _frag_module = _create_shader_module(_shader_frag_spv())
   _pipe_log_ms("create_main_shader_modules", _t)
   if !_vert_module || !_frag_module { return false }
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   if !keep_layouts && !_create_graphics_layouts() { return false }
   _pipe_log_ms("create_layouts", _t)
   _t = _pipe_deep_trace_enabled() ? ticks() : 0
   _pipeline = _create_default_lit_pipeline()
   _pipe_log_ms("create_lit_pipeline", _t)
   if !_pipeline { return false }
   if _debug_gfx_enabled { _dbg_handle("pipeline", _pipeline) }
   if !_vk_eager_pipelines() {
      _pipe_log_ms("create_graphics_pipeline_total", _t_total)
      return true
   }
   def _ignored_eager_core = _create_eager_core_pipelines()
   def _ignored_eager_mesh = _create_eager_mesh_pipelines()
   def _ignored_eager_primitive = _create_eager_primitive_pipelines()
   _pipe_log_ms("create_graphics_pipeline_total", _t_total)
   true
}

fn _get_default_pipeline() ?handle { _pipeline }

fn _get_nocull_pipeline() ?handle {
   if !_nocull_pipeline { _ = _ensure_nocull_pipeline() }
   _nocull_pipeline
}

fn _pipeline_or(?handle pipe, ?handle fallback) ?handle {
   if pipe { return pipe }
   fallback
}

fn _get_unlit_nocull_pipeline() ?handle {
   if _shader_trace_enabled() {
      ui_profile.print_text("[vk:pipe] unlit getter before pipeline=0x" + to_hex(_pipeline) +
         " unlit=0x" + to_hex(_unlit_pipeline) +
         " nocull=0x" + to_hex(_unlit_nocull_pipeline) +
         " ready=" + to_str(_mesh_pipeline_ready_basic()))
   }
   if !_unlit_nocull_pipeline {
      def built = _ensure_unlit_nocull_pipeline()
      if _shader_trace_enabled() { ui_profile.print_text("[vk:pipe] unlit ensure result=" + to_str(built)) }
   }
   if _shader_trace_enabled() {
      ui_profile.print_text("[vk:pipe] unlit getter after unlit=0x" + to_hex(_unlit_pipeline) +
         " nocull=0x" + to_hex(_unlit_nocull_pipeline))
   }
   _pipeline_or(_unlit_nocull_pipeline, _unlit_pipeline)
}

fn _get_flip_pipeline() ?handle {
   if !_flip_pipeline { _ = _ensure_flip_pipeline() }
   _pipeline_or(_flip_pipeline, _pipeline)
}

fn _get_flip_unlit_pipeline() ?handle {
   if !_flip_unlit_pipeline { _flip_unlit_pipeline = _get_flip_pipeline() }
   _pipeline_or(_flip_unlit_pipeline, _get_unlit_nocull_pipeline())
}

fn _fallback_default_pipeline() ?handle { _pipeline }

fn _fallback_nocull_pipeline() ?handle { _pipeline_or(_get_nocull_pipeline(), _pipeline) }

fn _fallback_flip_pipeline() ?handle { _pipeline_or(_get_flip_pipeline(), _pipeline) }

fn _fallback_mesh_alpha_nocull_flip_pipeline() ?handle { _pipeline_or(_get_mesh_alpha_flip_pipeline(), _get_mesh_alpha_pipeline()) }

fn _get_mesh_opaque_pipeline() ?handle {
   if !_mesh_opaque_pipeline { _ = _ensure_mesh_opaque_pipeline() }
   _pipeline_or(_mesh_opaque_pipeline, _fallback_default_pipeline())
}

fn _get_mesh_opaque_nocull_pipeline() ?handle {
   if !_mesh_opaque_nocull_pipeline { _ = _ensure_mesh_opaque_nocull_pipeline() }
   _pipeline_or(_mesh_opaque_nocull_pipeline, _fallback_nocull_pipeline())
}

fn _get_mesh_opaque_nocull_flip_pipeline() ?handle {
   if !_mesh_opaque_nocull_flip_pipeline { _ = _ensure_mesh_opaque_nocull_flip_pipeline() }
   _pipeline_or(_mesh_opaque_nocull_flip_pipeline, _fallback_flip_pipeline())
}

fn _block_variant(int kind) ?handle {
   def str more=kind==1 ? "\n#define NY_BLOCK_FADE 1" : (kind==2 ? "\n#define NY_BLOCK_VEIL 1" : "")
   def str head="#version 450\n#define NY_BLOCK_WORLD 1"+more
   def src=replace(_shader_ui_source_text("lit.frag.glsl"),"#version 450",head)
   def above=replace(_shader_ui_source_text("lit.vert.glsl"),"#version 450",kind==2 ? head : "#version 450\n#define NY_BLOCK_WORLD 1")
   def out=kind==1 ? _shader_block_fade_spv() : (kind==2 ? _shader_block_veil_spv() : _shader_block_frag_spv())
   def over=kind==2 ? _shader_block_over_spv() : _shader_block_vert_spv()
   mut ?handle made=0
   if src.len>0 && above.len>0 && _shader_compile_cached(src,"frag",out) && _shader_compile_cached(above,"vert",over) {
      def ?handle frag=_create_shader_module(out),vert=_create_shader_module(over)
      if frag && vert {
         made=kind==2 ? _create_pipeline_ex(vert,frag,_VK_TOPO_TRIANGLES,0,0,_VK_CULL_NONE,_VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_ALPHA) :
         _create_pipeline_ex(vert,frag,_VK_TOPO_TRIANGLES,1,1,_VK_CULL_BACK,_VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_OPAQUE)
      }
      if frag { destroy_shader_module(_device,frag,0) }
      if vert { destroy_shader_module(_device,vert,0) }
   }
   made
}

fn block_grass_pipeline() ?handle {
   "Grass of the island meadow (meadow.glsl) planted on the streamed heights and shaded as the land around it. 0 where it cannot be built."
   if _block_grass_pipeline || _block_grass_failed { return _block_grass_pipeline }
   def str head="#version 450\n#define NY_BLOCK_WORLD 1"
   def src=replace(_shader_ui_source_text("lit.frag.glsl"),"#version 450",head)
   def above=replace(_shader_ui_source_text("meadow.glsl"),"#version 450",head+"\n#define NY_VERTEX 1")
   if src.len>0 && above.len>0 && _shader_compile_cached(src,"frag",_shader_block_frag_spv()) && _shader_compile_cached(above,"vert",_shader_block_grass_spv()) {
      def ?handle frag=_create_shader_module(_shader_block_frag_spv()),vert=_create_shader_module(_shader_block_grass_spv())
      if frag && vert { _block_grass_pipeline=_create_pipeline_ex(vert,frag,_VK_TOPO_TRIANGLES,1,1,_VK_CULL_NONE,_VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_OPAQUE,_VK_POLYGON_FILL,0) }
      if frag { destroy_shader_module(_device,frag,0) }
      if vert { destroy_shader_module(_device,vert,0) }
   }
   _block_grass_failed= !_block_grass_pipeline
   _block_grass_pipeline
}

mut bool _block_grass_failed=false
mut bool _block_tree_failed=false

fn block_tree_pipeline() ?handle {
   "The painted trees of the island (meadow.glsl) on the streamed land. 0 where they cannot be built."
   if _block_tree_pipeline || _block_tree_failed { return _block_tree_pipeline }
   def str head="#version 450\n#define NY_BLOCK_WORLD 1\n#define NY_BLOCK_TREE 1\n#define NY_BLOCK_FADE 1"
   def src=replace(_shader_ui_source_text("lit.frag.glsl"),"#version 450",head)
   def above=replace(_shader_ui_source_text("meadow.glsl"),"#version 450",head+"\n#define NY_VERTEX 1")
   if src.len>0 && above.len>0 && _shader_compile_cached(src,"frag",_shader_block_tree_frag_spv()) && _shader_compile_cached(above,"vert",_shader_block_tree_vert_spv()) {
      def ?handle frag=_create_shader_module(_shader_block_tree_frag_spv()),vert=_create_shader_module(_shader_block_tree_vert_spv())
      if frag && vert { _block_tree_pipeline=_create_pipeline_ex(vert,frag,_VK_TOPO_TRIANGLES,1,1,_VK_CULL_NONE,_VK_FRONT_DEFAULT,0,0,1.0,_PIPE_BLEND_OPAQUE,_VK_POLYGON_FILL,0) }
      if frag { destroy_shader_module(_device,frag,0) }
      if vert { destroy_shader_module(_device,vert,0) }
   }
   _block_tree_failed= !_block_tree_pipeline
   _block_tree_pipeline
}

fn block_pipeline(int kind=0) ?handle {
   "Pipelines of the voxel chunks: 0 opaque and early-tested, 1 with the dither that blends one level of detail into another, 2 the clouds and rain laid over the finished picture."
   if kind==2 && _block_veil_pipeline { return _block_veil_pipeline }
   if kind==1 && _block_fade_pipeline { return _block_fade_pipeline }
   if kind==0 && _mesh_opaque_unlit_pipeline { return _mesh_opaque_unlit_pipeline }
   if !_mesh_pipeline_ready_basic() { return _get_mesh_opaque_pipeline() }
   mut ?handle made=_block_variant(kind)
   ;; The vertex colours are still usable on devices missing the variant.
   if !made && kind<2 { made=kind==1 ? block_pipeline(0) : _get_mesh_opaque_pipeline() }
   if kind==2 { _block_veil_pipeline=made } elif kind==1 { _block_fade_pipeline=made } else { _mesh_opaque_unlit_pipeline=made }
   made
}

fn _get_mesh_opaque_unlit_pipeline() ?handle { _get_mesh_opaque_pipeline() }

fn _get_mesh_opaque_unlit_nocull_pipeline() ?handle { _get_mesh_opaque_nocull_pipeline() }

fn _get_mesh_opaque_unlit_nocull_flip_pipeline() ?handle { _get_mesh_opaque_nocull_flip_pipeline() }

fn _get_mesh_fast_opaque_pipeline() ?handle {
   if !_mesh_fast_opaque_pipeline { _ = _ensure_mesh_fast_opaque_pipeline() }
   _pipeline_or(_mesh_fast_opaque_pipeline, _get_mesh_opaque_pipeline())
}

fn _get_mesh_fast_opaque_nocull_pipeline() ?handle {
   if !_mesh_fast_opaque_nocull_pipeline { _ = _ensure_mesh_fast_opaque_nocull_pipeline() }
   _pipeline_or(_mesh_fast_opaque_nocull_pipeline, _get_mesh_opaque_nocull_pipeline())
}

fn _get_mesh_fast_opaque_flip_pipeline() ?handle {
   if !_mesh_fast_opaque_flip_pipeline { _ = _ensure_mesh_fast_opaque_flip_pipeline() }
   _pipeline_or(_mesh_fast_opaque_flip_pipeline, _get_flip_pipeline())
}

fn _get_mesh_fast_opaque_nocull_flip_pipeline() ?handle {
   if !_mesh_fast_opaque_nocull_flip_pipeline { _ = _ensure_mesh_fast_opaque_nocull_flip_pipeline() }
   _pipeline_or(_mesh_fast_opaque_nocull_flip_pipeline, _get_mesh_opaque_nocull_flip_pipeline())
}

fn _get_mesh_fast_env_opaque_pipeline() ?handle {
   if !_mesh_fast_env_opaque_pipeline { _ = _ensure_mesh_fast_env_opaque_pipeline() }
   _pipeline_or(_mesh_fast_env_opaque_pipeline, _get_mesh_fast_opaque_pipeline())
}

fn _get_mesh_fast_env_opaque_nocull_pipeline() ?handle {
   if !_mesh_fast_env_opaque_nocull_pipeline { _ = _ensure_mesh_fast_env_opaque_nocull_pipeline() }
   _pipeline_or(_mesh_fast_env_opaque_nocull_pipeline, _get_mesh_fast_opaque_nocull_pipeline())
}

fn _get_mesh_fast_env_opaque_flip_pipeline() ?handle {
   if !_mesh_fast_env_opaque_flip_pipeline { _ = _ensure_mesh_fast_env_opaque_flip_pipeline() }
   _pipeline_or(_mesh_fast_env_opaque_flip_pipeline, _get_mesh_fast_opaque_flip_pipeline())
}

fn _get_mesh_fast_env_opaque_nocull_flip_pipeline() ?handle {
   if !_mesh_fast_env_opaque_nocull_flip_pipeline { _ = _ensure_mesh_fast_env_opaque_nocull_flip_pipeline() }
   _pipeline_or(_mesh_fast_env_opaque_nocull_flip_pipeline, _get_mesh_fast_opaque_nocull_flip_pipeline())
}

fn _get_mesh_alpha_pipeline() ?handle {
   if !_mesh_alpha_pipeline { _ = _ensure_mesh_alpha_pipeline() }
   _pipeline_or(_mesh_alpha_pipeline, _fallback_default_pipeline())
}

fn _get_mesh_alpha_nocull_pipeline() ?handle {
   if !_mesh_alpha_nocull_pipeline { _ = _ensure_mesh_alpha_nocull_pipeline() }
   _pipeline_or(_mesh_alpha_nocull_pipeline, _fallback_nocull_pipeline())
}

fn _get_mesh_alpha_nocull_flip_pipeline() ?handle {
   if !_mesh_alpha_nocull_flip_pipeline { _ = _ensure_mesh_alpha_nocull_flip_pipeline() }
   _pipeline_or(_mesh_alpha_nocull_flip_pipeline, _fallback_mesh_alpha_nocull_flip_pipeline())
}

fn _get_mesh_alpha_unlit_pipeline() ?handle { _get_mesh_alpha_pipeline() }

fn _get_mesh_alpha_unlit_nocull_pipeline() ?handle { _get_mesh_alpha_nocull_pipeline() }

fn _get_mesh_alpha_unlit_nocull_flip_pipeline() ?handle { _get_mesh_alpha_nocull_flip_pipeline() }

fn _get_mesh_alpha_flip_pipeline() ?handle {
   if !_mesh_alpha_flip_pipeline { _ = _ensure_mesh_alpha_flip_pipeline() }
   _pipeline_or(_mesh_alpha_flip_pipeline, _fallback_flip_pipeline())
}

fn _get_mesh_alpha_unlit_flip_pipeline() ?handle { _get_mesh_alpha_flip_pipeline() }
