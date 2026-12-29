// A stand-in for libkomira, of ABI 1.9 unless FAKE_VERSION says otherwise,
// whose komira_plan_stream and komira_plan_stream_run answer a few fixed texts
// (a plan's bytes are read as text), so the package's tests reach what the
// real engine never hands back: a stream of two batches, one of none, a batch
// that breaks the C Data Interface, a column of a format the package does not
// map, a get_next that fails, and refusals whose code and step the test
// chooses. komira_ctx_new_with_options makes the same context as
// komira_ctx_new, and komira_parquet_schema answers an empty schema, or
// refuses with the bind step and no code for a path that holds
// "stand-in:missing".
//
// The texts (exact):
//   "SELECT rows"          a column n (int32, nullable): batches [1, 2] and [3]
//   "SELECT nothing"       the column n and no batch
//   "SELECT bad batch"     one batch whose column n has 1 buffer, not 2
//   "SELECT fixed list"    a column n of format "+w:2", one empty batch
//   "SELECT next fails"    get_next returns 5 with FAKE_NEXT_ERROR
//   "refuse <code> <step>" status -3, the text as the last error, `code`
//                          (`-` for none) and `step` as its code and step
//   "journal"              (plans only) status -3 with the journal of the
//                          credential and run calls as the last error, which
//                          the read empties (and their numbers start again)
//   "wait"                 (komira_plan_stream_run only) progress 1 of 3,
//                          then wait until the run is cancelled
//   anything else          status -3, FAKE_UNKNOWN_QUERY, no code, no step
//
// A plan whose bytes hold a marker reads as the text beside it: a frame's
// plan names its marker in its scan's path (tests/frame_run.test.ts,
// tests/result.test.ts). The markers are "stand-in:wait" for "wait",
// "stand-in:rows" for "SELECT rows", "stand-in:nothing" for "SELECT nothing",
// "stand-in:bad batch" for "SELECT bad batch", "stand-in:fixed list" for
// "SELECT fixed list", "stand-in:next fails" for "SELECT next fails", and
// "stand-in:refuse <code> <step>" for "refuse <code> <step>", the marker's
// text ending at the next "/" of the path.
//
// komira_csv_binding, komira_json_binding and komira_parquet_source (ABI
// 1.11) answer with their arguments as text, `csv:<path>:<delimiter>:
// <has_header>:<all_varchar>`, `json:<path>` and `parquet:<path>:<hive>`,
// through the two-call protocol; a path "refuse <code> <step>" refuses as a
// query does.
//
// From ABI 1.10 the credential calls write to the journal: `add <kind>
// <name> <id>;`, `set <id> <field> <length>;` (never the value) and `seal
// <id> <scope>;`. A name "refuse <code> <step>" refuses the add, field 99
// the set, and kind 98 the seal.
//
// From ABI 1.14 komira_bind_source writes `bind <name> <length> <scope>;` to
// the journal, and refuses a source whose bytes are the text "refuse <code>
// <step>", writing nothing. From ABI 1.15 komira_bound_source answers
// `bound:<name>` through the two-call protocol, and refuses a name "refuse
// <code> <step>".
//
// From ABI 1.12 the run handle calls and komira_plan_stream_run. A run
// handle is a cancel flag and the progress counts; the journal gets `run
// made <n>;` and `run freed <n>;` with the number of the handle. A run that
// is not refused before it runs returns -6 (FAKE_CANCELLED, step execute,
// code QUERY_CANCELLED) when its handle is cancelled, and otherwise answers
// as komira_plan_stream does with the progress at 2 of 2.
//
// FAKE_OMIT_PLAN_STREAM, FAKE_OMIT_PARQUET_SOURCE, FAKE_OMIT_PLAN_STREAM_RUN,
// FAKE_OMIT_BIND_SOURCE and FAKE_OMIT_BOUND_SOURCE leave that call out, for a
// library whose version promises a call it lacks.
#define _GNU_SOURCE
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "arrow_c.h"

#define EXPORT __attribute__((visibility("default")))

#define FAKE_NEXT_ERROR "stand-in: the batch cannot be read"
#define FAKE_UNKNOWN_QUERY "parse: the stand-in answers no such query"
#define FAKE_CANCELLED "QUERY_CANCELLED: execute: the stand-in's run was cancelled"

#ifndef FAKE_VERSION
#define FAKE_VERSION 1009
#endif

