#ifndef NYTRIX_WIN32_OLE_FILE_DRAG_H
#define NYTRIX_WIN32_OLE_FILE_DRAG_H

#include <windows.h>
#include <objidl.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

typedef struct NyDropData {
  IDataObject iface;
  LONG refs;
  HGLOBAL files;
} NyDropData;

typedef struct NyDropSource {
  IDropSource iface;
  LONG refs;
} NyDropSource;

typedef struct NyFormatEnum {
  IEnumFORMATETC iface;
  LONG refs;
  ULONG index;
} NyFormatEnum;

static HRESULT STDMETHODCALLTYPE ny_fmt_qi(IEnumFORMATETC *, REFIID, void **);
static ULONG STDMETHODCALLTYPE ny_fmt_addref(IEnumFORMATETC *);
static ULONG STDMETHODCALLTYPE ny_fmt_release(IEnumFORMATETC *);
static HRESULT STDMETHODCALLTYPE ny_fmt_next(IEnumFORMATETC *, ULONG, FORMATETC *, ULONG *);
static HRESULT STDMETHODCALLTYPE ny_fmt_skip(IEnumFORMATETC *, ULONG);
static HRESULT STDMETHODCALLTYPE ny_fmt_reset(IEnumFORMATETC *);
static HRESULT STDMETHODCALLTYPE ny_fmt_clone(IEnumFORMATETC *, IEnumFORMATETC **);

static IEnumFORMATETCVtbl ny_fmt_vtbl = {
    ny_fmt_qi, ny_fmt_addref, ny_fmt_release, ny_fmt_next, ny_fmt_skip,
    ny_fmt_reset, ny_fmt_clone};

static HRESULT STDMETHODCALLTYPE ny_data_qi(IDataObject *, REFIID, void **);
static ULONG STDMETHODCALLTYPE ny_data_addref(IDataObject *);
static ULONG STDMETHODCALLTYPE ny_data_release(IDataObject *);
static HRESULT STDMETHODCALLTYPE ny_data_get(IDataObject *, FORMATETC *, STGMEDIUM *);
static HRESULT STDMETHODCALLTYPE ny_data_get_here(IDataObject *, FORMATETC *, STGMEDIUM *);
static HRESULT STDMETHODCALLTYPE ny_data_query(IDataObject *, FORMATETC *);
static HRESULT STDMETHODCALLTYPE ny_data_canonical(IDataObject *, FORMATETC *, FORMATETC *);
static HRESULT STDMETHODCALLTYPE ny_data_set(IDataObject *, FORMATETC *, STGMEDIUM *, BOOL);
static HRESULT STDMETHODCALLTYPE ny_data_enum(IDataObject *, DWORD, IEnumFORMATETC **);
static HRESULT STDMETHODCALLTYPE ny_data_advise(IDataObject *, FORMATETC *, DWORD, IAdviseSink *, DWORD *);
static HRESULT STDMETHODCALLTYPE ny_data_unadvise(IDataObject *, DWORD);
static HRESULT STDMETHODCALLTYPE ny_data_enum_advise(IDataObject *, IEnumSTATDATA **);

static IDataObjectVtbl ny_data_vtbl = {
    ny_data_qi, ny_data_addref, ny_data_release, ny_data_get,
    ny_data_get_here, ny_data_query, ny_data_canonical, ny_data_set,
    ny_data_enum, ny_data_advise, ny_data_unadvise, ny_data_enum_advise};

static HRESULT STDMETHODCALLTYPE ny_source_qi(IDropSource *, REFIID, void **);
static ULONG STDMETHODCALLTYPE ny_source_addref(IDropSource *);
static ULONG STDMETHODCALLTYPE ny_source_release(IDropSource *);
static HRESULT STDMETHODCALLTYPE ny_source_continue(IDropSource *, BOOL, DWORD);
static HRESULT STDMETHODCALLTYPE ny_source_feedback(IDropSource *, DWORD);
static IDropSourceVtbl ny_source_vtbl = {
    ny_source_qi, ny_source_addref, ny_source_release,
    ny_source_continue, ny_source_feedback};

