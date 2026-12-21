// Process-wide PDFium coordinator for multiple Flutter engines in one OS
// process (desktop_multi_window and similar).
//
// PDFium and pdfrx's Dart font mapper are process-global, but each Flutter
// engine has its own Dart isolate family and BackgroundWorker. This library
// is loaded once per process; its statics serialize FPDF_* calls and ensure
// FPDF_InitLibrary runs only once.
//
// acquire/release are not thread-owner-affine: Dart may resume an await on a
// different OS thread. Hold the native mutex only for the duration of these
// functions, not across Dart awaits.

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <pthread.h>
#endif
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define PDFRX_GATE_EXPORT __declspec(dllexport)
#else
#define PDFRX_GATE_EXPORT __attribute__((visibility("default")))
#endif

#if defined(_WIN32)
static CRITICAL_SECTION g_mu;
static CONDITION_VARIABLE g_cv;
static INIT_ONCE g_once = INIT_ONCE_STATIC_INIT;
static LONG g_enabled = 0;

static BOOL CALLBACK PdfrxGateInitSync(PINIT_ONCE once, PVOID param, PVOID *context) {
  (void)once;
  (void)param;
  (void)context;
  InitializeCriticalSection(&g_mu);
  InitializeConditionVariable(&g_cv);
  return TRUE;
}

static void pdfrx_gate_sync_init(void) {
  InitOnceExecuteOnce(&g_once, PdfrxGateInitSync, NULL, NULL);
}

static void pdfrx_gate_lock(void) {
  pdfrx_gate_sync_init();
  EnterCriticalSection(&g_mu);
}

static void pdfrx_gate_unlock(void) {
  LeaveCriticalSection(&g_mu);
}

static void pdfrx_gate_wait(void) {
  SleepConditionVariableCS(&g_cv, &g_mu, INFINITE);
}

static void pdfrx_gate_signal(void) {
  WakeConditionVariable(&g_cv);
}

static void pdfrx_gate_set_enabled(void) {
  InterlockedExchange(&g_enabled, 1);
}

static int pdfrx_gate_get_enabled(void) {
  return InterlockedCompareExchange(&g_enabled, 0, 0);
}
#else
static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_cv = PTHREAD_COND_INITIALIZER;
static int g_enabled = 0;

static void pdfrx_gate_lock(void) {
  pthread_mutex_lock(&g_mu);
}

static void pdfrx_gate_unlock(void) {
  pthread_mutex_unlock(&g_mu);
}

static void pdfrx_gate_wait(void) {
  pthread_cond_wait(&g_cv, &g_mu);
}

static void pdfrx_gate_signal(void) {
  pthread_cond_signal(&g_cv);
}

static void pdfrx_gate_set_enabled(void) {
  pdfrx_gate_lock();
  g_enabled = 1;
  pdfrx_gate_unlock();
}

static int pdfrx_gate_get_enabled(void) {
  int enabled;
  pdfrx_gate_lock();
  enabled = g_enabled;
  pdfrx_gate_unlock();
  return enabled;
}
#endif

static int g_busy = 0;
static int g_init_claimed = 0;

PDFRX_GATE_EXPORT void pdfrx_pdfium_gate_enable(void) {
  pdfrx_gate_set_enabled();
}

PDFRX_GATE_EXPORT int pdfrx_pdfium_gate_is_enabled(void) {
  return pdfrx_gate_get_enabled();
}

PDFRX_GATE_EXPORT void pdfrx_pdfium_gate_acquire(void) {
  pdfrx_gate_lock();
#if defined(_WIN32)
  if (InterlockedCompareExchange(&g_enabled, 0, 0) == 0) {
    pdfrx_gate_unlock();
    return;
  }
#else
  if (!g_enabled) {
    pdfrx_gate_unlock();
    return;
  }
#endif
  while (g_busy) {
    pdfrx_gate_wait();
  }
  g_busy = 1;
  pdfrx_gate_unlock();
}

