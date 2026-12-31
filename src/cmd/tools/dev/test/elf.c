/*
 * ELF-validation probe: reads emitted native ELF headers and sections
 * to verify the compiler-produced objects match the expected ABI shape.
 */
typedef struct {
  unsigned char e_ident[16];
  uint16_t e_type;
  uint16_t e_machine;
  uint32_t e_version;
  uint64_t e_entry;
  uint64_t e_phoff;
  uint64_t e_shoff;
  uint32_t e_flags;
  uint16_t e_ehsize;
  uint16_t e_phentsize;
  uint16_t e_phnum;
  uint16_t e_shentsize;
  uint16_t e_shnum;
  uint16_t e_shstrndx;
} ny_test_elf64_ehdr_t;

typedef struct {
  uint32_t sh_name;
  uint32_t sh_type;
  uint64_t sh_flags;
  uint64_t sh_addr;
  uint64_t sh_offset;
  uint64_t sh_size;
  uint32_t sh_link;
  uint32_t sh_info;
  uint64_t sh_addralign;
  uint64_t sh_entsize;
} ny_test_elf64_shdr_t;

typedef struct {
  uint32_t st_name;
  unsigned char st_info;
  unsigned char st_other;
  uint16_t st_shndx;
  uint64_t st_value;
  uint64_t st_size;
} ny_test_elf64_sym_t;

typedef struct {
  uint64_t r_offset;
  uint64_t r_info;
  int64_t r_addend;
} ny_test_elf64_rela_t;

typedef struct {
  uint32_t p_type;
  uint32_t p_flags;
  uint64_t p_offset;
  uint64_t p_vaddr;
  uint64_t p_paddr;
  uint64_t p_filesz;
  uint64_t p_memsz;
  uint64_t p_align;
} ny_test_elf64_phdr_t;

typedef struct {
  unsigned char e_ident[16];
  uint16_t e_type;
  uint16_t e_machine;
  uint32_t e_version;
  uint32_t e_entry;
  uint32_t e_phoff;
  uint32_t e_shoff;
  uint32_t e_flags;
  uint16_t e_ehsize;
  uint16_t e_phentsize;
  uint16_t e_phnum;
  uint16_t e_shentsize;
  uint16_t e_shnum;
  uint16_t e_shstrndx;
} ny_test_elf32_ehdr_t;

typedef struct {
  uint32_t sh_name;
  uint32_t sh_type;
  uint32_t sh_flags;
  uint32_t sh_addr;
  uint32_t sh_offset;
  uint32_t sh_size;
  uint32_t sh_link;
  uint32_t sh_info;
  uint32_t sh_addralign;
  uint32_t sh_entsize;
} ny_test_elf32_shdr_t;

typedef struct {
  uint32_t st_name;
  uint32_t st_value;
  uint32_t st_size;
  unsigned char st_info;
  unsigned char st_other;
  uint16_t st_shndx;
} ny_test_elf32_sym_t;

#ifdef __linux__
/*
 * Native decoders retain ownership of all ranges and relocations. Never
 * use an index from the worker until it agrees with the checked object.
 */
static void test_elf_read_sections(const unsigned char *obj, size_t size,
                                   int *text, int *sym, int *str, int *rel, int *data) {
  FILE *batch = size <= NY_READ_LIMIT ? ny_read_begin() : NULL;
  if (!batch) return;
  int *ids = fwrite(obj, 1, size, batch) == size
               ? ny_read_numbers(batch, "test-elf-sections", 5) : NULL;
  fclose(batch);
  if (!ids) return;
  int *indices[] = {text, sym, str, rel, data};
  for (int i = 0; i < 5; ++i) {
    if (indices[i] && ids[i] - 1 != *indices[i]) {
      free(ids);
      return;
    }
  }
  for (int i = 0; i < 5; ++i)
    if (indices[i]) *indices[i] = ids[i] - 1;
  free(ids);
}
#endif

static bool ny_test_elf_range_u64(uint64_t offset, uint64_t size,
                                  uint64_t file_size) {
  return offset <= file_size && size <= file_size - offset;
}
typedef struct {
  uint32_t r_offset;
  uint32_t r_info;
} ny_test_elf32_rel_t;

typedef struct {
  uint32_t p_type;
  uint32_t p_offset;
  uint32_t p_vaddr;
  uint32_t p_paddr;
  uint32_t p_filesz;
  uint32_t p_memsz;
  uint32_t p_flags;
  uint32_t p_align;
} ny_test_elf32_phdr_t;

typedef struct {
  char name[256];
  uint64_t off;
  uint16_t shndx;
  bool defined;
} ny_test_link_sym_t;
enum {
  TEST_LINK_SH_TEXT = 1,
  TEST_LINK_SH_DATA = 2,
  TEST_LINK_SH_ABS = 0xfff1u,
};

typedef enum {
  NY_TEST_LINK_RET_I64,
  NY_TEST_LINK_RET_F64,
  NY_TEST_LINK_RET_F32,
  NY_TEST_LINK_RET_I32,
  NY_TEST_LINK_RET_U32,
  NY_TEST_LINK_RET_I16,
  NY_TEST_LINK_RET_U16,
  NY_TEST_LINK_RET_I8,
  NY_TEST_LINK_RET_U8,
  NY_TEST_LINK_RET_BOOL,
} ny_test_link_ret_kind_t;

static int shape_expects_compile_failure(const char *path) {
  if (!path || !shape_path_is_nshape(path))
    return 0;
  char *expect = shape_meta_string(path, "expect");
  int failed = expect && (!strcmp(expect, "compile_fail") ||
                          !strcmp(expect, "compile_failure"));
  free(expect);
  return failed;
}

typedef struct {
  char ar_name[16];
  char ar_date[12];
  char ar_uid[6];
  char ar_gid[6];
  char ar_mode[8];
  char ar_size[10];
  char ar_fmag[2];
} ny_test_ar_hdr_t;

typedef struct {
  uint32_t *offsets;
  char *names;
  uint32_t count;
  size_t names_len;
} ny_test_ar_symtab_t;

static bool test_link_ret_is_f64(ny_test_link_ret_kind_t kind) {
  return kind == NY_TEST_LINK_RET_F64;
}

static bool test_link_ret_is_f32(ny_test_link_ret_kind_t kind) {
  return kind == NY_TEST_LINK_RET_F32;
}

static unsigned test_link_ret_bits(ny_test_link_ret_kind_t kind) {
  switch (kind) {
  case NY_TEST_LINK_RET_I8:
  case NY_TEST_LINK_RET_U8:
  case NY_TEST_LINK_RET_BOOL:
    return 8;
  case NY_TEST_LINK_RET_I16:
  case NY_TEST_LINK_RET_U16:
    return 16;
  case NY_TEST_LINK_RET_I32:
  case NY_TEST_LINK_RET_U32:
    return 32;
  case NY_TEST_LINK_RET_I64:
  case NY_TEST_LINK_RET_F64:
  case NY_TEST_LINK_RET_F32:
  default:
    return 64;
  }
}

#ifdef __linux__
static int test_path_needs_headless_wayland(const char *path) {
  return path && strstr(path, "probes/ui/wayland-seat-input.nshape") != NULL &&
         !test_env_truthy("NYTRIX_TEST_ALLOW_DISPLAY");
}

static int test_has_executable_in_path(const char *exe) {
  if (!exe || !*exe)
    return 0;
  const char *path_env = getenv("PATH");
  if (!path_env || !*path_env)
    path_env = "/usr/bin:/bin";
  size_t exe_len = strlen(exe);
  const char *p = path_env;
  while (*p) {
    const char *colon = strchr(p, ':');
    size_t dir_len = colon ? (size_t)(colon - p) : strlen(p);
    if (dir_len > 0 && dir_len + 1 + exe_len < PATH_MAX) {
      char cand[PATH_MAX];
      memcpy(cand, p, dir_len);
      cand[dir_len] = '/';
      memcpy(cand + dir_len + 1, exe, exe_len + 1);
      if (access(cand, X_OK) == 0)
        return 1;
    }
    if (!colon)
      break;
    p = colon + 1;
  }
  return 0;
}

static void test_remove_temp_dir(const char *dir) {
  if (!dir || !*dir)
    return;
  DIR *dp = opendir(dir);
  if (dp) {
    size_t dir_len = strlen(dir);
    struct dirent *de;
    while ((de = readdir(dp)) != NULL) {
      if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0)
        continue;
      size_t name_len = strlen(de->d_name);
      if (dir_len + 1 + name_len < PATH_MAX) {
        char item[PATH_MAX];
        memcpy(item, dir, dir_len);
        item[dir_len] = '/';
        memcpy(item + dir_len + 1, de->d_name, name_len + 1);
        (void)unlink(item);
      }
    }
    closedir(dp);
  }
  (void)rmdir(dir);
}

static void run_child_under_headless_weston(const char *bin,
                                            char *const argv[]) {
  if (!test_has_executable_in_path("weston")) {
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  char rt_dir[PATH_MAX];
  int rt_n = snprintf(rt_dir, sizeof(rt_dir), "%s/ny-wl-XXXXXX", nyt_temp_dir());
  if (rt_n < 0 || (size_t)rt_n >= sizeof(rt_dir) || !mkdtemp(rt_dir)) {
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  if (chmod(rt_dir, 0700) != 0) {
    test_remove_temp_dir(rt_dir);
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  char sock[64];
  int sock_n = snprintf(sock, sizeof(sock), "ny-wl-%ld", (long)getpid());
  size_t rt_len = strlen(rt_dir);
  if (sock_n <= 0 || (size_t)sock_n >= sizeof(sock) ||
      rt_len + 1 + (size_t)sock_n >= PATH_MAX) {
    test_remove_temp_dir(rt_dir);
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  char sock_path[PATH_MAX];
  memcpy(sock_path, rt_dir, rt_len);
  sock_path[rt_len] = '/';
  memcpy(sock_path + rt_len + 1, sock, (size_t)sock_n + 1);

  pid_t wl_pid = fork();
  if (wl_pid == 0) {
    ny_setenv("XDG_RUNTIME_DIR", rt_dir, 1);
    ny_unsetenv("DISPLAY");
    ny_unsetenv("WAYLAND_DISPLAY");
    ny_unsetenv("WAYLAND_SOCKET");
    int dn_in = open("/dev/null", O_RDONLY);
    if (dn_in >= 0) {
      dup2(dn_in, STDIN_FILENO);
      if (dn_in != STDIN_FILENO)
        close(dn_in);
    }
    int dn_out = open("/dev/null", O_WRONLY);
    if (dn_out >= 0) {
      dup2(dn_out, STDOUT_FILENO);
      dup2(dn_out, STDERR_FILENO);
      if (dn_out != STDOUT_FILENO && dn_out != STDERR_FILENO)
        close(dn_out);
    }
    execlp("weston", "weston", "-B", "headless", "--no-config",
           "--renderer=noop", "-S", sock, (char *)NULL);
    _exit(127);
  }
  if (wl_pid < 0) {
    test_remove_temp_dir(rt_dir);
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  int ready = 0;
  for (int i = 0; i < 150; i++) {
    if (access(sock_path, F_OK) == 0) {
      ready = 1;
      break;
    }
    int wst = 0;
    if (waitpid(wl_pid, &wst, WNOHANG) != 0) {
      wl_pid = -1;
      break;
    }
    struct timespec ts = {0, 20000000L};
    nanosleep(&ts, NULL);
  }
  if (!ready) {
    if (wl_pid > 0) {
      int wst = 0;
      kill(wl_pid, SIGTERM);
      while (waitpid(wl_pid, &wst, 0) < 0 && errno == EINTR) {
      }
    }
    test_remove_temp_dir(rt_dir);
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  ny_setenv("XDG_RUNTIME_DIR", rt_dir, 1);
  ny_setenv("WAYLAND_DISPLAY", sock, 1);
  /*
   * Weston's noop renderer offers no dma-buf, so a hardware Vulkan driver
   * cannot create a swapchain on it. The software driver presents through
   * shared memory.
   */
  if (!getenv("VK_DRIVER_FILES") && !getenv("VK_ICD_FILENAMES")) {
    static const char *const software[] = {
        "/usr/share/vulkan/icd.d/lvp_icd.json",
        "/usr/share/vulkan/icd.d/lvp_icd.x86_64.json",
        "/usr/share/vulkan/icd.d/lvp_icd.aarch64.json"};
    for (size_t i = 0; i < sizeof(software) / sizeof(software[0]); ++i)
      if (access(software[i], R_OK) == 0) {
        ny_setenv("VK_DRIVER_FILES", software[i], 1);
        break;
      }
  }
  pid_t test_pid = fork();
  if (test_pid == 0) {
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  int test_status = 0;
  if (test_pid > 0) {
    while (waitpid(test_pid, &test_status, 0) < 0 && errno == EINTR) {
    }
  }
  int wst = 0;
  kill(wl_pid, SIGTERM);
  int reaped = 0;
  for (int i = 0; i < 25; i++) {
    if (waitpid(wl_pid, &wst, WNOHANG) != 0) {
      reaped = 1;
      break;
    }
    struct timespec ts = {0, 20000000L};
    nanosleep(&ts, NULL);
  }
  if (!reaped) {
    kill(wl_pid, SIGKILL);
    while (waitpid(wl_pid, &wst, 0) < 0 && errno == EINTR) {
    }
  }
  test_remove_temp_dir(rt_dir);
  if (test_pid <= 0)
    _exit(127);
  if (WIFEXITED(test_status))
    _exit(WEXITSTATUS(test_status));
  if (WIFSIGNALED(test_status))
    _exit(128 + WTERMSIG(test_status));
  _exit(1);
}
#endif

static ny_test_proc_t run_one_start(const char *bin, const char *path,
                                    const char *exec_path, const char *std_path,
                                    const char *std_bc, const char *output_path,
                                    int matrix_variant) {
  char flags_buf[1024];
  char *flags = NULL;
  char *expect = NULL;
  read_error_meta(path, &flags, &expect);
  char *matrix = shape_path_is_nshape(path)
                     ? shape_meta_string(path, "flags_matrix")
                     : NULL;
  char matrix_buf[4096] = {0};
  char *matrix_rows[64];
  int matrix_count = 0;
  if (matrix && *matrix) {
    snprintf(matrix_buf, sizeof(matrix_buf), "%s", matrix);
    matrix_count = split_flag_matrix_rows(matrix_buf, matrix_rows, 64);
  }
  flags_buf[0] = '\0';
  char policy_flags[1024] = {0};
  char *flagv[32];
  int flagc = 0;
  int has_native_backend = 0;
  int explicit_executor = 0;
  if ((flags && *flags) || matrix_count > 0) {
    int selected_variant =
        matrix_count > 0 && matrix_variant < matrix_count ? matrix_variant : 0;
    snprintf(flags_buf, sizeof(flags_buf), "%s%s%s", flags ? flags : "",
             flags && *flags ? " " : "",
             matrix_count > 0 ? matrix_rows[selected_variant] : "");
    trim_inplace(flags_buf);
    snprintf(policy_flags, sizeof(policy_flags), "%s", flags_buf);
    has_native_backend = native_backend_explicit(flags_buf);
    explicit_executor = flags_explicit_executor(flags_buf);
    flagc = split_words(flags_buf, flagv, 32);
  }
  free(matrix);

  /*
   * Object-link fixtures declare their emitted object in the shape flags.
   * Remove that temporary artifact before compiling so a successful run can
   * never validate an object left by an older compiler or fixture revision.
   */
  if (expect && (strncmp(expect, "object_link_run_", 16) == 0 ||
                 strncmp(expect, "object_host_link_run_", 21) == 0)) {
    for (int i = 0; i + 1 < flagc; ++i) {
      if (strcmp(flagv[i], "-o") == 0) {
        remove(flagv[i + 1]);
        break;
      }
    }
  }

  char *argv[80];
  char core_path_arg[PATH_MAX + 16];
  int argc = 0;
  argv[argc++] = (char *)bin;
  push_test_warn_arg(argv, &argc, 80);
  if (path_is_stdlib_source(path)) {
    argv[argc++] = "--stop-after=opt";
    argv[argc++] = "--parallel=off";
  }
  if (std_path) {
    snprintf(core_path_arg, sizeof(core_path_arg), "--core-path=%s", std_path);
    argv[argc++] = core_path_arg;
  }
  if (std_bc) {
    argv[argc++] = "--core-bc";
    argv[argc++] = (char *)std_bc;
  }
  if (path_is_probe_test(path) && !explicit_executor && argc < 78)
    argv[argc++] = "--native-only";
  if (path_is_native_test(path) && !has_native_backend && argc < 78) {
    argv[argc++] = "--native-backend";
    argv[argc++] = "x86_64";
  }
  for (int i = 0; i < flagc && argc < 76; i++)
    argv[argc++] = flagv[i];
  int requested_native = 0;
  if (test_path_is_benchmark(path))
    requested_native = test_env_truthy("NYTRIX_TEST_BENCHMARK_NATIVE");
  else if (test_path_is_runtime_domain(path))
    requested_native = test_env_truthy("NYTRIX_TEST_RUNTIME_NATIVE") &&
                       !shape_requests_jit(path);
  else if (path_is_stdlib_source(path))
    requested_native = test_env_truthy("NYTRIX_TEST_STD_NATIVE");
  if (requested_native && !explicit_executor &&
      !shape_expects_compile_failure(path) &&
      !native_only_explicit(policy_flags) &&
      !native_backend_is_llvm(policy_flags) &&
      !flags_contain_native_backend_word(policy_flags, "--emit-asm") &&
      argc < 78)
    argv[argc++] = "--native-only";
  /*
   * Native nshape fixtures select an encoder with --native-backend, but
   * ordinary execution would otherwise fall through to the legacy LLVM JIT.
   * Explicit LLVM fixtures retain their declared executor.
   */
  if (path_is_native_test(path) && !explicit_executor &&
      !shape_expects_compile_failure(path) &&
      !native_only_explicit(policy_flags) &&
      !native_backend_is_llvm(policy_flags) &&
      !flags_contain_native_backend_word(policy_flags, "--emit-asm") &&
      argc < 78)
    argv[argc++] = "--native-only";
  argv[argc++] = (char *)(exec_path && *exec_path ? exec_path : path);
  argv[argc] = NULL;
#ifdef _WIN32
  ny_test_proc_t proc = ny_test_spawn_argv(
      argv, output_path, output_path ? 0 : 1, !test_path_is_benchmark(path));
  error_meta_free(flags, expect);
  return proc;
#else
  ny_test_proc_t pid = fork();
  if (pid == 0) {
    /*
     * Keep fixtures isolated from the scheduler process group.  Runtime
     * signal tests must not be able to terminate ny-test with kill(0, sig).
     */
    (void)setpgid(0, 0);
    if (g_test_active_jobs >= 16 && test_is_memory_heavy(path))
      test_setenv_default("NYTRIX_PARALLEL_THREADS", "2");
    else if (g_test_active_jobs > 4 && test_is_memory_heavy(path))
      test_setenv_default("NYTRIX_PARALLEL_THREADS", "4");
    apply_test_child_env(!test_path_is_benchmark(path));
    {
      int devnull_in = open("/dev/null", O_RDONLY);
      if (devnull_in >= 0) {
        dup2(devnull_in, STDIN_FILENO);
        if (devnull_in != STDIN_FILENO)
          close(devnull_in);
      }
    }
    if (output_path) {
      int fd = open(output_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
      if (fd >= 0) {
        dup2(fd, STDOUT_FILENO);
        dup2(fd, STDERR_FILENO);
        close(fd);
      }
    } else {
      int devnull = open("/dev/null", O_WRONLY);
      if (devnull >= 0) {
        dup2(devnull, STDOUT_FILENO);
        dup2(devnull, STDERR_FILENO);
        close(devnull);
      }
    }
#ifdef __linux__
    if (test_path_needs_headless_wayland(path))
      run_child_under_headless_weston(bin, argv);
#endif
    ny_tool_exec(bin, argv, NY_EXACT);
    _exit(127);
  }
  if (pid > 0)
    (void)setpgid(pid, pid);
  error_meta_free(flags, expect);
  return pid;
#endif
}

static int child_status_rc(int status) {
#ifdef _WIN32
  return status;
#else
  if (WIFEXITED(status))
    return WEXITSTATUS(status);
  if (WIFSIGNALED(status))
    return 128 + WTERMSIG(status);
  return 128;
#endif
}

/*
 * Internal link-run probes execute in parallel in one test process.  Reserve
 * the path before writing so concurrent probes never replace another probe's
 * executable between its chmod and exec.
 */
static bool test_write_unique_executable(char path[PATH_MAX],
                                         const char *prefix,
                                         const unsigned char *data,
                                         size_t len) {
#ifdef _WIN32
  (void)path;
  (void)prefix;
  (void)data;
  (void)len;
  return false;
#else
  int written =
      snprintf(path, PATH_MAX, "%s/%s-XXXXXX", nyt_temp_dir(), prefix);
  if (written < 0 || written >= PATH_MAX)
    return false;
  int fd = mkstemp(path);
  if (fd < 0)
    return false;
  FILE *f = fdopen(fd, "wb");
  bool ok = f && fwrite(data, 1, len, f) == len;
  if (f && fclose(f) != 0)
    ok = false;
  if (ok && chmod(path, 0755) != 0)
    ok = false;
  if (!ok)
    remove(path);
  return ok;
#endif
}

static int test_internal_elf64_aot_host_link_run(
    const char *obj_path, ny_test_link_ret_kind_t ret_kind,
    const char *expected, const char *shape_path, const char *archive_path) {
#if !defined(__linux__)
  (void)obj_path;
  (void)ret_kind;
  (void)expected;
  (void)shape_path;
  (void)archive_path;
  return 2;
#else
  if (ret_kind == NY_TEST_LINK_RET_F64 || ret_kind == NY_TEST_LINK_RET_F32)
    return 2;
  const char *ny_full = getenv("NYTRIX_NY_FULL_BIN");
  if (!ny_full || !*ny_full)
    return 2;
  char runtime_dir[PATH_MAX];
  snprintf(runtime_dir, sizeof(runtime_dir), "%s", ny_full);
  char *slash = strrchr(runtime_dir, '/');
  if (!slash)
    return 2;
  *slash = '\0';
  char runtime_lib[PATH_MAX];
  int runtime_len = snprintf(runtime_lib, sizeof(runtime_lib),
                             "%s/libnytrixrt.so", runtime_dir);
  if (runtime_len < 0 || (size_t)runtime_len >= sizeof(runtime_lib) ||
      !nyt_is_file(runtime_lib))
    return 2;

  char exe_path[PATH_MAX];
  const unsigned char reserved_byte = 0;
  if (!test_write_unique_executable(exe_path, "ny-host-link-run",
                                    &reserved_byte, sizeof(reserved_byte)))
    return 2;

  char rpath_arg[PATH_MAX + 32];
  int rpath_len =
      snprintf(rpath_arg, sizeof(rpath_arg), "-Wl,-rpath,%s", runtime_dir);
  if (rpath_len < 0 || (size_t)rpath_len >= sizeof(rpath_arg)) {
    remove(exe_path);
    return 2;
  }
  char *link_argv[9];
  int link_argc = 0;
  link_argv[link_argc++] = "cc";
  link_argv[link_argc++] = "-no-pie";
  link_argv[link_argc++] = "-o";
  link_argv[link_argc++] = exe_path;
  link_argv[link_argc++] = (char *)obj_path;
  if (archive_path && *archive_path)
    link_argv[link_argc++] = (char *)archive_path;
  link_argv[link_argc++] = runtime_lib;
  link_argv[link_argc++] = rpath_arg;
  link_argv[link_argc] = NULL;
  int link_rc = run_debug_argv_with_host_ldflags(link_argv, 30, 1);
  if (link_rc != 0) {
    remove(exe_path);
    fprintf(stderr, "object link/run: host ELF64 link failed rc=%d for %s\n",
            link_rc, disp_path(shape_path));
    return 1;
  }

  char *end = NULL;
  long long expected_value = strtoll(expected, &end, 10);
  if (!end || end == expected || *end) {
    remove(exe_path);
    return 2;
  }
  if (expected_value < -255 || expected_value > 255) {
    remove(exe_path);
    return 2;
  }
  int expected_exit = (int)((unsigned long long)expected_value & 0xffu);
  char *run_argv[] = {exe_path, NULL};
  int run_rc = run_debug_argv(run_argv, 30, 0);
  remove(exe_path);
  if (run_rc != expected_exit) {
    fprintf(stderr,
            "object link/run: host ELF64 exit mismatch got=%d expected=%d "
            "for %s\n",
            run_rc, expected_exit, disp_path(shape_path));
    return 1;
  }
  return 0;
#endif
}

static bool test_u8(unsigned char **p, size_t *n, unsigned char v) {
  if (!p || !*p || !n || *n == 0)
    return false;
  *(*p)++ = v;
  (*n)--;
  return true;
}

static bool test_emit(unsigned char **p, size_t *n, const unsigned char *data,
                      size_t len) {
  if (!p || !*p || !n || *n < len)
    return false;
  memmove(*p, data, len);
  *p += len;
  *n -= len;
  return true;
}

static bool test_u32le(unsigned char **p, size_t *n, uint32_t v) {
  unsigned char b[4] = {(unsigned char)v, (unsigned char)(v >> 8),
                        (unsigned char)(v >> 16), (unsigned char)(v >> 24)};
  return test_emit(p, n, b, sizeof(b));
}

static bool test_u64le(unsigned char **p, size_t *n, uint64_t v) {
  unsigned char b[8] = {(unsigned char)v,         (unsigned char)(v >> 8),
                        (unsigned char)(v >> 16), (unsigned char)(v >> 24),
                        (unsigned char)(v >> 32), (unsigned char)(v >> 40),
                        (unsigned char)(v >> 48), (unsigned char)(v >> 56)};
  return test_emit(p, n, b, sizeof(b));
}

static int test_link_sym_index(const ny_test_link_sym_t *syms, size_t count,
                               const char *name) {
  if (!name)
    return -1;
  for (size_t i = 0; i < count; ++i) {
    if (strcmp(syms[i].name, name) == 0)
      return (int)i;
  }
  if (strncmp(name, "ny_fn_", 6) == 0) {
    const char *unprefixed = name + 6;
    for (size_t i = 0; i < count; ++i) {
      if (strcmp(syms[i].name, unprefixed) == 0)
        return (int)i;
    }
  }
  return -1;
}

static bool test_has_unsupported_external_runtime_symbol(const char *obj_path) {
  char *buf = read_small_file(obj_path);
  if (!buf)
    return true;
  /*
   * Standalone native objects may reference runtime helpers that are not
   * part of the tiny C harness.  Let the internal linker own those cases;
   * the external fallback is reserved for genuinely self-contained objects.
   */
  bool has = strstr(buf, "rt_") || strstr(buf, "printf") || strstr(buf, "fabs");
  free(buf);
  return has;
}

static bool test_link_add_def(ny_test_link_sym_t *defs, size_t *def_count,
                              const char *name, uint64_t off) {
  if (!defs || !def_count || !name)
    return false;
  int existing = test_link_sym_index(defs, *def_count, name);
  if (existing >= 0) {
    defs[existing].off = off;
    defs[existing].defined = true;
    return true;
  }
  if (*def_count >= 256)
    return false;
  snprintf(defs[*def_count].name, sizeof(defs[*def_count].name), "%s", name);
  defs[*def_count].off = off;
  defs[*def_count].shndx = 0;
  defs[*def_count].defined = true;
  (*def_count)++;
  return true;
}

/*
 * Memory prototype naming: a bare root, double-underscored, or ny_fn_-prefixed
 * spelling all identify the same runtime symbol family.
 */
static bool test_link_is_memproto_symbol(const char *name, const char *base) {
  size_t blen = strlen(base);
  return name &&
         (strcmp(name, base) == 0 ||
          (name[0] == '_' && name[1] == '_' && strcmp(name + 2, base) == 0) ||
          (strncmp(name, "ny_fn_", 6) == 0 && strlen(name) == 6 + blen &&
           strcmp(name + 6, base) == 0));
}

static bool test_link_is_memset_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "memset");
}

static bool test_link_is_memcpy_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "memcpy");
}

static bool test_link_is_memmove_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "memmove");
}

static bool test_link_is_memchr_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "memchr");
}

