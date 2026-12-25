/* Runtime macro aliases and platform-specific symbol definitions. */
#ifdef _WIN32
#ifdef rt_argc
#undef rt_argc
#endif

#ifdef rt_argv
#undef rt_argv
#endif
#endif

/* Most runtime entries use the tagged i64 ABI.  A typed entry may override
 * RT_DEF_F64 in the including compiler when its native ABI is known; the
 * ordinary dispatch-table consumers use the regular declaration. */
#ifndef RT_DEF_F64
#define RT_DEF_F64 RT_DEF
#endif

RT_DEF("__malloc", rt_malloc, 1, "fn __malloc(n)",
       "Allocates n bytes of memory on the heap.")
RT_DEF("__free", rt_free, 1, "fn __free(p)",
       "Frees memory previously allocated by rt_malloc.")
RT_DEF("__ptr_add", rt_ptr_add, 2, "fn __ptr_add(p, offset)",
       "Adds a byte offset to a raw pointer.")
RT_DEF("__ptr_sub", rt_ptr_sub, 2, "fn __ptr_sub(p, offset)",
       "Subtracts a byte offset from a raw pointer.")
RT_DEF("__malloc_raw", rt_malloc_raw, 1, "fn __malloc_raw(int n) ptr",
       "Allocates unmanaged raw bytes.")
RT_DEF("__calloc_raw", rt_calloc_raw, 1, "fn __calloc_raw(int n) ptr",
       "Allocates unmanaged zero-initialized raw bytes.")
RT_DEF("__free_raw", rt_free_raw, 1, "fn __free_raw(p)",
       "Frees unmanaged raw bytes.")
RT_DEF("__free_temp", rt_free_temp, 1, "fn __free_temp(p)",
       "Recycles a temporary BigInt or BigFloat object.")
RT_DEF("__free_temp_guard1", rt_free_temp_guard1, 2,
       "fn __free_temp_guard1(p, g0)",
       "Recycles a temporary BigInt/BigFloat unless aliased to g0.")
RT_DEF("__free_temp_guard2", rt_free_temp_guard2, 3,
       "fn __free_temp_guard2(p, g0, g1)",
       "Recycles a temporary BigInt/BigFloat unless aliased to g0 or g1.")
RT_DEF("__free_temp_guard3", rt_free_temp_guard3, 4,
       "fn __free_temp_guard3(p, g0, g1, g2)",
       "Recycles a temporary BigInt/BigFloat unless aliased to g0..g2.")
RT_DEF("__free_temp_loop", rt_free_temp_loop, 4,
       "fn __free_temp_loop(old_v, init_v, next_v, owned)",
       "Recycles an overwritten loop-carried BigInt/BigFloat accumulator.")
RT_DEF("__drop_owned", rt_drop_owned, 1, "fn __drop_owned(p)",
       "Drops an owned heap value if it is currently heap-backed.")
RT_DEF("__drop_owned_slot", rt_drop_owned_slot, 1, "fn __drop_owned_slot(slot)",
       "Drops the heap value currently stored in an owned stack slot.")
RT_DEF("__retain_owned", rt_retain_owned, 1, "fn __retain_owned(p)",
       "Retains an owned heap value in RC heap mode.")
RT_DEF("__release_owned", rt_release_owned, 1, "fn __release_owned(p)",
       "Releases an owned heap value in RC heap mode, freeing it when the "
       "count reaches zero.")
RT_DEF(
    "__rc_count", rt_rc_count, 1, "fn __rc_count(p)",
    "Returns the current RC count for a heap value, for tests and debugging.")
RT_DEF("__handle_valid", rt_handle_valid, 1, "fn __handle_valid(h)",
       "Returns 1 if the runtime handle points to a valid live "
       "object/buffer/dict, 0 otherwise.")
RT_DEF("__realloc", rt_realloc, 2, "fn __realloc(p, n)",
       "Reallocates memory to a new size.")
RT_DEF("__runtime_cleanup", rt_runtime_cleanup, 0, "fn __runtime_cleanup()",
       "Frees runtime-owned allocations and argument buffers at shutdown.")
RT_DEF("__pool_release", rt_pool_release, 0, "fn __pool_release()",
       "Releases thread-local allocation pools back to the OS.")

RT_DEF("__load8_idx", rt_load8_idx, 2, "fn __load8(p, i)",
       "Loads a single byte from memory address p + i.")
RT_DEF("__str_byte", rt_str_byte, 2, "fn __str_byte(s, i)",
       "Reads one UTF-8 byte from a string value at index i.")
RT_DEF("__str_repeat", rt_str_repeat, 2, "fn __str_repeat(s, n)",
       "Returns a string formed by repeating s n times.")
RT_DEF("__str_chr", rt_str_chr, 1, "fn __str_chr(code) str",
       "Returns the UTF-8 string for a Unicode code point.")
RT_DEF("__load16_idx", rt_load16_idx, 2, "fn __load16(p, i)",
       "Loads a 16-bit integer from memory address p + i.")
RT_DEF("__load32_idx", rt_load32_idx, 2, "fn __load32(p, i)",
       "Loads a 32-bit integer from memory address p + i.")
RT_DEF("__load32_h", rt_load32_h, 2, "fn __load32_h(p, i)",
       "Loads a 32-bit value and tags it for FFI compatibility.")
RT_DEF("__load64_idx", rt_load64_idx, 2, "fn __load64(p, i)",
       "Loads a 64-bit integer from memory address p + i.")
RT_DEF("__load64_tagged_idx", rt_load64_idx, 2, "fn __load64_tagged(p, i)",
       "Loads a 64-bit Ny value from p + i without changing its tagged "
       "representation.")
RT_DEF("__load64_h", rt_load64_h, 2, "fn __load64_h(p, i)",
       "Loads a 64-bit value and tags it for FFI compatibility.")

RT_DEF("__store8_idx", rt_store8_idx, 3, "fn __store8(p, i, v)",
       "Stores byte v at memory address p + i.")
RT_DEF("__store16_idx", rt_store16_idx, 3, "fn __store16(p, i, v)",
       "Stores 16-bit integer v at memory address p + i.")
RT_DEF("__store32_idx", rt_store32_idx, 3, "fn __store32(p, i, v)",
       "Stores 32-bit integer v at memory address p + i.")
RT_DEF("__store64_idx", rt_store64_idx, 3, "fn __store64(p, i, v)",
       "Stores 64-bit integer v at memory address p + i.")
RT_DEF("__store64_h", rt_store64_h, 3, "fn __store64_h(p, i, v)",
       "Untags integer v and stores it as a 64-bit handle/value.")

RT_DEF("__atomic_load64", rt_atomic_load64, 2, "fn __atomic_load64(p, i)",
       "Atomically loads a 64-bit Ny value from address p + i.")
RT_DEF("__atomic_store64", rt_atomic_store64, 3, "fn __atomic_store64(p, i, v)",
       "Atomically stores a 64-bit Ny value at address p + i.")
RT_DEF("__atomic_add64", rt_atomic_add64, 3, "fn __atomic_add64(p, i, delta)",
       "Atomically adds integer delta to the Ny integer slot at address p + i "
       "and returns the old value.")
RT_DEF("__atomic_sub64", rt_atomic_sub64, 3, "fn __atomic_sub64(p, i, delta)",
       "Atomically subtracts integer delta from the Ny integer slot at address "
       "p + i and returns the old value.")
RT_DEF("__atomic_exchange64", rt_atomic_exchange64, 3,
       "fn __atomic_exchange64(p, i, v)",
       "Atomically exchanges the 64-bit Ny value at address p + i and returns "
       "the old value.")
RT_DEF("__atomic_cas64", rt_atomic_cas64, 4,
       "fn __atomic_cas64(p, i, expected, desired)",
       "Atomically compares and swaps the 64-bit Ny value at address p + i.")

RT_DEF("__read_off", rt_read_off, 4, "fn __read_off(fd, p, n, i)",
       "Tagged ABI: reads n bytes from fd into address p + i and returns a "
       "tagged count/error.")
RT_DEF("__write_off", rt_write_off, 4, "fn __write_off(fd, p, n, i)",
       "Tagged ABI: writes n bytes from address p + i and returns a tagged "
       "count/error.")
RT_DEF("__read_off_raw", rt_read_off_raw, 4, "fn __read_off_raw(fd, p, n, i)",
       "Reads n raw-count bytes from fd into address p + i.")
RT_DEF("__write_off_raw", rt_write_off_raw, 4,
       "fn __write_off_raw(fd, p, n, i)",
       "Writes n raw-count bytes to fd from address p + i.")
RT_DEF("__read_fd_raw", rt_read_fd_raw, 3, "fn __read_fd_raw(fd, p, n)",
       "Reads n raw-count bytes from fd into p.")
RT_DEF("__write_fd_raw", rt_write_fd_raw, 3, "fn __write_fd_raw(fd, p, n)",
       "Writes n raw-count bytes from p to fd.")
RT_DEF("__save_tga_rgba", rt_save_tga_rgba, 5,
       "fn __save_tga_rgba(path, data, w, h, channels)",
       "Writes an uncompressed top-left 32-bit TGA from an RGBA/RGB/gray byte "
       "buffer.")
RT_DEF("__open", rt_open, 3, "fn __open(path, flags, mode)",
       "Portable open(2) wrapper.")
RT_DEF("__open_raw", rt_open_raw, 3, "fn __open_raw(path, flags, mode)",
       "Native raw open(2) wrapper.")
RT_DEF("__rename_raw", rt_rename_raw, 2, "fn __rename_raw(old_path, new_path)",
       "Native raw rename(2) wrapper.")
RT_DEF("__close", rt_close, 1, "fn __close(fd)", "Portable close(2) wrapper.")
RT_DEF("__close_raw", rt_close_raw, 1, "fn __close_raw(fd)",
       "Native raw close(2) wrapper.")
RT_DEF("__ioctl", rt_ioctl, 3, "fn __ioctl(fd, req, arg)",
       "Portable ioctl(2) wrapper.")
RT_DEF("__clock_gettime", rt_clock_gettime, 2, "fn __clock_gettime(clk, ts)",
       "Portable clock_gettime wrapper.")
RT_DEF("__nanosleep", rt_nanosleep, 1, "fn __nanosleep(ts)",
       "Portable nanosleep wrapper.")
RT_DEF("__time_seconds", rt_time_seconds, 0, "fn __time_seconds()",
       "Returns Unix seconds.")
RT_DEF("__time_milliseconds", rt_time_milliseconds, 0,
       "fn __time_milliseconds()", "Returns Unix milliseconds.")
RT_DEF("__ticks_ns", rt_ticks_ns, 0, "fn __ticks_ns()",
       "Returns monotonic nanoseconds.")
RT_DEF("__monotonic_ns_raw", rt_monotonic_ns_raw, 0,
       "fn __monotonic_ns_raw() int",
       "Raw untagged monotonic nanoseconds for benchmark timing.")
RT_DEF("__msleep_ms", rt_msleep_ms, 1, "fn __msleep_ms(ms)",
       "Sleeps for milliseconds.")
RT_DEF("__web_fetch", rt_web_fetch, 1, "fn __web_fetch(url)",
       "Fetches a browser URL through the web host bridge; native hosts return "
       "failure.")
RT_DEF("__web_present_rgba", rt_web_present_rgba, 3,
       "fn __web_present_rgba(pixels, width, height)",
       "Presents a packed RGBA framebuffer to the browser canvas; native hosts "
       "ignore it.")
RT_DEF("__web_clipboard_write", rt_web_clipboard_write, 1,
       "fn __web_clipboard_write(text)",
       "Writes browser clipboard text; native hosts return failure.")
RT_DEF("__web_clipboard_read", rt_web_clipboard_read, 0,
       "fn __web_clipboard_read()",
       "Reads browser clipboard text; native hosts return failure.")
RT_DEF("__websocket_open", rt_websocket_open, 1, "fn __websocket_open(url)",
       "Opens a browser WebSocket; native hosts return failure.")
RT_DEF("__websocket_state", rt_websocket_state, 1,
       "fn __websocket_state(handle)", "Returns browser WebSocket state.")
RT_DEF("__websocket_send", rt_websocket_send, 2,
       "fn __websocket_send(handle, text)",
       "Sends text over a browser WebSocket.")
RT_DEF("__websocket_receive", rt_websocket_receive, 1,
       "fn __websocket_receive(handle)",
       "Receives the next browser WebSocket message.")
RT_DEF("__websocket_close", rt_websocket_close, 1,
       "fn __websocket_close(handle)", "Closes a browser WebSocket.")
RT_DEF("__getpid", rt_getpid, 0, "fn __getpid()", "Portable getpid wrapper.")
RT_DEF("__getppid", rt_getppid, 0, "fn __getppid()",
       "Portable getppid wrapper.")
RT_DEF("__getuid", rt_getuid, 0, "fn __getuid()", "Portable getuid wrapper.")
RT_DEF("__getgid", rt_getgid, 0, "fn __getgid()", "Portable getgid wrapper.")
RT_DEF("__getcwd", rt_getcwd, 2, "fn __getcwd(buf, size)",
       "Portable getcwd wrapper.")
RT_DEF("__access", rt_access, 2, "fn __access(path, mode)",
       "Portable access wrapper.")
RT_DEF("__unlink", rt_unlink, 1, "fn __unlink(path)",
       "Portable unlink wrapper.")
RT_DEF("__rename", rt_rename, 2, "fn __rename(old_path, new_path)",
       "Portable rename wrapper.")
RT_DEF("__mkdir", rt_mkdir, 1, "fn __mkdir(path)", "Portable mkdir wrapper.")
RT_DEF("__rmdir", rt_rmdir, 1, "fn __rmdir(path)", "Portable rmdir wrapper.")
RT_DEF("__pipe", rt_pipe, 1, "fn __pipe(fds_ptr)", "Portable pipe wrapper.")
RT_DEF("__dup2", rt_dup2, 2, "fn __dup2(oldfd, newfd)",
       "Portable dup2 wrapper.")
RT_DEF("__fork", rt_fork, 0, "fn __fork()",
       "Portable fork wrapper (non-Windows).")
RT_DEF("__setsid", rt_setsid, 0, "fn __setsid()",
       "Portable setsid wrapper (non-Windows).")
RT_DEF("__openpty", rt_openpty, 1, "fn __openpty(fds_ptr)",
       "Portable openpty wrapper (non-Windows).")
RT_DEF("__wait4", rt_wait4, 3, "fn __wait4(pid, status_ptr, options)",
       "Portable wait4 wrapper (waitpid on non-Windows).")
RT_DEF("__spawn_wait", rt_spawn_wait, 2, "fn __spawn_wait(path, argv)",
       "Windows: spawn process and wait; returns exit code. Non-Windows: -1.")
RT_DEF("__spawn_pipe", rt_spawn_pipe, 3, "fn __spawn_pipe(path, argv, fds_ptr)",
       "Windows: spawn process with pipes; returns pid and fills fds_ptr.")
RT_DEF("__wait_process", rt_wait_process, 1, "fn __wait_process(pid)",
       "Windows: wait by pid and return exit code. Non-Windows: -1.")
RT_DEF("__exit", rt_exit, 1, "fn __exit(code)", "Portable exit wrapper.")
RT_DEF("__enable_vt", rt_enable_vt, 0, "fn __enable_vt()",
       "Enable VT escape processing on Windows.")
RT_DEF("__tty_raw", rt_tty_raw, 1, "fn __tty_raw(enable)",
       "Set stdin terminal raw mode when enable=1; restore cooked mode when 0.")
RT_DEF("__tty_sane_fd", rt_tty_sane_fd, 1, "fn __tty_sane_fd(fd)",
       "Set cooked/sane termios flags on the given fd when possible.")
RT_DEF("__tty_isatty", rt_tty_isatty, 1, "fn __tty_isatty(fd)",
       "Returns whether the file descriptor is an interactive terminal.")
