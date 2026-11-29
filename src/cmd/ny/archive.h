/* Native package archive reader. No compression library or external extractor.
 * Supports ustar/GNU/PAX tar, single-member gzip and non-ZIP64 stored/deflate ZIP.
 * All output goes into an exclusive private staging directory. */
#ifndef NY_ARCHIVE_H
#define NY_ARCHIVE_H

#define PA_LIMIT (UINT64_C(2) << 30)
#define PA_TAR_LIMIT (PA_LIMIT + (UINT64_C(128) << 20))
#define PA_COUNT 100000u

static uint32_t pa_u16(const unsigned char *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8);
}
static uint32_t pa_u32(const unsigned char *p) {
  return pa_u16(p) | (pa_u16(p + 2) << 16);
}
static bool pa_read(FILE *f, void *p, size_t n) { return fread(p, 1, n, f) == n; }
static bool pa_seek(FILE *f, uint64_t off) {
  return off <= 0x7fffffffU && fseek(f, (long)off, SEEK_SET) == 0;
}
static uint32_t pa_crc_byte(uint32_t crc, unsigned char c) {
  crc ^= c;
  for (unsigned i = 0; i < 8; ++i) crc = (crc >> 1) ^ (0xedb88320u & (0u - (crc & 1u)));
  return crc;
}

typedef struct {
  FILE *in, *out;
  uint64_t left, size, limit;
  unsigned bits, nbits;
  uint32_t crc, table[256];
  unsigned char window[32768];
} pa_stream;