PDFRX_GATE_EXPORT void pdfrx_pdfium_gate_release(void) {
  pdfrx_gate_lock();
#if defined(_WIN32)
  if (InterlockedCompareExchange(&g_enabled, 0, 0) == 0) {
    pdfrx_gate_unlock();
    return;
  }
#else
  if (!g_enabled) {
    pdfrx_gate_unlock();
    return;
  }
#endif
  g_busy = 0;
  pdfrx_gate_signal();
  pdfrx_gate_unlock();
}

// Caller must hold acquire(). First claim in the process wins.
PDFRX_GATE_EXPORT int pdfrx_pdfium_gate_claim_init(void) {
  int first;
  pdfrx_gate_lock();
#if defined(_WIN32)
  if (InterlockedCompareExchange(&g_enabled, 0, 0) == 0) {
    pdfrx_gate_unlock();
    return 1;
  }
#else
  if (!g_enabled) {
    pdfrx_gate_unlock();
    return 1;
  }
#endif
  first = g_init_claimed ? 0 : 1;
  g_init_claimed = 1;
  pdfrx_gate_unlock();
  return first;
}

// ---------------------------------------------------------------------------
// Thread-guarded FPDF_SYSFONTINFO trampoline (fixes #928).
//
// PDFium stores one process-global FPDF_SYSFONTINFO*, while pdfrx's Dart font
// mapper uses NativeCallable.isolateLocal callbacks bound to the background
// worker isolate. Invoking those callbacks from another isolate (e.g. inside
// suspendPdfiumWorkerDuringAction or PdfDocument.useNativeDocumentHandle)
// aborts the Dart VM.
//
// This trampoline routes calls from the active worker thread to the Dart font
// mapper and safely falls back to PDFium's default C++ system font info on all
// other threads. Returned handles are tagged so every lookup and DeleteFont
// dispatches back to the provider that created it.
// ---------------------------------------------------------------------------

typedef struct _PDFRX_FPDF_SYSFONTINFO {
  int version;
  void (*Release)(struct _PDFRX_FPDF_SYSFONTINFO *pThis);
  void (*EnumFonts)(struct _PDFRX_FPDF_SYSFONTINFO *pThis, void *pMapper);
  void *(*MapFont)(struct _PDFRX_FPDF_SYSFONTINFO *pThis,
                   int weight,
                   int bItalic,
                   int charset,
                   int pitch_family,
                   const char *face,
                   int *bExact);
  void *(*GetFont)(struct _PDFRX_FPDF_SYSFONTINFO *pThis, const char *face);
  unsigned long (*GetFontData)(struct _PDFRX_FPDF_SYSFONTINFO *pThis,
                               void *hFont,
                               unsigned int table,
                               unsigned char *buffer,
                               unsigned long buf_size);
  unsigned long (*GetFaceName)(struct _PDFRX_FPDF_SYSFONTINFO *pThis,
                               void *hFont,
                               char *buffer,
                               unsigned long buf_size);
  int (*GetFontCharset)(struct _PDFRX_FPDF_SYSFONTINFO *pThis, void *hFont);
  void (*DeleteFont)(struct _PDFRX_FPDF_SYSFONTINFO *pThis, void *hFont);
} PDFRX_FPDF_SYSFONTINFO;

typedef struct {
  int is_dart;
  void *inner;
} PdfrxFontHandle;

typedef struct PdfrxDeferredDeleteNode {
  void *inner;
  struct PdfrxDeferredDeleteNode *next;
} PdfrxDeferredDeleteNode;

static PDFRX_FPDF_SYSFONTINFO g_font_trampoline;
static PDFRX_FPDF_SYSFONTINFO *g_dart_font_info = NULL;
static PDFRX_FPDF_SYSFONTINFO *g_fallback_font_info = NULL;
static PdfrxDeferredDeleteNode *g_deferred_deletes = NULL;
static int g_worker_depth = 0;
static int g_has_worker_thread = 0;

#if defined(_WIN32)
static DWORD g_worker_thread_id = 0;
static int pdfrx_is_current_thread_worker_locked(void) {
  return g_has_worker_thread && g_worker_thread_id == GetCurrentThreadId();
}
#else
static pthread_t g_worker_thread_id;
static int pdfrx_is_current_thread_worker_locked(void) {
  return g_has_worker_thread && pthread_equal(g_worker_thread_id, pthread_self());
}
#endif

