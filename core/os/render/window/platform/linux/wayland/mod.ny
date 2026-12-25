;; Keywords: platform window backend linux wayland os ui input
;; Wayland native window backend for surfaces, input, monitors, clipboard, and Vulkan surfaces.
;; References:
;; - core.os.render.window.platform.linux
;; - core.os.render.window
;; - core.os.render.window.consts
module core.os.render.window.platform.linux.wayland(surface_buffer_ready, apply_buffer_scale, available, get_backend_name, connect_display, disconnect_display, get_registry, destroy_registry, flush, roundtrip, get_fd, dispatch_pending, dispatch, prepare_read, cancel_read, read_events, wait_events, wait_events_queue, create_event_queue, destroy_event_queue, prepare_read_queue, dispatch_queue_pending, create_proxy_wrapper, destroy_proxy_wrapper, set_proxy_queue, get_proxy_user_data, set_proxy_user_data, get_proxy_version, destroy_proxy, bootstrap_globals, destroy_globals, set_globals, vulkan_supported, vulkan_required_extensions, probe_display, presentation_supported, create_surface, create_wl_surface, create_xdg_surface, create_xdg_toplevel, xdg_toplevel_set_title, create_basic_window, destroy_basic_window, poll_window_events, show_window, hide_window, iconify_window, restore_window, maximize_window, start_window_move, get_window_attrib, set_window_opacity, set_window_resizable, set_title, get_size, set_size, get_cursor_pos, set_cursor_pos, touch_count, touch_pos, touch_active, touch_id, set_window_icon, create_cursor, create_standard_cursor, destroy_cursor, set_cursor, get_key_state, get_mouse_button_state, get_key_name, get_window_monitor, fullscreen_state, set_window_monitor, set_clipboard, start_file_drag, get_clipboard, get_file_clipboard, get_gamma_ramp, set_gamma_ramp, get_monitors, get_primary_monitor, get_monitor_pos, get_monitor_workarea, get_monitor_physical_size, get_monitor_content_scale, get_monitor_name, get_wayland_monitor, get_video_mode, get_video_modes, set_input_mode, get_input_mode, get_key_name, get_key_scancode, text_input_enable, text_input_disable, text_input_state, get_window_content_scale, get_window_opacity, get_window_frame_size, request_window_attention, get_seat_capabilities, poll_joystick_events, inject_input)
use core
use core.mem (cstr)
use core.str as str
use core.os.render.backend.vk.vulkan (vk_create_wayland_surface_khr, vk_get_physical_device_wayland_presentation_support_khr)
use core.os.render.window.consts
use core.os.render.window.event as ui_event
use core.os.render.window.platform.api
use core.os.render.window.platform.linux.x11.keymap as x11_keymap
use core.os.render.window.platform.linux.joystick as linux_joystick
use core.common as common
use core.os.render.window.debug as ui_debug
use core.os.render.window.platform.linux.x11.common as linux_ui_common
use core.os.ffi as ffi
use core.os.render.window.fileuri as uri
use core.os.time (now_ms)

#linux {
   #link "libwayland-client.so"
   #link "libwayland-cursor.so"
   #link "libxkbcommon.so"
   #link "libvulkan.so"
   extern "wayland-client" {
      fn _c_wl_proxy_marshal_flags0(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags1(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr arg0) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags2(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr arg0, ptr arg1) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags_accept(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, u32 serial, ptr mime) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_pointer_set_cursor(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, u32 serial, ptr surface, i32 x, i32 y) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags_set_actions(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, u32 actions, u32 preferred) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags3(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr arg0, ptr arg1, ptr arg2) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags4(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr arg0, ptr arg1, ptr arg2, ptr arg3) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_proxy_marshal_flags5(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr arg0, ptr arg1, ptr arg2, ptr arg3, ptr arg4) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_shm_create_pool(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr new_id, i32 fd, i32 size) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_shm_pool_create_buffer(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, ptr new_id, i32 offset, i32 width, i32 height, i32 stride, u32 format) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_surface_damage(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, i32 x, i32 y, i32 width, i32 height) ptr as "wl_proxy_marshal_flags"
      fn _c_wl_surface_damage(ptr proxy, i32 opcode, ptr interface, u32 version, u32 flags, i32 x, i32 y, i32 width, i32 height) ptr as "wl_proxy_marshal_flags"
      fn wl_proxy_destroy(ptr proxy) any
      fn wl_proxy_add_listener(ptr proxy, ptr implementation, ptr data) i32
      fn wl_display_connect(ptr name) ptr
      fn wl_display_disconnect(ptr display) any
      fn wl_display_flush(ptr display) i32
      fn wl_display_roundtrip(ptr display) i32
      fn wl_display_get_fd(ptr display) i32
      fn wl_display_get_error(ptr display) i32
      fn wl_display_dispatch_pending(ptr display) i32
      fn wl_display_dispatch(ptr display) i32
      fn wl_display_prepare_read(ptr display) i32
      fn wl_display_read_events(ptr display) i32
      fn wl_display_create_queue(ptr display) ptr
      fn wl_display_cancel_read(ptr display) any
      fn wl_display_prepare_read_queue(ptr display, ptr queue) i32
      fn wl_display_dispatch_queue_pending(ptr display, ptr queue) i32
      fn wl_event_queue_destroy(ptr queue) any
      fn wl_proxy_create_wrapper(ptr proxy) ptr
      fn wl_proxy_get_user_data(ptr proxy) ptr
      fn wl_proxy_get_version(ptr proxy) u32
      fn wl_proxy_set_queue(ptr proxy, ptr queue) any
      fn wl_proxy_set_user_data(ptr proxy, ptr user_data) any
      fn wl_proxy_wrapper_destroy(ptr proxy_wrapper) any
   }
   extern "wayland-cursor" {
      fn wl_cursor_theme_load(ptr name, i32 size, ptr shm) ptr
      fn wl_cursor_theme_get_cursor(ptr theme, ptr name) ptr
      fn wl_cursor_theme_destroy(ptr theme) any
      fn wl_cursor_image_get_buffer(ptr image) ptr
   }
   extern "xkbcommon" {
      fn xkb_context_new(i32 flags) ptr
      fn xkb_context_unref(ptr context) any
      fn xkb_keymap_new_from_string(ptr context, ptr string, i32 format, i32 flags) ptr
      fn xkb_keymap_mod_get_index(ptr keymap, ptr name) u32
      fn xkb_keymap_unref(ptr keymap) any
      fn xkb_keysym_get_name(u32 keysym, ptr buffer, u64 size) i32
      fn xkb_keysym_to_utf32(u32 keysym) u32
      fn xkb_state_key_get_one_sym(ptr state, u32 key) u32
      fn xkb_state_key_get_utf8(ptr state, u32 key, ptr buffer, u64 size) i32
      fn xkb_state_mod_index_is_active(ptr state, u32 idx, i32 type) i32
      fn xkb_state_new(ptr keymap) ptr
      fn xkb_state_unref(ptr state) any
      fn xkb_state_update_mask(ptr state, u32 depressed, u32 latched, u32 locked, u32 group, u32 layout_, u32 group_locked) i32
   }
   extern "" {
      fn close(i32 fd) i32
      fn memfd_create(ptr name, u32 flags) i32
      fn ftruncate(i32 fd, i64 length) i32
      fn wl_close_fd(i32 fd) i32 as "close"
      fn mmap(ptr addr, u64 length, i32 prot, i32 flags, i32 fd, i64 offset) ptr
      fn munmap(ptr addr, u64 length) i32
      fn wayland_pipe(ptr fds) i32 as "pipe"
      fn wayland_poll(ptr fds, u64 nfds, i32 timeout) i32 as "poll"
      fn wl_read(i32 fd, ptr buf, u64 count) i64 as "read"
      fn strdup(ptr s) ptr
      fn wl_write(i32 fd, ptr buf, u64 count) i64 as "write"
      fn wl_fcntl(i32 fd, i32 cmd, i32 flags) i32 as "fcntl"
   }
} #else {
   fn wl_proxy_marshal_flags(..._args) any {
      "Stub for Wayland proxy marshaling on non-Wayland builds."
      0
   }
   fn wl_proxy_destroy(..._args) any {
      "Runs the wl proxy destroy operation."
      0
   }
   fn wl_proxy_add_listener(..._args) any {
      "Runs the wl proxy add listener operation."
      0
   }
   fn wl_display_connect(..._args) any {
      "Runs the wl display connect operation."
      0
   }
   fn wl_display_disconnect(..._args) any {
      "Runs the wl display disconnect operation."
      0
   }
   fn wl_display_flush(..._args) any {
      "Runs the wl display flush operation."
      0
   }
   fn wl_display_roundtrip(..._args) any {
      "Runs the wl display roundtrip operation."
      0
   }
   fn wl_display_get_fd(..._args) any {
      "Runs the wl display get fd operation."
      0
   }
   fn wl_display_get_error(..._args) any {
      "Runs the wl display get error operation."
      0
   }
   fn wl_display_dispatch_pending(..._args) any {
      "Runs the wl display dispatch pending operation."
      0
   }
   fn wl_display_dispatch(..._args) any {
      "Runs the wl display dispatch operation."
      0
   }
   fn wl_display_prepare_read(..._args) any {
      "Runs the wl display prepare read operation."
      0
   }
   fn wl_display_read_events(..._args) any {
      "Runs the wl display read events operation."
      0
   }
   fn wl_display_create_queue(..._args) any {
      "Runs the wl display create queue operation."
      0
   }
   fn wl_display_cancel_read(..._args) any {
      "Runs the wl display cancel read operation."
      0
   }
   fn wl_display_prepare_read_queue(..._args) any {
      "Runs the wl display prepare read queue operation."
      0
   }
   fn wl_display_dispatch_queue_pending(..._args) any {
      "Runs the wl display dispatch queue pending operation."
      0
   }
   fn wl_event_queue_destroy(..._args) any {
      "Runs the wl event queue destroy operation."
      0
   }
   fn wl_proxy_create_wrapper(..._args) any {
      "Runs the wl proxy create wrapper operation."
      0
   }
   fn wl_proxy_get_user_data(..._args) any {
      "Runs the wl proxy get user data operation."
      0
   }
   fn wl_proxy_get_version(..._args) any {
      "Runs the wl proxy get version operation."
      0
   }
   fn wl_proxy_set_queue(..._args) any {
      "Runs the wl proxy set queue operation."
      0
   }
   fn wl_proxy_set_user_data(..._args) any {
      "Runs the wl proxy set user data operation."
      0
   }
   fn wl_proxy_wrapper_destroy(..._args) any {
      "Runs the wl proxy wrapper destroy operation."
      0
   }
   fn wl_cursor_theme_load(..._args) any {
      "Runs the wl cursor theme load operation."
      0
   }
   fn wl_cursor_theme_get_cursor(..._args) any {
      "Runs the wl cursor theme get cursor operation."
      0
   }
   fn wl_cursor_theme_destroy(..._args) any {
      "Runs the wl cursor theme destroy operation."
      0
   }
   fn wl_cursor_image_get_buffer(..._args) any {
      "Runs the wl cursor image get buffer operation."
      0
   }
   fn xkb_context_new(..._args) any {
      "Runs the xkb context new operation."
      0
   }
   fn xkb_context_unref(..._args) any {
      "Runs the xkb context unref operation."
      0
   }
   fn xkb_keymap_new_from_string(..._args) any {
      "Runs the xkb keymap new from string operation."
      0
   }
   fn xkb_keymap_mod_get_index(..._args) any {
      "Runs the xkb keymap mod get index operation."
      0
   }
   fn xkb_keymap_unref(..._args) any {
      "Runs the xkb keymap unref operation."
      0
   }
   fn xkb_keysym_get_name(..._args) any {
      "Runs the xkb keysym get name operation."
      0
   }
   fn xkb_keysym_to_utf32(..._args) any {
      "Runs the xkb keysym to utf32 operation."
      0
   }
   fn xkb_state_key_get_one_sym(..._args) any {
      "Runs the xkb state key get one sym operation."
      0
   }
   fn xkb_state_key_get_utf8(..._args) any {
      "Runs the xkb state key get utf8 operation."
      0
   }
   fn xkb_state_mod_index_is_active(..._args) any {
      "Returns whether xkb state mod index is active."
      0
   }
   fn xkb_state_new(..._args) any {
      "Runs the xkb state new operation."
      0
   }
   fn xkb_state_unref(..._args) any {
      "Runs the xkb state unref operation."
      0
   }
   fn xkb_state_update_mask(..._args) any {
      "Runs the xkb state update mask operation."
      0
   }
   fn close(..._args) any {
      "Closes close."
      0
   }
   fn wl_close_fd(..._args) any {
      "Closes a file descriptor(stub)."
      0
   }
   fn mmap(..._args) any {
      "Runs the mmap operation."
      return -1
   }
   fn munmap(..._args) any {
      "Runs the munmap operation."
      0
   }
   fn wayland_pipe(..._args) any {
      "Runs the pipe operation."
      return -1
   }
   fn wayland_poll(ptr fds, u64 nfds, i32 timeout) i32 {
      "Polls poll."
      0
   }
   fn wl_read(..._args) any {
      "Reads read."
      0
   }
   fn strdup(..._args) any {
      "Runs the strdup operation."
      0
   }
   fn wl_write(..._args) any {
      "Writes write."
      0
   }
   fn wl_fcntl(..._args) int {
      "Stub for non-Linux file descriptor control."
      -1
   }
   fn memfd_create(..._args) int { -1 }
   fn ftruncate(..._args) int { -1 }
}

fn _is_debug() bool { ui_debug.debug_enabled() }

fn _dbg(any msg) any { if _is_debug() { ui_debug.print_text("[wayland] " + msg) } }

fn _dbgu(any msg) any { if _is_debug() { ui_debug.print_text("[wayland:v] " + msg) } }

fn _dbg_err(any msg) any { if _is_debug() { ui_debug.print_text("[wayland:ERROR] " + msg) } }
mut any _wayland_globals = nil

fn set_globals(any g) any {
   "Overrides the process-global Wayland state dictionary."
   _wayland_globals = g
}

def VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR = 1000006000
def POLLIN = 0x0001
def WL_SEAT_CAPABILITY_POINTER = 1
def WL_SEAT_CAPABILITY_KEYBOARD = 2
def WL_SEAT_CAPABILITY_TOUCH = 4
def WL_DISPLAY_GET_REGISTRY = 1
def WL_REGISTRY_BIND = 0
def WL_COMPOSITOR_CREATE_SURFACE = 0
def WL_SEAT_GET_POINTER = 0
def WL_SEAT_GET_KEYBOARD = 1
def WL_SEAT_GET_TOUCH = 2
def WL_DATA_DEVICE_MANAGER_GET_DATA_DEVICE = 1
def WL_OUTPUT_MODE_CURRENT = 0x1
def WL_SURFACE_ATTACH = 1
def WL_SURFACE_FRAME = 3
def WL_SURFACE_COMMIT = 6
def WL_SURFACE_SET_BUFFER_SCALE = 8
def XDG_WM_BASE_PONG = 3
def XDG_WM_BASE_GET_XDG_SURFACE = 2
def XDG_SURFACE_GET_TOPLEVEL = 1
def XDG_SURFACE_ACK_CONFIGURE = 4
def XDG_TOPLEVEL_SET_TITLE = 2
def XDG_TOPLEVEL_SET_APP_ID = 3
def XDG_TOPLEVEL_SET_MIN_SIZE = 8
def XDG_TOPLEVEL_SET_MAX_SIZE = 7
def XDG_TOPLEVEL_SET_MAXIMIZED = 9
def XDG_TOPLEVEL_UNSET_MAXIMIZED = 10
def XDG_TOPLEVEL_SET_FULLSCREEN = 11
def XDG_TOPLEVEL_UNSET_FULLSCREEN = 12
def XDG_TOPLEVEL_SET_MINIMIZED = 13
def XDG_TOPLEVEL_STATE_MAXIMIZED = 1
def XDG_TOPLEVEL_STATE_FULLSCREEN = 2
def XDG_TOPLEVEL_STATE_RESIZING = 3
def XDG_TOPLEVEL_STATE_ACTIVATED = 4
def _WG_COMPOSITOR = 0
def _WG_SUBCOMPOSITOR = 8
def _WG_SHM = 16
def _WG_SEAT = 24
def _WG_DATA_DEVICE_MANAGER = 32
def _WG_OUTPUT_COUNT = 40
def _WG_COMPOSITOR_VER = 48
def _WG_SUBCOMPOSITOR_VER = 56
def _WG_SHM_VER = 64
def _WG_SEAT_VER = 72
def _WG_DATA_DEVICE_MANAGER_VER = 80
def _WG_POINTER = 88
def _WG_KEYBOARD = 96
def _WG_DATA_DEVICE = 104
def _WG_SEAT_CAPS = 112
def _WG_SEAT_NAME = 120
def _WG_SEAT_LISTENER = 128
def _WG_OUTPUTS = 136
def _WG_OUTPUT_CAP = 144
def _WG_WM_BASE = 152
def _WG_WM_BASE_VER = 160
def _WG_WM_BASE_LISTENER = 168
def _WG_POINTER_LISTENER = 176
def _WG_KEYBOARD_LISTENER = 184
def _WG_POINTER_FOCUS = 192
def _WG_KEYBOARD_FOCUS = 200
def _WG_MODS_DEPRESSED = 208
def _WG_MODS_LATCHED = 216
def _WG_MODS_LOCKED = 224
def _WG_MODS_GROUP = 232
def _WG_KEYBOARD_MODS = 208
def _WG_POINTER_ENTER_SERIAL = 240
def _WG_POINTER_BUTTON_SERIAL = 248
def _WG_XKB_CONTEXT = 256
def _WG_XKB_KEYMAP = 264
def _WG_XKB_STATE = 272
def _WG_XKB_MOD_SHIFT = 280
def _WG_XKB_MOD_CTRL = 288
def _WG_XKB_MOD_ALT = 296
def _WG_XKB_MOD_SUPER = 304
def _WG_XKB_MOD_CAPS = 312
def _WG_XKB_MOD_NUM = 320
def _WG_RELATIVE_POINTER_MANAGER = 328
def _WG_RELATIVE_POINTER_MANAGER_VER = 336
def _WG_POINTER_CONSTRAINTS = 344
def _WG_POINTER_CONSTRAINTS_VER = 352
def _WG_DATA_DEVICE_LISTENER = 360
def _WG_CLIPBOARD_OFFER = 368
def _WG_REPEAT_RATE = 376
def _WG_REPEAT_DELAY = 384
def _WG_REPEAT_KEY = 392
def _WG_REPEAT_SCANCODE = 400
def _WG_REPEAT_START_NS = 408
def _WG_REPEAT_LAST_NS = 416
def _WG_DECORATION_MANAGER = 424
def _WG_DECORATION_MANAGER_VER = 432
def _WG_TEXT_INPUT_MANAGER = 440
def _WG_VIEWPORTER = 448
def _WG_FRACTIONAL_SCALE_MANAGER = 456
def _WG_DISPLAY = 464
def _WG_DND_OFFER = 472
def _WG_DND_SURFACE = 480
def _WG_SCROLL_AXIS_DX = 488
def _WG_SCROLL_AXIS_DY = 492
def _WG_SCROLL_VALUE120_DX = 496
def _WG_SCROLL_VALUE120_DY = 500
def _WG_SCROLL_DISCRETE_DX = 504
def _WG_SCROLL_DISCRETE_DY = 508
def _WG_SCROLL_HAS_AXIS = 512
def _WG_SCROLL_HAS_VALUE120 = 516
def _WG_SCROLL_HAS_DISCRETE = 520
def _WG_SCROLL_AXIS_SOURCE = 524
def _WG_PENDING_EVENTS = 528
def _WG_PENDING_SURFACE = 536
def _WG_PENDING_X = 544
def _WG_PENDING_Y = 548
def _WG_PENDING_BUTTON = 552
def _WG_PENDING_ACTION = 556
def _WG_REPEAT_CHAR = 560
def _WG_DND_READ_FD = 568
def _WG_DND_READ_BUFFER = 576
def _WG_DND_READ_LEN = 584
def _WG_DND_READ_SURFACE = 592
def _WG_DND_READ_OFFER = 600
def _WG_TOUCH = 608
def _WG_TOUCH_LISTENER = 616
def _WG_SELECTION_SERIAL = 624
def _WG_SELECTION_SURFACE = 632
def _WG_DRAG_PRESS_SURFACE = 640
def _WG_DRAG_PRESS_BUTTON = 648
def _WG_DRAG_PRESS_SERIAL = 656
def _WG_DND_READ_DEADLINE = 664
def _WG_ACTIVATION = 672
def _WG_SIZE = 680
def _WRS_HANDLE = 0
def _WRS_WIDTH = 8
def _WRS_HEIGHT = 16
def _WRS_CONFIGURE = 24
def _WRS_CLOSE = 32
def _WRS_MAXIMIZED = 40
def _WRS_FULLSCREEN = 48
def _WRS_ACTIVATED = 56
def _WRS_FLAGS_DIRTY = 64

;; Deferred xdg_surface.ack_configure.  Acknowledging binds the next commit to
;; the configured size, so a resize is acknowledged only once a buffer of that
;; size exists.  _WRS_ACK_SERIAL holds serial + 1; zero means nothing pending.
def _WRS_ACK_SERIAL = 72
def _WRS_ACK_SURFACE = 80
def _WRS_BUFFER_W = 88
def _WRS_BUFFER_H = 96
def _WRS_DEFER_ACK = 104
def _WRS_FLOAT_W = 112
def _WRS_FLOAT_H = 120
def _WRS_WAS_TILED = 128
def _WRS_SIZE = 136
mut _display_fatal = false
def _WP_PENDING_SURFACE = 1
def _WP_PENDING_MOTION = 2
def _WP_PENDING_BUTTON = 4
def _WP_SET_CURSOR = 0
def _WP_RELEASE = 1

;; Same upper bound as the clipboard and shared file-URI parser.
def _DND_PAYLOAD_LIMIT = 4194304

;; Registry keys are numeric surface addresses on both creation and callback
;; paths. A typed pointer and a load64_h integer have different dynamic keys.
mut dict _windows = dict(8)
mut _pending_events = []
mut _clipboard_text = ""
mut _clipboard_source = 0
mut str _clipboard_uris = ""
mut str _clipboard_gnome = ""
mut _drag_source = 0
mut str _drag_text = ""
mut _drag_surface = 0
mut int _drag_button = -1
mut _wl_data_source_iface = 0
mut _data_source_listener = 0
mut _cursor_theme = 0
mut _cursor_surface = 0
mut dict _custom_cursor_resources = dict(8)
mut _wl_client_lib = 0

comptime table WaylandScancodeKey {
   1 -> KEY_ESCAPE
   2..10 -> KEY_1 + (raw - 2)
   11 -> KEY_0
   12 -> KEY_MINUS
   13 -> KEY_EQUAL
   14 -> KEY_BACKSPACE
   15 -> KEY_TAB
   16 -> KEY_Q
   17 -> KEY_W
   18 -> KEY_E
   19 -> KEY_R
   20 -> KEY_T
   21 -> KEY_Y
   22 -> KEY_U
   23 -> KEY_I
   24 -> KEY_O
   25 -> KEY_P
   26 -> KEY_LEFT_BRACKET
   27 -> KEY_RIGHT_BRACKET
   28 -> KEY_ENTER
   29 -> KEY_LEFT_CONTROL
   30 -> KEY_A
   31 -> KEY_S
   32 -> KEY_D
   33 -> KEY_F
   34 -> KEY_G
   35 -> KEY_H
   36 -> KEY_J
   37 -> KEY_K
   38 -> KEY_L
   39 -> KEY_SEMICOLON
   40 -> KEY_APOSTROPHE
   41 -> KEY_GRAVE_ACCENT
   42 -> KEY_LEFT_SHIFT
   43 -> KEY_BACKSLASH
   44 -> KEY_Z
   45 -> KEY_X
   46 -> KEY_C
   47 -> KEY_V
   48 -> KEY_B
   49 -> KEY_N
   50 -> KEY_M
   51 -> KEY_COMMA
   52 -> KEY_PERIOD
   53 -> KEY_SLASH
   54 -> KEY_RIGHT_SHIFT
   55 -> KEY_KP_MULTIPLY
   56 -> KEY_LEFT_ALT
   57 -> KEY_SPACE
   58 -> KEY_CAPS_LOCK
   59..68 -> KEY_F1 + (raw - 59)
   69 -> KEY_NUM_LOCK
   70 -> KEY_SCROLL_LOCK
   71..73 -> KEY_KP_7 + (raw - 71)
   74 -> KEY_KP_SUBTRACT
   75..77 -> KEY_KP_4 + (raw - 75)
   78 -> KEY_KP_ADD
   79..81 -> KEY_KP_1 + (raw - 79)
   82 -> KEY_KP_0
   83 -> KEY_KP_DECIMAL
   86 -> KEY_WORLD_2
   87 -> KEY_F11
   88 -> KEY_F12
   89 -> KEY_KP_EQUAL
   97 -> KEY_RIGHT_CONTROL
   98 -> KEY_KP_DIVIDE
   99 -> KEY_PRINT_SCREEN
   100 -> KEY_RIGHT_ALT
   102 -> KEY_HOME
   103 -> KEY_UP
   104 -> KEY_PAGE_UP
   105 -> KEY_LEFT
   106 -> KEY_RIGHT
   107 -> KEY_END
   108 -> KEY_DOWN
   109 -> KEY_PAGE_DOWN
   110 -> KEY_INSERT
   111 -> KEY_DELETE
   119 -> KEY_PAUSE
   125 -> KEY_LEFT_SUPER
   126 -> KEY_RIGHT_SUPER
   127 -> KEY_MENU
   183..194 -> KEY_F13 + (raw - 183)
   _ -> default
}

fn _translate_wayland_scancode(any scancode) int { comptime match WaylandScancodeKey(int(scancode), 0) }

fn _push_event(any win, int typ, any data=0) any {
   if !win { return 0 }
   def h = win.get("handle", 0)
   if !is_list(_pending_events) { _pending_events = [] }
   _pending_events = _pending_events.append(ui_event.make_event(typ, h, h, data))
}

fn _broadcast_event(int typ, any data=0) any {
   def keys = dict_keys(_windows)
   mut i = 0
   def keys_n = keys.len
   while i < keys_n {
      def win = dict_get(_windows, int(keys.get(i)), 0)
      if is_dict(win) {
         _push_event(win, typ, data)
      }
      i += 1
   }
}

def _WO_PROXY = 0
def _WO_GLOBAL_NAME = 8
def _WO_LISTENER = 16
def _WO_NAME = 24
def _WO_DESCRIPTION = 32
def _WO_X = 40
def _WO_Y = 48
def _WO_WIDTH_MM = 56
def _WO_HEIGHT_MM = 64
def _WO_SCALE = 72
def _WO_MODE_W = 80
def _WO_MODE_H = 88
def _WO_REFRESH = 96
def _WO_ANNOUNCED = 104
def _WO_TRANSFORM = 108
def _WO_SIZE = 112
def _WL_IFACE_SZ = 40
def _WL_MSG_SZ = 24

fn _build_msgs(list msgs) any {
   def n = msgs.len
   def ms = malloc(_WL_MSG_SZ * n)
   if !ms { return 0 }
   mut i = 0
   while i < n {
      def m = msgs.get(i)
      def msg = ms + i * _WL_MSG_SZ
      store64_h(msg, cstr(m.get(0)), 0)
      store64_h(msg, cstr(m.get(1)), 8)
      def types_list = m.get(2, 0)
      if types_list && is_list(types_list) {
         def types_n = types_list.len
         def ts = malloc(8 * types_n)
         if !ts { store64_h(msg, 0, 16) } else {
            mut j = 0
            while j < types_n {
               store64_h(ts, types_list.get(j, 0), j * 8)
               j += 1
            }
            store64_h(msg, ts, 16)
         }
      } else {
         store64_h(msg, 0, 16)
      }
      i += 1
   }
   ms
}

fn _create_interface(str name, int version, any methods=0, any events=0) any {
   def iface = malloc(_WL_IFACE_SZ)
   if !iface { return 0 }
   memset(iface, 0, _WL_IFACE_SZ)
   store64_h(iface, cstr(name), 0)
   store32(iface, int(version), 8)
   if methods {
      store32(iface, methods.len, 12)
      store64_h(iface, _build_msgs(methods), 16)
   }
   if events {
      store32(iface, events.len, 24)
      store64_h(iface, _build_msgs(events), 32)
   }
   iface
}

mut _wp_relative_pointer_manager_interface = 0
mut _wp_relative_pointer_interface = 0
mut _wp_pointer_constraints_interface = 0
mut _wp_locked_pointer_interface = 0
mut _wp_confined_pointer_interface = 0
mut _wp_decoration_manager_interface = 0
mut _wp_toplevel_decoration_interface = 0
mut _wp_text_input_interface = 0
mut _wp_text_input_manager_interface = 0
mut _wp_viewporter_interface = 0
mut _wp_viewport_interface = 0
mut _wp_fractional_scale_interface = 0
mut _wp_fractional_scale_manager_interface = 0
mut _xdg_positioner_interface = 0
mut _xdg_toplevel_interface = 0
mut _xdg_surface_interface = 0
mut _xdg_wm_base_interface = 0
mut _xdg_activation_interface = 0
mut _xdg_activation_token_interface = 0
mut _wl_registry_interface_local = 0
mut _wl_compositor_interface_local = 0
mut _wl_surface_interface_local = 0
mut _wl_region_interface_local = 0
mut _wl_shm_interface_local = 0
mut _wl_shm_pool_interface_local = 0
mut _wl_buffer_interface_local = 0
mut _wl_seat_interface_local = 0
mut _wl_pointer_interface_local = 0
mut _wl_keyboard_interface_local = 0
mut _wl_touch_interface_local = 0
mut _wl_output_interface_local = 0
mut _wl_data_device_manager_interface_local = 0
mut _wl_data_device_interface_local = 0
mut _wl_data_offer_interface_local = 0
mut _wl_data_source_interface_local = 0
mut _wl_callback_interface_local = 0
mut _wl_subcompositor_interface_local = 0
mut _wl_subsurface_interface_local = 0

