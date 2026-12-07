// The Node-API addon over libkomira, komira's one shared library with a flat C
// ABI (src/so). It is built by node_addon (BUCK, `komira_addon`) with
// every napi_* symbol left undefined for node to resolve, and it exposes the
// library to JavaScript:
//
//   load(libraryPath)                  open libkomira from `libraryPath`
//   abiVersion()                       the library's komira_abi_version()
//   newSession(threads?, memoryLimit?) a session handle (an external): komira_ctx_new, or
//                                      komira_ctx_new_with_options when either is not 0
//   freeSession(session)               Promise<undefined>: destroy it once the calls made before it finish
//   registerParquet(session, name, path)  Promise<undefined>
//   parquetSchema(session, path)       Promise<Buffer>: the file's schema as komira.plan.v1 WireSchema bytes
//   planRender(session, bytes)         Promise<string>: the text of a serialized plan; the plan is not run
//   sql(session, text)                 Promise of an Arrow result: komira_sql_stream's stream, drained
//   planStream(session, plan)          Promise of an Arrow result: komira_plan_stream's stream, drained
//   planStreamRun(session, plan, signal?, onProgress?)
//                                      the same through komira_plan_stream_run, under a run handle of
//                                      its own that `signal` (an AbortSignal) cancels and whose progress
//                                      `onProgress(done, total)` is given
//   parquetSource(session, path, hive) Promise<Buffer>: komira.plan.v1 WireParquetSource bytes
//   csvBinding(session, path, delimiter, hasHeader, allVarchar)
//                                      Promise<Buffer>: the CSV file's WireScanBinding bytes
//   jsonBinding(session, path)         Promise<Buffer>: the NDJSON file's WireScanBinding bytes
//   sealCredential(session, credential)
//                                      Promise<undefined>: seal `credential` ({ kind, name, fields })
//   addSqlBinding(session, name, source, credential)
//                                      Promise<undefined>: seal `credential` ({ kind, name, fields }, or
//                                      null), then bind `name` to `source`, WireBoundSource bytes
//   sessionStats()                     { created, freed }: contexts made and freed here
//   importArrowStream(capsule), arrowSchema(result), arrowNextBatch(result), arrowClose(result)
//                                      an Arrow C stream drained and described (arrow_import.c)
//
// Why the library is opened with dlopen at `load`, and is not a NEEDED
// dependency with a run path. libkomira is a Mojo shared library: it needs the
// Mojo runtime beside it (lib/), and the build offers it
// as a directory (`libkomira[runnable]`), not as a link input to a C target.
// A NEEDED edge would fix the library's place at build time and make a missing
// or wrong library a loader error before any JavaScript runs. With dlopen the
// host gives the path, the addon checks `komira_abi_version` (major 1) and
// names a missing symbol, and every failure is a JavaScript Error. A call a
// later minor of ABI 1 added (komira_sql_stream in 1.3,
// komira_ctx_new_with_options in 1.4, komira_last_error_code and
// komira_last_error_step in 1.7, komira_plan_stream in 1.8,
// komira_add_sql_binding in 1.10, with the three credential calls of 1.2,
// komira_parquet_source in 1.11, and komira_plan_stream_run in 1.12, with
// the four run handle calls of 1.6 that only it uses) must be there when the
// library's minor includes it, and may be missing from an older library:
// the call of the addon that needs it then throws, naming both versions.
// The library
// is never dlclose'd: the Mojo runtime does not support unloading, and a
// session finalizer may run late.
//
// The session thread. Every call on a session's context runs on one native
// thread that the session owns, started by its first call: the JavaScript
// thread queues the call and gets a Promise, the session thread runs the
// queued calls one at a time in the order they were made, and a thread-safe
// function settles each Promise on the JavaScript thread. So a context is used
// by one thread at a time (the ABI's rule), the event loop never waits on the
// library, and two sessions run at once. The thread-safe function is
// referenced only while a call is pending, so a pending call keeps the event
// loop alive and an idle session does not.
//
// Errors. A call whose status is not zero rejects with an Error with `status`
// (the number), `code` (the KOMIRA_ERR_* name), and, read on the session
// thread right after the call, `lastError` (the last error text, by the
// two-call protocol), `lastErrorCode` (its named code, empty for none) and
// `lastErrorStep` (its KOMIRA_STEP_* number, 0 for none; a library older than
// ABI 1.7 has neither call, so the code is empty and the step 0). Misuse of the addon itself (wrong
// argument types, a freed session, a library not loaded, a path with a NUL
// byte) throws TypeError or Error with `code` and no `status`, synchronously,
// before anything is queued.
//
// addSqlBinding. One queued call: the session thread opens the credential's
// definition (komira_credential_add), sets each field (komira_credential_set),
// seals it in the session scope (komira_credential_seal), then binds the
// source (komira_add_sql_binding), stopping at the first call that fails,
// whose name the rejection carries. The values are copied out of JavaScript
// when the call is made and zeroed on the session thread once the library
// has its own copy; no message holds one.
//
// sql, planStream, planStreamRun. The session thread runs komira_sql_stream,
// komira_plan_stream or komira_plan_stream_run into a zeroed stream and
// drains it there (arrow_drain); the result needs no context, so it reads
// after freeSession. A failed drain rejects with the drain's error.
//
// planStreamRun. Each call makes its own run handle (komira_run_new) on the
// JavaScript thread, and frees it when the call settles, after the session
// thread is done with it. A run handle may be used from two threads at once:
// the JavaScript thread cancels it (komira_run_cancel) and reads its progress
// (komira_run_progress) while the session thread runs the plan under it. The
// signal's abort listener cancels the run; a signal already aborted cancels
// it before the call is queued, so a plan that would run answers -6, and one
// the library refuses before it runs keeps its refusal. With a progress
// callback, a timer reads the progress every PROGRESS_POLL_MS while the call
// is pending, and once more when it settles, and calls the callback with
// (done, total) each time the reading differs from the last one given (the
// first from 0 of 0). A callback that throws cancels the run and is called no
// more; the call then rejects with what it threw, whatever the library
// answered. The listener is removed and the timer cleared when the call
// settles.
//
// Sessions. A session is an N-API external over a heap box that holds the
// context handle and the session thread's queue. `freeSession` refuses new
// calls at once and queues the destruction of the context behind the calls
// already made, so a context is never destroyed under a running call; its
// Promise settles once the context is destroyed. Each pending call holds a
// strong reference to the external, so a session is finalized only when no
// call is pending. The external's finalizer destroys the context if
// freeSession has not, after the session thread is stopped and joined, so a
// context is freed exactly once.
#define NAPI_VERSION 8
#include <node_api.h>

#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "arrow_import.h"

#define KOMIRA_OK 0
#define KOMIRA_ERR_NULL_CTX (-1)
#define KOMIRA_ERR_NULL_ARG (-2)
#define KOMIRA_ERR_ENGINE (-3)
#define KOMIRA_ERR_BUFFER_TOO_SMALL (-4)
#define KOMIRA_ERR_TOO_LARGE (-5)
#define KOMIRA_ERR_CANCELLED (-6)

// The scope a credential is sealed in and a source bound in (ABI 1.2).
#define KOMIRA_BIND_SESSION 1

#define ABI_MAJOR 1

// How often a pending planStreamRun with a progress callback reads the run's
// progress (the Python package's POLL_SECONDS).
#define PROGRESS_POLL_MS 50

// The session thread's stack: the size of a main thread's under the usual
// 8 MiB stack limit, where the calls ran before they moved to this thread.
#define SESSION_STACK_BYTES (8u << 20)

// The library's functions, resolved by `load`. One library per process:
// dlopen of the same file again returns the same handle, so the table is
// process-wide (not per environment) and a worker thread shares it.
typedef struct {
  void *lib;
  char *path;
  int32_t version;  // komira_abi_version(): major * 1000 + minor
  int32_t (*abi_version)(void);
  void *(*ctx_new)(void);
  void *(*ctx_new_with_options)(int64_t, int64_t);  // ABI 1.4; NULL from an older library
  void (*ctx_free)(void *);
  int32_t (*last_error)(void *, uint8_t *, uint64_t, uint64_t *);
  int32_t (*last_error_code)(void *, uint8_t *, uint64_t, uint64_t *);  // ABI 1.7; NULL from an older library
  int32_t (*last_error_step)(void *);  // ABI 1.7; NULL from an older library
  int32_t (*register_parquet)(void *, const char *, const char *);
  int32_t (*parquet_schema)(void *, const char *, uint8_t *, uint64_t, uint64_t *);
  int32_t (*plan_render)(void *, const uint8_t *, uint64_t, uint8_t *, uint64_t, uint64_t *);
  int32_t (*sql_stream)(void *, const char *, struct ArrowArrayStream *);  // ABI 1.3; NULL from an older library
  int32_t (*csv_binding)(void *, const char *, uint8_t, int32_t, int32_t, uint8_t *, uint64_t, uint64_t *);
  int32_t (*json_binding)(void *, const char *, uint8_t *, uint64_t, uint64_t *);
  int32_t (*plan_stream)(void *, const uint8_t *, uint64_t, struct ArrowArrayStream *);  // ABI 1.8; NULL from an older library
  int32_t (*parquet_source)(void *, const char *, int32_t, uint8_t *, uint64_t, uint64_t *);  // ABI 1.11; NULL from an older library
  // ABI 1.6, resolved with komira_plan_stream_run, the one call they serve:
  // required from 1.12, and NULL from an older library.
  void *(*run_new)(void);
  void (*run_free)(void *);
  int32_t (*run_cancel)(void *);
  int32_t (*run_progress)(void *, uint64_t *, uint64_t *);
  int32_t (*plan_stream_run)(void *, const uint8_t *, uint64_t, void *, struct ArrowArrayStream *);  // ABI 1.12; NULL from an older library
  // ABI 1.2, resolved with komira_add_sql_binding, the one call they serve:
  // required from 1.10, and NULL from an older library.
  int32_t (*credential_add)(void *, int32_t, const char *, int32_t *);
  int32_t (*credential_set)(void *, int32_t, int32_t, const uint8_t *, uint64_t);
  int32_t (*credential_seal)(void *, int32_t, int32_t);
  int32_t (*add_sql_binding)(void *, const char *, const uint8_t *, uint64_t, int32_t);  // ABI 1.10; NULL from an older library
} Api;

