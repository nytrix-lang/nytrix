/*
 * Lexer: tokenizer producing a stream of tokens from Nytrix source,
 * handling identifiers, numbers, strings, operators, and comments.
 */
#include "code/lang/ny/parser/lexer.h"
#include "code/lang/ny/parser/unicode.h"
#include "base/intern.h"
#include "base/loader.h"
#include "base/util.h"
#include <ctype.h>
#include <stdbool.h>
#include <string.h>
#if defined(__AVX2__)
#include <immintrin.h>
#elif defined(__SSE2__)
#include <emmintrin.h>
#endif

static const uint8_t ny_lex_table[256] = {
    0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 1, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0, 0, 0, 0, 0, 0, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 0, 0, 0, 0, 2, 0, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
};

static void lexer_set_module_identity(lexer_t *lx) {
  if (!lx)
    return;
  lx->module_id = ny_std_find_module_id_by_path(lx->filename);
  lx->module_features = lx->filename && *lx->filename ? NY_MODULE_FEATURE_USER
                                                      : NY_MODULE_FEATURE_NONE;
  if (lx->module_id != NY_MODULE_ID_UNKNOWN) {
    uint32_t features = ny_std_module_features_by_id(lx->module_id);
    if (features != NY_MODULE_FEATURE_NONE)
      lx->module_features = features;
  }
}

#define IS_SPACE(c) (ny_lex_table[(uint8_t)(c)] & 1)
#define IS_HSPACE(c) (ny_lex_table[(uint8_t)(c)] & 8)
#define IS_ALPHA(c) (ny_lex_table[(uint8_t)(c)] & 2)
#define IS_DIGIT(c) (ny_lex_table[(uint8_t)(c)] & 4)
#define IS_ALNUM(c) (ny_lex_table[(uint8_t)(c)] & 6)

static inline bool ny_lexer_scan_fast_enabled(void) {
  static int cached = -1;
  if (__builtin_expect(cached < 0, 0))
    cached = ny_env_enabled("NYTRIX_NO_LEXER_SCAN_FAST") ? 0 : 1;
  return cached != 0;
}

static inline bool ny_lexer_loop_fast_enabled(void) {
  static int cached = -1;
  if (__builtin_expect(cached < 0, 0))
    cached = ny_env_enabled("NYTRIX_NO_LEXER_LOOP_FAST") ? 0 : 1;
  return cached != 0;
}