RT_DEF("__tty_pending", rt_tty_pending, 0, "fn __tty_pending()",
       "Returns pending stdin byte count for tty input (0 when none).")
RT_DEF("__tty_size", rt_tty_size, 1, "fn __tty_size(out_ptr)",
       "Writes tty cols/rows (int32,int32) to out_ptr; returns 0 on success.")
RT_DEF("__terminal_size_raw", rt_terminal_size_raw, 0,
       "fn __terminal_size_raw()",
       "Returns terminal width and height as a raw native list.")
RT_DEF("__color_raw", rt_color_raw, 2, "fn __color_raw(text, color)",
       "Wraps raw native text with an ANSI foreground color.")
RT_DEF("__bytes_get_raw", rt_bytes_get_raw, 3,
       "fn __bytes_get_raw(buffer, index, fallback)",
       "Reads a bounded byte from a native bytes buffer.")
RT_DEF("__bytes_set_raw", rt_bytes_set_raw, 3,
       "fn __bytes_set_raw(buffer, index, value)",
       "Writes a bounded byte to a native bytes buffer.")
RT_DEF("__value_get_index_raw", rt_value_get_index_raw, 3,
       "fn __value_get_index_raw(value, index, fallback)",
       "Reads a dynamic sequence element using a raw native index.")
RT_DEF("__value_index_read_raw", rt_value_index_read_raw, 3,
       "fn __value_index_read_raw(value, index, fallback)",
       "Reads a dynamically typed value using strict source indexing.")
RT_DEF("__value_index_read_tagged", rt_value_index_read_tagged, 3,
       "fn __value_index_read_tagged(value, key, fallback)",
       "Reads a dynamically typed value using a tagged source index.")
RT_DEF("__args_raw", rt_args_raw, 0, "fn __args_raw()",
       "Returns argv as a raw native list.")
RT_DEF("__canvas", rt_canvas, 2, "fn __canvas(width, height)",
       "Creates an opaque native terminal canvas.")
RT_DEF("__canvas_clear", rt_canvas_clear, 1, "fn __canvas_clear(canvas)",
       "Clears an opaque terminal canvas.")
RT_DEF("__canvas_free", rt_canvas_free, 1, "fn __canvas_free(canvas)",
       "Releases an opaque terminal canvas.")
RT_DEF("__canvas_set", rt_canvas_set, 6,
       "fn __canvas_set(canvas, x, y, ch, color, bold)",
       "Updates an opaque native terminal canvas.")
RT_DEF("__canvas_print", rt_canvas_print, 6,
       "fn __canvas_print(canvas, x, y, text, color, bold)",
       "Writes UTF-8 text into an opaque native terminal canvas.")
RT_DEF("__canvas_refresh", rt_canvas_refresh, 1, "fn __canvas_refresh(canvas)",
       "Refreshes an opaque native canvas.")
RT_DEF("__sound_init", rt_sound_init, 1, "fn __sound_init(force_async) bool",
       "Reports unavailable native sound backend.")
RT_DEF("__sound_shutdown", rt_sound_shutdown, 0, "fn __sound_shutdown()",
       "Shuts down a browser sound backend.")
RT_DEF("__poll_key", rt_poll_key, 0, "fn __poll_key()",
       "Polls one key from the native terminal when input is interactive.")
RT_DEF("__file_exists", rt_file_exists, 1, "fn __file_exists(path) int",
       "Returns whether a native filesystem path exists.")
RT_DEF("__file_exists_raw", rt_file_exists_raw, 1,
       "fn __file_exists_raw(path) int",
       "Returns whether a native raw filesystem path exists.")
RT_DEF("__sound_backend_name", rt_sound_backend_name, 0,
       "fn __sound_backend_name()",
       "Returns the unavailable native sound backend name.")
RT_DEF("__sound_web_play", rt_sound_web_play, 1, "fn __sound_web_play(path)",
       "Browser Web Audio playback primitive; native reports unavailable.")
RT_DEF("__web_test_report_touch", rt_web_test_report_touch, 3,
       "fn __web_test_report_touch(count, x, y)",
       "Browser test hook for reporting observed touch state.")
RT_DEF("__web_test_report_gamepad", rt_web_test_report_gamepad, 3,
       "fn __web_test_report_gamepad(count, button_a, left_x)",
       "Browser test hook for reporting observed gamepad state.")
RT_DEF("__is_dir", rt_is_dir, 1, "fn __is_dir(path) int",
       "Portable directory check.")

RT_DEF("__dir_open", rt_dir_open, 1, "fn __dir_open(path) int",
       "Open directory handle.")
RT_DEF("__dir_read", rt_dir_read, 1, "fn __dir_read(handle)",
       "Read next directory entry.")
RT_DEF("__dir_close", rt_dir_close, 1, "fn __dir_close(handle) bool",
       "Close directory handle.")

RT_DEF("__inotify_init", rt_inotify_init, 1, "fn __inotify_init(flags)",
       "inotify_init1 or inotify_init wrapper for file watching.")
RT_DEF("__inotify_add_watch", rt_inotify_add_watch, 3,
       "fn __inotify_add_watch(fd, path, mask)",
       "Add inotify watch for path with mask.")
RT_DEF("__inotify_rm_watch", rt_inotify_rm_watch, 2,
       "fn __inotify_rm_watch(fd, wd)", "Remove inotify watch.")

RT_DEF("__kqueue", rt_kqueue, 0, "fn __kqueue()",
       "Create a kqueue (macOS/BSD) for file watching.")
RT_DEF("__kevent", rt_kevent, 7,
       "fn __kevent(kq, fd, filter, flags, fflags, data, udata)",
       "kevent call for registering/reading vnode events.")
RT_DEF("__kqueue_close", rt_kqueue_close, 1, "fn __kqueue_close(kq)",
       "Close kqueue fd.")
RT_DEF("__watch_open_vnode", rt_watch_open_vnode, 1,
       "fn __watch_open_vnode(path)",
       "Open a file/dir fd suitable for kqueue vnode watching (macOS).")

RT_DEF("__win32_find_first_change", rt_win32_find_first_change, 3,
       "fn __win32_find_first_change(path, watch_subtree, filter)",
       "Windows FindFirstChangeNotification.")
RT_DEF("__win32_find_next_change", rt_win32_find_next_change, 1,
       "fn __win32_find_next_change(handle)",
       "Windows FindNextChangeNotification.")
RT_DEF("__win32_find_close_change", rt_win32_find_close_change, 1,
       "fn __win32_find_close_change(handle)",
       "Windows FindCloseChangeNotification.")

RT_DEF("__bigfloat_is", rt_bigfloat_is, 1, "fn __bigfloat_is(v)",
       "Returns true when v is a native clean-room BigFloat.")
RT_DEF("__bigfloat_from_value", rt_bigfloat_from_value, 2,
       "fn __bigfloat_from_value(v, precision)",
       "Converts an int, float, BigInt, or BigFloat to native BigFloat.")
RT_DEF("__bigfloat_zero", rt_bigfloat_zero, 1, "fn __bigfloat_zero(precision)",
       "Creates native BigFloat zero at the requested binary precision.")
RT_DEF("__bigfloat_one", rt_bigfloat_one, 1, "fn __bigfloat_one(precision)",
       "Creates native BigFloat one at the requested binary precision.")
RT_DEF("__bigfloat_add", rt_bigfloat_add, 2, "fn __bigfloat_add(a, b)",
       "Adds native BigFloat values.")
RT_DEF("__bigfloat_sub", rt_bigfloat_sub, 2, "fn __bigfloat_sub(a, b)",
       "Subtracts native BigFloat values.")
RT_DEF("__bigfloat_mul", rt_bigfloat_mul, 2, "fn __bigfloat_mul(a, b)",
       "Multiplies native BigFloat values.")
RT_DEF("__bigfloat_div", rt_bigfloat_div, 2, "fn __bigfloat_div(a, b)",
       "Divides native BigFloat values.")
RT_DEF("__bigfloat_neg", rt_bigfloat_neg, 1, "fn __bigfloat_neg(a)",
       "Negates a native BigFloat.")
RT_DEF("__bigfloat_abs", rt_bigfloat_abs, 1, "fn __bigfloat_abs(a)",
       "Returns the absolute value of a native BigFloat.")
RT_DEF("__bigfloat_cmp", rt_bigfloat_cmp, 2, "fn __bigfloat_cmp(a, b)",
       "Compares native BigFloat values.")
RT_DEF("__bigfloat_precision", rt_bigfloat_precision, 1,
       "fn __bigfloat_precision(a)", "Returns a BigFloat binary precision.")
RT_DEF("__bigfloat_to_f64", rt_bigfloat_to_f64, 1, "fn __bigfloat_to_f64(a)",
       "Converts native BigFloat to approximate f64.")
RT_DEF("__bigfloat_sqrt", rt_bigfloat_sqrt, 1, "fn __bigfloat_sqrt(a)",
       "Computes a native arbitrary-precision square root.")
RT_DEF("__bigfloat_pow_int", rt_bigfloat_pow_int, 2,
       "fn __bigfloat_pow_int(a, exponent)",
       "Raises a native BigFloat to an integer exponent.")
RT_DEF("__bigfloat_to_str", rt_bigfloat_to_str, 1, "fn __bigfloat_to_str(a)",
       "Formats a native BigFloat.")
RT_DEF("__bigint_add", rt_bigint_add, 2, "fn __bigint_add(a, b)",
       "Adds two BigInt values using the runtime bigint implementation.")
RT_DEF("__bigint_sub", rt_bigint_sub, 2, "fn __bigint_sub(a, b)",
       "Subtracts two BigInt values using the runtime bigint implementation.")
RT_DEF("__bigint_add_into", rt_bigint_add_into, 3,
       "fn __bigint_add_into(old, a, b)",
       "Adds BigInts, reusing the dead temporary old for the result.")
RT_DEF("__bigint_sub_into", rt_bigint_sub_into, 3,
       "fn __bigint_sub_into(old, a, b)",
       "Subtracts BigInts, reusing the dead temporary old for the result.")
RT_DEF("__bigint_mul_into", rt_bigint_mul_into, 3,
       "fn __bigint_mul_into(old, a, b)",
       "Multiplies BigInts, reusing the dead temporary old for the result.")
RT_DEF("__bigint_div_into", rt_bigint_div_into, 3,
       "fn __bigint_div_into(old, a, b)",
       "Divides BigInts, reusing the dead temporary old for the quotient.")
RT_DEF("__bigint_add_into_loop", rt_bigint_add_into_loop, 5,
       "fn __bigint_add_into_loop(old, owned, init, a, b)",
       "Loop-carried BigInt add reusing the dead previous accumulator.")
RT_DEF("__bigint_sub_into_loop", rt_bigint_sub_into_loop, 5,
       "fn __bigint_sub_into_loop(old, owned, init, a, b)",
       "Loop-carried BigInt sub reusing the dead previous accumulator.")
RT_DEF("__bigint_mul_into_loop", rt_bigint_mul_into_loop, 5,
       "fn __bigint_mul_into_loop(old, owned, init, a, b)",
       "Loop-carried BigInt mul reusing the dead previous accumulator.")
RT_DEF("__bigint_mul_div", rt_bigint_mul_div, 3,
       "fn __bigint_mul_div(a, b, divisor)",
       "Divides the product of two BigInts without materializing it.")
RT_DEF("__bigint_mul_div_into", rt_bigint_mul_div_into, 4,
       "fn __bigint_mul_div_into(old, a, b, divisor)",
       "Fused BigInt mul-div reusing the dead temporary old for the quotient.")
RT_DEF("__bigint_div_into_loop", rt_bigint_div_into_loop, 5,
       "fn __bigint_div_into_loop(old, owned, init, a, b)",
       "Loop-carried BigInt div reusing the dead previous accumulator.")
RT_DEF("__bigint_mul_div_into_loop", rt_bigint_mul_div_into_loop, 6,
       "fn __bigint_mul_div_into_loop(old, owned, init, a, b, divisor)",
       "Loop-carried fused BigInt mul-div reusing the dead previous accumulator.")
RT_DEF("__bigint_newton_into_loop", rt_bigint_newton_into_loop, 6,
       "fn __bigint_newton_into_loop(old, owned, init, temp, r, divisor)",
       "Fused BigInt Newton step reusing the dead previous accumulator.")
RT_DEF("__bigint_newton2_into_loop", rt_bigint_newton2_into_loop, 5,
       "fn __bigint_newton2_into_loop(old, owned, init, temp, r)",
       "Fused BigInt Newton step with constant divisor two.")
RT_DEF("__bigfloat_add_into", rt_bigfloat_add_into, 3,
       "fn __bigfloat_add_into(old, a, b)",
       "BigFloat add reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_sub_into", rt_bigfloat_sub_into, 3,
       "fn __bigfloat_sub_into(old, a, b)",
       "BigFloat sub reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_mul_into", rt_bigfloat_mul_into, 3,
       "fn __bigfloat_mul_into(old, a, b)",
       "BigFloat mul reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_div_into", rt_bigfloat_div_into, 3,
       "fn __bigfloat_div_into(old, a, b)",
       "BigFloat div reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_sqrt_into", rt_bigfloat_sqrt_into, 2,
       "fn __bigfloat_sqrt_into(old, a)",
       "BigFloat sqrt reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_pow_int_into", rt_bigfloat_pow_int_into, 3,
       "fn __bigfloat_pow_int_into(old, a, exponent)",
       "BigFloat pow_int reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_pow_int_raw_into", rt_bigfloat_pow_int_raw_into, 3,
       "fn __bigfloat_pow_int_raw_into(old, a, exponent)",
       "Raw BigFloat pow_int reusing the dead temporary old for the result.")
RT_DEF("__bigfloat_add_into_loop", rt_bigfloat_add_into_loop, 5,
       "fn __bigfloat_add_into_loop(old, owned, init, a, b)",
       "Loop-carried BigFloat add reusing the dead previous accumulator.")
RT_DEF("__bigfloat_sub_into_loop", rt_bigfloat_sub_into_loop, 5,
       "fn __bigfloat_sub_into_loop(old, owned, init, a, b)",
       "Loop-carried BigFloat sub reusing the dead previous accumulator.")
RT_DEF("__bigfloat_mul_into_loop", rt_bigfloat_mul_into_loop, 5,
       "fn __bigfloat_mul_into_loop(old, owned, init, a, b)",
       "Loop-carried BigFloat mul reusing the dead previous accumulator.")
RT_DEF("__bigfloat_div_into_loop", rt_bigfloat_div_into_loop, 5,
       "fn __bigfloat_div_into_loop(old, owned, init, a, b)",
       "Loop-carried BigFloat div reusing the dead previous accumulator.")
RT_DEF("__bigfloat_sqrt_into_loop", rt_bigfloat_sqrt_into_loop, 4,
       "fn __bigfloat_sqrt_into_loop(old, owned, init, a)",
       "Loop-carried BigFloat sqrt reusing the dead previous accumulator.")
RT_DEF("__bigfloat_pow_int_into_loop", rt_bigfloat_pow_int_into_loop, 5,
       "fn __bigfloat_pow_int_into_loop(old, owned, init, a, exponent)",
       "Loop-carried BigFloat pow_int reusing the dead previous accumulator.")
RT_DEF("__bigfloat_pow_int_raw_into_loop", rt_bigfloat_pow_int_raw_into_loop,
       5, "fn __bigfloat_pow_int_raw_into_loop(old, owned, init, a, exponent)",
       "Loop-carried raw BigFloat pow_int reusing the dead previous accumulator.")
RT_DEF("__bigint_mul", rt_bigint_mul, 2, "fn __bigint_mul(a, b)",
       "Multiplies two BigInt values using the runtime bigint implementation.")
RT_DEF(
    "__bigint_mul_div_small", rt_bigint_mul_div_small, 3,
    "fn __bigint_mul_div_small(a, multiplier, divisor)",
    "Multiplies a BigInt by a tagged integer and divides by a tagged integer.")