static int pdfrx_is_on_worker_thread(void) {
  int on_worker;
  pdfrx_gate_lock();
  on_worker = pdfrx_is_current_thread_worker_locked();
  pdfrx_gate_unlock();
  return on_worker;
}

static void pdfrx_drain_deferred_deletes_on_worker(void) {
  PdfrxDeferredDeleteNode *list = NULL;
  PDFRX_FPDF_SYSFONTINFO *dart_info = NULL;

  pdfrx_gate_lock();
  if (pdfrx_is_current_thread_worker_locked()) {
    list = g_deferred_deletes;
    g_deferred_deletes = NULL;
    dart_info = g_dart_font_info;
  }
  pdfrx_gate_unlock();

  while (list != NULL) {
    PdfrxDeferredDeleteNode *next = list->next;
    if (dart_info != NULL && dart_info->DeleteFont != NULL) {
      dart_info->DeleteFont(dart_info, list->inner);
    }
    free(list);
    list = next;
  }
}

static void *pdfrx_wrap_font_handle(int is_dart, void *inner) {
  PdfrxFontHandle *handle;
  if (inner == NULL) {
    return NULL;
  }
  handle = (PdfrxFontHandle *)malloc(sizeof(PdfrxFontHandle));
  if (handle == NULL) {
    if (is_dart && g_dart_font_info != NULL && g_dart_font_info->DeleteFont != NULL) {
      g_dart_font_info->DeleteFont(g_dart_font_info, inner);
    } else if (!is_dart && g_fallback_font_info != NULL && g_fallback_font_info->DeleteFont != NULL) {
      g_fallback_font_info->DeleteFont(g_fallback_font_info, inner);
    }
    return NULL;
  }
  handle->is_dart = is_dart;
  handle->inner = inner;
  return handle;
}

static void pdfrx_trampoline_release(PDFRX_FPDF_SYSFONTINFO *pThis) {
  (void)pThis;
  // Lifetime of g_font_trampoline, g_dart_font_info, and g_fallback_font_info
  // is managed explicitly by pdfrx_font_trampoline_uninstall().
}

static void pdfrx_trampoline_enum_fonts(PDFRX_FPDF_SYSFONTINFO *pThis, void *pMapper) {
  PDFRX_FPDF_SYSFONTINFO *fallback;
  (void)pThis;
  pdfrx_gate_lock();
  fallback = g_fallback_font_info;
  pdfrx_gate_unlock();
  if (fallback != NULL && fallback->EnumFonts != NULL) {
    fallback->EnumFonts(fallback, pMapper);
  }
}

static void *pdfrx_trampoline_map_font(PDFRX_FPDF_SYSFONTINFO *pThis,
                                       int weight,
                                       int bItalic,
                                       int charset,
                                       int pitch_family,
                                       const char *face,
                                       int *bExact) {
  int on_worker;
  PDFRX_FPDF_SYSFONTINFO *dart_info;
  PDFRX_FPDF_SYSFONTINFO *fallback;
  (void)pThis;

  pdfrx_gate_lock();
  on_worker = pdfrx_is_current_thread_worker_locked();
  dart_info = g_dart_font_info;
  fallback = g_fallback_font_info;
  pdfrx_gate_unlock();

  if (on_worker) {
    pdfrx_drain_deferred_deletes_on_worker();
    if (dart_info != NULL && dart_info->MapFont != NULL) {
      void *inner = dart_info->MapFont(dart_info, weight, bItalic, charset, pitch_family, face, bExact);
      return pdfrx_wrap_font_handle(1, inner);
    }
    return NULL;
  }

  if (fallback != NULL && fallback->MapFont != NULL) {
    void *inner = fallback->MapFont(fallback, weight, bItalic, charset, pitch_family, face, bExact);
    return pdfrx_wrap_font_handle(0, inner);
  }
  return NULL;
}