static inline uint64_t ny_kw_pack8(const char *s, size_t len) {
  uint64_t v = 0;
  memcpy(&v, s, len);
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && \
    (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
  v = __builtin_bswap64(v);
#endif
  return v;
}

static inline uint64_t ny_kw_lit8(const char lit[8], size_t len) {
  uint64_t v = 0;
  memcpy(&v, lit, len);
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && \
    (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
  v = __builtin_bswap64(v);
#endif
  return v;
}

static token_t make_token(lexer_t *lx, token_kind kind, size_t start);
static void lexer_error(lexer_t *lx, size_t start, const char *msg,
                        const char *hint);
static void lex_number_suffix_digits(lexer_t *lx, bool underscore_allows_float);

/*
 * Strict UTF-8 scalar decoder used only for identifier code points.
 */
static bool ny_lex_utf8(const unsigned char *p, size_t n, uint32_t *out,
                        size_t *width) {
  if (!n)
    return false;
  uint32_t b = p[0];
  if (b < 0x80) {
    *out = b;
    *width = 1;
    return true;
  }
  size_t len;
  uint32_t cp, min, max = 0x10FFFF;
  if (b >= 0xC2 && b <= 0xDF) {
    len = 2;
    cp = b & 0x1F;
    min = 0x80;
  } else if (b >= 0xE0 && b <= 0xEF) {
    len = 3;
    cp = b & 0x0F;
    min = b == 0xE0 ? 0xA0 : 0x800;
    if (b == 0xED)
      max = 0x9FFF;
  } else if (b >= 0xF0 && b <= 0xF4) {
    len = 4;
    cp = b & 0x07;
    min = b == 0xF0 ? 0x90 : 0x10000;
    if (b == 0xF4)
      max = 0x8F;
  } else {
    return false;
  }
  if (n < len)
    return false;
  for (size_t i = 1; i < len; ++i) {
    if ((p[i] & 0xC0) != 0x80)
      return false;
    cp = (cp << 6) | (p[i] & 0x3F);
  }
  if (cp < min || cp > max || (cp >= 0xD800 && cp <= 0xDFFF))
    return false;
  *out = cp;
  *width = len;
  return true;
}

static __attribute__((noinline)) const unsigned char *ny_scan_ident_ascii(
    const unsigned char *p, const unsigned char *end) {
#if defined(__AVX2__)
  const __m256i lo_a = _mm256_set1_epi8('a' - 1);
  const __m256i hi_z = _mm256_set1_epi8('z' + 1);
  const __m256i lo_0 = _mm256_set1_epi8('0' - 1);
  const __m256i hi_9 = _mm256_set1_epi8('9' + 1);
  const __m256i us = _mm256_set1_epi8('_');
  const __m256i bit20 = _mm256_set1_epi8(0x20);
  while (p + 32 <= end) {
    __m256i v = _mm256_loadu_si256((const __m256i *)p);
    __m256i lower = _mm256_or_si256(v, bit20);
    __m256i alpha = _mm256_and_si256(_mm256_cmpgt_epi8(lower, lo_a),
                                     _mm256_cmpgt_epi8(hi_z, lower));
    __m256i digit = _mm256_and_si256(_mm256_cmpgt_epi8(v, lo_0),
                                     _mm256_cmpgt_epi8(hi_9, v));
    __m256i under = _mm256_cmpeq_epi8(v, us);
    __m256i alnum = _mm256_or_si256(_mm256_or_si256(alpha, digit), under);
    unsigned mask = (unsigned)_mm256_movemask_epi8(alnum);
    if (mask != 0xFFFFFFFFu)
      return p + __builtin_ctz(~mask);
    p += 32;
  }
#elif defined(__SSE2__)
  const __m128i lo_a = _mm_set1_epi8('a' - 1);
  const __m128i hi_z = _mm_set1_epi8('z' + 1);
  const __m128i lo_0 = _mm_set1_epi8('0' - 1);
  const __m128i hi_9 = _mm_set1_epi8('9' + 1);
  const __m128i us = _mm_set1_epi8('_');
  const __m128i bit20 = _mm_set1_epi8(0x20);
  while (p + 16 <= end) {
    __m128i v = _mm_loadu_si128((const __m128i *)p);
    __m128i lower = _mm_or_si128(v, bit20);
    __m128i alpha = _mm_and_si128(_mm_cmpgt_epi8(lower, lo_a),
                                  _mm_cmpgt_epi8(hi_z, lower));
    __m128i digit = _mm_and_si128(_mm_cmpgt_epi8(v, lo_0),
                                  _mm_cmpgt_epi8(hi_9, v));
    __m128i under = _mm_cmpeq_epi8(v, us);
    __m128i alnum = _mm_or_si128(_mm_or_si128(alpha, digit), under);
    unsigned mask = (unsigned)_mm_movemask_epi8(alnum) & 0xFFFFu;
    if (mask != 0xFFFFu)
      return p + __builtin_ctz(~mask & 0xFFFFu);
    p += 16;
  }
#endif
  while (p < end && IS_ALNUM(*p))
    p++;
  return p;
}

static inline bool ny_is_digit8(const unsigned char *p) {
  return (ny_lex_table[p[0]] & 4) && (ny_lex_table[p[1]] & 4) &&
         (ny_lex_table[p[2]] & 4) && (ny_lex_table[p[3]] & 4) &&
         (ny_lex_table[p[4]] & 4) && (ny_lex_table[p[5]] & 4) &&
         (ny_lex_table[p[6]] & 4) && (ny_lex_table[p[7]] & 4);
}

static inline bool ny_digit_sep_before_digit(const char *src, size_t pos) {
  return src[pos] == '_' && IS_DIGIT(src[pos + 1]);
}

static inline bool ny_digit_sep_before(const char *src, size_t pos,
                                       bool (*pred)(char)) {
  return src[pos] == '_' && pred(src[pos + 1]);
}

static inline bool ny_is_bindigit(char c) { return c == '0' || c == '1'; }

static inline bool ny_is_octdigit(char c) { return c >= '0' && c <= '7'; }

static inline bool ny_is_xdigit(char c) {
  unsigned char u = (unsigned char)c;
  unsigned char lo = (unsigned char)(u | 0x20u);
  return (u >= '0' && u <= '9') || (lo >= 'a' && lo <= 'f');
}

static token_t lex_radix_number_kind(lexer_t *lx, size_t start, int radix_kind,
                                     bool require_digit, const char *err,
                                     const char *hint) {
  const char *src = lx->src;
  lx->pos++;
  lx->col++;
  bool (*digit_fn)(char) = (radix_kind == 16)   ? ny_is_xdigit
                           : (radix_kind == 2) ? ny_is_bindigit
                                               : ny_is_octdigit;
  if (require_digit && !digit_fn(src[lx->pos])) {
    lexer_error(lx, start, err, hint);
    return make_token(lx, NY_T_ERROR, start);
  }
  if (ny_lexer_loop_fast_enabled()) {
    size_t pos = lx->pos;
    if (radix_kind == 16) {
      while (ny_is_xdigit(src[pos]) ||
             (src[pos] == '_' && ny_is_xdigit(src[pos + 1])))
        pos++;
    } else if (radix_kind == 2) {
      while (ny_is_bindigit(src[pos]) ||
             (src[pos] == '_' && ny_is_bindigit(src[pos + 1])))
        pos++;
    } else {
      while (ny_is_octdigit(src[pos]) ||
             (src[pos] == '_' && ny_is_octdigit(src[pos + 1])))
        pos++;
    }
    if (pos != lx->pos) {
      lx->col += (int)(pos - lx->pos);
      lx->pos = pos;
    }
  } else {
    while (digit_fn(src[lx->pos]) ||
           ny_digit_sep_before(src, lx->pos, digit_fn)) {
      lx->pos++;
      lx->col++;
    }
  }
  lex_number_suffix_digits(lx, false);
  token_t tok = make_token(lx, NY_T_NUMBER, start);
  tok.hash = 0;
  return tok;
}

static void lex_decimal_digits(lexer_t *lx) {
  const char *src = lx->src;
  size_t pos = lx->pos;
  if (ny_lexer_loop_fast_enabled()) {
    const unsigned char *end = (const unsigned char *)(src + lx->len);
    while ((const unsigned char *)(src + pos) + 8 <= end &&
           ny_is_digit8((const unsigned char *)(src + pos))) {
      pos += 8;
    }
  }
  while (IS_DIGIT(src[pos]) || (src[pos] == '_' && IS_DIGIT(src[pos + 1]))) {
    pos++;
  }
  if (pos != lx->pos) {
    lx->col += (int)(pos - lx->pos);
    lx->pos = pos;
  }
}

static inline bool ny_number_suffix_letter(char c, bool allow_float) {
  return c == 'i' || c == 'I' || c == 'u' || c == 'U' ||
         (allow_float && (c == 'f' || c == 'F'));
}

static void lex_number_suffix_digits(lexer_t *lx,
                                     bool underscore_allows_float) {
  const char *src = lx->src;
  char s = src[lx->pos];
  if (s == '_' &&
      ny_number_suffix_letter(src[lx->pos + 1], underscore_allows_float)) {
    lx->pos++;
    lx->col++;
    s = src[lx->pos];
  }
  if (ny_number_suffix_letter(s, true) && IS_DIGIT(src[lx->pos + 1])) {
    lx->pos++;
    lx->col++;
    lex_decimal_digits(lx);
  }
}

static const unsigned char *scan_template_ident_tail(const unsigned char *p) {
  while (*p == '$' && p[1] == '{') {
    const unsigned char *q = p + 2;
    if (!IS_ALPHA(*q))
      break;
    while (IS_ALNUM(*q))
      q++;
    if (*q != '}')
      break;
    p = q + 1;
    while (IS_ALNUM(*p))
      p++;
  }
  return p;
}

static const char *lexer_intern_filename(const char *filename) {
  if (!filename)
    return NULL;
  ny_sym_id id = ny_intern_cstr(filename);
  return id ? ny_intern_get(id) : filename;
}

void lexer_init(lexer_t *lx, const char *src, const char *filename) {
  lx->src = src;
  lx->filename = lexer_intern_filename(filename);
  lexer_set_module_identity(lx);
  lx->len = src ? strlen(src) : 0;
  lx->source_has_newline = (src && memchr(src, '\n', lx->len) != NULL);
  lx->pos = 0;
  lx->line = 1;
  lx->real_line = 1;
  lx->col = 1;
  lx->split_pos = 0;
  lx->split_check = (size_t)-1;
  lx->split_filename = NULL;
  lx->skipped_newline = false;
  lx->intern_identifiers = true;
  lx->had_error = false;
  lx->error_count = 0;
  lx->quiet = false;
  lx->quote_depth = 0;
  lx->template_depth = 0;
}

void lexer_add_module_features(lexer_t *lx, uint32_t features) {
  if (lx) {
    /*
     * A synthetic bundled/REPL standard-library parser starts with a user
     * source label; the explicit feature assignment supersedes that default.
     */
    if (features & NY_MODULE_FEATURE_STDLIB)
      lx->module_features &= ~NY_MODULE_FEATURE_USER;
    lx->module_features |= features;
  }
}

static inline void lexer_enter_split(lexer_t *lx) {
  if (lx->pos == lx->split_check) {
    lx->split_check = (size_t)-1;
    lx->line = 1;
    lx->col = 1;
    lx->filename = lx->split_filename;
    lexer_set_module_identity(lx);
  }
}

static inline char advance(lexer_t *lx) {
  if (lx->src[lx->pos] == '\0')
    return '\0';
  lexer_enter_split(lx);
  char c = lx->src[lx->pos++];
  if (c == '\n') {
    lx->line++;
    lx->real_line++;
    lx->col = 1;
    lx->skipped_newline = true;
  } else {
    lx->col++;
  }
  return c;
}

static inline char peek(lexer_t *lx) { return lx->src[lx->pos]; }

static char peek_next(lexer_t *lx) {
  if (lx->src[lx->pos] == '\0')
    return '\0';
  return lx->src[lx->pos + 1];
}

static inline __attribute__((always_inline)) bool match(lexer_t *lx,
                                                        char expected) {
  if (peek(lx) == expected) {
    advance(lx);
    return true;
  }
  return false;
}

static inline __attribute__((always_inline)) token_t
make_token(lexer_t *lx, token_kind kind, size_t start) {
  token_t tok;
  tok.kind = kind;
  tok.lexeme = lx->src + start;
  tok.len = lx->pos - start;
  tok.sym_id = 0;
  tok.hash = 0;
  tok.line = lx->line;
  tok.real_line = lx->real_line;
  tok.col = lx->col - (int)tok.len;
  tok.filename = lx->filename;
  tok.module_id = lx->module_id;
  tok.module_features = lx->module_features;
  return tok;
}

static void lexer_error(lexer_t *lx, size_t start, const char *msg,
                        const char *hint) {
  lx->had_error = true;
  lx->error_count++;
  if (!ny_log_should_emit(msg))
    return;
  if (lx->quiet)
    return;
  int col = lx->col - (int)(lx->pos - start);
  fprintf(stderr, "%s:%d:%d: %s[lex]%s %serror:%s %s\n",
          lx->filename ? lx->filename : "<input>", lx->line, col,
          clr(NY_CLR_BRIGHT_CYAN), clr(NY_CLR_RESET), clr(NY_CLR_BRIGHT_RED),
          clr(NY_CLR_RESET), msg);
  if (hint) {
    fprintf(stderr, "       %shint:%s %s\n", clr(NY_CLR_BRIGHT_YELLOW),
            clr(NY_CLR_RESET), hint);
  }
  if (lx->src && lx->real_line > 0) {
    const char *snippet_src = lx->src;
    int snippet_line = lx->real_line;
    if (lx->split_pos > 0 && lx->split_filename &&
        lx->filename == lx->split_filename) {
      snippet_src = lx->src + lx->split_pos;
      snippet_line = lx->line;
    }
    ny_print_snippet(snippet_src, snippet_line, col, 1, NY_CLR_RED);
  }
}

static void skip_whitespace(lexer_t *lx) {
  for (;;) {
    /*
     * Fast whitespace/comment scans can stop exactly at split_pos, and a
     * leading newline in user source would otherwise be consumed by the
     * fast path without ever switching from the stdlib identity to the
     * user file.
     */
    lexer_enter_split(lx);
    char c = peek(lx);
    if (IS_SPACE(c)) {
      if (c != '\n' && ny_lexer_loop_fast_enabled()) {
        const char *src = lx->src;
        size_t pos = lx->pos;
        size_t limit = (lx->split_pos > pos) ? lx->split_pos : lx->len;
        while (pos < limit && IS_HSPACE(src[pos])) {
          pos++;
        }
        if (pos != lx->pos) {
          lx->col += (int)(pos - lx->pos);
          lx->pos = pos;
          continue;
        }
      } else if (c == '\n' && ny_lexer_loop_fast_enabled()) {
        const char *src = lx->src;
        size_t pos = lx->pos;
        size_t limit = (lx->split_pos > pos) ? lx->split_pos : lx->len;
        size_t nl = 0;
        while (pos < limit && src[pos] == '\n') {
          pos++;
          nl++;
        }
        if (nl > 0) {
          lx->pos = pos;
          lx->line += (int)nl;
          lx->real_line += (int)nl;
          lx->col = 1;
          lx->skipped_newline = true;
          continue;
        }
      }
      advance(lx);
    } else if (c == ';') {
      size_t semi_pos = lx->pos;
      advance(lx); // Consume ';'

      if (peek(lx) == '{') {
        advance(lx);
        bool found = false;
        while (peek(lx) != '\0') {
          if (peek(lx) == '}') {
            size_t close_pos = lx->pos + 1;
            while (lx->src[close_pos] == ' ' || lx->src[close_pos] == '\t' ||
                   lx->src[close_pos] == '\r')
              close_pos++;
            if (lx->src[close_pos] == ';') {
              while (lx->pos <= close_pos)
                advance(lx);
              found = true;
              break;
            }
          }
          advance(lx);
        }
        if (!found)
          lexer_error(lx, semi_pos, "unterminated block comment",
                      "close the block comment with '};'");
      } else {
        if (ny_lexer_loop_fast_enabled()) {
          const char *src = lx->src;
          size_t pos = lx->pos;
          size_t limit = (lx->split_pos > pos) ? lx->split_pos : lx->len;
          while (pos < limit && src[pos] != '\n' && src[pos] != '\0')
            pos++;
          if (pos != lx->pos) {
            lx->col += (int)(pos - lx->pos);
            lx->pos = pos;
          }
          if (lx->pos < lx->len && src[lx->pos] == '\n')
            advance(lx);
        } else {
          while (peek(lx) != '\n' && peek(lx) != '\0')
            advance(lx);
        }
      }
    } else if (c == '#') {
      size_t start_pos = lx->pos;
      bool bol = (start_pos == 0 || lx->src[start_pos - 1] == '\n');
      if (bol) {

        const char *p = lx->src + lx->pos + 1;
        while (*p == ' ' || *p == '\t')
          p++;
        bool is_line_dir = (strncmp(p, "line", 4) == 0 &&
                            (p[4] == ' ' || p[4] == '\t' || p[4] == '\0')) ||
                           isdigit(*p);
        bool is_shebang = (start_pos == 0 && *p == '!');

        if (is_line_dir) {
          advance(lx);
          p = lx->src + lx->pos;
          while (*p == ' ' || *p == '\t')
            p++;
          if (strncmp(p, "line", 4) == 0 && (p[4] == ' ' || p[4] == '\t')) {
            p += 4;
            while (*p == ' ' || *p == '\t')
              p++;
          }
          if (isdigit(*p)) {
            char *end;
            int line_val = (int)strtoll(p, &end, 10);
            p = end;
            while (*p == ' ' || *p == '\t')
              p++;
            if (*p == '"') {
              p++;
              const char *f = p;
              while (*p && *p != '"' && *p != '\n')
                p++;
              if (*p == '"') {
                size_t flen = (size_t)(p - f);
                ny_sym_id file_id = ny_intern_str(f, flen);
                lx->filename = ny_intern_get(file_id);
                lexer_set_module_identity(lx);
                p++;
              }
            }
            lx->line = line_val;
            lx->pos = (size_t)(p - lx->src);
            lx->col = 1;
            while (peek(lx) != '\n' && peek(lx) != '\0')
              advance(lx);
            if (peek(lx) == '\n') {
              advance(lx);
              lx->line--;
              lx->real_line--;
            }
            continue;
          }
        } else if (is_shebang) {
          while (peek(lx) != '\n' && peek(lx) != '\0')
            advance(lx);
          continue;
        }
      }

      break;
    } else {
      break;
    }
  }
}

static token_kind identifier_type_fast(lexer_t *lx, const char *start,
                                       size_t len) {
  if (len < 2 || len > 8)
    return NY_T_IDENT;
  uint64_t w = ny_kw_pack8(start, len);
  switch (len) {
  case 2:
    if (w == ny_kw_lit8("as", 2)) return NY_T_AS;
    if (w == ny_kw_lit8("fn", 2)) return NY_T_FN;
    if (w == ny_kw_lit8("if", 2)) return NY_T_IF;
    if (w == ny_kw_lit8("in", 2)) return NY_T_IN;
    return NY_T_IDENT;
  case 3:
    if (w == ny_kw_lit8("def", 3)) return NY_T_DEF;
    if (w == ny_kw_lit8("mut", 3)) return NY_T_MUT;
    if (w == ny_kw_lit8("nil", 3)) return NY_T_NIL;
    if (w == ny_kw_lit8("use", 3)) return NY_T_USE;
    if (w == ny_kw_lit8("for", 3)) return NY_T_FOR;
    if (w == ny_kw_lit8("try", 3)) return NY_T_TRY;
    if (w == ny_kw_lit8("del", 3)) return NY_T_DEL;
    if (w == ny_kw_lit8("asm", 3)) return NY_T_ASM;
    if (w == ny_kw_lit8("var", 3)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'var' is not a keyword in Nytrix",
                  "use 'mut' or 'def' instead");
      return NY_T_IDENT;
    }
    return NY_T_IDENT;
  case 4:
    if (w == ny_kw_lit8("else", 4)) return NY_T_ELSE;
    if (w == ny_kw_lit8("elif", 4)) return NY_T_ELIF;
    if (w == ny_kw_lit8("enum", 4)) return NY_T_ENUM;
    if (w == ny_kw_lit8("true", 4)) return NY_T_TRUE;
    if (w == ny_kw_lit8("none", 4)) return NY_T_NIL;
    if (w == ny_kw_lit8("goto", 4)) return NY_T_GOTO;
    if (w == ny_kw_lit8("case", 4)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'case' is not used in Nytrix", "use 'match' instead");
      return NY_T_IDENT;
    }
    if (w == ny_kw_lit8("NULL", 4)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'NULL' is not used in Nytrix", "use 'nil' instead");
      return NY_T_IDENT;
    }
    if (w == ny_kw_lit8("void", 4)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'void' is not used in Nytrix",
                  "simply omit it or use 'none'");
      return NY_T_IDENT;
    }
    return NY_T_IDENT;
  case 5:
    if (w == ny_kw_lit8("break", 5)) return NY_T_BREAK;
    if (w == ny_kw_lit8("catch", 5)) return NY_T_CATCH;
    if (w == ny_kw_lit8("defer", 5)) return NY_T_DEFER;
    if (w == ny_kw_lit8("embed", 5)) return NY_T_EMBED;
    if (w == ny_kw_lit8("false", 5)) return NY_T_FALSE;
    if (w == ny_kw_lit8("match", 5)) return NY_T_MATCH;
    if (w == ny_kw_lit8("while", 5)) return NY_T_WHILE;
    if (w == ny_kw_lit8("const", 5)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'const' is not a keyword in Nytrix",
                  "use 'def' for constants");
      return NY_T_IDENT;
    }
    if (w == ny_kw_lit8("quote", 5)) {
      if (lx && lx->src && start > lx->src) {
        const char *b = start - 1;
        while (b > lx->src && (*b == ' ' || *b == '\t'))
          b--;
        char c = *b;
        char c0 = b > lx->src ? b[-1] : 0;
        bool comparison = c == '=' && (c0 == '=' || c0 == '!' || c0 == '<' ||
                                       c0 == '>');
        if (comparison || c == '<' || c == '>' || c == '&' || c == '|' ||
            c == '+' || c == '-' || c == '*' || c == '/' || c == '%')
          return NY_T_IDENT;
      }
      const char *q = start + 5;
      while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n')
        q++;
      if (*q == '$') {
        q++;
        while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n')
          q++;
      }
      if (*q == '{')
        return NY_T_QUOTE;
      return NY_T_IDENT;
    }
    return NY_T_IDENT;
  case 6:
    if (w == ny_kw_lit8("extern", 6)) return NY_T_EXTERN;
    if (w == ny_kw_lit8("layout", 6)) return NY_T_STRUCT;
    if (w == ny_kw_lit8("module", 6)) return NY_T_MODULE;
    if (w == ny_kw_lit8("return", 6)) return NY_T_RETURN;
    if (w == ny_kw_lit8("sizeof", 6)) return NY_T_SIZEOF;
    if (w == ny_kw_lit8("struct", 6)) return NY_T_STRUCT;
    if (w == ny_kw_lit8("import", 6)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'import' is not used in Nytrix", "use 'use' instead");
      return NY_T_IDENT;
    }
    if (w == ny_kw_lit8("lambda", 6)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'lambda' is not used in Nytrix", "use 'fn' instead");
      return NY_T_IDENT;
    }
    if (w == ny_kw_lit8("printf", 6)) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'printf' is not used in Nytrix", "use 'print' instead");
      return NY_T_IDENT;
    }
    return NY_T_IDENT;
  case 7:
    return NY_T_IDENT;
  case 8:
    if (w == ny_kw_lit8("continue", 8)) return NY_T_CONTINUE;
    if (w == ny_kw_lit8("comptime", 8)) return NY_T_COMPTIME;
    return NY_T_IDENT;
  default:
    return NY_T_IDENT;
  }
}