static void pa_stream_init(pa_stream *s, FILE *in, FILE *out, uint64_t n, uint64_t limit) {
  memset(s, 0, sizeof(*s));
  s->in = in; s->out = out; s->left = n; s->limit = limit; s->crc = 0xffffffffu;
  for (unsigned i = 0; i < 256; ++i) s->table[i] = pa_crc_byte(0, (unsigned char)i);
}
static int pa_byte(pa_stream *s) {
  if (!s->left) return -1;
  int c = fgetc(s->in);
  if (c != EOF) --s->left;
  return c;
}
static int pa_bits(pa_stream *s, unsigned n) {
  while (s->nbits < n) {
    int c = pa_byte(s);
    if (c < 0) return -1;
    s->bits |= (unsigned)c << s->nbits; s->nbits += 8;
  }
  unsigned v = s->bits & ((1u << n) - 1u);
  s->bits >>= n; s->nbits -= n;
  return (int)v;
}
static bool pa_emit(pa_stream *s, unsigned char c) {
  if (s->size >= s->limit) return false;
  s->window[s->size & 32767] = c;
  s->crc = (s->crc >> 8) ^ s->table[(s->crc ^ c) & 255];
  ++s->size;
  return (s->size & 32767) || fwrite(s->window, 1, sizeof(s->window), s->out) == sizeof(s->window);
}
static bool pa_finish(pa_stream *s) {
  size_t n = (size_t)(s->size & 32767);
  return !s->left && fwrite(s->window, 1, n, s->out) == n;
}
/* Canonical Huffman codes, decoded in DEFLATE transmission order. */
typedef struct { unsigned count[16], symbol[288]; } pa_tree;
static bool pa_tree_make(pa_tree *t, const unsigned char *length, unsigned n, bool codes) {
  memset(t, 0, sizeof(*t));
  for (unsigned i = 0; i < n; ++i) {
    if (length[i] > 15) return false;
    ++t->count[length[i]];
  }
  int left = 1;
  for (unsigned i = 1; i <= 15; ++i) {
    left = left * 2 - (int)t->count[i];
    if (left < 0) return false;
  }
  if (left && (codes || (t->count[0] != n && t->count[1] != n - t->count[0]))) return false;
  unsigned next[16] = {0};
  for (unsigned i = 2; i <= 15; ++i) next[i] = next[i-1] + t->count[i-1];
  for (unsigned i = 0; i < n; ++i) if (length[i]) t->symbol[next[length[i]]++] = i;
  return true;
}
static int pa_decode(pa_stream *s, const pa_tree *t) {
  unsigned code = 0, first = 0, index = 0;
  for (unsigned len = 1; len <= 15; ++len) {
    int bit = pa_bits(s, 1);
    if (bit < 0) return -1;
    code |= (unsigned)bit;
    unsigned count = t->count[len];
    if (code >= first && code - first < count) return (int)t->symbol[index + code - first];
    index += count; first = (first + count) << 1; code <<= 1;
  }
  return -1;
}
static bool pa_trees(pa_stream *s, int type, pa_tree *lit, pa_tree *dist) {
  unsigned char lengths[320] = {0};
  if (type == 1) {
    for (unsigned i = 0; i < 288; ++i) lengths[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
    memset(lengths + 288, 5, 32);
    return pa_tree_make(lit, lengths, 288, false) && pa_tree_make(dist, lengths + 288, 32, false);
  }
  static const unsigned char order[] = {16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15};
  int a = pa_bits(s, 5), b = pa_bits(s, 5), c = pa_bits(s, 4);
  if (a < 0 || a > 29 || b < 0 || c < 0) return false;
  unsigned nl = (unsigned)a + 257, nd = (unsigned)b + 1, nc = (unsigned)c + 4;
  unsigned char cl[19] = {0};
  for (unsigned i = 0; i < nc; ++i) {
    int x = pa_bits(s, 3); if (x < 0) return false; cl[order[i]] = (unsigned char)x;
  }
  pa_tree ct;
  if (!pa_tree_make(&ct, cl, 19, true)) return false;
  for (unsigned i = 0; i < nl + nd;) {
    int x = pa_decode(s, &ct);
    if (x < 0) return false;
    if (x < 16) { lengths[i++] = (unsigned char)x; continue; }
    if (x == 16 && !i) return false;
    int r = pa_bits(s, x == 16 ? 2 : x == 17 ? 3 : 7);
    if (r < 0) return false;
    unsigned count = (unsigned)r + (x == 18 ? 11 : 3);
    if (count > nl + nd - i) return false;
    memset(lengths + i, x == 16 ? lengths[i-1] : 0, count); i += count;
  }
  return lengths[256] && pa_tree_make(lit, lengths, nl, false) && pa_tree_make(dist, lengths + nl, nd, false);
}
static bool pa_inflate(pa_stream *s) {
  static const unsigned short lb[] = {3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258};
  static const unsigned char le[] = {0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0};
  static const unsigned short db[] = {1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577};
  int final;
  do {
    final = pa_bits(s, 1); int type = pa_bits(s, 2);
    if (final < 0 || type < 0 || type == 3) return false;
    if (!type) {
      s->bits = s->nbits = 0;
      int n = pa_bits(s, 16), inverse = pa_bits(s, 16);
      if (n < 0 || inverse < 0 || (n ^ inverse) != 65535) return false;
      while (n--) { int c = pa_byte(s); if (c < 0 || !pa_emit(s, (unsigned char)c)) return false; }
      continue;
    }
    pa_tree lit, dist;
    if (!pa_trees(s, type, &lit, &dist)) return false;
    for (;;) {
      int x = pa_decode(s, &lit);
      if (x < 0 || x > 285) return false;
      if (x < 256) { if (!pa_emit(s, (unsigned char)x)) return false; continue; }
      if (x == 256) break;
      x -= 257;
      int extra = pa_bits(s, le[x]); if (extra < 0) return false;
      unsigned len = lb[x] + (unsigned)extra;
      int d = pa_decode(s, &dist); if (d < 0 || d > 29) return false;
      extra = pa_bits(s, d < 4 ? 0 : (unsigned)d / 2 - 1); if (extra < 0) return false;
      unsigned distance = db[d] + (unsigned)extra;
      if (distance > s->size) return false;
      while (len--) if (!pa_emit(s, s->window[(s->size - distance) & 32767])) return false;
    }
  } while (!final);
  return pa_finish(s);
}

/* Normalize only '.' and repeated separators; reject traversal, platform aliases,
 * control bytes and special Windows filenames even on Unix. */
static bool pa_path(const char *root, const unsigned char *name, size_t len, char out[4096], bool dir) {
  size_t pos = strlen(root), base = pos;
  unsigned depth = 0;
  if (!len || name[0] == '/' || pos >= 4095) return false;
  memcpy(out, root, pos + 1);
  for (size_t i = 0; i < len;) {
    size_t start = i;
    while (i < len && name[i] != '/') ++i;
    size_t n = i - start; if (i < len) ++i;
    if (!n || (n == 1 && name[start] == '.')) continue;
    if (++depth > 128 || (n == 2 && name[start] == '.' && name[start+1] == '.') || n > 255 ||
        name[start+n-1] == '.' || name[start+n-1] == ' ' || pos + n + 1 >= 4096) return false;
    for (size_t k = 0; k < n; ++k) {
      unsigned char c = name[start+k];
      if (c < 32 || c == 127 || strchr("\\:<>\"|?*", c)) return false;
    }
    char stem[5] = {0}; size_t k = 0;
    while (k < n && k < 4 && name[start+k] != '.') { stem[k] = (char)toupper(name[start+k]); ++k; }
    if ((k == n || name[start+k] == '.') && (!strcmp(stem,"CON") || !strcmp(stem,"PRN") ||
        !strcmp(stem,"AUX") || !strcmp(stem,"NUL") || (k == 4 &&
        (!memcmp(stem,"COM",3) || !memcmp(stem,"LPT",3)) && stem[3] >= '0' && stem[3] <= '9'))) return false;
    out[pos++] = '/'; memcpy(out + pos, name + start, n); pos += n; out[pos] = 0;
  }
  return pos != base || dir;
}
static bool pa_mkdir(const char *path, unsigned *nodes) {
  if (*nodes >= PA_COUNT) return false;
#ifdef _WIN32
  if (_mkdir(path) == 0) { ++*nodes; return true; }
  DWORD a = GetFileAttributesA(path);
  return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY) && !(a & FILE_ATTRIBUTE_REPARSE_POINT);
#else
  if (mkdir(path, 0700) == 0) { ++*nodes; return true; }
  struct stat st;
  return lstat(path, &st) == 0 && S_ISDIR(st.st_mode);
#endif
}
static bool pa_parents(const char *root, char *path, bool dir, unsigned *nodes) {
  for (char *p = path + strlen(root); *p; ++p) if (*p == '/' && p != path + strlen(root)) {
    *p = 0; bool ok = pa_mkdir(path, nodes); *p = '/'; if (!ok) return false;
  }
  return !dir || pa_mkdir(path, nodes);
}
static FILE *pa_create(const char *path, unsigned mode) {
#ifdef _WIN32
  (void)mode;
  int fd = _open(path, _O_CREAT | _O_EXCL | _O_BINARY | _O_WRONLY, _S_IREAD | _S_IWRITE);
  if (fd < 0) return NULL;
  FILE *f = _fdopen(fd, "wb"); if (!f) _close(fd);
#else
  int fd = open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY, 0600 | (mode & 0111));
  if (fd < 0) return NULL;
  FILE *f = fdopen(fd, "wb"); if (!f) close(fd);
