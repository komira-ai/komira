// The session thread of the Node addon (komira_addon.c says how a session's
// calls run on it): the calls run there, the queue that feeds it, and the
// thread-safe function's call that settles each Promise on the JavaScript
// thread.
#include "komira_addon.h"

// ---- the session thread -----------------------------------------------------

// Drops one owner of `w`; the last frees the run handle, if it is not freed
// yet, and `w`. Any thread: the session thread drops the job's while the
// environment is torn down. Its napi_ref fields are deleted by watch_detach
// on the JavaScript thread; one left at teardown goes with the environment.
void watch_drop(RunWatch *w) {
  if (atomic_fetch_sub(&w->owners, 1) != 1) return;
  if (w->run != NULL) g_api.run_free(w->run);
  free(w);
}

void free_job(Job *j) {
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

void free_ctx(Session *s) {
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
    case OP_BIND_SOURCE:
      return g_api.bound_source(s->ctx, j->name, buf, cap, n);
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

// Seals the credential, if any, then binds the source (not OP_SEAL): each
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
    case OP_BIND_SOURCE:
      run_bind(s, j);
      if (j->status != KOMIRA_OK) break;
      j->failed = "komira_bound_source";
      run_two_call(s, j);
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

void drop_owner(Session *s) {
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
  // By Op; the failure of OP_SEAL and OP_BIND_SOURCE always names its call (`failed`).
  static const char *const ops[] = {"komira_register_parquet", "komira_parquet_schema", "komira_plan_render",
                                    "komira_ctx_free",         "komira_sql_stream",     "komira_add_sql_binding",
                                    "komira_plan_stream",      "komira_plan_stream_run", "komira_parquet_source",
                                    "komira_csv_binding",      "komira_json_binding",   "komira_credential_add",
                                    "komira_bound_source"};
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
    case OP_JSON:
    case OP_BIND_SOURCE: {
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
napi_value enqueue(napi_env env, napi_value ext, Session *s, Job *j) {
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

Job *new_job(napi_env env, Op op) {
  Job *j = calloc(1, sizeof *j);
  if (j == NULL) fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
  if (j != NULL) j->op = op;
  return j;
}

napi_value resolved(napi_env env) {
  napi_deferred d;
  napi_value promise;
  if (napi_create_promise(env, &d, &promise) != napi_ok) return fail(env, "KOMIRA_NAPI", "cannot make a promise");
  resolve_undefined(env, d);
  return promise;
}