static token_kind identifier_type(lexer_t *lx, const char *start, size_t len) {
  switch (start[0]) {
  case 'a':
    if (len > 1) {
      switch (start[1]) {
      case 's':
        if (len == 2)
          return NY_T_AS;
        if (len == 3 && start[2] == 'm')
          return NY_T_ASM;
        break;
      case 'n':
        break;
      }
    }
    break;
  case 'b':
    if (len == 5 && memcmp(start, "break", 5) == 0)
      return NY_T_BREAK;
    break;
  case 'c':
    if (len == 4 && memcmp(start, "case", 4) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'case' is not used in Nytrix", "use 'match' instead");
      return NY_T_IDENT;
    }
    if (len == 5 && memcmp(start, "catch", 5) == 0)
      return NY_T_CATCH;
    if (len == 8 && memcmp(start, "continue", 8) == 0)
      return NY_T_CONTINUE;
    if (len == 8 && memcmp(start, "comptime", 8) == 0)
      return NY_T_COMPTIME;
    if (len == 5 && memcmp(start, "const", 5) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'const' is not a keyword in Nytrix",
                  "use 'def' for constants");
      return NY_T_IDENT;
    }
    break;
  case 'd':
    if (len == 5 && memcmp(start, "defer", 5) == 0)
      return NY_T_DEFER;
    if (len == 3 && memcmp(start, "def", 3) == 0)
      return NY_T_DEF;
    if (len == 3 && memcmp(start, "del", 3) == 0)
      return NY_T_DEL;
    break;
  case 'e':
    if (len == 4 && memcmp(start, "else", 4) == 0)
      return NY_T_ELSE;
    if (len == 4 && memcmp(start, "elif", 4) == 0)
      return NY_T_ELIF;
    if (len == 4 && memcmp(start, "enum", 4) == 0)
      return NY_T_ENUM;
    if (len == 5 && memcmp(start, "embed", 5) == 0)
      return NY_T_EMBED;
    if (len == 6 && memcmp(start, "extern", 6) == 0)
      return NY_T_EXTERN;
    break;
  case 'f':
    if (len > 1) {
      switch (start[1]) {
      case 'a':
        if (len == 5 && memcmp(start, "false", 5) == 0)
          return NY_T_FALSE;
        break;
      case 'n':
        if (len == 2)
          return NY_T_FN;
        break;
      case 'o':
        if (len == 3 && start[2] == 'r')
          return NY_T_FOR;
        break;
      }
    }
    break;
  case 'g':
    if (len == 4 && memcmp(start, "goto", 4) == 0)
      return NY_T_GOTO;
    break;
  case 'i':
    if (len == 2) {
      if (start[1] == 'f')
        return NY_T_IF;
      if (start[1] == 'n')
        return NY_T_IN;
    }
    if (len == 6 && memcmp(start, "import", 6) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'import' is not used in Nytrix", "use 'use' instead");
      return NY_T_IDENT;
    }
    if (len == 7 && memcmp(start, "include", 7) == 0) {
      return NY_T_IDENT;
    }
    break;
  case 'n':
    if (len == 3 && memcmp(start, "nil", 3) == 0) {
      return NY_T_NIL;
    }
    if (len == 4 && memcmp(start, "none", 4) == 0) {
      return NY_T_NIL;
    }
    break;
  case 'N':
    if (len == 4 && memcmp(start, "NULL", 4) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'NULL' is not used in Nytrix", "use 'nil' instead");
      return NY_T_IDENT;
    }
    break;
  case 'l':
    if (len == 6 && memcmp(start, "lambda", 6) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'lambda' is not used in Nytrix", "use 'fn' instead");
      return NY_T_IDENT;
    }
    if (len == 6 && memcmp(start, "layout", 6) == 0)
      return NY_T_STRUCT;
    break;
  case 's':
    if (len == 6) {
      if (memcmp(start, "sizeof", 6) == 0)
        return NY_T_SIZEOF;
      if (memcmp(start, "struct", 6) == 0)
        return NY_T_STRUCT;
    }
    break;
  case 'v':
    if (len == 3 && memcmp(start, "var", 3) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'var' is not a keyword in Nytrix",
                  "use 'mut' or 'def' instead");
      return NY_T_IDENT;
    }
    if (len == 4 && memcmp(start, "void", 4) == 0) {
      lexer_error(lx, (size_t)(start - lx->src), "'void' is not used in Nytrix",
                  "simply omit it or use 'none'");
      return NY_T_IDENT;
    }
    break;
  case 'm':
    if (len == 5 && memcmp(start, "match", 5) == 0)
      return NY_T_MATCH;
    if (len == 3 && memcmp(start, "mut", 3) == 0)
      return NY_T_MUT;
    if (len == 6 && memcmp(start, "module", 6) == 0)
      return NY_T_MODULE;
    break;
  case 'p':
    if (len == 6 && memcmp(start, "printf", 6) == 0) {
      lexer_error(lx, (size_t)(start - lx->src),
                  "'printf' is not used in Nytrix", "use 'print' instead");
      return NY_T_IDENT;
    }
    break;
  case 'q':
    /*
     * `quote` is contextual: it is the quote keyword only when a braced body
     * follows. A plain variable named `quote` (SVG path parsing, user code)
     * must stay an identifier.
     */
    if (len == 5 && memcmp(start, "quote", 5) == 0) {
      /*
       * After a comparison, logical or arithmetic operator `quote` is an
       * operand: `if c == quote { ... }` compares against a variable named
       * quote. Taking it as the keyword swallowed the if body as quoted code
       * (the syntax highlighters' triple-quote scans never advanced).
       */
      if (lx && lx->src && start > lx->src) {
        const char *b = start - 1;
        while (b > lx->src && (*b == ' ' || *b == '\t'))
          b--;
        char c = *b;
        char c0 = b > lx->src ? b[-1] : 0;
        bool comparison = c == '=' && (c0 == '=' || c0 == '!' || c0 == '<' ||
                                       c0 == '>');
        if (comparison || c == '<' || c == '>' || c == '&' || c == '|' ||
            c == '+' || c == '-' || c == '*' || c == '/' || c == '%')
          break;
      }
      const char *q = start + 5;
      while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n')
        q++;
      if (*q == '$') {
        q++;
        while (*q == ' ' || *q == '\t' || *q == '\r' || *q == '\n')
          q++;
      }
      if (*q == '{')
        return NY_T_QUOTE;
    }
    break;
  case 'r':
    if (len == 6 && memcmp(start, "return", 6) == 0)
      return NY_T_RETURN;
    break;
  case 't':
    if (len == 4 && memcmp(start, "true", 4) == 0)
      return NY_T_TRUE;
    if (len == 3 && memcmp(start, "try", 3) == 0)
      return NY_T_TRY;
    break;
  case 'u':
    if (len == 3 && memcmp(start, "use", 3) == 0)
      return NY_T_USE;
    break;
  case 'w':
    if (len == 5 && memcmp(start, "while", 5) == 0)
      return NY_T_WHILE;
    break;
  }
  return NY_T_IDENT;
}