fn _init_core_interfaces_base() any {
   _wl_callback_interface_local = _create_interface(
      "wl_callback", 1, 0, [["done", "u", 0]],
   )
   _wl_buffer_interface_local = _create_interface(
      "wl_buffer", 1, [["destroy", "", 0]], [["release", "", 0]],
   )
   _wl_region_interface_local = _create_interface(
      "wl_region", 7,
      [["destroy", "", 0], ["add", "iiii", 0], ["subtract", "iiii", 0]],
      0,
   )
   _wl_output_interface_local = _create_interface(
      "wl_output", 4, [["release", "", 0]],
      [
         ["geometry", "iiiiissi", 0], ["mode", "uiii", 0], ["done", "", 0],
         ["scale", "i", 0], ["name", "s", 0], ["description", "s", 0],
      ],
   )
   def wl_surface_attach_types = [_wl_buffer_interface_local, 0, 0]
   def wl_surface_frame_types = [_wl_callback_interface_local]
   def wl_surface_region_types = [_wl_region_interface_local]
   def wl_surface_output_types = [_wl_output_interface_local]
   _wl_surface_interface_local = _create_interface("wl_surface", 4,
      [
         ["destroy", "", 0], ["attach", "?oii", wl_surface_attach_types],
         ["damage", "iiii", 0], ["frame", "n", wl_surface_frame_types],
         ["set_opaque_region", "?o", wl_surface_region_types],
         ["set_input_region", "?o", wl_surface_region_types],
         ["commit", "", 0], ["set_buffer_transform", "i", 0],
         ["set_buffer_scale", "i", 0], ["damage_buffer", "iiii", 0],
      ],
      [["enter", "o", wl_surface_output_types], ["leave", "o", wl_surface_output_types]],
   )
   def wl_touch_down_types = [0, 0, _wl_surface_interface_local, 0, 0, 0]
   _wl_touch_interface_local = _create_interface("wl_touch", 1, 0, [
         ["down", "uuoiff", wl_touch_down_types], ["up", "uui", 0],
         ["motion", "uiff", 0], ["frame", "", 0], ["cancel", "", 0],
      ])
   def wl_pointer_set_cursor_types = [0, _wl_surface_interface_local, 0, 0]
   def wl_pointer_enter_types = [0, _wl_surface_interface_local, 0, 0]
   def wl_pointer_leave_types = [0, _wl_surface_interface_local]
   _wl_pointer_interface_local = _create_interface("wl_pointer", 5,
      [["set_cursor", "u?oii", wl_pointer_set_cursor_types], ["release", "", 0]],
      [
         ["enter", "uoff", wl_pointer_enter_types], ["leave", "uo", wl_pointer_leave_types],
         ["motion", "uff", 0], ["button", "uuuu", 0], ["axis", "uuf", 0],
         ["frame", "", 0], ["axis_source", "u", 0], ["axis_stop", "uu", 0],
         ["axis_discrete", "ui", 0],
      ],
   )
   def wl_keyboard_surface_types = [0, _wl_surface_interface_local]
   def wl_keyboard_enter_types = [0, _wl_surface_interface_local, 0]
   _wl_keyboard_interface_local = _create_interface("wl_keyboard", 5,
      [["release", "", 0]],
      [
         ["keymap", "uhu", 0], ["enter", "uoa", wl_keyboard_enter_types],
         ["leave", "uo", wl_keyboard_surface_types], ["key", "uuuu", 0],
         ["modifiers", "uuuuu", 0], ["repeat_info", "ii", 0],
      ],
   )
   _wl_seat_interface_local = _create_interface("wl_seat", 5,
      [
         ["get_pointer", "n", [_wl_pointer_interface_local]],
         ["get_keyboard", "n", [_wl_keyboard_interface_local]],
         ["get_touch", "n", [_wl_touch_interface_local]],
         ["release", "", 0],
      ],
      [["capabilities", "u", 0], ["name", "s", 0]],
   )
}

fn _init_core_interfaces_data() any {
   _wl_data_offer_interface_local = _create_interface("wl_data_offer", 3,
      [
         ["accept", "u?s", 0], ["receive", "sh", 0], ["destroy", "", 0],
         ["finish", "", 0], ["set_actions", "uu", 0],
      ],
      [["offer", "s", 0], ["source_actions", "u", 0], ["action", "u", 0]],
   )
   _wl_data_source_interface_local = _create_interface("wl_data_source", 3,
      [["offer", "s", 0], ["destroy", "", 0], ["set_actions", "u", 0]],
      [
         ["target", "?s", 0], ["send", "sh", 0], ["cancelled", "", 0],
         ["dnd_drop_performed", "", 0], ["dnd_finished", "", 0], ["action", "u", 0],
      ],
   )
   def wl_data_device_start_drag_types = [
      _wl_data_source_interface_local,
      _wl_surface_interface_local,
      _wl_surface_interface_local,
      0,
   ]
   def wl_data_device_enter_types = [
      0, _wl_surface_interface_local, 0, 0, _wl_data_offer_interface_local,
   ]
   _wl_data_device_interface_local = _create_interface("wl_data_device", 3,
      [
         ["start_drag", "?oo?ou", wl_data_device_start_drag_types],
         ["set_selection", "?ou", [_wl_data_source_interface_local, 0]],
         ["release", "", 0],
      ],
      [
         ["data_offer", "n", [_wl_data_offer_interface_local]],
         ["enter", "uoff?o", wl_data_device_enter_types],
         ["leave", "", 0], ["motion", "uff", 0], ["drop", "", 0],
         ["selection", "?o", [_wl_data_offer_interface_local]],
      ],
   )
   _wl_data_device_manager_interface_local = _create_interface("wl_data_device_manager", 3,
      [
         ["create_data_source", "n", [_wl_data_source_interface_local]],
         ["get_data_device", "no", [_wl_data_device_interface_local, _wl_seat_interface_local]],
      ],
      0,
   )
   _wl_shm_pool_interface_local = _create_interface(
      "wl_shm_pool", 1,
      [
         ["create_buffer", "niiiiu", [_wl_buffer_interface_local, 0, 0, 0, 0, 0]],
         ["destroy", "", 0], ["resize", "i", 0],
      ],
      0,
   )
   _wl_shm_interface_local = _create_interface(
      "wl_shm", 1,
      [["create_pool", "nhi", [_wl_shm_pool_interface_local, 0, 0]]],
      [["format", "u", 0]],
   )
}

fn _init_core_interfaces_shell() any {
   _wl_subsurface_interface_local = _create_interface("wl_subsurface", 1,
      [
         ["destroy", "", 0], ["set_position", "ii", 0],
         ["place_above", "o", [_wl_surface_interface_local]],
         ["place_below", "o", [_wl_surface_interface_local]],
         ["set_sync", "", 0], ["set_desync", "", 0],
      ],
      0,
   )
   def wl_subcompositor_get_subsurface_types = [
      _wl_subsurface_interface_local, _wl_surface_interface_local, _wl_surface_interface_local,
   ]
   _wl_subcompositor_interface_local = _create_interface(
      "wl_subcompositor", 1,
      [["destroy", "", 0], ["get_subsurface", "noo", wl_subcompositor_get_subsurface_types]],
      0,
   )
   _wl_compositor_interface_local = _create_interface(
      "wl_compositor", 4,
      [["create_surface", "n", [_wl_surface_interface_local]], ["create_region", "n", [_wl_region_interface_local]]],
      0,
   )
   _wl_registry_interface_local = _create_interface(
      "wl_registry", 1,
      [["bind", "usun", [0, 0, 0, 0]]],
      [["global", "usu", 0], ["global_remove", "u", 0]],
   )
}

fn _init_core_interfaces() any {
   if _wl_registry_interface_local { return 0 }
   _init_core_interfaces_base()
   _init_core_interfaces_data()
   _init_core_interfaces_shell()
}

fn _init_xdg_interfaces() any {
   _init_core_interfaces()
   if _xdg_wm_base_interface { return 0 }
   def wl_seat_iface = _interface_symbol("wl_seat_interface")
   def wl_output_iface = _interface_symbol("wl_output_interface")
   def wl_surface_iface = _interface_symbol("wl_surface_interface")
   _xdg_positioner_interface = _create_interface("xdg_positioner", 1,
      [["destroy", "", 0],
         ["set_size", "ii", 0],
         ["set_anchor_rect", "iiii", 0],
         ["set_anchor", "u", 0],
         ["set_gravity", "u", 0],
         ["set_constraint_adjustment", "u", 0],
         ["set_offset", "ii", 0]],
      0)
   _xdg_toplevel_interface = _create_interface("xdg_toplevel", 1,
      [["destroy", "", 0],
         ["set_parent", "?o", [0]],
         ["set_title", "s", 0],
         ["set_app_id", "s", 0],
         ["show_window_menu", "ouii", [wl_seat_iface]],
         ["move", "ou", [wl_seat_iface]],
         ["resize", "ouu", [wl_seat_iface]],
         ["set_max_size", "ii", 0],
         ["set_min_size", "ii", 0],
         ["set_maximized", "", 0],
         ["unset_maximized", "", 0],
         ["set_fullscreen", "?o", [wl_output_iface]],
         ["unset_fullscreen", "", 0],
         ["set_minimized", "", 0]],
      [["configure", "iia", 0],
         ["close", "", 0]])
   _xdg_surface_interface = _create_interface("xdg_surface", 1,
      [["destroy", "", 0],
         ["get_toplevel", "n", [_xdg_toplevel_interface]],
         ["get_popup", "n?oo", [0, _xdg_surface_interface, _xdg_positioner_interface]],
         ["set_window_geometry", "iiii", 0],
         ["ack_configure", "u", 0]],
      [["configure", "u", 0]])
   _xdg_wm_base_interface = _create_interface("xdg_wm_base", 1,
      [["destroy", "", 0],
         ["create_positioner", "n", [_xdg_positioner_interface]],
         ["get_xdg_surface", "no", [_xdg_surface_interface, wl_surface_iface]],
         ["pong", "u", 0]],
      [["ping", "u", 0]])
}

fn _init_activation_interfaces() any {
   _init_core_interfaces()
   if _xdg_activation_interface { return 0 }
   def wl_seat_iface = _interface_symbol("wl_seat_interface")
   def wl_surface_iface = _interface_symbol("wl_surface_interface")
   _xdg_activation_token_interface = _create_interface("xdg_activation_token_v1", 1,
      [["set_serial", "uo", [0, wl_seat_iface]],
         ["set_app_id", "s", 0],
         ["set_surface", "o", [wl_surface_iface]],
         ["commit", "", 0],
         ["destroy", "", 0]],
      [["done", "s", 0]])
   _xdg_activation_interface = _create_interface("xdg_activation_v1", 1,
      [["destroy", "", 0],
         ["get_activation_token", "n", [_xdg_activation_token_interface]],
         ["activate", "so", [0, wl_surface_iface]]])
}

fn _init_unstable_interfaces() any {
   _init_core_interfaces()
   _init_xdg_interfaces()
   if _wp_relative_pointer_manager_interface { return 0 }
   def wl_pointer_iface = _interface_symbol("wl_pointer_interface")
   def wl_region_iface = _interface_symbol("wl_region_interface")
   def wl_surface_iface = _interface_symbol("wl_surface_interface")
   def wl_seat_iface = _interface_symbol("wl_seat_interface")
   _wp_relative_pointer_interface = _create_interface("zwp_relative_pointer_v1", 1,
      [["destroy", "", 0]],
      [["relative_motion", "uuffff", 0]])
   _wp_relative_pointer_manager_interface = _create_interface("zwp_relative_pointer_manager_v1", 1,
      [["destroy", "", 0],
         ["get_relative_pointer", "no", [_wp_relative_pointer_interface, wl_pointer_iface]]])
   _wp_locked_pointer_interface = _create_interface("zwp_locked_pointer_v1", 1,
      [["destroy", "", 0],
         ["set_cursor_position_hint", "ff", 0],
         ["set_region", "?o", [wl_region_iface]]],
      [["locked", "", 0],
         ["unlocked", "", 0]])
   _wp_confined_pointer_interface = _create_interface("zwp_confined_pointer_v1", 1,
      [["destroy", "", 0],
         ["set_region", "?o", [wl_region_iface]]],
      [["confined", "", 0],
         ["unconfined", "", 0]])
   def lock_pointer_types = [
      _wp_locked_pointer_interface,
      wl_surface_iface,
      wl_pointer_iface,
      wl_region_iface,
      0,
   ]
   def confine_pointer_types = [
      _wp_confined_pointer_interface,
      wl_surface_iface,
      wl_pointer_iface,
      wl_region_iface,
      0,
   ]
   _wp_pointer_constraints_interface = _create_interface("zwp_pointer_constraints_v1", 1,
      [["destroy", "", 0],
         ["lock_pointer", "noo?ou", lock_pointer_types],
         ["confine_pointer", "noo?ou", confine_pointer_types]])
   _wp_toplevel_decoration_interface = _create_interface("zxdg_toplevel_decoration_v1", 1,
      [["destroy", "", 0],
         ["set_mode", "u", 0],
         ["unset_mode", "n", 0]],
      [["configure", "u", 0]])
   _wp_decoration_manager_interface = _create_interface("zxdg_decoration_manager_v1", 1,
      [["destroy", "", 0],
         ["get_toplevel_decoration", "no", [_wp_toplevel_decoration_interface, _xdg_toplevel_interface]]])
   ;; Message order is the protocol's (text-input-unstable-v3.xml): opcodes
   ;; are positions, so a reordered table sends the wrong request.
   _wp_text_input_interface = _create_interface("zwp_text_input_v3", 1,
      [["destroy", "", 0],
         ["enable", "", 0],
         ["disable", "", 0],
         ["set_surrounding_text", "sii", 0],
         ["set_text_change_cause", "u", 0],
         ["set_content_type", "uu", 0],
         ["set_cursor_rectangle", "iiii", 0],
         ["commit", "", 0]],
      [["enter", "o", [wl_surface_iface]],
         ["leave", "o", [wl_surface_iface]],
         ["preedit_string", "?sii", 0],
         ["commit_string", "?s", 0],
         ["delete_surrounding_text", "uu", 0],
         ["done", "u", 0]])
   _wp_text_input_manager_interface = _create_interface("zwp_text_input_manager_v3", 1,
      [["destroy", "", 0],
         ["get_text_input", "no", [_wp_text_input_interface, wl_seat_iface]]],
      0)
   _wp_viewport_interface = _create_interface("wp_viewport", 1,
      [["destroy", "", 0],
         ["set_source", "ffff", 0],
         ["set_destination", "ii", 0]],
      0)
   _wp_viewporter_interface = _create_interface("wp_viewporter", 1,
      [["destroy", "", 0],
         ["get_viewport", "no", [_wp_viewport_interface, wl_surface_iface]]],
      0)
   _wp_fractional_scale_interface = _create_interface("wp_fractional_scale_v1", 1,
      [["destroy", "", 0]],
      [["preferred_scale", "u", 0]])
   _wp_fractional_scale_manager_interface = _create_interface("wp_fractional_scale_manager_v1", 1,
      [["destroy", "", 0],
         ["get_fractional_scale", "no", [_wp_fractional_scale_interface, wl_surface_iface]]],
      0)
}

#include <sys/mman.h>
#include <unistd.h>
#include <string.h>
def XKB_KEYMAP_FORMAT_TEXT_V1 = 1
def XKB_STATE_MODS_DEPRESSED = 1
def XKB_STATE_MODS_LATCHED = 2
def XKB_STATE_MODS_LOCKED = 4
def XKB_STATE_LAYOUT_EFFECTIVE = 1
def PROT_READ = 0x1
def PROT_READ_WRITE = 0x3
def MAP_PRIVATE = 0x02
def MAP_SHARED = 0x01

comptime template _wl_marshal_flags_wrap0(name){
   fn ${name}(any proxy, int opcode, any interface, int version, any flags) any {
      #linux { return _c_wl_proxy_marshal_flags0(proxy, opcode, interface, version, flags) }
      #else { return 0 } #endif
   }
}

comptime template _wl_marshal_flags_wrap1(name){
   fn ${name}(any proxy, int opcode, any interface, int version, any flags, any arg0) any {
      #linux { return _c_wl_proxy_marshal_flags1(proxy, opcode, interface, version, flags, arg0) }
      #else { return 0 } #endif
   }
}

comptime template _wl_marshal_flags_wrap2(name){
   fn ${name}(any proxy, int opcode, any interface, int version, any flags, any arg0, any arg1) any {
      #linux { return _c_wl_proxy_marshal_flags2(proxy, opcode, interface, version, flags, arg0, arg1) }
      #else { return 0 } #endif
   }
}

comptime template _wl_marshal_flags_wrap3(name){
   fn ${name}(any proxy, int opcode, any interface, int version, any flags, any arg0, any arg1, any arg2) any {
      #linux { return _c_wl_proxy_marshal_flags3(proxy, opcode, interface, version, flags, arg0, arg1, arg2) }
      #else { return 0 } #endif
   }
}

comptime template _wl_marshal_flags_wrap4(name){
   fn ${name}(any proxy, int opcode, any interface, int version, any flags, any arg0, any arg1, any arg2, any arg3) any {
      #linux { return _c_wl_proxy_marshal_flags4(proxy, opcode, interface, version, flags, arg0, arg1, arg2, arg3) }
      #else { return 0 } #endif
   }
}

comptime template _wl_marshal_flags_wrap5(name){
   fn ${name}(any proxy, int opcode, any interface, int version, any flags, any arg0, any arg1, any arg2, any arg3, any arg4) any {
      #linux { return _c_wl_proxy_marshal_flags5(proxy, opcode, interface, version, flags, arg0, arg1, arg2, arg3, arg4) }
      #else { return 0 } #endif
   }
}

comptime emit _wl_marshal_flags_wrap1(wl_proxy_marshal_flags_ptr)
comptime emit _wl_marshal_flags_wrap2(wl_proxy_marshal_flags_ptr_ii)
comptime emit _wl_marshal_flags_wrap2(wl_proxy_marshal_flags_ptr_obj)
comptime emit _wl_marshal_flags_wrap4(wl_proxy_marshal_flags_cursor)
comptime emit _wl_marshal_flags_wrap2(wl_proxy_marshal_flags_rel_ptr)
comptime emit _wl_marshal_flags_wrap5(wl_proxy_marshal_flags_lock_ptr)
comptime emit _wl_marshal_flags_wrap3(wl_proxy_marshal_flags_obj_ii)
comptime emit _wl_marshal_flags_wrap1(wl_proxy_marshal_flags_str)
comptime emit _wl_marshal_flags_wrap2(wl_proxy_marshal_flags_obj_u)
comptime emit _wl_marshal_flags_wrap2(wl_proxy_marshal_flags_s_fd)
comptime emit _wl_marshal_flags_wrap0(wl_proxy_marshal_flags_void)
comptime emit _wl_marshal_flags_wrap1(wl_proxy_marshal_flags_u)
comptime emit _wl_marshal_flags_wrap4(wl_proxy_marshal_flags_registry_bind)

fn _wl_shm_create_pool(any shm, int fd, int size) any {
   #linux { return _c_wl_shm_create_pool(shm, 0, _wl_shm_pool_interface_local, int(get_proxy_version(shm)), 0, 0, fd, size) }
   #else { return 0 } #endif
}

fn _wl_shm_pool_create_buffer(any pool, int width, int height, int stride) any {
   #linux { return _c_wl_shm_pool_create_buffer(pool, 0, _wl_buffer_interface_local, int(get_proxy_version(pool)), 0, 0, 0, width, height, stride, 0) }
   #else { return 0 } #endif
}

fn _wl_surface_damage(any surface, int width, int height) any {
   #linux { return _c_wl_surface_damage(surface, 2, 0, int(get_proxy_version(surface)), 0, 0, 0, width, height) }
   #else { return 0 } #endif
}

fn _wl_proxy_marshal_new_id0(any proxy, int opcode, any interface) any {
   if !proxy || !interface { return 0 }
   wl_proxy_marshal_flags_ptr(proxy, opcode, interface, int(get_proxy_version(proxy)), 0, 0)
}

fn _wl_proxy_marshal_new_id1_obj(any proxy, int opcode, any interface, any arg0) any {
   if !proxy || !interface { return 0 }
   wl_proxy_marshal_flags_ptr_obj(proxy, opcode, interface, int(get_proxy_version(proxy)), 0, 0, arg0)
}

fn _wl_proxy_marshal_void(any proxy, int opcode) any {
   if !proxy { return 0 }
   wl_proxy_marshal_flags_void(proxy, opcode, 0, int(get_proxy_version(proxy)), 0)
}

fn _wl_proxy_marshal_str(any proxy, int opcode, any s) any {
   if !proxy { return 0 }
   wl_proxy_marshal_flags_str(proxy, opcode, 0, int(get_proxy_version(proxy)), 0, s)
}

fn _wl_proxy_marshal_u(any proxy, int opcode, int value) any {
   if !proxy { return 0 }
   wl_proxy_marshal_flags_u(proxy, opcode, 0, int(get_proxy_version(proxy)), 0, int(value))
}

fn _wl_display_get_registry(any display) any {
   if !display { return 0 }
   def iface = _interface_symbol("wl_registry_interface")
   if !iface { return 0 }
   wl_proxy_marshal_flags_ptr(display, WL_DISPLAY_GET_REGISTRY, iface, int(get_proxy_version(display)), 0, 0)
}

fn _wl_registry_destroy(any registry) bool {
   if !registry { return false }
   #linux { wl_proxy_destroy(registry) }
   true
}

fn _wl_registry_add_listener(any registry, any listener, any data) int {
   if !registry || !listener { return -1 }
   #linux { return wl_proxy_add_listener(registry, listener, data) }
   #else { return -1 } #endif
}

fn _wl_registry_bind(any registry, any name, any interface, any version) any {
   if !registry || !interface { return 0 }
   def iface_name = load64_h(interface, 0)
   if !iface_name { return 0 }
   wl_proxy_marshal_flags_registry_bind(registry, WL_REGISTRY_BIND, interface, int(version), 0,
      int(name), iface_name, int(version), 0)
}

fn _wl_compositor_create_surface(any compositor) any {
   if !compositor { return 0 }
   def iface = _interface_symbol("wl_surface_interface")
   if !iface { return 0 }
   _wl_proxy_marshal_new_id0(compositor, WL_COMPOSITOR_CREATE_SURFACE, iface)
}

fn available() bool {
   "Returns true when the process appears to be running under Wayland."
   #linux {
      def wd = common.env_trim("WAYLAND_DISPLAY")
      if wd.len > 0 {
         _dbg("available: yes(WAYLAND_DISPLAY=" + wd + ")")
         return true
      }
      _dbg("available: no(WAYLAND_DISPLAY absent/empty)")
   }
   false
}

fn get_backend_name() str {
   "Identifies this backend entry module."
   "wayland"
}

fn connect_display(any name=0) any {
   "Connects to a Wayland display."
   if !available() { _dbg("connect_display: not available") return 0 }
   mut dpy = 0
   if name && is_str(name) && name.len > 0 {
      def str display_name = name
      def any display_name_s = cstr(display_name)
      def ptr display_name_c = display_name_s
      dpy = wl_display_connect(display_name_c)
   } else {
      dpy = wl_display_connect(0)
   }
   _dbg("connect_display: dpy=" + str.to_hex(dpy))
   dpy
}

fn disconnect_display(any display) bool {
   "Disconnects from a Wayland display."
   _dbg("disconnect_display: dpy=" + str.to_hex(display))
   if display { wl_display_disconnect(display) }
   true
}

fn get_registry(any display) any {
   "Returns the Wayland registry for a connected display."
   if !display { return 0 }
   _wl_display_get_registry(display)
}

fn destroy_registry(any registry) bool {
   "Destroys a Wayland registry object."
   if !registry { return false }
   _wl_registry_destroy(registry)
   true
}

comptime template _wl_wrap_display_i(name, doc, call_fn){
   fn ${name}(any display) int {
      doc
      if !display { return -1 }
      call_fn(display)
   }
}

comptime template _wl_wrap_display_ptr(name, doc, call_fn){
   fn ${name}(any display) any {
      doc
      if !display { return 0 }
      call_fn(display)
   }
}

comptime template _wl_wrap_display_bool(name, doc, call_fn){
   fn ${name}(any display) bool {
      doc
      if !display { return false }
      call_fn(display)
      true
   }
}

comptime template _wl_wrap_display_queue_i(name, doc, call_fn){
   fn ${name}(any display, any queue) int {
      doc
      if !display || !queue { return -1 }
      call_fn(display, queue)
   }
}

comptime template _wl_wrap_proxy_ptr(name, doc, call_fn){
   fn ${name}(any proxy) any {
      doc
      if !proxy { return 0 }
      call_fn(proxy)
   }
}

comptime template _wl_wrap_proxy_bool(name, doc, call_fn){
   fn ${name}(any proxy) bool {
      doc
      if !proxy { return false }
      call_fn(proxy)
      true
   }
}

comptime emit _wl_wrap_display_i(flush, "Flushes pending client requests to the compositor.", wl_display_flush)
comptime emit _wl_wrap_display_i(roundtrip, "Performs a blocking Wayland roundtrip.", wl_display_roundtrip)
comptime emit _wl_wrap_display_i(get_fd, "Returns the Wayland display file descriptor.", wl_display_get_fd)
comptime emit _wl_wrap_display_i(dispatch_pending, "Dispatches already queued Wayland events.", wl_display_dispatch_pending)
comptime emit _wl_wrap_display_i(dispatch, "Dispatches the next available Wayland event.", wl_display_dispatch)
comptime emit _wl_wrap_display_i(prepare_read, "Begin a blocking Wayland read cycle.", wl_display_prepare_read)
comptime emit _wl_wrap_display_i(read_events, "Reads pending Wayland events after a successful prepare-read cycle.", wl_display_read_events)
comptime emit _wl_wrap_display_ptr(create_event_queue, "Creates a dedicated Wayland event queue.", wl_display_create_queue)
comptime emit _wl_wrap_display_bool(cancel_read, "Cancels a previously prepared blocking read.", wl_display_cancel_read)

fn wl_pointer_set_cursor(any pointer, any serial, any surface, any hotspot_x, any hotspot_y) bool {
   "Sends wl_pointer.set_cursor(serial, surface, hotspot_x, hotspot_y)."
   if !pointer { return false }
   wl_proxy_marshal_flags_full_set_cursor(pointer, int(serial), surface, int(hotspot_x), int(hotspot_y))
   true
}

fn destroy_event_queue(any queue) bool {
   "Destroys a previously created Wayland event queue."
   if !queue { return false }
   wl_event_queue_destroy(queue)
   true
}

comptime emit _wl_wrap_display_queue_i(prepare_read_queue, "Begins a blocking read cycle for a specific Wayland event queue.", wl_display_prepare_read_queue)
comptime emit _wl_wrap_display_queue_i(dispatch_queue_pending, "Dispatches already queued events for a specific Wayland queue.", wl_display_dispatch_queue_pending)
comptime emit _wl_wrap_proxy_ptr(create_proxy_wrapper, "Creates a queue-local wrapper for a Wayland proxy.", wl_proxy_create_wrapper)
comptime emit _wl_wrap_proxy_ptr(get_proxy_user_data, "Returns the Wayland proxy user-data pointer.", wl_proxy_get_user_data)
comptime emit _wl_wrap_proxy_bool(destroy_proxy, "Destroys a generic Wayland proxy.", wl_proxy_destroy)
comptime emit _wl_wrap_proxy_bool(destroy_proxy_wrapper, "Destroys a Wayland proxy wrapper.", wl_proxy_wrapper_destroy)

comptime template _wl_wrap_proxy_bool2(name, doc, require_arg, call_fn){
   fn ${name}(any proxy, any arg0) bool {
      doc
      if !proxy || (require_arg && !arg0) { return false }
      call_fn(proxy, arg0)
      true
   }
}

comptime emit _wl_wrap_proxy_bool2(set_proxy_queue, "Assigns a Wayland proxy to an explicit event queue.", true, wl_proxy_set_queue)
comptime emit _wl_wrap_proxy_bool2(set_proxy_user_data, "Sets the Wayland proxy user-data pointer.", false, wl_proxy_set_user_data)

fn get_proxy_version(any proxy) int {
   "Returns the protocol version advertised by a Wayland proxy."
   if !proxy { return 0 }
   int(wl_proxy_get_version(proxy))
}

fn _bind_version(int advertised, int max_supported) int {
   if advertised < 1 { return 1 }
   advertised < max_supported ? advertised : max_supported
}

fn _interface_symbol(str name) any {
   if !name || !is_str(name) || name.len == 0 { return 0 }
   _init_core_interfaces()
   if name == "wl_registry_interface" { return _wl_registry_interface_local }
   if name == "wl_compositor_interface" { return _wl_compositor_interface_local }
   if name == "wl_surface_interface" { return _wl_surface_interface_local }
   if name == "wl_region_interface" { return _wl_region_interface_local }
   if name == "wl_shm_interface" { return _wl_shm_interface_local }
   if name == "wl_shm_pool_interface" { return _wl_shm_pool_interface_local }
   if name == "wl_buffer_interface" { return _wl_buffer_interface_local }
   if name == "wl_seat_interface" { return _wl_seat_interface_local }
   if name == "wl_pointer_interface" { return _wl_pointer_interface_local }
   if name == "wl_keyboard_interface" { return _wl_keyboard_interface_local }
   if name == "wl_touch_interface" { return _wl_touch_interface_local }
   if name == "wl_output_interface" { return _wl_output_interface_local }
   if name == "wl_data_device_manager_interface" { return _wl_data_device_manager_interface_local }
   if name == "wl_data_device_interface" { return _wl_data_device_interface_local }
   if name == "wl_data_offer_interface" { return _wl_data_offer_interface_local }
   if name == "wl_data_source_interface" { return _wl_data_source_interface_local }
   if name == "wl_callback_interface" { return _wl_callback_interface_local }
   if name == "wl_subcompositor_interface" { return _wl_subcompositor_interface_local }
   if name == "wl_subsurface_interface" { return _wl_subsurface_interface_local }
   if !_wl_client_lib {
      _wl_client_lib = ffi.dlopen("libwayland-client.so.0", ffi.RTLD_NOW())
      if !_wl_client_lib { _wl_client_lib = ffi.dlopen("libwayland-client.so", ffi.RTLD_NOW()) }
   }
   _wl_client_lib ? ffi.dlsym(_wl_client_lib, name) : 0
}

fn _create_seat_pointer(any seat) any {
   if !seat { return 0 }
   def iface = _interface_symbol("wl_pointer_interface")
   if !iface { return 0 }
   _wl_proxy_marshal_new_id0(seat, WL_SEAT_GET_POINTER, iface)
}