static Api g_api;
static pthread_mutex_t g_load_lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_bool g_loaded;
static atomic_uint_fast64_t g_created;
static atomic_uint_fast64_t g_freed;

typedef enum {
  OP_REGISTER,
  OP_SCHEMA,
  OP_RENDER,
  OP_FREE,
  OP_SQL,
  OP_BIND,
  OP_PLAN,
  OP_PLAN_RUN,
  OP_SOURCE,
  OP_CSV,
  OP_JSON,
  OP_SEAL,
} Op;

// The run handle of one planStreamRun and what watches it from the
// JavaScript thread: the signal's abort listener and the progress timer.
// Owned by the job and by each native function made for it (their
// finalizers), so a listener or a timer that fires late finds it; `run` is
// NULL once the handle is freed, and they then do nothing.
typedef struct {
  void *run;
  atomic_int owners;
  // JavaScript thread only.
  napi_ref signal;       // the AbortSignal, while the listener is attached
  napi_ref listener;     // the abort listener
  napi_ref on_progress;  // the progress callback
  napi_ref timer;        // the interval that reads the progress
  bool threw;            // the progress callback threw: it is called no more
  napi_ref thrown;       // an object whose `value` is what it threw
  uint64_t done, total;  // the last reading the callback was given
} RunWatch;

// One field of a credential to seal: its KOMIRA_FIELD_* and its value's bytes.
typedef struct {
  int32_t field;
  uint8_t *value;  // zeroed before it is freed
  uint64_t len;
} CredField;

// A further freeSession call made while the free was queued: its Promise
// settles with the free's.
typedef struct Waiter {
  struct Waiter *next;
  napi_deferred deferred;
} Waiter;

// One queued call. The JavaScript thread fills the arguments and owns the
// napi_* fields; the session thread fills the outcome; ownership passes with
// the queue and with the thread-safe function's call.
typedef struct Job {
  struct Job *next;
  Op op;
  char *name;  // OP_REGISTER, OP_BIND
  char *path;  // OP_REGISTER, OP_SCHEMA, OP_SOURCE, OP_CSV, OP_JSON
  // OP_RENDER, OP_PLAN, OP_PLAN_RUN, OP_BIND (the source): a copy of the
  // caller's bytes, never NULL.
  uint8_t *plan;
  uint64_t plan_len;
  char *sql;  // OP_SQL
  int32_t hive;  // OP_SOURCE: the KOMIRA_HIVE_* mode
  uint8_t delimiter;  // OP_CSV
  int32_t has_header, all_varchar;  // OP_CSV
  RunWatch *watch;  // OP_PLAN_RUN
  // OP_BIND, OP_SEAL: the credential to seal (first), when `cred_name` is not NULL.
  char *cred_name;
  int32_t cred_kind;
  CredField *fields;
  uint32_t nfields;
  const char *failed;  // OP_BIND, OP_SEAL: the call that failed, when `status` is not zero
  // The outcome. `code` set: the addon failed (no status), with `message`.
  // Otherwise `status` is the library's; when it is not zero, `last` is the
  // last error's text, `last_code` its named code and `last_step` its step.
  int32_t status;
  const char *code;
  const char *message;
  char *last;
  char *last_code;
  int32_t last_step;
  // OP_SQL, OP_PLAN, OP_PLAN_RUN: the drained stream until it is handed to JavaScript, or, when
  // `drain_failed`, why it could not be drained.
  ArrowResult *result;
  bool drain_failed;
  ArrowDrainError drain;
  uint8_t *out;  // OP_SCHEMA, OP_RENDER, OP_SOURCE, OP_CSV, OP_JSON: the result bytes
  uint64_t out_len;
  // JavaScript thread only.
  napi_deferred deferred;
  napi_ref keep;     // the session's external, kept alive while the call is pending
  Waiter *waiters;   // OP_FREE
} Job;

typedef struct {
  // Shared with the session thread, under `lock`.
  pthread_mutex_t lock;
  pthread_cond_t wake;
  Job *head, *tail;
  bool stop;
  // The context: the session thread's while it runs, the JavaScript thread's
  // before it starts and after it is joined. NULL once freed.
  void *ctx;
  // JavaScript thread only.
  bool closed;    // freeSession was called: new calls are refused
  bool freed;     // komira_ctx_free ran and its Promise settled
  Job *free_job;  // the queued free, until it settles
  bool started;   // the session thread exists (and `tsfn`)
  pthread_t thread;
  napi_threadsafe_function tsfn;  // NULL before the first call and after its finalizer
  uint32_t pending;  // calls queued and not settled
  int owners;  // the external, and the thread-safe function while it exists
} Session;

// Marks the externals this addon makes, so another addon's external is refused.
static const napi_type_tag g_session_tag = {0x6b6f6d6972612e6eULL, 0x6f64652e73657373ULL};

static const char *status_code(int32_t status) {
  switch (status) {
    case KOMIRA_ERR_NULL_CTX: return "KOMIRA_ERR_NULL_CTX";
    case KOMIRA_ERR_NULL_ARG: return "KOMIRA_ERR_NULL_ARG";
    case KOMIRA_ERR_ENGINE: return "KOMIRA_ERR_ENGINE";
    case KOMIRA_ERR_BUFFER_TOO_SMALL: return "KOMIRA_ERR_BUFFER_TOO_SMALL";
    case KOMIRA_ERR_TOO_LARGE: return "KOMIRA_ERR_TOO_LARGE";
    case KOMIRA_ERR_CANCELLED: return "KOMIRA_ERR_CANCELLED";
    default: return "KOMIRA_ERR_UNKNOWN";
  }
}

static napi_value fail(napi_env env, const char *code, const char *message) {
  napi_throw_error(env, code, message);
  return NULL;
}

static napi_value fail_type(napi_env env, const char *code, const char *message) {
  napi_throw_type_error(env, code, message);
  return NULL;
}

typedef int32_t (*TextCall)(void *, uint8_t *, uint64_t, uint64_t *);

// The session's last error text (`read` is komira_last_error) or its code
// (komira_last_error_code), read with the two-call protocol. Returns a
// malloc'd NUL-terminated string (empty when there is none, `read` is NULL
// because the library is older than the call, or it cannot be read), or NULL
// when there is no memory for it; the caller frees it.
static char *read_last_text(TextCall read, void *ctx) {
  if (read == NULL) return calloc(1, 1);
  uint64_t n = 0;
  int32_t rc = read(ctx, NULL, 0, &n);
  if (rc == KOMIRA_OK || n == 0) return calloc(1, 1);
  if (rc != KOMIRA_ERR_BUFFER_TOO_SMALL) return calloc(1, 1);
  char *text = malloc((size_t)n + 1);
  if (text == NULL) return calloc(1, 1);
  uint64_t got = 0;
  if (read(ctx, (uint8_t *)text, n, &got) != KOMIRA_OK || got > n) {
    free(text);
    return calloc(1, 1);
  }
  text[got] = '\0';
  return text;
}

// The Error of a failed call `op`: message, `code`, `status`, `lastError`,
// `lastErrorCode` and `lastErrorStep`. NULL if it cannot be made.
static napi_value status_error(napi_env env, const char *op, int32_t status, const char *last,
                               const char *last_code, int32_t last_step) {
  if (last == NULL) last = "";
  if (last_code == NULL) last_code = "";
  size_t cap = strlen(op) + strlen(last) + 64;
  char *message = malloc(cap);
  if (message == NULL) return NULL;
  if (last[0] != '\0') {
    snprintf(message, cap, "%s failed (status %d): %s", op, (int)status, last);
  } else {
    snprintf(message, cap, "%s failed (status %d)", op, (int)status);
  }
  napi_value code, msg, err, status_v, last_v, last_code_v, last_step_v;
  napi_value out = NULL;
  if (napi_create_string_utf8(env, status_code(status), NAPI_AUTO_LENGTH, &code) == napi_ok &&
      napi_create_string_utf8(env, message, NAPI_AUTO_LENGTH, &msg) == napi_ok &&
      napi_create_error(env, code, msg, &err) == napi_ok &&
      napi_create_int32(env, status, &status_v) == napi_ok &&
      napi_create_string_utf8(env, last, NAPI_AUTO_LENGTH, &last_v) == napi_ok &&
      napi_create_string_utf8(env, last_code, NAPI_AUTO_LENGTH, &last_code_v) == napi_ok &&
      napi_create_int32(env, last_step, &last_step_v) == napi_ok &&
      napi_set_named_property(env, err, "status", status_v) == napi_ok &&
      napi_set_named_property(env, err, "lastError", last_v) == napi_ok &&
      napi_set_named_property(env, err, "lastErrorCode", last_code_v) == napi_ok &&
      napi_set_named_property(env, err, "lastErrorStep", last_step_v) == napi_ok) {
    out = err;
  }
  free(message);
  return out;
}

// An Error with `code` and no `status`. NULL if it cannot be made.
static napi_value code_error(napi_env env, const char *code, const char *message) {
  napi_value code_v, msg, err;
  if (napi_create_string_utf8(env, code, NAPI_AUTO_LENGTH, &code_v) != napi_ok ||
      napi_create_string_utf8(env, message, NAPI_AUTO_LENGTH, &msg) != napi_ok ||
      napi_create_error(env, code_v, msg, &err) != napi_ok) {
    return NULL;
  }
  return err;
}