static size_t lex_scan_string_body(const char *src, size_t pos, size_t limit,
                                   char quote, int *newlines_out,
                                   size_t *last_nl_idx_out, bool *saw_nl_out) {
  int newlines = 0;
  size_t last_nl_idx = 0;
  bool saw_nl = false;
#if defined(__AVX2__)
  const __m256i v256_q = _mm256_set1_epi8(quote);
  const __m256i v256_bs = _mm256_set1_epi8('\\');
  const __m256i v256_nl = _mm256_set1_epi8('\n');
#endif
#if defined(__SSE2__)
  const __m128i v_q = _mm_set1_epi8(quote);
  const __m128i v_bs = _mm_set1_epi8('\\');
  const __m128i v_nl = _mm_set1_epi8('\n');
#endif
  while (pos < limit) {
    bool at_special = false;
#if defined(__AVX2__)
    while (pos + 32 <= limit) {
      __m256i v = _mm256_loadu_si256((const __m256i *)(src + pos));
      __m256i m = _mm256_or_si256(
          _mm256_cmpeq_epi8(v, v256_q),
          _mm256_or_si256(_mm256_cmpeq_epi8(v, v256_bs),
                          _mm256_cmpeq_epi8(v, v256_nl)));
      unsigned mask = (unsigned)_mm256_movemask_epi8(m);
      unsigned nl_mask =
          (unsigned)_mm256_movemask_epi8(_mm256_cmpeq_epi8(v, v256_nl));
      if (mask) {
        unsigned offset = (unsigned)__builtin_ctz(mask);
        unsigned before = nl_mask & ((1u << offset) - 1u);
        if (before) {
          newlines += __builtin_popcount(before);
          last_nl_idx = pos + (31u - (unsigned)__builtin_clz(before));
          saw_nl = true;
        }
        pos += offset;
        at_special = true;
        break;
      }
      if (nl_mask) {
        newlines += __builtin_popcount(nl_mask);
        last_nl_idx = pos + (31u - (unsigned)__builtin_clz(nl_mask));
        saw_nl = true;
      }
      pos += 32;
    }
#endif
#if defined(__SSE2__)
    if (!at_special) {
      while (pos + 16 <= limit) {
        __m128i v = _mm_loadu_si128((const __m128i *)(src + pos));
        __m128i m = _mm_or_si128(
            _mm_cmpeq_epi8(v, v_q),
            _mm_or_si128(_mm_cmpeq_epi8(v, v_bs),
                         _mm_cmpeq_epi8(v, v_nl)));
        unsigned mask = (unsigned)_mm_movemask_epi8(m);
        unsigned nl_mask =
            (unsigned)_mm_movemask_epi8(_mm_cmpeq_epi8(v, v_nl));
        if (mask) {
          unsigned offset = (unsigned)__builtin_ctz(mask);
          unsigned before = nl_mask & ((1u << offset) - 1u);
          if (before) {
            newlines += __builtin_popcount(before);
            last_nl_idx = pos + (31u - (unsigned)__builtin_clz(before));
            saw_nl = true;
          }
          pos += offset;
          break;
        }
        if (nl_mask) {
          newlines += __builtin_popcount(nl_mask);
          last_nl_idx = pos + (31u - (unsigned)__builtin_clz(nl_mask));
          saw_nl = true;
        }
        pos += 16;
      }
    }
#endif
    if (pos >= limit)
      break;
    char c = src[pos];
    if (c == quote)
      break;
    if (c == '\\' && pos + 1 < limit && src[pos + 1] != '\0') {
      if (src[pos + 1] == '\n') {
        newlines++;
        last_nl_idx = pos + 1;
        saw_nl = true;
      }
      pos += 2;
      continue;
    }
    if (c == '\n') {
      newlines++;
      last_nl_idx = pos;
      saw_nl = true;
    }
    pos++;
  }
  if (newlines_out)
    *newlines_out = newlines;
  if (last_nl_idx_out)
    *last_nl_idx_out = last_nl_idx;
  if (saw_nl_out)
    *saw_nl_out = saw_nl;
  return pos;
}