static HRESULT STDMETHODCALLTYPE ny_fmt_qi(IEnumFORMATETC *self, REFIID iid, void **out) {
  if (!out) return E_POINTER;
  *out = NULL;
  if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IEnumFORMATETC)) {
    *out = self;
    ny_fmt_addref(self);
    return S_OK;
  }
  return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE ny_fmt_addref(IEnumFORMATETC *self) {
  return (ULONG)InterlockedIncrement(&((NyFormatEnum *)self)->refs);
}
static ULONG STDMETHODCALLTYPE ny_fmt_release(IEnumFORMATETC *self) {
  NyFormatEnum *e = (NyFormatEnum *)self;
  LONG n = InterlockedDecrement(&e->refs);
  if (!n) HeapFree(GetProcessHeap(), 0, e);
  return (ULONG)n;
}
static HRESULT STDMETHODCALLTYPE ny_fmt_next(IEnumFORMATETC *self, ULONG count,
                                               FORMATETC *out, ULONG *fetched) {
  NyFormatEnum *e = (NyFormatEnum *)self;
  ULONG n = 0;
  if (!out || (count != 1 && !fetched)) return E_POINTER;
  while (n < count && e->index == 0) {
    out[n].cfFormat = CF_HDROP;
    out[n].ptd = NULL;
    out[n].dwAspect = DVASPECT_CONTENT;
    out[n].lindex = -1;
    out[n].tymed = TYMED_HGLOBAL;
    ++e->index;
    ++n;
  }
  if (fetched) *fetched = n;
  return n == count ? S_OK : S_FALSE;
}
static HRESULT STDMETHODCALLTYPE ny_fmt_skip(IEnumFORMATETC *self, ULONG n) {
  NyFormatEnum *e = (NyFormatEnum *)self;
  e->index = (e->index + n > 1) ? 1 : e->index + n;
  return e->index == 1 ? S_OK : S_FALSE;
}
static HRESULT STDMETHODCALLTYPE ny_fmt_reset(IEnumFORMATETC *self) {
  ((NyFormatEnum *)self)->index = 0;
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_fmt_clone(IEnumFORMATETC *self, IEnumFORMATETC **out) {
  NyFormatEnum *copy;
  if (!out) return E_POINTER;
  copy = (NyFormatEnum *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*copy));
  if (!copy) return E_OUTOFMEMORY;
  copy->iface.lpVtbl = &ny_fmt_vtbl;
  copy->refs = 1;
  copy->index = ((NyFormatEnum *)self)->index;
  *out = &copy->iface;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE ny_data_qi(IDataObject *self, REFIID iid, void **out) {
  if (!out) return E_POINTER;
  *out = NULL;
  if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IDataObject)) {
    *out = self;
    ny_data_addref(self);
    return S_OK;
  }
  return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE ny_data_addref(IDataObject *self) {
  return (ULONG)InterlockedIncrement(&((NyDropData *)self)->refs);
}
static ULONG STDMETHODCALLTYPE ny_data_release(IDataObject *self) {
  NyDropData *d = (NyDropData *)self;
  LONG n = InterlockedDecrement(&d->refs);
  if (!n) {
    if (d->files) GlobalFree(d->files);
    HeapFree(GetProcessHeap(), 0, d);
  }
  return (ULONG)n;
}
static HRESULT STDMETHODCALLTYPE ny_data_query(IDataObject *self, FORMATETC *fmt) {
  (void)self;
  if (!fmt) return E_POINTER;
  return fmt->cfFormat == CF_HDROP && fmt->dwAspect == DVASPECT_CONTENT &&
                 (fmt->tymed & TYMED_HGLOBAL) && (fmt->lindex == -1 || fmt->lindex == 0)
             ? S_OK : DV_E_FORMATETC;
}
static HRESULT STDMETHODCALLTYPE ny_data_get(IDataObject *self, FORMATETC *fmt, STGMEDIUM *out) {
  NyDropData *d = (NyDropData *)self;
  SIZE_T bytes;
  HGLOBAL copy;
  void *src, *dst;
  HRESULT hr = ny_data_query(self, fmt);
  if (FAILED(hr)) return hr;
  if (!out) return E_POINTER;
  bytes = GlobalSize(d->files);
  copy = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (!copy) return E_OUTOFMEMORY;
  src = GlobalLock(d->files);
  dst = GlobalLock(copy);
  if (!src || !dst) {
    if (src) GlobalUnlock(d->files);
    if (dst) GlobalUnlock(copy);
    GlobalFree(copy);
    return E_OUTOFMEMORY;
  }
  memcpy(dst, src, bytes);
  GlobalUnlock(d->files);
  GlobalUnlock(copy);
  out->tymed = TYMED_HGLOBAL;
  out->hGlobal = copy;
  out->pUnkForRelease = NULL;
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_data_get_here(IDataObject *s, FORMATETC *f, STGMEDIUM *m) {
  (void)s; (void)f; (void)m; return DATA_E_FORMATETC;
}
static HRESULT STDMETHODCALLTYPE ny_data_canonical(IDataObject *s, FORMATETC *in, FORMATETC *out) {
  (void)s; (void)in; if (!out) return E_POINTER; out->ptd = NULL; return E_NOTIMPL;
}
static HRESULT STDMETHODCALLTYPE ny_data_set(IDataObject *s, FORMATETC *f, STGMEDIUM *m, BOOL r) {
  (void)s; (void)f; (void)m; (void)r; return E_NOTIMPL;
}
static HRESULT STDMETHODCALLTYPE ny_data_enum(IDataObject *s, DWORD direction, IEnumFORMATETC **out) {
  NyFormatEnum *e;
  (void)s;
  if (!out) return E_POINTER;
  *out = NULL;
  if (direction != DATADIR_GET) return E_NOTIMPL;
  e = (NyFormatEnum *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*e));
  if (!e) return E_OUTOFMEMORY;
  e->iface.lpVtbl = &ny_fmt_vtbl;
  e->refs = 1;
  *out = &e->iface;
  return S_OK;
}
static HRESULT STDMETHODCALLTYPE ny_data_advise(IDataObject *s, FORMATETC *f, DWORD flags,
                                                  IAdviseSink *sink, DWORD *conn) {
  (void)s; (void)f; (void)flags; (void)sink; (void)conn; return OLE_E_ADVISENOTSUPPORTED;
}
static HRESULT STDMETHODCALLTYPE ny_data_unadvise(IDataObject *s, DWORD conn) {
  (void)s; (void)conn; return OLE_E_ADVISENOTSUPPORTED;
}
static HRESULT STDMETHODCALLTYPE ny_data_enum_advise(IDataObject *s, IEnumSTATDATA **out) {
  (void)s; if (out) *out = NULL; return OLE_E_ADVISENOTSUPPORTED;
}