fn _create_seat_touch(any seat) any {
   if !seat { return 0 }
   def iface = _interface_symbol("wl_touch_interface")
   if !iface { return 0 }
   _wl_proxy_marshal_new_id0(seat, WL_SEAT_GET_TOUCH, iface)
}

fn _create_seat_keyboard(any seat) any {
   if !seat { return 0 }
   def iface = _interface_symbol("wl_keyboard_interface")
   if !iface { return 0 }
   _wl_proxy_marshal_new_id0(seat, WL_SEAT_GET_KEYBOARD, iface)
}

fn _create_data_device(any manager, any seat) any {
   if !manager || !seat { return 0 }
   def iface = _interface_symbol("wl_data_device_interface")
   if !iface { return 0 }
   _wl_proxy_marshal_new_id1_obj(manager, WL_DATA_DEVICE_MANAGER_GET_DATA_DEVICE, iface, seat)
}

fn create_wl_surface(any compositor) any {
   "Creates a raw `wl_surface` from `wl_compositor`."
   if !compositor { return 0 }
   _wl_compositor_create_surface(compositor)
}

fn create_xdg_surface(any wm_base, any surface) any {
   "Creates an `xdg_surface` wrapper around a `wl_surface`."
   if !wm_base || !surface { return 0 }
   _init_xdg_interfaces()
   def iface = _xdg_surface_interface
   if !iface { return 0 }
   _wl_proxy_marshal_new_id1_obj(wm_base, XDG_WM_BASE_GET_XDG_SURFACE, iface, surface)
}

fn create_xdg_toplevel(any xdg_surface) any {
   "Creates an `xdg_toplevel` object from an `xdg_surface`."
   if !xdg_surface { return 0 }
   _init_xdg_interfaces()
   def iface = _xdg_toplevel_interface
   if !iface { return 0 }
   _wl_proxy_marshal_new_id0(xdg_surface, XDG_SURFACE_GET_TOPLEVEL, iface)
}

fn xdg_toplevel_set_title(any toplevel, any title) any {
   "Sets the title of an `xdg_toplevel` window."
   if !toplevel { return 0 }
   def s = cstr(title)
   _wl_proxy_marshal_str(toplevel, XDG_TOPLEVEL_SET_TITLE, s)
}

fn xdg_toplevel_set_app_id(any toplevel, any app_id) any {
   "Sets the app_id of an `xdg_toplevel` window."
   if !toplevel { return 0 }
   def s = cstr(app_id)
   _wl_proxy_marshal_str(toplevel, XDG_TOPLEVEL_SET_APP_ID, s)
}

fn xdg_toplevel_set_minimized(any toplevel) any {
   "Requests minimization for an `xdg_toplevel`."
   if toplevel { _wl_proxy_marshal_void(toplevel, XDG_TOPLEVEL_SET_MINIMIZED) }
}

fn xdg_toplevel_set_maximized(any toplevel) any {
   "Requests maximization for an `xdg_toplevel`."
   if toplevel { _wl_proxy_marshal_void(toplevel, XDG_TOPLEVEL_SET_MAXIMIZED) }
}

fn xdg_toplevel_unset_maximized(any toplevel) any {
   "Restores an `xdg_toplevel` from maximized state."
   if toplevel { _wl_proxy_marshal_void(toplevel, XDG_TOPLEVEL_UNSET_MAXIMIZED) }
}

fn _surface_handle_enter(ptr data, ptr surface, ptr output) any {
   mut win = dict_get(_windows, int(data), 0)
   if !win || !is_dict(win) { return 0 }
   def outputs = win.get("outputs", [])
   win = win.set("outputs", outputs.append(output))
   _windows = dict_set(_windows, int(data), win)
   _refresh_window_scale(int(data))
}

fn _surface_handle_leave(ptr data, ptr surface, ptr output) any {
   mut win = dict_get(_windows, int(data), 0)
   if !win || !is_dict(win) { return 0 }
   def outputs = win.get("outputs", [])
   mut next_outputs = []
   mut i = 0
   def outputs_n = outputs.len
   while i < outputs_n {
      def o = outputs.get(i)
      if o != output { next_outputs = next_outputs.append(o) }
      i += 1
   }
   win = win.set("outputs", next_outputs)
   _windows = dict_set(_windows, int(data), win)
   _refresh_window_scale(int(data))
}

;; HiDPI. A window is drawn at its target scale: the compositor's preferred
;; fractional scale when it sends one (wp_fractional_scale_v1), otherwise the
;; largest integer scale of the outputs the surface is on. `content_scale`
;; holds it, so the framebuffer size is the window size times the scale while
;; window sizes and pointer positions stay in surface (logical) units.
fn _window_target_scale(dict win) f64 {
   def f64 pref = float(win.get("fractional_pref", 0.0))
   if pref > 0.0 { return pref }
   mut int best = 1
   def outputs = win.get("outputs", [])
   mut i = 0
   def outputs_n = outputs.len
   while i < outputs_n {
      def o = outputs.get(i)
      def out_state = o ? get_proxy_user_data(o) : 0
      if out_state {
         def int s = load32(out_state, _WO_SCALE)
         if s > best { best = s }
      }
      i += 1
   }
   float(best)
}

fn _refresh_window_scale(int handle) any {
   mut win = dict_get(_windows, handle, 0)
   if !is_dict(win) { return 0 }
   def f64 target = _window_target_scale(win)
   if float(win.get("content_scale", 1.0)) == target { return 0 }
   _dbgu("window scale handle=0x" + str.to_hex(handle) + " scale=" + to_str(target))
   win = win.set("content_scale", target)
   _windows = dict_set(_windows, handle, win)
   mut data = dict(4)
   data = data.set("xscale", target)
   data = data.set("yscale", target)
   _push_event(win, EVENT_SCALE_UPDATED, data)
}

;; Surface units covered by a buffer of `px` pixels at `scale`: the inverse of
;; the framebuffer rule px = int(units * scale), exact for scale >= 1.
fn _buffer_units(int px, f64 scale) int {
   if scale <= 1.0 { return px }
   def f64 units = float(px) / scale
   mut int u = int(units)
   if float(u) < units - 0.000001 { u += 1 }
   u
}

fn apply_buffer_scale(any win, int w, int h) bool {
   "Tells the compositor how the buffer about to be presented maps to the surface: an integer buffer scale, or a viewport for a fractional scale. Applies only when the w x h buffer was drawn at the window's current scale, so a buffer of the old size is never committed with the new scale."
   mut any handle = win
   if is_dict(win) { handle = win.get("handle", 0) }
   if !handle || w <= 0 || h <= 0 { return false }
   ;; No ternary here: `c ? record : 0` typed the record as an int, and the
   ;; updated window was stored back as a bare handle (every later event of
   ;; the window then carried handle 0 and was never delivered).
   mut any current = dict_get(_windows, int(handle), 0)
   if !is_dict(current) { return false }
   def int lw = int(current.get("w", 0))
   def int lh = int(current.get("h", 0))
   def f64 scale = float(current.get("content_scale", 1.0))
   if lw <= 0 || lh <= 0 || scale <= 0.0 { return false }
   if w != int(float(lw) * scale) || h != int(float(lh) * scale) { return false }
   def int whole = int(scale)
   def bool fractional = float(whole) != scale
   def viewport = current.get("viewport", 0)
   def int applied = int(current.get("buffer_scale", 1))
   if fractional {
      if !viewport { return false }
      if current.get("viewport_w", 0) != lw || current.get("viewport_h", 0) != lh {
         wl_proxy_marshal_flags_ptr_ii(viewport, 2, 0, int(get_proxy_version(viewport)), 0, lw, lh)
         current = current.set("viewport_w", lw)
         current = current.set("viewport_h", lh)
      }
      if applied != 1 {
         _wl_proxy_marshal_u(handle, WL_SURFACE_SET_BUFFER_SCALE, 1)
         current = current.set("buffer_scale", 1)
      }
   } else {
      if viewport && current.get("viewport_w", 0) {
         wl_proxy_marshal_flags_ptr_ii(viewport, 2, 0, int(get_proxy_version(viewport)), 0, -1, -1)
         current = current.set("viewport_w", 0)
         current = current.set("viewport_h", 0)
      }
      if applied != whole {
         _wl_proxy_marshal_u(handle, WL_SURFACE_SET_BUFFER_SCALE, whole)
         current = current.set("buffer_scale", whole)
         _dbgu("set_buffer_scale handle=0x" + str.to_hex(handle) + " scale=" + to_str(whole) + " buffer=" + to_str(w) + "x" + to_str(h))
      }
   }
   _windows = dict_set(_windows, int(handle), current)
   true
}

fn _apply_shell_state(any win) any {
   if !win || !is_dict(win) { return win }
   def handle = win.get("handle", 0)
   ;; Surface enter/leave and output removal callbacks may have updated the
   ;; live registry in the same dispatch as this configure. Do not overwrite
   ;; those associations with an older platform window snapshot.
   def current=dict_get(_windows,int(handle),0)
   if is_dict(current) { win=current }
   def state = win.get("resize_state", 0)
   if !state || !handle { return win }
   mut changed = false
   if load64_h(state, _WRS_FLAGS_DIRTY) {
      def maximized = !!load64_h(state, _WRS_MAXIMIZED)
      def fullscreen = !!load64_h(state, _WRS_FULLSCREEN)
      def activated = !!load64_h(state, _WRS_ACTIVATED)
      if maximized != !!win.get("maximized", false) {
         win = win.set("maximized", maximized)
         _push_event(win, maximized ? EVENT_WINDOW_MAXIMIZED : EVENT_WINDOW_RESTORED, 0)
         changed = true
      }
      if fullscreen != !!win.get("fullscreen", false) {
         win = win.set("fullscreen", fullscreen)
         changed = true
      }
      if activated != !!win.get("focused", false) {
         win = win.set("focused", activated)
         _push_event(win, activated ? EVENT_FOCUS_IN : EVENT_FOCUS_OUT, 0)
         changed = true
      }
      store64_h(state, 0, _WRS_FLAGS_DIRTY)
   }
   if load64_h(state, _WRS_CONFIGURE) == 2 {
      def width = int(load64_h(state, _WRS_WIDTH))
      def height = int(load64_h(state, _WRS_HEIGHT))
      if width > 0 && height > 0 {
         if width != win.get("w", 0) || height != win.get("h", 0) {
            win = win.set("w", width)
            win = win.set("h", height)
            win = win.set("configured", true)
            mut data = dict(4)
            data = data.set("w", width)
            data = data.set("h", height)
            _push_event(win, EVENT_WINDOW_RESIZED, data)
            changed = true
         } else {
            win = win.set("configured", true)
            changed = true
            ;; Size unchanged and already presented at it: nothing will rebuild
            ;; the swapchain, so answer the compositor now.
            if width == load64_h(state, _WRS_BUFFER_W) && height == load64_h(state, _WRS_BUFFER_H) {
               _flush_deferred_ack(state)
            }
         }
      }
      store64_h(state, 0, _WRS_CONFIGURE)
   }
   if load64_h(state, _WRS_CLOSE) {
      _push_event(win, EVENT_QUIT, 0)
      store64_h(state, 0, _WRS_CLOSE)
   }
   if changed { _windows = dict_set(_windows, int(handle), win) }
   win
}

fn _xdg_surface_handle_configure(ptr resize_state, ptr xdg_surface, u32 serial) any {
   if !xdg_surface { return 0 }
   def int cfg_serial = int(from_int(serial))
   _dbgu("xdg_surface.configure serial=" + to_str(cfg_serial))
   mut defer_ack = false
   if resize_state {
      def requested = load64_h(resize_state, _WRS_CONFIGURE) == 1
      if requested { store64_h(resize_state, 2, _WRS_CONFIGURE) }
      if load64_h(resize_state, _WRS_DEFER_ACK) {
         def mismatch = requested &&
         (load64_h(resize_state, _WRS_WIDTH) != load64_h(resize_state, _WRS_BUFFER_W) ||
            load64_h(resize_state, _WRS_HEIGHT) != load64_h(resize_state, _WRS_BUFFER_H))
         defer_ack = mismatch || load64_h(resize_state, _WRS_ACK_SERIAL) != 0
      }
   }
   if defer_ack {
      store64_h(resize_state, cfg_serial + 1, _WRS_ACK_SERIAL)
      store64_h(resize_state, xdg_surface, _WRS_ACK_SURFACE)
      return 0
   }
   _wl_proxy_marshal_u(xdg_surface, XDG_SURFACE_ACK_CONFIGURE, cfg_serial)
}

fn _flush_deferred_ack(any resize_state) any {
   if !resize_state { return 0 }
   def pending = load64_h(resize_state, _WRS_ACK_SERIAL)
   if !pending { return 0 }
   store64_h(resize_state, 0, _WRS_ACK_SERIAL)
   _wl_proxy_marshal_u(load64_h(resize_state, _WRS_ACK_SURFACE), XDG_SURFACE_ACK_CONFIGURE, int(pending) - 1)
}

fn _settle_callback_done(ptr flag, ptr callback, u32 time) any {
   if flag { store64_h(flag, 1, 0) }
}

;; FIFO presentation can leave old-size frames queued in the compositor, and a
;; resize acknowledged while they wait makes them be judged against the new
;; size.  An empty commit queues behind them, so its frame callback proves they
;; have latched.  Hidden surfaces get no callback, hence the bounded wait.
fn _wait_queued_commits(any win) any {
   def surface = win.get("handle", 0)
   def globals = win.get("globals", 0)
   def display = globals ? globals.get("display", globals.get("handle", 0)) : 0
   if !surface || !display { return 0 }
   def flag = zalloc(8)
   def listener = zalloc(8)
   if !flag || !listener {
      if flag { free(flag) }
      if listener { free(listener) }
      return 0
   }
   store64_h(listener, _settle_callback_done, 0)
   def callback = _wl_proxy_marshal_new_id0(surface, WL_SURFACE_FRAME, _wl_callback_interface_local)
   if callback {
      wl_proxy_add_listener(callback, listener, flag)
      _wl_proxy_marshal_void(surface, WL_SURFACE_COMMIT)
      wl_display_flush(display)
      mut attempts = 0
      while !load64_h(flag, 0) && attempts < 10 {
         if wait_events(display, 10) < 0 { break }
         attempts += 1
      }
      destroy_proxy(callback)
   }
   free(flag)
   free(listener)
}

fn surface_buffer_ready(any win, int w, int h) bool {
   "Records that a presentable buffer of w x h exists and acknowledges any resize waiting for it."
   def handle = is_dict(win) ? win.get("handle", 0) : win
   mut any current = 0
   if handle { current = dict_get(_windows, int(handle), 0) }
   if !is_dict(current) { return false }
   def state = current.get("resize_state", 0)
   if !state { return false }
   ;; Configure sizes are surface units; the buffer is w x h pixels.
   def f64 scale = float(current.get("content_scale", 1.0))
   def int uw = _buffer_units(w, scale)
   def int uh = _buffer_units(h, scale)
   store64_h(state, uw, _WRS_BUFFER_W)
   store64_h(state, uh, _WRS_BUFFER_H)
   store64_h(state, 1, _WRS_DEFER_ACK)
   if !load64_h(state, _WRS_MAXIMIZED) && !load64_h(state, _WRS_FULLSCREEN) {
      store64_h(state, uw, _WRS_FLOAT_W)
      store64_h(state, uh, _WRS_FLOAT_H)
   }
   if load64_h(state, _WRS_ACK_SERIAL) { _wait_queued_commits(current) }
   _flush_deferred_ack(state)
   apply_buffer_scale(handle, w, h)
   true
}

fn _xdg_toplevel_handle_configure(ptr resize_state, ptr toplevel, i32 width, i32 height, ptr states) any {
   if !resize_state { return 0 }
   _dbgu("xdg_toplevel.configure handle=0x" + str.to_hex(load64_h(resize_state, _WRS_HANDLE)) +
      " width=" + to_str(int(from_int(width))) +
      " height=" + to_str(int(from_int(height))))
   mut next_maximized = false
   mut next_fullscreen = false
   mut next_activated = false
   if states {
      def size = load64_h(states, 0)
      def data = load64_h(states, 16)
      if data && size > 0 {
         mut i = 0
         while i < size {
            def state = load32(data, i)
            if state == XDG_TOPLEVEL_STATE_MAXIMIZED { next_maximized = true }
            elif state == XDG_TOPLEVEL_STATE_FULLSCREEN { next_fullscreen = true }
            elif state == XDG_TOPLEVEL_STATE_ACTIVATED { next_activated = true }
            i += 4
         }
      }
   }
   mut cfg_w, cfg_h = int(from_int(width)), int(from_int(height))
   ;; Leaving maximized/fullscreen with 0x0 means the client picks the size:
   ;; return to the floating size instead of keeping the tiled one.
   def tiled = next_maximized || next_fullscreen
   if !tiled && load64_h(resize_state, _WRS_WAS_TILED) && (cfg_w <= 0 || cfg_h <= 0) {
      cfg_w, cfg_h = int(load64_h(resize_state, _WRS_FLOAT_W)), int(load64_h(resize_state, _WRS_FLOAT_H))
   }
   store64_h(resize_state, tiled ? 1 : 0, _WRS_WAS_TILED)
   if cfg_w > 0 && cfg_h > 0 {
      store64_h(resize_state, cfg_w, _WRS_WIDTH)
      store64_h(resize_state, cfg_h, _WRS_HEIGHT)
      store64_h(resize_state, 1, _WRS_CONFIGURE)
   }
   store64_h(resize_state, next_maximized ? 1 : 0, _WRS_MAXIMIZED)
   store64_h(resize_state, next_fullscreen ? 1 : 0, _WRS_FULLSCREEN)
   store64_h(resize_state, next_activated ? 1 : 0, _WRS_ACTIVATED)
   store64_h(resize_state, 1, _WRS_FLAGS_DIRTY)
}

fn _xdg_toplevel_handle_close(ptr resize_state, ptr toplevel) any {
   if resize_state { store64_h(resize_state, 1, _WRS_CLOSE) }
}

fn _decoration_handle_configure(ptr win_obj, ptr decoration, u32 mode) any {
   mut win = dict_get(_windows, int(win_obj), 0)
   if win && is_dict(win) {
      win = win.set("decoration_mode", int(from_int(mode)))
      _windows = dict_set(_windows, int(win_obj), win)
   }
}

fn _create_shell_objects(any win) any {
   if !win || !is_dict(win) { return win }
   def handle = win.get("handle", 0)
   def globals = win.get("globals", 0)
   if !handle || !globals { return win }
   def wm_base = globals.get("wm_base", 0)
   if !wm_base { return win }
   mut resize_state = win.get("resize_state", 0)
   if !resize_state {
      resize_state = zalloc(_WRS_SIZE)
      if !resize_state { return win }
      store64_h(resize_state, handle, _WRS_HANDLE)
      win = win.set("resize_state", resize_state)
   }
   def xdg_surface = create_xdg_surface(wm_base, handle)
   if !xdg_surface { return win }
   def toplevel = create_xdg_toplevel(xdg_surface)
   if !toplevel {
      destroy_proxy(xdg_surface)
      return win
   }
   def xdg_surface_listener = zalloc(8)
   if !xdg_surface_listener {
      destroy_proxy(toplevel)
      destroy_proxy(xdg_surface)
      return win
   }
   store64_h(xdg_surface_listener, _xdg_surface_handle_configure, 0)
   wl_proxy_add_listener(xdg_surface, xdg_surface_listener, resize_state)
   def toplevel_listener = zalloc(16)
   if !toplevel_listener {
      destroy_proxy(toplevel)
      destroy_proxy(xdg_surface)
      free(xdg_surface_listener)
      return win
   }
   store64_h(toplevel_listener, _xdg_toplevel_handle_configure, 0)
   store64_h(toplevel_listener, _xdg_toplevel_handle_close, 8)
   wl_proxy_add_listener(toplevel, toplevel_listener, resize_state)
   xdg_toplevel_set_title(toplevel, win.get("title", "Untitled"))
   xdg_toplevel_set_app_id(toplevel, win.get("app_id", "nytrix"))
   def state = globals.get("listener_state", 0)
   def dec_mgr = state ? load64_h(state, _WG_DECORATION_MANAGER) : 0
   if dec_mgr {
      _init_unstable_interfaces()
      def dec_iface = _wp_toplevel_decoration_interface
      if dec_iface {
         def decoration = _wl_proxy_marshal_new_id1_obj(dec_mgr, 1, dec_iface, toplevel)
         if decoration {
            def dec_listener = zalloc(8)
            if dec_listener {
               store64_h(dec_listener, _decoration_handle_configure, 0)
               wl_proxy_add_listener(decoration, dec_listener, handle)
            } else {
               destroy_proxy(decoration)
            }
            if dec_listener { _wl_proxy_marshal_u(decoration, 1, 2) }
         }
      }
   }
   mut next_win = win.set("xdg_surface", xdg_surface)
   next_win = next_win.set("xdg_toplevel", toplevel)
   next_win
}

fn _destroy_shell_objects(any win) any {
   if !win || !is_dict(win) { return win }
   def xdg_surface = win.get("xdg_surface", 0)
   def toplevel = win.get("xdg_toplevel", 0)
   if toplevel { destroy_proxy(toplevel) }
   if xdg_surface { destroy_proxy(xdg_surface) }
   mut next_win = win.set("xdg_surface", 0)
   next_win = next_win.set("xdg_toplevel", 0)
   next_win
}

fn create_basic_window(any globals, str title, int width, int height, str app_id="nytrix") any {
   "High-level helper to create a Wayland window with all necessary surface/shell wrappers."
   _dbg("create_basic_window: title=" + title + " size=" + to_str(width) + "x" + to_str(height))
   if !globals || !is_dict(globals) { _dbg_err("no globals") return 0 }
   def comp = globals.get("compositor", 0)
   if !comp { _dbg_err("no compositor") return 0 }
   _dbg("  compositor=0x" + str.to_hex(comp))
   def surface = create_wl_surface(comp)
   if !surface { _dbg_err("failed to create surface") return 0 }
   _dbg("  surface=0x" + str.to_hex(surface))
   def wl_surface_listener = zalloc(16)
   if !wl_surface_listener {
      destroy_proxy(surface)
      _dbg_err("failed to allocate surface listener")
      return 0
   }
   store64_h(wl_surface_listener, _surface_handle_enter, 0)
   store64_h(wl_surface_listener, _surface_handle_leave, 8)
   wl_proxy_add_listener(surface, wl_surface_listener, surface)
   mut win = {
      "handle": surface,
      "globals": globals,
      "w": width,
      "h": height,
      "title": title,
      "app_id": app_id,
      "visible": false,
      "configured": false,
      "touch_points": [],
      "touch_pointer_id": -1
   }
   win = _create_shell_objects(win)
   win = win.set("visible", true)
   def state_gi = globals.get("listener_state", 0)
   if state_gi {
      def seat = load64_h(state_gi, _WG_SEAT)
      def ti = _create_text_input(state_gi, seat)
      if ti {
         def ti_listener = zalloc(48)
         if ti_listener {
            store64_h(ti_listener, _text_input_handle_enter, 0)
            store64_h(ti_listener, _text_input_handle_leave, 8)
            store64_h(ti_listener, _text_input_handle_preedit, 16)
            store64_h(ti_listener, _text_input_handle_commit, 24)
            store64_h(ti_listener, _text_input_handle_delete_surrounding, 32)
            store64_h(ti_listener, _text_input_handle_done, 40)
            wl_proxy_add_listener(ti, ti_listener, surface)
            win = win.set("text_input", ti)
            win = win.set("text_input_listener", ti_listener)
         } else {
            destroy_proxy(ti)
         }
      }
      def fs = _create_fractional_scale(state_gi, surface)
      if fs {
         def fs_listener = zalloc(8)
         if fs_listener {
            store64_h(fs_listener, _fractional_scale_handle_preferred_scale, 0)
            wl_proxy_add_listener(fs, fs_listener, surface)
            win = win.set("fractional_scale", fs)
            win = win.set("fractional_scale_listener", fs_listener)
            ;; A fractional scale is applied through a viewport.
            def vp = _create_viewport(state_gi, surface)
            if vp { win = win.set("viewport", vp) }
         } else {
            destroy_proxy(fs)
         }
      }
   }
   if !is_dict(_windows) { _windows = dict(8) }
   _windows = dict_set(_windows, int(surface), win)
   if ui_debug.env_truthy_cached("NY_WAYLAND_KEY_TRACE") {
      print("[wayland:registry] create=" + to_str(int(surface)) + " keys=" + to_str(dict_keys(_windows)))
   }
   _wl_proxy_marshal_void(surface, WL_SURFACE_COMMIT)
   _dbgu("create_basic_window commit surface=0x" + str.to_hex(surface))
   def display = globals.get("handle", 0)
   if display {
      _dbgu("create_basic_window roundtrip begin surface=0x" + str.to_hex(surface))
      wl_display_roundtrip(display)
      _dbgu("create_basic_window roundtrip end surface=0x" + str.to_hex(surface))
   }
   dict_get(_windows, int(surface), win)
}

fn _wl_destroy_proxy_slot(dict win, str key_proxy, str key_listener="", str key_data="") bool {
   if !win || !is_dict(win) { return false }
   def handle = win.get(key_proxy, 0)
   if !handle { return false }
   wl_proxy_marshal_flags_ptr(handle, 0, 0, 1, 1, 0)
   if key_listener {
      def listener = win.get(key_listener, 0)
      if listener { free(listener) }
   }
   if key_data {
      def data = win.get(key_data, 0)
      if data { free(data) }
   }
   true
}

fn destroy_basic_window(any win) bool {
   "Destroys a Wayland window and its associated surface proxies."
   if !win || !is_dict(win) { return false }
   def surface = win.get("handle", 0)
   def xdg_surface = win.get("xdg_surface", 0)
   def toplevel = win.get("xdg_toplevel", 0)
   def resize_state = win.get("resize_state", 0)
   _wl_destroy_proxy_slot(win, "locked_pointer", "lock_listener", "lock_data")
   _wl_destroy_proxy_slot(win, "relative_pointer", "rel_listener", "rel_data")
   _wl_destroy_proxy_slot(win, "viewport")
   _wl_destroy_proxy_slot(win, "fractional_scale", "fractional_scale_listener")
   if toplevel { destroy_proxy(toplevel) }
   if xdg_surface { destroy_proxy(xdg_surface) }
   if surface { destroy_proxy(surface) }
   if resize_state { free(resize_state) }
   _windows = dict_set(_windows, int(surface), 0)
   true
}

fn get_size(any win) list {
   "Returns the Wayland window size as [width, height]."
   if !win || !is_dict(win) { return [0, 0] }
   win = _apply_shell_state(win)
   def handle = win.get("handle", 0)
   if handle {
      def current = dict_get(_windows, int(handle), 0)
      if is_dict(current) {
         win = current
      }
   }
   [win.get("w", 0), win.get("h", 0)]
}

fn set_size(any win, int w, int h) bool {
   "Resizes a floating Wayland window; a client chooses its own size unless the compositor constrains it."
   if !win || !is_dict(win) || w <= 0 || h <= 0 { return false }
   def handle = win.get("handle", 0)
   mut any current = 0
   if handle { current = dict_get(_windows, int(handle), 0) }
   if !is_dict(current) { return false }
   def state = current.get("resize_state", 0)
   if state && (load64_h(state, _WRS_MAXIMIZED) || load64_h(state, _WRS_FULLSCREEN)) { return false }
   if current.get("w", 0) == w && current.get("h", 0) == h { return true }
   mut updated = current.set("w", w)
   updated = updated.set("h", h)
   _windows = dict_set(_windows, int(handle), updated)
   mut data = dict(4)
   data = data.set("w", w)
   data = data.set("h", h)
   _push_event(updated, EVENT_WINDOW_RESIZED, data)
   true
}

fn get_cursor_pos(any win) list {
   "Returns the current cursor position relative to the Wayland window."
   if !win || !is_dict(win) { return [0.0, 0.0] }
   [float(win.get("mouse_x", 0)), float(win.get("mouse_y", 0))]
}

fn get_key_name(any win, int key, int scancode) str {
   "Returns the keyboard-layout specific name for a key using XKB if available."
   if !win || !is_dict(win) { return "" }
   def globals = win.get("globals", 0)
   if globals {
      def state = globals.get("listener_state", 0)
      if state {
         def xkb_state = load64(state, _WG_XKB_STATE)
         if xkb_state {
            def sym = xkb_state_key_get_one_sym(xkb_state, int(scancode) + 8)
            if sym {
               def cp = int(xkb_keysym_to_utf32(sym))
               if cp > 32 && cp != 127 { return str.chr(cp) }
               def buf = malloc(64)
               if !buf { return "" }
               def res = xkb_keysym_get_name(sym, buf, 64)
               mut out = ""
               if res > 0 { out = str.cstr_to_str(buf) }
               free(buf)
               return out
            }
         }
      }
   }
   if key >= 32 && key <= 126 { return str.chr(key) }
   ""
}

fn set_window_icon(any win, any images) bool {
   "Wayland does not support setting window icons directly."
   false
}

fn get_key_state(any win, int key) int {
   "Returns the Wayland key state from the local dictionary."
   if !win || !is_dict(win) { return 0 }
   win.get("key_states", dict(8)).get(key, false) ? 1 : 0
}

fn get_mouse_button_state(any win, int btn) int {
   "Returns the Wayland mouse button state from the local dictionary."
   if !win || !is_dict(win) { return 0 }
   def latest=dict_get(_windows,int(win.get("handle",0)),win)
   ;; A matching unconsumed pointer press serial is authoritative while
   ;; the compositor's implicit grab is held. A window snapshot can lag a
   ;; callback, and even the callback's dynamic dictionary can lose a
   ;; stored button under optimized rendering. The real release/leave or
   ;; native handoff invalidates this serial.
   def handle=win.get("handle",0)
   def state=win.get("globals",{}).get("listener_state",0)
   if state && load64_h(state,_WG_DRAG_PRESS_SURFACE)==handle && load64_h(state,_WG_DRAG_PRESS_BUTTON)==btn+0x110 && load64_h(state,_WG_DRAG_PRESS_SERIAL)!=0 {
      if ui_debug.env_truthy_cached("NY_UI_DND_TRACE") && latest.get("mouse_button_"+to_str(btn),0)!=1 {
         print("[wayland:drag] held press serial overrides stale button cache serial="+to_str(load64_h(state,_WG_DRAG_PRESS_SERIAL)))
      }
      return 1
   }
   is_dict(latest) ? latest.get("mouse_button_" + to_str(btn), 0) : 0
}