token_t lexer_next(lexer_t *lx) {
  lx->skipped_newline = false;
  skip_whitespace(lx);
  size_t start = lx->pos;
  const char *src = lx->src;
  size_t pos = lx->pos;
  int col = lx->col;
  if (src[pos] == '\0') {
    return make_token(lx, NY_T_EOF, start);
  }
  char c = src[pos++];
  col++;
  lx->pos = pos;
  lx->col = col;
  if (c == 'f') {
    char quote = src[lx->pos];
    if (quote == '"' || quote == '\'') {
    advance(lx);
    bool terminated = false;
    if (peek(lx) == quote && peek_next(lx) == quote) {
      advance(lx);
      advance(lx);
      while (peek(lx) != '\0') {
        if (peek(lx) == quote && peek_next(lx) == quote &&
            lx->src[lx->pos + 2] == quote) {
          advance(lx);
          advance(lx);
          advance(lx);
          terminated = true;
          break;
        }
        advance(lx);
      }
    } else {
      if (ny_lexer_loop_fast_enabled()) {
        const char *src = lx->src;
        size_t pos = lx->pos;
        size_t limit = (lx->split_pos > pos) ? lx->split_pos : lx->len;
        int newlines = 0;
        size_t last_nl_idx = 0;
        bool saw_nl = false;
        pos = lex_scan_string_body(src, pos, limit, quote, &newlines,
                                   &last_nl_idx, &saw_nl);
        size_t consumed = pos - lx->pos;
        lx->pos = pos;
        if (saw_nl) {
          lx->line += newlines;
          lx->real_line += newlines;
          lx->col = 1 + (int)(pos - (last_nl_idx + 1));
          lx->skipped_newline = true;
        } else {
          lx->col += (int)consumed;
        }
      } else {
        while (peek(lx) != quote && peek(lx) != '\0') {
          if (peek(lx) == '\\' && peek_next(lx) != '\0')
            advance(lx);
          advance(lx);
        }
      }
      if (peek(lx) == quote) {
        advance(lx);
        terminated = true;
      }
    }
    if (terminated)
      return make_token(lx, NY_T_FSTRING, start);
    lexer_error(lx, start, "unterminated f-string",
                "check for missing closing quote");
    return make_token(lx, NY_T_ERROR, start);
    }
  }
  /*
   * UTF-8 RIGHTWARDS ARROW (U+2192, bytes E2 86 92) is the lemma
   * implication token. `c` already consumed the leading 0xE2 byte, so the
   * next two source bytes are at lx->pos and lx->pos+1. Recognize it before
   * the general Unicode identifier path.
   */
  if ((unsigned char)c == 0xe2 && lx->len - lx->pos >= 2 &&
      (unsigned char)lx->src[lx->pos] == 0x86 &&
      (unsigned char)lx->src[lx->pos + 1] == 0x92) {
    advance(lx);
    advance(lx);
    return make_token(lx, NY_T_ARROW, start);
  }
  if (IS_ALPHA(c) || (unsigned char)c >= 0x80) {
    /*
     * The fast path is byte-wise; non-ASCII code points are decoded and
     * checked against the generated Unicode 18 XID tables.
     */
    if ((unsigned char)c >= 0x80) {
      uint32_t cp = 0;
      size_t w = 0;
      bool ok = ny_lex_utf8((const unsigned char *)(src + start),
                            lx->len - start, &cp, &w);
      if (!ok || !ny_unicode_xid_start(cp)) {
        lx->pos = start + (ok ? w : 1);
        lx->col += (int)((ok ? w : 1) - 1);
        lexer_error(lx, start,
                    ok ? "Unicode character cannot start an identifier"
                       : "invalid UTF-8 sequence",
                    "Nytrix identifiers use XID_Start/XID_Continue");
        return make_token(lx, NY_T_ERROR, start);
      }
      lx->pos = start + w;
      lx->col += (int)(w - 1);
    }
    const unsigned char *p = (const unsigned char *)(src + lx->pos);
    const unsigned char *end = (const unsigned char *)(src + lx->len);
    p = ny_scan_ident_ascii(p, end);
    if (p < end && *p >= 0x80) {
      while (p < end) {
        if (IS_ALNUM(*p)) {
          p++;
          continue;
        }
        if (*p >= 0x80) {
          uint32_t cp = 0;
          size_t w = 0;
          if (!ny_lex_utf8(p, (size_t)(end - p), &cp, &w) ||
              !ny_unicode_xid_continue(cp))
            break;
          p += w;
          continue;
        }
        break;
      }
    }
    if (p < end && *p == '$')
      p = scan_template_ident_tail(p);
    size_t len = (size_t)((const char *)p - (src + lx->pos));
    lx->pos = (size_t)((const char *)p - src);
    lx->col += (int)len;
    token_t tok = make_token(lx, NY_T_IDENT, start);
    bool scan_fast = ny_lexer_scan_fast_enabled();
    tok.kind = scan_fast
                   ? identifier_type_fast(lx, tok.lexeme, tok.len)
                   : identifier_type(lx, tok.lexeme, tok.len);
    if (tok.kind == NY_T_IDENT) {
      tok.hash = ny_hash64(tok.lexeme, tok.len);
      if (lx->intern_identifiers)
        tok.sym_id = ny_intern_str_hashed(tok.lexeme, tok.len, tok.hash);
    }
    return tok;
  }
  /*
   * Accept compact leading-dot decimals such as .055 and .5e2.
   *
   * A dot followed by a digit is a compact decimal only at an expression
   * boundary.  After an identifier it is a dotted-name separator, e.g.
   * core.math.parse.3d.gltf; treating it as .3 loses the namespace segment.
   */
  if (c == '.' && IS_DIGIT(peek(lx)) &&
      (start == 0 || !IS_ALNUM(lx->src[start - 1]))) {
    lex_decimal_digits(lx);
    if (peek(lx) == 'e' || peek(lx) == 'E') {
      advance(lx);
      if (peek(lx) == '+' || peek(lx) == '-')
        advance(lx);
      if (IS_DIGIT(peek(lx))) {
        lex_decimal_digits(lx);
      } else {
        lexer_error(
            lx, start, "malformed numeric constant",
            "exponent must be followed by at least one digit (e.g. .5e2)");
        return make_token(lx, NY_T_ERROR, start);
      }
    }
    lex_number_suffix_digits(lx, true);
    token_t tok = make_token(lx, NY_T_NUMBER, start);
    tok.hash = 0;
    return tok;
  }
  if (c == '$' && peek(lx) == '{') {
    /*
     * Outside quotes, exact `${name}` remains the identifier interpolation
     * form used by templates (and `${name}_suffix` identifier construction).
     * Inside quote, always parse `${...}` as a typed AST splice, including
     * when the quote itself appears in a template body.
     */
    if (lx->quote_depth == 0) {
      const unsigned char *p = (const unsigned char *)(src + start + 2);
      if (IS_ALPHA(*p)) {
        while (IS_ALNUM(*p))
          p++;
        if (*p == '}') {
          p++;
          while (IS_ALNUM(*p))
            p++;
          p = scan_template_ident_tail(p);
          size_t token_len = (size_t)((const char *)p - (src + start));
          lx->pos = start + token_len;
          lx->col += (int)token_len - 1;
          token_t tok = make_token(lx, NY_T_IDENT, start);
          tok.hash = ny_hash64(tok.lexeme, tok.len);
          if (lx->intern_identifiers)
            tok.sym_id = ny_intern_str_hashed(tok.lexeme, tok.len, tok.hash);
          tok.kind = identifier_type(lx, tok.lexeme, tok.len);
          return tok;
        }
      }
    }
    lx->pos++;
    lx->col++;
    return make_token(lx, NY_T_DOLLAR_LBRACE, start);
  }
  if (IS_DIGIT(c)) {
    if (c == '0' && (src[lx->pos] == 'x' || src[lx->pos] == 'X')) {
      return lex_radix_number_kind(lx, start, 16, false, NULL, NULL);
    }
    if (c == '0' && (src[lx->pos] == 'b' || src[lx->pos] == 'B')) {
      return lex_radix_number_kind(
          lx, start, 2, true, "malformed binary numeric constant",
          "binary literals need at least one 0 or 1 digit after 0b");
    }
    if (c == '0' && (src[lx->pos] == 'o' || src[lx->pos] == 'O')) {
      return lex_radix_number_kind(
          lx, start, 8, true, "malformed octal numeric constant",
          "octal literals need at least one 0..7 digit after 0o");
    }
    lex_decimal_digits(lx);
    if (src[lx->pos] == '.' && IS_DIGIT(src[lx->pos + 1])) {
      lx->pos++;
      lx->col++;
      lex_decimal_digits(lx);
    }
    if (src[lx->pos] == 'e' || src[lx->pos] == 'E') {
      lx->pos++;
      lx->col++;
      if (src[lx->pos] == '+' || src[lx->pos] == '-') {
        lx->pos++;
        lx->col++;
      }
      if (IS_DIGIT(src[lx->pos])) {
        lex_decimal_digits(lx);
      } else {
        lexer_error(
            lx, start, "malformed numeric constant",
            "exponent must be followed by at least one digit (e.g. 1.0e10)");
        return make_token(lx, NY_T_ERROR, start);
      }
    }
    lex_number_suffix_digits(lx, true);
    token_t tok = make_token(lx, NY_T_NUMBER, start);
    tok.hash = 0;
    return tok;
  }
  if (c == '"' || c == '\'') {
    char quote = c;
    bool terminated = false;
    if (peek(lx) == quote && peek_next(lx) == quote) {
      advance(lx);
      advance(lx);
      while (peek(lx) != '\0') {
        if (peek(lx) == quote && peek_next(lx) == quote &&
            lx->src[lx->pos + 2] == quote) {
          advance(lx);
          advance(lx);
          advance(lx);
          terminated = true;
          break;
        }
        advance(lx);
      }
    } else {
      if (ny_lexer_loop_fast_enabled()) {
        const char *p_src = lx->src;
        size_t pos = lx->pos;
        size_t limit = (lx->split_pos > pos) ? lx->split_pos : lx->len;
        int newlines = 0;
        size_t last_nl_idx = 0;
        bool saw_nl = false;
        pos = lex_scan_string_body(p_src, pos, limit, quote, &newlines,
                                   &last_nl_idx, &saw_nl);
        size_t consumed = pos - lx->pos;
        lx->pos = pos;
        if (saw_nl) {
          lx->line += newlines;
          lx->real_line += newlines;
          lx->col = 1 + (int)(pos - (last_nl_idx + 1));
          lx->skipped_newline = true;
        } else {
          lx->col += (int)consumed;
        }
      } else {
        while (peek(lx) != quote && peek(lx) != '\0') {
          if (peek(lx) == '\\' && peek_next(lx) != '\0')
            advance(lx);
          advance(lx);
        }
      }
      if (peek(lx) == quote) {
        advance(lx);
        terminated = true;
      }
    }
    if (terminated)
      return make_token(lx, NY_T_STRING, start);
    lexer_error(lx, start, "unterminated string literal",
                "check for missing closing quote");
    return make_token(lx, NY_T_ERROR, start);
  }
  switch (c) {
  case '(':
    return make_token(lx, NY_T_LPAREN, start);
  case ')':
    return make_token(lx, NY_T_RPAREN, start);
  case '{':
    return make_token(lx, NY_T_LBRACE, start);
  case '}':
    return make_token(lx, NY_T_RBRACE, start);
  case '[':
    return make_token(lx, NY_T_LBRACK, start);
  case ']':
    return make_token(lx, NY_T_RBRACK, start);
  case ',':
    return make_token(lx, NY_T_COMMA, start);
  case '.':
    if (match(lx, '.')) {
      if (match(lx, '.'))
        return make_token(lx, NY_T_ELLIPSIS, start);
      return make_token(lx, NY_T_RANGE, start);
    }
    return make_token(lx, NY_T_DOT, start);
  case '-':
    if (match(lx, '>'))
      return make_token(lx, NY_T_ARROW, start);
    if (match(lx, '='))
      return make_token(lx, NY_T_MINUS_EQ, start);
    if (match(lx, '-'))
      return make_token(lx, NY_T_MINUS_MINUS, start);
    return make_token(lx, NY_T_MINUS, start);
  case '+':
    if (peek(lx) == '%') {
      advance(lx);
      lexer_error(lx, start, "wrapping operator '+%' is not supported",
                  "standard operators wrap on overflow for unsigned types");
      return lexer_next(lx);
    }
    if (match(lx, '='))
      return make_token(lx, NY_T_PLUS_EQ, start);
    if (match(lx, '+'))
      return make_token(lx, NY_T_PLUS_PLUS, start);
    return make_token(lx, NY_T_PLUS, start);
  case '*':
    if (peek(lx) == '%') {
      advance(lx);
      lexer_error(lx, start, "wrapping operator '*%' is not supported",
                  "standard operators wrap on overflow for unsigned types");
      return lexer_next(lx);
    }
    if (match(lx, '='))
      return make_token(lx, NY_T_STAR_EQ, start);
    if (match(lx, '*')) {
      if (match(lx, '='))
        return make_token(lx, NY_T_POW_EQ, start);
      return make_token(lx, NY_T_POW, start);
    }
    return make_token(lx, NY_T_STAR, start);
  case '/':
    if (match(lx, '='))
      return make_token(lx, NY_T_SLASH_EQ, start);
    if (match(lx, '/')) {
      lexer_error(lx, start, "C-style line comments '//' are not supported",
                  "use ';' instead");
      while (peek(lx) != '\n' && peek(lx) != '\0')
        advance(lx);
      return lexer_next(lx);
    }
    if (match(lx, '*')) {
      lexer_error(lx, start, "C-style block comments '/* */' are not supported",
                  "use ';' for line comments or spaces for inlining");
      while (peek(lx) != '\0' && !(peek(lx) == '*' && peek_next(lx) == '/'))
        advance(lx);
      if (peek(lx) == '*') {
        advance(lx);
        advance(lx);
      }
      return lexer_next(lx);
    }
    return make_token(lx, NY_T_SLASH, start);
  case '%':
    if (peek(lx) == '=') {
      advance(lx);
      return make_token(lx, NY_T_PERCENT_EQ, start);
    }
    return make_token(lx, NY_T_PERCENT, start);
  case '!':
    if (match(lx, '=')) {
      if (match(lx, '=')) {
        lexer_error(lx, start,
                    "strict inequality operator '!==' is not supported",
                    "use '!=' instead");
        return lexer_next(lx);
      }
      return make_token(lx, NY_T_NEQ, start);
    }
    return make_token(lx, NY_T_NOT, start);
  case '=':
    if (match(lx, '=')) {
      if (match(lx, '=')) {
        lexer_error(lx, start,
                    "strict equality operator '===' is not supported",
                    "use '==' instead");
        return lexer_next(lx);
      }
      return make_token(lx, NY_T_EQ, start);
    }
    if (match(lx, '>')) {
      lexer_error(lx, start, "fat arrow operator '=>' is not supported",
                  "use '->' for case and match arms");
      return lexer_next(lx);
    }
    return make_token(lx, NY_T_ASSIGN, start);
  case '<':
    if (match(lx, '='))
      return make_token(lx, NY_T_LE, start);
    if (match(lx, '<')) {
      if (match(lx, '='))
        return make_token(lx, NY_T_LSHIFT_EQ, start);
      return make_token(lx, NY_T_LSHIFT, start);
    }
    return make_token(lx, NY_T_LT, start);
  case '>':
    if (match(lx, '='))
      return make_token(lx, NY_T_GE, start);
    if (match(lx, '>')) {
      if (match(lx, '='))
        return make_token(lx, NY_T_RSHIFT_EQ, start);
      return make_token(lx, NY_T_RSHIFT, start);
    }
    return make_token(lx, NY_T_GT, start);
  case '&':
    if (match(lx, '&'))
      return make_token(lx, NY_T_AND, start);
    return make_token(lx, NY_T_BITAND, start);
  case '|':
    if (match(lx, '|'))
      return make_token(lx, NY_T_OR, start);
    if (match(lx, '>'))
      return make_token(lx, NY_T_PIPE, start);
    return make_token(lx, NY_T_BITOR, start);
  case '^':
    if (match(lx, '^')) {
      if (match(lx, '='))
        lexer_error(lx, start, "operator '^^=' is not supported",
                    "use '**=' for exponentiation assignment");
      else
        lexer_error(lx, start, "operator '^^' is not supported",
                    "use '**' for exponentiation");
      return make_token(lx, NY_T_ERROR, start);
    }
    if (match(lx, '='))
      return make_token(lx, NY_T_BITXOR_EQ, start);
    return make_token(lx, NY_T_BITXOR, start);
  case '~':
    return make_token(lx, NY_T_BITNOT, start);
  case ':':
    return make_token(lx, NY_T_COLON, start);
  case '#':
    return make_token(lx, NY_T_HASH, start);
  case '?':
    if (match(lx, '?'))
      return make_token(lx, NY_T_QUESTION_QUESTION, start);
    if (match(lx, '.'))
      return make_token(lx, NY_T_QUESTION_DOT, start);
    return make_token(lx, NY_T_QUESTION, start);
  case '@':
    return make_token(lx, NY_T_AT, start);
  case '$':
    if (match(lx, '{'))
      return make_token(lx, NY_T_DOLLAR_LBRACE, start);
    return make_token(lx, NY_T_DOLLAR, start);
  }
  char emsg[128];
  snprintf(emsg, sizeof(emsg), "unrecognised character '%c' (ascii %d)", c,
           (int)c);
  lexer_error(lx, start, emsg,
              "check for accidental non-ascii characters or typos");
  return lexer_next(lx);
}