static int the_ctx;
static char last_error[512];
static char last_code[128];
static int32_t last_step;

static void set_error(const char *text, const char *code, int32_t step) {
  snprintf(last_error, sizeof last_error, "%s", text);
  snprintf(last_code, sizeof last_code, "%s", code);
  last_step = step;
}

// Sets the last error of a text "refuse <code> <step>" (code `-` for none)
// and returns 1, or returns 0 for any other text.
static int refused(const char *text) {
  char code[64];
  int step = 0;
  if (sscanf(text, "refuse %63s %d", code, &step) != 2) return 0;
  set_error(text, strcmp(code, "-") == 0 ? "" : code, step);
  return 1;
}

// The two-call protocol over `text`.
static int32_t two_call(const char *text, uint8_t *b, uint64_t cap, uint64_t *n) {
  const uint64_t len = strlen(text);
  *n = len;
  if (len == 0) return 0;
  if (cap < len) return -4;
  memcpy(b, text, len);
  return 0;
}

EXPORT int32_t komira_abi_version(void) { return FAKE_VERSION; }
EXPORT void *komira_ctx_new(void) { return &the_ctx; }
EXPORT void *komira_ctx_new_with_options(int64_t workers, int64_t budget) {
  (void)workers; (void)budget;
  return &the_ctx;
}
EXPORT void komira_ctx_free(void *ctx) { (void)ctx; }
EXPORT int32_t komira_last_error(void *ctx, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  return two_call(last_error, b, cap, n);
}
EXPORT int32_t komira_last_error_code(void *ctx, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  return two_call(last_code, b, cap, n);
}
EXPORT int32_t komira_last_error_step(void *ctx) {
  (void)ctx;
  return last_step;
}
EXPORT int32_t komira_parquet_schema(void *ctx, const char *path, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx; (void)b; (void)cap;
  *n = 0;
  if (strstr(path, "stand-in:missing") != NULL) {
    set_error("IO Error: the stand-in has no file", "", 2);
    return -3;
  }
  return 0;
}
EXPORT int32_t komira_plan_render(void *ctx, const uint8_t *p, uint64_t len, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx; (void)p; (void)len; (void)b; (void)cap;
  *n = 0;
  return 0;
}

// ---- the streams --------------------------------------------------------------

typedef enum { ROWS, NOTHING, BAD_BATCH, FIXED_LIST, NEXT_FAILS } Kind;

// The stream's schema: a struct of the one column n.
typedef struct {
  struct ArrowSchema child;
  struct ArrowSchema *children[1];
} SchemaBox;

static void release_schema(struct ArrowSchema *s) {
  free(s->private_data);
  s->release = NULL;
}

static void release_child_schema(struct ArrowSchema *s) { s->release = NULL; }

// One batch: the column n of int32 values with no validity bitmap.
typedef struct {
  struct ArrowArray child;
  struct ArrowArray *children[1];
  const void *buffers[1];
  const void *child_buffers[2];
  int32_t values[2];
} BatchBox;

static void release_child_array(struct ArrowArray *a) { a->release = NULL; }

static void release_batch(struct ArrowArray *a) {
  BatchBox *b = a->private_data;
  if (b->child.release != NULL) b->child.release(&b->child);
  free(b);
  a->release = NULL;
}

// Fills `out` with a batch of `n` values (at most 2); its column has
// `child_buffers` buffers. Returns 12 (ENOMEM) when there is no memory.
static int batch(struct ArrowArray *out, const int32_t *values, int64_t n, int64_t child_buffers) {
  BatchBox *b = calloc(1, sizeof *b);
  if (b == NULL) return 12;
  if (n > 0) memcpy(b->values, values, (size_t)n * sizeof values[0]);
  b->child_buffers[1] = b->values;
  b->child.length = n;
  b->child.n_buffers = child_buffers;
  b->child.buffers = b->child_buffers;
  b->child.release = release_child_array;
  b->children[0] = &b->child;
  memset(out, 0, sizeof *out);
  out->length = n;
  out->n_buffers = 1;
  out->n_children = 1;
  out->buffers = b->buffers;
  out->children = b->children;
  out->release = release_batch;
  out->private_data = b;
  return 0;
}

typedef struct {
  Kind kind;
  int next;  // the batches handed out so far
} Producer;