static void *pdfrx_trampoline_get_font(PDFRX_FPDF_SYSFONTINFO *pThis, const char *face) {
  int on_worker;
  PDFRX_FPDF_SYSFONTINFO *dart_info;
  PDFRX_FPDF_SYSFONTINFO *fallback;
  (void)pThis;

  pdfrx_gate_lock();
  on_worker = pdfrx_is_current_thread_worker_locked();
  dart_info = g_dart_font_info;
  fallback = g_fallback_font_info;
  pdfrx_gate_unlock();

  if (on_worker) {
    pdfrx_drain_deferred_deletes_on_worker();
    if (dart_info != NULL && dart_info->GetFont != NULL) {
      void *inner = dart_info->GetFont(dart_info, face);
      return pdfrx_wrap_font_handle(1, inner);
    }
    return NULL;
  }

  if (fallback != NULL && fallback->GetFont != NULL) {
    void *inner = fallback->GetFont(fallback, face);
    return pdfrx_wrap_font_handle(0, inner);
  }
  return NULL;
}

static unsigned long pdfrx_trampoline_get_font_data(PDFRX_FPDF_SYSFONTINFO *pThis,
                                                    void *hFont,
                                                    unsigned int table,
                                                    unsigned char *buffer,
                                                    unsigned long buf_size) {
  PdfrxFontHandle *handle = (PdfrxFontHandle *)hFont;
  (void)pThis;
  if (handle == NULL) {
    return 0;
  }
  if (handle->is_dart) {
    if (pdfrx_is_on_worker_thread() && g_dart_font_info != NULL && g_dart_font_info->GetFontData != NULL) {
      return g_dart_font_info->GetFontData(g_dart_font_info, handle->inner, table, buffer, buf_size);
    }
    return 0;
  }
  if (g_fallback_font_info != NULL && g_fallback_font_info->GetFontData != NULL) {
    return g_fallback_font_info->GetFontData(g_fallback_font_info, handle->inner, table, buffer, buf_size);
  }
  return 0;
}

static unsigned long pdfrx_trampoline_get_face_name(PDFRX_FPDF_SYSFONTINFO *pThis,
                                                    void *hFont,
                                                    char *buffer,
                                                    unsigned long buf_size) {
  PdfrxFontHandle *handle = (PdfrxFontHandle *)hFont;
  (void)pThis;
  if (handle == NULL) {
    return 0;
  }
  if (handle->is_dart) {
    if (pdfrx_is_on_worker_thread() && g_dart_font_info != NULL && g_dart_font_info->GetFaceName != NULL) {
      return g_dart_font_info->GetFaceName(g_dart_font_info, handle->inner, buffer, buf_size);
    }
    return 0;
  }
  if (g_fallback_font_info != NULL && g_fallback_font_info->GetFaceName != NULL) {
    return g_fallback_font_info->GetFaceName(g_fallback_font_info, handle->inner, buffer, buf_size);
  }
  return 0;
}

static int pdfrx_trampoline_get_font_charset(PDFRX_FPDF_SYSFONTINFO *pThis, void *hFont) {
  PdfrxFontHandle *handle = (PdfrxFontHandle *)hFont;
  (void)pThis;
  if (handle == NULL) {
    return 1; // FXFONT_DEFAULT_CHARSET
  }
  if (handle->is_dart) {
    if (pdfrx_is_on_worker_thread() && g_dart_font_info != NULL && g_dart_font_info->GetFontCharset != NULL) {
      return g_dart_font_info->GetFontCharset(g_dart_font_info, handle->inner);
    }
    return 1;
  }
  if (g_fallback_font_info != NULL && g_fallback_font_info->GetFontCharset != NULL) {
    return g_fallback_font_info->GetFontCharset(g_fallback_font_info, handle->inner);
  }
  return 1;
}