static bool test_link_is_memcmp_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "memcmp");
}

static bool test_link_is_strlen_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "strlen");
}

static bool test_link_is_strcmp_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "strcmp");
}

static bool test_link_is_strchr_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "strchr");
}

static bool test_link_is_realloc_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "realloc");
}

static bool test_link_is_calloc_symbol(const char *name) {
  return test_link_is_memproto_symbol(name, "calloc");
}

static bool test_emit_malloc_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x89, 0xfe,                         /* mov %rdi,%rsi */
      0x48, 0x31, 0xff,                         /* xor %rdi,%rdi */
      0xba, 0x03, 0x00, 0x00, 0x00,             /* mov $3,%edx */
      0x41, 0xba, 0x22, 0x00, 0x00, 0x00,       /* mov $0x22,%r10d */
      0x49, 0xc7, 0xc0, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%r8 */
      0x45, 0x31, 0xc9,                         /* xor %r9d,%r9d */
      0xb8, 0x09, 0x00, 0x00, 0x00,             /* mov $9,%eax */
      0x0f, 0x05,                               /* syscall */
      0xc3                                      /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_free_stub(unsigned char *dst, size_t cap,
                                size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x31, 0xc0, /* xor %eax,%eax */
      0xc3        /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_realloc_stub(unsigned char *dst, size_t cap,
                                   size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      /*
       * entry: rdi=payload (ptr, 0=nil), rsi=state, rdx=type_info, rcx=n
       */
      0x48, 0x85, 0xc9, /* test %rcx,%rcx (n) */
      0x74, 0x7a,       /* je ret_zero (n == 0) */
      0x48, 0x85, 0xff, /* test %rdi,%rdi (payload) */
      0x74, 0x52,       /* je alloc_fresh (payload == 0 -> nil) */
      /*
       * have_ptr: realloc existing allocation
       */
      0x53,                                     /* push %rbx */
      0x41, 0x54,                               /* push %r12 */
      0x48, 0x89, 0xfb,                         /* mov %rdi,%rbx (payload) */
      0x49, 0x89, 0xcc,                         /* mov %rcx,%r12 (n) */
      0x48, 0x89, 0xce,                         /* mov %rcx,%rsi (len) */
      0x48, 0x31, 0xff,                         /* xor %rdi,%rdi (addr) */
      0xba, 0x03, 0x00, 0x00, 0x00,             /* mov $3,%edx (prot) */
      0x41, 0xba, 0x22, 0x00, 0x00, 0x00,       /* mov $0x22,%r10d (flags) */
      0x49, 0xc7, 0xc0, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%r8 (fd) */
      0x45, 0x31, 0xc9,                         /* xor %r9d,%r9d (offset) */
      0xb8, 0x09, 0x00, 0x00, 0x00,             /* mov $9,%eax (mmap) */
      0x0f, 0x05,                               /* syscall */
      0x49, 0x89, 0xc0,                         /* mov %rax,%r8 (new ptr) */
      0x48, 0x89, 0xc7,                         /* mov %rax,%rdi (dest) */
      0x48, 0x89, 0xde,                         /* mov %rbx,%rsi (src) */
      0x4c, 0x89, 0xe2,                         /* mov %r12,%rdx (count) */
      0x48, 0x85, 0xd2,                         /* test %rdx,%rdx */
      0x74, 0x0f,                               /* je done */
      0x8a, 0x0e,                               /* copy_loop: mov (%rsi),%cl */
      0x88, 0x0f,                               /* mov %cl,(%rdi) */
      0x48, 0xff, 0xc6,                         /* inc %rsi */
      0x48, 0xff, 0xc7,                         /* inc %rdi */
      0x48, 0xff, 0xca,                         /* dec %rdx */
      0x75, 0xf1,                               /* jne copy_loop */
      0x4c, 0x89, 0xc0,                         /* done: mov %r8,%rax */
      0x41, 0x5c,                               /* pop %r12 */
      0x5b,                                     /* pop %rbx */
      0xc3,                                     /* ret */
      /*
       * alloc_fresh: allocate n bytes fresh (n still in rcx)
       */
      0x48, 0x89, 0xce,                         /* mov %rcx,%rsi (len) */
      0x48, 0x31, 0xff,                         /* xor %rdi,%rdi (addr) */
      0xba, 0x03, 0x00, 0x00, 0x00,             /* mov $3,%edx (prot) */
      0x41, 0xba, 0x22, 0x00, 0x00, 0x00,       /* mov $0x22,%r10d (flags) */
      0x49, 0xc7, 0xc0, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%r8 (fd) */
      0x45, 0x31, 0xc9,                         /* xor %r9d,%r9d (offset) */
      0xb8, 0x09, 0x00, 0x00, 0x00,             /* mov $9,%eax (mmap) */
      0x0f, 0x05,                               /* syscall */
      0xc3,                                     /* ret */
      /*
       * ret_zero: return NULL
       */
      0x31, 0xc0, /* xor %eax,%eax */
      0xc3        /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_calloc_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x0f, 0xaf, 0xfe,                   /* imul %rsi,%rdi */
      0x70, 0x1f,                               /* jo unsupported */
      0x48, 0x89, 0xfe,                         /* mov %rdi,%rsi */
      0x48, 0x31, 0xff,                         /* xor %rdi,%rdi */
      0xba, 0x03, 0x00, 0x00, 0x00,             /* mov $3,%edx */
      0x41, 0xba, 0x22, 0x00, 0x00, 0x00,       /* mov $0x22,%r10d */
      0x49, 0xc7, 0xc0, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%r8 */
      0x45, 0x31, 0xc9,                         /* xor %r9d,%r9d */
      0xb8, 0x09, 0x00, 0x00, 0x00,             /* mov $9,%eax */
      0x0f, 0x05,                               /* syscall */
      0xc3,                                     /* ret */
      0x31, 0xc0,                               /* xor %eax,%eax */
      0xc3                                      /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memset_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x89, 0xf8, /* mov %rdi,%rax */
      0x48, 0x85, 0xd2, /* test %rdx,%rdx */
      0x74, 0x0b,       /* je done */
      0x40, 0x88, 0x37, /* mov %sil,(%rdi) */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0x48, 0xff, 0xca, /* dec %rdx */
      0x75, 0xf5,       /* jne loop */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memcpy_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x89, 0xf8, /* mov %rdi,%rax */
      0x48, 0x85, 0xd2, /* test %rdx,%rdx */
      0x74, 0x0f,       /* je done */
      0x8a, 0x0e,       /* mov (%rsi),%cl */
      0x88, 0x0f,       /* mov %cl,(%rdi) */
      0x48, 0xff, 0xc6, /* inc %rsi */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0x48, 0xff, 0xca, /* dec %rdx */
      0x75, 0xf1,       /* jne loop */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memmove_stub(unsigned char *dst, size_t cap,
                                   size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x89, 0xf8, /* mov %rdi,%rax */
      0x48, 0x85, 0xd2, /* test %rdx,%rdx */
      0x74, 0x1a,       /* je done */
      0x48, 0x39, 0xf7, /* cmp %rsi,%rdi */
      0x72, 0x12,       /* jb forward */
      0x48, 0x01, 0xd7, /* add %rdx,%rdi */
      0x48, 0x01, 0xd6, /* add %rdx,%rsi */
      0x48, 0xff, 0xcf, /* dec %rdi */
      0x48, 0xff, 0xce, /* dec %rsi */
      0x8a, 0x0e,       /* mov (%rsi),%cl */
      0x88, 0x0f,       /* mov %cl,(%rdi) */
      0x48, 0xff, 0xca, /* dec %rdx */
      0x75, 0xf1,       /* jne backward */
      0xc3,             /* ret */
      0x8a, 0x0e,       /* mov (%rsi),%cl */
      0x88, 0x0f,       /* mov %cl,(%rdi) */
      0x48, 0xff, 0xc6, /* inc %rsi */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0x48, 0xff, 0xca, /* dec %rdx */
      0x75, 0xf1,       /* jne forward */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memchr_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x85, 0xd2, /* test %rdx,%rdx */
      0x74, 0x10,       /* je not_found */
      0x0f, 0xb6, 0x0f, /* movzbl (%rdi),%ecx */
      0x40, 0x38, 0xf1, /* cmp %sil,%cl */
      0x74, 0x0b,       /* je found */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0x48, 0xff, 0xca, /* dec %rdx */
      0x75, 0xf0,       /* jne loop */
      0x31, 0xc0,       /* xor %eax,%eax */
      0xc3,             /* ret */
      0x48, 0x89, 0xf8, /* mov %rdi,%rax */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memcmp_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x85, 0xd2, /* test %rdx,%rdx */
      0x74, 0x15,       /* je equal */
      0x0f, 0xb6, 0x07, /* movzbl (%rdi),%eax */
      0x0f, 0xb6, 0x0e, /* movzbl (%rsi),%ecx */
      0x39, 0xc8,       /* cmp %ecx,%eax */
      0x75, 0x0e,       /* jne diff */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0x48, 0xff, 0xc6, /* inc %rsi */
      0x48, 0xff, 0xca, /* dec %rdx */
      0x75, 0xeb,       /* jne loop */
      0x31, 0xc0,       /* xor %eax,%eax */
      0xc3,             /* ret */
      0x29, 0xc8,       /* sub %ecx,%eax */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_strlen_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x48, 0x31, 0xc0,       /* xor %rax,%rax */
      0x80, 0x3c, 0x07, 0x00, /* cmpb $0,(%rdi,%rax) */
      0x74, 0x05,             /* je done */
      0x48, 0xff, 0xc0,       /* inc %rax */
      0xeb, 0xf5,             /* jmp loop */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_strcmp_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x0f, 0xb6, 0x07, /* movzbl (%rdi),%eax */
      0x0f, 0xb6, 0x0e, /* movzbl (%rsi),%ecx */
      0x39, 0xc8,       /* cmp %ecx,%eax */
      0x75, 0x0f,       /* jne diff */
      0x84, 0xc0,       /* test %al,%al */
      0x74, 0x08,       /* je equal */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0x48, 0xff, 0xc6, /* inc %rsi */
      0xeb, 0xea,       /* jmp loop */
      0x31, 0xc0,       /* xor %eax,%eax */
      0xc3,             /* ret */
      0x48, 0x29, 0xc8, /* sub %rcx,%rax */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_strchr_stub(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x0f, 0xb6, 0x07, /* movzbl (%rdi),%eax */
      0x40, 0x38, 0xf0, /* cmp %sil,%al */
      0x74, 0x0c,       /* je found */
      0x84, 0xc0,       /* test %al,%al */
      0x74, 0x05,       /* je not_found */
      0x48, 0xff, 0xc7, /* inc %rdi */
      0xeb, 0xef,       /* jmp loop */
      0x31, 0xc0,       /* xor %eax,%eax */
      0xc3,             /* ret */
      0x48, 0x89, 0xf8, /* mov %rdi,%rax */
      0xc3              /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_malloc_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x53,                         /* push %ebx */
      0x56,                         /* push %esi */
      0x57,                         /* push %edi */
      0x55,                         /* push %ebp */
      0x31, 0xdb,                   /* xor %ebx,%ebx */
      0x8b, 0x4c, 0x24, 0x14,       /* mov 20(%esp),%ecx */
      0xba, 0x03, 0x00, 0x00, 0x00, /* mov $3,%edx */
      0xbe, 0x22, 0x00, 0x00, 0x00, /* mov $0x22,%esi */
      0xbf, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%edi */
      0x31, 0xed,                   /* xor %ebp,%ebp */
      0xb8, 0xc0, 0x00, 0x00, 0x00, /* mov $192,%eax (mmap2) */
      0xcd, 0x80,                   /* int $0x80 */
      0x5d,                         /* pop %ebp */
      0x5f,                         /* pop %edi */
      0x5e,                         /* pop %esi */
      0x5b,                         /* pop %ebx */
      0xc3                          /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memset_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x08, /* mov 8(%esp),%edi */
      0x89, 0xf8,             /* mov %edi,%eax */
      0x8b, 0x54, 0x24, 0x0c, /* mov 12(%esp),%edx */
      0x8b, 0x4c, 0x24, 0x10, /* mov 16(%esp),%ecx */
      0x85, 0xc9,             /* test %ecx,%ecx */
      0x74, 0x06,             /* je done */
      0x88, 0x17,             /* mov %dl,(%edi) */
      0x47,                   /* inc %edi */
      0x49,                   /* dec %ecx */
      0x75, 0xfa,             /* jne loop */
      0x5f,                   /* pop %edi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memcpy_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x56,                   /* push %esi */
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x0c, /* mov 12(%esp),%edi */
      0x89, 0xf8,             /* mov %edi,%eax */
      0x8b, 0x74, 0x24, 0x10, /* mov 16(%esp),%esi */
      0x8b, 0x4c, 0x24, 0x14, /* mov 20(%esp),%ecx */
      0x85, 0xc9,             /* test %ecx,%ecx */
      0x74, 0x09,             /* je done */
      0x8a, 0x16,             /* mov (%esi),%dl */
      0x88, 0x17,             /* mov %dl,(%edi) */
      0x46,                   /* inc %esi */
      0x47,                   /* inc %edi */
      0x49,                   /* dec %ecx */
      0x75, 0xf7,             /* jne loop */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memmove_stub32(unsigned char *dst, size_t cap,
                                     size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x56,                   /* push %esi */
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x0c, /* mov 12(%esp),%edi */
      0x89, 0xf8,             /* mov %edi,%eax */
      0x8b, 0x74, 0x24, 0x10, /* mov 16(%esp),%esi */
      0x8b, 0x4c, 0x24, 0x14, /* mov 20(%esp),%ecx */
      0x85, 0xc9,             /* test %ecx,%ecx */
      0x74, 0x1d,             /* je done */
      0x39, 0xf7,             /* cmp %esi,%edi */
      0x72, 0x10,             /* jb forward */
      0x01, 0xcf,             /* add %ecx,%edi */
      0x01, 0xce,             /* add %ecx,%esi */
      0x4f,                   /* dec %edi */
      0x4e,                   /* dec %esi */
      0x8a, 0x16,             /* mov (%esi),%dl */
      0x88, 0x17,             /* mov %dl,(%edi) */
      0x49,                   /* dec %ecx */
      0x75, 0xf7,             /* jne backward */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3,                   /* ret */
      0x8a, 0x16,             /* mov (%esi),%dl */
      0x88, 0x17,             /* mov %dl,(%edi) */
      0x46,                   /* inc %esi */
      0x47,                   /* inc %edi */
      0x49,                   /* dec %ecx */
      0x75, 0xf7,             /* jne forward */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memchr_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x08, /* mov 8(%esp),%edi */
      0x8b, 0x54, 0x24, 0x0c, /* mov 12(%esp),%edx */
      0x8b, 0x4c, 0x24, 0x10, /* mov 16(%esp),%ecx */
      0x85, 0xc9,             /* test %ecx,%ecx */
      0x74, 0x08,             /* je not_found */
      0x3a, 0x17,             /* cmp (%edi),%dl */
      0x74, 0x08,             /* je found */
      0x47,                   /* inc %edi */
      0x49,                   /* dec %ecx */
      0x75, 0xf8,             /* jne loop */
      0x31, 0xc0,             /* xor %eax,%eax */
      0x5f,                   /* pop %edi */
      0xc3,                   /* ret */
      0x89, 0xf8,             /* mov %edi,%eax */
      0x5f,                   /* pop %edi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_memcmp_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x56,                   /* push %esi */
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x0c, /* mov 12(%esp),%edi */
      0x8b, 0x74, 0x24, 0x10, /* mov 16(%esp),%esi */
      0x8b, 0x54, 0x24, 0x14, /* mov 20(%esp),%edx */
      0x85, 0xd2,             /* test %edx,%edx */
      0x74, 0x0f,             /* je equal */
      0x0f, 0xb6, 0x07,       /* movzbl (%edi),%eax */
      0x0f, 0xb6, 0x0e,       /* movzbl (%esi),%ecx */
      0x39, 0xc8,             /* cmp %ecx,%eax */
      0x75, 0x0a,             /* jne diff */
      0x47,                   /* inc %edi */
      0x46,                   /* inc %esi */
      0x4a,                   /* dec %edx */
      0x75, 0xf1,             /* jne loop */
      0x31, 0xc0,             /* xor %eax,%eax */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3,                   /* ret */
      0x29, 0xc8,             /* sub %ecx,%eax */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_strlen_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x08, /* mov 8(%esp),%edi */
      0x31, 0xc0,             /* xor %eax,%eax */
      0x80, 0x3c, 0x07, 0x00, /* cmpb $0,(%edi,%eax) */
      0x74, 0x03,             /* je done */
      0x40,                   /* inc %eax */
      0xeb, 0xf7,             /* jmp loop */
      0x5f,                   /* pop %edi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_strcmp_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x56,                   /* push %esi */
      0x57,                   /* push %edi */
      0x8b, 0x7c, 0x24, 0x0c, /* mov 12(%esp),%edi */
      0x8b, 0x74, 0x24, 0x10, /* mov 16(%esp),%esi */
      0x0f, 0xb6, 0x07,       /* movzbl (%edi),%eax */
      0x0f, 0xb6, 0x0e,       /* movzbl (%esi),%ecx */
      0x39, 0xc8,             /* cmp %ecx,%eax */
      0x75, 0x0d,             /* jne diff */
      0x84, 0xc0,             /* test %al,%al */
      0x74, 0x04,             /* je equal */
      0x47,                   /* inc %edi */
      0x46,                   /* inc %esi */
      0xeb, 0xee,             /* jmp loop */
      0x31, 0xc0,             /* xor %eax,%eax */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3,                   /* ret */
      0x29, 0xc8,             /* sub %ecx,%eax */
      0x5f,                   /* pop %edi */
      0x5e,                   /* pop %esi */
      0xc3                    /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_strchr_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x57,                         /* push %edi */
      0x8b, 0x7c, 0x24, 0x08,       /* mov 8(%esp),%edi */
      0x0f, 0xb6, 0x54, 0x24, 0x0c, /* movzbl 12(%esp),%edx */
      0x0f, 0xb6, 0x07,             /* movzbl (%edi),%eax */
      0x38, 0xd0,                   /* cmp %dl,%al */
      0x74, 0x0b,                   /* je found */
      0x84, 0xc0,                   /* test %al,%al */
      0x74, 0x03,                   /* je not_found */
      0x47,                         /* inc %edi */
      0xeb, 0xf2,                   /* jmp loop */
      0x31, 0xc0,                   /* xor %eax,%eax */
      0x5f,                         /* pop %edi */
      0xc3,                         /* ret */
      0x89, 0xf8,                   /* mov %edi,%eax */
      0x5f,                         /* pop %edi */
      0xc3                          /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_realloc_stub32(unsigned char *dst, size_t cap,
                                     size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      /*
       * Stack at entry: [esp]=ret, [esp+4]=payload (ptr, 0=nil), [esp+8]=state,
       * [esp+12]=type_info, [esp+16]=n
       */
      0x8b, 0x4c, 0x24, 0x10, /* mov 16(%esp),%ecx  <- size (n) */
      0x85, 0xc9,             /* test %ecx,%ecx */
      0x74, 0x77,             /* je ret_zero (n == 0) */
      /*
       * nil == payload == 0 (type_info carries a nonzero tag)
       */
      0x8b, 0x44, 0x24, 0x04, /* mov 4(%esp),%eax  <- payload */
      0x85, 0xc0,             /* test %eax,%eax */
      0x74, 0x48,             /* je alloc_fresh (payload == 0 -> nil) */
      0x90, 0x90, 0x90, 0x90, /* nop (was the stale type_info check) */
      0x90, 0x90, 0x90, 0x90, /* nop */
      /*
       * have_ptr: realloc existing allocation
       */
      0x53, /* push %ebx */
      0x56, /* push %esi */
      0x57, /* push %edi */
      0x55, /* push %ebp */
      0x8b, 0x74, 0x24,
      0x14, /* mov 20(%esp),%esi  <- payload (after 4 pushes) */
      0x8b, 0x4c, 0x24, 0x20,       /* mov 32(%esp),%ecx  <- size (n) */
      0x51,                         /* push %ecx */
      0x56,                         /* push %esi */
      0x31, 0xdb,                   /* xor %ebx,%ebx */
      0xba, 0x03, 0x00, 0x00, 0x00, /* mov $3,%edx */
      0xbe, 0x22, 0x00, 0x00, 0x00, /* mov $0x22,%esi */
      0xbf, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%edi */
      0x31, 0xed,                   /* xor %ebp,%ebp */
      0xb8, 0xc0, 0x00, 0x00, 0x00, /* mov $192,%eax (mmap2) */
      0xcd, 0x80,                   /* int $0x80 */
      0x5e,                         /* pop %esi */
      0x59,                         /* pop %ecx */
      0x89, 0xc7,                   /* mov %eax,%edi */
      0x50,                         /* push %eax */
      0x85, 0xc9,                   /* test %ecx,%ecx */
      0x74, 0x09,                   /* je done */
      0x8a, 0x16,                   /* mov (%esi),%dl */
      0x88, 0x17,                   /* mov %dl,(%edi) */
      0x46,                         /* inc %esi */
      0x47,                         /* inc %edi */
      0x49,                         /* dec %ecx */
      0x75, 0xf3,                   /* jne copy_loop */
      0x58,                         /* pop %eax */
      0x5d,                         /* pop %ebp */
      0x5f,                         /* pop %edi */
      0x5e,                         /* pop %esi */
      0x5b,                         /* pop %ebx */
      0xc3,                         /* ret */
      /*
       * zero: p is nil, allocate new
       */
      0x53,                         /* push %ebx */
      0x56,                         /* push %esi */
      0x57,                         /* push %edi */
      0x55,                         /* push %ebp */
      0x31, 0xdb,                   /* xor %ebx,%ebx */
      0x8b, 0x4c, 0x24, 0x20,       /* mov 32(%esp),%ecx  <- size (n) */
      0xba, 0x03, 0x00, 0x00, 0x00, /* mov $3,%edx */
      0xbe, 0x22, 0x00, 0x00, 0x00, /* mov $0x22,%esi */
      0xbf, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%edi */
      0x31, 0xed,                   /* xor %ebp,%ebp */
      0xb8, 0xc0, 0x00, 0x00, 0x00, /* mov $192,%eax (mmap2) */
      0xcd, 0x80,                   /* int $0x80 */
      0x5d,                         /* pop %ebp */
      0x5f,                         /* pop %edi */
      0x5e,                         /* pop %esi */
      0x5b,                         /* pop %ebx */
      0xc3,                         /* ret */
      0x31, 0xc0,                   /* xor %eax,%eax */
      0xc3                          /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_calloc_stub32(unsigned char *dst, size_t cap,
                                    size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x8b, 0x4c, 0x24, 0x04,       /* mov 4(%esp),%ecx */
      0x0f, 0xaf, 0x4c, 0x24, 0x08, /* imul 8(%esp),%ecx */
      0x70, 0x23,                   /* jo unsupported */
      0x53,                         /* push %ebx */
      0x56,                         /* push %esi */
      0x57,                         /* push %edi */
      0x55,                         /* push %ebp */
      0x31, 0xdb,                   /* xor %ebx,%ebx */
      0xba, 0x03, 0x00, 0x00, 0x00, /* mov $3,%edx */
      0xbe, 0x22, 0x00, 0x00, 0x00, /* mov $0x22,%esi */
      0xbf, 0xff, 0xff, 0xff, 0xff, /* mov $-1,%edi */
      0x31, 0xed,                   /* xor %ebp,%ebp */
      0xb8, 0xc0, 0x00, 0x00, 0x00, /* mov $192,%eax (mmap2) */
      0xcd, 0x80,                   /* int $0x80 */
      0x5d,                         /* pop %ebp */
      0x5f,                         /* pop %edi */
      0x5e,                         /* pop %esi */
      0x5b,                         /* pop %ebx */
      0xc3,                         /* ret */
      0x31, 0xc0,                   /* xor %eax,%eax */
      0xc3                          /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static bool test_emit_free_stub32(unsigned char *dst, size_t cap,
                                  size_t *out_len) {
  unsigned char *p = dst;
  size_t n = cap;
  const unsigned char code[] = {
      0x31, 0xc0, /* xor %eax,%eax */
      0xc3        /* ret */
  };
  if (!test_emit(&p, &n, code, sizeof(code)))
    return false;
  if (out_len)
    *out_len = sizeof(code);
  return true;
}

static size_t test_emit_harness(unsigned char *dst, size_t cap,
                                ny_test_link_ret_kind_t ret_kind,
                                const char *expected, uint64_t text_base,
                                uint64_t harness_off, uint64_t rt_main_off) {
  unsigned char *p = dst;
  size_t n = cap;
  if (test_link_ret_is_f64(ret_kind)) {
    double d = strtod(expected, NULL);
    uint64_t bits = 0;
    memmove(&bits, &d, sizeof(bits));
    if (!test_u8(&p, &n, 0xe8))
      return 0;
    size_t call_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0))
      return 0;
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0x66, 0x48, 0x0f, 0x7e, 0xc0}, 5) ||
        !test_emit(&p, &n, (const unsigned char[]){0x48, 0xb9}, 2) ||
        !test_u64le(&p, &n, bits) ||
        !test_emit(&p, &n,
                   (const unsigned char[]){0x48, 0x31, 0xff, 0x48, 0x39, 0xc8,
                                           0x40, 0x0f, 0x95, 0xc7},
                   10) ||
        !test_emit(
            &p, &n,
            (const unsigned char[]){0xb8, 0x3c, 0x00, 0x00, 0x00, 0x0f, 0x05},
            7))
      return 0;
    uint64_t call_site = text_base + harness_off + call_disp;
    int64_t rel = (int64_t)(text_base + rt_main_off) - (int64_t)(call_site + 4);
    memmove(dst + call_disp, &(int32_t){(int32_t)rel}, 4);
  } else if (test_link_ret_is_f32(ret_kind)) {
    float f = strtof(expected, NULL);
    uint32_t bits = 0;
    memmove(&bits, &f, sizeof(bits));
    if (!test_u8(&p, &n, 0xe8))
      return 0;
    size_t call_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0))
      return 0;
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0x66, 0x0f, 0x7e, 0xc0, 0x3d}, 5) ||
        !test_u32le(&p, &n, bits) ||
        !test_emit(&p, &n,
                   (const unsigned char[]){0x48, 0x31, 0xff, 0x40, 0x0f, 0x95,
                                           0xc7, 0xb8, 0x3c, 0x00, 0x00, 0x00,
                                           0x0f, 0x05},
                   14))
      return 0;
    uint64_t call_site = text_base + harness_off + call_disp;
    int64_t rel = (int64_t)(text_base + rt_main_off) - (int64_t)(call_site + 4);
    memmove(dst + call_disp, &(int32_t){(int32_t)rel}, 4);
  } else {
    uint64_t val = (uint64_t)strtoull(expected, NULL, 0);
    unsigned bits = test_link_ret_bits(ret_kind);
    if (!test_u8(&p, &n, 0xe8))
      return 0;
    size_t call_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0))
      return 0;
    if (bits == 64) {
      if (!test_emit(&p, &n, (const unsigned char[]){0x48, 0xb9}, 2) ||
          !test_u64le(&p, &n, val) ||
          !test_emit(&p, &n,
                     (const unsigned char[]){0x48, 0x31, 0xff, 0x48, 0x39, 0xc8,
                                             0x40, 0x0f, 0x95, 0xc7},
                     10))
        return 0;
    } else if (bits == 32) {
      if (!test_emit(&p, &n, (const unsigned char[]){0x3d}, 1) ||
          !test_u32le(&p, &n, (uint32_t)val) ||
          !test_emit(&p, &n, (const unsigned char[]){0x40, 0x0f, 0x95, 0xc7},
                     4))
        return 0;
    } else if (bits == 16) {
      if (!test_emit(&p, &n, (const unsigned char[]){0x66, 0x3d}, 2) ||
          !test_emit(&p, &n,
                     (const unsigned char[]){(unsigned char)val,
                                             (unsigned char)(val >> 8)},
                     2) ||
          !test_emit(&p, &n, (const unsigned char[]){0x40, 0x0f, 0x95, 0xc7},
                     4))
        return 0;
    } else {
      if (!test_emit(&p, &n,
                     (const unsigned char[]){0x3c, (unsigned char)val, 0x40,
                                             0x0f, 0x95, 0xc7},
                     6))
        return 0;
    }
    if (!test_emit(
            &p, &n,
            (const unsigned char[]){0xb8, 0x3c, 0x00, 0x00, 0x00, 0x0f, 0x05},
            7))
      return 0;
    uint64_t call_site = text_base + harness_off + call_disp;
    int64_t rel = (int64_t)(text_base + rt_main_off) - (int64_t)(call_site + 4);
    memmove(dst + call_disp, &(int32_t){(int32_t)rel}, 4);
  }
  return (size_t)(p - dst);
}