static int get_schema(struct ArrowArrayStream *s, struct ArrowSchema *out) {
  const Producer *p = s->private_data;
  SchemaBox *box = calloc(1, sizeof *box);
  if (box == NULL) return 12;
  box->child.format = p->kind == FIXED_LIST ? "+w:2" : "i";
  box->child.name = "n";
  box->child.flags = ARROW_FLAG_NULLABLE;
  box->child.release = release_child_schema;
  box->children[0] = &box->child;
  memset(out, 0, sizeof *out);
  out->format = "+s";
  out->name = "";
  out->n_children = 1;
  out->children = box->children;
  out->release = release_schema;
  out->private_data = box;
  return 0;
}

static int get_next(struct ArrowArrayStream *s, struct ArrowArray *out) {
  Producer *p = s->private_data;
  static const int32_t first[] = {1, 2};
  static const int32_t second[] = {3};
  int at = p->next++;
  memset(out, 0, sizeof *out);
  switch (p->kind) {
    case ROWS:
      if (at == 0) return batch(out, first, 2, 2);
      if (at == 1) return batch(out, second, 1, 2);
      return 0;
    case BAD_BATCH:
      return at == 0 ? batch(out, first, 2, 1) : 0;
    case FIXED_LIST:
      return at == 0 ? batch(out, first, 0, 2) : 0;
    case NEXT_FAILS:
      return 5;
    case NOTHING:
      return 0;
  }
  return 0;
}

static const char *get_last_error(struct ArrowArrayStream *s) {
  const Producer *p = s->private_data;
  return p->kind == NEXT_FAILS ? FAKE_NEXT_ERROR : NULL;
}

static void release_stream(struct ArrowArrayStream *s) {
  free(s->private_data);
  s->release = NULL;
}

// Fills `out` with the stream of `text`, or sets the last error and returns
// -3. A library built with neither plan call (FAKE_OMIT_PLAN_STREAM below ABI
// 1.12) has no caller of it, hence `unused`.
__attribute__((unused)) static int32_t answer(const char *text, struct ArrowArrayStream *out) {
  static const struct {
    const char *query;
    Kind kind;
  } answers[] = {
      {"SELECT rows", ROWS},           {"SELECT nothing", NOTHING},       {"SELECT bad batch", BAD_BATCH},
      {"SELECT fixed list", FIXED_LIST}, {"SELECT next fails", NEXT_FAILS},
  };
  set_error("", "", 0);
  for (size_t i = 0; i < sizeof answers / sizeof answers[0]; i++) {
    if (strcmp(text, answers[i].query) != 0) continue;
    Producer *p = calloc(1, sizeof *p);
    if (p == NULL) return -3;
    p->kind = answers[i].kind;
    out->get_schema = get_schema;
    out->get_next = get_next;
    out->get_last_error = get_last_error;
    out->release = release_stream;
    out->private_data = p;
    return 0;
  }
  if (!refused(text)) set_error(FAKE_UNKNOWN_QUERY, "", 0);
  return -3;
}

// ---- the journal ----------------------------------------------------------------

static pthread_mutex_t journal_mu = PTHREAD_MUTEX_INITIALIZER;
static char journal[4096];

// The helpers below are unused in a build that leaves out every call using
// them (FAKE_OMIT_*, or a version before the call).
static void note(const char *fmt, ...) __attribute__((format(printf, 1, 2), unused));
static void note(const char *fmt, ...) {
  pthread_mutex_lock(&journal_mu);
  size_t at = strlen(journal);
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(journal + at, sizeof journal - at, fmt, ap);
  va_end(ap);
  pthread_mutex_unlock(&journal_mu);
}

// The numbers of the next credential and run handle, which a read of the
// journal starts again at 1, so each test reads its own.
static int32_t next_credential = 1;
static int next_run = 1;

// Refuses with the journal as the last error, and empties it.
__attribute__((unused)) static int32_t read_journal(void) {
  pthread_mutex_lock(&journal_mu);
  set_error(journal, "", 0);
  journal[0] = '\0';
  next_credential = 1;
  next_run = 1;
  pthread_mutex_unlock(&journal_mu);
  return -3;
}

// ---- the plan and source calls ------------------------------------------------------