static void pdfrx_trampoline_delete_font(PDFRX_FPDF_SYSFONTINFO *pThis, void *hFont) {
  PdfrxFontHandle *handle = (PdfrxFontHandle *)hFont;
  int is_dart;
  void *inner;
  (void)pThis;
  if (handle == NULL) {
    return;
  }
  is_dart = handle->is_dart;
  inner = handle->inner;
  free(handle);

  if (is_dart) {
    if (pdfrx_is_on_worker_thread() && g_dart_font_info != NULL && g_dart_font_info->DeleteFont != NULL) {
      g_dart_font_info->DeleteFont(g_dart_font_info, inner);
    } else {
      PdfrxDeferredDeleteNode *node = (PdfrxDeferredDeleteNode *)malloc(sizeof(PdfrxDeferredDeleteNode));
      if (node != NULL) {
        node->inner = inner;
        pdfrx_gate_lock();
        node->next = g_deferred_deletes;
        g_deferred_deletes = node;
        pdfrx_gate_unlock();
      }
    }
    return;
  }

  if (g_fallback_font_info != NULL && g_fallback_font_info->DeleteFont != NULL) {
    g_fallback_font_info->DeleteFont(g_fallback_font_info, inner);
  }
}

PDFRX_GATE_EXPORT void *pdfrx_font_trampoline_install(void *dart_font_info, void *fallback_font_info) {
  PDFRX_FPDF_SYSFONTINFO *dart_info = (PDFRX_FPDF_SYSFONTINFO *)dart_font_info;
  PDFRX_FPDF_SYSFONTINFO *fallback = (PDFRX_FPDF_SYSFONTINFO *)fallback_font_info;

  pdfrx_gate_lock();
  g_dart_font_info = dart_info;
  g_fallback_font_info = fallback;
  memset(&g_font_trampoline, 0, sizeof(g_font_trampoline));
  // Use version 1 when a fallback with EnumFonts exists so POSIX/macOS/Android
  // default mappers can populate PDFium's face table for non-worker lookups.
  g_font_trampoline.version = (fallback != NULL && fallback->EnumFonts != NULL) ? 1 : 2;
  g_font_trampoline.Release = pdfrx_trampoline_release;
  g_font_trampoline.EnumFonts = pdfrx_trampoline_enum_fonts;
  g_font_trampoline.MapFont = pdfrx_trampoline_map_font;
  g_font_trampoline.GetFont = pdfrx_trampoline_get_font;
  g_font_trampoline.GetFontData = pdfrx_trampoline_get_font_data;
  g_font_trampoline.GetFaceName = pdfrx_trampoline_get_face_name;
  g_font_trampoline.GetFontCharset = pdfrx_trampoline_get_font_charset;
  g_font_trampoline.DeleteFont = pdfrx_trampoline_delete_font;
  pdfrx_gate_unlock();

  return &g_font_trampoline;
}

PDFRX_GATE_EXPORT void pdfrx_font_trampoline_uninstall(void) {
  PdfrxDeferredDeleteNode *list;
  pdfrx_drain_deferred_deletes_on_worker();
  pdfrx_gate_lock();
  list = g_deferred_deletes;
  g_deferred_deletes = NULL;
  g_dart_font_info = NULL;
  g_fallback_font_info = NULL;
  pdfrx_gate_unlock();
  while (list != NULL) {
    PdfrxDeferredDeleteNode *next = list->next;
    free(list);
    list = next;
  }
}

PDFRX_GATE_EXPORT void pdfrx_font_trampoline_enter_worker(void) {
  pdfrx_gate_lock();
  if (g_worker_depth == 0) {
#if defined(_WIN32)
    g_worker_thread_id = GetCurrentThreadId();
#else
    g_worker_thread_id = pthread_self();
#endif
    g_has_worker_thread = 1;
  }
  g_worker_depth++;
  pdfrx_gate_unlock();
  pdfrx_drain_deferred_deletes_on_worker();
}

PDFRX_GATE_EXPORT void pdfrx_font_trampoline_leave_worker(void) {
  pdfrx_drain_deferred_deletes_on_worker();
  pdfrx_gate_lock();
  if (g_worker_depth > 0) {
    g_worker_depth--;
    if (g_worker_depth == 0) {
      g_has_worker_thread = 0;
    }
  }
  pdfrx_gate_unlock();
}