fn set_cursor_pos(any win, any x, any y) bool {
   "Wayland cursor warping: only available via pointer lock hint when CURSOR_DISABLED."
   if !win || !is_dict(win) { return false }
   def locked_ptr = win.get("locked_pointer", 0)
   if !locked_ptr { return false }
   wl_proxy_marshal_flags_ptr_ii(locked_ptr, 1, 0, int(get_proxy_version(locked_ptr)), 0,
      int(x * 256), int(y * 256))
   true
}

fn _ensure_cursor_theme(any globals) any {
   if _cursor_theme { return _cursor_theme }
   if !globals { return 0 }
   def shm = globals.get("shm", 0)
   if !shm { return 0 }
   _cursor_theme = wl_cursor_theme_load(0, 24, shm)
   _cursor_theme
}

fn _ensure_cursor_surface(any globals) any {
   if _cursor_surface { return _cursor_surface }
   if !globals { return 0 }
   def comp = globals.get("compositor", 0)
   if !comp { return 0 }
   _cursor_surface = _wl_compositor_create_surface(comp)
   _cursor_surface
}

fn _cursor_image_pixels(any image) any {
   if !is_dict(image) { return 0 }
   image.get("pixels_ptr", image.get("pixels", image.get("data", 0)))
}

fn _cursor_pixel_byte(any pixels, int index) int {
   if is_list(pixels) || is_tuple(pixels) { return int(pixels.get(index, 0)) }
   if is_ptr(pixels) || is_str(pixels) || is_bytes(pixels) { return load8(pixels, index) }
   0
}

fn _destroy_custom_cursor_native(any cursor) any {
   if !is_dict(cursor) { return 0 }
   def buffer = cursor.get("wl_buffer", 0)
   def map = cursor.get("mapping", 0)
   def map_size = int(cursor.get("mapping_size", 0))
   def listener = cursor.get("release_listener", 0)
   def pool = cursor.get("wl_pool", 0)
   if buffer {
      _ = wl_proxy_marshal_flags_void(buffer, 0, 0, int(get_proxy_version(buffer)), 1)
      _custom_cursor_resources = _custom_cursor_resources.delete(int(buffer))
   }
   if pool { _ = wl_proxy_marshal_flags_void(pool, 1, 0, int(get_proxy_version(pool)), 1) }
   if map && map_size > 0 { _ = munmap(map, map_size) }
   if listener { free(listener) }
   cursor["wl_buffer"] = 0
   cursor["wl_pool"] = 0
   cursor["mapping"] = 0
   cursor["release_listener"] = 0
   cursor["destroy_pending"] = false
   0
}

fn _cursor_buffer_release(ptr data, ptr buffer) any {
   if !buffer { return 0 }
   mut cursor = _custom_cursor_resources.get(int(buffer), 0)
   if !is_dict(cursor) { return 0 }
   cursor["released"] = true
   if cursor.get("destroy_pending", false) { _destroy_custom_cursor_native(cursor) }
   0
}

fn _ensure_custom_cursor_buffer(any cursor, any globals) bool {
   if !is_dict(cursor) || !is_dict(globals) { return false }
   if cursor.get("wl_buffer", 0) { return true }
   if cursor.get("destroy_pending", false) { return false }
   def image = cursor.get("image", 0)
   if !is_dict(image) { return false }
   def width = int(image.get("width", image.get("w", 0)))
   def height = int(image.get("height", image.get("h", 0)))
   def pixels = _cursor_image_pixels(image)
   def stride = width * 4
   def bytes = stride * height
   if width <= 0 || height <= 0 || width > 256 || height > 256 || !pixels { return false }
   if (is_str(pixels) || is_bytes(pixels) || is_list(pixels) || is_tuple(pixels)) && pixels.len < bytes { return false }
   def shm = globals.get("shm", 0)
   if !shm { return false }
   def fd = memfd_create(cstr("nytrix-wayland-cursor"), 1)
   if fd < 0 { return false }
   if ftruncate(fd, bytes) != 0 { wl_close_fd(fd) return false }
   def mapping = mmap(0, bytes, PROT_READ_WRITE, MAP_SHARED, fd, 0)
   if int(mapping) == -1 {
      wl_close_fd(fd)
      return false
   }
   mut i = 0
   while i < width * height {
      def src = i * 4
      def r = _cursor_pixel_byte(pixels, src) & 255
      def g = _cursor_pixel_byte(pixels, src + 1) & 255
      def b = _cursor_pixel_byte(pixels, src + 2) & 255
      def a = _cursor_pixel_byte(pixels, src + 3) & 255
      store8(mapping, (b * a) / 255, src)
      store8(mapping, (g * a) / 255, src + 1)
      store8(mapping, (r * a) / 255, src + 2)
      store8(mapping, a, src + 3)
      i += 1
   }
   def pool = _wl_shm_create_pool(shm, fd, bytes)
   wl_close_fd(fd)
   if !pool { munmap(mapping, bytes) return false }
   def buffer = _wl_shm_pool_create_buffer(pool, width, height, stride)
   if !buffer {
      _ = wl_proxy_marshal_flags_void(pool, 1, 0, int(get_proxy_version(pool)), 1)
      munmap(mapping, bytes)
      return false
   }
   def listener = zalloc(8)
   if !listener {
      _ = wl_proxy_marshal_flags_void(buffer, 0, 0, int(get_proxy_version(buffer)), 1)
      _ = wl_proxy_marshal_flags_void(pool, 1, 0, int(get_proxy_version(pool)), 1)
      munmap(mapping, bytes)
      return false
   }
   store64_h(listener, _cursor_buffer_release, 0)
   if wl_proxy_add_listener(buffer, listener, buffer) != 0 {
      free(listener)
      _ = wl_proxy_marshal_flags_void(buffer, 0, 0, int(get_proxy_version(buffer)), 1)
      _ = wl_proxy_marshal_flags_void(pool, 1, 0, int(get_proxy_version(pool)), 1)
      munmap(mapping, bytes)
      return false
   }
   cursor["wl_buffer"] = buffer
   cursor["wl_pool"] = pool
   cursor["mapping"] = mapping
   cursor["mapping_size"] = bytes
   cursor["release_listener"] = listener
   cursor["width"] = width
   cursor["height"] = height
   ;; A buffer allocated before pointer entry has not been attached yet.
   cursor["released"] = true
   _custom_cursor_resources[int(buffer)] = cursor
   true
}

fn _wl_cursor_shape_names(int shape) list {
   match shape {
      ARROW_CURSOR -> ["default", "left_ptr", "arrow"]
      IBEAM_CURSOR -> ["text", "xterm", "ibeam"]
      CROSSHAIR_CURSOR -> ["crosshair", "cross"]
      POINTING_HAND_CURSOR -> ["pointer", "hand2", "pointing_hand"]
      RESIZE_EW_CURSOR -> ["ew-resize", "sb_h_double_arrow", "size_hor"]
      RESIZE_NS_CURSOR -> ["ns-resize", "sb_v_double_arrow", "size_ver"]
      RESIZE_NWSE_CURSOR -> ["nwse-resize", "top_left_corner", "size_fdiag"]
      RESIZE_NESW_CURSOR -> ["nesw-resize", "top_right_corner", "size_bdiag"]
      RESIZE_ALL_CURSOR -> ["all-scroll", "fleur", "size_all"]
      NOT_ALLOWED_CURSOR -> ["not-allowed", "crossed_circle", "forbidden"]
      _ -> ["default", "left_ptr", "arrow"]
   }
}

fn _wl_cursor_for_shape(any theme, int shape) any {
   if !theme { return 0 }
   def names = _wl_cursor_shape_names(shape)
   if !names { return 0 }
   mut i = 0
   def names_n = names.len
   while i < names_n {
      def cur = wl_cursor_theme_get_cursor(theme, cstr(names.get(i)))
      if cur { return cur }
      i += 1
   }
   0
}

fn create_cursor(any image, int xhot=0, int yhot=0) any {
   "Custom cursor from image data: stores as dict for deferred upload."
   if !image { return 0 }
   return {"type": "custom", "image": image, "xhot": xhot, "yhot": yhot}
}

fn create_standard_cursor(int shape) dict {
   "Creates a Wayland standard cursor by shape index."
   return {"type": "standard", "shape": shape}
}

fn destroy_cursor(any cursor) bool {
   "Destroys a cursor dict and releases its shared-memory buffer after the compositor releases it."
   if !is_dict(cursor) { return true }
   if cursor.get("wl_buffer", 0) && !cursor.get("released", false) {
      cursor["destroy_pending"] = true
      return true
   }
   _destroy_custom_cursor_native(cursor)
   true
}

fn _apply_window_cursor(any win) any {
   if !win || !is_dict(win) { return win }
   def globals = win.get("globals", 0)
   if !globals { return win }
   def state = globals.get("listener_state", 0)
   if !state { return win }
   def pointer = load64_h(state, _WG_POINTER)
   ;; set_cursor requires the enter serial of this pointer's current surface.
   ;; Remember requests outside it, but never change another window's cursor.
   if !pointer || load64_h(state, _WG_POINTER_FOCUS) != win.get("handle", 0) { return win }
   def int serial = int(load64_h(state, _WG_POINTER_ENTER_SERIAL))
   def int mode = get_input_mode(win, CURSOR)
   if mode == CURSOR_HIDDEN || mode == CURSOR_DISABLED {
      wl_proxy_marshal_flags_full_set_cursor(pointer, serial, 0, 0, 0)
      def display = globals.get("display", globals.get("handle", 0))
      if display { wl_display_flush(display) }
      return win
   }
   def cursor = win.get("cursor", 0)
   if is_dict(cursor) && to_str(cursor.get("type", "standard")) == "custom" {
      def surf = _ensure_cursor_surface(globals)
      if surf && _ensure_custom_cursor_buffer(cursor, globals) {
         def buffer = cursor.get("wl_buffer", 0)
         def width, height = int(cursor.get("width", 0)), int(cursor.get("height", 0))
         wl_proxy_marshal_flags_obj_ii(surf, WL_SURFACE_ATTACH, 0, int(get_proxy_version(surf)), 0, buffer, 0, 0)
         _wl_surface_damage(surf, width, height)
         _wl_proxy_marshal_void(surf, WL_SURFACE_COMMIT)
         wl_proxy_marshal_flags_full_set_cursor(pointer, serial, surf,
            max(0, min(width - 1, int(cursor.get("xhot", 0)))),
            max(0, min(height - 1, int(cursor.get("yhot", 0)))))
         cursor["released"] = false
         def display = globals.get("display", globals.get("handle", 0))
         if display { wl_display_flush(display) }
         return win
      }
      _dbgu("custom cursor SHM upload failed; using the standard arrow cursor")
   }
   def theme = _ensure_cursor_theme(globals)
   def surf  = _ensure_cursor_surface(globals)
   if !theme || !surf { return win }
   def int cur_shape = is_dict(cursor) ? int(cursor.get("shape", ARROW_CURSOR)) : ARROW_CURSOR
   mut wl_cur = _wl_cursor_for_shape(theme, cur_shape)
   if !wl_cur && cur_shape != ARROW_CURSOR { wl_cur = _wl_cursor_for_shape(theme, ARROW_CURSOR) }
   if !wl_cur { return win }
   def image_count = load32(wl_cur, 0)
   if image_count == 0 { return win }
   def images_ptr = load64_h(wl_cur, 8)
   def img = load64_h(images_ptr, 0)
   if !img { return win }
   def hx, hy = load32(img, 8), load32(img, 12)
   def buf = wl_cursor_image_get_buffer(img)
   if !buf { return win }
   wl_proxy_marshal_flags_obj_ii(surf, 1, 0, int(get_proxy_version(surf)), 0, buf, 0, 0)
   _wl_surface_damage(surf, load32(img, 0), load32(img, 4))
   _wl_proxy_marshal_void(surf, WL_SURFACE_COMMIT)
   wl_proxy_marshal_flags_full_set_cursor(pointer, serial, surf, hx, hy)
   def display = globals.get("display", globals.get("handle", 0))
   if display { wl_display_flush(display) }
   win
}

fn set_cursor(any win, any cursor) any {
   "Remembers a cursor shape; zero restores the default arrow. Visibility is controlled by CURSOR mode."
   if !win || !is_dict(win) { return win }
   def handle = win.get("handle", 0)
   def current = dict_get(_windows, int(handle), 0)
   if is_dict(current) { win = current }
   win["cursor"] = cursor
   if is_dict(cursor) && cursor.get("type", "") == "custom" {
      _ensure_custom_cursor_buffer(cursor, win.get("globals", 0))
   }
   if handle { _windows = dict_set(_windows, int(handle), win) }
   def mode = get_input_mode(win, CURSOR)
   if mode == CURSOR_HIDDEN || mode == CURSOR_DISABLED { return win }
   _apply_window_cursor(win)
}

fn _ensure_data_source_iface() any {
   if !_wl_data_source_iface {
      _wl_data_source_iface = _create_interface("wl_data_source", 3,
         [["offer", "s", 0], ["destroy", "", 0], ["set_actions", "u", 0]],
         [
            ["target", "?s", 0], ["send", "sh", 0], ["cancelled", "", 0],
            ["dnd_drop_performed", "", 0], ["dnd_finished", "", 0], ["action", "u", 0],
         ])
   }
   _wl_data_source_iface
}

;; Listener arguments arrive as C words: typed parameters keep the fd raw
;; (an `any` fd was read as a tagged word, so fd 41 became 20).
fn _data_source_send(ptr data, ptr source, ptr mime_type, i32 fd) any {
   if fd < 0 { return 0 }
   def mime=str.cstr_to_str(mime_type)
   mut str payload=""
   if source==_drag_source && mime=="text/uri-list" { payload=_drag_text }
   elif source==_clipboard_source {
      if mime=="text/uri-list" { payload=_clipboard_uris }
      elif mime=="x-special/gnome-copied-files" { payload=_clipboard_gnome }
      elif mime=="text/plain;charset=utf-8" || mime=="text/plain" || mime=="UTF8_STRING" { payload=_clipboard_text }
   }
   if payload.len>0 {
      def raw=cstr(payload)
      mut int sent=0
      while sent<payload.len {
         def n=wl_write(int(fd),raw+sent,payload.len-sent)
         if n<=0 { break }
         sent+=int(n)
      }
   }
   wl_close_fd(int(fd))
}

fn _data_source_target(ptr data, ptr source, ptr mime_type) any {
   ;; The source has one MIME type; negotiation is confirmed by the receiver.
   0
}

fn _finish_drag_button() {
   ;; A compositor-owned drag consumes the physical pointer release. Clear
   ;; the origin's local button state once, on drop or cancellation, rather
   ;; than waiting for a wl_pointer.button that will not arrive. A later
   ;; press belongs to a different gesture and must not be cleared.
   def surface=_drag_surface
   def button=_drag_button
   _drag_surface=0
   _drag_button=-1
   if !surface || button<0 { return }
   mut win=dict_get(_windows,int(surface),0)
   if !is_dict(win) { return }
   def state=win.get("globals",{}).get("listener_state",0)
   if state && load64_h(state,_WG_DRAG_PRESS_SURFACE)==surface && load64_h(state,_WG_DRAG_PRESS_BUTTON)==button+0x110 && load64_h(state,_WG_DRAG_PRESS_SERIAL)!=0 { return }
   win=win.set("mouse_button_"+to_str(button),0)
   _windows=dict_set(_windows,int(surface),win)
   if ui_debug.env_truthy_cached("NY_UI_DND_TRACE") { print("[wayland:drag] released local button="+to_str(button)) }
}

fn _data_source_event(ptr data, ptr source) any {
   if source && source==_drag_source { _finish_drag_button() }
   0
}

fn _data_source_action(ptr data, ptr source, u32 action) any { 0 }

fn _destroy_data_source(any source) {
   if source { _=wl_proxy_marshal_flags_void(source,1,0,int(get_proxy_version(source)),1) }
}

fn _data_source_cancelled(ptr data, ptr source) any {
   if source && source == _clipboard_source {
      _destroy_data_source(source)
      _clipboard_source = 0
      _clipboard_text = ""
      _clipboard_uris=""
      _clipboard_gnome=""
   } elif source && source==_drag_source {
      _finish_drag_button()
      _destroy_data_source(source)
      _drag_source=0
      _drag_text=""
   }
}

fn _new_data_source(any manager) any {
   if !_data_source_listener {
      _data_source_listener=zalloc(48)
      if !_data_source_listener { return 0 }
      store64_h(_data_source_listener,_data_source_target,0)
      store64_h(_data_source_listener,_data_source_send,8)
      store64_h(_data_source_listener,_data_source_cancelled,16)
      store64_h(_data_source_listener,_data_source_event,24)
      store64_h(_data_source_listener,_data_source_cancelled,32)
      store64_h(_data_source_listener,_data_source_action,40)
   }
   def source=_wl_proxy_marshal_new_id0(manager,0,_ensure_data_source_iface())
   if !source { return 0 }
   if wl_proxy_add_listener(source,_data_source_listener,0)!=0 {
      _destroy_data_source(source)
      return 0
   }
   source
}

mut _html_offers = dict(8)
mut _file_offer_mimes = dict(8)
mut _selection_mimes = dict(8)
mut _file_offer_listener = 0

fn _data_offer_mime(ptr data, ptr offer, ptr mime) any {
   if !mime { return 0 }
   def kind = str.cstr_to_str(mime)
   def mimes=dict_get(_selection_mimes,int(offer),dict(8))
   mimes[kind]=true
   _selection_mimes=dict_set(_selection_mimes,int(offer),mimes)
   if kind == "text/html" { _html_offers = dict_set(_html_offers, int(offer), true) }
   if kind == "text/uri-list" {
      _file_offer_mimes = dict_set(_file_offer_mimes, int(offer), true)
   }
   0
}

fn _data_offer_action(ptr data, ptr offer, u32 action) any { 0 }

fn _data_device_data_offer(ptr data, ptr device, ptr offer) any {
   if !offer { return 0 }
   if !_file_offer_listener {
      _file_offer_listener = zalloc(24)
      if !_file_offer_listener { return 0 }
      store64_h(_file_offer_listener, _data_offer_mime, 0)
      store64_h(_file_offer_listener, _data_offer_action, 8)
      store64_h(_file_offer_listener, _data_offer_action, 16)
   }
   _selection_mimes=dict_set(_selection_mimes,int(offer),dict(8))
   _file_offer_mimes = dict_set(_file_offer_mimes, int(offer), false)
   wl_proxy_add_listener(offer, _file_offer_listener, data)
}

fn _data_device_selection(ptr data, ptr device, ptr offer) any {
   def prev = load64_h(data, _WG_CLIPBOARD_OFFER)
   if prev && prev != offer {
      _html_offers = dict_remove(_html_offers, int(prev))
      _file_offer_mimes = dict_remove(_file_offer_mimes, int(prev))
      _selection_mimes = dict_remove(_selection_mimes, int(prev))
      _=wl_proxy_marshal_flags_void(prev,2,0,int(get_proxy_version(prev)),1)
   }
   store64_h(data, offer, _WG_CLIPBOARD_OFFER)
}

fn _data_device_enter(ptr data, ptr device, u32 serial, ptr surface, i32 x, i32 y, ptr offer) any {
   if !data { return 0 }
   store64_h(data, offer, _WG_DND_OFFER)
   store64_h(data, surface, _WG_DND_SURFACE)
   ;; Accept URI lists before the compositor decides whether this surface can
   ;; receive the offer. Wayland sends the drop only after a MIME is accepted.
   if offer && dict_get(_file_offer_mimes, int(offer), false) {
      #linux {
         if get_proxy_version(offer) >= 3 {
            ;; V3 sources advertise their permitted actions; the receiver must
            ;; select COPY before the compositor can complete the negotiation.
            _c_wl_proxy_marshal_flags_set_actions(
               offer, 4, 0, int(get_proxy_version(offer)), 0, 1, 1,
            )
         }
         _c_wl_proxy_marshal_flags_accept(
            offer, 0, 0, int(get_proxy_version(offer)), 0,
            serial, cstr("text/uri-list"),
         )
      }
      ;; Commit acceptance now: the pointer need not move again before drop.
      def display = load64_h(data, _WG_DISPLAY)
      if display { wl_display_flush(display) }
   }
   def win = dict_get(_windows, int(surface), 0)
   if win && is_dict(win) {
      mut ev = dict(8)
      ev = ev.set("x", __box_i64(int(x) / 256))
      ev = ev.set("y", __box_i64(int(y) / 256))
      _push_event(win, EVENT_DATA_DRAG, ev)
   }
}

fn _data_device_leave(ptr data, ptr device) any {
   if !data { return 0 }
   def offer = load64_h(data, _WG_DND_OFFER)
   if offer && offer != load64_h(data, _WG_DND_READ_OFFER) {
      _html_offers = dict_remove(_html_offers, int(offer))
      _file_offer_mimes = dict_remove(_file_offer_mimes, int(offer))
      _selection_mimes = dict_remove(_selection_mimes, int(offer))
      _=wl_proxy_marshal_flags_void(offer,2,0,int(get_proxy_version(offer)),1)
   }
   store64_h(data, 0, _WG_DND_OFFER)
   store64_h(data, 0, _WG_DND_SURFACE)
}

fn _data_device_motion(ptr data, ptr device, u32 time, i32 x, i32 y) any {
   if !data { return 0 }
   def surface = load64_h(data, _WG_DND_SURFACE)
   if !surface { return 0 }
   def win = dict_get(_windows, int(surface), 0)
   if win && is_dict(win) {
      mut ev = dict(8)
      ev = ev.set("x", __box_i64(int(x) / 256))
      ev = ev.set("y", __box_i64(int(y) / 256))
      _push_event(win, EVENT_DATA_DRAG, ev)
   }
}

fn _data_device_drop(ptr data, ptr device) any {
   if !data { return 0 }
   def offer = load64_h(data, _WG_DND_OFFER)
   def surface = load64_h(data, _WG_DND_SURFACE)
   if !offer || !surface || !dict_get(_file_offer_mimes, int(offer), false) { return 0 }
   def display = load64_h(data, _WG_DISPLAY)
   def win = dict_get(_windows, int(surface), 0)
   if !win || !is_dict(win) { return 0 }
   if load64_h(data,_WG_DND_READ_BUFFER) { return 0 }
   def fds = malloc(8)
   if !fds { return 0 }
   memset(fds, 0, 8)
   if wayland_pipe(fds) != 0 { free(fds) return 0 }
   def rfd, wfd = int(load32(fds, 0)), int(load32(fds, 4))
   free(fds)
   if wl_fcntl(rfd, 4, 2048) < 0 {
      wl_close_fd(rfd)
      wl_close_fd(wfd)
      return 0
   }
   def buf = malloc(_DND_PAYLOAD_LIMIT+1)
   if !buf {
      wl_close_fd(rfd)
      wl_close_fd(wfd)
      return 0
   }
   wl_proxy_marshal_flags_s_fd(offer, 1, 0, int(get_proxy_version(offer)), 0, cstr("text/uri-list"), wfd)
   wl_close_fd(wfd)
   store64_h(data, rfd, _WG_DND_READ_FD)
   store64_h(data, buf, _WG_DND_READ_BUFFER)
   store64_h(data, 0, _WG_DND_READ_LEN)
   store64_h(data, surface, _WG_DND_READ_SURFACE)
   store64_h(data, offer, _WG_DND_READ_OFFER)
   store64_h(data,now_ms()+10000,_WG_DND_READ_DEADLINE)
   if display { wl_display_flush(display) }
   0
}

fn _finish_drop_read(ptr data,bool accepted) {
   def fd = int(load64_h(data, _WG_DND_READ_FD))
   def buf = load64_h(data, _WG_DND_READ_BUFFER)
   def offer = load64_h(data, _WG_DND_READ_OFFER)
   if offer {
      _html_offers = dict_remove(_html_offers, int(offer))
      _file_offer_mimes = dict_remove(_file_offer_mimes, int(offer))
      _selection_mimes = dict_remove(_selection_mimes, int(offer))
      if accepted && get_proxy_version(offer) >= 3 {
         wl_proxy_marshal_flags_ptr(offer, 3, 0, int(get_proxy_version(offer)), 0, 0)
      }
      _=wl_proxy_marshal_flags_void(offer,2,0,int(get_proxy_version(offer)),1)
   }
   if fd>=0 { wl_close_fd(fd) }
   if buf { free(buf) }
   store64_h(data, -1, _WG_DND_READ_FD)
   store64_h(data, 0, _WG_DND_READ_BUFFER)
   store64_h(data, 0, _WG_DND_READ_LEN)
   store64_h(data, 0, _WG_DND_READ_SURFACE)
   store64_h(data, 0, _WG_DND_READ_OFFER)
   store64_h(data,0,_WG_DND_READ_DEADLINE)
   if load64_h(data, _WG_DND_OFFER) == offer {
      store64_h(data, 0, _WG_DND_OFFER)
      store64_h(data, 0, _WG_DND_SURFACE)
   }
   def display=load64_h(data,_WG_DISPLAY)
   if display { wl_display_flush(display) }
}

fn _data_device_poll_drop(ptr data) any {
   if !data { return 0 }
   def fd=int(load64_h(data,_WG_DND_READ_FD))
   def buf=load64_h(data,_WG_DND_READ_BUFFER)
   if fd<0 || !buf { return 0 }
   def used=int(load64_h(data,_WG_DND_READ_LEN))
   if used>_DND_PAYLOAD_LIMIT || now_ms()>=load64_h(data,_WG_DND_READ_DEADLINE) {
      _finish_drop_read(data,false)
      return 0
   }
   ;; Read one bounded chunk per event pump. The extra byte detects
   ;; overflow rather than overwriting the last byte of a truncated list.
   def n=wl_read(fd,buf+used,min(65536,_DND_PAYLOAD_LIMIT+1-used))
   if n>0 {
      store64_h(data,used+int(n),_WG_DND_READ_LEN)
      if used+int(n)>_DND_PAYLOAD_LIMIT { _finish_drop_read(data,false) }
      return 0
   }
   if n<0 { return 0 }
   mut accepted=false
   def surface=load64_h(data,_WG_DND_READ_SURFACE)
   def win=dict_get(_windows,int(surface),0)
   if is_dict(win) && used>0 {
      def count=used-(load8(buf,used-1)==0 ? 1 : 0)
      store8(buf,0,count)
      def str payload=str.cstr_to_str(buf)
      if payload.len==count {
         def paths=linux_ui_common.parseUriList(payload)
         if paths.len>0 {
            _push_event(win,EVENT_DATA_DROP,{"text":payload,"paths":paths})
            accepted=true
         }
      }
   }
   _finish_drop_read(data,accepted)
   0
}

fn _install_data_device_listener(any state) bool {
   if !state { return false }
   def device = load64_h(state, _WG_DATA_DEVICE)
   if !device { return false }
   if load64_h(state, _WG_DATA_DEVICE_LISTENER) { return true }
   def listener = zalloc(48)
   if !listener { return false }
   store64_h(listener, _data_device_data_offer, 0)
   store64_h(listener, _data_device_enter,      8)
   store64_h(listener, _data_device_leave,      16)
   store64_h(listener, _data_device_motion,     24)
   store64_h(listener, _data_device_drop,       32)
   store64_h(listener, _data_device_selection,  40)
   if wl_proxy_add_listener(device, listener, state) != 0 {
      free(listener)
      return false
   }
   store64_h(state, listener, _WG_DATA_DEVICE_LISTENER)
   true
}

fn set_clipboard(any win, any text, list files=[], bool cut=false) bool {
   "Sets the Wayland clipboard via wl_data_source / wl_data_device."
   if !win || !is_dict(win) { return false }
   def globals = win.get("globals", 0)
   if !globals { return false }
   def state = globals.get("listener_state", 0)
   if !state { return false }
   def manager = load64_h(state, _WG_DATA_DEVICE_MANAGER)
   def device  = load64_h(state, _WG_DATA_DEVICE)
   def surface=win.get("handle",0)
   def serial=load64_h(state,_WG_SELECTION_SERIAL)
   if !manager || !device || !surface || !serial || load64_h(state,_WG_SELECTION_SURFACE)!=surface { return false }
   ;; A clipboard request is tied to actual input on this focused surface.
   ;; On pointer-only seats, use the pointer focus instead.
   def focus=load64_h(state,_WG_KEYBOARD_FOCUS)
   if load64_h(state,_WG_KEYBOARD) {
      if focus!=surface { return false }
   } elif load64_h(state,_WG_POINTER_FOCUS)!=surface { return false }
   def display = globals.get("handle", 0)
   if !_install_data_device_listener(state) { return false }
   def source=_new_data_source(manager)
   if !source { return false }
   def prev=_clipboard_source
   mut str uris="",gnome=""
   mut list urls=[]
   for file in files {
      def address=uri.encode(to_str(file))
      if address=="" { urls=[] break }
      urls=urls.append(address)
   }
   if urls.len>0 {
      uris=str.join(urls,"\r\n")+"\r\n"
      gnome=(cut ? "cut\n" : "copy\n")+str.join(urls,"\n")
   }
   wl_proxy_marshal_flags_str(source, 0, 0, int(get_proxy_version(source)), 0, cstr("text/plain;charset=utf-8"))
   wl_proxy_marshal_flags_str(source, 0, 0, int(get_proxy_version(source)), 0, cstr("text/plain"))
   wl_proxy_marshal_flags_str(source, 0, 0, int(get_proxy_version(source)), 0, cstr("UTF8_STRING"))
   if uris!="" {
      wl_proxy_marshal_flags_str(source,0,0,int(get_proxy_version(source)),0,cstr("text/uri-list"))
      wl_proxy_marshal_flags_str(source,0,0,int(get_proxy_version(source)),0,cstr("x-special/gnome-copied-files"))
   }
   wl_proxy_marshal_flags_obj_u(device, 1, 0, int(get_proxy_version(device)), 0, source, int(serial))
   _clipboard_source = source
   _clipboard_text=to_str(text)
   _clipboard_uris=uris
   _clipboard_gnome=gnome
   ;; Supersede the old source only after the new request is queued.
   if prev { _destroy_data_source(prev) }
   if display { wl_display_flush(display) }
   true
}