RT_DEF("__bigint_submul", rt_bigint_submul, 3,
       "fn __bigint_submul(a, q, b) bigint",
       "Computes a - q*b for BigInt-heavy arithmetic without materializing the "
       "product.")
RT_DEF("__bigint_row_submul", rt_bigint_row_submul, 4,
       "fn __bigint_row_submul(row_k, row_j, q, limit)",
       "Applies row_k[c] = row_k[c] - q*row_j[c] for c <= limit.")
RT_DEF("__bigint_row_submul_auto", rt_bigint_row_submul_auto, 3,
       "fn __bigint_row_submul_auto(row_k, row_j, q)",
       "Applies row_k -= q*row_j after scanning row_j's active tail.")
RT_DEF("__bigint_cmp", rt_bigint_cmp, 2, "fn __bigint_cmp(a, b)",
       "Compares two BigInt values using the runtime bigint implementation.")
RT_DEF("__bigint_div", rt_bigint_div, 2, "fn __bigint_div(a, b)",
       "Divides two BigInt values using the runtime bigint implementation.")
RT_DEF("__bigint_mod", rt_bigint_mod, 2, "fn __bigint_mod(a, b)",
       "Computes a modulo b using the runtime bigint implementation.")
RT_DEF("__bigint_or", rt_bigint_or, 2, "fn __bigint_or(a, b)",
       "Computes bitwise OR for non-negative BigInts using the runtime bigint "
       "implementation.")
RT_DEF("__bigint_xor", rt_bigint_xor, 2, "fn __bigint_xor(a, b)",
       "Computes bitwise XOR for non-negative BigInts using the runtime bigint "
       "implementation.")
RT_DEF(
    "__bigint_and", rt_bigint_and, 2, "fn __bigint_and(a, b)",
    "Computes bitwise AND for BigInts using the runtime bigint implementation.")
RT_DEF("__bigint_not", rt_bigint_not, 1, "fn __bigint_not(a)",
       "Computes bitwise complement (~a = -a - 1) using the runtime bigint "
       "implementation.")
RT_DEF("__bigint_shl", rt_bigint_shl, 2, "fn __bigint_shl(a, b)",
       "Computes a * 2^b using the runtime bigint implementation.")
RT_DEF("__bigint_shr", rt_bigint_shr, 2, "fn __bigint_shr(a, b)",
       "Computes floor(a / 2^b) using the runtime bigint implementation.")
RT_DEF("__bigint_pow", rt_bigint_pow, 2, "fn __bigint_pow(a, b)",
       "Raises a BigInt to a non-negative BigInt exponent using the runtime "
       "implementation.")
RT_DEF("__bigint_powmod", rt_bigint_powmod, 3, "fn __bigint_powmod(a, b, m)",
       "Computes modular exponentiation for BigInts using the runtime "
       "implementation.")
RT_DEF(
    "__bigint_modinv", rt_bigint_modinv, 2, "fn __bigint_modinv(a, m)",
    "Computes a modular inverse for BigInts using the runtime implementation.")
RT_DEF("__bigint_isqrt", rt_bigint_isqrt, 1, "fn __bigint_isqrt(a)",
       "Computes the integer square root for a BigInt using the runtime "
       "implementation.")
RT_DEF("__bigint_to_int", rt_bigint_to_i64_raw, 1, "fn __bigint_to_int(a) int",
       "Converts a BigInt to a raw i64 for internal native-index bridges.")
RT_DEF("__box_i64", rt_box_i64, 1, "fn __box_i64(raw)",
       "Boxes a raw i64 as a dynamic integer, using a BigInt outside the "
       "tagged range.")
RT_DEF("__bigint_to_f64", rt_bigint_to_f64, 1, "fn __bigint_to_f64(a)",
       "Converts a BigInt to an approximate f64.")
RT_DEF("__bigint_f64buf_store", rt_bigint_f64buf_store, 3,
       "fn __bigint_f64buf_store(buf, i, a)",
       "Stores an int/BigInt value into a raw f64 buffer slot.")
RT_DEF("__bigint_from_int", rt_bigint_from_int, 1, "fn __bigint_from_int(a)",
       "Converts a tagged integer to a BigInt.")
RT_DEF("__long", rt_long, 1, "fn __long(a)",
       "Converts ints, floats, BigInts, byte lists, strings, and bytes buffers "
       "to BigInt.")
RT_DEF("__bigint_from_str", rt_bigint_from_str, 1, "fn __bigint_from_str(s)",
       "Parses a decimal string into a BigInt.")
RT_DEF("__bigint_from_literal", rt_bigint_from_literal, 1,
       "fn __bigint_from_literal(s)",
       "Parses an integer literal spelling into a BigInt.")
RT_DEF("__bigint_to_str", rt_bigint_to_str, 1, "fn __bigint_to_str(a) str",
       "Converts a BigInt to a string.")
RT_DEF("__bigint_to_bytes", rt_bigint_to_bytes, 1, "fn __bigint_to_bytes(a)",
       "Converts a BigInt to a big-endian byte list.")
RT_DEF("__bigint_gcd", rt_bigint_gcd, 2, "fn __bigint_gcd(a, b)",
       "Computes GCD of two BigInts.")
RT_DEF("__bigint_legendre", rt_bigint_legendre, 2, "fn __bigint_legendre(a, p)",
       "Legendre symbol (a/p).")
RT_DEF("__bigint_jacobi", rt_bigint_jacobi, 2, "fn __bigint_jacobi(a, n)",
       "Jacobi symbol (a/n).")
RT_DEF("__bigint_kronecker", rt_bigint_kronecker, 2,
       "fn __bigint_kronecker(a, n)", "Kronecker symbol (a/n).")
RT_DEF("__bigint_iroot", rt_bigint_iroot, 2, "fn __bigint_iroot(n, k)",
       "Integer k-th root of n.")
RT_DEF("__bigint_is_perfect_square", rt_bigint_is_perfect_square, 1,
       "fn __bigint_is_perfect_square(n)",
       "Returns 1 if n is a perfect square, 0 otherwise.")
RT_DEF("__bigint_xgcd", rt_bigint_xgcd, 2, "fn __bigint_xgcd(a, b)",
       "Extended GCD: returns [g, x, y] such that a*x + b*y = g.")
RT_DEF("__bigint_bitlen", rt_bigint_bitlen, 1, "fn __bigint_bitlen(a)",
       "Returns the number of bits needed to represent |a|.")
RT_DEF("__bigint_popcount", rt_bigint_popcount, 1, "fn __bigint_popcount(a)",
       "Returns the population count (number of 1-bits) of |a|.")
RT_DEF("__bigint_clz", rt_bigint_clz, 1, "fn __bigint_clz(a)",
       "Count leading zeros in the most significant limb of |a|.")
RT_DEF("__bigint_ctz", rt_bigint_ctz, 1, "fn __bigint_ctz(a)",
       "Count trailing zeros in |a|.")
RT_DEF("__bigint_gf2_mod", rt_bigint_gf2_mod, 2, "fn __bigint_gf2_mod(a, m)",
       "Reduce GF(2) polynomial a modulo m.")
RT_DEF("__bigint_gf2_mulmod", rt_bigint_gf2_mulmod, 3,
       "fn __bigint_gf2_mulmod(a, b, m)",
       "Carryless multiply a*b modulo m over GF(2).")
RT_DEF("__bigint_gf2_inv", rt_bigint_gf2_inv, 2, "fn __bigint_gf2_inv(a, m)",
       "Invert a modulo m over GF(2), returning 0 when no inverse exists.")
RT_DEF("__ct_compare", rt_ct_compare, 3, "fn __ct_compare(a, b, len)",
       "Constant-time byte buffer comparison. Returns 0 if equal, non-zero "
       "otherwise.")
RT_DEF("__ct_select", rt_ct_select, 3, "fn __ct_select(a, b, condition)",
       "Constant-time conditional select. Returns a if condition else b, "
       "without branching.")
RT_DEF("__write_buffered", rt_write_buffered, 3,
       "fn __write_buffered(fd, buf, len)",
       "Writes to standard output with internal buffering.")
RT_DEF("__write_buffered_raw", rt_write_buffered_raw, 3,
       "fn __write_buffered_raw(fd, buf, len)",
       "Writes raw descriptor, pointer, and length values with internal "
       "buffering.")
RT_DEF("__print_flush", rt_print_flush, 0, "fn __print_flush()",
       "Explicitly flushes the internal standard output buffer.")
RT_DEF("__socket", rt_socket, 3, "fn __socket(domain, type, protocol)",
       "Portable socket wrapper.")
RT_DEF("__connect", rt_connect, 3, "fn __connect(fd, addr, addrlen)",
       "Portable connect wrapper.")
RT_DEF("__bind", rt_bind, 3, "fn __bind(fd, addr, addrlen)",
       "Portable bind wrapper.")
RT_DEF("__listen", rt_listen, 2, "fn __listen(fd, backlog)",
       "Portable listen wrapper.")
RT_DEF("__accept", rt_accept, 3, "fn __accept(fd, addr, addrlen)",
       "Portable accept wrapper.")
RT_DEF("__sendto", rt_sendto, 6,
       "fn __sendto(fd, buf, len, flags, addr, addrlen)",
       "Portable sendto wrapper.")
RT_DEF("__recvfrom", rt_recvfrom, 6,
       "fn __recvfrom(fd, buf, len, flags, addr, addrlen)",
       "Portable recvfrom wrapper.")
RT_DEF("__setsockopt", rt_setsockopt, 5,
       "fn __setsockopt(fd, level, optname, optval, optlen)",
       "Portable setsockopt wrapper.")
RT_DEF("__recv", rt_recv, 4, "fn __recv(fd, buf, len, flags)",
       "Portable recv wrapper.")
RT_DEF("__send", rt_send, 4, "fn __send(fd, buf, len, flags)",
       "Portable send wrapper.")
RT_DEF("__closesocket", rt_closesocket, 1, "fn __closesocket(fd)",
       "Portable socket close wrapper.")
RT_DEF("__async_task_new", rt_async_task_new, 3,
       "fn __async_task_new(fn, argc, argv)",
       "Creates a stackless async task from a callable and copied argument "
       "vector.")
RT_DEF("__async_task_new_abi", rt_async_task_new_abi, 5,
       "fn __async_task_new_abi(fn, argc, argv, raw_fn, result_kind)",
       "Creates a stackless task with explicit callback and result ABI fields.")
RT_DEF("__async_value", rt_async_value, 1, "fn __async_value(value)",
       "Creates an already-completed async task with the given result.")
RT_DEF(
    "__async_await_blocking", rt_async_await_blocking, 1,
    "fn __async_await_blocking(task)",
    "Drives the async scheduler until task completion and returns its result.")
RT_DEF("__async_run", rt_async_run, 1, "fn __async_run(task)",
       "Runs an async task to completion.")
RT_DEF("__async_yield", rt_async_yield, 0, "fn __async_yield()",
       "Creates an immediately-ready scheduler yield task.")
RT_DEF("__async_sleep_ms", rt_async_sleep_ms, 1, "fn __async_sleep_ms(ms)",
       "Creates a timer task that completes after the requested milliseconds.")
RT_DEF("__async_wait_fd", rt_async_wait_fd, 3,
       "fn __async_wait_fd(fd, events, timeout_ms)",
       "Creates a task waiting for fd readability/writability.")
RT_DEF("__async_recv", rt_async_recv, 4, "fn __async_recv(fd, buf, len, flags)",
       "Creates a socket recv task.")
RT_DEF("__async_send", rt_async_send, 4, "fn __async_send(fd, buf, len, flags)",
       "Creates a socket send task.")
RT_DEF("__async_accept", rt_async_accept, 1, "fn __async_accept(fd)",
       "Creates a socket accept task.")
RT_DEF("__async_connect", rt_async_connect, 3,
       "fn __async_connect(fd, addr, addrlen)",
       "Creates a non-blocking socket connect task.")
RT_DEF("__async_read_socket", rt_async_read_socket, 2,
       "fn __async_read_socket(fd, max_len)",
       "Creates a socket read task returning a string.")
RT_DEF("__async_write_socket_part", rt_async_write_socket_part, 4,
       "fn __async_write_socket_part(fd, data, off, size)",
       "Creates a socket write task for a string slice.")
RT_DEF("__async_write_socket_all", rt_async_write_socket_all, 2,
       "fn __async_write_socket_all(fd, data)",
       "Creates a socket write task that drains the whole string.")
RT_DEF("__async_read_socket_until", rt_async_read_socket_until, 3,
       "fn __async_read_socket_until(fd, needle, max_bytes)",
       "Creates a socket read task that completes when a delimiter is seen.")
RT_DEF("__async_state_of", rt_async_state_of, 1, "fn __async_state_of(task)",
       "Returns the internal async task state.")
RT_DEF("__syscall", rt_syscall, 7, "fn __syscall(n, a1, a2, a3, a4, a5, a6)",
       "Takes tagged integer arguments and returns a tagged integer result; "
       "restricted on Linux and unavailable on other hosts.")
RT_DEF("__syscall_raw", rt_syscall_raw, 7,
       "fn __syscall_raw(n, a1, a2, a3, a4, a5, a6)",
       "Takes raw machine-word arguments and returns a raw result; restricted "
       "on Linux and unavailable on other hosts.")
RT_DEF("__execve", rt_execve, 3, "fn __execve(path, argv, envp)",
       "Builds temporary C argv/envp vectors from managed/native string "
       "sequences and invokes execve(2).")

RT_DEF("__tag", rt_tag, 1, "fn __tag(v)", "Tags a raw integer.")
RT_DEF("__untag", rt_untag, 1, "fn __untag(v)", "Untags a Nytrix value.")
RT_DEF("__ffi_untag_ptr", rt_ffi_untag_ptr, 1, "fn __ffi_untag_ptr(v)",
       "Returns the raw address represented by a native pointer handle.")
RT_DEF("__is_nil", rt_is_nil, 1, "fn __is_nil(v) bool",
       "Checks if value is the nil immediate.")
RT_DEF("__is_int", rt_is_int, 1, "fn __is_int(v) bool",
       "Checks if value is a tagged integer.")
RT_DEF("__is_ptr", rt_is_ptr, 1, "fn __is_ptr(v) bool",
       "Checks if value is a valid pointer.")
RT_DEF("__is_bigint", rt_is_bigint_raw, 1, "fn __is_bigint(v) bool",
       "Checks whether value is a runtime BigInt object.")
RT_DEF("__ptr_key", rt_ptr_key, 1, "fn __ptr_key(v)",
       "Formats a raw pointer address without inspecting pointee memory.")
RT_DEF("__is_ny_obj", rt_is_ny_obj, 1, "fn __is_ny_obj(v) bool",
       "Checks if value is a Nytrix heap object.")
RT_DEF("__is_bool_obj", rt_is_bool_obj, 1, "fn __is_bool_obj(v) bool",
       "Checks whether a dynamic value is a canonical boolean.")
RT_DEF("__is_str_obj", rt_is_str_obj, 1, "fn __is_str_obj(v) bool",
       "Checks if value is a Nytrix string object.")
RT_DEF("__is_float_obj", rt_is_float_obj, 1, "fn __is_float_obj(v) bool",
       "Checks if value is a Nytrix float object.")
RT_DEF("__is_complex_obj", rt_is_complex_obj, 1, "fn __is_complex_obj(v) bool",
       "Checks if value is a Nytrix complex object.")
RT_DEF("__has_tag", rt_has_tag, 2, "fn __has_tag(v, tag) bool",
       "Checks whether value v is a Nytrix object with runtime tag.")
RT_DEF("__tagof", rt_tagof, 1, "fn __tagof(v)",
       "Returns the raw runtime tag stored at v-8, or 0.")
RT_DEF("__type_name", rt_type_name, 1, "fn __type_name(v)",
       "Returns a native C-string type name.")
