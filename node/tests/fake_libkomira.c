// A stand-in for libkomira that reports an ABI version and defines every
// function the Node addon resolves from a library of ABI 2, each doing
// nothing. The tests load it to reach the addon's refusals: a library of
// another major version (FAKE_VERSION) and a library without a symbol
// (FAKE_OMIT_PLAN_RENDER, FAKE_OMIT_CSV_BINDING, FAKE_OMIT_JSON_BINDING,
// FAKE_OMIT_CTX_NEW_WITH_OPTIONS, FAKE_OMIT_LAST_ERROR_CODE). With
// FAKE_RECORD_CAPACITY its two result calls write
// the capacity they were given and the length they reported into the result.
// With FAKE_SCHEMA_STATUS komira_parquet_schema fails with that status, and
// with FAKE_LAST_ERROR (a string literal) the context's last error is that
// text, read with the two-call protocol; without it the last error is empty.
// With FAKE_ECHO_SCHEMA komira_parquet_schema fails with -3, and its last
// error is the `path` as the call received it, so a test reads back what
// reached the library.
//
// - Each context komira_ctx_new_with_options makes holds the text of the call
//   that made it, `komira_ctx_new_with_options(<workers>, <budget>)`, and
//   komira_ctx_new's holds `komira_ctx_new()`. A worker count of 3 is one the
//   stand-in's engine cannot start with: the call returns NULL.
// - komira_last_error_code and komira_last_error_step answer the code and
//   step the last refusal set.
// - komira_plan_stream refuses every plan with -3.
// - The calls of a frame the tests of this stand-in never make
//   (komira_parquet_source, the credential calls, the run handle calls,
//   komira_bind_source and komira_bound_source) answer no bytes, and
//   komira_plan_stream_run refuses with -3 and the last error
//   `stand-in: komira_plan_stream_run refuses every plan`.
// With FAKE_SCRIPTED komira_parquet_schema answers by the last component of its
// `path` (the text after its last "/"), its `name`:
//   "refuse <status> <step> [<code>]"  fails with that status, step number
//       and code, and the last error `stand-in refusal status <status> step
//       <step> code <code>`;
//   "ctx"  fails with -3, no code and no step, and the context's text as the
//       last error: how the session's context was made;
//   any other name succeeds and clears the last error.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef FAKE_VERSION
#define FAKE_VERSION 2000
#endif
#ifndef FAKE_SCHEMA_STATUS
#define FAKE_SCHEMA_STATUS 0
#endif
#ifndef FAKE_LAST_ERROR
#define FAKE_LAST_ERROR ""
#endif

#define EXPORT __attribute__((visibility("default")))