fn start_file_drag(any win, str uri_list) bool {
   "Starts a Wayland text/uri-list drag from win after a pointer button event."
   if !win || !is_dict(win) || uri_list.len == 0 || uri_list.len>_DND_PAYLOAD_LIMIT { return false }
   def globals = win.get("globals", 0)
   if !globals { return false }
   def state = globals.get("listener_state", 0)
   if !state { return false }
   def manager = load64_h(state, _WG_DATA_DEVICE_MANAGER)
   def device = load64_h(state, _WG_DATA_DEVICE)
   def serial = load64_h(state, _WG_DRAG_PRESS_SERIAL)
   def surface = win.get("handle", 0)
   if ui_debug.env_truthy_cached("NY_UI_DND_TRACE") {
      print("[wayland:drag] begin serial="+to_str(serial)+" origin="+to_str(load64_h(state,_WG_DRAG_PRESS_SURFACE)==surface)+" manager="+to_str(!!manager)+" device="+to_str(!!device)+" previous="+to_str(!!_drag_source)+" bytes="+to_str(uri_list.len))
   }
   if !manager || !device || !serial || !surface || _drag_source ||
   load64_h(state,_WG_DRAG_PRESS_SURFACE)!=surface { return false }
   if !_install_data_device_listener(state) { return false }
   def source = _new_data_source(manager)
   if !source { return false }
   _drag_text = uri_list
   wl_proxy_marshal_flags_str(source, 0, 0, int(get_proxy_version(source)), 0, cstr("text/uri-list"))
   ;; COPY is the only action this source advertises.
   if get_proxy_version(source)>=3 { wl_proxy_marshal_flags_u(source, 2, 0, int(get_proxy_version(source)), 0, 1) }
   wl_proxy_marshal_flags_cursor(
      device, 0, 0, int(get_proxy_version(device)), 0,
      source, surface, 0, int(serial),
   )
   _drag_source = source
   _drag_surface=surface
   _drag_button=int(load64_h(state,_WG_DRAG_PRESS_BUTTON))-0x110
   store64_h(state,0,_WG_DRAG_PRESS_SURFACE)
   store64_h(state,0,_WG_DRAG_PRESS_SERIAL)
   def display = globals.get("handle", 0)
   if display { wl_display_flush(display) }
   true
}

fn _clipboard_offer(any win) any {
   if !win || !is_dict(win) { return 0 }
   def globals=win.get("globals",0)
   if !globals { return 0 }
   def state=globals.get("listener_state",0)
   if !state { return 0 }
   _install_data_device_listener(state)
   def display=globals.get("handle",0)
   if display { wl_display_dispatch_pending(display) }
   load64_h(state,_WG_CLIPBOARD_OFFER)
}

fn _read_clipboard_offer(any win,any offer,str mime) str {
   if !offer || mime=="" { return "" }
   def globals=win.get("globals",0)
   def display=globals.get("handle",0)
   def pipefd=malloc(8)
   if !pipefd { return "" }
   if wayland_pipe(pipefd)!=0 { free(pipefd) return "" }
   def rfd,wfd=load32(pipefd,0),load32(pipefd,4)
   free(pipefd)
   wl_proxy_marshal_flags_s_fd(offer,1,0,int(get_proxy_version(offer)),0,cstr(mime),int(wfd))
   wl_close_fd(wfd)
   if display { wl_display_flush(display) }
   def limit=4194304
   def buf=malloc(limit+1)
   def pollfd=zalloc(8)
   if !buf || !pollfd { if buf { free(buf) } if pollfd { free(pollfd) } wl_close_fd(rfd) return "" }
   store32(pollfd,rfd,0)
   store16(pollfd,POLLIN,4)
   def deadline=now_ms()+2000
   mut int total=0
   mut bool complete=false
   while total<=limit && now_ms()<deadline {
      def remaining=deadline-now_ms()
      if remaining<=0 || wayland_poll(pollfd,1,int(remaining))<=0 { break }
      def n=wl_read(int(rfd),buf+total,limit+1-total)
      if n==0 { complete=true break }
      if n<0 { break }
      total+=int(n)
   }
   wl_close_fd(rfd)
   free(pollfd)
   mut str result=""
   if complete && total<=limit {
      store8(buf,0,total)
      result=str.cstr_to_str(buf)
      if result.len!=total { result="" }
   }
   free(buf)
   result
}

fn _text_mime(any offer) str {
   def mimes=dict_get(_selection_mimes,int(offer),dict(0))
   for mime in ["text/plain;charset=utf-8","text/plain","UTF8_STRING"] {
      if mimes.get(mime,false) { return mime }
   }
   ""
}

fn get_clipboard(any win,bool html=false) str {
   def offer=_clipboard_offer(win)
   if _clipboard_source { return html ? "" : _clipboard_text }
   if !offer { return "" }
   if html && !dict_get(_html_offers,int(offer),false) { return "" }
   _read_clipboard_offer(win,offer,html ? "text/html" : _text_mime(offer))
}

fn get_file_clipboard(any win) dict {
   def offer=_clipboard_offer(win)
   if _clipboard_source { return {"owned":true,"text":_clipboard_text} }
   if !offer { return {"owned":false,"text":""} }
   def mimes=dict_get(_selection_mimes,int(offer),dict(0))
   for mime in ["x-special/gnome-copied-files","text/uri-list"] {
      if mimes.get(mime,false) {
         def text=_read_clipboard_offer(win,offer,mime)
         return {"owned":false,"text":text,"mime":mime}
      }
   }
   {"owned":false,"text":_read_clipboard_offer(win,offer,_text_mime(offer))}
}

fn _fullscreen_window(any win) any {
   if !is_dict(win) { return 0 }
   def current=dict_get(_windows,int(win.get("handle",0)),0)
   if !is_dict(current) || !current.get("xdg_toplevel",0) { return 0 }
   current
}

fn fullscreen_state(any win) bool {
   "Reports the fullscreen state configured by the compositor."
   def current=_fullscreen_window(win)
   if !is_dict(current) { return false }
   def state=current.get("resize_state",0)
   state && load64_h(state,_WRS_FULLSCREEN)!=0
}

fn get_window_monitor(any win) any {
   "Returns the live output entered by a compositor-configured fullscreen surface."
   def current=_fullscreen_window(win)
   if !fullscreen_state(current) { return 0 }
   def outputs=current.get("outputs",[])
   for m in get_monitors() {
      for proxy in outputs {
         if int(m.get("handle",0))==int(proxy) { return m }
      }
   }
   0
}

fn set_window_monitor(any win, any monitor, int xpos, int ypos, int width, int height, int refresh_rate=0, bool choose_output=false) any {
   "Requests compositor-managed fullscreen or windowed restoration. Placement, extent and refresh are compositor-owned."
   def current=_fullscreen_window(win)
   if !is_dict(current) { return false }
   def toplevel=current.get("xdg_toplevel",0)
   def display=current.get("globals",{}).get("handle",0)
   if !display || wl_display_get_error(display)!=0 { return false }
   mut int output=0
   if monitor {
      if !is_dict(monitor) { return false }
      def int requested=int(monitor.get("handle",0))
      def int global_name=int(monitor.get("global_name",0))
      if !requested || !global_name { return false }
      for m in get_monitors() {
         if int(m.get("handle",0))==requested && int(m.get("global_name",0))==global_name {
            output=requested
            break
         }
      }
      if !output { return false }
   }
   if monitor || choose_output {
      wl_proxy_marshal_flags_ptr(toplevel,XDG_TOPLEVEL_SET_FULLSCREEN,0,int(get_proxy_version(toplevel)),0,output)
   } else {
      _wl_proxy_marshal_void(toplevel,XDG_TOPLEVEL_UNSET_FULLSCREEN)
   }
   wl_display_flush(display)
   if wl_display_get_error(display)!=0 { return false }
   ;; A successful request is not a fullscreen configure or resize event.
   current
}

fn show_window(any win) bool {
   "Shows the Wayland window by creating shell objects if needed."
   _dbg("show_window: visible=" + to_str(win.get("visible", false)))
   if !win || !is_dict(win) { _dbg("show_window: invalid win") return false }
   if win.get("visible", false) { return true }
   def handle = win.get("handle", 0)
   if !handle { _dbg("show_window: no handle") return false }
   mut next_win = _create_shell_objects(win)
   next_win = next_win.set("visible", true)
   _windows = dict_set(_windows, int(handle), next_win)
   _wl_proxy_marshal_void(handle, WL_SURFACE_COMMIT)
   true
}

fn hide_window(any win) bool {
   "Hides the Wayland window by destroying shell objects and detaching surface buffer."
   if !win || !is_dict(win) { return false }
   if !win.get("visible", false) { return true }
   def handle = win.get("handle", 0)
   if !handle { return false }
   mut next_win = _destroy_shell_objects(win)
   next_win = next_win.set("visible", false)
   _windows = dict_set(_windows, int(handle), next_win)
   wl_proxy_marshal_flags_ptr_obj(handle, WL_SURFACE_ATTACH, 0, int(get_proxy_version(handle)), 0, 0, 0)
   _wl_proxy_marshal_void(handle, WL_SURFACE_COMMIT)
   true
}

comptime template _wl_toplevel_action(name, doc, call_fn){
   fn name(any win) bool {
      doc
      if !win || !is_dict(win) { return false }
      def toplevel = win.get("xdg_toplevel", 0)
      if toplevel { call_fn(toplevel) }
      true
   }
}

comptime emit _wl_toplevel_action(iconify_window, "Iconify a native Wayland toplevel.", xdg_toplevel_set_minimized)
comptime emit _wl_toplevel_action(maximize_window, "Maximize a native Wayland toplevel.", xdg_toplevel_set_maximized)
comptime emit _wl_toplevel_action(restore_window, "Restore a native Wayland toplevel.", xdg_toplevel_unset_maximized)

fn start_window_move(any win) bool {
   "Starts a compositor-managed xdg_toplevel move using the last pointer-button serial."
   if !is_dict(win) { return false }
   def toplevel = win.get("xdg_toplevel", 0)
   def globals = win.get("globals", 0)
   if !toplevel || !globals { return false }
   def state = globals.get("listener_state", 0)
   if !state { return false }
   def seat = load64_h(state, _WG_SEAT)
   def serial = load64_h(state, _WG_POINTER_BUTTON_SERIAL)
   if !seat || !serial { return false }
   wl_proxy_marshal_flags_obj_u(
      toplevel, 5, 0, int(get_proxy_version(toplevel)), 0, seat, int(serial),
   )
   def display = globals.get("handle", 0)
   if !display { return false }
   wl_display_flush(display)
   true
}

fn _set_toplevel_size_limits(any toplevel, int min_w, int min_h, int max_w, int max_h) bool {
   if !toplevel { return false }
   def ver = int(get_proxy_version(toplevel))
   def minw = (min_w >= 0 && min_h >= 0) ? int(min_w) : 0
   def minh = (min_w >= 0 && min_h >= 0) ? int(min_h) : 0
   def maxw = (max_w >= 0 && max_h >= 0) ? int(max_w) : 0
   def maxh = (max_w >= 0 && max_h >= 0) ? int(max_h) : 0
   wl_proxy_marshal_flags_ptr_ii(toplevel, XDG_TOPLEVEL_SET_MIN_SIZE, 0, ver, 0, minw, minh)
   wl_proxy_marshal_flags_ptr_ii(toplevel, XDG_TOPLEVEL_SET_MAX_SIZE, 0, ver, 0, maxw, maxh)
   true
}

fn _window_toplevel(any win) any {
   if !win || !is_dict(win) { return 0 }
   win.get("xdg_toplevel", 0)
}

fn set_title(any win, str title) bool {
   "Updates the Wayland platform window title."
   if !title { return false }
   def toplevel = _window_toplevel(win)
   if !toplevel { return false }
   xdg_toplevel_set_title(toplevel, title)
   true
}

fn set_window_opacity(any win, f64 opacity) bool {
   "Applies window opacity via Wayland protocols(currently a no-op)."
   false
}

fn set_window_resizable(any win, bool enabled) bool {
   "Toggles the resizable state of a Wayland window by setting min/max sizes."
   def toplevel = _window_toplevel(win)
   if !toplevel { return false }
   if !enabled {
      def sz = get_size(win)
      return _set_toplevel_size_limits(toplevel, sz.get(0), sz.get(1), sz.get(0), sz.get(1))
   }
   _set_toplevel_size_limits(toplevel, -1, -1, -1, -1)
}

fn set_window_decorated(any win, bool enabled) bool {
   "Requests server-side or no-decoration mode via zxdg_decoration_manager_v1."
   if !win || !is_dict(win) { return false }
   def globals = win.get("globals", 0)
   def state = globals ? globals.get("listener_state", 0) : 0
   if !state { return false }
   def dec_mgr = load64_h(state, _WG_DECORATION_MANAGER)
   if !dec_mgr { return false }
   def toplevel = _window_toplevel(win)
   if !toplevel { return false }
   _init_unstable_interfaces()
   def dec_iface = _wp_toplevel_decoration_interface
   if !dec_iface { return false }
   def decoration = wl_proxy_marshal_flags_ptr(dec_mgr, 1, dec_iface, int(get_proxy_version(dec_mgr)), 0, toplevel)
   if !decoration { return false }
   wl_proxy_marshal_flags_ptr_ii(decoration, 1, 0, int(get_proxy_version(decoration)), 0, enabled ? 2 : 1, 0)
   true
}

fn set_window_floating(any win, bool enabled) bool {
   "Stub for Wayland floating state(not directly supported by xdg-shell)."
   false
}

fn set_window_size_limits(any win, int min_w, int min_h, int max_w, int max_h) bool {
   "Sets size limits for a Wayland window via xdg_toplevel."
   def toplevel = _window_toplevel(win)
   if !toplevel { return false }
   _set_toplevel_size_limits(toplevel, min_w, min_h, max_w, max_h)
}

fn get_window_attrib(any win, int attrib) int {
   "Unified getter for Wayland window attributes matching Nytrix constants."
   if !win || !is_dict(win) { return 0 }
   match attrib {
      RESIZABLE -> { return win.get("resizable", true) ? 1 : 0 }
      VISIBLE -> { return 1 }
      FOCUSED -> { return win.get("focused", false) ? 1 : 0 }
      MAXIMIZED -> { return win.get("maximized", false) ? 1 : 0 }
      ICONIFIED -> { return 0 }
      FLOATING -> { return 0 }
      _ -> { return 0 }
   }
}

fn _free_cstr_ptr(any p) any { if p { free(p) } }

fn _new_output_state(any output, any global_name) any {
   def state = zalloc(_WO_SIZE)
   if !state { return 0 }
   store64_h(state, output, _WO_PROXY)
   store64_h(state, global_name, _WO_GLOBAL_NAME)
   store32(state, 1, _WO_SCALE)
   state
}

fn _append_output_state(any state, any out_state) bool {
   if !state || !out_state { return false }
   mut cap = load64_h(state, _WG_OUTPUT_CAP)
   mut arr = load64_h(state, _WG_OUTPUTS)
   def count = load64_h(state, _WG_OUTPUT_COUNT)
   if count >= cap {
      def new_cap = cap > 0 ? cap * 2 : 4
      def new_arr = arr ? realloc(arr, new_cap * 8) : malloc(new_cap * 8)
      if !new_arr { return false }
      if !arr { memset(new_arr, 0, new_cap * 8) }
      store64_h(state, new_arr, _WG_OUTPUTS)
      store64_h(state, new_cap, _WG_OUTPUT_CAP)
      arr = new_arr
      cap = new_cap
   }
   store64_h(arr, out_state, count * 8)
   store64_h(state, count + 1, _WG_OUTPUT_COUNT)
   true
}

fn _output_count(any state) int { state ? load64_h(state, _WG_OUTPUT_COUNT) : 0 }

fn _output_at(any state, int index) any {
   if !state || index < 0 || index >= _output_count(state) { return 0 }
   def arr = load64_h(state, _WG_OUTPUTS)
   if !arr { return 0 }
   load64_h(arr, index * 8)
}

fn _refresh_hz(any refresh_mhz) int { refresh_mhz > 0 ? int((refresh_mhz + 500) / 1000) : 0 }

fn _store_output_name_if_empty(any out_state, ptr make, ptr model) any {
   if !out_state || load64_h(out_state, _WO_NAME) { return 0 }
   def str mk = make ? str.cstr_to_str(make) : ""
   def str md = model ? str.cstr_to_str(model) : ""
   def full = str.strip(mk + " " + md)
   if full.len > 0 { store64_h(out_state, strdup(cstr(full)), _WO_NAME) }
}

fn _output_handle_geometry(ptr data, ptr wl_output, i32 x, i32 y, i32 physical_width, i32 physical_height, i32 subpixel, ptr make, ptr model, i32 transform) any {
   if !data { return 0 }
   store64_h(data, from_int(x), _WO_X)
   store64_h(data, from_int(y), _WO_Y)
   store64_h(data, from_int(physical_width), _WO_WIDTH_MM)
   store64_h(data, from_int(physical_height), _WO_HEIGHT_MM)
   store32(data, int(transform), _WO_TRANSFORM)
   _store_output_name_if_empty(data, make, model)
}

fn _output_handle_mode(ptr data, ptr wl_output, u32 flags, i32 width, i32 height, i32 refresh) any {
   if !data { return 0 }
   def mode_flags = from_int(flags)
   if band(mode_flags, WL_OUTPUT_MODE_CURRENT) {
      store64_h(data, from_int(width), _WO_MODE_W)
      store64_h(data, from_int(height), _WO_MODE_H)
      store64_h(data, _refresh_hz(from_int(refresh)), _WO_REFRESH)
   }
}

fn _output_handle_done(ptr data, ptr wl_output) any {
   if !data { return 0 }
   if load64_h(data, _WO_WIDTH_MM) <= 0 || load64_h(data, _WO_HEIGHT_MM) <= 0 {
      def w, h = load64_h(data, _WO_MODE_W), load64_h(data, _WO_MODE_H)
      if w > 0 && h > 0 {
         store64_h(data, int(w * 25.4 / 96.0), _WO_WIDTH_MM)
         store64_h(data, int(h * 25.4 / 96.0), _WO_HEIGHT_MM)
      }
   }
   if load32(data, _WO_ANNOUNCED) == 0 {
      store32(data, 1, _WO_ANNOUNCED)
      mut ev_data = dict(8)
      ev_data = ev_data.set("output", wl_output)
      _broadcast_event(EVENT_MONITOR_CONNECTED, ev_data)
   }
}

fn _output_handle_scale(ptr data, ptr wl_output, i32 factor) any {
   if !data { return 0 }
   def int next_scale = int(factor)
   store32(data, next_scale, _WO_SCALE)
   mut keys = dict_keys(_windows)
   mut i = 0
   def keys_n = keys.len
   while i < keys_n {
      def handle = keys.get(i)
      def win = dict_get(_windows, int(handle), 0)
      if is_dict(win) {
         def outputs = win.get("outputs", [])
         mut on_it = false
         mut j = 0
         def outputs_n = outputs.len
         while j < outputs_n {
            if outputs.get(j) == wl_output { on_it = true break }
            j += 1
         }
         if on_it { _refresh_window_scale(int(handle)) }
      }
      i += 1
   }
}

fn _output_handle_name(ptr data, ptr wl_output, ptr name) any {
   if !data { return 0 }
   _free_cstr_ptr(load64_h(data, _WO_NAME))
   store64_h(data, name ? strdup(name) : 0, _WO_NAME)
}

fn _output_handle_description(ptr data, ptr wl_output, ptr description) any {
   if !data { return 0 }
   _free_cstr_ptr(load64_h(data, _WO_DESCRIPTION))
   store64_h(data, description ? strdup(description) : 0, _WO_DESCRIPTION)
}

fn _install_output_listener(any out_state) bool {
   def any state_mem = out_state
   if !state_mem || load64_h(state_mem, _WO_LISTENER) { return true }
   def listener = zalloc(48)
   if !listener { return false }
   store64_h(listener, _output_handle_geometry, 0)
   store64_h(listener, _output_handle_mode, 8)
   store64_h(listener, _output_handle_done, 16)
   store64_h(listener, _output_handle_scale, 24)
   store64_h(listener, _output_handle_name, 32)
   store64_h(listener, _output_handle_description, 40)
   def proxy = load64(state_mem, _WO_PROXY)
   if wl_proxy_add_listener(proxy, listener, out_state) != 0 {
      free(listener)
      return false
   }
   store64_h(state_mem, listener, _WO_LISTENER)
   true
}

fn _find_output_index_by_global_name(any state, any global_name) int {
   mut i = 0
   while i < _output_count(state) {
      def out_state = _output_at(state, i)
      if out_state && load64_h(out_state, _WO_GLOBAL_NAME) == global_name { return i }
      i += 1
   }
   -1
}

fn _destroy_output_state(any out_state) any {
   if !out_state { return 0 }
   def proxy = load64_h(out_state, _WO_PROXY)
   def listener = load64_h(out_state, _WO_LISTENER)
   if proxy { destroy_proxy(proxy) }
   if listener { free(listener) }
   _free_cstr_ptr(load64_h(out_state, _WO_NAME))
   _free_cstr_ptr(load64_h(out_state, _WO_DESCRIPTION))
   free(out_state)
}

fn _remove_output_state(any state, int index) bool {
   if !state || index < 0 || index >= _output_count(state) { return false }
   def arr = load64_h(state, _WG_OUTPUTS)
   if !arr { return false }
   def count = _output_count(state)
   def out_state = load64_h(arr, index * 8)
   if out_state {
      if load32(out_state, _WO_ANNOUNCED) != 0 {
         mut ev_data = dict(8)
         ev_data = ev_data.set("output", load64_h(out_state, _WO_PROXY))
         _broadcast_event(EVENT_MONITOR_DISCONNECTED, ev_data)
      }
      ;; The compositor can remove an output before a surface leave arrives.
      ;; Drop every borrowed proxy reference before destroying its listener.
      def int output = load64_h(out_state, _WO_PROXY)
      for key in dict_keys(_windows) {
         mut win = dict_get(_windows, int(key), 0)
         if !is_dict(win) { continue }
         def list old = win.get("outputs", [])
         mut list keep = []
         for o in old { if int(o) != output { keep = keep.append(o) } }
         if keep.len != old.len {
            win = win.set("outputs", keep)
            _windows = dict_set(_windows, int(key), win)
            _refresh_window_scale(int(key))
         }
      }
      _destroy_output_state(out_state)
   }
   mut i = index
   while i + 1 < count {
      store64_h(arr, load64_h(arr, (i + 1) * 8), i * 8)
      i += 1
   }
   store64_h(arr, 0, (count - 1) * 8)
   store64_h(state, count - 1, _WG_OUTPUT_COUNT)
   true
}

fn _output_state_to_dict(any out_state) any {
   if !out_state { return false }
   def int x = load64_i(out_state, _WO_X), y = load64_i(out_state, _WO_Y)
   def int width = load64_i(out_state, _WO_MODE_W), height = load64_i(out_state, _WO_MODE_H)
   def int width_mm = load64_i(out_state, _WO_WIDTH_MM), height_mm = load64_i(out_state, _WO_HEIGHT_MM)
   def int scale = max(1, load32(out_state, _WO_SCALE))
   def int refresh = load64_i(out_state, _WO_REFRESH)
   def ptr name = load64_h(out_state, _WO_NAME), description = load64_h(out_state, _WO_DESCRIPTION)
   mut out = dict(8)
   out = out.set("handle", load64_h(out_state, _WO_PROXY))
   def int global_name = load64_i(out_state, _WO_GLOBAL_NAME)
   out = out.set("global_name", global_name)
   out = out.set("name", name ? str.cstr_to_str(name) : "")
   out = out.set("description", description ? str.cstr_to_str(description) : "")
   out = out.set("x", x)
   out = out.set("y", y)
   out = out.set("width_mm", width_mm)
   out = out.set("height_mm", height_mm)
   out = out.set("scale", scale)
   def int transform = load32(out_state, _WO_TRANSFORM)
   out = out.set("transform", transform)
   out = out.set("mode_width", width)
   out = out.set("mode_height", height)
   out = out.set("refresh_rate", refresh)
   out
}

fn _touch_set_contact(any surface, int id, f64 x, f64 y, bool active) bool {
   mut win = dict_get(_windows, int(surface), 0)
   if !is_dict(win) { return false }
   def contacts = win.get("touch_points", [])
   mut next = []
   mut found = false
   for point in contacts {
      if is_dict(point) && int(point.get("id", -1)) == id {
         found = true
         if active { next = next.append({"id": id, "x": x, "y": y}) }
      } else { next = next.append(point) }
   }
   if active && !found { next = next.append({"id": id, "x": x, "y": y}) }
   win["touch_points"] = next
   _windows = dict_set(_windows, int(surface), win)
   true
}

fn _touch_push_event(any surface, int id, int typ, f64 x, f64 y) bool {
   def win = dict_get(_windows, int(surface), 0)
   if !is_dict(win) { return false }
   _push_event(win, typ, {"id": id, "x": x, "y": y, "mod": win.get("modifiers", 0)})
}

fn _touch_find_surface(int id) any {
   def keys = dict_keys(_windows)
   mut i = 0
   while i < keys.len {
      def surface = keys.get(i)
      def win = dict_get(_windows, int(surface), 0)
      if is_dict(win) {
         for point in win.get("touch_points", []) {
            if is_dict(point) && int(point.get("id", -1)) == id { return surface }
         }
      }
      i += 1
   }
   0
}

fn _touch_handle_down(ptr data, ptr touch, u32 serial, u32 time, ptr surface, i32 raw_id, i32 sx, i32 sy) any {
   if !data || !surface { return 0 }
   def id = int(from_int(raw_id))
   def x, y = float(from_int(sx)) / 256.0, float(from_int(sy)) / 256.0
   mut win = dict_get(_windows, int(surface), 0)
   if !is_dict(win) { return 0 }
   def primary = int(win.get("touch_pointer_id", -1)) < 0
   _touch_set_contact(surface, id, x, y, true)
   if primary {
      win = dict_get(_windows, int(surface), win)
      win["touch_pointer_id"] = id
      _windows = dict_set(_windows, int(surface), win)
   }
   _touch_push_event(surface, id, EVENT_TOUCH_BEGIN, x, y)
}

fn _touch_handle_up(ptr data, ptr touch, u32 serial, u32 time, i32 raw_id) any {
   def id = int(from_int(raw_id))
   def surface = _touch_find_surface(id)
   if !surface { return 0 }
   def win = dict_get(_windows, int(surface), 0)
   def primary = is_dict(win) && int(win.get("touch_pointer_id", -1)) == id
   mut x, y = 0.0, 0.0
   if is_dict(win) {
      for point in win.get("touch_points", []) {
         if is_dict(point) && int(point.get("id", -1)) == id {
            x, y = float(point.get("x", 0.0)), float(point.get("y", 0.0))
         }
      }
   }
   _touch_set_contact(surface, id, 0.0, 0.0, false)
   if primary {
      mut next = dict_get(_windows, int(surface), win)
      next["touch_pointer_id"] = -1
      _windows = dict_set(_windows, int(surface), next)
   }
   _touch_push_event(surface, id, EVENT_TOUCH_END, x, y)
}

fn _touch_handle_motion(ptr data, ptr touch, u32 time, i32 raw_id, i32 sx, i32 sy) any {
   def id = int(from_int(raw_id))
   def surface = _touch_find_surface(id)
   if !surface { return 0 }
   def x, y = float(from_int(sx)) / 256.0, float(from_int(sy)) / 256.0
   def win = dict_get(_windows, int(surface), 0)
   _touch_set_contact(surface, id, x, y, true)
   _touch_push_event(surface, id, EVENT_TOUCH_MOVE, x, y)
}

fn _touch_handle_frame(ptr data, ptr touch) any { 0 }

fn _touch_handle_cancel(ptr data, ptr touch) any {
   def keys = dict_keys(_windows)
   mut i = 0
   while i < keys.len {
      def surface = keys.get(i)
      mut win = dict_get(_windows, int(surface), 0)
      if is_dict(win) && win.get("touch_points", []).len > 0 {
         for point in win.get("touch_points", []) {
            if is_dict(point) {
               _touch_push_event(surface, int(point.get("id", -1)), EVENT_TOUCH_CANCEL,
                  float(point.get("x", 0.0)), float(point.get("y", 0.0)))
            }
         }
         win = dict_get(_windows, int(surface), win)
         win = win.set("touch_points", [])
         win = win.set("touch_pointer_id", -1)
         _windows = dict_set(_windows, int(surface), win)
      }
      i += 1
   }
}

fn _install_touch_listener(any state) bool {
   if !state { return false }
   def touch = load64_h(state, _WG_TOUCH)
   if !touch || load64_h(state, _WG_TOUCH_LISTENER) { return true }
   def listener = zalloc(40)
   if !listener { return false }
   store64_h(listener, _touch_handle_down, 0)
   store64_h(listener, _touch_handle_up, 8)
   store64_h(listener, _touch_handle_motion, 16)
   store64_h(listener, _touch_handle_frame, 24)
   store64_h(listener, _touch_handle_cancel, 32)
   if wl_proxy_add_listener(touch, listener, state) != 0 {
      free(listener)
      return false
   }
   store64_h(state, listener, _WG_TOUCH_LISTENER)
   true
}

fn touch_count(any win) int {
   if !is_dict(win) { return 0 }
   def points = win.get("touch_points", [])
   is_list(points) ? points.len : 0
}

fn touch_active(any win, int index) bool {
   if !is_dict(win) || index < 0 { return false }
   def points = win.get("touch_points", [])
   is_list(points) && index < points.len
}

fn touch_pos(any win, int index) list {
   if !touch_active(win, index) { return [0.0, 0.0] }
   def point = win.get("touch_points", []).get(index, dict(0))
   [float(point.get("x", 0.0)), float(point.get("y", 0.0))]
}

fn touch_id(any win, int index) int {
   if !touch_active(win, index) { return -1 }
   int(win.get("touch_points", []).get(index, dict(0)).get("id", -1))
}