static size_t test_emit_harness32(unsigned char *dst, size_t cap,
                                  ny_test_link_ret_kind_t ret_kind,
                                  const char *expected, uint32_t text_base,
                                  uint32_t harness_off, uint32_t rt_main_off) {
  unsigned char *p = dst;
  size_t n = cap;
  if (!test_u8(&p, &n, 0xe8))
    return 0;
  size_t call_disp = (size_t)(p - dst);
  if (!test_u32le(&p, &n, 0))
    return 0;
  if (test_link_ret_is_f64(ret_kind)) {
    double d = strtod(expected, NULL);
    uint64_t bits = 0;
    memmove(&bits, &d, sizeof(bits));
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0x83, 0xec, 0x08, 0xdd, 0x1c, 0x24,
                                           0x8b, 0x04, 0x24, 0x3d},
                   10) ||
        !test_u32le(&p, &n, (uint32_t)bits) ||
        !test_emit(&p, &n, (const unsigned char[]){0x0f, 0x85}, 2))
      return 0;
    size_t jne_low_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0) ||
        !test_emit(&p, &n,
                   (const unsigned char[]){0x8b, 0x44, 0x24, 0x04, 0x3d}, 5) ||
        !test_u32le(&p, &n, (uint32_t)(bits >> 32)) ||
        !test_emit(&p, &n, (const unsigned char[]){0x0f, 0x85}, 2))
      return 0;
    size_t jne_high_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0) ||
        !test_emit(&p, &n,
                   (const unsigned char[]){0x83, 0xc4, 0x08, 0x31, 0xdb, 0xb8,
                                           0x01, 0x00, 0x00, 0x00, 0xcd, 0x80},
                   12))
      return 0;
    size_t fail_off = (size_t)(p - dst);
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0x83, 0xc4, 0x08, 0xbb, 0x01, 0x00,
                                           0x00, 0x00, 0xb8, 0x01, 0x00, 0x00,
                                           0x00, 0xcd, 0x80},
                   15))
      return 0;
    int32_t low_rel =
        (int32_t)((int64_t)fail_off - (int64_t)(jne_low_disp + 4));
    int32_t high_rel =
        (int32_t)((int64_t)fail_off - (int64_t)(jne_high_disp + 4));
    memmove(dst + jne_low_disp, &low_rel, 4);
    memmove(dst + jne_high_disp, &high_rel, 4);
  } else if (test_link_ret_is_f32(ret_kind)) {
    float f = strtof(expected, NULL);
    uint32_t bits = 0;
    memmove(&bits, &f, sizeof(bits));
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0x83, 0xec, 0x04, 0xd9, 0x1c, 0x24,
                                           0x8b, 0x04, 0x24, 0x83, 0xc4, 0x04,
                                           0x3d},
                   13) ||
        !test_u32le(&p, &n, bits) ||
        !test_emit(&p, &n,
                   (const unsigned char[]){0x0f, 0x95, 0xc3, 0x0f, 0xb6, 0xdb,
                                           0xb8, 0x01, 0x00, 0x00, 0x00, 0xcd,
                                           0x80},
                   13))
      return 0;
  } else if (ret_kind == NY_TEST_LINK_RET_I64) {
    uint64_t val = (uint64_t)strtoull(expected, NULL, 0);
    /*
     * i386 cdecl returns i64 in edx:eax (edx = high, eax = low).
     */
    if (!test_emit(&p, &n, (const unsigned char[]){0x3d}, 1) ||
        !test_u32le(&p, &n, (uint32_t)val) ||
        !test_emit(&p, &n, (const unsigned char[]){0x0f, 0x85}, 2))
      return 0;
    size_t jne_low_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0) ||
        !test_emit(&p, &n, (const unsigned char[]){0x81, 0xfa}, 2) ||
        !test_u32le(&p, &n, (uint32_t)(val >> 32)) ||
        !test_emit(&p, &n, (const unsigned char[]){0x0f, 0x85}, 2))
      return 0;
    size_t jne_high_disp = (size_t)(p - dst);
    if (!test_u32le(&p, &n, 0) ||
        !test_emit(&p, &n,
                   (const unsigned char[]){0x31, 0xdb, 0xb8, 0x01, 0x00, 0x00,
                                           0x00, 0xcd, 0x80},
                   9))
      return 0;
    size_t fail_off = (size_t)(p - dst);
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0xbb, 0x01, 0x00, 0x00, 0x00, 0xb8,
                                           0x01, 0x00, 0x00, 0x00, 0xcd, 0x80},
                   12))
      return 0;
    int32_t low_rel =
        (int32_t)((int64_t)fail_off - (int64_t)(jne_low_disp + 4));
    int32_t high_rel =
        (int32_t)((int64_t)fail_off - (int64_t)(jne_high_disp + 4));
    memmove(dst + jne_low_disp, &low_rel, 4);
    memmove(dst + jne_high_disp, &high_rel, 4);
  } else {
    uint32_t val = (uint32_t)strtoul(expected, NULL, 0);
    unsigned bits = test_link_ret_bits(ret_kind);
    if (!test_emit(&p, &n, (const unsigned char[]){0x3d}, 1) ||
        !test_u32le(&p, &n, val))
      return 0;
    if (bits == 16) {
      p -= 5;
      n += 5;
      if (!test_emit(&p, &n,
                     (const unsigned char[]){0x66, 0x3d, (unsigned char)val,
                                             (unsigned char)(val >> 8)},
                     4))
        return 0;
    } else if (bits == 8) {
      p -= 5;
      n += 5;
      if (!test_emit(&p, &n, (const unsigned char[]){0x3c, (unsigned char)val},
                     2))
        return 0;
    }
    if (!test_emit(&p, &n,
                   (const unsigned char[]){0x0f, 0x95, 0xc3, 0x0f, 0xb6, 0xdb,
                                           0xb8, 0x01, 0x00, 0x00, 0x00, 0x89,
                                           0xd9, 0xcd, 0x80},
                   15))
      return 0;
  }
  uint32_t call_site = text_base + harness_off + (uint32_t)call_disp;
  int32_t rel =
      (int32_t)((int64_t)(text_base + rt_main_off) - (int64_t)(call_site + 4));
  memmove(dst + call_disp, &rel, 4);
  return (size_t)(p - dst);
}