static HRESULT STDMETHODCALLTYPE ny_source_qi(IDropSource *self, REFIID iid, void **out) {
  if (!out) return E_POINTER;
  *out = NULL;
  if (IsEqualIID(iid, &IID_IUnknown) || IsEqualIID(iid, &IID_IDropSource)) {
    *out = self;
    ny_source_addref(self);
    return S_OK;
  }
  return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE ny_source_addref(IDropSource *self) {
  return (ULONG)InterlockedIncrement(&((NyDropSource *)self)->refs);
}
static ULONG STDMETHODCALLTYPE ny_source_release(IDropSource *self) {
  NyDropSource *s = (NyDropSource *)self;
  LONG n = InterlockedDecrement(&s->refs);
  if (!n) HeapFree(GetProcessHeap(), 0, s);
  return (ULONG)n;
}
static HRESULT STDMETHODCALLTYPE ny_source_continue(IDropSource *self, BOOL escape, DWORD keys) {
  (void)self;
  if (escape) return DRAGDROP_S_CANCEL;
  return (keys & (MK_LBUTTON | MK_RBUTTON | MK_MBUTTON)) ? S_OK : DRAGDROP_S_DROP;
}
static HRESULT STDMETHODCALLTYPE ny_source_feedback(IDropSource *self, DWORD effect) {
  (void)self; (void)effect; return DRAGDROP_S_USEDEFAULTCURSORS;
}

static int ny_uri_hex(int c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static char *ny_uri_path(const char *line) {
  const char *p = line;
  char *out, *w;
  size_t n = strlen(line);
  if (strstr(line, "://") && _strnicmp(line, "file://", 7)) return NULL;
  if (!_strnicmp(p, "file://", 7)) {
    const char *host = p + 7;
    const char *slash = strchr(host, '/');
    if (!slash && *host) return NULL;
    if (slash && slash != host) {
      if ((size_t)(slash - host) == 9 && !_strnicmp(host, "localhost", 9)) p = slash + 1;
      else {
        size_t host_n = (size_t)(slash - host);
        out = (char *)malloc(n + 3);
        if (!out) return NULL;
        w = out; *w++ = '\\'; *w++ = '\\';
        memcpy(w, host, host_n); w += host_n; *w++ = '\\'; p = slash + 1;
        while (*p) {
          if (*p == '%') {
            int a, b;
            if (!p[1] || !p[2]) { free(out); return NULL; }
            a = ny_uri_hex((unsigned char)p[1]); b = ny_uri_hex((unsigned char)p[2]);
            if (a < 0 || b < 0) { free(out); return NULL; }
            if (((a << 4) | b) == 0) { free(out); return NULL; }
            *w++ = (char)((a << 4) | b); p += 3;
          } else { *w++ = *p++; }
        }
        *w = 0;
        for (w = out; *w; ++w) if (*w == '/') *w = '\\';
        return out;
      }
    } else {
      p = host;
      if (*p == '/') ++p;
    }
  }
  out = (char *)malloc(n + 2);
  if (!out) return NULL;
  w = out;
  while (*p) {
    if (*p == '%') {
      int a, b;
      if (!p[1] || !p[2]) { free(out); return NULL; }
      a = ny_uri_hex((unsigned char)p[1]); b = ny_uri_hex((unsigned char)p[2]);
      if (a < 0 || b < 0) { free(out); return NULL; }
      if (((a << 4) | b) == 0) { free(out); return NULL; }
      *w++ = (char)((a << 4) | b); p += 3;
    } else { *w++ = *p++; }
  }
  *w = 0;
  for (w = out; *w; ++w) if (*w == '/') *w = '\\';
  return out;
}

static HGLOBAL ny_make_hdrop(const char *uri_list) {
  const char *p = uri_list;
  wchar_t **paths = NULL;
  size_t count = 0, cap = 0, bytes = sizeof(DROPFILES) + sizeof(wchar_t);
  HGLOBAL mem = NULL;
  DROPFILES *drop;
  wchar_t *dst;
  while (*p) {
    const char *end;
    size_t len;
    char *line, *path;
    wchar_t *wide;
    int wn;
    while (*p == '\r' || *p == '\n') ++p;
    if (!*p) break;
    end = p; while (*end && *end != '\r' && *end != '\n') ++end;
    len = (size_t)(end - p);
    if (len && *p != '#') {
      line = (char *)malloc(len + 1);
      if (!line) goto fail;
      memcpy(line, p, len); line[len] = 0;
      path = ny_uri_path(line); free(line);
      if (!path) goto fail;
      wn = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
      if (!wn) { free(path); goto fail; }
      wide = (wchar_t *)malloc((size_t)wn * sizeof(wchar_t));
      if (!wide || !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, wn)) {
        free(path); free(wide); goto fail;
      }
      free(path);
      if (count == cap) {
        size_t next = cap ? cap * 2 : 4;
        wchar_t **grown = (wchar_t **)realloc(paths, next * sizeof(*paths));
        if (!grown) { free(wide); goto fail; }
        paths = grown; cap = next;
      }
      paths[count++] = wide;
      bytes += (size_t)wn * sizeof(wchar_t);
    }
    p = end;
  }
  if (!count) goto fail;
  mem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes);
  if (!mem) goto fail;
  drop = (DROPFILES *)GlobalLock(mem);
  if (!drop) { GlobalFree(mem); mem = NULL; goto fail; }
  drop->pFiles = sizeof(DROPFILES);
  drop->fWide = TRUE;
  dst = (wchar_t *)((BYTE *)drop + sizeof(DROPFILES));
  for (size_t i = 0; i < count; ++i) {
    size_t n = wcslen(paths[i]) + 1;
    memcpy(dst, paths[i], n * sizeof(wchar_t));
    dst += n;
  }
  *dst = 0;
  GlobalUnlock(mem);
fail:
  for (size_t i = 0; i < count; ++i) free(paths[i]);
  free(paths);
  return mem;
}

