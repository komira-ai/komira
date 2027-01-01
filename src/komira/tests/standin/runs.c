// A stand-in libkomira of ABI 2.0 for komira's test_run_handle, which opens
// it with komira._lib.open_library and runs plans on it with run_plan and
// run_plan_reporting, as komira runs them on libkomira, and for komira's
// test_query_handle, which runs them under an InProcessQuery. It has every call
// komira checks for; the ones the test does not reach refuse (-3).
//
// komira_ctx_new_with_options answers the worker count as the context word,
// so a test picks how komira_plan_stream_run answers by the workers it asks
// for:
//   1  KOMIRA_OK at once with the stream left as the caller wrote it
//      (released), after counting 2 of 2 segments into the run handle;
//   2  counts 0 of 1 segments, holds until the handle is cancelled, then
//      answers -6 with the last error "QUERY_CANCELLED: execute: the
//      stand-in's run was cancelled", code QUERY_CANCELLED, step 5;
//   3  -3 at once with the last error "lower: stand-in refusal", step 4;
//   4  counts 0 of 1 segments, waits until the caller has read the run's
//      progress twice since (or cancelled the handle), raises SIGINT on its
//      own thread (as a Ctrl-C that reaches the process while the call runs)
//      unless it was cancelled, then holds until the handle is cancelled and
//      answers -6;
//   5  counts 1 of 1 segments, waits until the caller has read the run's
//      progress twice since (the second read finds it unchanged), then
//      answers KOMIRA_OK as mode 1 does.
// Modes 4 and 5 move on when the caller reads the progress, not on a clock:
// each read is counted under the handle's lock and wakes the call.
// A run handle is the stand-in's own: a cancel flag and a progress, under a
// lock, so that the thread komira waits on reads it while the run holds. No
// call waits on a clock: a held run waits for its cancel.
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define EXPORT __attribute__((visibility("default")))

typedef struct {
  pthread_mutex_t mu;
  pthread_cond_t changed;
  int cancelled;
  uint64_t done, total;
  int reads;  // the caller's reads of the progress
} Run;

static const char *const CANCELLED = "QUERY_CANCELLED: execute: the stand-in's run was cancelled";
static const char *const REFUSED = "lower: stand-in refusal";

EXPORT int32_t komira_abi_version(void) { return 2000; }

EXPORT void *komira_ctx_new(void) { return NULL; }

EXPORT void *komira_ctx_new_with_options(int64_t workers, int64_t budget) {
  (void)budget;
  return (void *)(intptr_t)workers;
}

EXPORT void komira_ctx_free(void *ctx) { (void)ctx; }

static int32_t two_call(const char *text, uint8_t *buf, uint64_t cap, uint64_t *n) {
  uint64_t len = strlen(text);
  *n = len;
  if (len == 0) return 0;
  if (cap < len) return -4;
  memcpy(buf, text, len);
  return 0;
}

EXPORT int32_t komira_last_error(void *ctx, uint8_t *buf, uint64_t cap, uint64_t *n) {
  intptr_t mode = (intptr_t)ctx;
  return two_call(mode == 2 ? CANCELLED : mode == 3 ? REFUSED : "", buf, cap, n);
}

EXPORT int32_t komira_last_error_code(void *ctx, uint8_t *buf, uint64_t cap, uint64_t *n) {
  return two_call((intptr_t)ctx == 2 ? "QUERY_CANCELLED" : "", buf, cap, n);
}

EXPORT int32_t komira_last_error_step(void *ctx) {
  intptr_t mode = (intptr_t)ctx;
  return mode == 2 ? 5 : mode == 3 ? 4 : 0;
}

EXPORT int32_t komira_credential_add(void *ctx, int32_t kind, const char *name, int32_t *out_id) {
  (void)ctx, (void)kind, (void)name, (void)out_id;
  return -3;
}

EXPORT int32_t komira_credential_set(void *ctx, int32_t id, int32_t field, const uint8_t *value, uint64_t len) {
  (void)ctx, (void)id, (void)field, (void)value, (void)len;
  return -3;
}

EXPORT int32_t komira_credential_seal(void *ctx, int32_t id, int32_t scope) {
  (void)ctx, (void)id, (void)scope;
  return -3;
}

EXPORT int32_t komira_bind_source(void *ctx, const char *name, const uint8_t *src, uint64_t len, int32_t scope) {
  (void)ctx, (void)name, (void)src, (void)len, (void)scope;
  return -3;
}