static bool test_ar_read_symtab(const unsigned char *data, size_t size,
                                ny_test_ar_symtab_t *out) {
  if (!data || size < 8 || memcmp(data, "!<arch>\n", 8) != 0)
    return false;
  size_t off = 8;
  uint32_t first_sym_off = 0;
  while (off <= size && sizeof(ny_test_ar_hdr_t) <= size - off) {
    ny_test_ar_hdr_t hdr;
    memmove(&hdr, data + off, sizeof(hdr));
    if (hdr.ar_fmag[0] != 0x60 || hdr.ar_fmag[1] != 0x0a)
      return false;
    char sz_buf[11];
    memmove(sz_buf, hdr.ar_size, 10);
    sz_buf[10] = '\0';
    long raw_size = atol(sz_buf);
    if (raw_size < 0)
      return false;
    size_t member_size = (size_t)raw_size;
    size_t data_off = off + sizeof(ny_test_ar_hdr_t);
    if (member_size > size - data_off)
      return false;
    if (hdr.ar_name[0] == '/' && hdr.ar_name[1] == ' ' && !first_sym_off) {
      first_sym_off = (uint32_t)off;
    }
    size_t padded = member_size + (member_size & 1);
    off = data_off + padded;
  }
  if (!first_sym_off)
    return false;
  ny_test_ar_hdr_t sh;
  memmove(&sh, data + first_sym_off, sizeof(sh));
  char ssz[11];
  memmove(ssz, sh.ar_size, 10);
  ssz[10] = '\0';
  long sym_size = atol(ssz);
  if (sym_size < 4)
    return false;
  size_t sym_payload = (size_t)sym_size;
  size_t sym_data_off = first_sym_off + sizeof(ny_test_ar_hdr_t);
  if (!ny_test_elf_range_u64(sym_data_off, sym_payload, size))
    return false;
  unsigned char *sym_data = (unsigned char *)(data + sym_data_off);
  uint32_t count = 0;
  memmove(&count, sym_data, 4);
  count = __builtin_bswap32(count);
  if ((size_t)count > (sym_payload - 4) / 4)
    return false;
  size_t names_len = sym_payload - 4 - (size_t)count * 4;
  uint32_t *offsets = (uint32_t *)malloc((size_t)count * sizeof(uint32_t));
  if (!offsets)
    return false;
  int *worker_offsets = NULL;
  FILE *batch = count && count <= 100000 && sym_payload <= NY_READ_LIMIT
                    ? ny_read_begin() : NULL;
  if (batch) {
    if (fwrite(sym_data, 1, sym_payload, batch) == sym_payload)
      worker_offsets = ny_read_numbers(batch, "test-ar-offsets", count);
    fclose(batch);
  }
  for (uint32_t i = 0; i < count; ++i) {
    uint32_t word;
    memcpy(&word, sym_data + 4 + i * 4, sizeof(word));
    uint32_t native = __builtin_bswap32(word);
    offsets[i] = worker_offsets && (uint32_t)worker_offsets[i] == native
                     ? (uint32_t)worker_offsets[i] : native;
  }
  free(worker_offsets);
  char *names = (char *)malloc(names_len);
  if (!names) {
    free(offsets);
    return false;
  }
  memmove(names, sym_data + 4 + count * 4, names_len);
  out->offsets = offsets;
  out->names = names;
  out->count = count;
  out->names_len = names_len;
  return true;
}

static void test_ar_free_symtab(ny_test_ar_symtab_t *st) {
  if (st) {
    free(st->offsets);
    free(st->names);
    st->offsets = NULL;
    st->names = NULL;
    st->count = 0;
    st->names_len = 0;
  }
}

static uint32_t test_ar_find_symbol(const ny_test_ar_symtab_t *st,
                                    const char *name) {
  if (!st || !name || !st->names)
    return 0;
  size_t offset = 0;
  for (uint32_t i = 0; i < st->count && offset < st->names_len; ++i) {
    const char *p = st->names + offset;
    size_t remaining = st->names_len - offset;
    const char *end = (const char *)memchr(p, '\0', remaining);
    if (!end)
      return 0;
    if (strcmp(p, name) == 0)
      return st->offsets[i];
    offset += (size_t)(end - p) + 1;
  }
  return 0;
}

static unsigned char *test_ar_extract_member(const unsigned char *data,
                                             size_t size, uint32_t member_off,
                                             size_t *out_size) {
  if (!data || member_off > size ||
      sizeof(ny_test_ar_hdr_t) > size - member_off) {
    if (out_size)
      *out_size = 0;
    return NULL;
  }
  ny_test_ar_hdr_t hdr;
  memmove(&hdr, data + member_off, sizeof(hdr));
  if (hdr.ar_fmag[0] != 0x60 || hdr.ar_fmag[1] != 0x0a) {
    if (out_size)
      *out_size = 0;
    return NULL;
  }
  char sz_buf[11];
  memmove(sz_buf, hdr.ar_size, 10);
  sz_buf[10] = '\0';
  long raw_size = atol(sz_buf);
  if (raw_size < 0) {
    if (out_size)
      *out_size = 0;
    return NULL;
  }
  size_t member_size = (size_t)raw_size;
  size_t data_off = member_off + sizeof(ny_test_ar_hdr_t);
  if (member_size > size - data_off) {
    if (out_size)
      *out_size = 0;
    return NULL;
  }
  unsigned char *buf = (unsigned char *)malloc(member_size);
  if (!buf) {
    if (out_size)
      *out_size = 0;
    return NULL;
  }
  memmove(buf, data + data_off, member_size);
  if (out_size)
    *out_size = member_size;
  return buf;
}

static bool test_link_extract_elf64_archive_member(
    const unsigned char *archive_data, size_t archive_size, uint32_t member_off,
    unsigned char **text_io, size_t *text_cap_io, size_t *linked_text_len_io,
    ny_test_link_sym_t *defs, size_t *def_count_io) {
  size_t member_size = 0;
  unsigned char *member = test_ar_extract_member(archive_data, archive_size,
                                                 member_off, &member_size);
  if (!member || member_size == 0) {
    free(member);
    return false;
  }
  bool ok = false;
  ny_test_elf64_ehdr_t meh;
  if (member_size < sizeof(meh))
    goto done;
  memmove(&meh, member, sizeof(meh));
  if (meh.e_ident[0] != 0x7f || meh.e_ident[1] != 'E' ||
      meh.e_ident[2] != 'L' || meh.e_ident[3] != 'F' || meh.e_ident[4] != 2 ||
      meh.e_ident[5] != 1 || meh.e_type != 1 || meh.e_machine != 62 ||
      meh.e_shentsize != sizeof(ny_test_elf64_shdr_t) ||
      !ny_test_elf_range_u64(
          meh.e_shoff, (uint64_t)meh.e_shnum * sizeof(ny_test_elf64_shdr_t),
          member_size))
    goto done;
  ny_test_elf64_shdr_t *msh =
      (ny_test_elf64_shdr_t *)(void *)(member + meh.e_shoff);
  if (meh.e_shstrndx >= meh.e_shnum ||
      !ny_test_elf_range_u64(msh[meh.e_shstrndx].sh_offset,
                             msh[meh.e_shstrndx].sh_size, member_size))
    goto done;
  const char *mshstr = (const char *)(member + msh[meh.e_shstrndx].sh_offset);
  int mtext_i = -1, mrodata_i = -1, mdata_i = -1, msym_i = -1, mstr_i = -1;
  for (int mi = 0; mi < meh.e_shnum; ++mi) {
    const char *mn = msh[mi].sh_name < msh[meh.e_shstrndx].sh_size
                         ? mshstr + msh[mi].sh_name
                         : "";
    if (strcmp(mn, ".text") == 0)
      mtext_i = mi;
    else if (strcmp(mn, ".rodata") == 0)
      mrodata_i = mi;
    else if (strcmp(mn, ".data") == 0)
      mdata_i = mi;
    else if (strcmp(mn, ".symtab") == 0)
      msym_i = mi;
    else if (strcmp(mn, ".strtab") == 0)
      mstr_i = mi;
  }
  if (mtext_i < 0 || msym_i < 0 || mstr_i < 0 ||
      !ny_test_elf_range_u64(msh[mtext_i].sh_offset, msh[mtext_i].sh_size,
                             member_size) ||
      !ny_test_elf_range_u64(msh[msym_i].sh_offset, msh[msym_i].sh_size,
                             member_size) ||
      !ny_test_elf_range_u64(msh[mstr_i].sh_offset, msh[mstr_i].sh_size,
                             member_size) ||
      (mrodata_i >= 0 &&
       !ny_test_elf_range_u64(msh[mrodata_i].sh_offset, msh[mrodata_i].sh_size,
                              member_size)) ||
      (mdata_i >= 0 &&
       !ny_test_elf_range_u64(msh[mdata_i].sh_offset, msh[mdata_i].sh_size,
                              member_size)))
    goto done;

  size_t append_off = *linked_text_len_io;
  size_t mtext_len = (size_t)msh[mtext_i].sh_size;
  size_t mrodata_len = mrodata_i >= 0 ? (size_t)msh[mrodata_i].sh_size : 0;
  size_t mdata_len = mdata_i >= 0 ? (size_t)msh[mdata_i].sh_size : 0;
  size_t rodata_off = append_off + mtext_len;
  size_t data_off = rodata_off + mrodata_len;
  size_t total_needed = data_off + mdata_len;
  if (total_needed > *text_cap_io) {
    size_t new_cap = *text_cap_io ? *text_cap_io : 4096;
    while (new_cap < total_needed + 4096)
      new_cap *= 2;
    unsigned char *nt = (unsigned char *)realloc(*text_io, new_cap);
    if (!nt)
      goto done;
    *text_io = nt;
    *text_cap_io = new_cap;
  }
  memmove(*text_io + append_off, member + msh[mtext_i].sh_offset, mtext_len);
  if (mrodata_i >= 0)
    memmove(*text_io + rodata_off, member + msh[mrodata_i].sh_offset,
            mrodata_len);
  if (mdata_i >= 0)
    memmove(*text_io + data_off, member + msh[mdata_i].sh_offset, mdata_len);

  ny_test_elf64_sym_t *msym =
      (ny_test_elf64_sym_t *)(void *)(member + msh[msym_i].sh_offset);
  size_t msym_count =
      msh[msym_i].sh_entsize
          ? (size_t)(msh[msym_i].sh_size / msh[msym_i].sh_entsize)
          : 0;
  const char *mstrtab = (const char *)(member + msh[mstr_i].sh_offset);
  size_t mstrtab_len = (size_t)msh[mstr_i].sh_size;
  for (size_t mj = 0; mj < msym_count && mj < 4096; ++mj) {
    if (msym[mj].st_name >= mstrtab_len)
      continue;
    const char *mn = mstrtab + msym[mj].st_name;
    if (!mn[0])
      continue;
    uint16_t sym_sec = (uint16_t)msym[mj].st_shndx;
    size_t sym_base_off;
    if (sym_sec == (uint16_t)mtext_i)
      sym_base_off = append_off;
    else if (mrodata_i >= 0 && sym_sec == (uint16_t)mrodata_i)
      sym_base_off = rodata_off;
    else if (mdata_i >= 0 && sym_sec == (uint16_t)mdata_i)
      sym_base_off = data_off;
    else
      continue;
    if (*def_count_io >= 256)
      goto done;
    if (test_link_sym_index(defs, *def_count_io, mn) < 0) {
      snprintf(defs[*def_count_io].name, sizeof(defs[*def_count_io].name), "%s",
               mn);
      defs[*def_count_io].off = (uint64_t)(sym_base_off + msym[mj].st_value);
      defs[*def_count_io].shndx = sym_sec == (uint16_t)mtext_i ? 1 : 2;
      defs[*def_count_io].defined = true;
      (*def_count_io)++;
    }
  }
  *linked_text_len_io = append_off + ((total_needed - append_off + 15u) & ~15u);
  ok = true;
done:
  free(member);
  return ok;
}

static bool test_link_extract_elf32_archive_member(
    const unsigned char *archive_data, size_t archive_size, uint32_t member_off,
    unsigned char **text_io, size_t *text_cap_io, size_t *linked_text_len_io,
    ny_test_link_sym_t *defs, size_t *def_count_io) {
  size_t member_size = 0;
  unsigned char *member = test_ar_extract_member(archive_data, archive_size,
                                                 member_off, &member_size);
  if (!member || member_size == 0) {
    free(member);
    return false;
  }
  bool ok = false;
  ny_test_elf32_ehdr_t meh;
  if (member_size < sizeof(meh))
    goto done;
  memmove(&meh, member, sizeof(meh));
  if (meh.e_ident[0] != 0x7f || meh.e_ident[1] != 'E' ||
      meh.e_ident[2] != 'L' || meh.e_ident[3] != 'F' || meh.e_ident[4] != 1 ||
      meh.e_ident[5] != 1 || meh.e_type != 1 || meh.e_machine != 3 ||
      meh.e_shentsize != sizeof(ny_test_elf32_shdr_t) ||
      !ny_test_elf_range_u64(
          meh.e_shoff, (uint64_t)meh.e_shnum * sizeof(ny_test_elf32_shdr_t),
          member_size))
    goto done;
  ny_test_elf32_shdr_t *msh =
      (ny_test_elf32_shdr_t *)(void *)(member + meh.e_shoff);
  if (meh.e_shstrndx >= meh.e_shnum ||
      !ny_test_elf_range_u64(msh[meh.e_shstrndx].sh_offset,
                             msh[meh.e_shstrndx].sh_size, member_size))
    goto done;
  const char *mshstr = (const char *)(member + msh[meh.e_shstrndx].sh_offset);
  int mtext_i = -1, mrodata_i = -1, mdata_i = -1, msym_i = -1, mstr_i = -1;
  for (int mi = 0; mi < meh.e_shnum; ++mi) {
    const char *mn = msh[mi].sh_name < msh[meh.e_shstrndx].sh_size
                         ? mshstr + msh[mi].sh_name
                         : "";
    if (strcmp(mn, ".text") == 0)
      mtext_i = mi;
    else if (strcmp(mn, ".rodata") == 0)
      mrodata_i = mi;
    else if (strcmp(mn, ".data") == 0)
      mdata_i = mi;
    else if (strcmp(mn, ".symtab") == 0)
      msym_i = mi;
    else if (strcmp(mn, ".strtab") == 0)
      mstr_i = mi;
  }
  if (mtext_i < 0 || msym_i < 0 || mstr_i < 0 ||
      !ny_test_elf_range_u64(msh[mtext_i].sh_offset, msh[mtext_i].sh_size,
                             member_size) ||
      !ny_test_elf_range_u64(msh[msym_i].sh_offset, msh[msym_i].sh_size,
                             member_size) ||
      !ny_test_elf_range_u64(msh[mstr_i].sh_offset, msh[mstr_i].sh_size,
                             member_size) ||
      (mrodata_i >= 0 &&
       !ny_test_elf_range_u64(msh[mrodata_i].sh_offset, msh[mrodata_i].sh_size,
                              member_size)) ||
      (mdata_i >= 0 &&
       !ny_test_elf_range_u64(msh[mdata_i].sh_offset, msh[mdata_i].sh_size,
                              member_size)))
    goto done;

  size_t append_off = *linked_text_len_io;
  size_t mtext_len = (size_t)msh[mtext_i].sh_size;
  size_t mrodata_len = mrodata_i >= 0 ? (size_t)msh[mrodata_i].sh_size : 0;
  size_t mdata_len = mdata_i >= 0 ? (size_t)msh[mdata_i].sh_size : 0;
  size_t rodata_off = append_off + mtext_len;
  size_t data_off = rodata_off + mrodata_len;
  size_t total_needed = data_off + mdata_len;
  if (total_needed > *text_cap_io) {
    size_t new_cap = *text_cap_io ? *text_cap_io : 4096;
    while (new_cap < total_needed + 4096)
      new_cap *= 2;
    unsigned char *nt = (unsigned char *)realloc(*text_io, new_cap);
    if (!nt)
      goto done;
    *text_io = nt;
    *text_cap_io = new_cap;
  }
  memmove(*text_io + append_off, member + msh[mtext_i].sh_offset, mtext_len);
  if (mrodata_i >= 0)
    memmove(*text_io + rodata_off, member + msh[mrodata_i].sh_offset,
            mrodata_len);
  if (mdata_i >= 0)
    memmove(*text_io + data_off, member + msh[mdata_i].sh_offset, mdata_len);

  ny_test_elf32_sym_t *msym =
      (ny_test_elf32_sym_t *)(void *)(member + msh[msym_i].sh_offset);
  size_t msym_count =
      msh[msym_i].sh_entsize
          ? (size_t)(msh[msym_i].sh_size / msh[msym_i].sh_entsize)
          : 0;
  const char *mstrtab = (const char *)(member + msh[mstr_i].sh_offset);
  size_t mstrtab_len = (size_t)msh[mstr_i].sh_size;
  for (size_t mj = 0; mj < msym_count && mj < 4096; ++mj) {
    if (msym[mj].st_name >= mstrtab_len)
      continue;
    const char *mn = mstrtab + msym[mj].st_name;
    if (!mn[0])
      continue;
    uint16_t sym_sec = (uint16_t)msym[mj].st_shndx;
    size_t sym_base_off;
    if (sym_sec == (uint16_t)mtext_i)
      sym_base_off = append_off;
    else if (mrodata_i >= 0 && sym_sec == (uint16_t)mrodata_i)
      sym_base_off = rodata_off;
    else if (mdata_i >= 0 && sym_sec == (uint16_t)mdata_i)
      sym_base_off = data_off;
    else
      continue;
    if (*def_count_io >= 256)
      goto done;
    if (test_link_sym_index(defs, *def_count_io, mn) < 0) {
      snprintf(defs[*def_count_io].name, sizeof(defs[*def_count_io].name), "%s",
               mn);
      defs[*def_count_io].off = (uint64_t)(sym_base_off + msym[mj].st_value);
      defs[*def_count_io].shndx = 1;
      defs[*def_count_io].defined = true;
      (*def_count_io)++;
    }
  }
  *linked_text_len_io = append_off + ((total_needed - append_off + 15u) & ~15u);
  ok = true;
done:
  free(member);
  return ok;
}

