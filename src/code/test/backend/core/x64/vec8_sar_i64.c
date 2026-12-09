/*
 * Vectorized i64 arithmetic shift right on x86-64.
 *
 * A 256-bit vector holds four i64 lanes here, so two four-lane rounds cover
 * negative, zero, and positive inputs. VPSRLQ + VPSRAD + VPBLENDD $0xaa is
 * exact only while the logical shift still fills the whole low dword of its
 * result (count <= 32). Above that the dword sign fill lands in the high
 * dwords alone, so a negative lane keeps zeros where it needs sign bits:
 * INT64_MIN >>a 33 must be 0xffffffffc0000000, not 0xffffffff40000000. The
 * encoder therefore keeps the general sign-fill form for larger counts, and
 * this driver checks both forms numerically against the C operator, plus the
 * instruction shape each count must select.
 */
#if defined(__linux__) && defined(__x86_64__)

#include "base/util.h"
#include "code/backend/core/internal.h"
#include "code/backend/mach/object.h"
#include "opt.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

typedef void (*vec_sar_fn)(int64_t *in, int64_t *out);

extern const char *nyr_internal_x64_disasm(const unsigned char *bytes,
                                           int64_t length, int64_t address);

/*
 * INT64_MIN and its successor, -9 and -1 in the first round; 0, 9, INT64_MAX
 * and a large negative in the second.
 */
static const int64_t kLaneSets[2][4] = {
    {INT64_MIN, INT64_MIN + 1, -9, -1},
    {0, 9, INT64_MAX, -8589934592LL},
};

static const int kCounts[] = {1, 3, 31, 32, 33, 63};

static int emit(nyr_func_t *f, nyr_op_t op, int a, int b, int64_t imm) {
  return nyr_ir_emit(f, (nyr_inst_t){.op = op,
                                     .dst = -1,
                                     .a = a,
                                     .b = b,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .imm = imm});
}

static bool build_shift(nyr_func_t *f, int64_t count) {
  memset(f, 0, sizeof(*f));
  f->param_count = 2;
  f->param_types = calloc(f->param_count, sizeof(*f->param_types));
  if (!f->param_types)
    return false;
  for (size_t i = 0; i < f->param_count; ++i)
    f->param_types[i] = NYIR_PARAM_I64;

  int in_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, 0);
  int out_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, 1);
  int value = in_ptr < 0 ? -1 : emit(f, NYIR_VEC8_LOAD_I64, in_ptr, -1, 0);
  int shifted = value < 0 ? -1 : emit(f, NYIR_VEC8_SAR_I64, value, -1, count);
  int store =
      shifted < 0 ? -1 : emit(f, NYIR_VEC8_STORE_I64, out_ptr, shifted, 0);
  if (in_ptr < 0 || out_ptr < 0 || store < 0)
    return false;
  (void)nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_RET,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1});
  char err[256] = {0};
  bool verified = nyr_ir_verify(f, err, sizeof(err));
  if (!verified)
    fprintf(stderr, "[vec8-sar-i64] NYIR verification: %s\n", err);
  return verified;
}

/*
 * Lower to the machine form, encode, execute both lane rounds, and compare
 * every lane with the C operator. The listing must show the blended dword
 * sequence at or below 32, and the general sign fill above it.
 */