RT_DEF("__type_name_tagged", rt_type_name_tagged, 2,
       "fn __type_name_tagged(v, tag)",
       "Returns a native C-string type name using an explicit dynamic tag.")
RT_DEF("__runtime_tag", rt_runtime_tag, 1, "fn __runtime_tag(name)",
       "Returns the runtime tag integer for a named built-in Nytrix type.")
RT_DEF("__runtime_tag_raw", rt_runtime_tag_raw_value, 1,
       "fn __runtime_tag_raw(name) int",
       "Returns the unboxed runtime tag for a named built-in Nytrix type.")
RT_DEF("__init_str", rt_init_str, 2, "fn __init_str(p, n)",
       "Initializes raw memory as a Nytrix string object.")
RT_DEF("__init_str_raw", rt_init_str_raw, 2, "fn __init_str_raw(p, n)",
       "Initializes raw memory as a Nytrix string using the native raw ABI.")
RT_DEF("__str_len", rt_cstr_len, 1, "fn __str_len(s) int",
       "Returns byte length of string/cstr.")
RT_DEF("__bytes_new", rt_bytes_new, 1, "fn __bytes_new(n)",
       "Allocates a Nytrix bytes object.")
RT_DEF("__kwarg_new", rt_kwarg_new, 2, "fn __kwarg_new(key, value)",
       "Allocates a keyword-argument wrapper object.")
RT_DEF("__range_new", rt_range_new, 3, "fn __range_new(start, stop, step)",
       "Allocates a Nytrix range object.")
RT_DEF("__range_new_raw", rt_range_new_raw, 3,
       "fn __range_new_raw(start, stop, step)",
       "Allocates a range from unboxed native integer operands.")
RT_DEF("__list_as_tuple", rt_list_as_tuple, 1, "fn __list_as_tuple(list)",
       "Retags a list object as a tuple object.")
RT_DEF("__add", rt_add, 2, "fn __add(a, b)", "Integer addition.")
RT_DEF("__sub", rt_sub, 2, "fn __sub(a, b)", "Integer subtraction.")
RT_DEF("__mul", rt_mul, 2, "fn __mul(a, b)", "Integer multiplication.")
RT_DEF("__div", rt_div, 2, "fn __div(a, b)", "Integer division.")
RT_DEF("__mod", rt_mod, 2, "fn __mod(a, b)", "Integer modulus.")
RT_DEF("__and", rt_and, 2, "fn __and(a, b)", "Bitwise AND.")
RT_DEF("__or", rt_or, 2, "fn __or(a, b)", "Bitwise OR.")
RT_DEF("__xor", rt_xor, 2, "fn __xor(a, b)", "Bitwise XOR.")
RT_DEF("__shl", rt_shl, 2, "fn __shl(a, b)", "Bitwise shift left.")
RT_DEF("__shr", rt_shr, 2, "fn __shr(a, b)", "Bitwise shift right.")
RT_DEF("__not", rt_not, 1, "fn __not(a)", "Bitwise NOT.")
RT_DEF("__eq", rt_eq, 2, "fn __eq(a, b) bool", "Integer equality.")
RT_DEF("__lt", rt_lt, 2, "fn __lt(a, b) bool", "Integer less than.")
RT_DEF("__le", rt_le, 2, "fn __le(a, b) bool", "Integer less than or equal.")
RT_DEF("__gt", rt_gt, 2, "fn __gt(a, b) bool", "Integer greater than.")
RT_DEF("__ge", rt_ge, 2, "fn __ge(a, b) bool", "Integer greater than or equal.")

RT_DEF("__list_new", rt_list_new, 1, "fn __list_new(n)",
       "Allocates an empty list with capacity n.")
RT_DEF("__varargs_new", rt_varargs_new, 1, "fn __varargs_new(n)",
       "Allocates a managed list for legacy variadic-call arguments.")
RT_DEF("__load_item", rt_load_item, 2, "fn __load_item(lst, i)",
       "Loads element i from list lst.")
RT_DEF("__store_item", rt_store_item, 3, "fn __store_item(lst, i, v)",
       "Stores v at element i in list lst.")
RT_DEF("__load_item_fast", rt_load_item_fast, 2, "fn __load_item_fast(lst, i)",
       "Unchecked list element load (internal hot path).")
RT_DEF("__load_item_any", rt_load_item_any, 2, "fn __load_item_any(lst, i)",
       "Loads and canonicalizes a dynamic list element.")
RT_DEF("__store_item_fast", rt_store_item_fast, 3,
       "fn __store_item_fast(lst, i, v)",
       "Unchecked list element store (internal hot path).")
RT_DEF("__store_item_fast_raw", rt_store_item_fast_raw, 3,
       "fn __store_item_fast_raw(lst, i, v)",
       "Unchecked native list store with raw index and payload operands.")
RT_DEF("__sort_list", rt_sort_list, 1, "fn __sort_list(lst)",
       "Sorts a list in place using the runtime comparator.")
RT_DEF("__sort_any", rt_sort_any, 1, "fn __sort_any(xs)",
       "Sorts a list in place or returns a sorted sequence copy.")
RT_DEF("__sorted_any", rt_sorted_any, 1, "fn __sorted_any(xs)",
       "Returns a sorted copy for supported sequence values.")
RT_DEF(
    "__clone_raw", rt_clone_raw, 1, "fn __clone_raw(value)",
    "Clones a dynamic sequence or dictionary using its runtime representation.")
RT_DEF("__clear_raw", rt_clear_raw, 1, "fn __clear_raw(value)",
       "Clears a dynamic container using its runtime representation.")
RT_DEF("__append", rt_append, 2, "fn __append(lst, v)",
       "Appends v to list lst.")
RT_DEF("__list_reserve", rt_list_reserve, 2,
       "fn __list_reserve(list lst, int cap) list",
       "Ensures list capacity is at least cap without changing length.")
RT_DEF("__list_sum_int_range", rt_list_sum_int_range, 3,
       "fn __list_sum_int_range(lst, start, stop) int",
       "Sums integer-like list elements over a tagged index range.")
RT_DEF("__dict_reserve", rt_dict_reserve, 2, "fn __dict_reserve(d, additional)",
       "Ensures dictionary capacity for additional expected inserts.")
RT_DEF("__dict_word_frequency_raw", rt_dict_word_frequency_raw, 1,
       "fn __dict_word_frequency_raw(s)",
       "Counts words in a string without allocating a string for each token.")
RT_DEF("__dict_get_raw", rt_dict_get_raw, 3,
       "fn __dict_get_raw(d, key, default)",
       "Looks up a non-string key in a native-layout dictionary.")
RT_DEF("__dict_get_i64_raw", rt_dict_get_i64_raw, 3,
       "fn __dict_get_i64_raw(d, key, default)",
       "Looks up a proven raw integer key in a native-layout dictionary.")
RT_DEF("__dict_get_str_raw", rt_dict_get_str_raw, 3,
       "fn __dict_get_str_raw(d, key, default)",
       "Looks up a string key in a native-layout dictionary.")
RT_DEF("__dict_get_i64_str_raw", rt_dict_get_i64_str_raw, 3,
       "fn __dict_get_i64_str_raw(d, key, default)",
       "Looks up a decimal integer key as a string.")
RT_DEF("__dict_set_i64_str_raw", rt_dict_set_i64_str_raw, 3,
       "fn __dict_set_i64_str_raw(d, key, value)",
       "Sets a decimal integer key as a string.")
RT_DEF("__dict_set_raw", rt_dict_set_raw, 3, "fn __dict_set_raw(d, key, value)",
       "Inserts or updates a non-string key in a native-layout dictionary.")
RT_DEF("__dict_set_i64_raw", rt_dict_set_i64_raw, 3,
       "fn __dict_set_i64_raw(d, key, value)",
       "Inserts or updates a proven raw integer key in a native-layout "
       "dictionary.")
RT_DEF("__dict_set_raw_int_value", rt_native_dict_set_nir_i64_raw_int, 3,
       "fn __dict_set_raw_int_value(d, key, value)",
       "Sets a dictionary entry whose value is a proven raw integer.")
RT_DEF("__dict_set_raw_int_key_value", rt_native_dict_set_nir_i64_raw_int_key,
       3, "fn __dict_set_raw_int_key_value(d, key, value)",
       "Sets an entry with a proven raw integer key and value.")
RT_DEF("__dict_set_str_raw", rt_dict_set_str_raw, 3,
       "fn __dict_set_str_raw(d, key, value)",
       "Inserts or updates a string key in a native-layout dictionary.")
RT_DEF("__dict_has_raw", rt_dict_has_raw, 2, "fn __dict_has_raw(d, key) int",
       "Checks a non-string key in a native-layout dictionary.")
RT_DEF("__dict_has_str_raw", rt_dict_has_str_raw, 2,
       "fn __dict_has_str_raw(d, key) int",
       "Checks a string key in a native-layout dictionary.")
RT_DEF("__dict_len_raw", rt_dict_len_raw, 1, "fn __dict_len_raw(d)",
       "Returns the element count of a native-layout dictionary.")
RT_DEF("__dict_delete_raw", rt_dict_delete_raw, 2,
       "fn __dict_delete_raw(d, key)",
       "Deletes a non-string key from a native-layout dictionary.")
RT_DEF("__dict_delete_str_raw", rt_dict_delete_str_raw, 2,
       "fn __dict_delete_str_raw(d, key)",
       "Deletes a string key from a native-layout dictionary.")
RT_DEF("__dict_clone_raw", rt_dict_clone_raw, 1, "fn __dict_clone_raw(d)",
       "Creates a shallow copy of a native-layout dictionary.")
RT_DEF("__dict_clear_raw", rt_dict_clear_raw, 1, "fn __dict_clear_raw(d)",
       "Removes all entries from a native-layout dictionary.")
RT_DEF("__dict_merge_raw", rt_dict_merge_raw, 2,
       "fn __dict_merge_raw(dst, src)",
       "Merges src into dst, both native-layout dictionaries.")
RT_DEF("__dict_keys_raw", rt_dict_keys_raw, 1, "fn __dict_keys_raw(d)",
       "Returns a list of keys from a native-layout dictionary.")
RT_DEF("__dict_values_raw", rt_dict_values_raw, 1, "fn __dict_values_raw(d)",
       "Returns a list of values from a native-layout dictionary.")
RT_DEF("__dict_items_raw", rt_dict_items_raw, 1, "fn __dict_items_raw(d)",
       "Returns key/value pairs from a native-layout dictionary.")
RT_DEF("__vec_mark", rt_vec_mark, 2, "fn __vec_mark(value, dimension)",
       "Marks native dictionary storage as an internal vector representation.")
RT_DEF("__any_to_i64", rt_any_to_i64, 1, "fn __any_to_i64(value)",
       "Decodes a tagged dynamic scalar at an explicit native ABI boundary.")
RT_DEF("__raw_truthy", rt_raw_truthy, 1, "fn __raw_truthy(value)",
       "Tests truthiness of a raw native sequence slot.")
RT_DEF("__list_len", rt_list_len, 1, "fn __list_len(lst)",
       "Fast read of the element count (tagged) from a list header.")
RT_DEF("__list_set_len", rt_list_set_len, 2, "fn __list_set_len(lst, n)",
       "Fast write of the element count (tagged) into a list header.")
RT_DEF("__list_set_len_raw", rt_list_set_len_raw, 2,
       "fn __list_set_len_raw(lst, n)",
       "Fast write of a native element count into a list header.")
RT_DEF("__tbuf_register_static", rt_tbuf_register_static_handle, 1,
       "fn __tbuf_register_static(buffer)",
       "Registers a compiler-emitted typed-buffer literal for checked dynamic "
       "use.")
RT_DEF("__tbuf_pop_raw", rt_tbuf_pop_raw, 1, "fn __tbuf_pop_raw(buffer)",
       "Removes and returns the final element from a native typed buffer.")
RT_DEF("__tbuf_pop_any", rt_tbuf_pop_any, 1, "fn __tbuf_pop_any(buffer)",
       "Removes and returns the final element with its dynamic value tag.")
RT_DEF("__tbuf_set_tagged", rt_tbuf_set_tagged, 3,
       "fn __tbuf_set_tagged(buffer, index, value)",
       "Stores an any value in a native typed buffer slot.")
RT_DEF("__tbuf_set_i64_raw", rt_tbuf_set_i64_raw, 3,
       "fn __tbuf_set_i64_raw(buffer, index, value)",
       "Stores an unboxed integer in a native typed buffer slot.")
RT_DEF("__tbuf_index_any", rt_tbuf_index_any, 2,
       "fn __tbuf_index_any(buffer, index)",
       "Reads one sequence element using the dynamic-value ABI.")
RT_DEF("__tbuf_index_any_raw", rt_tbuf_index_any_raw, 2,
       "fn __tbuf_index_any_raw(buffer, index)",
       "Reads one sequence element using a raw native index.")
RT_DEF("__tbuf_swap", rt_tbuf_swap, 3, "fn __tbuf_swap(buffer, left, right)",
       "Swaps two slots in a native typed buffer and returns the buffer.")
RT_DEF("__len_strict", rt_len_strict, 1, "fn __len_strict(v) int",
       "Strict length for strings and containers.")
RT_DEF("__tbuf_dyn_elem", rt_tbuf_dyn_elem, 3,
       "fn __tbuf_dyn_elem(buffer, index, want_dynamic)",
       "Reads one sequence element dynamically.")
RT_DEF("__tbuf_extend", rt_tbuf_extend, 2, "fn __tbuf_extend(buffer, other)",
       "Extends a native buffer with another sequence.")
RT_DEF("__tbuf_is_raw", rt_tbuf_is_raw, 1, "fn __tbuf_is_raw(buffer)",
       "Reports whether a value is a native typed buffer.")
RT_DEF("__tbuf_repeat", rt_tbuf_repeat, 2, "fn __tbuf_repeat(buffer, count)",
       "Repeats a native buffer count times.")
RT_DEF("__mark_dynamic_callable", rt_mark_dynamic_callable, 1,
       "fn __mark_dynamic_callable(fn)",
       "Marks a function pointer as a dynamic callable.")
RT_DEF("__mark_dynamic_bool_callable", rt_mark_dynamic_bool_callable, 1,
       "fn __mark_dynamic_bool_callable(fn)",
       "Marks a function pointer as a dynamic bool callable.")
RT_DEF("__mark_dynamic_bool_callable_tagged_args",
       rt_mark_dynamic_bool_callable_tagged_args, 1,
       "fn __mark_dynamic_bool_callable_tagged_args(fn)",
       "Marks a function pointer as a dynamic bool callable with tagged args.")
RT_DEF("__mark_dynamic_callable_tagged_args",
       rt_mark_dynamic_callable_tagged_args, 1,
       "fn __mark_dynamic_callable_tagged_args(fn)",
       "Marks a function pointer as a dynamic callable with tagged args.")
RT_DEF("__mark_dynamic_callable_arg_mask", rt_mark_dynamic_callable_arg_mask, 2,
       "fn __mark_dynamic_callable_arg_mask(fn, dynamic_mask)",
       "Marks the source parameters that use the dynamic callback ABI.")
RT_DEF("__mark_dynamic_callable_raw_result",
       rt_mark_dynamic_callable_raw_result, 1,
       "fn __mark_dynamic_callable_raw_result(fn)",
       "Marks a callable whose raw signed integer result must be boxed at the "
       "dynamic boundary.")
RT_DEF("__mark_dynamic_callable_tagged_args_raw_result",
       rt_mark_dynamic_callable_tagged_args_raw_result, 1,
       "fn __mark_dynamic_callable_tagged_args_raw_result(fn)",
       "Marks a callable with tagged args and a raw signed integer result.")
RT_DEF("__mark_dynamic_callable_f64_result",
       rt_mark_dynamic_callable_f64_result, 1,
       "fn __mark_dynamic_callable_f64_result(fn)",
       "Marks a callable whose f64 result crosses a dynamic boundary.")