fn _ensure_seat_objects(any state) any {
   if !state { return 0 }
   def seat = load64_h(state, _WG_SEAT)
   def manager = load64_h(state, _WG_DATA_DEVICE_MANAGER)
   def caps = load64_h(state, _WG_SEAT_CAPS)
   if seat && band(caps, WL_SEAT_CAPABILITY_POINTER) && load64_h(state, _WG_POINTER) == 0 {
      def pointer = _create_seat_pointer(seat)
      if pointer {
         store64_h(state, pointer, _WG_POINTER)
         _install_pointer_listener(state)
      }
   }
   if seat && band(caps, WL_SEAT_CAPABILITY_TOUCH) && load64_h(state, _WG_TOUCH) == 0 {
      def touch = _create_seat_touch(seat)
      if touch {
         store64_h(state, touch, _WG_TOUCH)
         _install_touch_listener(state)
      }
   }
   if seat && band(caps, WL_SEAT_CAPABILITY_KEYBOARD) && load64_h(state, _WG_KEYBOARD) == 0 {
      def keyboard = _create_seat_keyboard(seat)
      if keyboard {
         store64_h(state, keyboard, _WG_KEYBOARD)
         _install_keyboard_listener(state)
      }
   }
   if manager && seat && load64_h(state, _WG_DATA_DEVICE) == 0 {
      def device = _create_data_device(manager, seat)
      if device {
         store64_h(state, device, _WG_DATA_DEVICE)
         _install_data_device_listener(state)
      }
   }
}

fn _pointer_pending(any data) int {
   if !data { return 0 }
   load32(data, _WG_PENDING_EVENTS)
}

fn _pointer_set_pending(any data, int bits) any {
   if !data { return 0 }
   store32(data, bor(load32(data, _WG_PENDING_EVENTS), bits), _WG_PENDING_EVENTS)
}

fn _pointer_active_surface(any data) any {
   if !data { return 0 }
   def pending = _pointer_pending(data)
   if band(pending, _WP_PENDING_SURFACE) {
      def surf = load64_h(data, _WG_PENDING_SURFACE)
      if surf { return surf }
   }
   load64_h(data, _WG_POINTER_FOCUS)
}

fn _pointer_apply_cursor(any data, any pointer, any serial, any win) any {
   if !data || !win || !is_dict(win) { return 0 }
   _apply_window_cursor(win)
}

fn _pointer_push_motion(any surface, any x, any y, bool touch=false, int touch_id=-1) bool {
   mut win = dict_get(_windows, int(surface), 0)
   if !win { return false }
   def prev_x = float(win.get("mouse_x", x))
   def prev_y = float(win.get("mouse_y", y))
   win = win.set("mouse_x", x)
   win = win.set("mouse_y", y)
   _windows = dict_set(_windows, int(surface), win)
   def ev_data = {"x": x, "y": y, "dx": float(x) - prev_x, "dy": float(y) - prev_y, "relative": false, "raw": false, "mod": win.get("modifiers", 0)}
   if ui_debug.env_truthy_cached("NY_UI_DND_TRACE") && (float(x)<0.0 || float(y)<0.0 || float(x)>=float(win.get("w",0)) || float(y)>=float(win.get("h",0))) {
      print("[wayland:drag] outside motion xy="+to_str([x,y])+" extent="+to_str([win.get("w",0),win.get("h",0)])+" primary="+to_str(win.get("mouse_button_0",0)))
   }
   if touch { ev_data["touch"] = true ev_data["touch_id"] = touch_id }
   _push_event(win, EVENT_MOUSE_POS_CHANGED, ev_data)
   true
}

fn _pointer_push_button(any surface, int btn, bool action, bool touch=false, int touch_id=-1, bool touch_cancel=false) bool {
   mut win = dict_get(_windows, int(surface), 0)
   if !win { return false }
   ;; Store boxed constants in the dynamic window dictionary. A native
   ;; conditional integer passed directly to set can be stored unboxed
   ;; (a press then reads back as zero, a release as nil).
   def key = "mouse_button_" + to_str(btn)
   if action { win = win.set(key, 1) }
   else { win = win.set(key, 0) }
   _windows = dict_set(_windows, int(surface), win)
   def ev_data = {
      "button": btn,
      "x": win.get("mouse_x", 0),
      "y": win.get("mouse_y", 0),
      "mod": win.get("modifiers", 0)
   }
   if touch { ev_data["touch"] = true ev_data["touch_id"] = touch_id }
   if touch_cancel { ev_data["touch_cancel"] = true }
   def kind = action ? EVENT_MOUSE_BUTTON_PRESSED : EVENT_MOUSE_BUTTON_RELEASED
   _push_event(win, kind, ev_data)
   true
}

fn _pointer_handle_enter(ptr data, ptr pointer, u32 serial, ptr surface, i32 sx, i32 sy) any {
   if !data { return 0 }
   store64_h(data, from_int(serial), _WG_POINTER_ENTER_SERIAL)
   def win = dict_get(_windows, int(surface), 0)
   if !win { return 0 }
   def fx, fy = float(from_int(sx)) / 256.0, float(from_int(sy)) / 256.0
   _pointer_set_pending(data, bor(_WP_PENDING_SURFACE, _WP_PENDING_MOTION))
   store64_h(data, surface, _WG_PENDING_SURFACE)
   store32_f32(data, fx, _WG_PENDING_X)
   store32_f32(data, fy, _WG_PENDING_Y)
}

fn _pointer_handle_leave(ptr data, ptr pointer, u32 serial, ptr surface) any {
   if !data { return 0 }
   if load64_h(data,_WG_DRAG_PRESS_SURFACE)==surface {
      store64_h(data,0,_WG_DRAG_PRESS_SURFACE)
      store64_h(data,0,_WG_DRAG_PRESS_SERIAL)
   }
   if !load64_h(data,_WG_KEYBOARD) && load64_h(data,_WG_SELECTION_SURFACE)==surface {
      store64_h(data,0,_WG_SELECTION_SURFACE)
      store64_h(data,0,_WG_SELECTION_SERIAL)
   }
   ;; Release and leave are allowed in the same wl_pointer.frame. Deliver
   ;; the release to its old focused surface before clearing that focus.
   if band(_pointer_pending(data), _WP_PENDING_BUTTON) { _pointer_flush_frame(data,pointer) }
   _pointer_set_pending(data, _WP_PENDING_SURFACE)
   store64_h(data, 0, _WG_PENDING_SURFACE)
}

fn _pointer_handle_motion(ptr data, ptr pointer, u32 time, i32 sx, i32 sy) any {
   if !data { return 0 }
   ;; A pointer frame can contain press, motion and release. A pending
   ;; button belongs to the coordinates preceding this motion, so deliver
   ;; it before replacing the pending position.
   if band(_pointer_pending(data), _WP_PENDING_BUTTON) { _pointer_flush_frame(data, pointer) }
   def surface = _pointer_active_surface(data)
   def win = dict_get(_windows, int(surface), 0)
   if !win { return 0 }
   def fx = float(from_int(sx)) / 256.0
   def fy = float(from_int(sy)) / 256.0
   _pointer_set_pending(data, _WP_PENDING_MOTION)
   store32_f32(data, fx, _WG_PENDING_X)
   store32_f32(data, fy, _WG_PENDING_Y)
}

fn _pointer_handle_button(ptr data, ptr pointer, u32 serial, u32 time, u32 button, u32 state) any {
   if !data { return 0 }
   def surface = _pointer_active_surface(data)
   def win = dict_get(_windows, int(surface), 0)
   if !win { return 0 }
   store64_h(data, from_int(serial), _WG_POINTER_BUTTON_SERIAL)
   store64_h(data, from_int(serial), _WG_SELECTION_SERIAL)
   store64_h(data,surface,_WG_SELECTION_SURFACE)
   if from_int(state)==1 {
      store64_h(data,surface,_WG_DRAG_PRESS_SURFACE)
      store64_h(data,from_int(button),_WG_DRAG_PRESS_BUTTON)
      store64_h(data,from_int(serial),_WG_DRAG_PRESS_SERIAL)
   } elif load64_h(data,_WG_DRAG_PRESS_BUTTON)==from_int(button) {
      store64_h(data,0,_WG_DRAG_PRESS_SURFACE)
      store64_h(data,0,_WG_DRAG_PRESS_SERIAL)
   }
   def btn = int(from_int(button)) - 0x110
   if btn < 0 { return 0 }
   ;; One pending slot per frame: a fast click can bring its press and its
   ;; release in the same wl_pointer.frame, so deliver the earlier one first.
   if band(_pointer_pending(data), _WP_PENDING_BUTTON) { _pointer_flush_frame(data, pointer) }
   _pointer_set_pending(data, _WP_PENDING_BUTTON)
   store32(data, btn, _WG_PENDING_BUTTON)
   store32(data, (from_int(state) == 1) ? 1 : 0, _WG_PENDING_ACTION)
}

fn _pointer_reset_scroll(any data) any {
   if !data { return 0 }
   store32_f32(data, 0.0, _WG_SCROLL_AXIS_DX)
   store32_f32(data, 0.0, _WG_SCROLL_AXIS_DY)
   store32_f32(data, 0.0, _WG_SCROLL_VALUE120_DX)
   store32_f32(data, 0.0, _WG_SCROLL_VALUE120_DY)
   store32_f32(data, 0.0, _WG_SCROLL_DISCRETE_DX)
   store32_f32(data, 0.0, _WG_SCROLL_DISCRETE_DY)
   store32(data, 0, _WG_SCROLL_HAS_AXIS)
   store32(data, 0, _WG_SCROLL_HAS_VALUE120)
   store32(data, 0, _WG_SCROLL_HAS_DISCRETE)
}

fn _pointer_reset_frame(any data) any {
   if !data { return 0 }
   store32(data, 0, _WG_PENDING_EVENTS)
   store64_h(data, 0, _WG_PENDING_SURFACE)
   store32_f32(data, 0.0, _WG_PENDING_X)
   store32_f32(data, 0.0, _WG_PENDING_Y)
   store32(data, 0, _WG_PENDING_BUTTON)
   store32(data, 0, _WG_PENDING_ACTION)
   _pointer_reset_scroll(data)
}

fn _pointer_accum_scroll(any data, f64 dx, f64 dy, int dx_off, int dy_off, int flag_off) any {
   if !data { return 0 }
   store32_f32(data, load32_f32(data, dx_off) + dx, dx_off)
   store32_f32(data, load32_f32(data, dy_off) + dy, dy_off)
   store32(data, 1, flag_off)
}

fn _pointer_flush_scroll(any data) any {
   if !data { return 0 }
   mut dx, dy = 0.0, 0.0
   if load32(data, _WG_SCROLL_HAS_VALUE120)!= 0 { dx, dy = load32_f32(data, _WG_SCROLL_VALUE120_DX), load32_f32(data, _WG_SCROLL_VALUE120_DY) }
   if dx == 0.0 && dy == 0.0 && load32(data, _WG_SCROLL_HAS_AXIS)!= 0 { dx, dy = load32_f32(data, _WG_SCROLL_AXIS_DX), load32_f32(data, _WG_SCROLL_AXIS_DY) }
   if dx == 0.0 && dy == 0.0 && load32(data, _WG_SCROLL_HAS_DISCRETE)!= 0 { dx, dy = load32_f32(data, _WG_SCROLL_DISCRETE_DX), load32_f32(data, _WG_SCROLL_DISCRETE_DY) }
   _pointer_reset_scroll(data)
   if dx == 0.0 && dy == 0.0 { return 0 }
   def surface = load64_h(data, _WG_POINTER_FOCUS)
   def win = dict_get(_windows, int(surface), 0)
   if !win { return 0 }
   def ev_data = {
      "dx": dx,
      "dy": dy,
      "x": win.get("mouse_x", 0),
      "y": win.get("mouse_y", 0),
      "scrolling": true,
      "mod": win.get("modifiers", 0)
   }
   _push_event(win, EVENT_MOUSE_SCROLL, ev_data)
}

fn _pointer_flush_frame(any data, any pointer=0) any {
   if !data { return 0 }
   def pending = _pointer_pending(data)
   if pending == 0 && load32(data, _WG_SCROLL_HAS_AXIS) == 0 &&
   load32(data, _WG_SCROLL_HAS_VALUE120) == 0 &&
   load32(data, _WG_SCROLL_HAS_DISCRETE) == 0{
      return 0
   }
   if band(pending, _WP_PENDING_SURFACE) {
      def old_surface = load64_h(data, _WG_POINTER_FOCUS)
      def next_surface = load64_h(data, _WG_PENDING_SURFACE)
      if old_surface && old_surface != next_surface {
         def old_win = dict_get(_windows, int(old_surface), 0)
         if old_win { _push_event(old_win, EVENT_MOUSE_LEAVE, 0) }
      }
      store64_h(data, next_surface, _WG_POINTER_FOCUS)
      if next_surface {
         def win = dict_get(_windows, int(next_surface), 0)
         if win {
            _pointer_apply_cursor(data, common.value_or(pointer, load64_h(data, _WG_POINTER)), load64_h(data,
                  _WG_POINTER_ENTER_SERIAL),
               win)
            if old_surface != next_surface { _push_event(win, EVENT_MOUSE_ENTER, 0) }
         }
      }
   }
   def surface = load64_h(data, _WG_POINTER_FOCUS)
   if !surface {
      _pointer_reset_frame(data)
      return 0
   }
   if band(pending, _WP_PENDING_MOTION) {
      _pointer_push_motion(
         surface, load32_f32(data, _WG_PENDING_X), load32_f32(data, _WG_PENDING_Y),
      )
   }
   if band(pending, _WP_PENDING_BUTTON) {
      _pointer_push_button(
         surface, load32(data, _WG_PENDING_BUTTON),
         load32(data, _WG_PENDING_ACTION) != 0,
      )
   }
   _pointer_flush_scroll(data)
   _pointer_reset_frame(data)
}

fn _pointer_handle_axis(ptr data, ptr pointer, u32 time, u32 axis, i32 value) any {
   if !data { return 0 }
   def raw = float(from_int(value)) / 256.0
   def amag = raw < 0.0 ? (0.0 - raw) : raw
   def scroll_val = (amag > 2.0) ? (raw / 10.0) : raw
   mut dx, dy = 0.0, 0.0
   if from_int(axis) == 0 { dy = -scroll_val }
   else { dx = -scroll_val }
   _pointer_accum_scroll(data, dx, dy, _WG_SCROLL_AXIS_DX, _WG_SCROLL_AXIS_DY, _WG_SCROLL_HAS_AXIS)
   if load64_h(data, _WG_SEAT_VER) <= 5 { _pointer_flush_scroll(data) }
}

fn _pointer_handle_frame(ptr data, ptr pointer) any { _pointer_flush_frame(data, pointer) }

fn _pointer_handle_axis_source(ptr data, ptr pointer, u32 axis_source) any { if data { store32(data, int(from_int(axis_source)), _WG_SCROLL_AXIS_SOURCE) } }

fn _pointer_handle_axis_stop(ptr data, ptr pointer, u32 time, u32 axis) any {
}

fn _pointer_handle_axis_discrete(ptr data, ptr pointer, u32 axis, i32 discrete) any {
   if !data { return 0 }
   mut dx, dy = 0.0, 0.0
   if from_int(axis) == 0 { dy = -float(from_int(discrete)) }
   else { dx = -float(from_int(discrete)) }
   _pointer_accum_scroll(data, dx, dy, _WG_SCROLL_DISCRETE_DX, _WG_SCROLL_DISCRETE_DY, _WG_SCROLL_HAS_DISCRETE)
   if load64_h(data, _WG_SEAT_VER) <= 5 { _pointer_flush_scroll(data) }
}

fn _pointer_handle_axis_value120(ptr data, ptr pointer, u32 axis, i32 value120) any {
   if !data { return 0 }
   def scroll_val = float(from_int(value120)) / 120.0
   mut dx, dy = 0.0, 0.0
   if from_int(axis) == 0 { dy = -scroll_val }
   else { dx = -scroll_val }
   _pointer_accum_scroll(data, dx, dy, _WG_SCROLL_VALUE120_DX, _WG_SCROLL_VALUE120_DY, _WG_SCROLL_HAS_VALUE120)
   if load64_h(data, _WG_SEAT_VER) <= 5 { _pointer_flush_scroll(data) }
}

fn _pointer_handle_axis_relative_direction(ptr data, ptr pointer, u32 axis, u32 direction) any {
}

fn _relative_pointer_handle_motion(ptr data, ptr rel_ptr, u32 utime_hi, u32 utime_lo, i32 dx, i32 dy, i32 dx_unaccel, i32 dy_unaccel) any {
   if !data { return 0 }
   def surface = load64_h(data, 0)
   mut win = dict_get(_windows, int(surface), 0)
   if !win { return 0 }
   def fdx, fdy = float(from_int(dx)) / 256.0, float(from_int(dy)) / 256.0
   mut mx, my = float(win.get("mouse_x", 0)), float(win.get("mouse_y", 0))
   mx += fdx
   my += fdy
   win = win.set("mouse_x", mx)
   win = win.set("mouse_y", my)
   _windows = dict_set(_windows, int(surface), win)
   def ev_data = {
      "x": mx,
      "y": my,
      "dx": fdx,
      "dy": fdy,
      "moved": (fdx != 0.0) || (fdy != 0.0),
      "relative": true,
      "raw": true,
      "mod": win.get("modifiers", 0)
   }
   _push_event(win, EVENT_MOUSE_POS_CHANGED, ev_data)
}

fn _locked_pointer_handle_locked(ptr data, ptr locked_ptr) any {
}

fn _locked_pointer_handle_unlocked(ptr data, ptr locked_ptr) any {
}

fn _confined_pointer_handle_confined(ptr data, ptr confined_ptr) any {
}

fn _confined_pointer_handle_unconfined(ptr data, ptr confined_ptr) any {
}

fn _install_pointer_listener(any state) bool {
   if !state { return false }
   def pointer = load64_h(state, _WG_POINTER)
   if !pointer || load64_h(state, _WG_POINTER_LISTENER) { return true }
   def listener = zalloc(88)
   if !listener { return false }
   store64_h(listener, _pointer_handle_enter, 0)
   store64_h(listener, _pointer_handle_leave, 8)
   store64_h(listener, _pointer_handle_motion, 16)
   store64_h(listener, _pointer_handle_button, 24)
   store64_h(listener, _pointer_handle_axis, 32)
   store64_h(listener, _pointer_handle_frame, 40)
   store64_h(listener, _pointer_handle_axis_source, 48)
   store64_h(listener, _pointer_handle_axis_stop, 56)
   store64_h(listener, _pointer_handle_axis_discrete, 64)
   store64_h(listener, _pointer_handle_axis_value120, 72)
   store64_h(listener, _pointer_handle_axis_relative_direction, 80)
   if wl_proxy_add_listener(pointer, listener, state) != 0 {
      free(listener)
      return false
   }
   store64_h(state, listener, _WG_POINTER_LISTENER)
   true
}

fn _get_xkb_mods(any data) int {
   if !data { return 0 }
   def state = load64(data, _WG_XKB_STATE)
   if !state { return 0 }
   mut mods = 0
   def XKB_STATE_MODS_EFFECTIVE = 1
   if xkb_state_mod_index_is_active(
      state, load32(data, _WG_XKB_MOD_SHIFT), XKB_STATE_MODS_EFFECTIVE,
   ){ mods = bor(mods, MOD_SHIFT) }
   if xkb_state_mod_index_is_active(
      state, load32(data, _WG_XKB_MOD_CTRL), XKB_STATE_MODS_EFFECTIVE,
   ){ mods = bor(mods, MOD_CONTROL) }
   if xkb_state_mod_index_is_active(
      state, load32(data, _WG_XKB_MOD_ALT), XKB_STATE_MODS_EFFECTIVE,
   ){ mods = bor(mods, MOD_ALT) }
   if xkb_state_mod_index_is_active(
      state, load32(data, _WG_XKB_MOD_SUPER), XKB_STATE_MODS_EFFECTIVE,
   ){ mods = bor(mods, MOD_SUPER) }
   if xkb_state_mod_index_is_active(
      state, load32(data, _WG_XKB_MOD_CAPS), XKB_STATE_MODS_EFFECTIVE,
   ){ mods = bor(mods, MOD_CAPS_LOCK) }
   if xkb_state_mod_index_is_active(
      state, load32(data, _WG_XKB_MOD_NUM), XKB_STATE_MODS_EFFECTIVE,
   ){ mods = bor(mods, MOD_NUM_LOCK) }
   mods
}

fn _keyboard_handle_keymap(ptr data, ptr keyboard, u32 keymap_format_raw, i32 fd, u32 size) any {
   def keymap_format = from_int(keymap_format_raw)
   def keymap_fd = int(from_int(fd))
   def keymap_size = int(from_int(size))
   if !data { if keymap_fd >= 0 { wl_close_fd(keymap_fd) } return 0 }
   if keymap_format != XKB_KEYMAP_FORMAT_TEXT_V1 {
      wl_close_fd(keymap_fd)
      return 0
   }
   def PROT_READ = 1
   def MAP_PRIVATE = 2
   def map = mmap(0, keymap_size, PROT_READ, MAP_PRIVATE, keymap_fd, 0)
   if int(map) == -1 { wl_close_fd(keymap_fd) return 0 }
   def ctx = load64(data, _WG_XKB_CONTEXT)
   if !ctx {
      def next_ctx = xkb_context_new(0)
      if next_ctx { store64(data, next_ctx, _WG_XKB_CONTEXT) } else {
         munmap(map, keymap_size)
         wl_close_fd(keymap_fd)
         return 0
      }
   }
   def old_keymap = load64(data, _WG_XKB_KEYMAP)
   def old_state = load64(data, _WG_XKB_STATE)
   def next_keymap = xkb_keymap_new_from_string(load64(data, _WG_XKB_CONTEXT), map, XKB_KEYMAP_FORMAT_TEXT_V1, 0)
   if next_keymap {
      def next_state = xkb_state_new(next_keymap)
      if next_state {
         store64(data, next_keymap, _WG_XKB_KEYMAP)
         store64(data, next_state, _WG_XKB_STATE)
         store32(data, xkb_keymap_mod_get_index(next_keymap, cstr("Shift")), _WG_XKB_MOD_SHIFT)
         store32(data, xkb_keymap_mod_get_index(next_keymap, cstr("Control")), _WG_XKB_MOD_CTRL)
         store32(data, xkb_keymap_mod_get_index(next_keymap, cstr("Alt")), _WG_XKB_MOD_ALT)
         store32(data, xkb_keymap_mod_get_index(next_keymap, cstr("Super")), _WG_XKB_MOD_SUPER)
         store32(data, xkb_keymap_mod_get_index(next_keymap, cstr("Caps Lock")), _WG_XKB_MOD_CAPS)
         store32(data, xkb_keymap_mod_get_index(next_keymap, cstr("Num Lock")), _WG_XKB_MOD_NUM)
         if old_state { xkb_state_unref(old_state) }
         if old_keymap { xkb_keymap_unref(old_keymap) }
      } else {
         xkb_keymap_unref(next_keymap)
      }
   }
   munmap(map, keymap_size)
   wl_close_fd(keymap_fd)
}

fn _keyboard_handle_enter(ptr data, ptr keyboard, u32 serial, ptr surface, ptr keys) any {
   if !data { return 0 }
   store64_h(data, surface, _WG_KEYBOARD_FOCUS)
   mut win = dict_get(_windows, int(surface), 0)
   if win && !win.get("focused", false) {
      win = win.set("focused", true)
      _windows = dict_set(_windows, int(surface), win)
      _push_event(win, EVENT_FOCUS_IN, 0)
   }
}

fn _keyboard_handle_leave(ptr data, ptr keyboard, u32 serial, ptr surface) any {
   if !data { return 0 }
   if load64_h(data,_WG_SELECTION_SURFACE)==surface {
      store64_h(data,0,_WG_SELECTION_SURFACE)
      store64_h(data,0,_WG_SELECTION_SERIAL)
   }
   store64_h(data, 0, _WG_KEYBOARD_FOCUS)
   store64_h(data, 0, _WG_REPEAT_KEY)
   store64_h(data, 0, _WG_REPEAT_SCANCODE)
   store64_h(data, 0, _WG_REPEAT_CHAR)
   mut win = dict_get(_windows, int(surface), 0)
   if win {
      def ks_old = win.get("key_states", 0)
      if ks_old { win = win.set("key_states", dict(64)) }
      if win.get("focused", false) {
         win = win.set("focused", false)
         _windows = dict_set(_windows, int(surface), win)
         _push_event(win, EVENT_FOCUS_OUT, 0)
      } else {
         _windows = dict_set(_windows, int(surface), win)
      }
   }
}

fn _wayland_modifier_key(int nk) bool {
   nk == KEY_LEFT_SHIFT || nk == KEY_RIGHT_SHIFT || nk == KEY_LEFT_CONTROL || nk == KEY_RIGHT_CONTROL ||
   nk == KEY_LEFT_ALT || nk == KEY_RIGHT_ALT || nk == KEY_LEFT_SUPER || nk == KEY_RIGHT_SUPER ||
   nk == KEY_CAPS_LOCK || nk == KEY_NUM_LOCK || nk == KEY_SCROLL_LOCK
}

fn _keyboard_handle_key(ptr data, ptr keyboard, u32 serial, u32 time, u32 key, u32 state) any {
   if !data { return 0 }
   def surface = load64_h(data, _WG_KEYBOARD_FOCUS)
   mut win = dict_get(_windows, int(surface), 0)
   if ui_debug.env_truthy_cached("NY_WAYLAND_KEY_TRACE") {
      print("[wayland:key] surface=" + to_str(surface) + " known=" + to_str(!!win) +
         " raw=" + to_str(int(key)) + " state=" + to_str(int(state)) + " keys=" + to_str(dict_keys(_windows)))
   }
   if !win { return 0 }
   def scancode = from_int(key)
   def key_state = from_int(state)
   store64_h(data,from_int(serial),_WG_SELECTION_SERIAL)
   store64_h(data,surface,_WG_SELECTION_SURFACE)
   def kind = (key_state == 1) ? EVENT_KEY_PRESSED : EVENT_KEY_RELEASED
   mut nk = _translate_wayland_scancode(int(scancode))
   def xkb_state = load64(data, _WG_XKB_STATE)
   if nk == 0 && xkb_state {
      def sym = xkb_state_key_get_one_sym(xkb_state, int(scancode + 8))
      nk = x11_keymap.translate_keysym(sym)
   }
   if ui_debug.env_truthy_cached("NY_WAYLAND_KEY_TRACE") {
      print("[wayland:key] translated=" + to_str(nk) + " logical_state=" + to_str(key_state))
   }
   mut ks = win.get("key_states", dict(64))
   if nk != 0 { ks = ks.set(nk, (key_state == 1)) }
   win = win.set("key_states", ks)
   _windows = dict_set(_windows, int(surface), win)
   def mods = _get_xkb_mods(data)
   def ev_data = {
      "key": nk,
      "scancode": int(scancode),
      "action": (key_state == 1) ? ACTION_PRESS : ACTION_RELEASE,
      "mod": mods,
      "mods": mods
   }
   _push_event(win, kind, ev_data)
   def rate = load64_h(data, _WG_REPEAT_RATE)
   ;; Modifiers and lock keys never auto-repeat.
   def bool repeatable = nk != 0 && !_wayland_modifier_key(nk)
   if rate > 0 {
      if key_state == 1 && repeatable {
         store64_h(data, 0, _WG_REPEAT_CHAR)
         def int now_ns = __monotonic_ns_raw()
         store64_h(data, nk, _WG_REPEAT_KEY)
         store64_h(data, scancode, _WG_REPEAT_SCANCODE)
         store64_h(data, now_ns, _WG_REPEAT_START_NS)
         store64_h(data, now_ns, _WG_REPEAT_LAST_NS)
      } elif key_state == 0 {
         if load64_h(data, _WG_REPEAT_KEY) == nk { store64_h(data, 0, _WG_REPEAT_KEY) }
      }
   }
   if key_state == 1 && xkb_state {
      def utf8_buf = malloc(8)
      if !utf8_buf { return 0 }
      memset(utf8_buf, 0, 8)
      def nbytes = xkb_state_key_get_utf8(xkb_state, int(scancode + 8), utf8_buf, 8)
      ;; Control, Alt, and Super chords are shortcuts, not text: emitting a
      ;; character for them inserted a letter whenever the editor handled
      ;; Alt+x or Super+key. AltGr is a level shift, not the Alt modifier.
      def int char_mods = _get_xkb_mods(data)
      def bool chord = band(char_mods, bor(MOD_CONTROL, bor(MOD_ALT, MOD_SUPER))) != 0
      if nbytes > 0 && !chord {
         def b0 = load8(utf8_buf, 0)
         if b0 >= 0x20 && b0 != 0x7f {
            mut cp = 0
            if b0 < 0x80 { cp = b0 }
            elif band(b0, 0xe0) == 0xc0 && nbytes >= 2 {
               cp = bor(
                  bshl(band(b0, 0x1f), 6),
                  band(load8(utf8_buf, 1), 0x3f),
               )
            } elif band(b0, 0xf0) == 0xe0 && nbytes >= 3 {
               cp = bor(bshl(band(b0, 0x0f), 12),
                  bor(bshl(band(load8(utf8_buf, 1), 0x3f), 6), band(load8(utf8_buf, 2), 0x3f)))
            } elif band(b0, 0xf8) == 0xf0 && nbytes >= 4 {
               cp = bor(bshl(band(b0, 0x07), 18),
                  bor(bshl(band(load8(utf8_buf, 1), 0x3f), 12),
                     bor(bshl(band(load8(utf8_buf, 2), 0x3f), 6), band(load8(utf8_buf, 3), 0x3f))))
            }
            if cp > 0 {
               mut char_data = dict(8)
               char_data = char_data.set("char", cp)
               def mods = _get_xkb_mods(data)
               char_data = char_data.set("mod", mods)
               char_data = char_data.set("mods", mods)
               _push_event(win, EVENT_KEY_CHAR, char_data)
               if repeatable && load64_h(data, _WG_REPEAT_KEY) == nk { store64_h(data, cp, _WG_REPEAT_CHAR) }
            }
         }
      }
      free(utf8_buf)
   }
}