static int require_loaded(napi_env env) {
  if (!atomic_load(&g_loaded)) {
    fail(env, "KOMIRA_NOT_LOADED", "libkomira is not loaded: call load(path) first");
    return 0;
  }
  return 1;
}

// The arguments of a call, at most `want` of them; throws if fewer are given.
static int get_args(napi_env env, napi_callback_info info, size_t want, napi_value *argv) {
  size_t argc = want;
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok) {
    fail(env, "KOMIRA_NAPI", "cannot read the arguments");
    return 0;
  }
  if (argc < want) {
    fail_type(env, "KOMIRA_ARG", "too few arguments");
    return 0;
  }
  return 1;
}

// A malloc'd NUL-terminated copy of the JavaScript string `v`, or NULL with an
// exception pending. A string with a NUL byte is refused: the C side would
// read a shorter path than the caller wrote.
static char *get_cstring(napi_env env, napi_value v, const char *what) {
  napi_valuetype t;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_string) {
    char msg[96];
    snprintf(msg, sizeof msg, "%s must be a string", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return NULL;
  }
  size_t len = 0;
  if (napi_get_value_string_utf8(env, v, NULL, 0, &len) != napi_ok) {
    fail(env, "KOMIRA_NAPI", "cannot read a string");
    return NULL;
  }
  char *s = malloc(len + 1);
  if (s == NULL) {
    fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    return NULL;
  }
  size_t got = 0;
  if (napi_get_value_string_utf8(env, v, s, len + 1, &got) != napi_ok || got != len) {
    free(s);
    fail(env, "KOMIRA_NAPI", "cannot read a string");
    return NULL;
  }
  if (strlen(s) != len) {
    free(s);
    char msg[96];
    snprintf(msg, sizeof msg, "%s must not contain a NUL byte", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return NULL;
  }
  return s;
}

// The Session behind `v` (freed or not), or NULL with an exception pending.
static Session *get_box(napi_env env, napi_value v) {
  napi_valuetype t;
  bool tagged = false;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_external ||
      napi_check_object_type_tag(env, v, &g_session_tag, &tagged) != napi_ok || !tagged) {
    fail_type(env, "KOMIRA_ARG", "session must be a value returned by newSession()");
    return NULL;
  }
  void *p = NULL;
  if (napi_get_value_external(env, v, &p) != napi_ok || p == NULL) {
    fail(env, "KOMIRA_NAPI", "cannot read a session");
    return NULL;
  }
  return p;
}

// The Session behind `v` that takes calls (freeSession not called on it), or
// NULL with an exception pending.
static Session *get_session(napi_env env, napi_value v) {
  Session *s = get_box(env, v);
  if (s == NULL) return NULL;
  if (s->closed) {
    fail(env, "KOMIRA_SESSION_FREED", "the session was freed");
    return NULL;
  }
  return s;
}

// ---- load, abiVersion -------------------------------------------------------

// The symbol `name`, which ABI 1.`minor` added, of a library of `version`:
// required when the library's minor includes it, else NULL when it is missing.
static int resolve_since(napi_env env, void *lib, int32_t version, int32_t minor, const char *name, void **out) {
  *out = dlsym(lib, name);
  if (*out == NULL && version % 1000 >= minor) {
    char msg[160];
    snprintf(msg, sizeof msg, "libkomira has no symbol %s", name);
    fail(env, "KOMIRA_MISSING_SYMBOL", msg);
    return 0;
  }
  return 1;
}

static int resolve(napi_env env, void *lib, const char *name, void **out) {
  return resolve_since(env, lib, 0, 0, name, out);
}

