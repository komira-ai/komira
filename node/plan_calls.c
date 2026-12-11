// planStream and planStreamRun of the Node addon (komira_addon.c), and the
// run handle of planStreamRun on the JavaScript thread: the signal's abort
// listener that cancels the run and the timer that reports its progress.
#include "komira_addon.h"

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

void delete_ref(napi_env env, napi_ref *r) {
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
void watch_finish(napi_env env, RunWatch *w) {
  watch_detach(env, w);
  watch_report(env, w);
  delete_ref(env, &w->on_progress);
  g_api.run_free(w->run);
  w->run = NULL;
}

// ---- the calls of a frame ---------------------------------------------------

// Throws KOMIRA_ABI_TOO_OLD: `call` needs ABI 1.`minor`, and the library is
// older (`detail`, when not empty, says more). Returns NULL.
napi_value too_old(napi_env env, const char *call, int minor, const char *detail) {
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

napi_value js_plan_stream(napi_env env, napi_callback_info info) {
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
napi_value js_plan_stream_run(napi_env env, napi_callback_info info) {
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