fn inject_input(any win, str kind, int a=0, int b=0, str path="") bool {
   "Test hook: calls this window's seat listeners exactly as libwayland would for a compositor event, so input can be exercised on a compositor without a seat(headless Weston). `kind`: enter/motion(surface x, y), button(Linux code such as 0x110, 1 press / 0 release), axis(axis, value*256), frame, kenter, keymap(path to an XKB keymap file), key(evdev code, 1 press / 0 release), modifiers(depressed, locked)."
   if !is_dict(win) { return false }
   def globals = win.get("globals", 0)
   def state = globals ? globals.get("listener_state", 0) : 0
   def surface = win.get("handle", 0)
   if !state || !surface { return false }
   if kind == "enter" {
      _pointer_handle_enter(state, 0, 1, surface, a * 256, b * 256)
   } elif kind == "motion" {
      _pointer_handle_motion(state, 0, 0, a * 256, b * 256)
   } elif kind == "button" {
      _pointer_handle_button(state, 0, 2, 0, a, b)
   } elif kind == "axis" {
      _pointer_handle_axis(state, 0, 0, a, b)
   } elif kind == "frame" {
      _pointer_handle_frame(state, 0)
   } elif kind == "kenter" {
      _keyboard_handle_enter(state, 0, 3, surface, 0)
   } elif kind == "keymap" {
      def int fd = __open_raw(path, 0, 0)
      if fd < 0 { return false }
      _keyboard_handle_keymap(state, 0, XKB_KEYMAP_FORMAT_TEXT_V1, fd, a)
   } elif kind == "key" {
      _keyboard_handle_key(state, 0, 4, 0, a, b)
   } elif kind == "modifiers" {
      _keyboard_handle_modifiers(state, 0, 5, a, 0, b, 0)
   } else {
      return false
   }
   true
}

fn _synthesize_key_repeat(any win, any state) any {
   if !state || !is_dict(win) { return 0 }
   ;; Listener state is shared by all windows on a seat. Only its keyboard
   ;; focus owner may receive repeats; leave also cancels a held repeat.
   def focus = load64_h(state, _WG_KEYBOARD_FOCUS)
   if !focus || int(focus) != int(win.get("handle", 0)) { return 0 }
   def repeat_key = load64_h(state, _WG_REPEAT_KEY)
   if !repeat_key { return 0 }
   def rate = load64_h(state, _WG_REPEAT_RATE)
   if rate <= 0 { return 0 }
   def int delay_ms = int(load64_h(state, _WG_REPEAT_DELAY))
   def int now_ns = __monotonic_ns_raw()
   def int start_ns = int(load64_h(state, _WG_REPEAT_START_NS))
   def int last_ns = int(load64_h(state, _WG_REPEAT_LAST_NS))
   def int first_fire_ns = start_ns + max(0, delay_ms) * 1000000
   if now_ns < first_fire_ns { return 0 }
   def int interval_ns = max(1, 1000000000 / int(rate))
   mut int fire_ns = max(first_fire_ns, last_ns + interval_ns)
   def scancode = load64_h(state, _WG_REPEAT_SCANCODE)
   def mods = _get_xkb_mods(state)
   def ev_data = {
      "key": from_int(repeat_key),
      "scancode": int(scancode),
      "action": ACTION_REPEAT,
      "mod": mods,
      "mods": mods
   }
   ;; Preserve repeat timing during normal polling, but discard old backlog
   ;; after a stall instead of flooding the event queue.
   mut int emitted = 0
   while fire_ns <= now_ns && emitted < 4 {
      _push_event(win, EVENT_KEY_PRESSED, ev_data)
      ;; Held printable keys repeat their text as well as the key event; the
      ;; editor inserts from KEY_CHAR, so a repeat without it typed nothing.
      def int repeat_cp = int(load64_h(state, _WG_REPEAT_CHAR))
      if repeat_cp > 0 {
         mut char_data = dict(8)
         char_data = char_data.set("char", repeat_cp)
         char_data = char_data.set("mod", mods)
         char_data = char_data.set("mods", mods)
         _push_event(win, EVENT_KEY_CHAR, char_data)
      }
      store64_h(state, fire_ns, _WG_REPEAT_LAST_NS)
      fire_ns += interval_ns
      emitted += 1
   }
   if fire_ns <= now_ns { store64_h(state, now_ns, _WG_REPEAT_LAST_NS) }
}

fn poll_window_events(any win, int max_events=64) list {
   "Drains pending events for the given window from the shared backend queue."
   if !win || !is_dict(win) { return [win, []] }
   win = poll_joystick_events(win)
   win = _apply_shell_state(win)
   def handle = win.get("handle", 0)
   def globals = win.get("globals", 0)
   def state = globals ? globals.get("listener_state", 0) : 0
   if state {
      _data_device_poll_drop(state)
      _pointer_flush_frame(state)
      _synthesize_key_repeat(win, state)
   }
   ;; A protocol error is fatal to the connection: every later request is
   ;; dropped, so end the app instead of spinning on failed frames.
   if globals && !_display_fatal {
      def fatal_display = globals.get("display", globals.get("handle", 0))
      if fatal_display && wl_display_get_error(fatal_display) != 0 {
         _display_fatal = true
         print("[wayland] compositor closed the connection after a protocol error")
         _push_event(win, EVENT_QUIT, 0)
      }
   }
   mut list out = []
   mut list remaining = []
   mut int i = 0
   def int n = len(_pending_events)
   _dbgu("poll_window_events: queued=" + to_str(n) + " handle=" + to_str(handle))
   mut count = 0
   while i < n {
      def ev = _pending_events[i]
      def ev_win = ui_event.event_window(ev)
      def match_win = (is_int(ev_win) && int(ev_win) == int(handle)) || (ev_win == win) || (is_dict(ev_win) && int(ev_win.get("handle", 0)) == int(handle))
      if match_win && count < max_events {
         out = out.append(ev)
         count += 1
      } else {
         remaining = remaining.append(ev)
      }
      i += 1
   }
   _pending_events = remaining
   def latest_win = dict_get(_windows, int(handle), win)
   _dbgu("poll_window_events: " + to_str(count) + " events dispatched, " + to_str(remaining.len) + " still pending")
   _dbgu("poll_window_events: output=" + to_str(len(out)))
   return [latest_win, out]
}

fn _keyboard_handle_modifiers(ptr data, ptr keyboard, u32 serial, u32 mods_depres, u32 mods_latched, u32 mods_locked, u32 group) any {
   if !data { return 0 }
   def depressed = from_int(mods_depres)
   def latched = from_int(mods_latched)
   def locked = from_int(mods_locked)
   def layout_group = from_int(group)
   store64_h(data, depressed, _WG_KEYBOARD_MODS)
   def state = load64(data, _WG_XKB_STATE)
   if state { xkb_state_update_mask(state, depressed, latched, locked, 0, 0, layout_group) }
}

fn _keyboard_handle_repeat_info(ptr data, ptr keyboard, i32 rate, i32 delay) any {
   if !data { return 0 }
   store64_h(data, from_int(rate), _WG_REPEAT_RATE)
   store64_h(data, from_int(delay), _WG_REPEAT_DELAY)
}

fn _install_keyboard_listener(any state) bool {
   if !state { return false }
   def keyboard = load64_h(state, _WG_KEYBOARD)
   if !keyboard || load64_h(state, _WG_KEYBOARD_LISTENER) { return true }
   def listener = zalloc(48)
   if !listener { return false }
   store64_h(listener, _keyboard_handle_keymap, 0)
   store64_h(listener, _keyboard_handle_enter, 8)
   store64_h(listener, _keyboard_handle_leave, 16)
   store64_h(listener, _keyboard_handle_key, 24)
   store64_h(listener, _keyboard_handle_modifiers, 32)
   store64_h(listener, _keyboard_handle_repeat_info, 40)
   if wl_proxy_add_listener(keyboard, listener, state) != 0 {
      free(listener)
      return false
   }
   store64_h(state, listener, _WG_KEYBOARD_LISTENER)
   true
}

fn _seat_handle_capabilities(ptr data, ptr seat, u32 capabilities) any {
   if !data { return 0 }
   def caps = from_int(capabilities)
   store64_h(data, caps, _WG_SEAT_CAPS)
   if !band(caps, WL_SEAT_CAPABILITY_POINTER) {
      store64_h(data,0,_WG_DRAG_PRESS_SURFACE)
      store64_h(data,0,_WG_DRAG_PRESS_SERIAL)
      if !band(caps,WL_SEAT_CAPABILITY_KEYBOARD) {
         store64_h(data,0,_WG_SELECTION_SURFACE)
         store64_h(data,0,_WG_SELECTION_SERIAL)
      }
      def pointer = load64_h(data, _WG_POINTER)
      if pointer {
         if get_proxy_version(pointer)>=3 { _=wl_proxy_marshal_flags_void(pointer,1,0,int(get_proxy_version(pointer)),1) }
         else { destroy_proxy(pointer) }
         store64_h(data, 0, _WG_POINTER)
         def listener=load64_h(data,_WG_POINTER_LISTENER)
         if listener { free(listener) }
         store64_h(data,0,_WG_POINTER_LISTENER)
         store64_h(data,0,_WG_POINTER_FOCUS)
         _pointer_reset_frame(data)
      }
   }
   if !band(caps, WL_SEAT_CAPABILITY_TOUCH) {
      def touch = load64_h(data, _WG_TOUCH)
      if touch {
         _touch_handle_cancel(data, touch)
         def listener = load64_h(data, _WG_TOUCH_LISTENER)
         destroy_proxy(touch)
         if listener { free(listener) }
         store64_h(data, 0, _WG_TOUCH)
         store64_h(data, 0, _WG_TOUCH_LISTENER)
      }
   }
   if !band(caps, WL_SEAT_CAPABILITY_KEYBOARD) {
      if load64_h(data,_WG_KEYBOARD_FOCUS)==load64_h(data,_WG_SELECTION_SURFACE) {
         store64_h(data,0,_WG_SELECTION_SURFACE)
         store64_h(data,0,_WG_SELECTION_SERIAL)
      }
      store64_h(data,0,_WG_KEYBOARD_FOCUS)
      def keyboard = load64_h(data, _WG_KEYBOARD)
      if keyboard {
         if get_proxy_version(keyboard)>=3 { _=wl_proxy_marshal_flags_void(keyboard,0,0,int(get_proxy_version(keyboard)),1) }
         else { destroy_proxy(keyboard) }
         store64_h(data, 0, _WG_KEYBOARD)
         def listener=load64_h(data,_WG_KEYBOARD_LISTENER)
         if listener { free(listener) }
         store64_h(data,0,_WG_KEYBOARD_LISTENER)
         store64_h(data,0,_WG_REPEAT_KEY)
      }
   }
   _ensure_seat_objects(data)
}

fn _seat_handle_name(ptr data, ptr seat, ptr name) any {
   if !data { return 0 }
   def old = load64_h(data, _WG_SEAT_NAME)
   if old { free(old) }
   if name { store64_h(data, strdup(name), _WG_SEAT_NAME) } else { store64_h(data, 0, _WG_SEAT_NAME) }
}

fn _install_seat_listener(any state) bool {
   if !state { return false }
   def seat = load64_h(state, _WG_SEAT)
   if !seat { return false }
   if load64_h(state, _WG_SEAT_LISTENER) { return true }
   def listener = zalloc(16)
   if !listener { return false }
   store64_h(listener, _seat_handle_capabilities, 0)
   store64_h(listener, _seat_handle_name, 8)
   if wl_proxy_add_listener(seat, listener, state) != 0 {
      free(listener)
      return false
   }
   store64_h(state, listener, _WG_SEAT_LISTENER)
   true
}

fn _xdg_wm_base_handle_ping(ptr data, ptr wm_base, u32 serial) any {
   if !wm_base { return 0 }
   _wl_proxy_marshal_u(wm_base, XDG_WM_BASE_PONG, int(from_int(serial)))
}

fn _install_wm_base_listener(any state) bool {
   if !state { return false }
   def wm_base = load64_h(state, _WG_WM_BASE)
   if !wm_base { return false }
   if load64_h(state, _WG_WM_BASE_LISTENER) { return true }
   def listener = zalloc(8)
   if !listener { return false }
   store64_h(listener, _xdg_wm_base_handle_ping, 0)
   if wl_proxy_add_listener(wm_base, listener, state) != 0 {
      free(listener)
      return false
   }
   store64_h(state, listener, _WG_WM_BASE_LISTENER)
   true
}

fn _bind_registry_iface_once(
   any data,
   any registry,
   str iface,
   str want_iface,
   int global_name,
   int global_version,
   any symbol,
   int slot_off,
   int ver_off=-1,
   int max_supported=1,
) bool {
   if !str._str_eq(iface, want_iface) ||
   load64_h(data, slot_off) != 0 || !symbol { return false }
   def bind_ver = _bind_version(global_version, max_supported)
   def proxy = _wl_registry_bind(registry, global_name, symbol, bind_ver)
   if proxy {
      store64_h(data, proxy, slot_off)
      if ver_off >= 0 { store64_h(data, bind_ver, ver_off) }
   }
   true
}

fn _registry_handle_global(ptr data, ptr registry, u32 name, ptr iface_cstr, u32 version) any {
   if !data || !registry || !iface_cstr { return 0 }
   def iface = str.cstr_to_str(iface_cstr)
   def global_name = from_int(name)
   def global_version = from_int(version)
   _dbgu("registry global name=" + to_str(global_name) + " iface=" + iface + " version=" + to_str(global_version))
   if _bind_registry_iface_once(
      data, registry, iface, "wl_compositor",
      global_name, global_version, _interface_symbol("wl_compositor_interface"),
      _WG_COMPOSITOR, _WG_COMPOSITOR_VER, 4,
   ){ return 0 }
   if _bind_registry_iface_once(
      data, registry, iface, "wl_subcompositor",
      global_name, global_version, _interface_symbol("wl_subcompositor_interface"),
      _WG_SUBCOMPOSITOR, _WG_SUBCOMPOSITOR_VER, 1,
   ){ return 0 }
   if _bind_registry_iface_once(
      data, registry, iface, "wl_shm",
      global_name, global_version, _interface_symbol("wl_shm_interface"),
      _WG_SHM, _WG_SHM_VER, 1,
   ){ return 0 }
   if _bind_registry_iface_once(
      data, registry, iface, "wl_seat",
      global_name, global_version, _interface_symbol("wl_seat_interface"),
      _WG_SEAT, _WG_SEAT_VER, 5,
   ){
      _install_seat_listener(data)
      return 0
   }
   if _bind_registry_iface_once(
      data, registry, iface, "wl_data_device_manager",
      global_name, global_version, _interface_symbol("wl_data_device_manager_interface"),
      _WG_DATA_DEVICE_MANAGER, _WG_DATA_DEVICE_MANAGER_VER, 3,
   ){
      _ensure_seat_objects(data)
      return 0
   }
   if str._str_eq(iface, "xdg_activation_v1") && load64_h(data, _WG_ACTIVATION) == 0 {
      _init_activation_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "xdg_activation_v1",
         global_name, global_version, _xdg_activation_interface,
         _WG_ACTIVATION, -1, 1,
      )
      return 0
   }
   if str._str_eq(iface, "wl_output") {
      def sym = _interface_symbol("wl_output_interface")
      if !sym || global_version < 2 { return 0 }
      def bind_ver = _bind_version(global_version, 4)
      def proxy = _wl_registry_bind(registry, global_name, sym, bind_ver)
      if !proxy { return 0 }
      def out_state = _new_output_state(proxy, global_name)
      if !out_state {
         destroy_proxy(proxy)
         return 0
      }
      if !_install_output_listener(out_state) ||
      !_append_output_state(data, out_state){
         _destroy_output_state(out_state)
      }
      return 0
   }
   if str._str_eq(iface, "xdg_wm_base") && load64_h(data, _WG_WM_BASE) == 0 {
      _init_xdg_interfaces()
      if _bind_registry_iface_once(
         data, registry, iface, "xdg_wm_base",
         global_name, global_version, _xdg_wm_base_interface,
         _WG_WM_BASE, _WG_WM_BASE_VER, 1,
      ){ _install_wm_base_listener(data) }
      return 0
   }
   if str._str_eq(iface, "zwp_relative_pointer_manager_v1") && load64_h(data, _WG_RELATIVE_POINTER_MANAGER) == 0 {
      _init_unstable_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "zwp_relative_pointer_manager_v1",
         global_name, global_version, _wp_relative_pointer_manager_interface,
         _WG_RELATIVE_POINTER_MANAGER, _WG_RELATIVE_POINTER_MANAGER_VER, 1,
      )
      return 0
   }
   if str._str_eq(iface, "zwp_pointer_constraints_v1") && load64_h(data, _WG_POINTER_CONSTRAINTS) == 0 {
      _init_unstable_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "zwp_pointer_constraints_v1",
         global_name, global_version, _wp_pointer_constraints_interface,
         _WG_POINTER_CONSTRAINTS, _WG_POINTER_CONSTRAINTS_VER, 1,
      )
      return 0
   }
   if str._str_eq(iface, "zxdg_decoration_manager_v1") && load64_h(data, _WG_DECORATION_MANAGER) == 0 {
      _init_unstable_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "zxdg_decoration_manager_v1",
         global_name, global_version, _wp_decoration_manager_interface,
         _WG_DECORATION_MANAGER, _WG_DECORATION_MANAGER_VER, 1,
      )
      return 0
   }
   if str._str_eq(iface, "zwp_text_input_manager_v3") && load64_h(data, _WG_TEXT_INPUT_MANAGER) == 0 {
      _init_unstable_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "zwp_text_input_manager_v3",
         global_name, global_version, _wp_text_input_manager_interface,
         _WG_TEXT_INPUT_MANAGER, -1, 1,
      )
      return 0
   }
   if str._str_eq(iface, "wp_viewporter") && load64_h(data, _WG_VIEWPORTER) == 0 {
      _init_unstable_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "wp_viewporter",
         global_name, global_version, _wp_viewporter_interface,
         _WG_VIEWPORTER, -1, 1,
      )
      return 0
   }
   if str._str_eq(iface, "wp_fractional_scale_manager_v1") && load64_h(data, _WG_FRACTIONAL_SCALE_MANAGER) == 0 {
      _init_unstable_interfaces()
      _bind_registry_iface_once(
         data, registry, iface, "wp_fractional_scale_manager_v1",
         global_name, global_version, _wp_fractional_scale_manager_interface,
         _WG_FRACTIONAL_SCALE_MANAGER, -1, 1,
      )
      return 0
   }
}

fn _registry_handle_global_remove(ptr data, ptr registry, u32 name) any {
   if !data { return 0 }
   def index = _find_output_index_by_global_name(data, from_int(name))
   if index >= 0 { _remove_output_state(data, index) }
}

fn bootstrap_globals(any display) any {
   "Bootstrap core Wayland globals from the registry."
   _dbg("bootstrap_globals: display=" + str.to_hex(display))
   if !display { _dbg("bootstrap_globals: no display") return false }
   def registry = get_registry(display)
   if !registry { _dbg("bootstrap_globals: no registry") return false }
   def state = zalloc(_WG_SIZE)
   if !state {
      _dbg("bootstrap_globals: calloc failed")
      destroy_registry(registry)
      return false
   }
   store64_h(state, -1, _WG_DND_READ_FD)
   def listener = zalloc(16)
   if !listener {
      free(state)
      destroy_registry(registry)
      return false
   }
   store64_h(state, display, _WG_DISPLAY)
   store64_h(listener, _registry_handle_global, 0)
   store64_h(listener, _registry_handle_global_remove, 8)
   if _wl_registry_add_listener(registry, listener, state) != 0 {
      free(listener, state)
      destroy_registry(registry)
      return false
   }
   def rr1, rr2 = roundtrip(display), roundtrip(display)
   mut out = dict(8)
   out = out.set("handle", display)
   out = out.set("registry", registry)
   out = out.set("listener", listener)
   out = out.set("listener_state", state)
   out = out.set("roundtrip_1", rr1)
   out = out.set("roundtrip_2", rr2)
   out = out.set("compositor", load64_h(state, _WG_COMPOSITOR))
   out = out.set("subcompositor", load64_h(state, _WG_SUBCOMPOSITOR))
   out = out.set("shm", load64_h(state, _WG_SHM))
   out = out.set("seat", load64_h(state, _WG_SEAT))
   out = out.set("pointer", load64_h(state, _WG_POINTER))
   out = out.set("keyboard", load64_h(state, _WG_KEYBOARD))
   out = out.set("data_device", load64_h(state, _WG_DATA_DEVICE))
   out = out.set("data_device_manager", load64_h(state, _WG_DATA_DEVICE_MANAGER))
   out = out.set("seat_caps", load64_h(state, _WG_SEAT_CAPS))
   out = out.set("seat_name_ptr", load64_h(state, _WG_SEAT_NAME))
   out = out.set("seat_name", to_str(load64_h(state, _WG_SEAT_NAME)))
   out = out.set("seat_listener", load64_h(state, _WG_SEAT_LISTENER))
   out = out.set("output_count", load64_h(state, _WG_OUTPUT_COUNT))
   mut outputs = []
   mut oi = 0
   while oi < _output_count(state) {
      outputs = outputs.append(_output_state_to_dict(_output_at(state, oi)))
      oi += 1
   }
   out = out.set("outputs", outputs)
   out = out.set("wm_base", load64_h(state, _WG_WM_BASE))
   out = out.set("wm_base_version", load64_h(state, _WG_WM_BASE_VER))
   out = out.set("wm_base_listener", load64_h(state, _WG_WM_BASE_LISTENER))
   out = out.set("compositor_version", load64_h(state, _WG_COMPOSITOR_VER))
   out = out.set("subcompositor_version", load64_h(state, _WG_SUBCOMPOSITOR_VER))
   out = out.set("shm_version", load64_h(state, _WG_SHM_VER))
   out = out.set("seat_version", load64_h(state, _WG_SEAT_VER))
   out = out.set("data_device_manager_version", load64_h(state, _WG_DATA_DEVICE_MANAGER_VER))
   out = out.set("relative_pointer_manager", load64_h(state, _WG_RELATIVE_POINTER_MANAGER))
   out = out.set("pointer_constraints", load64_h(state, _WG_POINTER_CONSTRAINTS))
   out = out.set("decoration_manager", load64_h(state, _WG_DECORATION_MANAGER))
   out = out.set("activation", load64_h(state, _WG_ACTIVATION))
   out
}

fn destroy_globals(any globals) bool {
   "Destroys the bootstrapped Wayland globals tracked by `bootstrap_globals`."
   if !globals || !is_dict(globals) { return false }
   ;; Seat objects may disappear and be recreated after bootstrap. The
   ;; listener state owns the live proxies, not the initial globals snapshot.
   def state = globals.get("listener_state", 0)
   def pointer = state ? load64_h(state,_WG_POINTER) : globals.get("pointer",0)
   def keyboard = state ? load64_h(state,_WG_KEYBOARD) : globals.get("keyboard",0)
   def device = state ? load64_h(state,_WG_DATA_DEVICE) : globals.get("data_device",0)
   def ddm = globals.get("data_device_manager", 0)
   def seat = globals.get("seat", 0)
   def shm = globals.get("shm", 0)
   def sub = globals.get("subcompositor", 0)
   def comp = globals.get("compositor", 0)
   def wm_base = globals.get("wm_base", 0)
   def activation = state ? load64_h(state, _WG_ACTIVATION) : globals.get("activation", 0)
   def rel_ptr_mgr = globals.get("relative_pointer_manager", 0)
   def ptr_constraints = globals.get("pointer_constraints", 0)
   def registry = globals.get("registry", 0)
   def seat_name = state ? load64_h(state,_WG_SEAT_NAME) : globals.get("seat_name_ptr",0)
   def listener = globals.get("listener", 0)
   def seat_listener = globals.get("seat_listener", 0)
   def wm_base_listener = globals.get("wm_base_listener", 0)
   if state {
      while _output_count(state) > 0 { _remove_output_state(state, _output_count(state) - 1) }
      def out_arr = load64_h(state, _WG_OUTPUTS)
      if out_arr { free(out_arr) }
      def xkb_state = load64(state, _WG_XKB_STATE)
      def xkb_keymap = load64(state, _WG_XKB_KEYMAP)
      def xkb_ctx = load64(state, _WG_XKB_CONTEXT)
      if xkb_state { xkb_state_unref(xkb_state) }
      if xkb_keymap { xkb_keymap_unref(xkb_keymap) }
      if xkb_ctx { xkb_context_unref(xkb_ctx) }
      def dd_listener = load64_h(state, _WG_DATA_DEVICE_LISTENER)
      if dd_listener { free(dd_listener) }
      def clip_offer = load64_h(state, _WG_CLIPBOARD_OFFER)
      if clip_offer { destroy_proxy(clip_offer) }
      def read_offer=load64_h(state,_WG_DND_READ_OFFER)
      def drag_offer=load64_h(state,_WG_DND_OFFER)
      if read_offer && read_offer!=clip_offer { destroy_proxy(read_offer) }
      if drag_offer && drag_offer!=read_offer && drag_offer!=clip_offer { destroy_proxy(drag_offer) }
      def read_buffer=load64_h(state,_WG_DND_READ_BUFFER)
      if read_buffer {
         wl_close_fd(int(load64_h(state,_WG_DND_READ_FD)))
         free(read_buffer)
      }
   }
   if _clipboard_source { _destroy_data_source(_clipboard_source) _clipboard_source = 0 }
   if _drag_source { _destroy_data_source(_drag_source) _drag_source=0 }
   _clipboard_text=""
   _clipboard_uris=""
   _clipboard_gnome=""
   _drag_text=""
   _drag_surface=0
   _drag_button=-1
   _selection_mimes=dict(8)
   _file_offer_mimes=dict(8)
   _html_offers=dict(8)
   if _cursor_theme { wl_cursor_theme_destroy(_cursor_theme) _cursor_theme = 0 }
   if _cursor_surface { destroy_proxy(_cursor_surface) _cursor_surface = 0 }
   if device { destroy_proxy(device) }
   if keyboard { destroy_proxy(keyboard) }
   if pointer { destroy_proxy(pointer) }
   if state {
      def pl=load64_h(state,_WG_POINTER_LISTENER), kl=load64_h(state,_WG_KEYBOARD_LISTENER)
      if pl { free(pl) }
      if kl { free(kl) }
   }
   if wm_base { destroy_proxy(wm_base) }
   if activation { destroy_proxy(activation) }
   if rel_ptr_mgr { destroy_proxy(rel_ptr_mgr) }
   if ptr_constraints { destroy_proxy(ptr_constraints) }
   if ddm { destroy_proxy(ddm) }
   if seat { destroy_proxy(seat) }
   if shm { destroy_proxy(shm) }
   if sub { destroy_proxy(sub) }
   if comp { destroy_proxy(comp) }
   if registry { destroy_registry(registry) }
   if seat_name { free(seat_name) }
   if seat_listener { free(seat_listener) }
   if wm_base_listener { free(wm_base_listener) }
   if listener { free(listener) }
   if state { free(state) }
   true
}

fn wait_events(any display, int timeout_ms=-1) int {
   "Block until Wayland events arrive or timeout elapses."
   if !display { return -1 }
   def pending0 = dispatch_pending(display)
   if pending0 > 0 { return pending0 }
   mut attempts = 0
   while prepare_read(display) != 0 {
      if dispatch_pending(display) > 0 { return 1 }
      attempts += 1
      if timeout_ms == 0 && attempts >= 2 { return 0 }
      if attempts >= 64 { return 0 }
   }
   wl_display_flush(display)
   def fds = zalloc(8)
   if !fds {
      cancel_read(display)
      return -1
   }
   store32(fds, get_fd(display), 0)
   store16(fds, POLLIN, 4)
   store16(fds, 0, 6)
   def rc = wayland_poll(fds, 1, int(timeout_ms))
   free(fds)
   if rc <= 0 {
      cancel_read(display)
      return rc
   }
   def rr = read_events(display)
   if rr < 0 { return rr }
   dispatch_pending(display)
}

fn wait_events_queue(any display, any queue, int timeout_ms=-1) int {
   "Block on a specific Wayland event queue."
   if !display || !queue { return -1 }
   def pending0 = dispatch_queue_pending(display, queue)
   if pending0 > 0 { return pending0 }
   mut attempts = 0
   while prepare_read_queue(display, queue) != 0 {
      if dispatch_queue_pending(display, queue) > 0 { return 1 }
      attempts += 1
      if timeout_ms == 0 && attempts >= 2 { return 0 }
      if attempts >= 64 { return 0 }
   }
   wl_display_flush(display)
   def fds = zalloc(8)
   if !fds {
      cancel_read(display)
      return -1
   }
   store16(fds, get_fd(display), 0)
   store16(fds, POLLIN, 4)
   store16(fds, 0, 6)
   def rc = wayland_poll(fds, 1, int(timeout_ms))
   free(fds)
   if rc <= 0 {
      cancel_read(display)
      return rc
   }
   def rr = read_events(display)
   if rr < 0 { return rr }
   dispatch_queue_pending(display, queue)
}

fn probe_display(any name=0) bool {
   "Checks that a Wayland display can actually be opened."
   def display = connect_display(name)
   if !display { return false }
   wl_display_roundtrip(display)
   wl_display_disconnect(display)
   true
}

fn vulkan_supported() bool {
   "Returns true if the Wayland backend supports Vulkan."
   true
}

mut any _wayland_vk_ext_ptrs = nil
mut _wayland_vk_ext_surface = 0
mut _wayland_vk_ext_wayland = 0

fn vulkan_required_extensions() list {
   "Returns the Vulkan instance extensions required for a Wayland surface."
   if !_wayland_vk_ext_ptrs {
      _wayland_vk_ext_surface = cstr("VK_KHR_surface")
      _wayland_vk_ext_wayland = cstr("VK_KHR_wayland_surface")
      def arr = malloc(16)
      if !arr { return [0, 0] }
      store64_h(arr, _wayland_vk_ext_surface, 0)
      store64_h(arr, _wayland_vk_ext_wayland, 8)
      _wayland_vk_ext_ptrs = [2, arr]
   }
   _wayland_vk_ext_ptrs
}

fn vulkan_get_presentation_support(any device, int queuefamily, any display) bool {
   "Returns true when the queue family can present to Wayland."
   vk_get_physical_device_wayland_presentation_support_khr(device, queuefamily, display) != 0
}

fn create_surface(any instance, any win, any allocator, any surface_out) int {
   "Creates a Vulkan Wayland surface for the given backend window."
   if !is_dict(win) { return -1 }
   def globals = win.get("globals", _wayland_globals)
   def wl_display = globals.get("display", globals.get("handle", 0))
   def wl_surface = win.get("handle", 0)
   if !wl_display || !wl_surface { return -1 }
   def info = malloc(40)
   if !info { return -1 }
   memset(info, 0, 40)
   store32(info, VK_STRUCTURE_TYPE_WAYLAND_SURFACE_CREATE_INFO_KHR, 0)
   store32(info, 0, 16)
   store64_h(info, wl_display, 24)
   store64_h(info, wl_surface, 32)
   store32(surface_out, 0, 0)
   store32(surface_out, 0, 4)
   def res = vk_create_wayland_surface_khr(instance, info, allocator, surface_out)
   free(info)
   if res == 0 && load64(surface_out, 0) == 0 {
      if _is_debug() {
         _dbg_err(
            "create_surface: vkCreateWaylandSurfaceKHR returned success but surface handle is null",
         )
      }
      return -1
   }
   res
}