#endif
  return f;
}
static bool pa_copy(FILE *in, FILE *out, uint64_t size) {
  unsigned char buf[32768];
  while (size) {
    size_t n = size > sizeof(buf) ? sizeof(buf) : (size_t)size;
    if (!pa_read(in, buf, n) || (out && fwrite(buf, 1, n, out) != n)) return false;
    size -= n;
  }
  return true;
}

static bool pa_octal(const unsigned char *p, size_t n, uint64_t *value) {
  uint64_t v = 0;
  if (n && (p[0] & 128)) { /* GNU positive base-256 */
    if (p[0] != 128) return false;
    for (size_t i = 1; i < n; ++i) {
      if (v > (UINT64_MAX >> 8)) return false;
      v = (v << 8) | p[i];
    }
  } else {
    size_t i = 0; while (i < n && p[i] == ' ') ++i;
    while (i < n && p[i] >= '0' && p[i] <= '7') {
      if (v > (UINT64_MAX >> 3)) return false;
      v = (v << 3) | (p[i++] - '0');
    }
    for (; i < n; ++i) if (p[i] && p[i] != ' ') return false;
  }
  *value = v; return true;
}
static bool pa_zero(const unsigned char *p, size_t n) {
  for (size_t i = 0; i < n; ++i) if (p[i]) return false;
  return true;
}
/* PAX path overrides are honored, not ignored. Reject sparse/links and size
 * overrides (the bounded regular tar header must describe the actual bytes). */