EXPORT int32_t komira_bound_source(void *ctx, const char *name, uint8_t *buf, uint64_t cap, uint64_t *n) {
  (void)ctx, (void)name, (void)buf, (void)cap, (void)n;
  return -3;
}

EXPORT int32_t komira_parquet_source(void *ctx, const char *path, int32_t hive, uint8_t *buf, uint64_t cap,
                                     uint64_t *n) {
  (void)ctx, (void)path, (void)hive, (void)buf, (void)cap, (void)n;
  return -3;
}

EXPORT int32_t komira_csv_binding(void *ctx, const char *path, uint8_t sep, int32_t header, int32_t all_varchar,
                                  uint8_t *buf, uint64_t cap, uint64_t *n) {
  (void)ctx, (void)path, (void)sep, (void)header, (void)all_varchar, (void)buf, (void)cap, (void)n;
  return -3;
}

EXPORT int32_t komira_json_binding(void *ctx, const char *path, uint8_t *buf, uint64_t cap, uint64_t *n) {
  (void)ctx, (void)path, (void)buf, (void)cap, (void)n;
  return -3;
}

EXPORT int32_t komira_plan_stream(void *ctx, const uint8_t *plan, uint64_t len, void *out) {
  (void)ctx, (void)plan, (void)len, (void)out;
  return -3;
}

EXPORT void *komira_run_new(void) {
  Run *r = calloc(1, sizeof *r);
  if (r == NULL) abort();
  pthread_mutex_init(&r->mu, NULL);
  pthread_cond_init(&r->changed, NULL);
  return r;
}

EXPORT void komira_run_free(void *run) {
  Run *r = run;
  if (r == NULL) return;
  pthread_cond_destroy(&r->changed);
  pthread_mutex_destroy(&r->mu);
  free(r);
}

EXPORT int32_t komira_run_cancel(void *run) {
  Run *r = run;
  if (r == NULL) return -2;
  pthread_mutex_lock(&r->mu);
  r->cancelled = 1;
  pthread_cond_broadcast(&r->changed);
  pthread_mutex_unlock(&r->mu);
  return 0;
}

EXPORT int32_t komira_run_progress(void *run, uint64_t *done, uint64_t *total) {
  Run *r = run;
  if (r == NULL || done == NULL || total == NULL) return -2;
  pthread_mutex_lock(&r->mu);
  *done = r->done;
  *total = r->total;
  r->reads++;
  pthread_cond_broadcast(&r->changed);
  pthread_mutex_unlock(&r->mu);
  return 0;
}

EXPORT int32_t komira_plan_stream_run(void *ctx, const uint8_t *plan, uint64_t len, void *run, void *out) {
  (void)plan, (void)len, (void)out;
  Run *r = run;
  if (r == NULL) return -2;
  intptr_t mode = (intptr_t)ctx;
  if (mode == 1) {
    pthread_mutex_lock(&r->mu);
    r->total += 2;
    r->done += 2;
    pthread_mutex_unlock(&r->mu);
    return 0;
  }
  if (mode == 2) {
    pthread_mutex_lock(&r->mu);
    r->total += 1;
    pthread_cond_broadcast(&r->changed);
    while (!r->cancelled) pthread_cond_wait(&r->changed, &r->mu);
    pthread_mutex_unlock(&r->mu);
    return -6;
  }
  if (mode == 4) {
    pthread_mutex_lock(&r->mu);
    r->total += 1;
    int base = r->reads;
    while (r->reads < base + 2 && !r->cancelled) pthread_cond_wait(&r->changed, &r->mu);
    int cancelled = r->cancelled;
    pthread_mutex_unlock(&r->mu);
    if (!cancelled) raise(SIGINT);
    pthread_mutex_lock(&r->mu);
    while (!r->cancelled) pthread_cond_wait(&r->changed, &r->mu);
    pthread_mutex_unlock(&r->mu);
    return -6;
  }
  if (mode == 5) {
    pthread_mutex_lock(&r->mu);
    r->total += 1;
    r->done += 1;
    int base = r->reads;
    while (r->reads < base + 2) pthread_cond_wait(&r->changed, &r->mu);
    pthread_mutex_unlock(&r->mu);
    return 0;
  }
  return -3;
}
