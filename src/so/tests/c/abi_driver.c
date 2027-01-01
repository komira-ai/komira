/* A C host of libkomira, written against komira.h only.
 *
 * It opens ./libkomira.so with RTLD_NOW and binds every function the header
 * declares to the symbol of that name. Each pointer is declared with the type
 * of the header's prototype (`__typeof__`), so the calls below are compiled
 * against the header and run against the binary. A header whose version, status
 * codes or argument types differ from the library's fails here.
 * It binds komira_udf_runtime_set with the others but calls it nowhere: a
 * UDF runtime on a context is driven by the welded test test_plan_result_udfs
 * (src/so/tests). Every other call it binds, it drives below.
 *
 * It runs plans through komira_plan_stream and reads each answer through the
 * struct ArrowArrayStream the header defines, as an Arrow consumer would: the
 * schema, every chunk until the end of the stream, the stream released before
 * its chunks are read, and each release checked to null its own slot. A
 * WirePlanEnvelope it encodes by hand (a scan of a Parquet file, its schema the
 * bytes komira_parquet_schema answers) runs on a context that binds nothing.
 * The inputs are two_columns.parquet, staged beside the driver (an int64
 * column `i64` and a string column `s`, no row), and files it writes under
 * $TEST_TMPDIR: a CSV file, and the Parquet file of three rows a plan writes
 * from it (plan_cases.h).
 *
 * It runs those plans through komira_plan_stream_run under a run handle: a
 * handle cancelled before the call refuses the run with KOMIRA_ERR_CANCELLED
 * and the QUERY_CANCELLED last error; a second thread reads the progress of a
 * run in flight, and another cancels one in flight. No check depends on how
 * long anything takes: a reading taken while a run is in flight is held only
 * to what every reading must satisfy, and a cancel racing a run may land before
 * or after its last check, so either outcome is accepted and each is checked
 * whole (plan_run_cases.h).
 *
 * It creates contexts with komira_ctx_new_with_options: a memory budget of one
 * byte refuses a plan at step `execute` with the sink's named denial, the same
 * plan answers under the host's own budget, and a negative option is a NULL
 * context. The binding of a CSV file with a note line above its header comes
 * from komira_csv_binding_with_skip.
 *
 * And it binds sources with komira_bind_source: a WireBoundSource it encodes by
 * hand names a local Parquet file, komira_bound_source answers that file, and a
 * second binding of the name replaces it (binding_cases.h).
 *
 * Exit 0 only if every check holds; each failure prints one line. */
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "komira.h"

static int failures = 0;

#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond);          \
            failures++;                                                      \
        }                                                                    \
    } while (0)

#define DECLARE(name) static __typeof__(name) *p_##name

DECLARE(komira_abi_version);
DECLARE(komira_ctx_new);
DECLARE(komira_ctx_new_with_options);
DECLARE(komira_ctx_free);
DECLARE(komira_last_error);
DECLARE(komira_last_error_code);
DECLARE(komira_last_error_step);
DECLARE(komira_orc_binding);
DECLARE(komira_parquet_schema);
DECLARE(komira_parquet_source);
DECLARE(komira_csv_binding);
DECLARE(komira_json_binding);
DECLARE(komira_arrow_binding);
DECLARE(komira_plan_render);
DECLARE(komira_credential_add);
DECLARE(komira_credential_set);
DECLARE(komira_credential_seal);
DECLARE(komira_run_new);
DECLARE(komira_run_free);
DECLARE(komira_run_cancel);
DECLARE(komira_run_progress);
DECLARE(komira_plan_stream);
DECLARE(komira_plan_stream_run);
DECLARE(komira_bind_source);
DECLARE(komira_bound_source);
DECLARE(komira_csv_binding_with_skip);
DECLARE(komira_udf_runtime_set);