static bool test_link_archive_offset_seen(const uint32_t *offsets, size_t count,
                                          uint32_t member_off) {
  for (size_t i = 0; i < count; ++i)
    if (offsets[i] == member_off)
      return true;
  return false;
}

static int test_internal_elf32_link_run(const char *obj_path,
                                        ny_test_link_ret_kind_t ret_kind,
                                        const char *expected,
                                        const char *shape_path,
                                        const char *archive_path) {
#ifndef __linux__
  (void)obj_path;
  (void)ret_kind;
  (void)expected;
  (void)shape_path;
  (void)archive_path;
  return 2;
#else
  ny_test_ar_symtab_t ar_st;
  memset(&ar_st, 0, sizeof(ar_st));
  unsigned char *archive_data = NULL;
  size_t archive_size = 0;
  if (archive_path && *archive_path) {
    struct stat ar_stbuf;
    if (stat(archive_path, &ar_stbuf) != 0 || ar_stbuf.st_size <= 0 ||
        ar_stbuf.st_size > 32 * 1024 * 1024)
      return 2;
    archive_size = (size_t)ar_stbuf.st_size;
    archive_data = (unsigned char *)malloc(archive_size);
    if (!archive_data)
      return 2;
    FILE *arf = fopen(archive_path, "rb");
    if (!arf) {
      free(archive_data);
      return 2;
    }
    bool arok = fread(archive_data, 1, archive_size, arf) == archive_size;
    fclose(arf);
    if (!arok || !test_ar_read_symtab(archive_data, archive_size, &ar_st)) {
      free(archive_data);
      archive_data = NULL;
      ar_st.count = 0;
    }
  }

  struct stat st;
  if (stat(obj_path, &st) != 0 || st.st_size <= 0 ||
      st.st_size > 16 * 1024 * 1024) {
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  FILE *f = fopen(obj_path, "rb");
  if (!f) {
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  unsigned char *obj = (unsigned char *)malloc((size_t)st.st_size);
  if (!obj) {
    fclose(f);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  bool ok = fread(obj, 1, (size_t)st.st_size, f) == (size_t)st.st_size;
  fclose(f);
  if (!ok || (size_t)st.st_size < sizeof(ny_test_elf32_ehdr_t)) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  ny_test_elf32_ehdr_t eh;
  memmove(&eh, obj, sizeof(eh));
  if (eh.e_ident[0] != 0x7f || eh.e_ident[1] != 'E' || eh.e_ident[2] != 'L' ||
      eh.e_ident[3] != 'F' || eh.e_ident[4] != 1 || eh.e_ident[5] != 1 ||
      eh.e_type != 1 || eh.e_machine != 3 ||
      eh.e_shentsize != sizeof(ny_test_elf32_shdr_t) ||
      !ny_test_elf_range_u64(
          eh.e_shoff, (uint64_t)eh.e_shnum * sizeof(ny_test_elf32_shdr_t),
          (uint64_t)st.st_size)) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  ny_test_elf32_shdr_t *sh = (ny_test_elf32_shdr_t *)(void *)(obj + eh.e_shoff);
  if (eh.e_shstrndx >= eh.e_shnum ||
      !ny_test_elf_range_u64(sh[eh.e_shstrndx].sh_offset,
                             sh[eh.e_shstrndx].sh_size, (uint64_t)st.st_size)) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  const char *shstr = (const char *)(obj + sh[eh.e_shstrndx].sh_offset);
  int text_i = -1, sym_i = -1, str_i = -1, rel_i = -1;
  for (int i = 0; i < eh.e_shnum; ++i) {
    const char *name =
        sh[i].sh_name < sh[eh.e_shstrndx].sh_size &&
        shstr[sh[eh.e_shstrndx].sh_size - 1] == 0 ? shstr + sh[i].sh_name : "";
    if (strcmp(name, ".text") == 0)
      text_i = i;
    else if (strcmp(name, ".symtab") == 0)
      sym_i = i;
    else if (strcmp(name, ".strtab") == 0)
      str_i = i;
    else if (strcmp(name, ".rel.text") == 0)
      rel_i = i;
  }
  test_elf_read_sections(obj, (size_t)st.st_size, &text_i, &sym_i, &str_i, &rel_i, NULL);
  if (text_i < 0 || sym_i < 0 || str_i < 0 ||
      !ny_test_elf_range_u64(sh[text_i].sh_offset, sh[text_i].sh_size,
                             (uint64_t)st.st_size) ||
      !ny_test_elf_range_u64(sh[sym_i].sh_offset, sh[sym_i].sh_size,
                             (uint64_t)st.st_size) ||
      !ny_test_elf_range_u64(sh[str_i].sh_offset, sh[str_i].sh_size,
                             (uint64_t)st.st_size)) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  size_t text_len = sh[text_i].sh_size;
  size_t text_cap = text_len + 4096;
  unsigned char *text = (unsigned char *)malloc(text_cap);
  if (!text) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  memmove(text, obj + sh[text_i].sh_offset, text_len);
  ny_test_elf32_sym_t *sym =
      (ny_test_elf32_sym_t *)(void *)(obj + sh[sym_i].sh_offset);
  size_t sym_count = sh[sym_i].sh_entsize
                         ? (size_t)(sh[sym_i].sh_size / sh[sym_i].sh_entsize)
                         : 0;
  const char *strtab = (const char *)(obj + sh[str_i].sh_offset);
  size_t strtab_len = sh[str_i].sh_size;
  ny_test_link_sym_t defs[256];
  size_t def_count = 0;
  uint32_t rt_main_off = 0;
  bool have_rt_main = false;
  for (size_t i = 0; i < sym_count && i < 4096; ++i) {
    if (sym[i].st_name >= strtab_len)
      continue;
    const char *name = strtab + sym[i].st_name;
    if (!name[0])
      continue;
    if (sym[i].st_shndx == (uint16_t)text_i) {
      if (def_count >= sizeof(defs) / sizeof(defs[0])) {
        free(text);
        free(obj);
        free(archive_data);
        test_ar_free_symtab(&ar_st);
        return 2;
      }
      snprintf(defs[def_count].name, sizeof(defs[def_count].name), "%s", name);
      defs[def_count].off = sym[i].st_value;
      defs[def_count].shndx = sym[i].st_shndx;
      defs[def_count].defined = true;
      if (strcmp(name, "rt_main") == 0) {
        rt_main_off = sym[i].st_value;
        have_rt_main = true;
      }
      def_count++;
    }
  }
  if (!have_rt_main) {
    free(text);
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  const uint32_t base = 0x08048000u + 0x1000u;
  size_t linked_text_len = text_len;
#define ELF32_AR_FAIL            \
  do {                           \
    free(text);                  \
    free(obj);                   \
    free(archive_data);          \
    test_ar_free_symtab(&ar_st); \
    return 2;                    \
  } while (0)
  if (rel_i >= 0) {
    if (!ny_test_elf_range_u64(sh[rel_i].sh_offset, sh[rel_i].sh_size,
                               (uint64_t)st.st_size))
      ELF32_AR_FAIL;
    ny_test_elf32_rel_t *rel =
        (ny_test_elf32_rel_t *)(void *)(obj + sh[rel_i].sh_offset);
    size_t rel_count = sh[rel_i].sh_entsize
                           ? (size_t)(sh[rel_i].sh_size / sh[rel_i].sh_entsize)
                           : 0;
    for (size_t i = 0; i < rel_count; ++i) {
      uint32_t type = rel[i].r_info & 0xffu;
      uint32_t si = rel[i].r_info >> 8;
      if (type != 2 || si >= sym_count ||
          !ny_test_elf_range_u64(rel[i].r_offset, 4, text_len) ||
          sym[si].st_name >= strtab_len)
        ELF32_AR_FAIL;
      const char *name = strtab + sym[si].st_name;
      if (test_link_sym_index(defs, def_count, name) >= 0)
        continue;
      bool resolved = false;
      if (archive_data && ar_st.count > 0) {
        uint32_t member_off = test_ar_find_symbol(&ar_st, name);
        if (member_off) {
          size_t member_size = 0;
          unsigned char *member = test_ar_extract_member(
              archive_data, archive_size, member_off, &member_size);
          if (member && member_size > 0) {
            ny_test_elf32_ehdr_t meh;
            if (member_size >= sizeof(meh)) {
              memmove(&meh, member, sizeof(meh));
              if (meh.e_ident[0] == 0x7f && meh.e_ident[1] == 'E' &&
                  meh.e_ident[2] == 'L' && meh.e_ident[3] == 'F' &&
                  meh.e_ident[4] == 1 && meh.e_ident[5] == 1 &&
                  meh.e_type == 1 && meh.e_machine == 3 &&
                  meh.e_shentsize == sizeof(ny_test_elf32_shdr_t) &&
                  ny_test_elf_range_u64(meh.e_shoff,
                                        (uint64_t)meh.e_shnum *
                                            sizeof(ny_test_elf32_shdr_t),
                                        member_size)) {
                ny_test_elf32_shdr_t *msh =
                    (ny_test_elf32_shdr_t *)(void *)(member + meh.e_shoff);
                if (meh.e_shstrndx < meh.e_shnum &&
                    ny_test_elf_range_u64(msh[meh.e_shstrndx].sh_offset,
                                          msh[meh.e_shstrndx].sh_size,
                                          member_size)) {
                  const char *mshstr =
                      (const char *)(member + msh[meh.e_shstrndx].sh_offset);
                  int mtext_i = -1, mrodata_i = -1, mdata_i = -1, msym_i = -1,
                      mstr_i = -1, mrel_i = -1;
                  for (int mi = 0; mi < meh.e_shnum; ++mi) {
                    const char *mn =
                        msh[mi].sh_name < msh[meh.e_shstrndx].sh_size
                            ? mshstr + msh[mi].sh_name
                            : "";
                    if (strcmp(mn, ".text") == 0)
                      mtext_i = mi;
                    else if (strcmp(mn, ".rodata") == 0)
                      mrodata_i = mi;
                    else if (strcmp(mn, ".data") == 0)
                      mdata_i = mi;
                    else if (strcmp(mn, ".symtab") == 0)
                      msym_i = mi;
                    else if (strcmp(mn, ".strtab") == 0)
                      mstr_i = mi;
                    else if (strcmp(mn, ".rel.text") == 0)
                      mrel_i = mi;
                  }
                  if (mtext_i >= 0 && msym_i >= 0 && mstr_i >= 0 &&
                      ny_test_elf_range_u64(msh[mtext_i].sh_offset,
                                            msh[mtext_i].sh_size,
                                            member_size) &&
                      ny_test_elf_range_u64(msh[msym_i].sh_offset,
                                            msh[msym_i].sh_size, member_size) &&
                      ny_test_elf_range_u64(msh[mstr_i].sh_offset,
                                            msh[mstr_i].sh_size, member_size) &&
                      (mrodata_i < 0 ||
                       ny_test_elf_range_u64(msh[mrodata_i].sh_offset,
                                             msh[mrodata_i].sh_size,
                                             member_size)) &&
                      (mdata_i < 0 || ny_test_elf_range_u64(
                                          msh[mdata_i].sh_offset,
                                          msh[mdata_i].sh_size, member_size))) {
                    size_t append_off = linked_text_len;
                    size_t mtext_len = (size_t)msh[mtext_i].sh_size;
                    size_t mrodata_len =
                        mrodata_i >= 0 ? (size_t)msh[mrodata_i].sh_size : 0;
                    size_t mdata_len =
                        mdata_i >= 0 ? (size_t)msh[mdata_i].sh_size : 0;
                    size_t rodata_off = append_off + mtext_len;
                    size_t data_off = rodata_off + mrodata_len;
                    size_t total_needed = data_off + mdata_len;
                    if (total_needed > text_cap) {
                      size_t new_cap = text_cap;
                      while (new_cap < total_needed + 4096)
                        new_cap *= 2;
                      unsigned char *nt =
                          (unsigned char *)realloc(text, new_cap);
                      if (!nt) {
                        free(member);
                        ELF32_AR_FAIL;
                      }
                      text = nt;
                      text_cap = new_cap;
                    }
                    memmove(text + append_off, member + msh[mtext_i].sh_offset,
                            mtext_len);
                    if (mrodata_i >= 0)
                      memmove(text + rodata_off,
                              member + msh[mrodata_i].sh_offset, mrodata_len);
                    if (mdata_i >= 0)
                      memmove(text + data_off, member + msh[mdata_i].sh_offset,
                              mdata_len);
                    ny_test_elf32_sym_t *msym =
                        (ny_test_elf32_sym_t *)(void *)(member +
                                                        msh[msym_i].sh_offset);
                    size_t msym_count = msh[msym_i].sh_entsize
                                            ? (size_t)(msh[msym_i].sh_size /
                                                       msh[msym_i].sh_entsize)
                                            : 0;
                    const char *mstrtab =
                        (const char *)(member + msh[mstr_i].sh_offset);
                    size_t mstrtab_len = (size_t)msh[mstr_i].sh_size;
                    for (size_t mj = 0; mj < msym_count && mj < 4096; ++mj) {
                      if (msym[mj].st_name >= mstrtab_len)
                        continue;
                      const char *mn = mstrtab + msym[mj].st_name;
                      if (!mn[0])
                        continue;
                      uint16_t sym_sec = (uint16_t)msym[mj].st_shndx;
                      size_t sym_base_off;
                      if (sym_sec == (uint16_t)mtext_i) {
                        sym_base_off = append_off;
                      } else if (mrodata_i >= 0 &&
                                 sym_sec == (uint16_t)mrodata_i) {
                        sym_base_off = rodata_off;
                      } else if (mdata_i >= 0 && sym_sec == (uint16_t)mdata_i) {
                        sym_base_off = data_off;
                      } else {
                        continue;
                      }
                      if (def_count >= 256) {
                        free(member);
                        ELF32_AR_FAIL;
                      }
                      if (def_count == 0 ||
                          test_link_sym_index(defs, def_count, mn) < 0) {
                        snprintf(defs[def_count].name,
                                 sizeof(defs[def_count].name), "%s", mn);
                        defs[def_count].off =
                            (uint32_t)(sym_base_off + msym[mj].st_value);
                        defs[def_count].shndx = 1;
                        defs[def_count].defined = true;
                        def_count++;
                      }
                    }
                    size_t member_linked_len = data_off + mdata_len;
                    member_linked_len =
                        append_off +
                        ((member_linked_len - append_off + 15u) & ~15u);
                    /*
                     * Reserve this member before satisfying its own archive
                     * dependencies. Otherwise a dependency member can be
                     * appended at the same offset and overwrite the member we
                     * just copied, making the original symbol point at the
                     * dependency body on ELF32 transitive archive links.
                     */
                    if (linked_text_len < member_linked_len)
                      linked_text_len = member_linked_len;
                    if (mrel_i >= 0 && ny_test_elf_range_u64(
                                           msh[mrel_i].sh_offset,
                                           msh[mrel_i].sh_size, member_size)) {
                      ny_test_elf32_rel_t *mrel =
                          (ny_test_elf32_rel_t
                               *)(void *)(member + msh[mrel_i].sh_offset);
                      size_t mrel_count = msh[mrel_i].sh_entsize
                                              ? (size_t)(msh[mrel_i].sh_size /
                                                         msh[mrel_i].sh_entsize)
                                              : 0;
                      for (size_t mj = 0; mj < mrel_count; ++mj) {
                        uint32_t mtype = mrel[mj].r_info & 0xffu;
                        uint32_t msi = mrel[mj].r_info >> 8;
                        if ((mtype != 1 && mtype != 2 && mtype != 4) ||
                            msi >= msym_count ||
                            msym[msi].st_name >= mstrtab_len ||
                            !ny_test_elf_range_u64(mrel[mj].r_offset, 4,
                                                   mtext_len)) {
                          free(member);
                          ELF32_AR_FAIL;
                        }
                        uint16_t sym_ndx = (uint16_t)msym[msi].st_shndx;
                        uint64_t msaddr = 0;
                        bool msec_sym = false;
                        if (sym_ndx == (uint16_t)mtext_i) {
                          msaddr = base + append_off + msym[msi].st_value;
                          msec_sym = true;
                        } else if (mrodata_i >= 0 &&
                                   sym_ndx == (uint16_t)mrodata_i) {
                          msaddr = base + rodata_off + msym[msi].st_value;
                          msec_sym = true;
                        } else if (mdata_i >= 0 &&
                                   sym_ndx == (uint16_t)mdata_i) {
                          msaddr = base + data_off + msym[msi].st_value;
                          msec_sym = true;
                        }
                        if (!msec_sym) {
                          int mdi = test_link_sym_index(
                              defs, def_count, mstrtab + msym[msi].st_name);
                          if (mdi < 0) {
                            const char *mtarget = mstrtab + msym[msi].st_name;
                            if (archive_data && ar_st.count > 0) {
                              uint32_t dep_off =
                                  test_ar_find_symbol(&ar_st, mtarget);
                              if (dep_off && dep_off != member_off) {
                                if (!test_link_extract_elf32_archive_member(
                                        archive_data, archive_size, dep_off,
                                        &text, &text_cap, &linked_text_len,
                                        defs, &def_count)) {
                                  free(member);
                                  ELF32_AR_FAIL;
                                }
                                member_linked_len = linked_text_len;
                                mdi = test_link_sym_index(defs, def_count,
                                                          mtarget);
                              }
                            }
                            if (mdi < 0 &&
                                (strcmp(mtarget, "malloc") == 0 ||
                                 test_link_is_memset_symbol(mtarget) ||
                                 test_link_is_memcpy_symbol(mtarget) ||
                                 test_link_is_memmove_symbol(mtarget) ||
                                 test_link_is_memchr_symbol(mtarget) ||
                                 test_link_is_memcmp_symbol(mtarget) ||
                                 test_link_is_strlen_symbol(mtarget) ||
                                 test_link_is_strcmp_symbol(mtarget) ||
                                 test_link_is_strchr_symbol(mtarget) ||
                                 test_link_is_realloc_symbol(mtarget) ||
                                 test_link_is_calloc_symbol(mtarget) ||
                                 strcmp(mtarget, "free") == 0)) {
                              size_t stub_off =
                                  (member_linked_len + 15u) & ~15u;
                              if (stub_off + 256 > text_cap) {
                                size_t new_cap = text_cap;
                                while (new_cap < stub_off + 4096)
                                  new_cap *= 2;
                                unsigned char *nt =
                                    (unsigned char *)realloc(text, new_cap);
                                if (!nt) {
                                  free(member);
                                  ELF32_AR_FAIL;
                                }
                                text = nt;
                                text_cap = new_cap;
                              }
                              if (stub_off > member_linked_len)
                                memset(text + member_linked_len, 0x90,
                                       stub_off - member_linked_len);
                              size_t slen = 0;
                              bool emitted = false;
                              if (strcmp(mtarget, "malloc") == 0)
                                emitted = test_emit_malloc_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (strcmp(mtarget, "free") == 0)
                                emitted = test_emit_free_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_memset_symbol(mtarget))
                                emitted = test_emit_memset_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_memcpy_symbol(mtarget))
                                emitted = test_emit_memcpy_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_memmove_symbol(mtarget))
                                emitted = test_emit_memmove_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_memchr_symbol(mtarget))
                                emitted = test_emit_memchr_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_memcmp_symbol(mtarget))
                                emitted = test_emit_memcmp_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_strlen_symbol(mtarget))
                                emitted = test_emit_strlen_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_strcmp_symbol(mtarget))
                                emitted = test_emit_strcmp_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_strchr_symbol(mtarget))
                                emitted = test_emit_strchr_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_realloc_symbol(mtarget))
                                emitted = test_emit_realloc_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              else if (test_link_is_calloc_symbol(mtarget))
                                emitted = test_emit_calloc_stub32(
                                    text + stub_off, text_cap - stub_off,
                                    &slen);
                              if (!emitted || slen == 0 ||
                                  !test_link_add_def(defs, &def_count, mtarget,
                                                     (uint32_t)stub_off)) {
                                free(member);
                                ELF32_AR_FAIL;
                              }
                              member_linked_len = stub_off + slen;
                              mdi =
                                  test_link_sym_index(defs, def_count, mtarget);
                            }
                          }
                          if (mdi < 0) {
                            free(member);
                            ELF32_AR_FAIL;
                          }
                          msaddr = base + defs[mdi].off;
                        }
                        int32_t old_val = 0;
                        memmove(&old_val,
                                member + msh[mtext_i].sh_offset +
                                    mrel[mj].r_offset,
                                4);
                        if (mtype == 1) {
                          int64_t aval = (int64_t)msaddr + (int64_t)old_val;
                          if (aval < INT32_MIN || aval > INT32_MAX) {
                            free(member);
                            ELF32_AR_FAIL;
                          }
                          int32_t av32 = (int32_t)aval;
                          memmove(text + append_off + mrel[mj].r_offset, &av32,
                                  4);
                        } else {
                          uint64_t mpaddr =
                              base + append_off + mrel[mj].r_offset;
                          int64_t mval = (int64_t)msaddr - (int64_t)mpaddr +
                                         (int64_t)old_val;
                          if (mval < INT32_MIN || mval > INT32_MAX) {
                            free(member);
                            ELF32_AR_FAIL;
                          }
                          int32_t mv32 = (int32_t)mval;
                          memmove(text + append_off + mrel[mj].r_offset, &mv32,
                                  4);
                        }
                      }
                    }
                    linked_text_len = member_linked_len;
                    resolved = true;
                  }
                }
              }
            }
            free(member);
          }
        }
      }
      if (!resolved) {
        size_t stub_off = (linked_text_len + 15u) & ~15u;
        if (stub_off + 256 > text_cap) {
          size_t new_cap = text_cap;
          while (new_cap < stub_off + 4096)
            new_cap *= 2;
          unsigned char *nt = (unsigned char *)realloc(text, new_cap);
          if (!nt)
            ELF32_AR_FAIL;
          text = nt;
          text_cap = new_cap;
        }
        if (stub_off > linked_text_len)
          memset(text + linked_text_len, 0x90, stub_off - linked_text_len);
        size_t stub_len = 0;
        bool emitted = false;
        if (strcmp(name, "malloc") == 0)
          emitted = test_emit_malloc_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (strcmp(name, "free") == 0)
          emitted = test_emit_free_stub32(text + stub_off, text_cap - stub_off,
                                          &stub_len);
        else if (test_link_is_memset_symbol(name))
          emitted = test_emit_memset_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_memcpy_symbol(name))
          emitted = test_emit_memcpy_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_memmove_symbol(name))
          emitted = test_emit_memmove_stub32(text + stub_off,
                                             text_cap - stub_off, &stub_len);
        else if (test_link_is_memchr_symbol(name))
          emitted = test_emit_memchr_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_memcmp_symbol(name))
          emitted = test_emit_memcmp_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_strlen_symbol(name))
          emitted = test_emit_strlen_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_strcmp_symbol(name))
          emitted = test_emit_strcmp_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_strchr_symbol(name))
          emitted = test_emit_strchr_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else if (test_link_is_realloc_symbol(name))
          emitted = test_emit_realloc_stub32(text + stub_off,
                                             text_cap - stub_off, &stub_len);
        else if (test_link_is_calloc_symbol(name))
          emitted = test_emit_calloc_stub32(text + stub_off,
                                            text_cap - stub_off, &stub_len);
        else
          ELF32_AR_FAIL;
        if (!emitted || stub_len == 0 ||
            !test_link_add_def(defs, &def_count, name, (uint32_t)stub_off))
          ELF32_AR_FAIL;
        linked_text_len = stub_off + stub_len;
      }
    }
    for (size_t i = 0; i < rel_count; ++i) {
      uint32_t type = rel[i].r_info & 0xffu;
      uint32_t si = rel[i].r_info >> 8;
      if (type != 2 || si >= sym_count ||
          !ny_test_elf_range_u64(rel[i].r_offset, 4, text_len) ||
          sym[si].st_name >= strtab_len)
        ELF32_AR_FAIL;
      const char *name = strtab + sym[si].st_name;
      int di = test_link_sym_index(defs, def_count, name);
      if (di < 0)
        ELF32_AR_FAIL;
      int32_t addend = 0;
      memmove(&addend, text + rel[i].r_offset, 4);
      int64_t val = (int64_t)(base + (uint32_t)defs[di].off) + addend -
                    (int64_t)(base + rel[i].r_offset);
      if (val < INT32_MIN || val > INT32_MAX)
        ELF32_AR_FAIL;
      int32_t v32 = (int32_t)val;
      memmove(text + rel[i].r_offset, &v32, 4);
    }
  }
  size_t harness_off = (linked_text_len + 15u) & ~15u;
  if (harness_off >= text_cap)
    ELF32_AR_FAIL;
  memset(text + linked_text_len, 0x90, harness_off - linked_text_len);
  size_t harness_len =
      test_emit_harness32(text + harness_off, text_cap - harness_off, ret_kind,
                          expected, base, (uint32_t)harness_off, rt_main_off);
  if (harness_len == 0)
    ELF32_AR_FAIL;
  size_t code_len = harness_off + harness_len;
  size_t file_off = 0x1000;
  size_t file_len = file_off + code_len;
  unsigned char *exe = (unsigned char *)calloc(1, file_len);
  if (!exe)
    ELF32_AR_FAIL;
  ny_test_elf32_ehdr_t oh = {0};
  oh.e_ident[0] = 0x7f;
  oh.e_ident[1] = 'E';
  oh.e_ident[2] = 'L';
  oh.e_ident[3] = 'F';
  oh.e_ident[4] = 1;
  oh.e_ident[5] = 1;
  oh.e_ident[6] = 1;
  oh.e_type = 2;
  oh.e_machine = 3;
  oh.e_version = 1;
  oh.e_entry = base + (uint32_t)harness_off;
  oh.e_phoff = sizeof(oh);
  oh.e_ehsize = sizeof(oh);
  oh.e_phentsize = sizeof(ny_test_elf32_phdr_t);
  oh.e_phnum = 1;
  ny_test_elf32_phdr_t ph = {0};
  ph.p_type = 1;
  ph.p_offset = (uint32_t)file_off;
  ph.p_vaddr = base;
  ph.p_paddr = base;
  ph.p_filesz = (uint32_t)code_len;
  ph.p_memsz = (uint32_t)code_len;
  ph.p_flags = 5;
  ph.p_align = 0x1000;
  memmove(exe, &oh, sizeof(oh));
  memmove(exe + oh.e_phoff, &ph, sizeof(ph));
  memmove(exe + file_off, text, code_len);
  char exe_path[PATH_MAX];
  ok = test_write_unique_executable(exe_path, "ny-internal-link-run-elf32", exe,
                                    file_len);
  free(exe);
  free(text);
  free(obj);
  free(archive_data);
  test_ar_free_symtab(&ar_st);
  if (!ok)
    return 2;
  char *run_argv[] = {exe_path, NULL};
  int rc = run_debug_argv(run_argv, 30, 0);
  if (test_env_truthy("NYTRIX_TEST_KEEP_INTERNAL_LINK"))
    fprintf(stderr, "object link/run: kept internal ELF32 executable %s\n",
            exe_path);
  else
    remove(exe_path);
  if (rc == 126 || rc == 127 || rc == 128 + SIGSEGV || rc == 128 + SIGILL ||
      rc == 128 + SIGBUS)
    return 2;
  if (rc != 0) {
    fprintf(stderr,
            "object link/run: internal ELF32 executable failed rc=%d for %s\n",
            rc, disp_path(shape_path));
    return 1;
  }
  return 0;