static bool run_shift(const nyr_func_t *f,
                      const ny_native_target_info_t *target, int count) {
  nyr_mach_func_t machine = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[4] = {0};
  nyr_x64_obj_reloc_t relocs[4] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  const char *name = "ny_test_vec8_sar_i64";
  bool ok = nyr_mach_lower_nir(f, &machine, target->caps, err, sizeof(err));
  if (!ok) {
    fprintf(stderr, "[vec8-sar-i64] machine lower failed for k=%d: %s\n",
            count, err);
    goto done;
  }
  ok = nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                                    &reloc_count, &machine, target, name, false,
                                    err, sizeof(err));
  if (!ok) {
    fprintf(stderr, "[vec8-sar-i64] encode failed for k=%d: %s\n", count, err);
    goto done;
  }
  {
    int symbol = nyr_x64_obj_def_index(defs, def_count, name);
    ok = symbol >= 0 && defs[symbol].off <= code.len &&
         defs[symbol].size <= code.len - defs[symbol].off;
    if (!ok) {
      fprintf(stderr, "[vec8-sar-i64] no encoded body for k=%d\n", count);
      goto done;
    }
    const char *listing = nyr_internal_x64_disasm(
        code.data + defs[symbol].off, defs[symbol].size, 0);
    if (!listing || strstr(listing, "\tunsupported\t") ||
        strstr(listing, "(bad)")) {
      fprintf(stderr, "[vec8-sar-i64] undecodable encoding for k=%d:\n%s\n",
              count, listing ? listing : "(no listing)");
      ok = false;
      goto done;
    }
    {
      bool has_rad = strstr(listing, "vpsrad") != NULL;
      bool has_blend = strstr(listing, "vpblendd") != NULL;
      /*
       * Count 63 has its own compare form, and the blended sequence is only
       * sound up to 32.
       */
      bool want_blend = count <= 32;
      bool want_rad = want_blend;
      if (has_blend != want_blend || has_rad != want_rad) {
        fprintf(stderr,
                "[vec8-sar-i64] k=%d selected the wrong shift form "
                "(vpsrad=%d vpblendd=%d, expected %d/%d):\n%s\n",
                count, has_rad, has_blend, want_rad, want_blend, listing);
        ok = false;
        goto done;
      }
    }
    void *mapping = nyr_opt_execmem_alloc(code.len);
    if (mapping == MAP_FAILED) {
      fprintf(stderr, "[vec8-sar-i64] exec alloc failed for k=%d\n", count);
      ok = false;
      goto done;
    }
    memcpy(mapping, code.data, code.len);
    if (nyr_opt_execmem_protect(mapping, code.len) != 0) {
      fprintf(stderr, "[vec8-sar-i64] exec protect failed for k=%d\n", count);
      nyr_opt_execmem_free(mapping, code.len);
      ok = false;
      goto done;
    }
    {
      vec_sar_fn run =
          (vec_sar_fn)((unsigned char *)mapping + defs[symbol].off);
      for (size_t set = 0; ok && set < 2; ++set) {
        int64_t in[4];
        /*
         * out[4..5] are canaries: one 256-bit store must not touch them.
         */
        int64_t out[6] = {0, 0, 0, 0, INT64_C(0x5a5a5a5a5a5a5a5a),
                          INT64_C(0x123456789abcdef)};
        memcpy(in, kLaneSets[set], sizeof(in));
        run(in, out);
        for (unsigned lane = 0; lane < 4; ++lane) {
          int64_t expected = kLaneSets[set][lane] >> count;
          if (out[lane] != expected) {
            fprintf(stderr,
                    "[vec8-sar-i64] k=%d lane %u: %lld >>a %d gave %lld, "
                    "expected %lld (0x%016llx vs 0x%016llx)\n",
                    count, lane, (long long)kLaneSets[set][lane], count,
                    (long long)out[lane], (long long)expected,
                    (unsigned long long)out[lane],
                    (unsigned long long)expected);
            ok = false;
          }
        }
        if (out[4] != INT64_C(0x5a5a5a5a5a5a5a5a) ||
            out[5] != INT64_C(0x123456789abcdef)) {
          fprintf(stderr,
                  "[vec8-sar-i64] k=%d store overran its four lanes: "
                  "0x%016llx 0x%016llx\n",
                  count, (unsigned long long)out[4],
                  (unsigned long long)out[5]);
          ok = false;
        }
      }
    }
    nyr_opt_execmem_free(mapping, code.len);
  }
done:
  nyr_obj_free(&code);
  nyr_mach_func_free(&machine);
  return ok;
}

int main(void) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target;
  bool ok = nyr_target_info_init(&target, &request);
  if (!ok) {
    fprintf(stderr, "[vec8-sar-i64] target init failed\n");
    ny_options_free(&opt);
    return 1;
  }
  if (!(target.caps & NY_NATIVE_CAP_MACH_AVX2)) {
    puts("[vec8-sar-i64] skipped without AVX2");
    ny_options_free(&opt);
    return 0;
  }
  for (size_t i = 0; ok && i < sizeof(kCounts) / sizeof(kCounts[0]); ++i) {
    nyr_func_t f = {0};
    ok = build_shift(&f, kCounts[i]) && run_shift(&f, &target, kCounts[i]);
    if (!ok)
      fprintf(stderr, "[vec8-sar-i64] count %d failed\n", kCounts[i]);
    nyr_ir_func_free(&f);
  }
  if (!ok)
    fprintf(stderr, "[vec8-sar-i64] vector i64 arithmetic shift failed\n");
  else
    puts("[vec8-sar-i64] clamped-dword and sign-fill forms match C for "
         "negative, zero, and positive lanes");
  ny_options_free(&opt);
  return ok ? 0 : 1;
}

#else

#include <stdio.h>

int main(void) {
  puts("[vec8-sar-i64] skipped outside Linux x86-64");
  return 0;
}

#endif