static int bind_all(void *lib) {
    int missing = 0;
#define BIND(name)                                                           \
    do {                                                                     \
        void *sym = dlsym(lib, #name);                                       \
        if (sym == NULL) {                                                   \
            fprintf(stderr, "MISSING EXPORT: %s\n", #name);                  \
            missing++;                                                       \
        }                                                                    \
        memcpy(&p_##name, &sym, sizeof sym);                                 \
    } while (0)
    BIND(komira_abi_version);
    BIND(komira_ctx_new);
    BIND(komira_ctx_new_with_options);
    BIND(komira_ctx_free);
    BIND(komira_last_error);
    BIND(komira_last_error_code);
    BIND(komira_last_error_step);
    BIND(komira_orc_binding);
    BIND(komira_parquet_schema);
    BIND(komira_parquet_source);
    BIND(komira_csv_binding);
    BIND(komira_json_binding);
    BIND(komira_arrow_binding);
    BIND(komira_plan_render);
    BIND(komira_credential_add);
    BIND(komira_credential_set);
    BIND(komira_credential_seal);
    BIND(komira_run_new);
    BIND(komira_run_free);
    BIND(komira_run_cancel);
    BIND(komira_run_progress);
    BIND(komira_plan_stream);
    BIND(komira_plan_stream_run);
    BIND(komira_bind_source);
    BIND(komira_bound_source);
    BIND(komira_csv_binding_with_skip);
    BIND(komira_udf_runtime_set);
#undef BIND
    return missing;
}

/* The status codes are part of the header; the binary must agree on each. */
_Static_assert(KOMIRA_OK == 0, "KOMIRA_OK");
_Static_assert(KOMIRA_ERR_NULL_CTX == -1, "KOMIRA_ERR_NULL_CTX");
_Static_assert(KOMIRA_ERR_NULL_ARG == -2, "KOMIRA_ERR_NULL_ARG");
_Static_assert(KOMIRA_ERR_ENGINE == -3, "KOMIRA_ERR_ENGINE");
_Static_assert(KOMIRA_ERR_BUFFER_TOO_SMALL == -4, "KOMIRA_ERR_BUFFER_TOO_SMALL");
_Static_assert(KOMIRA_ERR_TOO_LARGE == -5, "KOMIRA_ERR_TOO_LARGE");
_Static_assert(KOMIRA_ERR_CANCELLED == -6, "KOMIRA_ERR_CANCELLED");
_Static_assert(KOMIRA_STEP_NONE == 0, "KOMIRA_STEP_NONE");
_Static_assert(KOMIRA_STEP_PARSE == 1, "KOMIRA_STEP_PARSE");
_Static_assert(KOMIRA_STEP_BIND == 2, "KOMIRA_STEP_BIND");
_Static_assert(KOMIRA_STEP_OPTIMIZE == 3, "KOMIRA_STEP_OPTIMIZE");
_Static_assert(KOMIRA_STEP_LOWER == 4, "KOMIRA_STEP_LOWER");
_Static_assert(KOMIRA_STEP_EXECUTE == 5, "KOMIRA_STEP_EXECUTE");
_Static_assert(KOMIRA_MAX_INPUT_BYTES == 64 * 1024 * 1024, "KOMIRA_MAX_INPUT_BYTES");
_Static_assert(KOMIRA_BIND_SESSION == 1, "KOMIRA_BIND_SESSION");
_Static_assert(KOMIRA_CRED_AWS_KEYS == 1, "KOMIRA_CRED_AWS_KEYS");
_Static_assert(KOMIRA_CRED_OAUTH2_CLIENT == 8, "KOMIRA_CRED_OAUTH2_CLIENT");
_Static_assert(KOMIRA_CRED_PASSWORD == 9, "KOMIRA_CRED_PASSWORD");
_Static_assert(KOMIRA_FIELD_KEY_ID == 1, "KOMIRA_FIELD_KEY_ID");
_Static_assert(KOMIRA_FIELD_SECRET == 2, "KOMIRA_FIELD_SECRET");
_Static_assert(KOMIRA_FIELD_TOKEN_URL == 13, "KOMIRA_FIELD_TOKEN_URL");
_Static_assert(KOMIRA_FIELD_USER == 14, "KOMIRA_FIELD_USER");
_Static_assert(KOMIRA_FIELD_PASSWORD == 15, "KOMIRA_FIELD_PASSWORD");
/* The header's Arrow structs have the layout of the Arrow specification. */
_Static_assert(sizeof(struct ArrowArrayStream) == 5 * sizeof(void *), "ArrowArrayStream");
_Static_assert(sizeof(struct ArrowSchema) == 9 * 8, "ArrowSchema");
_Static_assert(sizeof(struct ArrowArray) == 10 * 8, "ArrowArray");

/* What a stream carried: its fields, and the rows and integer values of every
   chunk. */
#define MAX_FIELDS 4
#define MAX_CHUNKS 8
#define MAX_VALUES 8
struct answer {
    int64_t n_fields;
    char names[MAX_FIELDS][32];
    char formats[MAX_FIELDS][16];
    int64_t flags[MAX_FIELDS];
    int64_t n_chunks;
    int64_t rows;
    /* The values of the first column, when it is int64 (`l`) or int32 (`i`)
       and has no NULL. */
    int64_t n_values;
    int64_t values[MAX_VALUES];
};

/* Read the stream `s` whole into `a` and release everything: get_schema, then
   get_next until the end, then the stream, then each chunk (after its values
   are read), then the schema. Returns 0, or -1 after printing why. */
static int read_answer(struct ArrowArrayStream *s, struct answer *a) {
    memset(a, 0, sizeof *a);
    struct ArrowSchema schema;
    struct ArrowArray chunks[MAX_CHUNKS];
    int failed = 0;
    if (s->release == NULL || s->get_schema(s, &schema) != 0) {
        fprintf(stderr, "FAIL: get_schema on a stream the library returned\n");
        return -1;
    }
    if (strcmp(schema.format, "+s") != 0 || schema.n_children < 1 || schema.n_children > MAX_FIELDS) {
        fprintf(stderr, "FAIL: the schema is not a struct of 1 to %d fields\n", MAX_FIELDS);
        failed = 1;
    } else {
        a->n_fields = schema.n_children;
        for (int64_t i = 0; i < schema.n_children; i++) {
            const struct ArrowSchema *f = schema.children[i];
            snprintf(a->names[i], sizeof a->names[i], "%s", f->name ? f->name : "");
            snprintf(a->formats[i], sizeof a->formats[i], "%s", f->format);
            a->flags[i] = f->flags;
        }
    }
    for (;;) {
        struct ArrowArray c;
        if (s->get_next(s, &c) != 0) {
            fprintf(stderr, "FAIL: get_next: %s\n", s->get_last_error(s));
            failed = 1;
            break;
        }
        if (c.release == NULL) break; /* the end of the stream */
        if (a->n_chunks == MAX_CHUNKS) {
            fprintf(stderr, "FAIL: more than %d chunks\n", MAX_CHUNKS);
            c.release(&c);
            failed = 1;
            break;
        }
        chunks[a->n_chunks++] = c;
    }
    /* The stream goes first: the chunks it handed out stay readable. */
    s->release(s);
    CHECK(s->release == NULL);
    for (int64_t k = 0; k < a->n_chunks; k++) {
        struct ArrowArray *c = &chunks[k];
        CHECK(c->n_children == a->n_fields);
        a->rows += c->length;
        if (a->n_fields > 0 && c->n_children > 0) {
            const struct ArrowArray *col = c->children[0];
            int is64 = strcmp(a->formats[0], "l") == 0;
            int is32 = strcmp(a->formats[0], "i") == 0;
            if ((is64 || is32) && col->null_count == 0) {
                for (int64_t i = 0; i < col->length && a->n_values < MAX_VALUES; i++) {
                    int64_t at = col->offset + i;
                    a->values[a->n_values++] = is64 ? ((const int64_t *)col->buffers[1])[at]
                                                    : ((const int32_t *)col->buffers[1])[at];
                }
            }
        }
        c->release(c);
        CHECK(c->release == NULL);
    }
    schema.release(&schema);
    CHECK(schema.release == NULL);
    return failed ? -1 : 0;
}

/* The context's last error as a NUL-terminated string in `text`. */
static const char *last_error_text(komira_handle ctx, char *text, size_t cap) {
    uint64_t n = 0;
    memset(text, 0, cap);
    if (p_komira_last_error(ctx, (uint8_t *)text, cap - 1, &n) != KOMIRA_OK) return "<no last error>";
    return text;
}

/* The last error's step is `step` and its code is exactly `code` (empty for
   none), the code read by the two-call protocol: a probe with capacity 0, a
   buffer one byte short (-4, not written), and an exact buffer. Neither call
   clears the error: the text read before and after is the same. */
static void expect_error_step_code(komira_handle ctx, int32_t step, const char *code) {
    char before[512], after[512];
    last_error_text(ctx, before, sizeof before);
    CHECK(p_komira_last_error_step(ctx) == step);
    size_t want = strlen(code);
    uint64_t n = 99;
    if (want == 0) {
        CHECK(p_komira_last_error_code(ctx, NULL, 0, &n) == KOMIRA_OK && n == 0);
    } else {
        uint8_t buf[128];
        CHECK(want < sizeof buf);
        CHECK(p_komira_last_error_code(ctx, NULL, 0, &n) == KOMIRA_ERR_BUFFER_TOO_SMALL);
        CHECK(n == want);
        memset(buf, 0xAB, sizeof buf);
        n = 0;
        CHECK(p_komira_last_error_code(ctx, buf, want - 1, &n) == KOMIRA_ERR_BUFFER_TOO_SMALL);
        CHECK(n == want && buf[0] == 0xAB);
        n = 0;
        CHECK(p_komira_last_error_code(ctx, buf, want, &n) == KOMIRA_OK);
        CHECK(n == want && memcmp(buf, code, want) == 0 && buf[want] == 0xAB);
    }
    last_error_text(ctx, after, sizeof after);
    CHECK(strcmp(before, after) == 0);
    CHECK(p_komira_last_error_step(ctx) == step);
}

static int starts_with(const char *text, const char *prefix) {
    return strncmp(text, prefix, strlen(prefix)) == 0;
}

/* The last error of a run its handle cancelled before the call. */
static const char cancelled_text[] =
    "QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the caller cancelled the run";

/* The progress of `run`, which the call must answer. */
static void progress_of(komira_handle run, uint64_t *done, uint64_t *total) {
    *done = 99;
    *total = 0;
    CHECK(p_komira_run_progress(run, done, total) == KOMIRA_OK);
    CHECK(*done <= *total);
}

/* Write `text` to `<tmp>/<name>` and leave the path in `path`. */
static int write_file(const char *tmp, const char *name, const char *text, char *path, size_t cap) {
    snprintf(path, cap, "%s/%s", tmp, name);
    FILE *f = fopen(path, "w");
    if (f == NULL) {
        fprintf(stderr, "FAIL: cannot write %s\n", path);
        failures++;
        return -1;
    }
    fputs(text, f);
    fclose(f);
    return 0;
}

/* The plan cases of komira_plan_stream, in a file of their own so that each
   file stays under 1000 lines. */
#include "plan_cases.h"

/* The run-handle cases of komira_plan_stream_run, after the plan helpers they
   use, in a file of their own for the same reason. */
#include "plan_run_cases.h"

/* The cases of komira_bind_source and komira_bound_source, in a file of their
   own for the same reason. */
#include "binding_cases.h"

/* The session options of komira_ctx_new_with_options, over the plan of the
   distinct rows of a file of three rows (k = 1, 2, 3): a hash aggregation
   holds the rows it has seen, so a memory budget is charged by it. */
static void options_cases(void) {
    const char *tmp = getenv("TEST_TMPDIR");
    CHECK(tmp != NULL && tmp[0] != 0);
    if (tmp == NULL) return;
    char parquet[512], text[512];
    struct buf schema = {0}, plan = {0};
    struct ArrowArrayStream out, before;
    struct answer a;

    komira_handle writer = p_komira_ctx_new();
    CHECK(writer != NULL);
    if (writer == NULL) return;
    CHECK(write_three_rows(writer, tmp, "options_three", parquet, sizeof parquet) == 0);
    CHECK(schema_bytes(writer, parquet, &schema) == 0);
    p_komira_ctx_free(writer);
    distinct_envelope(&plan, 4, parquet, schema.p, schema.n);

    /* 0 and 0 are the host's own worker count and budget: a context that
       answers, with no error. */
    komira_handle host = p_komira_ctx_new_with_options(0, 0);
    CHECK(host != NULL);
    if (host != NULL) {
        uint64_t len = 99;
        CHECK(p_komira_last_error(host, NULL, 0, &len) == KOMIRA_OK && len == 0);
        CHECK(p_komira_plan_stream(host, plan.p, plan.n, &out) == KOMIRA_OK);
        CHECK(read_answer(&out, &a) == 0 && a.rows == 3 && a.n_fields == 1 && strcmp(a.names[0], "k") == 0);
        p_komira_ctx_free(host);
    }

    /* One worker and the host's budget: the same plan answers. */
    komira_handle one = p_komira_ctx_new_with_options(1, 0);
    CHECK(one != NULL);
    if (one != NULL) {
        CHECK(p_komira_plan_stream(one, plan.p, plan.n, &out) == KOMIRA_OK);
        CHECK(read_answer(&out, &a) == 0 && a.rows == 3);
        p_komira_ctx_free(one);
    }

    /* A budget of one byte, with one worker and with the host's count: the
       aggregation sink is denied its state, a refusal at step `execute` that
       names the budget, with *out untouched. */
    static const int64_t workers[2] = {1, 0};
    for (int i = 0; i < 2; i++) {
        komira_handle tiny = p_komira_ctx_new_with_options(workers[i], 1);
        CHECK(tiny != NULL);
        if (tiny == NULL) continue;
        memset(&out, 0xAB, sizeof out);
        memcpy(&before, &out, sizeof out);
        CHECK(p_komira_plan_stream(tiny, plan.p, plan.n, &out) == KOMIRA_ERR_ENGINE);
        CHECK(memcmp(&out, &before, sizeof out) == 0);
        const char *got = last_error_text(tiny, text, sizeof text);
        CHECK(starts_with(got, "execute: [Processor] MEMORY_BUDGET_EXCEEDED: pipeline_exec: the "));
        expect_error_step_code(tiny, KOMIRA_STEP_EXECUTE, "MEMORY_BUDGET_EXCEEDED");
        int named = strstr(got, " sink of segment ") != NULL && strstr(got, " was denied ") != NULL &&
                    strstr(got, " bytes of the segment's memory pool") != NULL && strstr(got, "(budget 1, granted ") != NULL;
        if (!named) fprintf(stderr, "FAIL: last error '%s' does not name the sink's denial under a budget of 1\n", got);
        CHECK(named);
        p_komira_ctx_free(tiny);
    }

    /* A negative worker count or budget is refused: NULL, nothing to free. */
    CHECK(p_komira_ctx_new_with_options(-1, 0) == NULL);
    CHECK(p_komira_ctx_new_with_options(0, -1) == NULL);
    CHECK(p_komira_ctx_new_with_options(INT64_MIN, 0) == NULL);
    CHECK(p_komira_ctx_new_with_options(0, INT64_MIN) == NULL);
    free(schema.p);
    free(plan.p);
}

/* komira_csv_binding_with_skip: the binding of a file with a note line above
   its header comes through the two-call protocol; a negative skip and one past
   the last line are refused at step bind and write no length. */
static void csv_skip_cases(void) {
    const char *tmp = getenv("TEST_TMPDIR");
    CHECK(tmp != NULL && tmp[0] != 0);
    if (tmp == NULL) return;
    komira_handle ctx = p_komira_ctx_new();
    CHECK(ctx != NULL);
    if (ctx == NULL) return;
    char text[512], noted[512];
    if (write_file(tmp, "noted.csv", "exported by hand\nid,score\n1,10\n2,20\n", noted, sizeof noted) != 0) return;
    static uint8_t binding[8192];
    uint64_t binding_len = 0;
    CHECK(p_komira_csv_binding_with_skip(ctx, noted, ',', 1, 0, 1, NULL, 0, &binding_len) == KOMIRA_ERR_BUFFER_TOO_SMALL);
    CHECK(binding_len > 0 && binding_len <= sizeof binding);
    CHECK(p_komira_csv_binding_with_skip(ctx, noted, ',', 1, 0, 1, binding, sizeof binding, &binding_len) == KOMIRA_OK);
    binding_len = 77;
    CHECK(p_komira_csv_binding_with_skip(ctx, noted, ',', 1, 0, -1, binding, sizeof binding, &binding_len) == KOMIRA_ERR_ENGINE);
    CHECK(starts_with(last_error_text(ctx, text, sizeof text), "CSV_SKIP_NEGATIVE: skip=-1 is negative"));
    CHECK(p_komira_last_error_step(ctx) == KOMIRA_STEP_BIND);
    CHECK(p_komira_csv_binding_with_skip(ctx, noted, ',', 1, 0, 4, binding, sizeof binding, &binding_len) == KOMIRA_ERR_ENGINE);
    CHECK(starts_with(last_error_text(ctx, text, sizeof text), "CSV_SKIP_PAST_END: skip=4 skips every line"));
    CHECK(binding_len == 77);
    CHECK(p_komira_csv_binding_with_skip(NULL, noted, ',', 1, 0, 1, binding, sizeof binding, &binding_len) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_csv_binding_with_skip(ctx, NULL, ',', 1, 0, 1, binding, sizeof binding, &binding_len) == KOMIRA_ERR_NULL_ARG);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "komira_csv_binding_with_skip: path or out_len is NULL") == 0);
    p_komira_ctx_free(ctx);
}

int main(void) {
    void *lib = dlopen("./libkomira.so", RTLD_NOW);
    if (lib == NULL) {
        fprintf(stderr, "dlopen: %s\n", dlerror());
        return 1;
    }
    if (bind_all(lib) != 0) return 1;

    /* The version in the header is the version of the binary. */
    CHECK(p_komira_abi_version() == KOMIRA_ABI_VERSION_MAJOR * 1000 + KOMIRA_ABI_VERSION_MINOR);

    /* A context is a handle; two are two sessions. */
    komira_handle ctx = p_komira_ctx_new();
    komira_handle other = p_komira_ctx_new();
    CHECK(ctx != NULL && other != NULL && ctx != other);

    /* A fresh session has no error: the length is 0 and no buffer is needed. */
    uint64_t len = 99;
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_OK);
    CHECK(len == 0);

    /* A fresh session: step NONE, no code. A NULL context is -1 for the code
       and step NONE; a NULL out_len is -2. */
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");
    CHECK(p_komira_last_error_step(NULL) == KOMIRA_STEP_NONE);
    CHECK(p_komira_last_error_code(NULL, NULL, 0, &len) == KOMIRA_ERR_NULL_CTX);

    /* The statuses the header names are the ones the binary returns. */
    CHECK(p_komira_last_error(NULL, NULL, 0, &len) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_last_error(ctx, NULL, 0, NULL) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_parquet_schema(NULL, "x.parquet", NULL, 0, &len) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_parquet_schema(ctx, NULL, NULL, 0, &len) == KOMIRA_ERR_NULL_ARG);

    /* An engine refusal stores its text in the context: the two-call round trip. */
    CHECK(p_komira_parquet_schema(ctx, "no_such_file.parquet", NULL, 0, &len) == KOMIRA_ERR_ENGINE);
    len = 0;
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_ERR_BUFFER_TOO_SMALL);
    CHECK(len > 0 && len < 4096);
    uint8_t text[4096];
    uint64_t again = 0;
    memset(text, 0, sizeof text);
    CHECK(p_komira_last_error(ctx, text, len - 1, &again) == KOMIRA_ERR_BUFFER_TOO_SMALL);
    CHECK(again == len && text[0] == 0); /* a short buffer is not written */
    CHECK(p_komira_last_error(ctx, text, len, &again) == KOMIRA_OK);
    CHECK(again == len && text[0] != 0 && text[len] == 0);
    /* The other session saw none of it. */
    CHECK(p_komira_last_error(other, NULL, 0, &len) == KOMIRA_OK && len == 0);
    expect_error_step_code(other, KOMIRA_STEP_NONE, "");
    /* A failed schema read is a bind failure with no code. */
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "");
    /* A NULL out_len of the code call is -2, stores its own refusal and, like
       komira_last_error's, replaces the held error; a NULL out_buf with bytes
       to write is -2 too. */
    CHECK(p_komira_last_error_code(ctx, NULL, 0, NULL) == KOMIRA_ERR_NULL_ARG);
    {
        char refused[512];
        CHECK(strcmp(last_error_text(ctx, refused, sizeof refused), "komira_last_error_code: out_len is NULL") == 0);
    }
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");

    /* A path that is not a file is the engine's refusal for each source call. */
    uint8_t out[16];
    uint64_t out_len = 0;
    CHECK(p_komira_parquet_schema(ctx, "no_such_file.parquet", out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_parquet_source(ctx, "no_such_dir/*.parquet", KOMIRA_HIVE_AUTO, out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_parquet_source(ctx, "no_such_file.parquet", KOMIRA_HIVE_OFF, out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_parquet_source(ctx, "no_such_file.parquet", KOMIRA_HIVE_ON, out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_csv_binding(ctx, "no_such_file.csv", ',', 1, 0, out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_json_binding(ctx, "no_such_file.json", out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_arrow_binding(ctx, "no_such_file.arrow", out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "");
    /* A Parquet file is not an Arrow IPC file: refused by name, at bind. */
    CHECK(p_komira_arrow_binding(ctx, "two_columns.parquet", out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    {
        char refused[512];
        CHECK(strcmp(last_error_text(ctx, refused, sizeof refused),
                     "arrow ipc: 'two_columns.parquet' is not an Arrow IPC file (it does not start and end with ARROW1); an Arrow IPC stream is not read") == 0);
    }
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "");
    CHECK(p_komira_arrow_binding(ctx, NULL, out, sizeof out, &out_len) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_arrow_binding(NULL, "two_columns.parquet", out, sizeof out, &out_len) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_orc_binding(ctx, "no_such_file.orc", out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "SQL_BIND_ERROR");
    /* A Parquet file is not ORC: its footer cannot be read, refused naming the path, at bind. */
    CHECK(p_komira_orc_binding(ctx, "two_columns.parquet", out, sizeof out, &out_len) == KOMIRA_ERR_ENGINE);
    {
        char refused[512];
        CHECK(starts_with(last_error_text(ctx, refused, sizeof refused),
                          "SQL bind error: read_orc('two_columns.parquet') cannot read the file's footer: "));
    }
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "SQL_BIND_ERROR");
    CHECK(p_komira_orc_binding(ctx, NULL, out, sizeof out, &out_len) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_orc_binding(NULL, "two_columns.parquet", out, sizeof out, &out_len) == KOMIRA_ERR_NULL_CTX);

    /* The input bound is the header's: one byte over is refused before any read. */
    static const uint8_t plan[1] = {0};
    CHECK(p_komira_plan_render(ctx, plan, (uint64_t)KOMIRA_MAX_INPUT_BYTES + 1, out, sizeof out, &out_len) == KOMIRA_ERR_TOO_LARGE);
    CHECK(p_komira_plan_render(ctx, plan, UINT64_MAX, out, sizeof out, &out_len) == KOMIRA_ERR_TOO_LARGE);
    CHECK(p_komira_plan_render(ctx, NULL, 0, NULL, 0, NULL) == KOMIRA_ERR_NULL_ARG);

    /* A credential through the header's constants: defined, then one sealed
       without its secret is the engine's refusal, named in the last error. */
    int32_t id = -7;
    static const char key_id[] = "AKIDDRIVER";
    static const char secret[] = "driver-secret";
    CHECK(p_komira_credential_add(ctx, KOMIRA_CRED_AWS_KEYS, "raw-etl", &id) == KOMIRA_OK && id > 0);
    CHECK(p_komira_credential_set(ctx, id, KOMIRA_FIELD_KEY_ID, (const uint8_t *)key_id, sizeof key_id - 1) == KOMIRA_OK);
    CHECK(p_komira_credential_set(ctx, id, KOMIRA_FIELD_SECRET, (const uint8_t *)secret, sizeof secret - 1) == KOMIRA_OK);
    CHECK(p_komira_credential_seal(ctx, id, KOMIRA_BIND_SESSION) == KOMIRA_OK);
    CHECK(p_komira_credential_add(ctx, KOMIRA_CRED_AWS_KEYS, "raw-etl", &id) == KOMIRA_OK);
    CHECK(p_komira_credential_set(ctx, id, KOMIRA_FIELD_KEY_ID, (const uint8_t *)key_id, sizeof key_id - 1) == KOMIRA_OK);
    CHECK(p_komira_credential_seal(ctx, id, KOMIRA_BIND_SESSION) == KOMIRA_ERR_ENGINE);
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "CREDENTIALS_INVALID");
    static const char named[] = "CREDENTIALS_INVALID: seal credential=raw-etl: AwsKeys needs secret=";
    memset(text, 0, sizeof text);
    CHECK(p_komira_last_error(ctx, text, sizeof text, &again) == KOMIRA_OK);
    CHECK(again == sizeof named - 1 && memcmp(text, named, sizeof named - 1) == 0);
    /* NULL context, NULL out_id, NULL value with a length, a length past the bound. */
    int32_t untouched = -7;
    CHECK(p_komira_credential_add(NULL, KOMIRA_CRED_AWS_KEYS, "raw-etl", &untouched) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_credential_add(ctx, KOMIRA_CRED_AWS_KEYS, "raw-etl", NULL) == KOMIRA_ERR_NULL_ARG);
    CHECK(untouched == -7);
    CHECK(p_komira_credential_set(ctx, 1, KOMIRA_FIELD_SECRET, NULL, 4) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_credential_set(ctx, 1, KOMIRA_FIELD_SECRET, plan, (uint64_t)KOMIRA_MAX_INPUT_BYTES + 1) == KOMIRA_ERR_TOO_LARGE);
    CHECK(p_komira_credential_seal(NULL, 1, KOMIRA_BIND_SESSION) == KOMIRA_ERR_NULL_CTX);
    /* A refusal of a NULL argument has no step and no code. */
    CHECK(p_komira_credential_add(ctx, KOMIRA_CRED_AWS_KEYS, "raw-etl", NULL) == KOMIRA_ERR_NULL_ARG);
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");
    /* A NULL out_buf with a code to write is -2. */
    CHECK(p_komira_parquet_schema(ctx, "no_such_file.parquet", NULL, 0, &again) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_credential_seal(ctx, 99, KOMIRA_BIND_SESSION) == KOMIRA_ERR_ENGINE);
    CHECK(p_komira_last_error_code(ctx, NULL, 19, &again) == KOMIRA_ERR_NULL_ARG);
    CHECK(again == 19);

    p_komira_ctx_free(ctx);
    p_komira_ctx_free(other);
    p_komira_ctx_free(NULL);

    csv_skip_cases();
    options_cases();
    plan_stream_cases();
    plan_run_cases();
    binding_cases();
    bound_source_cases();
    return failures == 0 ? 0 : 1;
}