RT_DEF("__mark_dynamic_callable_word_args_f64_result",
       rt_mark_dynamic_callable_word_args_f64_result, 1,
       "fn __mark_dynamic_callable_word_args_f64_result(fn)",
       "Marks a callable with word args and an f64 result.")
RT_DEF("__mark_dynamic_callable_tagged_args_f64_result",
       rt_mark_dynamic_callable_tagged_args_f64_result, 1,
       "fn __mark_dynamic_callable_tagged_args_f64_result(fn)",
       "Marks a callable with tagged args and an f64 result.")
RT_DEF("__mark_dynamic_callable_tagged_word_args_f64_result",
       rt_mark_dynamic_callable_tagged_word_args_f64_result, 1,
       "fn __mark_dynamic_callable_tagged_word_args_f64_result(fn)",
       "Marks a callable with tagged word args and an f64 result.")
RT_DEF("__adt_alloc", rt_adt_alloc, 2, "fn __adt_alloc(nfields, tag)",
       "Allocates an ADT object.")
RT_DEF("__adt_tag", rt_adt_tag, 1, "fn __adt_tag(v)",
       "Reads an ADT object tag.")
RT_DEF("__alloc_string", rt_alloc_string, 1, "fn __alloc_string(s)",
       "Allocates a managed string.")
RT_DEF("__any_to_cstr", rt_any_to_cstr, 1, "fn __any_to_cstr(v)",
       "Converts an any value to a C string.")
RT_DEF("__assert_cstr", rt_assert_cstr, 2, "fn __assert_cstr(cond, msg)",
       "Asserts condition with C string message.")
RT_DEF("__contains_raw", rt_contains_raw, 2, "fn __contains_raw(coll, item)",
       "Raw contains check.")
RT_DEF("__cstr_cmp", rt_cstr_cmp, 2, "fn __cstr_cmp(a, b)",
       "Compares two C strings.")
RT_DEF("__cstr_concat", rt_cstr_concat, 2, "fn __cstr_concat(a, b)",
       "Concatenates two C strings.")
RT_DEF("__cstr_eq", rt_cstr_eq, 2, "fn __cstr_eq(a, b)",
       "Compares two C strings for equality.")
RT_DEF("__f64_to_cstr_raw", rt_f64_to_cstr_raw, 1, "fn __f64_to_cstr_raw(v)",
       "Converts float to C string.")
RT_DEF("__f64_to_json_str", rt_f64_to_json_str, 1,
       "fn __f64_to_json_str(v) str",
       "Formats a JSON number with round-trip f64 precision.")
RT_DEF("__i64_to_cstr_raw", rt_i64_to_cstr_raw, 1, "fn __i64_to_cstr_raw(v)",
       "Converts int to C string.")
RT_DEF("__getlogin", rt_getlogin, 0, "fn __getlogin()", "Gets login name.")
RT_DEF("__gettimeofday", rt_gettimeofday, 0, "fn __gettimeofday()",
       "Gets time of day.")
RT_DEF("__raw_word_tag", rt_raw_word_tag, 1, "fn __raw_word_tag(v)",
       "Classifies raw word tag.")

RT_DEF("__flt_box_val", rt_flt_box_val, 1, "fn __flt_box_val(f)",
       "Boxes a raw float into a Nytrix object.")
RT_DEF("__flt_box_val32", rt_flt_box_val32, 1, "fn __flt_box_val32(bits32)",
       "Boxes IEEE float32 bits into a Nytrix float object.")
RT_DEF("__flt_unbox_val", rt_flt_unbox_val, 1, "fn __flt_unbox_val(v) int",
       "Unboxes a Nytrix float object to raw float.")
RT_DEF("__flt_unbox_val32", rt_flt_unbox_val32, 1,
       "fn __flt_unbox_val32(v) int",
       "Unboxes a Nytrix float object to 32-bit float bits.")
/* Boxed float helpers return Ny values; consumers unbox when they need f64. */
RT_DEF("__flt_add", rt_flt_add, 2, "fn __flt_add(a, b) any", "Float addition.")
RT_DEF("__flt_sub", rt_flt_sub, 2, "fn __flt_sub(a, b) any",
       "Float subtraction.")
RT_DEF("__flt_mul", rt_flt_mul, 2, "fn __flt_mul(a, b) any",
       "Float multiplication.")
RT_DEF("__flt_div", rt_flt_div, 2, "fn __flt_div(a, b) any", "Float division.")
RT_DEF("__flt_lt", rt_flt_lt, 2, "fn __flt_lt(a, b) bool", "Float less than.")
RT_DEF("__flt_gt", rt_flt_gt, 2, "fn __flt_gt(a, b) bool",
       "Float greater than.")
RT_DEF("__flt_eq", rt_flt_eq, 2, "fn __flt_eq(a, b) bool", "Float equality.")
RT_DEF("__flt_is_nan", rt_flt_is_nan, 1, "fn __flt_is_nan(f) bool",
       "Returns true for NaN floats.")
RT_DEF("__flt_is_inf", rt_flt_is_inf, 1, "fn __flt_is_inf(f) bool",
       "Returns true for infinite floats.")
RT_DEF("__flt_nan", rt_flt_nan, 0, "fn __flt_nan() any", "Returns a NaN float.")
RT_DEF("__flt_inf", rt_flt_inf, 0, "fn __flt_inf() any",
       "Returns positive infinity.")
RT_DEF("__flt_hash", rt_flt_hash, 1, "fn __flt_hash(f) int",
       "Returns a stable integer hash for a float.")
RT_DEF("__flt_sin", rt_flt_sin, 1, "fn __flt_sin(x) any", "Float sine.")
RT_DEF("__flt_cos", rt_flt_cos, 1, "fn __flt_cos(x) any", "Float cosine.")
RT_DEF("__flt_tan", rt_flt_tan, 1, "fn __flt_tan(x) any", "Float tangent.")
RT_DEF("__flt_asin", rt_flt_asin, 1, "fn __flt_asin(x) any", "Float arcsine.")
RT_DEF("__flt_acos", rt_flt_acos, 1, "fn __flt_acos(x) any", "Float arccosine.")
RT_DEF("__flt_atan", rt_flt_atan, 1, "fn __flt_atan(x) any",
       "Float arctangent.")
RT_DEF("__flt_atan2", rt_flt_atan2, 2, "fn __flt_atan2(y, x) any",
       "Float arctangent with quadrant handling.")
RT_DEF("__flt_sqrt", rt_flt_sqrt, 1, "fn __flt_sqrt(x) any",
       "Float square root.")
RT_DEF("__flt_exp", rt_flt_exp, 1, "fn __flt_exp(x) any",
       "Float natural exponent.")
RT_DEF("__flt_log", rt_flt_log, 1, "fn __flt_log(x) any",
       "Float natural logarithm.")
RT_DEF("__flt_log2", rt_flt_log2, 1, "fn __flt_log2(x) any",
       "Float base-2 logarithm.")
RT_DEF("__flt_log10", rt_flt_log10, 1, "fn __flt_log10(x) any",
       "Float base-10 logarithm.")
RT_DEF("__flt_floor", rt_flt_floor, 1, "fn __flt_floor(x) int",
       "Float floor as integer.")
RT_DEF("__flt_ceil", rt_flt_ceil, 1, "fn __flt_ceil(x) int",
       "Float ceil as integer.")
RT_DEF("__flt_round", rt_flt_round, 1, "fn __flt_round(x) int",
       "Float round as integer.")
RT_DEF("__flt_fmod", rt_flt_fmod, 2, "fn __flt_fmod(a, b) any",
       "Float remainder.")
RT_DEF("__flt_pow", rt_flt_pow, 2, "fn __flt_pow(a, b) any", "Float power.")
RT_DEF("__flt_from_int", rt_flt_from_int, 1, "fn __flt_from_int(i) any",
       "Convert int to float.")
RT_DEF("__flt_to_int", rt_flt_to_int, 1, "fn __flt_to_int(f) int",
       "Convert float to int.")
RT_DEF("__flt_trunc", rt_flt_trunc, 1, "fn __flt_trunc(f) int",
       "Truncate float to int.")
RT_DEF("__complex_new", rt_complex_new, 2, "fn __complex_new(re, im)",
       "Boxes a native complex value from real and imaginary parts.")
RT_DEF("__complex_new_bits", rt_complex_new_bits, 2,
       "fn __complex_new_bits(re_bits, im_bits)",
       "Boxes a native complex value from raw f64 bits.")
RT_DEF("__complex_real", rt_complex_real, 1, "fn __complex_real(z)",
       "Returns the real component of a complex value.")
RT_DEF("__complex_imag", rt_complex_imag, 1, "fn __complex_imag(z)",
       "Returns the imaginary component of a complex value.")
RT_DEF("__complex_re_bits", rt_complex_re_bits, 1,
       "fn __complex_re_bits(z) int",
       "Returns raw f64 bits for the real component.")
RT_DEF("__complex_im_bits", rt_complex_im_bits, 1,
       "fn __complex_im_bits(z) int",
       "Returns raw f64 bits for the imaginary component.")
RT_DEF("__complex_add", rt_complex_add, 2, "fn __complex_add(a, b)",
       "Complex addition.")
RT_DEF("__complex_sub", rt_complex_sub, 2, "fn __complex_sub(a, b)",
       "Complex subtraction.")
RT_DEF("__complex_mul", rt_complex_mul, 2, "fn __complex_mul(a, b)",
       "Complex multiplication.")
RT_DEF("__complex_div", rt_complex_div, 2, "fn __complex_div(a, b)",
       "Complex division.")
RT_DEF("__complex_conj", rt_complex_conj, 1, "fn __complex_conj(z)",
       "Complex conjugate.")
RT_DEF("__complex_abs2", rt_complex_abs2, 1, "fn __complex_abs2(z)",
       "Squared complex magnitude.")
RT_DEF("__complex_eq", rt_complex_eq, 2, "fn __complex_eq(a, b)",
       "Complex equality.")

RT_DEF("__dlsym", rt_dlsym, 2, "fn __dlsym(handle, symbol)",
       "Resolves a symbol in a library.")
RT_DEF("__dlopen", rt_dlopen, 2, "fn __dlopen(path, flags)",
       "Opens a dynamic library.")
RT_DEF("__dlclose", rt_dlclose, 1, "fn __dlclose(handle)",
       "Closes a dynamic library.")
RT_DEF("__dlerror", rt_dlerror, 0, "fn __dlerror()",
       "Returns the last dynamic linking error.")
RT_DEF("__tag_native", rt_tag_native, 1, "fn __tag_native(addr)",
       "Tags a raw function pointer as a native callable.")

RT_DEF("__call0", rt_ffi_call0, 1, "fn __call0(fptr)", "Call fptr with 0 args.")
RT_DEF("__call0_void", rt_call0_void, 1, "fn __call0_void(fptr)",
       "Call fptr with no arguments and no return value.")
RT_DEF("__call0_ptr", rt_call0_ptr, 1, "fn __call0_ptr(fptr)",
       "Call fptr with 0 args and return a native pointer handle.")
RT_DEF("__call0_i32", rt_call0_i32, 1, "fn __call0_i32(fptr)",
       "Call fptr with 0 args and i32 return.")
RT_DEF("__call1", rt_ffi_call1, 2, "fn __call1(fptr, a)",
       "Call fptr with 1 arg.")
RT_DEF("__call1_ptr", rt_call1_ptr, 2, "fn __call1_ptr(fptr, a)",
       "Call fptr with 1 arg and return a native pointer handle.")
RT_DEF("__call1_i64", rt_call1_i64, 2, "fn __call1_i64(fptr, a)",
       "Call fptr with one i64 argument and i64 return.")
RT_DEF("__call1_u32", rt_call1_u32, 2, "fn __call1_u32(fptr, a)",
       "Call fptr with one u32 argument and u32 return.")
RT_DEF("__call1_u32_void", rt_call1_u32_void, 2, "fn __call1_u32_void(fptr, a)",
       "Call fptr with one u32 argument and no return value.")
RT_DEF("__call1_void", rt_call1_void, 2, "fn __call1_void(fptr, a)",
       "Call fptr with one argument and no return value.")
RT_DEF("__call2", rt_call2, 3, "fn __call2(fptr, a, b)",
       "Call fptr with 2 args.")
RT_DEF("__call_any1", rt_call_any1, 2, "fn __call_any1(fptr, value)",
       "Call a native Nytrix callback with one dynamic any argument.")
RT_DEF("__call_any2", rt_call_any2, 3, "fn __call_any2(fptr, left, right)",
       "Call a native Nytrix callback with two dynamic any arguments.")
RT_DEF("__call2_void", rt_call2_void, 3, "fn __call2_void(fptr, a, b)",
       "Call fptr with two arguments and no return value.")
RT_DEF("__call2_ptr", rt_call2_ptr, 3, "fn __call2_ptr(fptr, a, b)",
       "Call fptr with 2 args and return a native pointer handle.")
RT_DEF("__call2_ptr_u32", rt_call2_ptr_u32, 3, "fn __call2_ptr_u32(fptr, a, b)",
       "Call fptr(ptr, u32) and return a native pointer handle.")
RT_DEF("__call3", rt_call3, 4, "fn __call3(fptr, a, b, c)",
       "Call fptr with 3 args.")
RT_DEF("__call3_void", rt_call3_void, 4, "fn __call3_void(fptr, a, b, c)",
       "Call fptr with three arguments and no return value.")
RT_DEF("__call3_ptr", rt_call3_ptr, 4, "fn __call3_ptr(fptr, a, b, c)",
       "Call fptr with 3 args and return a native pointer handle.")
RT_DEF("__call3_ptr_u64_ptr", rt_call3_ptr_u64_ptr, 4,
       "fn __call3_ptr_u64_ptr(fptr, a, b, c)",
       "Call fptr(ptr, u64, ptr) and return a native pointer handle.")
RT_DEF("__call3_ptr_u32_ptr", rt_call3_ptr_u32_ptr, 4,
       "fn __call3_ptr_u32_ptr(fptr, a, b, c)",
       "Call fptr(ptr, u32, ptr) and return a native pointer handle.")
RT_DEF("__call3_ptr_ptr_u32", rt_call3_ptr_ptr_u32, 4,
       "fn __call3_ptr_ptr_u32(fptr, a, b, c)",
       "Call fptr(ptr, ptr, u32) and return a native pointer handle.")
RT_DEF("__call4", rt_call4, 5, "fn __call4(fptr, a, b, c, d)",
       "Call fptr with 4 args.")
RT_DEF("__call4_void", rt_call4_void, 5, "fn __call4_void(fptr, a, b, c, d)",
       "Call fptr with four arguments and no return value.")
RT_DEF("__call4_ptr", rt_call4_ptr, 5, "fn __call4_ptr(fptr, a, b, c, d)",
       "Call fptr with 4 args and return a native pointer handle.")
RT_DEF("__call3_ptr_u64_ptr_i32", rt_call3_ptr_u64_ptr_i32, 4,
       "fn __call3_ptr_u64_ptr_i32(fptr, a, b, c)",
       "Call fptr(ptr, u64, ptr) and return i32.")
RT_DEF("__call4_ptr_ptr_ptr_ptr_i32", rt_call4_ptr_ptr_ptr_ptr_i32, 5,
       "fn __call4_ptr_ptr_ptr_ptr_i32(fptr, a, b, c, d)",
       "Call fptr(ptr, ptr, ptr, ptr) and return i32.")
RT_DEF("__call4_ptr_u32_u64_ptr_i32", rt_call4_ptr_u32_u64_ptr_i32, 5,
       "fn __call4_ptr_u32_u64_ptr_i32(fptr, a, b, c, d)",
       "Call fptr(ptr, u32, u64, ptr) and return i32.")