// The plan's bytes as text, at most 255 of them, or the text of the marker they hold.
__attribute__((unused)) static void plan_text(const uint8_t *p, uint64_t len, char *text, size_t cap) {
  static const char *const markers[][2] = {
      {"stand-in:wait", "wait"},
      {"stand-in:rows", "SELECT rows"},
      {"stand-in:nothing", "SELECT nothing"},
      {"stand-in:bad batch", "SELECT bad batch"},
      {"stand-in:fixed list", "SELECT fixed list"},
      {"stand-in:next fails", "SELECT next fails"},
  };
  for (size_t i = 0; i < sizeof markers / sizeof markers[0]; i++) {
    if (p != NULL && memmem(p, (size_t)len, markers[i][0], strlen(markers[i][0])) != NULL) {
      snprintf(text, cap, "%s", markers[i][1]);
      return;
    }
  }
  // "stand-in:refuse <code> <step>", up to the "/" that ends the path's directory.
  static const char refuse[] = "stand-in:refuse ";
  const uint8_t *at = p == NULL ? NULL : memmem(p, (size_t)len, refuse, sizeof refuse - 1);
  if (at != NULL) {
    const uint8_t *from = at + strlen("stand-in:");
    size_t m = 0;
    while (from + m < p + len && from[m] != '/' && from[m] != '\0' && m < cap - 1) m++;
    memcpy(text, from, m);
    text[m] = '\0';
    return;
  }
  size_t m = len < cap - 1 ? (size_t)len : cap - 1;
  if (m > 0) memcpy(text, p, m);
  text[m] = '\0';
}

#ifndef FAKE_OMIT_PLAN_STREAM
EXPORT int32_t komira_plan_stream(void *ctx, const uint8_t *p, uint64_t len, struct ArrowArrayStream *out) {
  (void)ctx;
  char text[256];
  plan_text(p, len, text, sizeof text);
  if (strcmp(text, "journal") == 0) return read_journal();
  return answer(text, out);
}
#endif

// The two-call protocol over `text`, or the refusal `path` names.
static int32_t source_answer(const char *path, const char *text, uint8_t *b, uint64_t cap, uint64_t *n) {
  set_error("", "", 0);
  if (refused(path)) return -3;
  return two_call(text, b, cap, n);
}

EXPORT int32_t komira_csv_binding(void *ctx, const char *path, uint8_t delimiter, int32_t has_header,
                                  int32_t all_varchar, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  char text[512];
  snprintf(text, sizeof text, "csv:%s:%c:%d:%d", path, (char)delimiter, (int)has_header, (int)all_varchar);
  return source_answer(path, text, b, cap, n);
}

EXPORT int32_t komira_json_binding(void *ctx, const char *path, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  char text[512];
  snprintf(text, sizeof text, "json:%s", path);
  return source_answer(path, text, b, cap, n);
}

#if FAKE_VERSION >= 1011 && !defined(FAKE_OMIT_PARQUET_SOURCE)
EXPORT int32_t komira_parquet_source(void *ctx, const char *path, int32_t hive, uint8_t *b, uint64_t cap,
                                     uint64_t *n) {
  (void)ctx;
  char text[512];
  snprintf(text, sizeof text, "parquet:%s:%d", path, (int)hive);
  return source_answer(path, text, b, cap, n);
}
#endif

// ---- the credential calls (ABI 1.10) --------------------------------------------

#if FAKE_VERSION >= 1010
EXPORT int32_t komira_credential_add(void *ctx, int32_t kind, const char *name, int32_t *out_id) {
  (void)ctx;
  set_error("", "", 0);
  if (refused(name)) return -3;
  pthread_mutex_lock(&journal_mu);
  *out_id = next_credential++;
  pthread_mutex_unlock(&journal_mu);
  note("add %d %s %d;", (int)kind, name, (int)*out_id);
  // The seal of kind 98 is refused (komira_credential_seal).
  if (kind == 98) *out_id = -*out_id;
  return 0;
}

EXPORT int32_t komira_credential_set(void *ctx, int32_t id, int32_t field, const uint8_t *value, uint64_t len) {
  (void)ctx; (void)value;
  if (field == 99) {
    set_error("bind: the stand-in refuses field 99", "CREDENTIAL_FIELD_UNKNOWN", 2);
    return -3;
  }
  note("set %d %d %llu;", (int)(id < 0 ? -id : id), (int)field, (unsigned long long)len);
  return 0;
}