char *dup_token_lexeme(token_t t) {
  if (!t.lexeme || t.len == 0)
    return NULL;
  char *out = malloc(t.len + 1);
  if (!out)
    return NULL;
  memcpy(out, t.lexeme, t.len);
  out[t.len] = '\0';
  return out;
}

char *dup_string_token(token_t t) {
  if (t.len < 2)
    return NULL;
  size_t head = 1, tail = 1;
  if (t.len >= 6 && t.lexeme[0] == t.lexeme[1] && t.lexeme[1] == t.lexeme[2]) {
    head = 3;
    tail = 3;
  }
  if (t.len < head + tail)
    return NULL;
  token_t inner = t;
  inner.lexeme += head;
  inner.len -= head + tail;
  char *out = dup_token_lexeme(inner);
  return out;
}

char *parse_use_name(lexer_t *lx, token_t *entry_tok, token_t *out_last_tok) {
  token_t t = *entry_tok;
  if (t.kind == NY_T_STRING) {
    char *name = dup_string_token(t);
    if (out_last_tok)
      *out_last_tok = lexer_next(lx);
    return name;
  }
  if (t.kind != NY_T_IDENT && t.kind != NY_T_NUMBER) {
    if (out_last_tok)
      *out_last_tok = t;
    return NULL;
  }
  size_t cap = 64, len = 0;
  char *buf = malloc(cap);
  if (!buf) {
    if (out_last_tok)
      *out_last_tok = t;
    return NULL;
  }
  memcpy(buf, t.lexeme, t.len);
  len += t.len;

  token_t next;
  while ((next = lexer_next(lx)).kind == NY_T_IDENT &&
         next.col == (int)(t.col + t.len)) {
    if (len + next.len + 1 > cap) {
      cap = (len + next.len + 1) * 2;
      char *nb = realloc(buf, cap);
      if (!nb) {
        free(buf);
        if (out_last_tok)
          *out_last_tok = next;
        return NULL;
      }
      buf = nb;
    }
    memcpy(buf + len, next.lexeme, next.len);
    len += next.len;
    t = next;
  }

  token_t tok = next;
  for (;;) {
    if (tok.kind == NY_T_DOT) {
      token_t id = lexer_next(lx);
      if (id.kind != NY_T_IDENT && id.kind != NY_T_NUMBER) {
        free(buf);
        if (out_last_tok)
          *out_last_tok = id;
        return NULL;
      }
      if (len + 1 + id.len + 1 > cap) {
        cap = (len + 1 + id.len + 1) * 2;
        char *nb = realloc(buf, cap);
        if (!nb) {
          free(buf);
          if (out_last_tok)
            *out_last_tok = id;
          return NULL;
        }
        buf = nb;
      }
      buf[len++] = '.';
      memcpy(buf + len, id.lexeme, id.len);
      len += id.len;

      t = id;
      while ((next = lexer_next(lx)).kind == NY_T_IDENT &&
             next.col == (int)(t.col + t.len)) {
        if (len + next.len + 1 > cap) {
          cap = (len + next.len + 1) * 2;
          char *nb = realloc(buf, cap);
          if (!nb) {
            free(buf);
            if (out_last_tok)
              *out_last_tok = next;
            return NULL;
          }
          buf = nb;
        }
        memcpy(buf + len, next.lexeme, next.len);
        len += next.len;
        t = next;
      }
      tok = next;
    } else {
      if (out_last_tok)
        *out_last_tok = tok;
      break;
    }
  }
  buf[len] = '\0';
  return buf;
}