#endif
}

static uint32_t test_a64_movz(unsigned reg, unsigned imm, unsigned shift) {
  return 0xd2800000u | ((shift / 16u) << 21) | ((imm & 0xffffu) << 5) | reg;
}

static uint32_t test_a64_movk(unsigned reg, unsigned imm, unsigned shift) {
  return 0xf2800000u | ((shift / 16u) << 21) | ((imm & 0xffffu) << 5) | reg;
}

static void test_a64_put32(unsigned char *dst, size_t *len, uint32_t word) {
  memmove(dst + *len, &word, sizeof(word));
  *len += sizeof(word);
}

static void test_a64_mov_imm(unsigned char *dst, size_t *len, unsigned reg,
                             uint64_t value) {
  test_a64_put32(dst, len, test_a64_movz(reg, (unsigned)(value & 0xffffu), 0));
  for (unsigned shift = 16; shift < 64; shift += 16) {
    unsigned part = (unsigned)((value >> shift) & 0xffffu);
    if (part)
      test_a64_put32(dst, len, test_a64_movk(reg, part, shift));
  }
}

/*
 * Dependency-light internal AArch64 ELF linker/runtime gate. It resolves the
 * direct-call and page-relative address relocations emitted by the native
 * object writer; execution uses QEMU only as the CPU, never as an assembler
 * or linker.
 */
static int test_internal_aarch64_elf64_link_run(
    const char *obj_path, ny_test_link_ret_kind_t ret_kind,
    const char *expected, const char *shape_path) {
#ifndef __linux__
  (void)obj_path;
  (void)ret_kind;
  (void)expected;
  (void)shape_path;
  return 2;
#else
  struct stat st;
  if (stat(obj_path, &st) != 0 || st.st_size <= 0 ||
      st.st_size > 16 * 1024 * 1024)
    return 2;
  FILE *in = fopen(obj_path, "rb");
  if (!in)
    return 2;
  unsigned char *obj = (unsigned char *)malloc((size_t)st.st_size);
  if (!obj) {
    fclose(in);
    return 2;
  }
  bool ok = fread(obj, 1, (size_t)st.st_size, in) == (size_t)st.st_size;
  fclose(in);
  if (!ok || (size_t)st.st_size < sizeof(ny_test_elf64_ehdr_t)) {
    free(obj);
    return 2;
  }
  ny_test_elf64_ehdr_t eh;
  memmove(&eh, obj, sizeof(eh));
  if (eh.e_ident[0] != 0x7f || eh.e_ident[1] != 'E' || eh.e_ident[2] != 'L' ||
      eh.e_ident[3] != 'F' || eh.e_ident[4] != 2 || eh.e_ident[5] != 1 ||
      eh.e_type != 1 || eh.e_machine != 183 ||
      eh.e_shentsize != sizeof(ny_test_elf64_shdr_t) ||
      !ny_test_elf_range_u64(
          eh.e_shoff, (uint64_t)eh.e_shnum * sizeof(ny_test_elf64_shdr_t),
          (uint64_t)st.st_size)) {
    free(obj);
    return 2;
  }
  ny_test_elf64_shdr_t *sh = (ny_test_elf64_shdr_t *)(void *)(obj + eh.e_shoff);
  if (eh.e_shstrndx >= eh.e_shnum ||
      !ny_test_elf_range_u64(sh[eh.e_shstrndx].sh_offset,
                             sh[eh.e_shstrndx].sh_size, (uint64_t)st.st_size)) {
    free(obj);
    return 2;
  }
  const char *shstr = (const char *)(obj + sh[eh.e_shstrndx].sh_offset);
  int text_i = -1, sym_i = -1, str_i = -1, rela_i = -1;
  for (int i = 0; i < eh.e_shnum; ++i) {
    const char *name =
        sh[i].sh_name < sh[eh.e_shstrndx].sh_size &&
        shstr[sh[eh.e_shstrndx].sh_size - 1] == 0 ? shstr + sh[i].sh_name : "";
    if (strcmp(name, ".text") == 0)
      text_i = i;
    else if (strcmp(name, ".symtab") == 0)
      sym_i = i;
    else if (strcmp(name, ".strtab") == 0)
      str_i = i;
    else if (strcmp(name, ".rela.text") == 0)
      rela_i = i;
  }
  test_elf_read_sections(obj, (size_t)st.st_size, &text_i, &sym_i, &str_i, &rela_i, NULL);
  if (text_i < 0 || sym_i < 0 || str_i < 0 ||
      !ny_test_elf_range_u64(sh[text_i].sh_offset, sh[text_i].sh_size,
                             (uint64_t)st.st_size) ||
      !ny_test_elf_range_u64(sh[sym_i].sh_offset, sh[sym_i].sh_size,
                             (uint64_t)st.st_size) ||
      !ny_test_elf_range_u64(sh[str_i].sh_offset, sh[str_i].sh_size,
                             (uint64_t)st.st_size)) {
    free(obj);
    return 2;
  }
  size_t text_len = (size_t)sh[text_i].sh_size;
  unsigned char *text = (unsigned char *)malloc(text_len + 256);
  if (!text) {
    free(obj);
    return 2;
  }
  memmove(text, obj + sh[text_i].sh_offset, text_len);
  if (sh[sym_i].sh_entsize != sizeof(ny_test_elf64_sym_t) ||
      (rela_i >= 0 &&
       (sh[rela_i].sh_entsize != sizeof(ny_test_elf64_rela_t) ||
        !ny_test_elf_range_u64(sh[rela_i].sh_offset, sh[rela_i].sh_size,
                               (uint64_t)st.st_size)))) {
    free(text);
    free(obj);
    return 2;
  }
  ny_test_elf64_sym_t *sym =
      (ny_test_elf64_sym_t *)(void *)(obj + sh[sym_i].sh_offset);
  size_t sym_count = sh[sym_i].sh_entsize
                         ? (size_t)(sh[sym_i].sh_size / sh[sym_i].sh_entsize)
                         : 0;
  const char *strtab = (const char *)(obj + sh[str_i].sh_offset);
  size_t strtab_len = (size_t)sh[str_i].sh_size;
  uint64_t rt_main_off = 0;
  bool have_rt_main = false;
  for (size_t i = 0; i < sym_count; ++i) {
    if (sym[i].st_name >= strtab_len || sym[i].st_shndx != (uint16_t)text_i)
      continue;
    if (strcmp(strtab + sym[i].st_name, "rt_main") == 0) {
      rt_main_off = sym[i].st_value;
      have_rt_main = true;
    }
  }
  if (!have_rt_main) {
    free(text);
    free(obj);
    return 2;
  }
  size_t rela_count = rela_i >= 0 && sh[rela_i].sh_entsize
                          ? (size_t)(sh[rela_i].sh_size / sh[rela_i].sh_entsize)
                          : 0;
  const uint64_t base = 0x401000u;
  for (size_t i = 0; i < rela_count; ++i) {
    ny_test_elf64_rela_t *r =
        (ny_test_elf64_rela_t *)(void *)(obj + sh[rela_i].sh_offset) + i;
    uint32_t type = (uint32_t)(r->r_info & 0xffffffffu);
    uint32_t si = (uint32_t)(r->r_info >> 32);
    if (si >= sym_count || text_len < 4 || r->r_offset > text_len - 4 ||
        sym[si].st_shndx != (uint16_t)text_i) {
      free(text);
      free(obj);
      return 2;
    }
    uint32_t insn = 0;
    memmove(&insn, text + r->r_offset, sizeof(insn));
    uint64_t symbol_addr = base + sym[si].st_value;
    uint64_t place_addr = base + r->r_offset;
    switch (type) {
    case 283: { /* R_AARCH64_CALL26 */
      int64_t delta = (int64_t)symbol_addr + r->r_addend - (int64_t)place_addr;
      if ((delta & 3) || delta / 4 < -(1 << 25) || delta / 4 >= (1 << 25)) {
        free(text);
        free(obj);
        return 2;
      }
      insn = (insn & 0xfc000000u) | ((uint32_t)(delta / 4) & 0x03ffffffu);
      break;
    }
    case 275: { /* R_AARCH64_ADR_PREL_PG_HI21 */
      int64_t page_delta = ((int64_t)(symbol_addr & ~UINT64_C(0xfff)) -
                            (int64_t)(place_addr & ~UINT64_C(0xfff))) >>
                           12;
      if (page_delta < -(1 << 20) || page_delta >= (1 << 20)) {
        free(text);
        free(obj);
        return 2;
      }
      uint32_t imm = (uint32_t)page_delta;
      insn = (insn & 0x9f00001fu) | ((imm & 0x3u) << 29) |
             ((imm & 0x1ffffcu) << 3);
      break;
    }
    case 277: /* R_AARCH64_ADD_ABS_LO12_NC */
      insn = (insn & 0xffc003ffu) | ((uint32_t)(symbol_addr & 0xfffu) << 10);
      break;
    default:
      free(text);
      free(obj);
      return 2;
    }
    memmove(text + r->r_offset, &insn, sizeof(insn));
  }
  size_t harness_off = (text_len + 15u) & ~15u;
  memset(text + text_len, 0, harness_off - text_len);
  unsigned char harness[128] = {0};
  size_t hlen = 0;
  int64_t call_words = ((int64_t)rt_main_off - (int64_t)harness_off) / 4;
  if (call_words < -(1 << 25) || call_words >= (1 << 25)) {
    free(text);
    free(obj);
    return 2; /* unsupported -> fallback */
  }
  test_a64_put32(harness, &hlen,
                 0x94000000u | ((uint32_t)call_words & 0x03ffffffu));
  uint64_t expected_bits = 0;
  if (test_link_ret_is_f64(ret_kind)) {
    double value = strtod(expected, NULL);
    memmove(&expected_bits, &value, sizeof(value));
  } else if (test_link_ret_is_f32(ret_kind)) {
    float value = (float)strtod(expected, NULL);
    uint32_t bits = 0;
    memmove(&bits, &value, sizeof(value));
    expected_bits = bits;
  } else if (ret_kind == NY_TEST_LINK_RET_U32 ||
             ret_kind == NY_TEST_LINK_RET_U16 ||
             ret_kind == NY_TEST_LINK_RET_U8) {
    expected_bits = strtoull(expected, NULL, 0);
  } else {
    expected_bits = (uint64_t)strtoll(expected, NULL, 0);
  }
  test_a64_mov_imm(harness, &hlen, 1, expected_bits);
  if (test_link_ret_is_f64(ret_kind)) {
    test_a64_put32(harness, &hlen, 0x9e670021u); /* fmov d1,x1 */
    test_a64_put32(harness, &hlen, 0x1e612000u); /* fcmp d0,d1 */
  } else if (test_link_ret_is_f32(ret_kind)) {
    test_a64_put32(harness, &hlen, 0x1e270021u); /* fmov s1,w1 */
    test_a64_put32(harness, &hlen, 0x1e212000u); /* fcmp s0,s1 */
  } else {
    test_a64_put32(harness, &hlen, 0xeb01001fu); /* cmp x0,x1 */
  }
  test_a64_put32(harness, &hlen, 0x9a9f07e0u);             /* cset x0,ne */
  test_a64_put32(harness, &hlen, test_a64_movz(8, 93, 0)); /* exit */
  test_a64_put32(harness, &hlen, 0xd4000001u);             /* svc #0 */
  memmove(text + harness_off, harness, hlen);
  size_t code_len = harness_off + hlen;
  const size_t file_off = 0x1000;
  size_t file_len = file_off + code_len;
  unsigned char *exe = (unsigned char *)calloc(1, file_len);
  if (!exe) {
    free(text);
    free(obj);
    return 2;
  }
  ny_test_elf64_ehdr_t oh = {0};
  oh.e_ident[0] = 0x7f;
  oh.e_ident[1] = 'E';
  oh.e_ident[2] = 'L';
  oh.e_ident[3] = 'F';
  oh.e_ident[4] = 2;
  oh.e_ident[5] = 1;
  oh.e_ident[6] = 1;
  oh.e_type = 2;
  oh.e_machine = 183;
  oh.e_version = 1;
  oh.e_entry = base + harness_off;
  oh.e_phoff = sizeof(oh);
  oh.e_ehsize = sizeof(oh);
  oh.e_phentsize = sizeof(ny_test_elf64_phdr_t);
  oh.e_phnum = 1;
  ny_test_elf64_phdr_t ph = {0};
  ph.p_type = 1;
  ph.p_flags = 5;
  ph.p_offset = file_off;
  ph.p_vaddr = base;
  ph.p_paddr = base;
  ph.p_filesz = code_len;
  ph.p_memsz = code_len;
  ph.p_align = 0x1000;
  memmove(exe, &oh, sizeof(oh));
  memmove(exe + oh.e_phoff, &ph, sizeof(ph));
  memmove(exe + file_off, text, code_len);
  char exe_path[PATH_MAX];
  ok = test_write_unique_executable(exe_path, "ny-aarch64-internal-link", exe,
                                    file_len);
  free(exe);
  free(text);
  free(obj);
  if (!ok)
    return 2;
#if defined(__aarch64__)
  char *argv[] = {exe_path, NULL};
  int rc = run_debug_argv(argv, 30, 0);
#else
  const char *emulator = getenv("NYTRIX_TEST_EMULATOR");
  if (!emulator || !*emulator)
    emulator = "qemu-aarch64";
  char *argv[] = {(char *)emulator, exe_path, NULL};
  int rc = run_debug_argv(argv, 30, strchr(emulator, '/') ? 0 : 1);
#endif
  if (test_env_truthy("NYTRIX_TEST_KEEP_INTERNAL_LINK"))
    fprintf(stderr, "object link/run: kept AArch64 ELF executable %s\n",
            exe_path);
  else
    remove(exe_path);
  if (rc == 126 || rc == 127)
    return 2;
  if (rc != 0) {
    fprintf(stderr,
            "object link/run: internal AArch64 ELF executable failed rc=%d for "
            "%s\n",
            rc, disp_path(shape_path));
    return 1;
  }
  return 0;
#endif
}