static bool pa_pax(const unsigned char *p, size_t n, unsigned char *path, size_t *pathlen, bool global) {
  for (size_t i = 0; i < n;) {
    size_t start = i, len = 0;
    while (i < n && p[i] >= '0' && p[i] <= '9') {
      if (len > n / 10) return false;
      len = len * 10 + (p[i++] - '0');
    }
    if (i == start || i == n || p[i++] != ' ' || len > n - start || len <= i - start + 2) return false;
    size_t end = start + len;
    if (p[end-1] != '\n') return false;
    const unsigned char *eq = memchr(p + i, '=', end - i - 1);
    if (!eq) return false;
    size_t keylen = (size_t)(eq - (p + i)), val = (size_t)((p + end - 1) - (eq + 1));
    if (keylen == 4 && !memcmp(p+i, "path", 4)) {
      if (global || !val || val >= 4096 || memchr(eq+1, 0, val)) return false;
      memcpy(path, eq+1, val); *pathlen = val;
    } else if ((keylen == 4 && !memcmp(p+i, "size", 4)) ||
               (keylen == 8 && !memcmp(p+i, "linkpath", 8)) ||
               (keylen >= 10 && !memcmp(p+i, "GNU.sparse", 10)) ||
               (keylen >= 13 && !memcmp(p+i, "SCHILY.realsize", 13)) ||
               (keylen == 15 && !memcmp(p+i, "SCHILY.filetype", 15))) return false;
    i = end;
  }
  return true;
}
static bool pa_tar(FILE *f, const char *root) {
  unsigned char h[512], pending[4096]; size_t pending_len = 0;
  unsigned count = 0, files = 0, nodes = 0; uint64_t total = 0, stream = 0;
  for (;;) {
    if (!pa_read(f, h, sizeof(h)) || (stream += 512) > PA_TAR_LIMIT) return false;
    if (pa_zero(h, sizeof(h))) {
      if (pending_len || !files || !pa_read(f, h, sizeof(h)) || !pa_zero(h, sizeof(h))) return false;
      stream += 512;
      size_t n;
      while ((n = fread(h, 1, sizeof(h), f)) != 0)
        if ((stream += n) > PA_TAR_LIMIT || !pa_zero(h, n)) return false;
      return !ferror(f);
    }
    uint64_t checksum, size, mode;
    unsigned sum = 0;
    for (unsigned i = 0; i < 512; ++i) sum += (i >= 148 && i < 156) ? 32 : h[i];
    if (++count > PA_COUNT || !pa_octal(h+148, 8, &checksum) || checksum != sum ||
        !pa_octal(h+124, 12, &size) || size > PA_LIMIT || !pa_octal(h+100, 8, &mode)) return false;
    uint64_t padding = (512 - (size & 511)) & 511;
    if (size + padding > PA_TAR_LIMIT - stream) return false;
    stream += size + padding;
    unsigned char type = h[156];
    if (type == 'x' || type == 'g' || type == 'L') {
      if (!size || size > 65536) return false;
      unsigned char *meta = malloc((size_t)size);
      if (!meta) return false;
      bool ok = pa_read(f, meta, (size_t)size);
      if (ok && type == 'L') {
        size_t n = (size_t)size;
        if (meta[n-1] == 0) --n;
        ok = n && n < sizeof(pending) && !memchr(meta, 0, n);
        if (ok) { memcpy(pending, meta, n); pending_len = n; }
      } else if (ok) ok = pa_pax(meta, (size_t)size, pending, &pending_len, type == 'g');
      free(meta);
      if (!ok || !pa_copy(f, NULL, padding)) return false;
      continue;
    }
    bool dir = type == '5';
    if ((!dir && type != '0' && type != 0) || (dir && size) || size > PA_LIMIT - total) return false;
    total += size;
    unsigned char name[4096]; size_t n = 0;
    if (pending_len) { memcpy(name, pending, pending_len); n = pending_len; pending_len = 0; }
    else {
      if (!memcmp(h+257, "ustar\0", 6)) {
        n = strnlen((const char *)h+345, 155);
        if (n) { memcpy(name, h+345, n); name[n++] = '/'; }
      }
      size_t leaf = strnlen((const char *)h, 100);
      memcpy(name+n, h, leaf); n += leaf;
    }
    char path[4096];
    if (!pa_path(root, name, n, path, dir) || !pa_parents(root, path, dir, &nodes)) return false;
    ++files;
    if (!dir) {
      if (nodes++ >= PA_COUNT) return false;
      FILE *out = pa_create(path, (unsigned)mode);
      if (!out) return false;
      bool ok = pa_copy(f, out, size);
      if (fclose(out) || !ok) return false;
    }
    if (!pa_copy(f, NULL, padding)) return false;
  }
}
static bool pa_gzip(FILE *f, const char *root, uint64_t size) {
  unsigned char h[10], tail[8];
  if (size < 18 || !pa_read(f, h, 10) || h[0] != 31 || h[1] != 139 || h[2] != 8 || (h[3] & 224)) return false;
  uint32_t crc = 0xffffffffu;
  for (unsigned i = 0; i < 10; ++i) crc = pa_crc_byte(crc, h[i]);
  uint64_t pos = 10;
  if (h[3] & 4) {
    unsigned char x[2]; if (!pa_read(f, x, 2)) return false;
    pos += 2; crc = pa_crc_byte(pa_crc_byte(crc, x[0]), x[1]);
    unsigned n = pa_u16(x);
    while (n--) { int c = fgetc(f); if (c < 0 || ++pos > size-8) return false; crc = pa_crc_byte(crc, (unsigned char)c); }
  }
  for (unsigned flag = 8; flag <= 16; flag <<= 1) if (h[3] & flag) {
    int c;
    do { c = fgetc(f); if (c < 0 || ++pos > size-8 || pos > 1048576) return false; crc = pa_crc_byte(crc, (unsigned char)c); } while (c);
  }
  if (h[3] & 2) {
    unsigned char x[2]; if (!pa_read(f, x, 2) || pa_u16(x) != ((crc ^ 0xffffffffu) & 65535)) return false;
    pos += 2;
  }
  if (pos >= size - 8) return false;
  FILE *tmp = tmpfile(); if (!tmp) return false;
  pa_stream s; pa_stream_init(&s, f, tmp, size - pos - 8, PA_TAR_LIMIT);
  bool ok = pa_inflate(&s) && pa_read(f, tail, 8) && pa_u32(tail) == (s.crc ^ 0xffffffffu) &&
      pa_u32(tail+4) == (uint32_t)s.size && !fflush(tmp) && !fseek(tmp, 0, SEEK_SET) && pa_tar(tmp, root);
  if (fclose(tmp)) ok = false;
  return ok;
}
static bool pa_zip(FILE *f, const char *root, uint64_t size) {
  if (size < 22) return false;
  size_t n = size > 65557 ? 65557 : (size_t)size;
  unsigned char *tail = malloc(n); if (!tail) return false;
  if (!pa_seek(f, size - n) || !pa_read(f, tail, n)) { free(tail); return false; }
  size_t i = n - 22;
  for (;;) {
    if (pa_u32(tail+i) == 0x06054b50 && pa_u16(tail+i+20) == n-i-22) break;
    if (!i) { free(tail); return false; } --i;
  }
  const unsigned char *e = tail+i;
  unsigned count = pa_u16(e+10);
  uint64_t end = size - n + i, central = pa_u32(e+16), csize = pa_u32(e+12);
  bool valid = !pa_u16(e+4) && !pa_u16(e+6) && count && count != 65535 &&
      count == pa_u16(e+8) && central <= end && csize == end - central;
  free(tail); if (!valid) return false;
  uint64_t cursor = central, total = 0, packed_total = 0; unsigned nodes = 0;
  for (unsigned j = 0; j < count; ++j) {
    unsigned char c[46], h[30], name[4096], local[4096];
    if (cursor > end || end-cursor < sizeof(c) || !pa_seek(f, cursor) || !pa_read(f,c,sizeof(c)) || pa_u32(c) != 0x02014b50) return false;
    unsigned flags = pa_u16(c+8), method = pa_u16(c+10), len = pa_u16(c+28);
    uint32_t crc = pa_u32(c+16), mode = pa_u32(c+38) >> 16;
    uint64_t packed = pa_u32(c+20), unpacked = pa_u32(c+24), off = pa_u32(c+42);
    uint64_t next = cursor + 46 + len + pa_u16(c+30) + pa_u16(c+32);
    if ((flags & ~(unsigned)0x080e) || (method != 0 && method != 8) || !len || len >= sizeof(name) ||
        pa_u16(c+34) || next > end || unpacked > PA_LIMIT-total || off >= central || central-off < sizeof(h) ||
        !pa_read(f,name,len) || !pa_seek(f,off) || !pa_read(f,h,sizeof(h)) || pa_u32(h) != 0x04034b50 ||
        pa_u16(h+6) != flags || pa_u16(h+8) != method || pa_u16(h+26) != len || !pa_read(f,local,len) || memcmp(name,local,len)) return false;
    if (!(flags & 8) && (pa_u32(h+14) != crc || pa_u32(h+18) != packed || pa_u32(h+22) != unpacked)) return false;
    uint64_t data = off + 30 + len + pa_u16(h+28);
    /* Multiple central-directory entries may point into overlapping local
     * records. Charge every compressed byte processed, even for empty
     * directory entries, so replay cannot amplify the archive input budget. */
    if (data > central || packed > central-data || packed > central-packed_total ||
        (method == 0 && packed != unpacked)) return false;
    packed_total += packed;
    if (flags & 8) { /* Validate the optional-signature data descriptor. */
      unsigned char d[16]; uint64_t at = data+packed;
      if (central-at < 12 || !pa_seek(f,at) || !pa_read(f,d,12)) return false;
      bool plain = pa_u32(d) == crc && pa_u32(d+4) == packed && pa_u32(d+8) == unpacked;
      if (!plain && (pa_u32(d) != 0x08074b50 || central-at < 16 || !pa_read(f,d+12,4) ||
          pa_u32(d+4) != crc || pa_u32(d+8) != packed || pa_u32(d+12) != unpacked)) return false;
    }
    bool dir = name[len-1] == '/' || (mode & 0170000) == 0040000 || (pa_u32(c+38) & 16);
    unsigned type = mode & 0170000;
    if ((type && type != (dir ? 0040000u : 0100000u)) || (dir && unpacked)) return false;
    char path[4096];
    if (!pa_path(root,name,len,path,dir) || !pa_parents(root,path,dir,&nodes) || !pa_seek(f,data)) return false;
    if (!dir && nodes++ >= PA_COUNT) return false;
    FILE *out = dir ? tmpfile() : pa_create(path,mode);
    if (!out) return false;
    pa_stream s; pa_stream_init(&s,f,out,packed,unpacked);
    bool ok = true;
    if (method == 8) ok = pa_inflate(&s);
    else {
      while (s.left) { int v = pa_byte(&s); if (v < 0 || !pa_emit(&s,(unsigned char)v)) { ok = false; break; } }
      if (ok) ok = pa_finish(&s);
    }
    if (fclose(out) || !ok || s.size != unpacked || (s.crc ^ 0xffffffffu) != crc) return false;
    total += unpacked; cursor = next;
  }
  return cursor == end;
}
static int ny_pkg_extract(const char *file, const char *root) {
  FILE *f = fopen(file, "rb");
  bool ok = false;
  if (f) {
    unsigned char magic[6]; long size;
    if (!fseek(f, 0, SEEK_END) && (size = ftell(f)) >= 6 && (uint64_t)size <= 0x7fffffffU &&
        !fseek(f, 0, SEEK_SET) && pa_read(f, magic, sizeof(magic)) && !fseek(f, 0, SEEK_SET)) {
      if (magic[0] == 31 && magic[1] == 139) ok = pa_gzip(f, root, (uint64_t)size);
      else if (pa_u32(magic) == 0x04034b50) ok = pa_zip(f, root, (uint64_t)size);
      else if (!memcmp(magic, "\xfd" "7zXZ\0", 6) || !memcmp(magic, "BZh", 3))
        nyt_err("ny pkg", "XZ/BZIP2 archives are unsupported; use tar, tar.gz or zip");
      else ok = pa_tar(f, root);
    }
    if (fclose(f)) ok = false;
  }
  if (!ok) nyt_err("ny pkg", "unsafe, unsupported or invalid archive: %s", file);
  return ok ? 0 : 1;
}
#endif
