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
//   bindSource(session, name, source, credential)
//                                      Promise<Buffer>: addSqlBinding, then the WireParquetSource bytes
//                                      a scan names what it bound by (komira_bound_source)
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
// komira_parquet_source in 1.11, komira_plan_stream_run in 1.12, with
// the four run handle calls of 1.6 that only it uses, and
// komira_bound_source in 1.15) must be there when the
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
// has its own copy; no message holds one. bindSource is the same call with
// komira_bound_source of the name after it.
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
//
// The files. The addon is one shared library made of these C files, which
// share the types and calls of komira_addon.h, none of them exported:
//
//   komira_addon.c    this text, the library's function table, the helpers
//                     every call uses, load and abiVersion, the sessions, and
//                     the module's exports
//   credentials.c     sealCredential, addSqlBinding and bindSource: a credential copied
//                     out of JavaScript, and its values zeroed
//   plan_calls.c      planStream, and planStreamRun with its run handle's
//                     abort listener and progress timer
//   session_thread.c  the session thread: the queue, the calls run on it, and
//                     the settling of their Promises on the JavaScript thread
//   sources.c         registerParquet, parquetSchema, planRender, sql,
//                     parquetSource, csvBinding and jsonBinding
#include "komira_addon.h"

#include <dlfcn.h>

Api g_api;
static pthread_mutex_t g_load_lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_bool g_loaded;
static atomic_uint_fast64_t g_created;
atomic_uint_fast64_t g_freed;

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

napi_value fail(napi_env env, const char *code, const char *message) {
  napi_throw_error(env, code, message);
  return NULL;
}

napi_value fail_type(napi_env env, const char *code, const char *message) {
  napi_throw_type_error(env, code, message);
  return NULL;
}

// The session's last error text (`read` is komira_last_error) or its code
// (komira_last_error_code), read with the two-call protocol. Returns a
// malloc'd NUL-terminated string (empty when there is none, `read` is NULL
// because the library is older than the call, or it cannot be read), or NULL
// when there is no memory for it; the caller frees it.
char *read_last_text(TextCall read, void *ctx) {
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
napi_value status_error(napi_env env, const char *op, int32_t status, const char *last,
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
napi_value code_error(napi_env env, const char *code, const char *message) {
  napi_value code_v, msg, err;
  if (napi_create_string_utf8(env, code, NAPI_AUTO_LENGTH, &code_v) != napi_ok ||
      napi_create_string_utf8(env, message, NAPI_AUTO_LENGTH, &msg) != napi_ok ||
      napi_create_error(env, code_v, msg, &err) != napi_ok) {
    return NULL;
  }
  return err;
}

int require_loaded(napi_env env) {
  if (!atomic_load(&g_loaded)) {
    fail(env, "KOMIRA_NOT_LOADED", "libkomira is not loaded: call load(path) first");
    return 0;
  }
  return 1;
}

// The arguments of a call, at most `want` of them; throws if fewer are given.
int get_args(napi_env env, napi_callback_info info, size_t want, napi_value *argv) {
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
char *get_cstring(napi_env env, napi_value v, const char *what) {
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
Session *get_session(napi_env env, napi_value v) {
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
  if (!resolve_since(env, lib, version, 15, "komira_bound_source", &fn)) goto closed;
  api.bound_source = (int32_t(*)(void *, const char *, uint8_t *, uint64_t, uint64_t *))fn;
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
      !export_fn(env, exports, "bindSource", js_bind_source) ||
      !export_fn(env, exports, "sealCredential", js_seal_credential) ||
      !export_fn(env, exports, "sessionStats", js_session_stats) ||
      !arrow_import_export(env, exports)) {
    napi_throw_error(env, NULL, "komira_addon: cannot export its functions");
    return NULL;
  }
  return exports;
}