RT_DEF("__call4_ptr_u64_ptr_ptr_i32", rt_call4_ptr_u64_ptr_ptr_i32, 5,
       "fn __call4_ptr_u64_ptr_ptr_i32(fptr, a, b, c, d)",
       "Call fptr(ptr, u64, ptr, ptr) and return i32.")
RT_DEF("__call4_ptr_ptr_ptr_u64_i32", rt_call4_ptr_ptr_ptr_u64_i32, 5,
       "fn __call4_ptr_ptr_ptr_u64_i32(fptr, a, b, c, d)",
       "Call fptr(ptr, ptr, ptr, u64) and return i32.")
RT_DEF("__call1_f32_void", rt_call1_f32_void, 2, "fn __call1_f32_void(fptr, a)",
       "Call fptr with 1 float arg.")
RT_DEF("__call2_f32_void", rt_call2_f32_void, 3,
       "fn __call2_f32_void(fptr, a, b)", "Call fptr with 2 float args.")
RT_DEF("__call3_f32_void", rt_call3_f32_void, 4,
       "fn __call3_f32_void(fptr, a, b, c)", "Call fptr with 3 float args.")
RT_DEF("__call4_f32_void", rt_call4_f32_void, 5,
       "fn __call4_f32_void(fptr, a, b, c, d)", "Call fptr with 4 float args.")
RT_DEF("__call4_ptr_ptr_ptr_ptr_void", rt_call4_ptr_ptr_ptr_ptr_void, 5,
       "fn __call4_ptr_ptr_ptr_ptr_void(fptr, a, b, c, d)",
       "Call fptr(ptr, ptr, ptr, ptr) and return no value.")
RT_DEF("__call5", rt_call5, 6, "fn __call5(fptr, a, b, c, d, e)",
       "Call fptr with 5 args.")
RT_DEF("__call5_void", rt_call5_void, 6, "fn __call5_void(fptr, a, b, c, d, e)",
       "Call fptr with five arguments and no return value.")
RT_DEF("__call6_void", rt_call6_void, 7,
       "fn __call6_void(fptr, a, b, c, d, e, g)",
       "Call fptr with six arguments and no return value.")
RT_DEF("__call5_ptr", rt_call5_ptr, 6, "fn __call5_ptr(fptr, a, b, c, d, e)",
       "Call fptr with 5 args and return a native pointer handle.")
RT_DEF("__call5_ptr_ptr_ptr_u64_i32_i32", rt_call5_ptr_ptr_ptr_u64_i32_i32, 6,
       "fn __call5_ptr_ptr_ptr_u64_i32_i32(fptr, a, b, c, d, e)",
       "Call fptr(ptr, ptr, ptr, u64, i32) and return i32.")
RT_DEF("__call6", rt_call6, 7, "fn __call6(fptr, a, b, c, d, e, f)",
       "Call fptr with 6 args.")
RT_DEF("__call7", rt_call7, 8, "fn __call7(fptr, ...)",
       "Call fptr with 7 args.")
RT_DEF("__call7_void", rt_call7_void, 8, "fn __call7_void(fptr, ...)",
       "Call fptr with seven arguments and no return value.")
RT_DEF("__call8_void", rt_call8_void, 9, "fn __call8_void(fptr, ...)",
       "Call fptr with eight arguments and no return value.")
RT_DEF("__call8", rt_call8, 9, "fn __call8(fptr, ...)",
       "Call fptr with 8 args.")
RT_DEF("__call9", rt_call9, 10, "fn __call9(fptr, ...)",
       "Call fptr with 9 args.")
RT_DEF("__call9_void", rt_call9_void, 10, "fn __call9_void(fptr, ...)",
       "Call fptr with nine arguments and no return value.")
RT_DEF("__call10_void", rt_call10_void, 11, "fn __call10_void(fptr, ...)",
       "Call fptr with ten arguments and no return value.")
RT_DEF("__call10", rt_call10, 11, "fn __call10(fptr, ...)",
       "Call fptr with 10 args.")
RT_DEF("__call11", rt_call11, 12, "fn __call11(fptr, ...)",
       "Call fptr with 11 args.")
RT_DEF("__call12", rt_call12, 13, "fn __call12(fptr, ...)",
       "Call fptr with 12 args.")
RT_DEF("__call13", rt_call13, 14, "fn __call13(fptr, ...)",
       "Call fptr with 13 args.")
RT_DEF("__call14", rt_call14, 15, "fn __call14(fptr, ...)",
       "Call fptr with 14 args.")
RT_DEF("__call15", rt_call15, 16, "fn __call15(fptr, ...)",
       "Call fptr with 15 args.")
RT_DEF("__set_args", rt_set_args, 3, "fn __set_args(ac, av, ep)",
       "Initialize command line arguments.")
RT_DEF("__parse_ast", rt_parse_ast, 1, "fn __parse_ast(s)",
       "Parses a string into an AST object.")
RT_DEF("__parse_ast_snapshot", rt_parse_ast_snapshot, 1,
       "fn __parse_ast_snapshot(s)",
       "Parses a string into a versioned AST snapshot with source origins.")
RT_DEF("__parse_ast_raw", rt_parse_ast_raw, 1, "fn __parse_ast_raw(s)",
       "Parses a string into an AST object without desugaring compound "
       "assignments.")
RT_DEF("__globals", rt_globals_get, 0, "fn __globals()",
       "Returns the pointer to the global variables table.")
RT_DEF("__set_globals", rt_globals_set, 1, "fn __set_globals(p)",
       "Sets the pointer to the global variables table.")
RT_DEF("__fix_fn_ptr", rt_fix_fn_ptr, 1, "fn __fix_fn_ptr(fn)",
       "Internal: canonicalize runtime function pointers for execution.")
RT_DEF("__panic", rt_panic, 1, "fn __panic(msg)", "Panics with a message.")
RT_DEF("__breakpoint", rt_breakpoint, 0, "fn __breakpoint()",
       "Triggers a debugger breakpoint trap on the current architecture.")
RT_DEF("__set_panic_env", rt_set_panic_env, 1, "fn __set_panic_env(e)",
       "Internal: sets panic jump environment.")
RT_DEF("__clear_panic_env", rt_clear_panic_env, 0, "fn __clear_panic_env()",
       "Internal: clears panic jump environment.")
RT_DEF("__jmpbuf_size", rt_jmpbuf_size, 0, "fn __jmpbuf_size()",
       "Internal: returns size of jmp_buf.")
RT_DEF("__jmpbuf_align", rt_jmpbuf_align, 0, "fn __jmpbuf_align()",
       "Internal: returns alignment of jmp_buf.")
RT_DEF("__get_panic_val", rt_get_panic_val, 0, "fn __get_panic_val()",
       "Internal: returns the panic message.")
RT_DEF("__index_read_probe_enabled", rt_index_read_probe_enabled, 0,
       "fn __index_read_probe_enabled()",
       "Internal: returns true when index parity probe logging is enabled.")
RT_DEF("__index_read_probe", rt_index_read_probe, 3,
       "fn __index_read_probe(tag, idx, path)",
       "Internal: debug parity hook for indexed reads (path: 0 slow, 1 fast).")
RT_DEF("__trace_loc", rt_trace_loc, 3, "fn __trace_loc(file, line, col) int",
       "Internal: record the last executed source location.")
RT_DEF("__trace_func", rt_trace_func, 1, "fn __trace_func(name) int",
       "Internal: record the current function name.")
RT_DEF("__trace_enter", rt_trace_enter, 3,
       "fn __trace_enter(func, file, line) int",
       "Internal: push function onto call stack and record entry.")
RT_DEF("__trace_arg_tagged", rt_trace_arg_tagged, 1,
       "fn __trace_arg_tagged(value)",
       "Internal: record a tagged call argument when value tracing is enabled.")
RT_DEF("__trace_arg_i64", rt_trace_arg_i64, 1, "fn __trace_arg_i64(value)",
       "Internal: record a raw signed integer call argument.")
RT_DEF("__trace_arg_f64_bits", rt_trace_arg_f64_bits, 1,
       "fn __trace_arg_f64_bits(bits)",
       "Internal: record an IEEE-754 f64 call argument.")
RT_DEF_F64("__trace_arg_f64", rt_trace_arg_f64, 1, "fn __trace_arg_f64(value)",
           "Internal: record an f64 call argument from the native FP ABI.")
RT_DEF("__trace_count", rt_trace_count, 1, "fn __trace_count(func) int",
       "Returns the current execution count for a traced function.")
RT_DEF("__trace_inclusive_ns", rt_trace_inclusive_ns, 1,
       "fn __trace_inclusive_ns(func) int",
       "Returns inclusive execution time in nanoseconds for a function.")
RT_DEF("__trace_exclusive_ns", rt_trace_exclusive_ns, 1,
       "fn __trace_exclusive_ns(func) int",
       "Returns exclusive execution time in nanoseconds for a function.")
RT_DEF("__trace_cpu_ns", rt_trace_cpu_ns, 1, "fn __trace_cpu_ns(func) int",
       "Returns inclusive thread CPU time in nanoseconds for a function.")
RT_DEF("__trace_exclusive_cpu_ns", rt_trace_exclusive_cpu_ns, 1,
       "fn __trace_exclusive_cpu_ns(func) int",
       "Returns exclusive thread CPU time in nanoseconds for a function.")
RT_DEF("__trace_sampled_rss_delta", rt_trace_sampled_rss_delta, 1,
       "fn __trace_sampled_rss_delta(func) int",
       "Returns positive process RSS change sampled across function calls.")
RT_DEF("__trace_sampled_rss_peak", rt_trace_sampled_rss_peak, 1,
       "fn __trace_sampled_rss_peak(func) int",
       "Returns the largest positive process RSS change sampled across calls.")
RT_DEF(
    "__trace_allocations", rt_trace_allocations, 1,
    "fn __trace_allocations(func) int",
    "Returns allocator calls observed while a function and its children ran.")
RT_DEF("__gc_stat", rt_gc_stat, 1, "fn __gc_stat(metric) int",
       "Returns a managed heap/collector statistic by stable metric index.")
RT_DEF("__heap_collect", rt_heap_collect, 1, "fn __heap_collect(mode) int",
       "Frees unreachable lists, dicts and strings at a frame boundary "
       "(0 = when due, 1 = now, 2 = full); returns the bytes freed.")
RT_DEF("__gc_tag_bytes", rt_gc_tag_bytes, 1, "fn __gc_tag_bytes(tag) int",
       "Returns allocated managed heap payload bytes for a runtime tag.")
RT_DEF("__runtime_alloc_count", rt_runtime_alloc_count, 0,
       "fn __runtime_alloc_count() int",
       "Returns the total managed and GC heap allocation call count.")
RT_DEF("__runtime_realloc_count", rt_runtime_realloc_count, 0,
       "fn __runtime_realloc_count() int",
       "Returns the managed heap reallocation call count.")
RT_DEF("__request_native_oracle", rt_request_native_oracle, 0,
       "fn __request_native_oracle() int",
       "In a #main self-test, request a native-vs-VM result oracle check.")
RT_DEF("__request_tv_checks", rt_request_tv_checks, 1,
       "fn __request_tv_checks(trials) int",
       "In a #main self-test, request typed-value checks for NYIR passes.")
RT_DEF("__trace_reset", rt_trace_reset, 0, "fn __trace_reset() int",
       "Resets per-function execution counters.")
RT_DEF("__trace_exit", rt_trace_exit, 0, "fn __trace_exit() int",
       "Internal: pop function from call stack.")
RT_DEF("__trace_ret_void", rt_trace_ret_void, 0, "fn __trace_ret_void() int",
       "Internal: trace a return without a printable value.")
RT_DEF("__trace_ret_tagged", rt_trace_ret_tagged, 1, "fn __trace_ret_tagged(v)",
       "Internal: trace a tagged return value.")
RT_DEF("__trace_ret_i64", rt_trace_ret_i64, 1, "fn __trace_ret_i64(v)",
       "Internal: trace a signed integer return value.")
RT_DEF("__trace_ret_u64", rt_trace_ret_u64, 1, "fn __trace_ret_u64(v)",
       "Internal: trace an unsigned integer return value.")
RT_DEF("__trace_ret_bool", rt_trace_ret_bool, 1, "fn __trace_ret_bool(v)",
       "Internal: trace a bool return value.")
RT_DEF("__trace_ret_ptr", rt_trace_ret_ptr, 1, "fn __trace_ret_ptr(v)",
       "Internal: trace a pointer return value.")
RT_DEF("__trace_ret_f64_bits", rt_trace_ret_f64_bits, 1,
       "fn __trace_ret_f64_bits(v)",
       "Internal: trace an f64 return value encoded as IEEE bits.")
RT_DEF("__trace_dump", rt_trace_dump, 1, "fn __trace_dump(n) int",
       "Internal: dump recent trace entries.")
RT_DEF("__get_backtrace", rt_get_backtrace, 1, "fn __get_backtrace(n)",
       "Returns the current Nytrix backtrace as a list of [file, line, col, "
       "func] frames.")
RT_DEF("__push_defer", rt_push_defer, 2, "fn __push_defer(f, e)",
       "Internal: push defer.")
RT_DEF("__push_defer_owned", rt_push_defer_owned, 2,
       "fn __push_defer_owned(f, e)",
       "Internal: push defer whose environment is freed after it runs.")
RT_DEF("__pop_run_defer", rt_pop_run_defer, 0, "fn __pop_run_defer()",
       "Internal: pop and run one defer.")
RT_DEF("__run_defers_to", rt_run_defers_to, 1, "fn __run_defers_to(n)",
       "Internal: run defers.")

RT_DEF("__argc", rt_argc, 0, "fn __argc()",
       "Returns the number of command-line arguments.")
RT_DEF("__argvp", rt_argvp, 0, "fn __argvp()", "Returns the raw argv pointer.")
RT_DEF("__argv", rt_argv, 1, "fn __argv(i)",
       "Returns the command-line argument string, or an empty string when i is "
       "out of range.")
RT_DEF("__envc", rt_envc, 0, "fn __envc()",
       "Returns the number of environment variables.")
RT_DEF("__envp", rt_envp, 0, "fn __envp()",
       "Returns the raw environment variables pointer.")
RT_DEF(
    "__env_get", rt_env_get, 1, "fn __env_get(key)",
    "Returns an environment value as a native-safe string, or nil when absent.")
RT_DEF("__argv_get", rt_argv_get, 1, "fn __argv_get(i)",
       "Returns argv index i using the native raw-index ABI, or an empty "
       "string when out of range.")
RT_DEF("__envc_raw", rt_envc_raw, 0, "fn __envc_raw()",
       "Returns the environment count using the native raw integer ABI.")
RT_DEF("__errno", rt_errno, 0, "fn __errno()", "Returns the last error number.")
RT_DEF("__result_ok", rt_result_ok, 1, "fn __result_ok(v)",
       "Creates an Ok result.")
RT_DEF("__result_err", rt_result_err, 1, "fn __result_err(e)",
       "Creates an Err result.")
RT_DEF("__is_ok", rt_is_ok, 1, "fn __is_ok(v)",
       "Checks if value is an Ok result.")
RT_DEF("__is_err", rt_is_err, 1, "fn __is_err(v)",
       "Checks if value is an Err result.")
RT_DEF("__unwrap", rt_unwrap, 1, "fn __unwrap(v)",
       "Unwraps a Result or returns the value.")
RT_DEF("__result_unwrap_raw", rt_result_unwrap_raw, 1,
       "fn __result_unwrap_raw(v)",
       "Unwraps a Result and decodes a scalar payload at the native boundary.")

RT_DEF("__thread_spawn_raw", rt_thread_spawn_raw, 2,
       "fn __thread_spawn_raw(fn, arg)",
       "Spawns an LLVM-free native callback with raw arguments.")

RT_DEF("__thread_spawn", rt_thread_spawn, 2, "fn __thread_spawn(fn, arg)",
       "Spawns a new thread.")