HRESULT nytrix_ole_file_drag(HWND owner, const char *uri_list, DWORD *effect_out) {
  HRESULT init, hr;
  HGLOBAL files;
  NyDropData *data;
  NyDropSource *source;
  DWORD effect = DROPEFFECT_NONE;
  if (!owner || !uri_list || !effect_out) return E_INVALIDARG;
  *effect_out = DROPEFFECT_NONE;
  files = ny_make_hdrop(uri_list);
  if (!files) return E_INVALIDARG;
  init = OleInitialize(NULL);
  if (FAILED(init)) { GlobalFree(files); return init; }
  data = (NyDropData *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*data));
  source = (NyDropSource *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*source));
  if (!data || !source) {
    if (data) HeapFree(GetProcessHeap(), 0, data);
    if (source) HeapFree(GetProcessHeap(), 0, source);
    GlobalFree(files); OleUninitialize(); return E_OUTOFMEMORY;
  }
  data->iface.lpVtbl = &ny_data_vtbl; data->refs = 1; data->files = files;
  source->iface.lpVtbl = &ny_source_vtbl; source->refs = 1;
  hr = DoDragDrop(&data->iface, &source->iface, DROPEFFECT_COPY, &effect);
  ny_data_release(&data->iface);
  ny_source_release(&source->iface);
  OleUninitialize();
  *effect_out = effect;
  return hr;
}

#endif