fn get_gamma_ramp(any monitor) bool {
   "Stub for Wayland gamma support(currently unsupported)."
   false
}

fn set_gamma_ramp(any monitor, any ramp) bool {
   "Stub for Wayland gamma support(currently unsupported)."
   false
}

fn get_monitors() list {
   "Returns list of Wayland output dictionaries as monitor handles."
   if !_wayland_globals { return [] }
   mut state = _wayland_globals
   if is_dict(state) { state = state.get("listener_state", 0) }
   if !state { return [] }
   def count = _output_count(state)
   mut out = []
   mut i = 0 while i < count {
      def out_state = _output_at(state, i)
      if out_state {
         def d = _output_state_to_dict(out_state)
         if d { out = out.append(d) }
      }
      i += 1
   }
   out
}

fn get_primary_monitor() any {
   "Returns the first available Wayland output as the primary monitor."
   def all = get_monitors()
   if all.len > 0 { return all.get(0) }
   0
}

comptime template _wl_monitor_get2(name, doc, k0, d0, k1, d1){
   fn name(any monitor) list {
      doc
      if !is_dict(monitor) { return [d0, d1] }
      [monitor.get(k0, d0), monitor.get(k1, d1)]
   }
}

comptime template _wl_monitor_get1(name, doc, key, defv, fallback){
   fn name(any monitor) any {
      doc
      if !is_dict(monitor) { return fallback }
      monitor.get(key, defv)
   }
}

comptime emit _wl_monitor_get2(get_monitor_pos,
   "Returns [x, y] of a Wayland output.",
   "x", 0, "y", 0)

fn get_monitor_workarea(any monitor) list {
   "Returns the logical output rectangle; wl_output does not expose reserved desktop work areas."
   if !is_dict(monitor) { return [0, 0, 0, 0] }
   def int scale = max(1, int(monitor.get("scale", 1)))
   def int w = int(monitor.get("mode_width", 0)), h = int(monitor.get("mode_height", 0))
   ;; Odd transform values are the quarter-turn rotations, including flipped variants.
   def bool swap = band(int(monitor.get("transform", 0)), 1) != 0
   def int logical_w = (swap ? h : w) / scale
   def int logical_h = (swap ? w : h) / scale
   [monitor.get("x", 0), monitor.get("y", 0), logical_w, logical_h]
}

comptime emit _wl_monitor_get2(get_monitor_physical_size,
   "Returns [width_mm, height_mm] of a Wayland output.",
   "width_mm", 0, "height_mm", 0)

fn get_monitor_content_scale(any monitor) list {
   "Returns [xscale, yscale] of a Wayland output."
   if !is_dict(monitor) { return [1.0, 1.0] }
   def scale = float(monitor.get("scale", 1))
   [scale, scale]
}

comptime emit _wl_monitor_get1(get_monitor_name,
   "Returns the human-readable name of a Wayland output.",
   "name", "", "")

fn get_video_mode(any monitor) any {
   "Returns current video mode(w, h, refresh) for a Wayland output."
   if !is_dict(monitor) { return 0 }
   def int w = int(monitor.get("mode_width", 0)), h = int(monitor.get("mode_height", 0))
   def int hz = int(monitor.get("refresh_rate", 0))
   ;; Canonical keys match the public window facade; retain historical aliases.
   return {"width": w, "height": h, "refresh_rate": hz, "w": w, "h": h, "refresh": hz}
}

fn get_video_modes(any monitor) list {
   "Wayland currently reports only the current/active mode."
   def cur = get_video_mode(monitor)
   if cur { return [cur] }
   []
}

fn set_input_mode(any win, int mode, int value) dict {
   "Updates the input mode for a Wayland window and applies it if possible."
   if !available() || !win || !is_dict(win) { return win }
   def handle = win.get("handle", 0)
   def current = dict_get(_windows, int(handle), 0)
   if is_dict(current) { win = current }
   mut next_win = win
   def previous = get_input_mode(win, mode)
   if mode == CURSOR {
      def globals = win.get("globals", 0)
      if !globals { return win }
      def surface = win.get("handle", 0)
      def state = globals.get("listener_state", 0)
      def pointer = state ? load64_h(state, _WG_POINTER) : 0
      if value == CURSOR_CAPTURED {
         if _wl_destroy_proxy_slot(next_win, "locked_pointer", "lock_listener", "lock_data") { next_win = next_win.set("locked_pointer", 0) }
         if _wl_destroy_proxy_slot(next_win, "relative_pointer", "rel_listener", "rel_data") { next_win = next_win.set("relative_pointer", 0) }
         def constraints = globals.get("pointer_constraints", 0)
         if constraints && pointer && !next_win.get("confined_pointer", 0) {
            _init_unstable_interfaces()
            def conf_listener = zalloc_or_panic(16, "wayland confined pointer listener")
            store64_h(conf_listener, _confined_pointer_handle_confined, 0)
            store64_h(conf_listener, _confined_pointer_handle_unconfined, 8)
            def conf_data = zalloc_or_panic(8, "wayland confined pointer state")
            store64_h(conf_data, surface, 0)
            def confined_ptr = wl_proxy_marshal_flags_lock_ptr(constraints,
               2,
               _wp_confined_pointer_interface,
               1,
               0,
               0,
               surface,
               pointer,
               0,
               2)
            if confined_ptr {
               wl_proxy_add_listener(confined_ptr, conf_listener, conf_data)
               next_win = next_win.set("confined_pointer", confined_ptr)
               next_win = next_win.set("conf_listener", conf_listener)
               next_win = next_win.set("conf_data", conf_data)
            }
         }
      } elif value == CURSOR_DISABLED {
         if _wl_destroy_proxy_slot(next_win, "confined_pointer", "conf_listener", "conf_data") { next_win = next_win.set("confined_pointer", 0) }
         def constraints = globals.get("pointer_constraints", 0)
         def rel_mgr = globals.get("relative_pointer_manager", 0)
         if constraints && rel_mgr && pointer {
            _init_unstable_interfaces()
            if !next_win.get("locked_pointer", 0) {
               def lock_listener = zalloc_or_panic(16, "wayland locked pointer listener")
               store64_h(lock_listener, _locked_pointer_handle_locked, 0)
               store64_h(lock_listener, _locked_pointer_handle_unlocked, 8)
               def lock_data = zalloc_or_panic(8, "wayland locked pointer state")
               store64_h(lock_data, surface, 0)
               def locked_ptr = wl_proxy_marshal_flags_lock_ptr(constraints,
                  1,
                  _wp_locked_pointer_interface,
                  1,
                  0,
                  0,
                  surface,
                  pointer,
                  0,
                  2)
               if locked_ptr {
                  wl_proxy_add_listener(locked_ptr, lock_listener, lock_data)
                  next_win = next_win.set("locked_pointer", locked_ptr)
                  next_win = next_win.set("lock_listener", lock_listener)
                  next_win = next_win.set("lock_data", lock_data)
               }
            }
            if !next_win.get("relative_pointer", 0) {
               def rel_listener = zalloc_or_panic(8, "wayland relative pointer listener")
               store64_h(rel_listener, _relative_pointer_handle_motion, 0)
               def rel_data = zalloc_or_panic(8, "wayland relative pointer state")
               store64_h(rel_data, surface, 0)
               def relative_ptr = wl_proxy_marshal_flags_rel_ptr(rel_mgr,
                  1,
                  _wp_relative_pointer_interface,
                  1,
                  0,
                  0,
                  pointer)
               if relative_ptr {
                  wl_proxy_add_listener(relative_ptr, rel_listener, rel_data)
                  next_win = next_win.set("relative_pointer", relative_ptr)
                  next_win = next_win.set("rel_listener", rel_listener)
                  next_win = next_win.set("rel_data", rel_data)
               }
            }
         }
      } else {
         if _wl_destroy_proxy_slot(win, "locked_pointer", "lock_listener", "lock_data") { next_win = next_win.set("locked_pointer", 0) }
         if _wl_destroy_proxy_slot(win, "confined_pointer", "conf_listener", "conf_data") { next_win = next_win.set("confined_pointer", 0) }
         if _wl_destroy_proxy_slot(win, "relative_pointer", "rel_listener", "rel_data") { next_win = next_win.set("relative_pointer", 0) }
      }
   }
   next_win = next_win.set("mode_" + mode, value)
   if handle { _windows = dict_set(_windows, int(handle), next_win) }
   if mode == CURSOR && previous != value { return _apply_window_cursor(next_win) }
   next_win
}

fn get_input_mode(any win, int mode) int {
   "Queries the current input mode for the given native Wayland window."
   if !win || !is_dict(win) { return 0 }
   win.get("mode_" + mode, mode == CURSOR ? CURSOR_NORMAL : 0)
}

fn get_key_scancode(any win, int key) int {
   "Wayland has no stable hardware scancode mapping; returns -1."
   return -1
}

fn wl_proxy_marshal_flags_full_set_cursor(any pointer, int serial, any surface, int x, int y) any {
   "Low-level cursor marshal helper for pointer enter/hidden-mode paths."
   if !pointer { return 0 }
   #linux {
      return _c_wl_pointer_set_cursor(pointer, _WP_SET_CURSOR, 0, wl_proxy_get_version(pointer), 0, serial, surface, x, y)
   }
   0
}

def _TI_ENABLE = 1
def _TI_DISABLE = 2
def _TI_SET_CURSOR_RECTANGLE = 6
def _TI_COMMIT = 7

;; zwp_text_input_v3 state, per window handle: events accumulate and apply
;; together on `done`, in the protocol's order (delete surrounding text,
;; insert the commit, then show the new preedit).
mut _ti_state = dict(8)

fn _ti_get(int handle) dict {
   def cur = dict_get(_ti_state, handle, 0)
   if is_dict(cur) { return cur }
   mut st = dict(16)
   st = st.set("preedit", "")
   st = st.set("preedit_cursor", -1)
   st = st.set("commit", "")
   st = st.set("before", 0)
   st = st.set("after", 0)
   st = st.set("shown_preedit", "")
   st = st.set("commits", 0)
   st = st.set("focused", false)
   st = st.set("wanted", false)
   st = st.set("rect", [0, 0, 1, 1])
   st
}

fn _ti_put(int handle, dict st) any {
   _ti_state = dict_set(_ti_state, handle, st)
}

fn _ti_cstr(ptr text) str {
   if !text { return "" }
   str.cstr_to_str(text)
}

fn _ti_push_chars(any win, str text) any {
   mut i = 0
   def n = text.len
   while i < n {
      def b0 = load8(text, i)
      mut cp = -1
      mut next = i + 1
      if b0 < 0x80 { cp = b0 } elif band(b0, 0xe0) == 0xc0 && i + 1 < n {
         cp = bor(bshl(band(b0, 0x1f), 6), band(load8(text, i + 1), 0x3f))
         next = i + 2
      } elif band(b0, 0xf0) == 0xe0 && i + 2 < n {
         cp = bor(bshl(band(b0, 0x0f), 12),
            bor(bshl(band(load8(text, i + 1), 0x3f), 6), band(load8(text, i + 2), 0x3f)))
         next = i + 3
      } elif band(b0, 0xf8) == 0xf0 && i + 3 < n {
         cp = bor(bshl(band(b0, 0x07), 18),
            bor(bshl(band(load8(text, i + 1), 0x3f), 12),
               bor(bshl(band(load8(text, i + 2), 0x3f), 6), band(load8(text, i + 3), 0x3f))))
         next = i + 4
      }
      if cp > 0 {
         mut char_data = dict(8)
         char_data = char_data.set("char", cp)
         char_data = char_data.set("mod", 0)
         char_data = char_data.set("mods", 0)
         char_data = char_data.set("ime", true)
         _push_event(win, EVENT_KEY_CHAR, char_data)
      }
      i = next
   }
}

fn _text_input_handle_commit(ptr data, ptr text_input, ptr text) any {
   if !data { return 0 }
   def handle = int(data)
   mut st = _ti_get(handle)
   st = st.set("commit", _ti_cstr(text))
   _ti_put(handle, st)
}

fn _text_input_handle_preedit(ptr data, ptr text_input, ptr text, i32 cursor_begin, i32 cursor_end) any {
   if !data { return 0 }
   def handle = int(data)
   mut st = _ti_get(handle)
   st = st.set("preedit", _ti_cstr(text))
   st = st.set("preedit_cursor", __box_i64(int(cursor_begin)))
   _ti_put(handle, st)
}

fn _text_input_handle_delete_surrounding(ptr data, ptr text_input, u32 before_length, u32 after_length) any {
   if !data { return 0 }
   def handle = int(data)
   mut st = _ti_get(handle)
   st = st.set("before", __box_i64(int(before_length)))
   st = st.set("after", __box_i64(int(after_length)))
   _ti_put(handle, st)
}

fn _text_input_handle_done(ptr data, ptr text_input, u32 serial) any {
   if !data { return 0 }
   def handle = int(data)
   def win = dict_get(_windows, handle, 0)
   mut st = _ti_get(handle)
   if is_dict(win) {
      def before = int(st.get("before", 0))
      def after = int(st.get("after", 0))
      if before > 0 || after > 0 {
         mut removal = dict(4)
         removal = removal.set("before", __box_i64(before))
         removal = removal.set("after", __box_i64(after))
         _push_event(win, EVENT_TEXT_DELETE_SURROUNDING, removal)
      }
      def commit = to_str(st.get("commit", ""))
      if commit.len > 0 { _ti_push_chars(win, commit) }
      def preedit = to_str(st.get("preedit", ""))
      if preedit != to_str(st.get("shown_preedit", "")) || commit.len > 0 {
         mut pre = dict(4)
         pre = pre.set("text", preedit)
         pre = pre.set("cursor", __box_i64(int(st.get("preedit_cursor", -1))))
         _push_event(win, EVENT_TEXT_PREEDIT, pre)
      }
      st = st.set("shown_preedit", preedit)
   }
   ;; Pending state is per `done`: an event that is not repeated is reset.
   st = st.set("preedit", "")
   st = st.set("preedit_cursor", -1)
   st = st.set("commit", "")
   st = st.set("before", 0)
   st = st.set("after", 0)
   _ti_put(handle, st)
}

fn _ti_send_state(any ti, dict st) any {
   if !ti { return 0 }
   def v = int(get_proxy_version(ti))
   if st.get("wanted", false) {
      wl_proxy_marshal_flags_ptr(ti, _TI_ENABLE, 0, v, 0, 0)
      def r = st.get("rect", [0, 0, 1, 1])
      wl_proxy_marshal_flags_cursor(ti, _TI_SET_CURSOR_RECTANGLE, 0, v, 0,
         int(r.get(0, 0)), int(r.get(1, 0)), int(r.get(2, 1)), int(r.get(3, 1)))
   } else {
      wl_proxy_marshal_flags_ptr(ti, _TI_DISABLE, 0, v, 0, 0)
   }
   wl_proxy_marshal_flags_void(ti, _TI_COMMIT, 0, v, 0)
}

fn _text_input_handle_enter(ptr data, ptr text_input, ptr surface) any {
   if !data { return 0 }
   def handle = int(data)
   mut st = _ti_get(handle)
   st = st.set("focused", true)
   _ti_put(handle, st)
   ;; Enabling only counts while the surface has text-input focus, so a
   ;; field focused earlier is re-announced on enter.
   if st.get("wanted", false) { _ti_send_state(text_input, st) }
}

fn _text_input_handle_leave(ptr data, ptr text_input, ptr surface) any {
   if !data { return 0 }
   def handle = int(data)
   mut st = _ti_get(handle)
   st = st.set("focused", false)
   def had = to_str(st.get("shown_preedit", ""))
   st = st.set("shown_preedit", "")
   _ti_put(handle, st)
   def win = dict_get(_windows, handle, 0)
   if had.len > 0 && is_dict(win) {
      mut pre = dict(4)
      pre = pre.set("text", "")
      pre = pre.set("cursor", -1)
      _push_event(win, EVENT_TEXT_PREEDIT, pre)
   }
}

fn _fractional_scale_handle_preferred_scale(ptr data, ptr fs_obj, u32 scale_120) any {
   if !data { return 0 }
   mut win = dict_get(_windows, int(data), 0)
   if !win || !is_dict(win) { return 0 }
   def scale = float(from_int(scale_120)) / 120.0
   win = win.set("fractional_pref", scale)
   _windows = dict_set(_windows, int(data), win)
   _refresh_window_scale(int(data))
}

fn _create_viewport(any state, any surface) any {
   def mgr = load64_h(state, _WG_VIEWPORTER)
   if !mgr { return 0 }
   _init_unstable_interfaces()
   if !_wp_viewport_interface { return 0 }
   wl_proxy_marshal_flags_ptr_obj(mgr, 1, _wp_viewport_interface, int(get_proxy_version(mgr)), 0, 0, surface)
}

fn _create_text_input(any state, any seat) any {
   def mgr = load64_h(state, _WG_TEXT_INPUT_MANAGER)
   if !mgr { return 0 }
   _init_unstable_interfaces()
   if !_wp_text_input_interface { return 0 }
   wl_proxy_marshal_flags_ptr_obj(mgr, 1, _wp_text_input_interface, int(get_proxy_version(mgr)), 0, 0, seat)
}

fn _create_fractional_scale(any state, any surface) any {
   def mgr = load64_h(state, _WG_FRACTIONAL_SCALE_MANAGER)
   if !mgr { return 0 }
   _init_unstable_interfaces()
   if !_wp_fractional_scale_interface { return 0 }
   wl_proxy_marshal_flags_ptr_obj(mgr, 1, _wp_fractional_scale_interface, int(get_proxy_version(mgr)), 0, 0, surface)
}

fn text_input_enable(any win, any rect=0) bool {
   "Enables zwp_text_input_v3(IME) for the window; rect [x, y, w, h] is the caret box in surface coordinates."
   if !win || !is_dict(win) { return false }
   def ti = win.get("text_input", 0)
   if !ti { return false }
   def handle = int(win.get("handle", 0))
   mut st = _ti_get(handle)
   def was = st.get("wanted", false)
   def old_rect = st.get("rect", [0, 0, 1, 1])
   st = st.set("wanted", true)
   if is_list(rect) && rect.len >= 4 {
      st = st.set("rect", [int(rect.get(0, 0)), int(rect.get(1, 0)),
            max(1, int(rect.get(2, 1))), max(1, int(rect.get(3, 1)))])
   }
   _ti_put(handle, st)
   ;; Re-send only on a change: each commit is a new state for the IME.
   if !was || to_str(old_rect) != to_str(st.get("rect")) { _ti_send_state(ti, st) }
   true
}

fn text_input_disable(any win) bool {
   "Disables zwp_text_input_v3(IME) for the window."
   if !win || !is_dict(win) { return false }
   def ti = win.get("text_input", 0)
   if !ti { return false }
   def handle = int(win.get("handle", 0))
   mut st = _ti_get(handle)
   if !st.get("wanted", false) { return true }
   st = st.set("wanted", false)
   _ti_put(handle, st)
   _ti_send_state(ti, st)
   true
}

fn text_input_state(any win) dict {
   "Returns the window's text-input state: wanted, focused, shown_preedit."
   if !win || !is_dict(win) { return dict(4) }
   _ti_get(int(win.get("handle", 0)))
}

fn get_window_content_scale(any win) list {
   "Returns [sx, sy] content scale for a Wayland window: the preferred fractional scale, else the largest integer scale of its outputs, else 1.0."
   if !win || !is_dict(win) { return [1.0, 1.0] }
   def handle = win.get("handle", 0)
   mut any current = 0
   if handle { current = dict_get(_windows, int(handle), 0) }
   if is_dict(current) { win = current }
   def scale = float(win.get("content_scale", 1.0))
   [scale, scale]
}

fn get_window_opacity(any win) f64 {
   "Wayland backend opacity querying is unsupported; returns 1.0."
   1.0
}

fn get_window_frame_size(any win) list {
   "Wayland cannot reliably expose frame extents; returns zero margins."
   [0, 0, 0, 0]
}

fn _activation_token_done(ptr data, ptr token, ptr token_str) any {
   if !data || !token_str { return 0 }
   mut i = 0
   while i < 255 {
      def c = load8(token_str, i)
      store8(data, c, i)
      if c == 0 { break }
      i += 1
   }
   store8(data, 0, i)
}

fn request_window_attention(any win) bool {
   "Asks the compositor to activate the window through xdg_activation_v1."
   if !win || !is_dict(win) { return false }
   def globals = win.get("globals", 0)
   def surface = win.get("handle", 0)
   if !globals || !surface { return false }
   def state = globals.get("listener_state", 0)
   def display = globals.get("handle", globals.get("display", 0))
   def activation = state ? load64_h(state, _WG_ACTIVATION) : 0
   if !activation || !display { return false }
   _init_activation_interfaces()
   def token = _wl_proxy_marshal_new_id0(activation, 1, _xdg_activation_token_interface)
   if !token { return false }
   def token_buf = zalloc(256)
   def listener = zalloc(8)
   if !token_buf || !listener {
      if token_buf { free(token_buf) }
      if listener { free(listener) }
      destroy_proxy(token)
      return false
   }
   store64_h(listener, _activation_token_done, 0)
   wl_proxy_add_listener(token, listener, token_buf)
   def app_id = to_str(win.get("app_id", "nytrix"))
   if app_id.len > 0 { _wl_proxy_marshal_str(token, 1, cstr(app_id)) }
   wl_proxy_marshal_flags_ptr(token, 2, 0, int(get_proxy_version(token)), 0, surface)
   _wl_proxy_marshal_void(token, 3)
   wl_display_roundtrip(display)
   def token_text = str.cstr_to_str(token_buf)
   mut activated = false
   if token_text.len > 0 {
      wl_proxy_marshal_flags_ptr_obj(
         activation, 2, 0, int(get_proxy_version(activation)), 0, cstr(token_text), surface,
      )
      wl_display_flush(display)
      activated = true
   }
   _wl_proxy_marshal_void(token, 4)
   destroy_proxy(token)
   free(listener, token_buf)
   activated
}

fn get_content_scale(any win) list {
   "Compatibility alias for `get_window_content_scale`."
   get_window_content_scale(win)
}

fn get_seat_capabilities(any win) dict {
   "Returns a dict with keys pointer/keyboard/touch indicating seat capabilities."
   if !win || !is_dict(win) { return dict(8) }
   def globals = win.get("globals", 0)
   if !globals { return dict(8) }
   def state = globals.get("listener_state", 0)
   def caps = state ? int(load64_h(state, _WG_SEAT_CAPS)) : 0
   return {
      "pointer": !!band(caps, WL_SEAT_CAPABILITY_POINTER),
      "keyboard": !!band(caps, WL_SEAT_CAPABILITY_KEYBOARD),
      "touch": !!band(caps, WL_SEAT_CAPABILITY_TOUCH)
   }
}

fn poll_joystick_events(any win) any {
   "Polls evdev joystick events and returns updated window. Requires linux_joystick module."
   if !win || !is_dict(win) { return win }
   #linux {
      linux_joystick.poll_joysticks()
   }
   win
}

fn get_wayland_monitor(any mon) any {
   "Returns the raw Wayland output handle from a monitor dict."
   mon.get("handle", 0)
}

#main {
   assert(get_backend_name() == "wayland", "wayland backend name")
   def ok = available()
   assert(ok == true || ok == false, "wayland availability boolean")
   assert(get_monitors() == [] && get_primary_monitor() == 0, "wayland monitor fallback")
   mut key_states = dict(4)
   key_states = key_states.set(KEY_A, true)
   def win = {
      "handle": 0,
      "w": 12,
      "h": 9,
      "mouse_x": 3,
      "mouse_y": 4,
      "mouse_button_0": 1,
      "key_states": key_states,
      "focused": true,
      "maximized": false,
      "content_scale": 1.5,
   }
   assert(get_size(win) == [12, 9] && get_cursor_pos(win) == [3.0, 4.0], "wayland cached geometry")
   assert(get_key_state(win, KEY_A) == 1 && get_mouse_button_state(win, 0) == 1, "wayland cached input")
   def event_win = {"handle": 12345}
   _push_event(event_win, EVENT_KEY_PRESSED, {"key": KEY_A})
   _push_event({"handle": 54321}, EVENT_KEY_RELEASED, {"key": KEY_A})
   def event_result = poll_window_events(event_win)
   def events = event_result.get(1, [])
   assert(events.len == 1 && ui_event.event_type(events.get(0)) == EVENT_KEY_PRESSED, "wayland dispatches events to their window")
   def other_result = poll_window_events({"handle": 54321})
   assert(other_result.get(1, []).len == 1, "wayland preserves events for other windows")
   assert(get_window_attrib(win, FOCUSED) == 1, "wayland focused attrib")
   assert(get_window_content_scale(win) == [1.5, 1.5] && get_window_opacity(win) == 1.0, "wayland window scale")
   assert(get_window_frame_size(win) == [0, 0, 0, 0] && !request_window_attention(win), "wayland frame fallback")
   def standard_cursor = create_standard_cursor(ARROW_CURSOR)
   def custom_cursor = create_cursor({"pixels": []}, 1, 2)
   assert(standard_cursor.get("shape", 0) == ARROW_CURSOR && custom_cursor.get("xhot", 0) == 1 && custom_cursor.get("yhot", 0) == 2, "wayland cursor records")
   assert(destroy_cursor(standard_cursor), "wayland destroy cursor")
   def cursor_mode_key = "mode_" + CURSOR
   mut mode_win = dict(4)
   mode_win = mode_win.set(cursor_mode_key, CURSOR_HIDDEN)
   assert(get_input_mode(mode_win, CURSOR) == CURSOR_HIDDEN, "wayland input mode")
   def monitor = {
      "handle": 123,
      "x": 5,
      "y": 7,
      "mode_width": 800,
      "mode_height": 600,
      "width_mm": 340,
      "height_mm": 190,
      "refresh_rate": 60,
      "scale": 2,
      "name": "probe-output",
   }
   assert(get_monitor_pos(monitor) == [5, 7] && get_monitor_workarea(monitor) == [5, 7, 400, 300], "wayland monitor geometry")
   assert(get_monitor_workarea(monitor.set("transform", 1)) == [5, 7, 300, 400], "rotated logical output")
   assert(get_monitor_physical_size(monitor) == [340, 190] && get_monitor_content_scale(monitor) == [2.0, 2.0], "wayland monitor scale")
   assert(get_monitor_name(monitor) == "probe-output" && get_video_mode(monitor).get("width", 0) == 800 && get_video_mode(monitor).get("refresh_rate", 0) == 60 && get_video_modes(monitor).len == 1, "wayland monitor mode")
   assert(get_wayland_monitor(monitor) == 123 && !get_gamma_ramp(monitor) && !set_gamma_ramp(monitor, 0), "wayland monitor handles")
   assert(create_surface(0, {"globals": {"handle": 0}, "handle": 0}, 0, 0) == -1, "wayland surface fallback")
   def test_surface = 0x7fff1234
   def stale_size = {"handle": test_surface, "w": 1280, "h": 720}
   def configured_size = stale_size.set("w", 579).set("h", 1056)
   def saved_windows = _windows
   def saved_events = _pending_events
   mut dict touch_test_win = {"handle": test_surface, "w": 320, "h": 240,
      "mouse_x": 0.0, "mouse_y": 0.0, "modifiers": 0,
      "touch_points": [], "touch_pointer_id": -1}
   _windows = dict_set(dict(1), int(test_surface), touch_test_win)
   _pending_events = []
   _touch_handle_down(1, 1, 0, 0, test_surface, 7, 2560, 5120)
   def touch_win_down = dict_get(_windows, int(test_surface), dict(0))
   assert(touch_count(touch_win_down) == 1 && touch_id(touch_win_down, 0) == 7 &&
      touch_pos(touch_win_down, 0) == [10.0, 20.0], "Wayland touch down tracks indexed contact")
   assert(_pending_events.len == 1 && ui_event.event_type(_pending_events.get(0)) == EVENT_TOUCH_BEGIN &&
      ui_event.event_data(_pending_events.get(0)).get("id", -1) == 7,
      "Wayland touch down emits a normalized touch event")
   _touch_handle_motion(1, 1, 1, 7, 3840, 6400)
   def touch_win_moved = dict_get(_windows, int(test_surface), dict(0))
   assert(touch_pos(touch_win_moved, 0) == [15.0, 25.0], "Wayland touch motion updates contact")
   _touch_handle_up(1, 1, 2, 1, 7)
   def touch_win_up = dict_get(_windows, int(test_surface), dict(0))
   assert(touch_count(touch_win_up) == 0 && !touch_active(touch_win_up, 0), "Wayland touch up removes contact")
   _pending_events = []
   _touch_handle_down(1, 1, 0, 0, test_surface, 8, 2560, 5120)
   _touch_handle_cancel(1, 1)
   def touch_win_cancel = dict_get(_windows, int(test_surface), dict(0))
   def cancel_event = _pending_events.get(_pending_events.len - 1, [])
   assert(touch_count(touch_win_cancel) == 0 && ui_event.event_type(cancel_event) == EVENT_TOUCH_CANCEL,
      "Wayland touch cancel emits cancellation and clears contact")
   _windows, _pending_events = saved_windows, saved_events
   def resize_state = zalloc(_WRS_SIZE)
   assert(resize_state, "Wayland configure state allocation")
   store64_h(resize_state, test_surface, _WRS_HANDLE)
   store64_h(resize_state, 579, _WRS_WIDTH)
   store64_h(resize_state, 1056, _WRS_HEIGHT)
   store64_h(resize_state, 2, _WRS_CONFIGURE)
   def staged_size = {"handle": test_surface, "w": 1280, "h": 720, "resize_state": resize_state}
   _windows = dict_set(dict(1), int(test_surface), configured_size)
   assert(get_size(stale_size) == [579, 1056], "wayland size reflects latest configure")
   _windows = dict_set(_windows, int(test_surface), staged_size)
   def applied_size = _apply_shell_state(staged_size)
   assert(applied_size.get("w", 0) == 579 && applied_size.get("h", 0) == 1056 &&
      get_size(staged_size) == [579, 1056], "Wayland configure state updates live geometry")
   free(resize_state)
   _windows = saved_windows
   _pending_events = saved_events
   print("✓ core.os.render.window.platform.linux.wayland self-test passed")
}