RT_DEF("__thread_spawn_call", rt_thread_spawn_call_argv, 3,
       "fn __thread_spawn_call(fn, argc, argv)",
       "Spawns a new thread and invokes fn with argc arguments from argv.")
RT_DEF("__thread_spawn_call_abi", rt_thread_spawn_call_abi, 5,
       "fn __thread_spawn_call_abi(fn, argc, argv, raw_fn, result_kind)",
       "Spawns a thread using explicit callback and result ABI flags.")
RT_DEF("__thread_launch_call", rt_thread_launch_call_argv, 3,
       "fn __thread_launch_call(fn, argc, argv)",
       "Launches a detached thread and invokes fn with argc arguments.")
RT_DEF("__thread_launch_call_abi", rt_thread_launch_call_abi, 5,
       "fn __thread_launch_call_abi(fn, argc, argv, raw_fn, result_kind)",
       "Launches a thread using explicit callback and result ABI flags.")
RT_DEF("__thread_join", rt_thread_join, 1, "fn __thread_join(t)",
       "Joins a thread.")
RT_DEF("__mutex_new", rt_mutex_new, 0, "fn __mutex_new()",
       "Creates a new mutex.")
RT_DEF("__mutex_lock64", rt_mutex_lock64, 1, "fn __mutex_lock64(m)",
       "Locks a mutex.")
RT_DEF("__mutex_unlock64", rt_mutex_unlock64, 1, "fn __mutex_unlock64(m)",
       "Unlocks a mutex.")
RT_DEF("__mutex_free", rt_mutex_free, 1, "fn __mutex_free(m)", "Frees a mutex.")

RT_DEF("__to_str", rt_to_str, 1, "fn __to_str(v)",
       "Converts primitive to string.")
RT_DEF("__cstr_to_str", rt_cstr_to_str, 1, "fn __cstr_to_str(p)",
       "Copies a native NUL-terminated C string into a Nytrix string.")
RT_DEF("__cstr_to_str_len", rt_cstr_to_str_len, 2, "fn __cstr_to_str_len(p, n)",
       "Copies exactly n bytes (NULs included) into a Nytrix string.")
RT_DEF("__str_concat", rt_str_concat, 2, "fn __str_concat(a, b)",
       "Concatenates two strings.")
RT_DEF("__str_builder_new", rt_str_builder_new, 1, "fn __str_builder_new(cap)",
       "Creates an internal string builder.")
RT_DEF("__str_builder_append", rt_str_builder_append, 2,
       "fn __str_builder_append(builder, value)",
       "Appends a value to an internal string builder.")
RT_DEF("__str_builder_append_byte", rt_str_builder_append_byte, 2,
       "fn __str_builder_append_byte(builder, byte)",
       "Appends one raw byte to an internal string builder.")
RT_DEF("__str_builder_to_str", rt_str_builder_to_str, 1,
       "fn __str_builder_to_str(builder)",
       "Finishes an internal string builder as a string.")
RT_DEF("__str_builder_free", rt_str_builder_free, 1,
       "fn __str_builder_free(builder)", "Frees an internal string builder.")
RT_DEF("__str_hash", rt_str_hash, 1, "fn __str_hash(s)",
       "Hashes a Nytrix string for dictionaries.")
RT_DEF("__str_eq", rt_str_eq, 2, "fn __str_eq(a, b)",
       "Compares two Nytrix strings byte-wise.")
RT_DEF("__proof_cert_digest", rt_proof_cert_digest, 4,
       "fn __proof_cert_digest(canonical, module_version, dependency_digest, "
       "checker_version)",
       "Computes the compact proof-certificate envelope digest.")
RT_DEF("__proof_cert_check", rt_proof_cert_check, 10,
       "fn __proof_cert_check(canonical, digest, module_version, "
       "dependency_digest, checker_version, max_variables, max_nodes, "
       "max_depth, max_steps, max_memory)",
       "Checks a canonical propositional certificate under explicit node, "
       "variable-metadata, depth, step, and working-set-cell budgets.")
RT_DEF("__proof_policy_solve", rt_proof_policy_solve, 6,
       "fn __proof_policy_solve(canonical, ranges, mode, max_vars, "
       "max_cons, max_depth)",
       "Runs the bounded proof kernels over a canonical obligation and "
       "answers \"proved\", \"refuted:<bindings>\", or \"unknown:<reason>\"; "
       "unknown is a decision, never false.")
RT_DEF("__proof_policy_check", rt_proof_policy_check, 2,
       "fn __proof_policy_check(obligation, certificate)",
       "Independent bounded certificate checker: re-derives the verdict "
       "from the obligation and rejects malformed or mutated certificates.")
RT_DEF("__proof_policy_digest_hex", rt_proof_policy_digest_hex, 1,
       "fn __proof_policy_digest_hex(text)",
       "Obligation digest as 16 lowercase hex digits; certificates bind to "
       "obligations through it.")
RT_DEF("__memcpy", rt_memcpy, 3, "fn __memcpy(d, s, n)",
       "Copies n bytes from s to d.")
RT_DEF("__memcmp", rt_memcmp, 3, "fn __memcmp(a, b, n)",
       "Compares n bytes of a and b.")
RT_DEF("rt_memcpy_raw", rt_memcpy_raw, 3, "fn rt_memcpy_raw(d, s, n)",
       "Native raw-ABI byte copy bridge.")
RT_DEF("rt_memset_raw", rt_memset_raw, 3, "fn rt_memset_raw(p, v, n)",
       "Native raw-ABI byte fill bridge.")
RT_DEF("rt_secure_zero_raw", rt_secure_zero_raw, 2,
       "fn rt_secure_zero_raw(p, n)",
       "Wipes n bytes through volatile stores; cannot be removed as dead stores.")
RT_DEF("__copy_strided32", rt_copy_strided32, 6,
       "fn __copy_strided32(dst, dst_stride, src, src_stride, count, words)",
       "Copies `words` 32-bit lanes per record between strided buffers; "
       "validates both spans once. Returns 1, or 0 when a span is invalid.")
RT_DEF("__copy_uint_strided", rt_copy_uint_strided, 6,
       "fn __copy_uint_strided(dst, dst_width, src, src_stride, src_width, count)",
       "Converts strided 1/2/4-byte unsigned integers into a contiguous "
       "1/2/4-byte array; validates both spans once.")
RT_DEF("__fill_strided32", rt_fill_strided32, 4,
       "fn __fill_strided32(dst, dst_stride, count, bits)",
       "Writes one 32-bit value into each strided record.")
RT_DEF("__axpy_strided3_f32", rt_axpy_strided3_f32, 6,
       "fn __axpy_strided3_f32(dst, dst_stride, src, src_stride, count, w_bits)",
       "Adds w times each strided xyz f32 triple of src to dst (w as f32 bits).")
RT_DEF("__normalize_strided3_f32", rt_normalize_strided3_f32, 3,
       "fn __normalize_strided3_f32(dst, dst_stride, count)",
       "Normalizes the x, y, z f32 triple of each strided record in place.")
RT_DEF("__bounds_strided3_f32", rt_bounds_strided3_f32, 4,
       "fn __bounds_strided3_f32(src, src_stride, count, out_f64_ptr)",
       "Computes min/max bounds of strided xyz f32 triples.")
RT_DEF("rt_copy_strided32_raw", rt_copy_strided32_raw, 6,
       "fn rt_copy_strided32_raw(dst, dst_stride, src, src_stride, count, words)",
       "Native raw-ABI strided 32-bit lane copy.")
RT_DEF("rt_copy_uint_strided_raw", rt_copy_uint_strided_raw, 6,
       "fn rt_copy_uint_strided_raw(dst, dst_width, src, src_stride, src_width, count)",
       "Native raw-ABI strided unsigned integer conversion.")
RT_DEF("rt_fill_strided32_raw", rt_fill_strided32_raw, 4,
       "fn rt_fill_strided32_raw(dst, dst_stride, count, bits)",
       "Native raw-ABI strided 32-bit fill.")
RT_DEF("rt_axpy_strided3_f32_raw", rt_axpy_strided3_f32_raw, 6,
       "fn rt_axpy_strided3_f32_raw(dst, dst_stride, src, src_stride, count, w_bits)",
       "Native raw-ABI strided xyz f32 multiply-add.")
RT_DEF("rt_normalize_strided3_f32_raw", rt_normalize_strided3_f32_raw, 3,
       "fn rt_normalize_strided3_f32_raw(dst, dst_stride, count)",
       "Native raw-ABI strided xyz f32 normalization.")
RT_DEF("rt_bounds_strided3_f32_raw", rt_bounds_strided3_f32_raw, 4,
       "fn rt_bounds_strided3_f32_raw(src, src_stride, count, out_f64_ptr)",
       "Native raw-ABI strided xyz f32 bounds computation.")
RT_DEF("rt_memcmp_raw", rt_memcmp_raw, 3, "fn rt_memcmp_raw(a, b, n)",
       "Native raw-ABI byte comparison bridge.")
RT_DEF("__memset", rt_memset, 3, "fn __memset(p, v, n)",
       "Sets n bytes of p to v.")
RT_DEF("__rand64", rt_rand64, 0, "fn __rand64()",
       "Returns a random 64-bit integer.")
RT_DEF("__srand", rt_srand, 1, "fn __srand(s)",
       "Seeds the random number generator.")
RT_DEF("__copy_mem", rt_copy_mem, 3, "fn __copy_mem(d, s, n)",
       "Copies n bytes from s to d (llvm intrinsic).")
RT_DEF("__copy_mem_raw", rt_copy_mem_raw, 3, "fn __copy_mem_raw(d, s, n)",
       "Copies n raw-count bytes from s to d.")
RT_DEF("__simd_mat4_mul", rt_simd_mat4_mul, 3, "fn __simd_mat4_mul(a, b, out)",
       "SIMD-accelerated 4x4 column-major float matrix multiply "
       "(SSE2/NEON/scalar).")
RT_DEF("__simd_mat4_mul_ptr", rt_simd_mat4_mul_ptr, 3,
       "fn __simd_mat4_mul_ptr(a_ptr, b_ptr, out_ptr)",
       "SIMD-accelerated 4x4 float matrix multiply using raw pointers.")
RT_DEF("__simmd_has_feature", rt_simmd_has_feature, 1,
       "fn __simmd_has_feature(name)",
       "Returns true when the host/runtime supports a named SIMD or "
       "instruction feature.")
RT_DEF("__simmd_sha256_block", rt_simmd_sha256_block, 2,
       "fn __simmd_sha256_block(state, block)",
       "Processes one SHA-256 block using the best available implementation.")
RT_DEF("__simmd_sha256_blocks", rt_simmd_sha256_blocks, 3,
       "fn __simmd_sha256_blocks(state, blocks, count)",
       "Processes multiple SHA-256 blocks using the best available "
       "implementation.")
RT_DEF("__simmd_sha256_digest_mem", rt_simmd_sha256_digest_mem, 2,
       "fn __simmd_sha256_digest_mem(data, len)",
       "Computes SHA-256 over contiguous bytes and returns a 32-byte list.")
RT_DEF("__simmd_sha256_digest_mem_into", rt_simmd_sha256_digest_mem_into, 3,
       "fn __simmd_sha256_digest_mem_into(data, len, out)",
       "Writes SHA-256 over contiguous bytes into a mutable 32-byte buffer.")
RT_DEF("__simmd_sha256_hmac_values", rt_simmd_sha256_hmac_values, 2,
       "fn __simmd_sha256_hmac_values(key, data)",
       "Computes HMAC-SHA256 over byte strings or integer-byte sequences.")
RT_DEF("__simmd_sha256_hmac_bytes", rt_simmd_sha256_hmac_bytes, 2,
       "fn __simmd_sha256_hmac_bytes(key, data)",
       "Computes HMAC-SHA256 and returns a mutable byte buffer.")
RT_DEF("__simmd_pbkdf2_sha256_values", rt_simmd_pbkdf2_sha256_values, 3,
       "fn __simmd_pbkdf2_sha256_values(any key, any salt, any iterations)",
       "Computes one 32-byte PBKDF2-HMAC-SHA256 key.")
RT_DEF("__simmd_popcnt64", rt_simmd_popcnt64, 1, "fn __simmd_popcnt64(x)",
       "Counts set bits in a 64-bit integer.")
RT_DEF("__simmd_ctz64", rt_simmd_ctz64, 1, "fn __simmd_ctz64(x)",
       "Counts trailing zero bits in a 64-bit integer; returns 64 for zero.")
RT_DEF("__simmd_clz64", rt_simmd_clz64, 1, "fn __simmd_clz64(x)",
       "Counts leading zero bits in a 64-bit integer; returns 64 for zero.")
RT_DEF("__simmd_bswap64", rt_simmd_bswap64, 1, "fn __simmd_bswap64(x)",
       "Byte-swaps a 64-bit integer.")
RT_DEF("__simmd_popcnt32", rt_simmd_popcnt32, 1, "fn __simmd_popcnt32(x)",
       "Counts set bits in a 32-bit integer.")
RT_DEF("__simmd_ctz32", rt_simmd_ctz32, 1, "fn __simmd_ctz32(x)",
       "Counts trailing zero bits in a 32-bit integer; returns 32 for zero.")
RT_DEF("__simmd_clz32", rt_simmd_clz32, 1, "fn __simmd_clz32(x)",
       "Counts leading zero bits in a 32-bit integer; returns 32 for zero.")
RT_DEF("__simmd_bswap32", rt_simmd_bswap32, 1, "fn __simmd_bswap32(x)",
       "Byte-swaps a 32-bit integer.")
RT_DEF("__simmd_rotl32", rt_simmd_rotl32, 2, "fn __simmd_rotl32(x, k)",
       "Rotates a 32-bit integer left by k bits.")
RT_DEF("__simmd_rotr32", rt_simmd_rotr32, 2, "fn __simmd_rotr32(x, k)",
       "Rotates a 32-bit integer right by k bits.")
RT_DEF("__simmd_rotl64", rt_simmd_rotl64, 2, "fn __simmd_rotl64(x, k)",
       "Rotates a 64-bit integer left by k bits.")
RT_DEF("__simmd_rotr64", rt_simmd_rotr64, 2, "fn __simmd_rotr64(x, k)",
       "Rotates a 64-bit integer right by k bits.")
RT_DEF("__simmd_prefetch", rt_simmd_prefetch, 3,
       "fn __simmd_prefetch(ptr, rw, locality)",
       "Issues a CPU prefetch hint for a raw pointer.")
RT_DEF("__simmd_pause", rt_simmd_pause, 0, "fn __simmd_pause()",
       "Issues a spin-wait pause/yield instruction where supported.")
RT_DEF("__simmd_lfence", rt_simmd_lfence, 0, "fn __simmd_lfence()",
       "Issues a load/acquire fence.")
RT_DEF("__simmd_sfence", rt_simmd_sfence, 0, "fn __simmd_sfence()",
       "Issues a store/release fence.")
RT_DEF("__simmd_mfence", rt_simmd_mfence, 0, "fn __simmd_mfence()",
       "Issues a full memory fence.")
RT_DEF("__simmd_rdtsc", rt_simmd_rdtsc, 0, "fn __simmd_rdtsc()",
       "Reads the x86 TSC when available; returns 0 on unsupported targets.")
RT_DEF(
    "__simmd_crc32_u8", rt_simmd_crc32_u8, 2, "fn __simmd_crc32_u8(crc, byte)",
    "Updates a CRC32C accumulator with one byte, using SSE4.2 when available.")
RT_DEF("__simmd_crc32_u64", rt_simmd_crc32_u64, 2,
       "fn __simmd_crc32_u64(crc, word)",
       "Updates a CRC32C accumulator with one little-endian 64-bit word.")
RT_DEF("__simmd_pext64", rt_simmd_pext64, 2, "fn __simmd_pext64(x, mask)",
       "Parallel bit extract, using BMI2 when available.")