static napi_value js_load(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  if (!get_args(env, info, 1, argv)) return NULL;
  char *path = get_cstring(env, argv[0], "the library path");
  if (path == NULL) return NULL;
  pthread_mutex_lock(&g_load_lock);
  napi_value result = NULL;
  if (atomic_load(&g_loaded)) {
    // One library per process: a second load of the same path is a no-op, and
    // of another path is refused rather than ignored.
    if (strcmp(path, g_api.path) != 0) {
      fail(env, "KOMIRA_LOADED", "libkomira is already loaded from another path");
    } else if (napi_get_undefined(env, &result) != napi_ok) {
      result = NULL;
    }
    goto done;
  }
  void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) {
    const char *why = dlerror();
    char msg[512];
    snprintf(msg, sizeof msg, "cannot load libkomira: %s", why != NULL ? why : "unknown error");
    fail(env, "KOMIRA_LOAD_FAILED", msg);
    goto done;
  }
  Api api;
  memset(&api, 0, sizeof api);
  api.lib = lib;
  void *fn;
  if (!resolve(env, lib, "komira_abi_version", &fn)) goto closed;
  api.abi_version = (int32_t(*)(void))fn;
  int32_t version = api.abi_version();
  if (version / 1000 != ABI_MAJOR) {
    char msg[160];
    snprintf(msg, sizeof msg, "libkomira has ABI version %d.%d; this addon needs major %d",
             (int)(version / 1000), (int)(version % 1000), ABI_MAJOR);
    fail(env, "KOMIRA_ABI_MISMATCH", msg);
    goto closed;
  }
  api.version = version;
  if (!resolve(env, lib, "komira_ctx_new", &fn)) goto closed;
  api.ctx_new = (void *(*)(void))fn;
  if (!resolve_since(env, lib, version, 4, "komira_ctx_new_with_options", &fn)) goto closed;
  api.ctx_new_with_options = (void *(*)(int64_t, int64_t))fn;
  if (!resolve(env, lib, "komira_ctx_free", &fn)) goto closed;
  api.ctx_free = (void (*)(void *))fn;
  if (!resolve(env, lib, "komira_last_error", &fn)) goto closed;
  api.last_error = (int32_t(*)(void *, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve_since(env, lib, version, 7, "komira_last_error_code", &fn)) goto closed;
  api.last_error_code = (int32_t(*)(void *, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve_since(env, lib, version, 7, "komira_last_error_step", &fn)) goto closed;
  api.last_error_step = (int32_t(*)(void *))fn;
  if (!resolve(env, lib, "komira_register_parquet", &fn)) goto closed;
  api.register_parquet = (int32_t(*)(void *, const char *, const char *))fn;
  if (!resolve(env, lib, "komira_parquet_schema", &fn)) goto closed;
  api.parquet_schema = (int32_t(*)(void *, const char *, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve(env, lib, "komira_plan_render", &fn)) goto closed;
  api.plan_render =
      (int32_t(*)(void *, const uint8_t *, uint64_t, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve_since(env, lib, version, 3, "komira_sql_stream", &fn)) goto closed;
  api.sql_stream = (int32_t(*)(void *, const char *, struct ArrowArrayStream *))fn;
  if (!resolve(env, lib, "komira_csv_binding", &fn)) goto closed;
  api.csv_binding = (int32_t(*)(void *, const char *, uint8_t, int32_t, int32_t, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve(env, lib, "komira_json_binding", &fn)) goto closed;
  api.json_binding = (int32_t(*)(void *, const char *, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve_since(env, lib, version, 8, "komira_plan_stream", &fn)) goto closed;
  api.plan_stream = (int32_t(*)(void *, const uint8_t *, uint64_t, struct ArrowArrayStream *))fn;
  if (!resolve_since(env, lib, version, 10, "komira_credential_add", &fn)) goto closed;
  api.credential_add = (int32_t(*)(void *, int32_t, const char *, int32_t *))fn;
  if (!resolve_since(env, lib, version, 10, "komira_credential_set", &fn)) goto closed;
  api.credential_set = (int32_t(*)(void *, int32_t, int32_t, const uint8_t *, uint64_t))fn;
  if (!resolve_since(env, lib, version, 10, "komira_credential_seal", &fn)) goto closed;
  api.credential_seal = (int32_t(*)(void *, int32_t, int32_t))fn;
  if (!resolve_since(env, lib, version, 10, "komira_add_sql_binding", &fn)) goto closed;
  api.add_sql_binding = (int32_t(*)(void *, const char *, const uint8_t *, uint64_t, int32_t))fn;
  if (!resolve_since(env, lib, version, 11, "komira_parquet_source", &fn)) goto closed;
  api.parquet_source = (int32_t(*)(void *, const char *, int32_t, uint8_t *, uint64_t, uint64_t *))fn;
  if (!resolve_since(env, lib, version, 12, "komira_run_new", &fn)) goto closed;
  api.run_new = (void *(*)(void))fn;
  if (!resolve_since(env, lib, version, 12, "komira_run_free", &fn)) goto closed;
  api.run_free = (void (*)(void *))fn;
  if (!resolve_since(env, lib, version, 12, "komira_run_cancel", &fn)) goto closed;
  api.run_cancel = (int32_t(*)(void *))fn;
  if (!resolve_since(env, lib, version, 12, "komira_run_progress", &fn)) goto closed;
  api.run_progress = (int32_t(*)(void *, uint64_t *, uint64_t *))fn;
  if (!resolve_since(env, lib, version, 12, "komira_plan_stream_run", &fn)) goto closed;
  api.plan_stream_run = (int32_t(*)(void *, const uint8_t *, uint64_t, void *, struct ArrowArrayStream *))fn;
  // A run handle is made only for komira_plan_stream_run: an older library
  // that has some of the four calls and not it uses none of them.
  if (api.plan_stream_run == NULL || api.run_new == NULL || api.run_free == NULL || api.run_cancel == NULL ||
      api.run_progress == NULL) {
    api.plan_stream_run = NULL;
  }
  api.path = path;
  path = NULL;
  g_api = api;
  atomic_store(&g_loaded, true);
  if (napi_get_undefined(env, &result) != napi_ok) result = NULL;
  goto done;
closed:
  // A refused library stays mapped, like an accepted one: komira_abi_version
  // is Mojo code and may have started the runtime, which cannot be unloaded.
done:
  pthread_mutex_unlock(&g_load_lock);
  free(path);
  return result;
}

static napi_value js_abi_version(napi_env env, napi_callback_info info) {
  (void)info;
  if (!require_loaded(env)) return NULL;
  napi_value out;
  if (napi_create_int32(env, g_api.abi_version(), &out) != napi_ok) return NULL;
  return out;
}

// ---- the session thread -----------------------------------------------------

// memset through a volatile pointer, so the compiler cannot drop the store
// as a write to memory about to be freed.
static void *(*volatile g_wipe)(void *, int, size_t) = memset;

// Zeroes and frees the credential's values; the session thread calls it once
// the library has its own copy, and free_job for a call that never ran.
static void wipe_fields(Job *j) {
  for (uint32_t i = 0; i < j->nfields; i++) {
    if (j->fields[i].value != NULL) g_wipe(j->fields[i].value, 0, (size_t)j->fields[i].len);
    free(j->fields[i].value);
  }
  free(j->fields);
  j->fields = NULL;
  j->nfields = 0;
}

// Drops one owner of `w`; the last frees the run handle, if it is not freed
// yet, and `w`. Any thread: the session thread drops the job's while the
// environment is torn down. Its napi_ref fields are deleted by watch_detach
// on the JavaScript thread; one left at teardown goes with the environment.
static void watch_drop(RunWatch *w) {
  if (atomic_fetch_sub(&w->owners, 1) != 1) return;
  if (w->run != NULL) g_api.run_free(w->run);
  free(w);
}

static void free_job(Job *j) {
  if (j->watch != NULL) watch_drop(j->watch);
  free(j->name);
  free(j->path);
  free(j->plan);
  free(j->last);
  free(j->last_code);
  free(j->sql);
  wipe_fields(j);
  free(j->cred_name);
  arrow_drain_error_free(&j->drain);
  arrow_result_free(j->result);
  free(j->out);
  for (Waiter *w = j->waiters; w != NULL;) {
    Waiter *next = w->next;
    free(w);
    w = next;
  }
  free(j);
}

static void free_ctx(Session *s) {
  if (s->ctx != NULL) {
    g_api.ctx_free(s->ctx);
    s->ctx = NULL;
    atomic_fetch_add(&g_freed, 1);
  }
}

static int32_t two_call_step(Session *s, Job *j, uint8_t *buf, uint64_t cap, uint64_t *n) {
  switch (j->op) {
    case OP_SCHEMA:
      return g_api.parquet_schema(s->ctx, j->path, buf, cap, n);
    case OP_SOURCE:
      return g_api.parquet_source(s->ctx, j->path, j->hive, buf, cap, n);
    case OP_CSV:
      return g_api.csv_binding(s->ctx, j->path, j->delimiter, j->has_header, j->all_varchar, buf, cap, n);
    case OP_JSON:
      return g_api.json_binding(s->ctx, j->path, buf, cap, n);
    default:
      return g_api.plan_render(s->ctx, j->plan, j->plan_len, buf, cap, n);
  }
}

// The bytes of a call that follows the two-call protocol: the first call
// (capacity 0) learns the length, the second fills a buffer of exactly that
// size.
static void run_two_call(Session *s, Job *j) {
  uint64_t n = 0;
  int32_t rc = two_call_step(s, j, NULL, 0, &n);
  if (rc != KOMIRA_OK && rc != KOMIRA_ERR_BUFFER_TOO_SMALL) {
    j->status = rc;
    return;
  }
  if (n > 0) {
    j->out = malloc((size_t)n);
    if (j->out == NULL) {
      j->code = "KOMIRA_ERR_NOMEM";
      j->message = "cannot allocate the result";
      return;
    }
    uint64_t got = 0;
    rc = two_call_step(s, j, j->out, n, &got);
    if (rc != KOMIRA_OK) {
      j->status = rc;
      return;
    }
    if (got != n) {
      j->code = "KOMIRA_ERR_LENGTH";
      j->message = "the result changed length between the two calls";
      return;
    }
  }
  j->out_len = n;
}

// komira_sql_stream, komira_plan_stream or komira_plan_stream_run into a
// zeroed stream, which the library writes only on success, then the drain of
// that stream.
static void run_stream(Session *s, Job *j) {
  struct ArrowArrayStream stream;
  memset(&stream, 0, sizeof stream);
  if (j->op == OP_SQL) {
    j->status = g_api.sql_stream(s->ctx, j->sql, &stream);
  } else if (j->op == OP_PLAN) {
    j->status = g_api.plan_stream(s->ctx, j->plan, j->plan_len, &stream);
  } else {
    j->status = g_api.plan_stream_run(s->ctx, j->plan, j->plan_len, j->watch->run, &stream);
  }
  if (j->status != KOMIRA_OK) return;
  j->result = arrow_drain(&stream, &j->drain);
  j->drain_failed = j->result == NULL;
}

// Seals the credential, if any, then binds the source (OP_BIND only): each
// call in turn, stopping at the first that fails, which `failed` names.
static void run_bind(Session *s, Job *j) {
  if (j->cred_name != NULL) {
    int32_t id = 0;
    j->failed = "komira_credential_add";
    j->status = g_api.credential_add(s->ctx, j->cred_kind, j->cred_name, &id);
    for (uint32_t i = 0; j->status == KOMIRA_OK && i < j->nfields; i++) {
      j->failed = "komira_credential_set";
      j->status = g_api.credential_set(s->ctx, id, j->fields[i].field, j->fields[i].value, j->fields[i].len);
    }
    if (j->status == KOMIRA_OK) {
      j->failed = "komira_credential_seal";
      j->status = g_api.credential_seal(s->ctx, id, KOMIRA_BIND_SESSION);
    }
    wipe_fields(j);
    if (j->status != KOMIRA_OK || j->op == OP_SEAL) return;
  }
  j->failed = "komira_add_sql_binding";
  j->status = g_api.add_sql_binding(s->ctx, j->name, j->plan, j->plan_len, KOMIRA_BIND_SESSION);
}

// Runs one call on the session thread and records its outcome in `j`.
static void run_job(Session *s, Job *j) {
  switch (j->op) {
    case OP_REGISTER:
      j->status = g_api.register_parquet(s->ctx, j->name, j->path);
      break;
    case OP_SQL:
    case OP_PLAN:
    case OP_PLAN_RUN:
      run_stream(s, j);
      break;
    case OP_BIND:
    case OP_SEAL:
      run_bind(s, j);
      break;
    case OP_SCHEMA:
    case OP_RENDER:
    case OP_SOURCE:
    case OP_CSV:
    case OP_JSON:
      run_two_call(s, j);
      break;
    case OP_FREE:
      free_ctx(s);
      return;
  }
  if (j->code == NULL && j->status != KOMIRA_OK) {
    j->last = read_last_text(g_api.last_error, s->ctx);
    j->last_code = read_last_text(g_api.last_error_code, s->ctx);
    j->last_step = g_api.last_error_step != NULL ? g_api.last_error_step(s->ctx) : 0;
  }
}

// The session thread: runs the queued calls in order until it is stopped or
// has destroyed the context (nothing is queued after the free).
static void *session_main(void *arg) {
  Session *s = arg;
  pthread_mutex_lock(&s->lock);
  for (;;) {
    while (!s->stop && s->head == NULL) pthread_cond_wait(&s->wake, &s->lock);
    if (s->stop) break;
    Job *j = s->head;
    s->head = j->next;
    if (s->head == NULL) s->tail = NULL;
    j->next = NULL;
    pthread_mutex_unlock(&s->lock);
    run_job(s, j);
    bool last = j->op == OP_FREE;
    // The call fails only while the environment is torn down, when nothing
    // can settle the Promise any more; the job is then this thread's to free.
    if (napi_call_threadsafe_function(s->tsfn, j, napi_tsfn_nonblocking) != napi_ok) free_job(j);
    if (last) return NULL;
    pthread_mutex_lock(&s->lock);
  }
  pthread_mutex_unlock(&s->lock);
  return NULL;
}

static void drop_owner(Session *s) {
  if (--s->owners > 0) return;
  pthread_cond_destroy(&s->wake);
  pthread_mutex_destroy(&s->lock);
  free(s);
}

// Stops the session thread and waits for it: it finishes the call it is
// running, if any, and runs nothing more. Jobs still queued (only when the
// environment is torn down) are freed unrun.
static void stop_thread(Session *s) {
  pthread_mutex_lock(&s->lock);
  s->stop = true;
  pthread_cond_signal(&s->wake);
  pthread_mutex_unlock(&s->lock);
  pthread_join(s->thread, NULL);
  // Joined: no other thread reads `stop`, and a later first call starts afresh.
  s->stop = false;
  s->started = false;
  for (Job *j = s->head; j != NULL;) {
    Job *next = j->next;
    free_job(j);
    j = next;
  }
  s->head = s->tail = NULL;
}

// The thread-safe function's finalizer, on the JavaScript thread: after the
// external's finalizer released it, or when the environment is torn down
// (then possibly while a call runs, which it waits for).
static void finalize_tsfn(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  Session *s = data;
  if (s->started) stop_thread(s);
  free_ctx(s);
  s->tsfn = NULL;
  drop_owner(s);
}

// The Value a settled job resolves with, or the Error it rejects with
// (`*reject`). NULL if neither can be made.
static napi_value outcome(napi_env env, Job *j, bool *reject) {
  // By Op; OP_SEAL's failure always names its call (`failed`).
  static const char *const ops[] = {"komira_register_parquet", "komira_parquet_schema", "komira_plan_render",
                                    "komira_ctx_free",         "komira_sql_stream",     "komira_add_sql_binding",
                                    "komira_plan_stream",      "komira_plan_stream_run", "komira_parquet_source",
                                    "komira_csv_binding",      "komira_json_binding",   "komira_credential_add"};
  napi_value v = NULL;
  *reject = true;
  // What the progress callback threw stands for the call, whatever the library answered.
  if (j->watch != NULL && j->watch->threw) {
    napi_value holder;
    if (j->watch->thrown == NULL || napi_get_reference_value(env, j->watch->thrown, &holder) != napi_ok ||
        napi_get_named_property(env, holder, "value", &v) != napi_ok) {
      return code_error(env, "KOMIRA_NAPI", "cannot keep what the progress callback threw");
    }
    return v;
  }
  if (j->code != NULL) return code_error(env, j->code, j->message);
  if (j->status != KOMIRA_OK) {
    const char *op = j->failed != NULL ? j->failed : ops[j->op];
    return status_error(env, op, j->status, j->last, j->last_code, j->last_step);
  }
  if (j->drain_failed) return arrow_drain_error_value(env, &j->drain);
  *reject = false;
  switch (j->op) {
    case OP_SQL:
    case OP_PLAN:
    case OP_PLAN_RUN:
      // The result is JavaScript's now, made or not (arrow_result_value).
      v = arrow_result_value(env, j->result);
      j->result = NULL;
      break;
    case OP_REGISTER:
    case OP_FREE:
    case OP_BIND:
    case OP_SEAL:
      if (napi_get_undefined(env, &v) != napi_ok) v = NULL;
      break;
    case OP_SCHEMA:
    case OP_SOURCE:
    case OP_CSV:
    case OP_JSON: {
      void *copy = NULL;
      if (napi_create_buffer_copy(env, (size_t)j->out_len, j->out != NULL ? j->out : (void *)"", &copy, &v) !=
          napi_ok) {
        v = NULL;
      }
      break;
    }
    case OP_RENDER:
      if (napi_create_string_utf8(env, j->out != NULL ? (const char *)j->out : "", (size_t)j->out_len, &v) !=
          napi_ok) {
        v = NULL;
      }
      break;
  }
  return v;
}

// ---- the run handle of planStreamRun, on the JavaScript thread ---------------

// Reads the run's progress and, when it differs from the last reading the
// callback was given, calls the callback with (done, total). A callback that
// throws cancels the run and is called no more: what it threw is kept for the
// call's rejection, and cleared from the environment.
static void watch_report(napi_env env, RunWatch *w) {
  if (w->run == NULL || w->on_progress == NULL || w->threw) return;
  uint64_t done = 0, total = 0;
  if (g_api.run_progress(w->run, &done, &total) != KOMIRA_OK) return;
  if (done == w->done && total == w->total) return;
  w->done = done;
  w->total = total;
  napi_value cb, recv, argv[2];
  if (napi_get_reference_value(env, w->on_progress, &cb) != napi_ok || napi_get_undefined(env, &recv) != napi_ok ||
      napi_create_double(env, (double)done, &argv[0]) != napi_ok ||
      napi_create_double(env, (double)total, &argv[1]) != napi_ok) {
    return;
  }
  if (napi_call_function(env, recv, cb, 2, argv, NULL) == napi_ok) return;
  bool pending = false;
  napi_value thrown, holder;
  if (napi_is_exception_pending(env, &pending) != napi_ok || !pending ||
      napi_get_and_clear_last_exception(env, &thrown) != napi_ok) {
    return;
  }
  w->threw = true;
  g_api.run_cancel(w->run);
  // Kept in an object: under Node-API 8 a reference holds only an object, a
  // function or a symbol, and a callback may throw any value. When it cannot
  // be kept, `thrown` stays NULL and the call rejects with KOMIRA_NAPI.
  if (napi_create_object(env, &holder) == napi_ok && napi_set_named_property(env, holder, "value", thrown) == napi_ok) {
    napi_create_reference(env, holder, 1, &w->thrown);
  }
}

// The abort listener: cancels the run, while it has a handle.
static napi_value js_abort(napi_env env, napi_callback_info info) {
  void *data = NULL;
  if (napi_get_cb_info(env, info, NULL, NULL, NULL, &data) == napi_ok && data != NULL) {
    RunWatch *w = data;
    if (w->run != NULL) g_api.run_cancel(w->run);
  }
  return NULL;
}

// The timer's function: reports the progress.
static napi_value js_tick(napi_env env, napi_callback_info info) {
  void *data = NULL;
  if (napi_get_cb_info(env, info, NULL, NULL, NULL, &data) == napi_ok && data != NULL) watch_report(env, data);
  return NULL;
}

// The finalizer of the listener or the timer's function: drops its owner.
static void finalize_watch_fn(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  watch_drop(data);
}

// A native function over `w` that owns it until the function is collected.
// NULL with the error status's exception, if any, pending.
static napi_value watch_fn(napi_env env, RunWatch *w, const char *name, napi_callback cb) {
  napi_value fn;
  if (napi_create_function(env, name, NAPI_AUTO_LENGTH, cb, w, &fn) != napi_ok) return NULL;
  atomic_fetch_add(&w->owners, 1);
  if (napi_add_finalizer(env, fn, w, finalize_watch_fn, NULL, NULL) != napi_ok) {
    atomic_fetch_sub(&w->owners, 1);
    return NULL;
  }
  return fn;
}

// Calls the method `name` of `obj` with `argc` arguments; `*out` (when not
// NULL) is its result. Returns 0 if it cannot be called or throws (the
// exception is then pending).
static int call_method(napi_env env, napi_value obj, const char *name, size_t argc, napi_value *argv, napi_value *out) {
  napi_value fn;
  napi_valuetype t = napi_undefined;
  return napi_get_named_property(env, obj, name, &fn) == napi_ok && napi_typeof(env, fn, &t) == napi_ok &&
         t == napi_function && napi_call_function(env, obj, fn, argc, argv, out) == napi_ok;
}

// Attaches the abort listener to `signal`, which is not aborted. Returns 0
// with an exception pending on failure.
static int watch_signal(napi_env env, RunWatch *w, napi_value signal) {
  napi_value type, listener = watch_fn(env, w, "abort", js_abort);
  if (listener == NULL || napi_create_string_utf8(env, "abort", NAPI_AUTO_LENGTH, &type) != napi_ok) return 0;
  napi_value argv[2] = {type, listener};
  if (!call_method(env, signal, "addEventListener", 2, argv, NULL)) return 0;
  return napi_create_reference(env, signal, 1, &w->signal) == napi_ok &&
         napi_create_reference(env, listener, 1, &w->listener) == napi_ok;
}

// Starts the timer that reports the progress to `on_progress`; the timer
// does not keep the event loop alive (the pending call does). Returns 0 with
// an exception pending on failure.
static int watch_progress(napi_env env, RunWatch *w, napi_value on_progress) {
  if (napi_create_reference(env, on_progress, 1, &w->on_progress) != napi_ok) return 0;
  napi_value global, every, timer, tick = watch_fn(env, w, "progress", js_tick);
  if (tick == NULL || napi_get_global(env, &global) != napi_ok ||
      napi_create_int32(env, PROGRESS_POLL_MS, &every) != napi_ok) {
    return 0;
  }
  napi_value argv[2] = {tick, every};
  if (!call_method(env, global, "setInterval", 2, argv, &timer) ||
      napi_create_reference(env, timer, 1, &w->timer) != napi_ok) {
    return 0;
  }
  napi_valuetype t = napi_undefined;
  napi_value unref;
  if (napi_get_named_property(env, timer, "unref", &unref) == napi_ok && napi_typeof(env, unref, &t) == napi_ok &&
      t == napi_function) {
    return napi_call_function(env, timer, unref, 0, NULL, NULL) == napi_ok;
  }
  return 1;
}

static void delete_ref(napi_env env, napi_ref *r) {
  if (*r == NULL) return;
  napi_delete_reference(env, *r);
  *r = NULL;
}

// Clears the timer and removes the abort listener, so neither fires again
// for this call. Runs with no exception pending, and leaves none.
static void watch_detach(napi_env env, RunWatch *w) {
  napi_value global, timer, signal, listener, type;
  if (w->timer != NULL && napi_get_global(env, &global) == napi_ok &&
      napi_get_reference_value(env, w->timer, &timer) == napi_ok) {
    call_method(env, global, "clearInterval", 1, &timer, NULL);
  }
  if (w->signal != NULL && napi_get_reference_value(env, w->signal, &signal) == napi_ok &&
      napi_get_reference_value(env, w->listener, &listener) == napi_ok &&
      napi_create_string_utf8(env, "abort", NAPI_AUTO_LENGTH, &type) == napi_ok) {
    napi_value argv[2] = {type, listener};
    call_method(env, signal, "removeEventListener", 2, argv, NULL);
  }
  napi_value ignored;
  bool pending = false;
  if (napi_is_exception_pending(env, &pending) == napi_ok && pending) napi_get_and_clear_last_exception(env, &ignored);
  delete_ref(env, &w->timer);
  delete_ref(env, &w->signal);
  delete_ref(env, &w->listener);
}

// When the call settles: the timer and listener gone, the final reading
// reported, and the run handle freed (the session thread is done with it).
static void watch_finish(napi_env env, RunWatch *w) {
  watch_detach(env, w);
  watch_report(env, w);
  delete_ref(env, &w->on_progress);
  g_api.run_free(w->run);
  w->run = NULL;
}

static void resolve_undefined(napi_env env, napi_deferred d) {
  napi_value u;
  if (napi_get_undefined(env, &u) == napi_ok) napi_resolve_deferred(env, d, u);
}

// The thread-safe function's call, on the JavaScript thread: settles the
// Promise of a job the session thread ran. `env` is NULL while the
// environment is torn down: the job is then only freed.
static void settle(napi_env env, napi_value js_cb, void *context, void *data) {
  (void)js_cb;
  Job *j = data;
  if (env == NULL) {
    free_job(j);
    return;
  }
  Session *s = context;
  if (j->watch != NULL) watch_finish(env, j->watch);
  bool reject = false;
  napi_value v = outcome(env, j, &reject);
  if (v == NULL) {
    reject = true;
    v = code_error(env, "KOMIRA_NAPI", "cannot make the result");
  }
  if (v != NULL) {
    if (reject) {
      napi_reject_deferred(env, j->deferred, v);
    } else {
      napi_resolve_deferred(env, j->deferred, v);
    }
  }
  if (j->op == OP_FREE) {
    s->freed = true;
    s->free_job = NULL;
    for (Waiter *w = j->waiters; w != NULL; w = w->next) resolve_undefined(env, w->deferred);
  }
  if (--s->pending == 0) napi_unref_threadsafe_function(env, s->tsfn);
  napi_delete_reference(env, j->keep);
  if (j->watch != NULL) delete_ref(env, &j->watch->thrown);
  free_job(j);
}

// Starts the session thread and its thread-safe function at the session's
// first call. Returns 0 with an exception pending if either cannot be made.
static int ensure_thread(napi_env env, Session *s) {
  if (s->started) return 1;
  pthread_attr_t attr;
  int rc = pthread_attr_init(&attr);
  if (rc == 0) {
    rc = pthread_attr_setstacksize(&attr, SESSION_STACK_BYTES);
    if (rc == 0) rc = pthread_create(&s->thread, &attr, session_main, s);
    pthread_attr_destroy(&attr);
  }
  if (rc != 0) {
    fail(env, "KOMIRA_ERR_THREAD", "cannot start the session thread");
    return 0;
  }
  s->started = true;
  napi_value name;
  napi_threadsafe_function tsfn = NULL;
  if (napi_create_string_utf8(env, "komira session", NAPI_AUTO_LENGTH, &name) != napi_ok ||
      napi_create_threadsafe_function(env, NULL, NULL, name, 0, 1, s, finalize_tsfn, s, settle, &tsfn) !=
          napi_ok) {
    stop_thread(s);
    fail(env, "KOMIRA_NAPI", "cannot make the session's thread-safe function");
    return 0;
  }
  // The thread reads `tsfn` only after it takes a job from the queue, under
  // the lock the job was queued under.
  pthread_mutex_lock(&s->lock);
  s->tsfn = tsfn;
  pthread_mutex_unlock(&s->lock);
  s->owners++;
  // Referenced again while a call is pending (enqueue).
  napi_unref_threadsafe_function(env, tsfn);
  return 1;
}

// Queues `j` on the session behind `ext` and returns its Promise, or NULL with
// an exception pending (`j` is freed either way on failure).
static napi_value enqueue(napi_env env, napi_value ext, Session *s, Job *j) {
  if (!ensure_thread(env, s)) {
    free_job(j);
    return NULL;
  }
  napi_value promise;
  if (napi_create_reference(env, ext, 1, &j->keep) != napi_ok) {
    free_job(j);
    return fail(env, "KOMIRA_NAPI", "cannot hold the session");
  }
  if (napi_create_promise(env, &j->deferred, &promise) != napi_ok) {
    napi_delete_reference(env, j->keep);
    free_job(j);
    return fail(env, "KOMIRA_NAPI", "cannot make a promise");
  }
  if (s->pending++ == 0) napi_ref_threadsafe_function(env, s->tsfn);
  pthread_mutex_lock(&s->lock);
  if (s->tail != NULL) {
    s->tail->next = j;
  } else {
    s->head = j;
  }
  s->tail = j;
  pthread_cond_signal(&s->wake);
  pthread_mutex_unlock(&s->lock);
  return promise;
}

static Job *new_job(napi_env env, Op op) {
  Job *j = calloc(1, sizeof *j);
  if (j == NULL) fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
  if (j != NULL) j->op = op;
  return j;
}

static napi_value resolved(napi_env env) {
  napi_deferred d;
  napi_value promise;
  if (napi_create_promise(env, &d, &promise) != napi_ok) return fail(env, "KOMIRA_NAPI", "cannot make a promise");
  resolve_undefined(env, d);
  return promise;
}

// ---- sessions ---------------------------------------------------------------

// The external's finalizer. No call is pending (each holds the external), so
// the session thread is idle: releasing the thread-safe function lets its
// finalizer stop and join the thread and destroy the context. A session that
// made no call destroys its context here.
static void finalize_session(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  Session *s = data;
  if (s->tsfn != NULL) {
    napi_release_threadsafe_function(s->tsfn, napi_tsfn_release);
  } else {
    free_ctx(s);
  }
  drop_owner(s);
}

// An engine option argument of newSession: undefined is 0 (the engine's own
// value), else an integer number from 0 to 2**53 - 1, the largest a number
// holds exactly. Returns 0 with an exception pending for anything else.
static int get_option(napi_env env, napi_value v, const char *what, int64_t *out) {
  napi_valuetype t = napi_undefined;
  double d = 0;
  if (napi_typeof(env, v, &t) == napi_ok && t == napi_undefined) {
    *out = 0;
    return 1;
  }
  if (t != napi_number || napi_get_value_double(env, v, &d) != napi_ok || !(d >= 0 && d <= 9007199254740991.0) ||
      d != (double)(int64_t)d) {
    char msg[128];
    snprintf(msg, sizeof msg, "%s must be an integer from 0 to 2**53 - 1", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return 0;
  }
  *out = (int64_t)d;
  return 1;
}

// A new context: komira_ctx_new when both options are 0, else
// komira_ctx_new_with_options. NULL with an exception pending on failure.
static void *new_ctx(napi_env env, int64_t workers, int64_t budget) {
  if (workers == 0 && budget == 0) {
    void *ctx = g_api.ctx_new();
    if (ctx == NULL) fail(env, "KOMIRA_ERR_NOMEM", "komira_ctx_new returned NULL");
    return ctx;
  }
  char msg[4096 + 160];  // the library's path and the numbers
  if (g_api.ctx_new_with_options == NULL) {
    snprintf(msg, sizeof msg, "komira_ctx_new_with_options needs libkomira ABI version %d.4; the library at %s is %d.%d",
             ABI_MAJOR, g_api.path, (int)(g_api.version / 1000), (int)(g_api.version % 1000));
    fail(env, "KOMIRA_ABI_TOO_OLD", msg);
    return NULL;
  }
  void *ctx = g_api.ctx_new_with_options(workers, budget);
  if (ctx == NULL) {
    snprintf(msg, sizeof msg, "komira_ctx_new_with_options returned NULL for %lld workers and a budget of %lld bytes",
             (long long)workers, (long long)budget);
    fail(env, "KOMIRA_CTX_REFUSED", msg);
  }
  return ctx;
}

static napi_value js_new_session(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];  // threads and memoryLimit, each optional
  int64_t workers = 0, budget = 0;
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok) return fail(env, "KOMIRA_NAPI", "cannot read the arguments");
  if (!require_loaded(env) || (argc > 0 && !get_option(env, argv[0], "threads", &workers)) ||
      (argc > 1 && !get_option(env, argv[1], "memoryLimit", &budget))) {
    return NULL;
  }
  Session *s = calloc(1, sizeof *s);
  if (s == NULL) return fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
  if (pthread_mutex_init(&s->lock, NULL) != 0) {
    free(s);
    return fail(env, "KOMIRA_ERR_NOMEM", "cannot make the session's lock");
  }
  if (pthread_cond_init(&s->wake, NULL) != 0) {
    pthread_mutex_destroy(&s->lock);
    free(s);
    return fail(env, "KOMIRA_ERR_NOMEM", "cannot make the session's condition");
  }
  s->owners = 1;
  s->ctx = new_ctx(env, workers, budget);
  if (s->ctx == NULL) {
    drop_owner(s);
    return NULL;
  }
  atomic_fetch_add(&g_created, 1);
  napi_value ext = NULL;
  if (napi_create_external(env, s, finalize_session, NULL, &ext) != napi_ok) {
    free_ctx(s);
    drop_owner(s);
    return fail(env, "KOMIRA_NAPI", "cannot make a session");
  }
  // From here the external owns `s` through its finalizer.
  if (napi_type_tag_object(env, ext, &g_session_tag) != napi_ok) {
    return fail(env, "KOMIRA_NAPI", "cannot make a session");
  }
  return ext;
}

// Refuses new calls on the session at once, and returns a Promise that
// settles once the context is destroyed: at once if the session made no call,
// else after every call made before this one.
static napi_value js_free_session(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  if (!get_args(env, info, 1, argv)) return NULL;
  Session *s = get_box(env, argv[0]);
  if (s == NULL) return NULL;
  if (s->freed) return resolved(env);
  if (s->closed) {
    // The free is queued: this Promise settles with it.
    Waiter *w = calloc(1, sizeof *w);
    if (w == NULL) return fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    napi_value promise;
    if (napi_create_promise(env, &w->deferred, &promise) != napi_ok) {
      free(w);
      return fail(env, "KOMIRA_NAPI", "cannot make a promise");
    }
    w->next = s->free_job->waiters;
    s->free_job->waiters = w;
    return promise;
  }
  if (!s->started) {
    // No call was made: no thread uses the context.
    s->closed = true;
    free_ctx(s);
    s->freed = true;
    return resolved(env);
  }
  Job *j = new_job(env, OP_FREE);
  if (j == NULL) return NULL;
  napi_value promise = enqueue(env, argv[0], s, j);
  if (promise == NULL) return NULL;
  s->closed = true;
  s->free_job = j;
  return promise;
}

static napi_value js_session_stats(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value obj, created, freed;
  if (napi_create_object(env, &obj) != napi_ok ||
      napi_create_double(env, (double)atomic_load(&g_created), &created) != napi_ok ||
      napi_create_double(env, (double)atomic_load(&g_freed), &freed) != napi_ok ||
      napi_set_named_property(env, obj, "created", created) != napi_ok ||
      napi_set_named_property(env, obj, "freed", freed) != napi_ok) {
    return fail(env, "KOMIRA_NAPI", "cannot make the stats");
  }
  return obj;
}

// ---- the operations ---------------------------------------------------------

static napi_value js_register_parquet(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  if (!get_args(env, info, 3, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  char *name = get_cstring(env, argv[1], "name");
  if (name == NULL) return NULL;
  char *path = get_cstring(env, argv[2], "path");
  if (path == NULL) {
    free(name);
    return NULL;
  }
  Job *j = new_job(env, OP_REGISTER);
  if (j == NULL) {
    free(name);
    free(path);
    return NULL;
  }
  j->name = name;
  j->path = path;
  return enqueue(env, argv[0], s, j);
}

static napi_value js_parquet_schema(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  char *path = get_cstring(env, argv[1], "path");
  if (path == NULL) return NULL;
  Job *j = new_job(env, OP_SCHEMA);
  if (j == NULL) {
    free(path);
    return NULL;
  }
  j->path = path;
  return enqueue(env, argv[0], s, j);
}

static napi_value js_plan_render(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  bool is_ta = false;
  napi_typedarray_type type;
  size_t length = 0;
  void *data = NULL;
  if (napi_is_typedarray(env, argv[1], &is_ta) != napi_ok || !is_ta ||
      napi_get_typedarray_info(env, argv[1], &type, &length, &data, NULL, NULL) != napi_ok ||
      type != napi_uint8_array) {
    return fail_type(env, "KOMIRA_ARG", "the plan must be a Uint8Array");
  }
  Job *j = new_job(env, OP_RENDER);
  if (j == NULL) return NULL;
  // A copy: the caller may change or drop its array while the call is queued.
  // An empty plan is a one-byte allocation, not NULL: the library refuses a
  // NULL plan as an argument error, but an empty plan is bytes that are not a
  // plan.
  j->plan = malloc(length > 0 ? length : 1);
  if (j->plan == NULL) {
    free_job(j);
    return fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
  }
  if (length > 0) memcpy(j->plan, data, length);
  j->plan_len = (uint64_t)length;
  return enqueue(env, argv[0], s, j);
}

static napi_value js_sql(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.sql_stream == NULL) {
    char msg[4096 + 160];  // the library's path and the versions
    snprintf(msg, sizeof msg, "komira_sql_stream needs libkomira ABI version %d.3; the library at %s is %d.%d",
             ABI_MAJOR, g_api.path, (int)(g_api.version / 1000), (int)(g_api.version % 1000));
    return fail(env, "KOMIRA_ABI_TOO_OLD", msg);
  }
  char *sql = get_cstring(env, argv[1], "the query");
  if (sql == NULL) return NULL;
  Job *j = new_job(env, OP_SQL);
  if (j == NULL) {
    free(sql);
    return NULL;
  }
  j->sql = sql;
  return enqueue(env, argv[0], s, j);
}

// The property `key` of the object `obj`, or NULL with an exception pending.
static napi_value get_property(napi_env env, napi_value obj, const char *key) {
  napi_value v;
  if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
    fail(env, "KOMIRA_NAPI", "cannot read the credential");
    return NULL;
  }
  return v;
}

// An integer number in int32 range (never a fraction, NaN or a wrapped
// value), or 0 with an exception pending.
static int get_int32(napi_env env, napi_value v, const char *what, int32_t *out) {
  napi_valuetype t;
  double d = 0;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_number || napi_get_value_double(env, v, &d) != napi_ok ||
      !(d >= INT32_MIN && d <= INT32_MAX) || d != (double)(int32_t)d) {
    char msg[96];
    snprintf(msg, sizeof msg, "%s must be an integer number", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return 0;
  }
  *out = (int32_t)d;
  return 1;
}

// A malloc'd copy of the UTF-8 bytes of the JavaScript string `v` (NUL bytes
// included, never NULL), its length in `*len`, or NULL with an exception
// pending. The message never quotes the value.
static uint8_t *get_bytes(napi_env env, napi_value v, uint64_t *len) {
  napi_valuetype t;
  size_t n = 0;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_string || napi_get_value_string_utf8(env, v, NULL, 0, &n) != napi_ok) {
    fail_type(env, "KOMIRA_ARG", "a credential value must be a string");
    return NULL;
  }
  uint8_t *b = malloc(n + 1);
  size_t got = 0;
  if (b == NULL) {
    fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    return NULL;
  }
  if (napi_get_value_string_utf8(env, v, (char *)b, n + 1, &got) != napi_ok || got != n) {
    g_wipe(b, 0, n + 1);
    free(b);
    fail(env, "KOMIRA_NAPI", "cannot read a string");
    return NULL;
  }
  *len = (uint64_t)n;
  return b;
}

// Fills the job's credential from `cred`: { kind, name, fields: [[field, value], ...] }.
// Returns 0 with an exception pending.
static int get_credential(napi_env env, napi_value cred, Job *j) {
  napi_value kind, name, fields;
  bool is_array = false;
  uint32_t n = 0;
  if ((kind = get_property(env, cred, "kind")) == NULL || !get_int32(env, kind, "the credential kind", &j->cred_kind) ||
      (name = get_property(env, cred, "name")) == NULL ||
      (j->cred_name = get_cstring(env, name, "the credential name")) == NULL ||
      (fields = get_property(env, cred, "fields")) == NULL) {
    return 0;
  }
  if (napi_is_array(env, fields, &is_array) != napi_ok || !is_array || napi_get_array_length(env, fields, &n) != napi_ok) {
    fail_type(env, "KOMIRA_ARG", "the credential fields must be an array");
    return 0;
  }
  j->fields = calloc(n > 0 ? n : 1, sizeof *j->fields);
  if (j->fields == NULL) {
    fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    return 0;
  }
  for (uint32_t i = 0; i < n; i++) {
    napi_value pair, field, value;
    bool is_pair = false;
    if (napi_get_element(env, fields, i, &pair) != napi_ok || napi_is_array(env, pair, &is_pair) != napi_ok || !is_pair ||
        napi_get_element(env, pair, 0, &field) != napi_ok || napi_get_element(env, pair, 1, &value) != napi_ok) {
      fail_type(env, "KOMIRA_ARG", "a credential field must be a [field, value] pair");
      return 0;
    }
    if (!get_int32(env, field, "a credential field", &j->fields[i].field)) return 0;
    j->fields[i].value = get_bytes(env, value, &j->fields[i].len);
    if (j->fields[i].value == NULL) return 0;
    j->nfields = i + 1;
  }
  return 1;
}

static napi_value js_add_sql_binding(napi_env env, napi_callback_info info) {
  napi_value argv[4];
  if (!get_args(env, info, 4, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.add_sql_binding == NULL) {
    char msg[4096 + 160];  // the library's path and the versions
    snprintf(msg, sizeof msg, "komira_add_sql_binding needs libkomira ABI version %d.10; the library at %s is %d.%d",
             ABI_MAJOR, g_api.path, (int)(g_api.version / 1000), (int)(g_api.version % 1000));
    return fail(env, "KOMIRA_ABI_TOO_OLD", msg);
  }
  bool is_ta = false;
  napi_typedarray_type type;
  size_t length = 0;
  void *data = NULL;
  if (napi_is_typedarray(env, argv[2], &is_ta) != napi_ok || !is_ta ||
      napi_get_typedarray_info(env, argv[2], &type, &length, &data, NULL, NULL) != napi_ok ||
      type != napi_uint8_array) {
    return fail_type(env, "KOMIRA_ARG", "the source must be a Uint8Array");
  }
  napi_valuetype cred_type;
  if (napi_typeof(env, argv[3], &cred_type) != napi_ok || (cred_type != napi_null && cred_type != napi_object)) {
    return fail_type(env, "KOMIRA_ARG", "the credential must be an object or null");
  }
  Job *j = new_job(env, OP_BIND);
  if (j == NULL) return NULL;
  j->name = get_cstring(env, argv[1], "name");
  j->plan = malloc(length > 0 ? length : 1);
  if (j->name == NULL || j->plan == NULL || (cred_type == napi_object && !get_credential(env, argv[3], j))) {
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && !pending) fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    free_job(j);
    return NULL;
  }
  if (length > 0) memcpy(j->plan, data, length);
  j->plan_len = (uint64_t)length;
  return enqueue(env, argv[0], s, j);
}

// ---- the calls of a frame ---------------------------------------------------

// Throws KOMIRA_ABI_TOO_OLD: `call` needs ABI 1.`minor`, and the library is
// older (`detail`, when not empty, says more). Returns NULL.
static napi_value too_old(napi_env env, const char *call, int minor, const char *detail) {
  char msg[4096 + 256];  // the library's path, the versions and the detail
  snprintf(msg, sizeof msg, "%s needs libkomira ABI version %d.%d; the library at %s is %d.%d%s", call, ABI_MAJOR,
           minor, g_api.path, (int)(g_api.version / 1000), (int)(g_api.version % 1000), detail);
  return fail(env, "KOMIRA_ABI_TOO_OLD", msg);
}

// Copies the bytes of the Uint8Array `v` into the job's `plan` (never NULL:
// an empty plan is bytes that are not a plan, not a NULL argument). Returns 0
// with an exception pending.
static int get_plan(napi_env env, napi_value v, Job *j) {
  bool is_ta = false;
  napi_typedarray_type type;
  size_t length = 0;
  void *data = NULL;
  if (napi_is_typedarray(env, v, &is_ta) != napi_ok || !is_ta ||
      napi_get_typedarray_info(env, v, &type, &length, &data, NULL, NULL) != napi_ok || type != napi_uint8_array) {
    fail_type(env, "KOMIRA_ARG", "the plan must be a Uint8Array");
    return 0;
  }
  // A copy: the caller may change or drop its array while the call is queued.
  j->plan = malloc(length > 0 ? length : 1);
  if (j->plan == NULL) {
    fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    return 0;
  }
  if (length > 0) memcpy(j->plan, data, length);
  j->plan_len = (uint64_t)length;
  return 1;
}

static napi_value js_plan_stream(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.plan_stream == NULL) return too_old(env, "komira_plan_stream", 8, "");
  Job *j = new_job(env, OP_PLAN);
  if (j == NULL) return NULL;
  if (!get_plan(env, argv[1], j)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}

// Whether `v` is null or undefined.
static int is_nullish(napi_env env, napi_value v) {
  napi_valuetype t = napi_undefined;
  return napi_typeof(env, v, &t) == napi_ok && (t == napi_null || t == napi_undefined);
}

// Whether `v` is an AbortSignal of this environment.
static int is_abort_signal(napi_env env, napi_value v) {
  napi_value global, ctor;
  bool is = false;
  return napi_get_global(env, &global) == napi_ok && napi_get_named_property(env, global, "AbortSignal", &ctor) == napi_ok &&
         napi_instanceof(env, v, ctor, &is) == napi_ok && is;
}

// Whether the AbortSignal `signal` is aborted; 0 if it cannot be read.
static int is_aborted(napi_env env, napi_value signal) {
  napi_value v;
  bool aborted = false;
  return napi_get_named_property(env, signal, "aborted", &v) == napi_ok && napi_get_value_bool(env, v, &aborted) == napi_ok &&
         aborted;
}

// planStreamRun(session, plan, signal?, onProgress?): every argument is
// checked before the run handle is made, and the listener and the timer are
// in place before the call is queued.
static napi_value js_plan_stream_run(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value argv[4];
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok) return fail(env, "KOMIRA_NAPI", "cannot read the arguments");
  if (argc < 2) return fail_type(env, "KOMIRA_ARG", "too few arguments");
  if (!require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.plan_stream_run == NULL) return too_old(env, "komira_plan_stream_run", 12, "");
  // napi_get_cb_info fills the arguments not given with undefined.
  napi_value signal = argv[2], on_progress = argv[3];
  bool has_signal = !is_nullish(env, signal), has_progress = !is_nullish(env, on_progress);
  napi_valuetype t = napi_undefined;
  Job *j = new_job(env, OP_PLAN_RUN);
  if (j == NULL) return NULL;
  if (!get_plan(env, argv[1], j)) {
    free_job(j);
    return NULL;
  }
  if (has_signal && !is_abort_signal(env, signal)) {
    free_job(j);
    return fail_type(env, "KOMIRA_ARG", "the signal must be an AbortSignal, null or undefined");
  }
  if (has_progress && (napi_typeof(env, on_progress, &t) != napi_ok || t != napi_function)) {
    free_job(j);
    return fail_type(env, "KOMIRA_ARG", "the progress callback must be a function, null or undefined");
  }
  RunWatch *w = calloc(1, sizeof *w);
  if (w == NULL || (w->run = g_api.run_new()) == NULL) {
    free(w);
    free_job(j);
    return fail(env, "KOMIRA_ERR_NOMEM", "komira_run_new returned NULL");
  }
  // The job's owner, and this call's until the call is queued.
  atomic_init(&w->owners, 2);
  j->watch = w;
  int ok = 1;
  if (has_signal && is_aborted(env, signal)) {
    g_api.run_cancel(w->run);
  } else if (has_signal) {
    ok = watch_signal(env, w, signal);
  }
  if (ok && has_progress) ok = watch_progress(env, w, on_progress);
  napi_value promise = ok ? enqueue(env, argv[0], s, j) : NULL;
  if (promise == NULL) {
    // Not queued (enqueue frees the job): the listener and the timer go, and
    // the exception that says why is thrown again.
    napi_value thrown = NULL;
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending) napi_get_and_clear_last_exception(env, &thrown);
    watch_detach(env, w);
    delete_ref(env, &w->on_progress);
    if (!ok) free_job(j);
    watch_drop(w);
    if (thrown != NULL) {
      napi_throw(env, thrown);
    } else {
      fail(env, "KOMIRA_NAPI", "cannot watch the run");
    }
    return NULL;
  }
  watch_drop(w);
  return promise;
}

// A path call of the two-call protocol: the job of `op` with its path, or
// NULL with an exception pending.
static Job *path_job(napi_env env, napi_value v, Op op) {
  char *path = get_cstring(env, v, "path");
  if (path == NULL) return NULL;
  Job *j = new_job(env, op);
  if (j == NULL) {
    free(path);
    return NULL;
  }
  j->path = path;
  return j;
}

static napi_value js_parquet_source(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  if (!get_args(env, info, 3, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.parquet_source == NULL) return too_old(env, "komira_parquet_source", 11, "");
  Job *j = path_job(env, argv[1], OP_SOURCE);
  if (j == NULL) return NULL;
  if (!get_int32(env, argv[2], "the Hive partitioning mode", &j->hive)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}

// A boolean argument as the int32_t the library takes (1 or 0), or 0 with an
// exception pending.
static int get_flag(napi_env env, napi_value v, const char *what, int32_t *out) {
  bool b = false;
  napi_valuetype t = napi_undefined;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_boolean || napi_get_value_bool(env, v, &b) != napi_ok) {
    char msg[96];
    snprintf(msg, sizeof msg, "%s must be a boolean", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return 0;
  }
  *out = b ? 1 : 0;
  return 1;
}

static napi_value js_csv_binding(napi_env env, napi_callback_info info) {
  napi_value argv[5];
  if (!get_args(env, info, 5, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  Job *j = path_job(env, argv[1], OP_CSV);
  if (j == NULL) return NULL;
  int32_t delimiter = -1;
  napi_valuetype t = napi_undefined;
  bool ok = napi_typeof(env, argv[2], &t) == napi_ok && t == napi_number &&
            napi_get_value_int32(env, argv[2], &delimiter) == napi_ok;
  double d = 0;
  // The byte itself: an integer number from 0 to 255, never a fraction or a wrapped value.
  if (!ok || napi_get_value_double(env, argv[2], &d) != napi_ok || d != (double)delimiter || delimiter < 0 || delimiter > 255) {
    free_job(j);
    return fail_type(env, "KOMIRA_ARG", "the delimiter must be an integer from 0 to 255");
  }
  j->delimiter = (uint8_t)delimiter;
  if (!get_flag(env, argv[3], "hasHeader", &j->has_header) || !get_flag(env, argv[4], "allVarchar", &j->all_varchar)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}

static napi_value js_json_binding(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  Job *j = path_job(env, argv[1], OP_JSON);
  if (j == NULL) return NULL;
  return enqueue(env, argv[0], s, j);
}

// sealCredential(session, credential): komira_credential_add, _set for each
// field and _seal in the session scope, as addSqlBinding seals one, with no
// source bound after it.
static napi_value js_seal_credential(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.credential_add == NULL || g_api.credential_set == NULL || g_api.credential_seal == NULL) {
    return too_old(env, "komira_credential_add", 2, " and does not export it");
  }
  napi_valuetype t = napi_undefined;
  if (napi_typeof(env, argv[1], &t) != napi_ok || t != napi_object) {
    return fail_type(env, "KOMIRA_ARG", "the credential must be an object");
  }
  Job *j = new_job(env, OP_SEAL);
  if (j == NULL) return NULL;
  if (!get_credential(env, argv[1], j)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}

// ---- the module -------------------------------------------------------------

static int export_fn(napi_env env, napi_value exports, const char *name, napi_callback fn) {
  napi_value f;
  return napi_create_function(env, name, NAPI_AUTO_LENGTH, fn, NULL, &f) == napi_ok &&
         napi_set_named_property(env, exports, name, f) == napi_ok;
}

NAPI_MODULE_INIT() {
  if (!export_fn(env, exports, "load", js_load) ||
      !export_fn(env, exports, "abiVersion", js_abi_version) ||
      !export_fn(env, exports, "newSession", js_new_session) ||
      !export_fn(env, exports, "freeSession", js_free_session) ||
      !export_fn(env, exports, "registerParquet", js_register_parquet) ||
      !export_fn(env, exports, "parquetSchema", js_parquet_schema) ||
      !export_fn(env, exports, "planRender", js_plan_render) ||
      !export_fn(env, exports, "sql", js_sql) ||
      !export_fn(env, exports, "addSqlBinding", js_add_sql_binding) ||
      !export_fn(env, exports, "planStream", js_plan_stream) ||
      !export_fn(env, exports, "planStreamRun", js_plan_stream_run) ||
      !export_fn(env, exports, "parquetSource", js_parquet_source) ||
      !export_fn(env, exports, "csvBinding", js_csv_binding) ||
      !export_fn(env, exports, "jsonBinding", js_json_binding) ||
      !export_fn(env, exports, "sealCredential", js_seal_credential) ||
      !export_fn(env, exports, "sessionStats", js_session_stats) ||
      !arrow_import_export(env, exports)) {
    napi_throw_error(env, NULL, "komira_addon: cannot export its functions");
    return NULL;
  }
  return exports;
}