static int test_internal_elf64_link_run(const char *obj_path,
                                        ny_test_link_ret_kind_t ret_kind,
                                        const char *expected,
                                        const char *shape_path,
                                        const char *archive_path) {
#ifndef __linux__
  (void)obj_path;
  (void)ret_kind;
  (void)expected;
  (void)shape_path;
  (void)archive_path;
  return 2;
#else
  if (test_has_unsupported_external_runtime_symbol(obj_path))
    return 2;
  ny_test_ar_symtab_t ar_st;
  memset(&ar_st, 0, sizeof(ar_st));
  unsigned char *archive_data = NULL;
  size_t archive_size = 0;
  if (archive_path && *archive_path) {
    struct stat ar_stbuf;
    if (stat(archive_path, &ar_stbuf) != 0 || ar_stbuf.st_size <= 0 ||
        ar_stbuf.st_size > 32 * 1024 * 1024) {
      fprintf(stderr, "AR: cannot stat archive %s\n", archive_path);
      return 2;
    }
    archive_size = (size_t)ar_stbuf.st_size;
    archive_data = (unsigned char *)malloc(archive_size);
    if (!archive_data)
      return 2;
    FILE *arf = fopen(archive_path, "rb");
    if (!arf) {
      free(archive_data);
      return 2;
    }
    bool arok = fread(archive_data, 1, archive_size, arf) == archive_size;
    fclose(arf);
    if (!arok || !test_ar_read_symtab(archive_data, archive_size, &ar_st)) {
      fprintf(stderr, "AR: failed to read symtab from %s (arok=%d)\n",
              archive_path, arok);
      free(archive_data);
      archive_data = NULL;
      ar_st.count = 0;
    }
  }
  struct stat st;
  if (stat(obj_path, &st) != 0 || st.st_size <= 0 ||
      st.st_size > 16 * 1024 * 1024) {
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  FILE *f = fopen(obj_path, "rb");
  if (!f) {
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  unsigned char *obj = (unsigned char *)malloc((size_t)st.st_size);
  if (!obj) {
    fclose(f);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  bool ok = fread(obj, 1, (size_t)st.st_size, f) == (size_t)st.st_size;
  fclose(f);
  if (!ok) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  if ((size_t)st.st_size < sizeof(ny_test_elf64_ehdr_t)) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  ny_test_elf64_ehdr_t eh;
  memmove(&eh, obj, sizeof(eh));
  if (eh.e_ident[0] != 0x7f || eh.e_ident[1] != 'E' || eh.e_ident[2] != 'L' ||
      eh.e_ident[3] != 'F' || eh.e_ident[4] != 2 || eh.e_ident[5] != 1 ||
      eh.e_type != 1 || eh.e_machine != 62 ||
      eh.e_shentsize != sizeof(ny_test_elf64_shdr_t) ||
      eh.e_shoff > (uint64_t)st.st_size ||
      eh.e_shnum >
          ((uint64_t)st.st_size - eh.e_shoff) / sizeof(ny_test_elf64_shdr_t)) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  ny_test_elf64_shdr_t *sh = (ny_test_elf64_shdr_t *)(void *)(obj + eh.e_shoff);
  if (eh.e_shstrndx >= eh.e_shnum ||
      sh[eh.e_shstrndx].sh_offset > (uint64_t)st.st_size ||
      sh[eh.e_shstrndx].sh_size >
          (uint64_t)st.st_size - sh[eh.e_shstrndx].sh_offset) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  const char *shstr = (const char *)(obj + sh[eh.e_shstrndx].sh_offset);
  int text_i = -1, data_i = -1, sym_i = -1, str_i = -1, rela_i = -1;
  for (int i = 0; i < eh.e_shnum; ++i) {
    const char *name =
        sh[i].sh_name < sh[eh.e_shstrndx].sh_size &&
        shstr[sh[eh.e_shstrndx].sh_size - 1] == 0 ? shstr + sh[i].sh_name : "";
    if (strcmp(name, ".text") == 0)
      text_i = i;
    else if (strcmp(name, ".data") == 0)
      data_i = i;
    else if (strcmp(name, ".symtab") == 0)
      sym_i = i;
    else if (strcmp(name, ".strtab") == 0)
      str_i = i;
    else if (strcmp(name, ".rela.text") == 0)
      rela_i = i;
  }
  test_elf_read_sections(obj, (size_t)st.st_size, &text_i, &sym_i, &str_i, &rela_i, &data_i);
  if (text_i < 0 || sym_i < 0 || str_i < 0 ||
      !ny_test_elf_range_u64(sh[text_i].sh_offset, sh[text_i].sh_size,
                             (uint64_t)st.st_size) ||
      !ny_test_elf_range_u64(sh[sym_i].sh_offset, sh[sym_i].sh_size,
                             (uint64_t)st.st_size) ||
      !ny_test_elf_range_u64(sh[str_i].sh_offset, sh[str_i].sh_size,
                             (uint64_t)st.st_size) ||
      (data_i >= 0 &&
       !ny_test_elf_range_u64(sh[data_i].sh_offset, sh[data_i].sh_size,
                              (uint64_t)st.st_size))) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  size_t text_len = (size_t)sh[text_i].sh_size;
  size_t data_len = data_i >= 0 ? (size_t)sh[data_i].sh_size : 0;
  unsigned char *data = data_len ? (unsigned char *)malloc(data_len) : NULL;
  if (data_len && !data) {
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  if (data_len)
    memmove(data, obj + sh[data_i].sh_offset, data_len);
  size_t text_cap = text_len + 4096;
  unsigned char *text = (unsigned char *)malloc(text_cap);
  if (!text) {
    free(data);
    free(obj);
    free(archive_data);
    test_ar_free_symtab(&ar_st);
    return 2;
  }
  memmove(text, obj + sh[text_i].sh_offset, text_len);
  ny_test_elf64_sym_t *sym =
      (ny_test_elf64_sym_t *)(void *)(obj + sh[sym_i].sh_offset);
  size_t sym_count = sh[sym_i].sh_entsize
                         ? (size_t)(sh[sym_i].sh_size / sh[sym_i].sh_entsize)
                         : 0;
  const char *strtab = (const char *)(obj + sh[str_i].sh_offset);
  size_t strtab_len = (size_t)sh[str_i].sh_size;
#define TEST_AR_FAIL             \
  do {                           \
    free(text);                  \
    free(data);                  \
    free(obj);                   \
    free(archive_data);          \
    test_ar_free_symtab(&ar_st); \
    return 2;                    \
  } while (0)
  ny_test_link_sym_t defs[256];
  size_t def_count = 0;
  uint64_t rt_main_off = 0;
  bool have_rt_main = false;
  for (size_t i = 0; i < sym_count && i < 4096; ++i) {
    if (sym[i].st_name >= strtab_len)
      continue;
    const char *name = strtab + sym[i].st_name;
    if (!name[0])
      continue;
    bool is_text = sym[i].st_shndx == (uint16_t)text_i;
    bool is_data = data_i >= 0 && sym[i].st_shndx == (uint16_t)data_i;
    bool is_abs = sym[i].st_shndx == TEST_LINK_SH_ABS;
    if (!is_text && !is_data && !is_abs)
      continue;
    size_t section_len = is_data ? data_len : text_len;
    if (!is_abs &&
        !ny_test_elf_range_u64(sym[i].st_value, sym[i].st_size, section_len))
      TEST_AR_FAIL;
    if (def_count >= sizeof(defs) / sizeof(defs[0]))
      TEST_AR_FAIL;
    snprintf(defs[def_count].name, sizeof(defs[def_count].name), "%s", name);
    defs[def_count].off = sym[i].st_value;
    defs[def_count].shndx = is_data ? TEST_LINK_SH_DATA : sym[i].st_shndx;
    defs[def_count].defined = true;
    if (strcmp(name, "rt_main") == 0) {
      rt_main_off = sym[i].st_value;
      have_rt_main = true;
    }
    def_count++;
  }
  if (!have_rt_main)
    TEST_AR_FAIL;
  const uint64_t base = 0x400000u + 0x1000u;
  size_t linked_text_len = text_len;
  if (rela_i >= 0 &&
      (sh[rela_i].sh_entsize != sizeof(ny_test_elf64_rela_t) ||
       !ny_test_elf_range_u64(sh[rela_i].sh_offset, sh[rela_i].sh_size,
                              (uint64_t)st.st_size))) {
    TEST_AR_FAIL;
  }
  char extracted_symbols[256][256];
  size_t max_rela =
      rela_i >= 0 ? (size_t)(sh[rela_i].sh_size / sh[rela_i].sh_entsize) : 0;

  uint32_t extracted_offsets[256];
  size_t extracted_count = 0;

  { // Pass 1: extract all members that define symbols reachable from main
    /*
     * object
     */
    bool more;
    do {
      more = false;
      for (size_t ri = 0; ri < max_rela; ++ri) {
        ny_test_elf64_rela_t *r =
            (ny_test_elf64_rela_t *)(void *)(obj + sh[rela_i].sh_offset) + ri;
        uint32_t rtype = (uint32_t)(r->r_info & 0xffffffffu);
        uint32_t rsi = (uint32_t)(r->r_info >> 32);
        if ((rtype != 2 && rtype != 4) || rsi >= sym_count ||
            !ny_test_elf_range_u64(r->r_offset, 4, text_len) ||
            sym[rsi].st_name >= strtab_len)
          TEST_AR_FAIL;
        const char *rname = strtab + sym[rsi].st_name;
        if (test_link_sym_index(defs, def_count, rname) >= 0)
          continue;
        if (archive_data && ar_st.count > 0) {
          uint32_t member_off = test_ar_find_symbol(&ar_st, rname);
          if (member_off) {
            bool already = false;
            for (size_t ei = 0; ei < extracted_count; ++ei) {
              if (extracted_offsets[ei] == member_off) {
                already = true;
                break;
              }
            }
            if (!already) {
              size_t member_size = 0;
              unsigned char *member = test_ar_extract_member(
                  archive_data, archive_size, member_off, &member_size);
              if (member && member_size > 0) {
                ny_test_elf64_ehdr_t meh;
                if (member_size >= sizeof(meh)) {
                  memmove(&meh, member, sizeof(meh));
                  if (meh.e_ident[0] == 0x7f && meh.e_ident[1] == 'E' &&
                      meh.e_ident[2] == 'L' && meh.e_ident[3] == 'F' &&
                      meh.e_ident[4] == 2 && meh.e_ident[5] == 1 &&
                      meh.e_type == 1 && meh.e_machine == 62 &&
                      meh.e_shentsize == sizeof(ny_test_elf64_shdr_t) &&
                      ny_test_elf_range_u64(meh.e_shoff,
                                            (uint64_t)meh.e_shnum *
                                                sizeof(ny_test_elf64_shdr_t),
                                            member_size)) {
                    ny_test_elf64_shdr_t *msh =
                        (ny_test_elf64_shdr_t *)(void *)(member + meh.e_shoff);
                    if (meh.e_shstrndx < meh.e_shnum &&
                        ny_test_elf_range_u64(msh[meh.e_shstrndx].sh_offset,
                                              msh[meh.e_shstrndx].sh_size,
                                              member_size)) {
                      const char *mshstr =
                          (const char *)(member +
                                         msh[meh.e_shstrndx].sh_offset);
                      int mtext_i = -1, mrodata_i = -1, mdata_i = -1,
                          msym_i = -1, mstr_i = -1;
                      for (int mi = 0; mi < meh.e_shnum; ++mi) {
                        const char *mn =
                            msh[mi].sh_name < msh[meh.e_shstrndx].sh_size
                                ? mshstr + msh[mi].sh_name
                                : "";
                        if (strcmp(mn, ".text") == 0)
                          mtext_i = mi;
                        else if (strcmp(mn, ".rodata") == 0)
                          mrodata_i = mi;
                        else if (strcmp(mn, ".data") == 0)
                          mdata_i = mi;
                        else if (strcmp(mn, ".symtab") == 0)
                          msym_i = mi;
                        else if (strcmp(mn, ".strtab") == 0)
                          mstr_i = mi;
                      }
                      if (mtext_i >= 0 && msym_i >= 0 && mstr_i >= 0 &&
                          ny_test_elf_range_u64(msh[mtext_i].sh_offset,
                                                msh[mtext_i].sh_size,
                                                member_size) &&
                          ny_test_elf_range_u64(msh[msym_i].sh_offset,
                                                msh[msym_i].sh_size,
                                                member_size) &&
                          ny_test_elf_range_u64(msh[mstr_i].sh_offset,
                                                msh[mstr_i].sh_size,
                                                member_size) &&
                          (mrodata_i < 0 ||
                           ny_test_elf_range_u64(msh[mrodata_i].sh_offset,
                                                 msh[mrodata_i].sh_size,
                                                 member_size)) &&
                          (mdata_i < 0 ||
                           ny_test_elf_range_u64(msh[mdata_i].sh_offset,
                                                 msh[mdata_i].sh_size,
                                                 member_size))) {
                        size_t append_off = linked_text_len;
                        size_t mtext_len = (size_t)msh[mtext_i].sh_size;
                        size_t mrodata_len =
                            mrodata_i >= 0 ? (size_t)msh[mrodata_i].sh_size : 0;
                        size_t mdata_len =
                            mdata_i >= 0 ? (size_t)msh[mdata_i].sh_size : 0;
                        size_t rodata_off = append_off + mtext_len;
                        size_t data_off = rodata_off + mrodata_len;
                        size_t total_needed = data_off + mdata_len;
                        if (total_needed > text_cap) {
                          size_t new_cap = text_cap;
                          while (new_cap < total_needed + 4096)
                            new_cap *= 2;
                          unsigned char *nt =
                              (unsigned char *)realloc(text, new_cap);
                          if (!nt) {
                            free(member);
                            TEST_AR_FAIL;
                          }
                          text = nt;
                          text_cap = new_cap;
                        }
                        memmove(text + append_off,
                                member + msh[mtext_i].sh_offset, mtext_len);
                        if (mrodata_i >= 0)
                          memmove(text + rodata_off,
                                  member + msh[mrodata_i].sh_offset,
                                  mrodata_len);
                        if (mdata_i >= 0)
                          memmove(text + data_off,
                                  member + msh[mdata_i].sh_offset, mdata_len);
                        ny_test_elf64_sym_t *msym =
                            (ny_test_elf64_sym_t
                                 *)(void *)(member + msh[msym_i].sh_offset);
                        size_t msym_count =
                            msh[msym_i].sh_entsize
                                ? (size_t)(msh[msym_i].sh_size /
                                           msh[msym_i].sh_entsize)
                                : 0;
                        const char *mstrtab =
                            (const char *)(member + msh[mstr_i].sh_offset);
                        size_t mstrtab_len = (size_t)msh[mstr_i].sh_size;
                        for (size_t mj = 0; mj < msym_count && mj < 4096;
                             ++mj) {
                          if (msym[mj].st_name >= mstrtab_len)
                            continue;
                          const char *mn = mstrtab + msym[mj].st_name;
                          if (!mn[0])
                            continue;
                          uint16_t sym_sec = (uint16_t)msym[mj].st_shndx;
                          if (sym_sec != (uint16_t)mtext_i &&
                              (mrodata_i < 0 ||
                               sym_sec != (uint16_t)mrodata_i) &&
                              (mdata_i < 0 || sym_sec != (uint16_t)mdata_i))
                            continue;
                          if (def_count >= 256) {
                            free(member);
                            TEST_AR_FAIL;
                          }
                          if (def_count == 0 ||
                              test_link_sym_index(defs, def_count, mn) < 0) {
                            snprintf(defs[def_count].name,
                                     sizeof(defs[def_count].name), "%s", mn);
                            defs[def_count].off =
                                sym_sec == (uint16_t)mtext_i
                                    ? (append_off + msym[mj].st_value)
                                    : (sym_sec == (uint16_t)mrodata_i
                                           ? (rodata_off + msym[mj].st_value)
                                           : (data_off + msym[mj].st_value));
                            defs[def_count].shndx =
                                sym_sec == (uint16_t)mtext_i ? 1 : 2;
                            defs[def_count].defined = true;
                            def_count++;
                          }
                        }
                        if (extracted_count >= 256) {
                          free(member);
                          TEST_AR_FAIL;
                        }
                        snprintf(extracted_symbols[extracted_count], 256, "%s",
                                 rname);
                        extracted_offsets[extracted_count++] = member_off;
                        linked_text_len = data_off + mdata_len;
                        linked_text_len =
                            append_off +
                            ((linked_text_len - append_off + 15u) & ~15u);
                        more = true;
                      }
                    }
                  }
                }
              }
              free(member);
            }
          }
        }
      }
    } while (more);
  }

  { // Pass 2: process relocation for all extracted members
    for (size_t ei = 0; ei < extracted_count; ++ei) {
      size_t member_size = 0;
      unsigned char *member = test_ar_extract_member(
          archive_data, archive_size, extracted_offsets[ei], &member_size);
      if (!member || member_size == 0)
        TEST_AR_FAIL;
      ny_test_elf64_ehdr_t meh;
      if (member_size < sizeof(meh)) {
        free(member);
        TEST_AR_FAIL;
      }
      memmove(&meh, member, sizeof(meh));
      if (meh.e_ident[0] != 0x7f || meh.e_ident[1] != 'E' ||
          meh.e_ident[2] != 'L' || meh.e_ident[3] != 'F' ||
          meh.e_ident[4] != 2 || meh.e_ident[5] != 1 || meh.e_type != 1 ||
          meh.e_machine != 62 ||
          meh.e_shentsize != sizeof(ny_test_elf64_shdr_t) ||
          !ny_test_elf_range_u64(
              meh.e_shoff, (uint64_t)meh.e_shnum * sizeof(ny_test_elf64_shdr_t),
              member_size)) {
        free(member);
        TEST_AR_FAIL;
      }
      ny_test_elf64_shdr_t *msh =
          (ny_test_elf64_shdr_t *)(void *)(member + meh.e_shoff);
      if (meh.e_shstrndx >= meh.e_shnum ||
          !ny_test_elf_range_u64(msh[meh.e_shstrndx].sh_offset,
                                 msh[meh.e_shstrndx].sh_size, member_size)) {
        free(member);
        TEST_AR_FAIL;
      }
      const char *mshstr =
          (const char *)(member + msh[meh.e_shstrndx].sh_offset);
      int mtext_i = -1, mrodata_i = -1, mdata_i = -1, msym_i = -1, mstr_i = -1,
          mrela_i = -1;
      for (int mi = 0; mi < meh.e_shnum; ++mi) {
        const char *mn = msh[mi].sh_name < msh[meh.e_shstrndx].sh_size
                             ? mshstr + msh[mi].sh_name
                             : "";
        if (strcmp(mn, ".text") == 0)
          mtext_i = mi;
        else if (strcmp(mn, ".rodata") == 0)
          mrodata_i = mi;
        else if (strcmp(mn, ".data") == 0)
          mdata_i = mi;
        else if (strcmp(mn, ".symtab") == 0)
          msym_i = mi;
        else if (strcmp(mn, ".strtab") == 0)
          mstr_i = mi;
        else if (strcmp(mn, ".rela.text") == 0)
          mrela_i = mi;
      }
      if (mtext_i < 0 || msym_i < 0 || mstr_i < 0 ||
          !ny_test_elf_range_u64(msh[mtext_i].sh_offset, msh[mtext_i].sh_size,
                                 member_size) ||
          !ny_test_elf_range_u64(msh[msym_i].sh_offset, msh[msym_i].sh_size,
                                 member_size) ||
          !ny_test_elf_range_u64(msh[mstr_i].sh_offset, msh[mstr_i].sh_size,
                                 member_size) ||
          (mrodata_i >= 0 &&
           !ny_test_elf_range_u64(msh[mrodata_i].sh_offset,
                                  msh[mrodata_i].sh_size, member_size)) ||
          (mdata_i >= 0 &&
           !ny_test_elf_range_u64(msh[mdata_i].sh_offset, msh[mdata_i].sh_size,
                                  member_size))) {
        free(member);
        TEST_AR_FAIL;
      }
      size_t mtext_len = (size_t)msh[mtext_i].sh_size;
      size_t mrodata_len = mrodata_i >= 0 ? (size_t)msh[mrodata_i].sh_size : 0;
      size_t mdata_len = mdata_i >= 0 ? (size_t)msh[mdata_i].sh_size : 0;
      ny_test_elf64_sym_t *msym =
          (ny_test_elf64_sym_t *)(void *)(member + msh[msym_i].sh_offset);
      size_t msym_count =
          msh[msym_i].sh_entsize
              ? (size_t)(msh[msym_i].sh_size / msh[msym_i].sh_entsize)
              : 0;
      const char *mstrtab = (const char *)(member + msh[mstr_i].sh_offset);
      size_t mstrtab_len = (size_t)msh[mstr_i].sh_size;
      size_t append_off = UINTPTR_MAX;
      for (size_t mj = 0; mj < msym_count && append_off == UINTPTR_MAX; ++mj) {
        if (msym[mj].st_name >= mstrtab_len)
          continue;
        const char *mn = mstrtab + msym[mj].st_name;
        if (!mn[0] || strcmp(mn, extracted_symbols[ei]) != 0)
          continue;
        int mdi = test_link_sym_index(defs, def_count, mn);
        if (mdi < 0)
          continue;
        uint16_t sym_sec = (uint16_t)msym[mj].st_shndx;
        if (sym_sec == (uint16_t)mtext_i) {
          append_off = (size_t)(defs[mdi].off - msym[mj].st_value);
        } else if (mrodata_i >= 0 && sym_sec == (uint16_t)mrodata_i) {
          append_off = (size_t)(defs[mdi].off - msym[mj].st_value - mtext_len);
        } else if (mdata_i >= 0 && sym_sec == (uint16_t)mdata_i) {
          append_off = (size_t)(defs[mdi].off - msym[mj].st_value - mtext_len -
                                mrodata_len);
        }
      }
      if (append_off == UINTPTR_MAX) {
        free(member);
        TEST_AR_FAIL;
      }
      size_t rodata_off = append_off + mtext_len;
      size_t data_off = rodata_off + mrodata_len;
      size_t member_linked_len = data_off + mdata_len;
      member_linked_len =
          append_off + ((member_linked_len - append_off + 15u) & ~15u);
      if (mrela_i >= 0 &&
          ny_test_elf_range_u64(msh[mrela_i].sh_offset, msh[mrela_i].sh_size,
                                member_size)) {
        ny_test_elf64_rela_t *mrela =
            (ny_test_elf64_rela_t *)(void *)(member + msh[mrela_i].sh_offset);
        size_t mrela_count =
            msh[mrela_i].sh_entsize
                ? (size_t)(msh[mrela_i].sh_size / msh[mrela_i].sh_entsize)
                : 0;
        for (size_t mj = 0; mj < mrela_count; ++mj) {
          uint32_t mtype = (uint32_t)(mrela[mj].r_info & 0xffffffffu);
          uint32_t msi = (uint32_t)(mrela[mj].r_info >> 32);
          if ((mtype != 2 && mtype != 4 && mtype != 11) || msi >= msym_count ||
              msym[msi].st_name >= mstrtab_len ||
              !ny_test_elf_range_u64(mrela[mj].r_offset, 4, mtext_len)) {
            free(member);
            TEST_AR_FAIL;
          }
          uint16_t sym_ndx = (uint16_t)msym[msi].st_shndx;
          uint64_t msaddr = 0;
          bool msec_sym = false;
          if (sym_ndx == (uint16_t)mtext_i) {
            msaddr = base + append_off + msym[msi].st_value;
            msec_sym = true;
          } else if (mrodata_i >= 0 && sym_ndx == (uint16_t)mrodata_i) {
            msaddr = base + rodata_off + msym[msi].st_value;
            msec_sym = true;
          } else if (mdata_i >= 0 && sym_ndx == (uint16_t)mdata_i) {
            msaddr = base + data_off + msym[msi].st_value;
            msec_sym = true;
          }
          if (!msec_sym) {
            int mdi = test_link_sym_index(defs, def_count,
                                          mstrtab + msym[msi].st_name);
            if (mdi < 0) {
              const char *mtarget = mstrtab + msym[msi].st_name;
              if (archive_data && ar_st.count > 0) {
                uint32_t dep_off = test_ar_find_symbol(&ar_st, mtarget);
                if (dep_off &&
                    !test_link_archive_offset_seen(extracted_offsets,
                                                   extracted_count, dep_off)) {
                  if (extracted_count >= sizeof(extracted_offsets) /
                                             sizeof(extracted_offsets[0]) ||
                      !test_link_extract_elf64_archive_member(
                          archive_data, archive_size, dep_off, &text, &text_cap,
                          &linked_text_len, defs, &def_count)) {
                    free(member);
                    TEST_AR_FAIL;
                  }
                  snprintf(extracted_symbols[extracted_count], 256, "%s",
                           mtarget);
                  extracted_offsets[extracted_count++] = dep_off;
                  member_linked_len = linked_text_len;
                  mdi = test_link_sym_index(defs, def_count, mtarget);
                }
              }
              if (mdi < 0 && (strcmp(mtarget, "malloc") == 0 ||
                              test_link_is_memset_symbol(mtarget) ||
                              test_link_is_memcpy_symbol(mtarget) ||
                              test_link_is_memmove_symbol(mtarget) ||
                              test_link_is_memchr_symbol(mtarget) ||
                              test_link_is_memcmp_symbol(mtarget) ||
                              test_link_is_strlen_symbol(mtarget) ||
                              test_link_is_strcmp_symbol(mtarget) ||
                              test_link_is_strchr_symbol(mtarget) ||
                              test_link_is_realloc_symbol(mtarget) ||
                              test_link_is_calloc_symbol(mtarget) ||
                              strcmp(mtarget, "free") == 0)) {
                size_t stub_off = (member_linked_len + 15u) & ~15u;
                if (stub_off + 256 > text_cap) {
                  size_t new_cap = text_cap;
                  while (new_cap < stub_off + 4096)
                    new_cap *= 2;
                  unsigned char *nt = (unsigned char *)realloc(text, new_cap);
                  if (!nt) {
                    free(member);
                    TEST_AR_FAIL;
                  }
                  text = nt;
                  text_cap = new_cap;
                }
                if (stub_off > member_linked_len)
                  memset(text + member_linked_len, 0x90,
                         stub_off - member_linked_len);
                size_t slen = 0;
                bool emitted = false;
                if (strcmp(mtarget, "malloc") == 0)
                  emitted = test_emit_malloc_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (strcmp(mtarget, "free") == 0)
                  emitted = test_emit_free_stub(text + stub_off,
                                                text_cap - stub_off, &slen);
                else if (test_link_is_memset_symbol(mtarget))
                  emitted = test_emit_memset_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_memcpy_symbol(mtarget))
                  emitted = test_emit_memcpy_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_memmove_symbol(mtarget))
                  emitted = test_emit_memmove_stub(text + stub_off,
                                                   text_cap - stub_off, &slen);
                else if (test_link_is_memchr_symbol(mtarget))
                  emitted = test_emit_memchr_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_memcmp_symbol(mtarget))
                  emitted = test_emit_memcmp_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_strlen_symbol(mtarget))
                  emitted = test_emit_strlen_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_strcmp_symbol(mtarget))
                  emitted = test_emit_strcmp_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_strchr_symbol(mtarget))
                  emitted = test_emit_strchr_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                else if (test_link_is_realloc_symbol(mtarget))
                  emitted = test_emit_realloc_stub(text + stub_off,
                                                   text_cap - stub_off, &slen);
                else if (test_link_is_calloc_symbol(mtarget))
                  emitted = test_emit_calloc_stub(text + stub_off,
                                                  text_cap - stub_off, &slen);
                if (!emitted || slen == 0 ||
                    !test_link_add_def(defs, &def_count, mtarget, stub_off)) {
                  free(member);
                  TEST_AR_FAIL;
                }
                member_linked_len = stub_off + slen;
                mdi = test_link_sym_index(defs, def_count, mtarget);
              }
            }
            if (mdi < 0) {
              free(member);
              TEST_AR_FAIL;
            }
            msaddr = base + defs[mdi].off;
          }
          if (mtype == 11) {
            int64_t aval = (int64_t)msaddr + mrela[mj].r_addend;
            if (aval < INT32_MIN || aval > INT32_MAX) {
              free(member);
              TEST_AR_FAIL;
            }
            int32_t av32 = (int32_t)aval;
            memmove(text + append_off + mrela[mj].r_offset, &av32, 4);
          } else {
            uint64_t mpaddr = base + append_off + mrela[mj].r_offset;
            int64_t mval =
                (int64_t)msaddr + mrela[mj].r_addend - (int64_t)mpaddr;
            if (mval < INT32_MIN || mval > INT32_MAX) {
              free(member);
              TEST_AR_FAIL;
            }
            int32_t mv32 = (int32_t)mval;
            memmove(text + append_off + mrela[mj].r_offset, &mv32, 4);
          }
        }
      }
      linked_text_len = linked_text_len > member_linked_len ? linked_text_len
                                                            : member_linked_len;
      free(member);
    }
  }
  for (size_t i = 0; i < max_rela; ++i) {
    ny_test_elf64_rela_t *r =
        (ny_test_elf64_rela_t *)(void *)(obj + sh[rela_i].sh_offset) + i;
    uint32_t type = (uint32_t)(r->r_info & 0xffffffffu);
    uint32_t si = (uint32_t)(r->r_info >> 32);
    if ((type != 2 && type != 4) || si >= sym_count ||
        !ny_test_elf_range_u64(r->r_offset, 4, text_len) ||
        sym[si].st_name >= strtab_len)
      TEST_AR_FAIL;
    const char *name = strtab + sym[si].st_name;
    if (test_link_sym_index(defs, def_count, name) >= 0)
      continue;
    size_t stub_off = (linked_text_len + 15u) & ~15u;
    if (stub_off + 256 > text_cap) {
      size_t new_cap = text_cap;
      while (new_cap < stub_off + 4096)
        new_cap *= 2;
      unsigned char *nt = (unsigned char *)realloc(text, new_cap);
      if (!nt)
        TEST_AR_FAIL;
      text = nt;
      text_cap = new_cap;
    }
    if (stub_off > linked_text_len)
      memset(text + linked_text_len, 0x90, stub_off - linked_text_len);
    size_t stub_len = 0;
    bool emitted = false;
    if (strcmp(name, "malloc") == 0)
      emitted = test_emit_malloc_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (strcmp(name, "free") == 0)
      emitted =
          test_emit_free_stub(text + stub_off, text_cap - stub_off, &stub_len);
    else if (test_link_is_memset_symbol(name))
      emitted = test_emit_memset_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_memcpy_symbol(name))
      emitted = test_emit_memcpy_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_memmove_symbol(name))
      emitted = test_emit_memmove_stub(text + stub_off, text_cap - stub_off,
                                       &stub_len);
    else if (test_link_is_memchr_symbol(name))
      emitted = test_emit_memchr_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_memcmp_symbol(name))
      emitted = test_emit_memcmp_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_strlen_symbol(name))
      emitted = test_emit_strlen_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_strcmp_symbol(name))
      emitted = test_emit_strcmp_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_strchr_symbol(name))
      emitted = test_emit_strchr_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else if (test_link_is_realloc_symbol(name))
      emitted = test_emit_realloc_stub(text + stub_off, text_cap - stub_off,
                                       &stub_len);
    else if (test_link_is_calloc_symbol(name))
      emitted = test_emit_calloc_stub(text + stub_off, text_cap - stub_off,
                                      &stub_len);
    else
      TEST_AR_FAIL;
    if (!emitted || stub_len == 0 ||
        !test_link_add_def(defs, &def_count, name, stub_off))
      TEST_AR_FAIL;
    linked_text_len = stub_off + stub_len;
  }
  const size_t file_off = 0x1000;
  const size_t harness_off = (linked_text_len + 15u) & ~15u;
  const size_t data_file_off =
      (file_off + harness_off + 256u + 0xfffu) & ~(size_t)0xfffu;
  const uint64_t data_base = base + (data_file_off - file_off);
  for (size_t i = 0; i < max_rela; ++i) {
    ny_test_elf64_rela_t *r =
        (ny_test_elf64_rela_t *)(void *)(obj + sh[rela_i].sh_offset) + i;
    uint32_t type = (uint32_t)(r->r_info & 0xffffffffu);
    uint32_t si = (uint32_t)(r->r_info >> 32);
    if ((type != 2 && type != 4) || si >= sym_count ||
        !ny_test_elf_range_u64(r->r_offset, 4, text_len) ||
        sym[si].st_name >= strtab_len)
      TEST_AR_FAIL;
    const char *name = strtab + sym[si].st_name;
    int di = test_link_sym_index(defs, def_count, name);
    if (di < 0)
      TEST_AR_FAIL;
    uint64_t saddr;
    if (defs[di].shndx == TEST_LINK_SH_ABS)
      saddr = defs[di].off;
    else if (defs[di].shndx == TEST_LINK_SH_DATA)
      saddr = data_base + defs[di].off;
    else
      saddr = base + defs[di].off;
    uint64_t paddr = base + r->r_offset;
    int64_t val = (int64_t)saddr + r->r_addend - (int64_t)paddr;
    if (val < INT32_MIN || val > INT32_MAX)
      TEST_AR_FAIL;
    int32_t v32 = (int32_t)val;
    memmove(text + r->r_offset, &v32, 4);
  }
  if (harness_off + 256 > text_cap) {
    size_t new_cap = text_cap;
    while (new_cap < harness_off + 4096)
      new_cap *= 2;
    unsigned char *new_text = (unsigned char *)realloc(text, new_cap);
    if (!new_text)
      TEST_AR_FAIL;
    text = new_text;
    text_cap = new_cap;
  }
  memset(text + linked_text_len, 0x90, harness_off - linked_text_len);
  size_t harness_len =
      test_emit_harness(text + harness_off, text_cap - harness_off, ret_kind,
                        expected, base, harness_off, rt_main_off);
  if (harness_len == 0)
    TEST_AR_FAIL;
  size_t code_len = harness_off + harness_len;
  size_t file_len = data_len ? data_file_off + data_len : file_off + code_len;
  unsigned char *exe = (unsigned char *)calloc(1, file_len);
  if (!exe)
    TEST_AR_FAIL;
  ny_test_elf64_ehdr_t oh = {0};
  oh.e_ident[0] = 0x7f;
  oh.e_ident[1] = 'E';
  oh.e_ident[2] = 'L';
  oh.e_ident[3] = 'F';
  oh.e_ident[4] = 2;
  oh.e_ident[5] = 1;
  oh.e_ident[6] = 1;
  oh.e_type = 2;
  oh.e_machine = 62;
  oh.e_version = 1;
  oh.e_entry = base + harness_off;
  oh.e_phoff = sizeof(oh);
  oh.e_ehsize = sizeof(oh);
  oh.e_phentsize = sizeof(ny_test_elf64_phdr_t);
  oh.e_phnum = data_len ? 2 : 1;
  ny_test_elf64_phdr_t ph = {0};
  ph.p_type = 1;
  ph.p_flags = 5;
  ph.p_offset = file_off;
  ph.p_vaddr = base;
  ph.p_paddr = base;
  ph.p_filesz = code_len;
  ph.p_memsz = code_len;
  ph.p_align = 0x1000;
  memmove(exe, &oh, sizeof(oh));
  memmove(exe + oh.e_phoff, &ph, sizeof(ph));
  if (data_len) {
    ny_test_elf64_phdr_t data_ph = {0};
    data_ph.p_type = 1;
    data_ph.p_flags = 6;
    data_ph.p_offset = data_file_off;
    data_ph.p_vaddr = data_base;
    data_ph.p_paddr = data_base;
    data_ph.p_filesz = data_len;
    data_ph.p_memsz = data_len;
    data_ph.p_align = 0x1000;
    memmove(exe + oh.e_phoff + sizeof(ph), &data_ph, sizeof(data_ph));
  }
  memmove(exe + file_off, text, code_len);
  if (data_len)
    memmove(exe + data_file_off, data, data_len);
  char exe_path[PATH_MAX];
  ok = test_write_unique_executable(exe_path, "ny-internal-link-run", exe,
                                    file_len);
  free(exe);
  free(text);
  free(data);
  free(obj);
  free(archive_data);
  test_ar_free_symtab(&ar_st);
  if (!ok)
    return 2;
  char *run_argv[] = {exe_path, NULL};
  int rc = run_debug_argv(run_argv, 30, 0);
  if (test_env_truthy("NYTRIX_TEST_KEEP_INTERNAL_LINK"))
    fprintf(stderr, "object link/run: kept internal ELF executable %s\n",
            exe_path);
  else
    remove(exe_path);
  if (rc == 126 || rc == 127 || rc == 128 + SIGSEGV || rc == 128 + SIGILL ||
      rc == 128 + SIGBUS)
    return 2;
  if (rc != 0) {
    if (test_link_ret_is_f64(ret_kind) || test_link_ret_is_f32(ret_kind))
      return 2;
    fprintf(
        stderr,
        "object link/run: internal ELF linker executable failed rc=%d for %s\n",
        rc, disp_path(shape_path));
    return 1;
  }
  return 0;
#endif
}
