// The types and calls the C files of the Node addon share (komira_addon.c
// says what the addon is and which file holds what). Nothing declared here
// is exported from the addon: it is built with hidden visibility, and only
// the module's registration is.
#ifndef KOMIRA_NODE_KOMIRA_ADDON_H
#define KOMIRA_NODE_KOMIRA_ADDON_H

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
  int32_t (*bound_source)(void *, const char *, uint8_t *, uint64_t, uint64_t *);  // ABI 1.15; NULL from an older library
} Api;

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
  OP_BIND_SOURCE,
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
  char *name;  // OP_REGISTER, OP_BIND, OP_BIND_SOURCE
  char *path;  // OP_REGISTER, OP_SCHEMA, OP_SOURCE, OP_CSV, OP_JSON
  // OP_RENDER, OP_PLAN, OP_PLAN_RUN, OP_BIND and OP_BIND_SOURCE (the
  // source): a copy of the caller's bytes, never NULL.
  uint8_t *plan;
  uint64_t plan_len;
  char *sql;  // OP_SQL
  int32_t hive;  // OP_SOURCE: the KOMIRA_HIVE_* mode
  uint8_t delimiter;  // OP_CSV
  int32_t has_header, all_varchar;  // OP_CSV
  RunWatch *watch;  // OP_PLAN_RUN
  // OP_BIND, OP_BIND_SOURCE, OP_SEAL: the credential to seal (first), when `cred_name` is not NULL.
  char *cred_name;
  int32_t cred_kind;
  CredField *fields;
  uint32_t nfields;
  const char *failed;  // OP_BIND, OP_BIND_SOURCE, OP_SEAL: the call that failed, when `status` is not zero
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
  uint8_t *out;  // OP_SCHEMA, OP_RENDER, OP_SOURCE, OP_CSV, OP_JSON, OP_BIND_SOURCE: the result bytes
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

// ---- komira_addon.c ---------------------------------------------------------

typedef int32_t (*TextCall)(void *, uint8_t *, uint64_t, uint64_t *);

extern Api g_api;
extern atomic_uint_fast64_t g_freed;

napi_value fail(napi_env env, const char *code, const char *message);
napi_value fail_type(napi_env env, const char *code, const char *message);
char *read_last_text(TextCall read, void *ctx);
napi_value status_error(napi_env env, const char *op, int32_t status, const char *last, const char *last_code,
                        int32_t last_step);
napi_value code_error(napi_env env, const char *code, const char *message);
int require_loaded(napi_env env);
int get_args(napi_env env, napi_callback_info info, size_t want, napi_value *argv);
char *get_cstring(napi_env env, napi_value v, const char *what);
Session *get_session(napi_env env, napi_value v);

// ---- session_thread.c -------------------------------------------------------

void watch_drop(RunWatch *w);
void free_job(Job *j);
void free_ctx(Session *s);
void drop_owner(Session *s);
napi_value enqueue(napi_env env, napi_value ext, Session *s, Job *j);
Job *new_job(napi_env env, Op op);
napi_value resolved(napi_env env);

// ---- plan_calls.c -----------------------------------------------------------

void delete_ref(napi_env env, napi_ref *r);
void watch_finish(napi_env env, RunWatch *w);
napi_value too_old(napi_env env, const char *call, int minor, const char *detail);
napi_value js_plan_stream(napi_env env, napi_callback_info info);
napi_value js_plan_stream_run(napi_env env, napi_callback_info info);

// ---- sources.c --------------------------------------------------------------

int get_int32(napi_env env, napi_value v, const char *what, int32_t *out);
napi_value js_register_parquet(napi_env env, napi_callback_info info);
napi_value js_parquet_schema(napi_env env, napi_callback_info info);
napi_value js_plan_render(napi_env env, napi_callback_info info);
napi_value js_sql(napi_env env, napi_callback_info info);
napi_value js_parquet_source(napi_env env, napi_callback_info info);
napi_value js_csv_binding(napi_env env, napi_callback_info info);
napi_value js_json_binding(napi_env env, napi_callback_info info);

// ---- credentials.c ----------------------------------------------------------

void wipe_fields(Job *j);
napi_value js_add_sql_binding(napi_env env, napi_callback_info info);
napi_value js_bind_source(napi_env env, napi_callback_info info);
napi_value js_seal_credential(napi_env env, napi_callback_info info);

#endif  // KOMIRA_NODE_KOMIRA_ADDON_H