EXPORT int32_t komira_credential_seal(void *ctx, int32_t id, int32_t scope) {
  (void)ctx;
  if (id < 0) {
    set_error("bind: the stand-in refuses to seal kind 98", "CREDENTIAL_KIND_UNKNOWN", 2);
    return -3;
  }
  note("seal %d %d;", (int)id, (int)scope);
  return 0;
}
#endif

// ---- the source binding (ABI 1.14 and 1.15) ---------------------------------------

#if FAKE_VERSION >= 1014 && !defined(FAKE_OMIT_BIND_SOURCE)
EXPORT int32_t komira_bind_source(void *ctx, const char *name, const uint8_t *src, uint64_t len, int32_t scope) {
  (void)ctx;
  set_error("", "", 0);
  char text[256];
  size_t m = len < sizeof text - 1 ? (size_t)len : sizeof text - 1;
  if (m > 0) memcpy(text, src, m);
  text[m] = '\0';
  if (refused(text)) return -3;
  note("bind %s %llu %d;", name, (unsigned long long)len, (int)scope);
  return 0;
}
#endif

#if FAKE_VERSION >= 1015 && !defined(FAKE_OMIT_BOUND_SOURCE)
EXPORT int32_t komira_bound_source(void *ctx, const char *name, uint8_t *b, uint64_t cap, uint64_t *n) {
  (void)ctx;
  char text[512];
  snprintf(text, sizeof text, "bound:%s", name);
  return source_answer(name, text, b, cap, n);
}
#endif

// ---- the run handle (ABI 1.12) ----------------------------------------------------

#if FAKE_VERSION >= 1012
typedef struct {
  pthread_mutex_t mu;
  pthread_cond_t cancel;
  bool cancelled;
  uint64_t done, total;
  int number;
} Run;

EXPORT void *komira_run_new(void) {
  Run *r = calloc(1, sizeof *r);
  if (r == NULL) return NULL;
  pthread_mutex_init(&r->mu, NULL);
  pthread_cond_init(&r->cancel, NULL);
  pthread_mutex_lock(&journal_mu);
  r->number = next_run++;
  pthread_mutex_unlock(&journal_mu);
  note("run made %d;", r->number);
  return r;
}

EXPORT void komira_run_free(void *run) {
  Run *r = run;
  if (r == NULL) return;
  note("run freed %d;", r->number);
  pthread_cond_destroy(&r->cancel);
  pthread_mutex_destroy(&r->mu);
  free(r);
}

EXPORT int32_t komira_run_cancel(void *run) {
  Run *r = run;
  if (r == NULL) return -2;
  pthread_mutex_lock(&r->mu);
  r->cancelled = true;
  pthread_cond_broadcast(&r->cancel);
  pthread_mutex_unlock(&r->mu);
  return 0;
}

EXPORT int32_t komira_run_progress(void *run, uint64_t *done, uint64_t *total) {
  Run *r = run;
  if (r == NULL || done == NULL || total == NULL) return -2;
  pthread_mutex_lock(&r->mu);
  *done = r->done;
  *total = r->total;
  pthread_mutex_unlock(&r->mu);
  return 0;
}

#ifndef FAKE_OMIT_PLAN_STREAM_RUN
EXPORT int32_t komira_plan_stream_run(void *ctx, const uint8_t *p, uint64_t len, void *run,
                                      struct ArrowArrayStream *out) {
  (void)ctx;
  Run *r = run;
  if (p == NULL || r == NULL || out == NULL) {
    set_error("komira_plan_stream_run: plan, run or out is NULL", "", 0);
    return -2;
  }
  char text[256];
  plan_text(p, len, text, sizeof text);
  // A plan refused before it runs keeps its refusal under a cancelled handle.
  if (strcmp(text, "journal") == 0) return read_journal();
  if (refused(text)) return -3;
  pthread_mutex_lock(&r->mu);
  if (strcmp(text, "wait") == 0) {
    r->done = 1;
    r->total = 3;
    while (!r->cancelled) pthread_cond_wait(&r->cancel, &r->mu);
  }
  bool cancelled = r->cancelled;
  pthread_mutex_unlock(&r->mu);
  if (cancelled) {
    set_error(FAKE_CANCELLED, "QUERY_CANCELLED", 5);
    return -6;
  }
  int32_t rc = answer(text, out);
  if (rc == 0) {
    pthread_mutex_lock(&r->mu);
    r->done = r->total = 2;
    pthread_mutex_unlock(&r->mu);
  }
  return rc;
}
#endif
#endif