EXPORT int32_t komira_abi_version(void) { return FAKE_VERSION; }
EXPORT int32_t komira_plan_stream(void *ctx, const uint8_t *p, uint64_t len, void *out) {
  (void)ctx; (void)p; (void)len; (void)out;
  return -3;
}
// The calls of a frame that no test of this stand-in reaches answer no bytes;
// komira_plan_stream_run, which a collect reaches once the schema is read,
// refuses every plan (below).
EXPORT void *komira_run_new(void) { return malloc(1); }
EXPORT void komira_run_free(void *run) { free(run); }
EXPORT int32_t komira_run_cancel(void *run) {
  (void)run;
  return 0;
}
EXPORT int32_t komira_run_progress(void *run, uint64_t *done, uint64_t *total) {
  (void)run;
  *done = 0;
  *total = 0;
  return 0;
}
EXPORT int32_t komira_parquet_source(void *ctx, const char *path, int32_t hive, uint8_t *b, uint64_t cap,
                                     uint64_t *n) {
  (void)ctx; (void)path; (void)hive; (void)b; (void)cap;
  *n = 0;
  return 0;
}
EXPORT int32_t komira_credential_add(void *ctx, int32_t kind, const char *name, int32_t *out_id) {
  (void)ctx; (void)kind; (void)name;
  *out_id = 1;
  return 0;
}
EXPORT int32_t komira_credential_set(void *ctx, int32_t id, int32_t field, const uint8_t *value, uint64_t len) {
  (void)ctx; (void)id; (void)field; (void)value; (void)len;
  return 0;
}
EXPORT int32_t komira_credential_seal(void *ctx, int32_t id, int32_t scope) {
  (void)ctx; (void)id; (void)scope;
  return 0;
}
EXPORT int32_t komira_bind_source(void *ctx, const char *name, const uint8_t *src, uint64_t len, int32_t scope) {
  (void)ctx; (void)name; (void)src; (void)len; (void)scope;
  return 0;
}
EXPORT int32_t komira_bound_source(void *ctx, const char *name, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx; (void)name; (void)b; (void)cap;
  *n = 0;
  return 0;
}
#ifndef FAKE_OMIT_CSV_BINDING
EXPORT int32_t komira_csv_binding(void *ctx, const char *path, uint8_t delimiter, int32_t has_header,
                                  int32_t all_varchar, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx; (void)path; (void)delimiter; (void)has_header; (void)all_varchar; (void)b; (void)cap;
  *n = 0;
  return 0;
}
#endif
#ifndef FAKE_OMIT_JSON_BINDING
EXPORT int32_t komira_json_binding(void *ctx, const char *path, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx; (void)path; (void)b; (void)cap;
  *n = 0;
  return 0;
}
#endif
static char the_ctx[] = "komira_ctx_new()";
EXPORT void *komira_ctx_new(void) { return the_ctx; }
EXPORT void komira_ctx_free(void *ctx) {
  if (ctx != the_ctx) free(ctx);
}
#ifndef FAKE_OMIT_CTX_NEW_WITH_OPTIONS
EXPORT void *komira_ctx_new_with_options(int64_t workers, int64_t budget) {
  if (workers == 3) return NULL;
  char *ctx = malloc(96);
  if (ctx != NULL) {
    snprintf(ctx, 96, "komira_ctx_new_with_options(%lld, %lld)", (long long)workers, (long long)budget);
  }
  return ctx;
}
#endif
static char last_error[4096] = FAKE_LAST_ERROR;
// The scripted refusal's code and step: read by komira_last_error_code and
// set by the scripted komira_parquet_schema, so a build with neither has none.
#if !defined(FAKE_OMIT_LAST_ERROR_CODE) || defined(FAKE_SCRIPTED)
static char err_code[256];
static int32_t err_step;
#endif
#ifndef FAKE_OMIT_LAST_ERROR_CODE
EXPORT int32_t komira_last_error_code(void *ctx, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  const uint64_t len = strlen(err_code);
  *n = len;
  if (len == 0) return 0;
  if (cap < len) return -4;
  memcpy(b, err_code, len);
  return 0;
}
EXPORT int32_t komira_last_error_step(void *ctx) {
  (void)ctx;
  return err_step;
}
#endif
EXPORT int32_t komira_last_error(void *ctx, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  const uint64_t len = strlen(last_error);
  *n = len;
  if (len == 0) return 0;
  if (cap < len) return -4;
  memcpy(b, last_error, len);
  return 0;
}
// A plan run is refused with -3 and this text as the last error, in the
// scripted build as in the others.
#define FAKE_PLAN_REFUSED "stand-in: komira_plan_stream_run refuses every plan"
EXPORT int32_t komira_plan_stream_run(void *ctx, const uint8_t *p, uint64_t len, void *run, void *out) {
  (void)ctx; (void)p; (void)len; (void)run; (void)out;
  snprintf(last_error, sizeof last_error, "%s", FAKE_PLAN_REFUSED);
  return -3;
}
#ifdef FAKE_RECORD_CAPACITY
// The result is 16 bytes: the capacity the caller passed, then the length this
// call reported, each as a little-endian u64. A call with less room than 16
// reports the length and asks for a bigger buffer, as the real library does.
static int32_t record(uint8_t *b, uint64_t cap, uint64_t *n) {
  *n = 16;
  if (cap < 16) return -4;
  for (int i = 0; i < 8; i++) { b[i] = (uint8_t)(cap >> (8 * i)); b[8 + i] = (uint8_t)(16 >> (8 * i)); }
  return 0;
}
#endif
EXPORT int32_t komira_parquet_schema(void *ctx, const char *path, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
#if defined(FAKE_SCRIPTED)
  const char *slash = strrchr(path, '/');
  const char *name = slash == NULL ? path : slash + 1;
  int status = 0, step = 0;
  err_code[0] = '\0';
  err_step = 0;
  if (sscanf(name, "refuse %d %d %255s", &status, &step, err_code) >= 2) {
    err_step = step;
    snprintf(last_error, sizeof last_error, "stand-in refusal status %d step %d code %s", status, step, err_code);
    return status;
  }
  if (strcmp(name, "ctx") == 0) {
    snprintf(last_error, sizeof last_error, "%s", (const char *)ctx);
    return -3;
  }
  last_error[0] = '\0';
  (void)b; (void)cap; *n = 0; return 0;
#elif defined(FAKE_ECHO_SCHEMA)
  snprintf(last_error, sizeof last_error, "%s", path);
  (void)b; (void)cap; *n = 0;
  return -3;
#elif defined(FAKE_RECORD_CAPACITY)
  (void)path;
  return record(b, cap, n);
#else
  (void)path; (void)b; (void)cap; *n = 0;
  return FAKE_SCHEMA_STATUS;
#endif
}
#ifndef FAKE_OMIT_PLAN_RENDER
EXPORT int32_t komira_plan_render(void *ctx, const uint8_t *p, uint64_t len, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx; (void)p; (void)len;
#ifdef FAKE_RECORD_CAPACITY
  return record(b, cap, n);
#else
  (void)b; (void)cap; *n = 0; return 0;
#endif
}
#endif