RT_DEF("__simmd_pdep64", rt_simmd_pdep64, 2, "fn __simmd_pdep64(x, mask)",
       "Parallel bit deposit, using BMI2 when available.")
RT_DEF("__simmd_clmul64_lo", rt_simmd_clmul64_lo, 2,
       "fn __simmd_clmul64_lo(x, y)",
       "Low 64 bits of carry-less 64x64 GF(2) multiplication.")
RT_DEF("__simmd_clmul64_hi", rt_simmd_clmul64_hi, 2,
       "fn __simmd_clmul64_hi(x, y)",
       "High 64 bits of carry-less 64x64 GF(2) multiplication.")
RT_DEF("__simmd_u8x16_xor_ptr", rt_simmd_u8x16_xor_ptr, 3,
       "fn __simmd_u8x16_xor_ptr(a, b, out)",
       "Unaligned 16-byte vector XOR from raw pointers.")
RT_DEF("__simmd_u8x16_and_ptr", rt_simmd_u8x16_and_ptr, 3,
       "fn __simmd_u8x16_and_ptr(a, b, out)",
       "Unaligned 16-byte vector AND from raw pointers.")
RT_DEF("__simmd_u8x16_or_ptr", rt_simmd_u8x16_or_ptr, 3,
       "fn __simmd_u8x16_or_ptr(a, b, out)",
       "Unaligned 16-byte vector OR from raw pointers.")
RT_DEF("__simmd_u8x16_add_ptr", rt_simmd_u8x16_add_ptr, 3,
       "fn __simmd_u8x16_add_ptr(a, b, out)",
       "Unaligned 16-byte vector wrapping add from raw pointers.")
RT_DEF("__simmd_u8x16_sub_ptr", rt_simmd_u8x16_sub_ptr, 3,
       "fn __simmd_u8x16_sub_ptr(a, b, out)",
       "Unaligned 16-byte vector wrapping subtract from raw pointers.")
RT_DEF("__simmd_u8x16_cmpeq_mask_ptr", rt_simmd_u8x16_cmpeq_mask_ptr, 2,
       "fn __simmd_u8x16_cmpeq_mask_ptr(a, b)",
       "Returns a 16-bit lane equality mask for two unaligned byte vectors.")
RT_DEF("__simmd_u8x16_shuffle_ptr", rt_simmd_u8x16_shuffle_ptr, 3,
       "fn __simmd_u8x16_shuffle_ptr(a, mask, out)",
       "Unaligned byte-lane shuffle with SSSE3/NEON/scalar semantics.")
RT_DEF("__simmd_u16x8_add_ptr", rt_simmd_u16x8_add_ptr, 3,
       "fn __simmd_u16x8_add_ptr(a, b, out)",
       "Unaligned 8-lane u16 vector wrapping add from raw pointers.")
RT_DEF("__simmd_u16x8_sub_ptr", rt_simmd_u16x8_sub_ptr, 3,
       "fn __simmd_u16x8_sub_ptr(a, b, out)",
       "Unaligned 8-lane u16 vector wrapping subtract from raw pointers.")
RT_DEF("__simmd_u16x8_mullo_ptr", rt_simmd_u16x8_mullo_ptr, 3,
       "fn __simmd_u16x8_mullo_ptr(a, b, out)",
       "Unaligned 8-lane u16 vector low-half multiply from raw pointers.")
RT_DEF("__simmd_i32x4_add_ptr", rt_simmd_i32x4_add_ptr, 3,
       "fn __simmd_i32x4_add_ptr(a, b, out)",
       "Unaligned 4-lane i32 vector add from raw pointers.")
RT_DEF("__simmd_i32x4_sub_ptr", rt_simmd_i32x4_sub_ptr, 3,
       "fn __simmd_i32x4_sub_ptr(a, b, out)",
       "Unaligned 4-lane i32 vector subtract from raw pointers.")
RT_DEF("__simmd_i32x4_mullo_ptr", rt_simmd_i32x4_mullo_ptr, 3,
       "fn __simmd_i32x4_mullo_ptr(a, b, out)",
       "Unaligned 4-lane i32 vector low-half multiply from raw pointers.")
RT_DEF("__simmd_i32x4_xor_ptr", rt_simmd_i32x4_xor_ptr, 3,
       "fn __simmd_i32x4_xor_ptr(a, b, out)",
       "Unaligned 4-lane i32 vector XOR from raw pointers.")
RT_DEF("__simmd_u32x4_and_ptr", rt_simmd_u32x4_and_ptr, 3,
       "fn __simmd_u32x4_and_ptr(a, b, out)",
       "Unaligned 4-lane u32 vector AND from raw pointers.")
RT_DEF("__simmd_u32x4_or_ptr", rt_simmd_u32x4_or_ptr, 3,
       "fn __simmd_u32x4_or_ptr(a, b, out)",
       "Unaligned 4-lane u32 vector OR from raw pointers.")
RT_DEF("__simmd_u64x2_add_ptr", rt_simmd_u64x2_add_ptr, 3,
       "fn __simmd_u64x2_add_ptr(a, b, out)",
       "Unaligned 2-lane u64 vector wrapping add from raw pointers.")
RT_DEF("__simmd_u64x2_xor_ptr", rt_simmd_u64x2_xor_ptr, 3,
       "fn __simmd_u64x2_xor_ptr(a, b, out)",
       "Unaligned 2-lane u64 vector XOR from raw pointers.")
RT_DEF("__simmd_u64x2_and_ptr", rt_simmd_u64x2_and_ptr, 3,
       "fn __simmd_u64x2_and_ptr(a, b, out)",
       "Unaligned 2-lane u64 vector AND from raw pointers.")
RT_DEF("__simmd_u64x2_or_ptr", rt_simmd_u64x2_or_ptr, 3,
       "fn __simmd_u64x2_or_ptr(a, b, out)",
       "Unaligned 2-lane u64 vector OR from raw pointers.")
RT_DEF("__simmd_f32x4_add_ptr", rt_simmd_f32x4_add_ptr, 3,
       "fn __simmd_f32x4_add_ptr(a, b, out)",
       "Unaligned 4-lane f32 vector add from raw pointers.")
RT_DEF("__simmd_f32x4_sub_ptr", rt_simmd_f32x4_sub_ptr, 3,
       "fn __simmd_f32x4_sub_ptr(a, b, out)",
       "Unaligned 4-lane f32 vector subtract from raw pointers.")
RT_DEF("__simmd_f32x4_mul_ptr", rt_simmd_f32x4_mul_ptr, 3,
       "fn __simmd_f32x4_mul_ptr(a, b, out)",
       "Unaligned 4-lane f32 vector multiply from raw pointers.")
RT_DEF("__simmd_f32x4_div_ptr", rt_simmd_f32x4_div_ptr, 3,
       "fn __simmd_f32x4_div_ptr(a, b, out)",
       "Unaligned 4-lane f32 vector divide from raw pointers.")
RT_DEF("__simmd_f32x4_min_ptr", rt_simmd_f32x4_min_ptr, 3,
       "fn __simmd_f32x4_min_ptr(a, b, out)",
       "Unaligned 4-lane f32 vector min from raw pointers.")
RT_DEF("__simmd_f32x4_max_ptr", rt_simmd_f32x4_max_ptr, 3,
       "fn __simmd_f32x4_max_ptr(a, b, out)",
       "Unaligned 4-lane f32 vector max from raw pointers.")
RT_DEF("__simmd_f32x4_sqrt_ptr", rt_simmd_f32x4_sqrt_ptr, 2,
       "fn __simmd_f32x4_sqrt_ptr(a, out)",
       "Unaligned 4-lane f32 vector square root from raw pointers.")
RT_DEF("__simmd_f32x4_fma_ptr", rt_simmd_f32x4_fma_ptr, 4,
       "fn __simmd_f32x4_fma_ptr(a, b, c, out)",
       "Unaligned 4-lane f32 fused multiply-add from raw pointers where "
       "supported.")
RT_DEF("__simmd_f64x2_add_ptr", rt_simmd_f64x2_add_ptr, 3,
       "fn __simmd_f64x2_add_ptr(a, b, out)",
       "Unaligned 2-lane f64 vector add from raw pointers.")
RT_DEF("__simmd_f64x2_sub_ptr", rt_simmd_f64x2_sub_ptr, 3,
       "fn __simmd_f64x2_sub_ptr(a, b, out)",
       "Unaligned 2-lane f64 vector subtract from raw pointers.")
RT_DEF("__simmd_f64x2_mul_ptr", rt_simmd_f64x2_mul_ptr, 3,
       "fn __simmd_f64x2_mul_ptr(a, b, out)",
       "Unaligned 2-lane f64 vector multiply from raw pointers.")
RT_DEF("__simmd_f64x2_div_ptr", rt_simmd_f64x2_div_ptr, 3,
       "fn __simmd_f64x2_div_ptr(a, b, out)",
       "Unaligned 2-lane f64 vector divide from raw pointers.")
RT_DEF("__simmd_f64x2_sqrt_ptr", rt_simmd_f64x2_sqrt_ptr, 2,
       "fn __simmd_f64x2_sqrt_ptr(a, out)",
       "Unaligned 2-lane f64 vector square root from raw pointers.")
RT_DEF("__simmd_f64x2_fma_ptr", rt_simmd_f64x2_fma_ptr, 4,
       "fn __simmd_f64x2_fma_ptr(a, b, c, out)",
       "Unaligned 2-lane f64 fused multiply-add from raw pointers where "
       "supported.")
RT_DEF("__simmd_u64x2_sub_ptr", rt_simmd_u64x2_sub_ptr, 3,
       "fn __simmd_u64x2_sub_ptr(a, b, out)",
       "Unaligned 2-lane u64 vector subtract from raw pointers.")
RT_DEF("__simmd_u64x2_mullo_ptr", rt_simmd_u64x2_mullo_ptr, 3,
       "fn __simmd_u64x2_mullo_ptr(a, b, out)",
       "Unaligned 2-lane u64 low-half multiply from raw pointers.")
RT_DEF("__simmd_u32x4_mullo_ptr", rt_simmd_u32x4_mullo_ptr, 3,
       "fn __simmd_u32x4_mullo_ptr(a, b, out)",
       "Unaligned 4-lane u32 low-half multiply from raw pointers.")
RT_DEF("__simmd_f64_gemm_ptr", rt_simmd_f64_gemm_ptr, 6,
       "fn __simmd_f64_gemm_ptr(a, b, c, m, n, k)",
       "Row-major f64 GEMM C(m x n) = A(m x k) * B(k x n) with AVX2/FMA blocking.")
RT_DEF("__simmd_ntt_u32_ptr", rt_simmd_ntt_u32_ptr, 5,
       "fn __simmd_ntt_u32_ptr(a, n, p, g, inverse)",
       "In-place u32 NTT over Z/p (p < 2^31) with Montgomery AVX2 butterflies.")
RT_DEF("__simmd_f64_gemm_ex_ptr", rt_simmd_f64_gemm_ex_ptr, 7,
       "fn __simmd_f64_gemm_ex_ptr(a, b, c, m, n, k, cfg)",
       "Packed 6x8 AVX2/FMA f64 GEMM with schedule cfg u64[4]={kc,mc,flags,bias} and fused bias/ReLU epilogue.")
RT_DEF("__simmd_ntt_mul_u32_ptr", rt_simmd_ntt_mul_u32_ptr, 7,
       "fn __simmd_ntt_mul_u32_ptr(a, na, b, nb, out, p, g)",
       "Fused u32 polynomial multiply mod p: two NTTs, Montgomery pointwise with 1/n folded in, inverse NTT.")
RT_DEF("__simmd_byte_class_reduce", rt_simmd_byte_class_reduce, 7,
       "fn __simmd_byte_class_reduce(ptr, len, rounds, class_lo, class_hi, "
       "hit, miss)",
       "Counts/reduces bytes against a 128-bit ASCII class mask, using "
       "AVX2/SSE2/NEON when available.")
RT_DEF("__simmd_jsonscan_ascii", rt_simmd_jsonscan_ascii, 3,
       "fn __simmd_jsonscan_ascii(ptr, len, rounds)",
       "Specialized JSON ASCII scan checksum kernel.")
RT_DEF("__simmd_i32_hash_put_ptr", rt_simmd_i32_hash_put_ptr, 6,
       "fn __simmd_i32_hash_put_ptr(keys, values, used, cap, key, value)",
       "Inserts one i32 key/value into a raw power-of-two linear-probe table.")
RT_DEF("__simmd_i32_hash_probe_sum_ptr", rt_simmd_i32_hash_probe_sum_ptr, 8,
       "fn __simmd_i32_hash_probe_sum_ptr(keys, values, used, cap, probe_keys, "
       "probe_weights, n, rounds)",
       "Probes a raw i32 linear-probe table and computes a join checksum.")
RT_DEF("__simmd_i32_sqlscan_sum_ptr", rt_simmd_i32_sqlscan_sum_ptr, 6,
       "fn __simmd_i32_sqlscan_sum_ptr(region, tier, amount, flags, n, rounds)",
       "Runs a raw i32 column filter/aggregate checksum kernel.")
RT_DEF("__mat4_to_buffer", rt_mat4_to_buffer, 2, "fn __mat4_to_buffer(m, buf)",
       "Optimized conversion of 4x4 matrix object to raw float buffer.")
RT_DEF("__mat4_from_buffer", rt_mat4_from_buffer, 2,
       "fn __mat4_from_buffer(m, buf)",
       "Optimized conversion of raw float buffer back into 4x4 matrix object.")
RT_DEF("__hot_poll", rt_hot_poll, 0, "fn __hot_poll() int",
       "Hot swap step: 0 idle, 1 swapped in a new build, 2 building, -1 failed.")
RT_DEF("__hot_request", rt_hot_request, 0, "fn __hot_request() int",
       "Rebuilds and swaps the running program now; 0 when hot swap is off.")
RT_DEF("__hot_status", rt_hot_status, 0, "fn __hot_status() str",
       "The last hot swap message, or off.")
RT_DEF("__hot_watch", rt_hot_watch, 1, "fn __hot_watch(path) int",
       "Watches a file; returns an id for __hot_changed, or -1.")
RT_DEF("__hot_changed", rt_hot_changed, 1, "fn __hot_changed(id) int",
       "Returns 1 once after a watched file's size or mtime changes.")
RT_DEF("__os_name", rt_os_name, 0, "fn __os_name() str",
       "Returns the name of the operating system.")
RT_DEF("__arch_name", rt_arch_name, 0, "fn __arch_name() str",
       "Returns the name of the architecture.")
RT_DEF("__main", rt_main, 0, "fn __main()",
       "Checks if the current module is the main entry point.")

#ifndef RT_GV
#define RT_GV(n, p, t, d)
#endif

RT_GV("core.primitives.__argc_val", rt_argc_val, int64_t, "Global: argc value.")
RT_GV("core.primitives.__envc_val", rt_envc_val, int64_t, "Global: envc value.")
RT_GV("core.primitives.__argv_ptr", rt_argv_ptr, int64_t *,
      "Global: argv pointer.")
RT_GV("core.primitives.__envp_ptr", rt_envp_ptr, int64_t *,
      "Global: envp pointer.")
RT_GV("core.primitives.__errno_val", rt_errno_val, int64_t,
      "Global: errno value.")
RT_GV("core.primitives.__globals_ptr", rt_globals_ptr, int64_t,
      "Global: globals table pointer.")

RT_DEF("__print_int", rt_print_int, 1, "fn __print_int(v)",
       "Fast integer print.")
RT_DEF("__print_newline", rt_print_newline, 0, "fn __print_newline()",
       "Fast newline.")
RT_DEF("__print_str_raw", rt_print_str_raw, 1, "fn __print_str_raw(s)",
       "Fast string print.")
RT_DEF("__print_cstr", rt_print_cstr, 1, "fn __print_cstr(p)",
       "Print null-terminated C string pointer.")

#undef RT_GV
