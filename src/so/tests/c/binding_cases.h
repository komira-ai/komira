/* The cases of komira_bind_source and komira_bound_source, part of the C
 * driver abi_driver.c.
 *
 * abi_driver.c includes this file once, after plan_cases.h, and calls
 * binding_cases() and bound_source_cases() from main. They use what the driver
 * and plan_cases.h define (CHECK, the bound function pointers, last_error_text,
 * expect_error_step_code, write_file, write_three_rows and the struct buf
 * writers put_bytes and buf_put); nothing else includes it.
 *
 * The driver encodes a WireBoundSource (src/plan_proto/bound_source.proto) by
 * hand, WireBoundSource{1 files}, WireFileSource{1 location}, with the path of
 * a local Parquet file: two_columns.parquet, staged beside the driver, and a
 * three-row file it writes through the plan door. It binds a name with
 * komira_bind_source and reads the binding back with komira_bound_source,
 * which answers the WireParquetSource of the name's file; binding a name again
 * replaces the source, so the second file's path is the answer. Each refusal
 * is held to its status, its last error word for word, its step and its code,
 * and to leaving the earlier binding as it was. */
#ifndef KOMIRA_ABI_DRIVER_BINDING_CASES_H
#define KOMIRA_ABI_DRIVER_BINDING_CASES_H

/* The bytes of WireBoundSource{files{location = path}}, in `out`. */
static void files_source(struct buf *out, const char *path) {
    struct buf file = {0};
    put_bytes(&file, 1, path, strlen(path));
    put_bytes(out, 1, file.p, file.n);
    free(file.p);
}

/* Whether `hay[0..n)` holds the bytes of `needle`. */
static int holds(const uint8_t *hay, uint64_t n, const char *needle) {
    size_t m = strlen(needle);
    for (uint64_t i = 0; i + m <= n; i++)
        if (memcmp(hay + i, needle, m) == 0) return 1;
    return 0;
}

/* The source bound as `name` answers the path `want` (and not `other`). */
static void expect_bound_path(komira_handle ctx, const char *name, const char *want, const char *other) {
    uint8_t got[4096];
    uint64_t n = 0;
    int32_t rc = p_komira_bound_source(ctx, name, got, sizeof got, &n);
    if (rc != KOMIRA_OK) fprintf(stderr, "FAIL: komira_bound_source of %s returned %d\n", name, rc);
    CHECK(rc == KOMIRA_OK);
    if (rc != KOMIRA_OK) return;
    CHECK(holds(got, n, want));
    CHECK(!holds(got, n, other));
}

/* `komira_bind_source(ctx, name, src, n, scope)` is refused with the engine's
   -3: the last error is `error` word for word, with step bind and code `code`. */
static void expect_bind_refused(komira_handle ctx, const char *name, const uint8_t *src, uint64_t n, int32_t scope,
                                const char *error, const char *code) {
    char text[512];
    int32_t rc = p_komira_bind_source(ctx, name, src, n, scope);
    if (rc != KOMIRA_ERR_ENGINE) fprintf(stderr, "FAIL: the binding returned %d, want %d\n", rc, KOMIRA_ERR_ENGINE);
    CHECK(rc == KOMIRA_ERR_ENGINE);
    const char *got = last_error_text(ctx, text, sizeof text);
    if (strcmp(got, error) != 0) fprintf(stderr, "FAIL: last error '%s', want '%s'\n", got, error);
    CHECK(strcmp(got, error) == 0);
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, code);
}

/* Every case of komira_bind_source. */
static void binding_cases(void) {
    const char *tmp = getenv("TEST_TMPDIR");
    CHECK(tmp != NULL && tmp[0] != 0);
    if (tmp == NULL) return;
    komira_handle ctx = p_komira_ctx_new();
    CHECK(ctx != NULL);
    if (ctx == NULL) return;
    char text[512], three[512], missing[512];

    /* The two sources: the fixture of no row, and a file of three rows. */
    CHECK(write_three_rows(ctx, tmp, "bound_three", three, sizeof three) == 0);
    struct buf fixture = {0}, rows = {0};
    files_source(&fixture, "two_columns.parquet");
    files_source(&rows, three);

    /* A local file source binds, and its file is read back by name (found
       without regard to case). */
    CHECK(p_komira_bind_source(ctx, "bound", fixture.p, fixture.n, KOMIRA_BIND_SESSION) == KOMIRA_OK);
    uint64_t len = 99;
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_OK && len == 0);
    expect_bound_path(ctx, "bound", "two_columns.parquet", "bound_three.parquet");
    expect_bound_path(ctx, "BOUND", "two_columns.parquet", "bound_three.parquet");

    /* Binding the name again replaces the source: the second file answers. */
    CHECK(p_komira_bind_source(ctx, "bound", rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_OK);
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_OK && len == 0);
    expect_bound_path(ctx, "bound", "bound_three.parquet", "two_columns.parquet");
    /* ... and back to the first. */
    CHECK(p_komira_bind_source(ctx, "bound", fixture.p, fixture.n, KOMIRA_BIND_SESSION) == KOMIRA_OK);
    expect_bound_path(ctx, "bound", "two_columns.parquet", "bound_three.parquet");
    CHECK(p_komira_bind_source(ctx, "bound", rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_OK);

    /* A NULL context is -1; a NULL name or source is -2 with its named last
       error and neither step nor code. */
    CHECK(p_komira_bind_source(NULL, "bound", rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_bind_source(NULL, NULL, NULL, 0, 0) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_bind_source(ctx, NULL, rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_ERR_NULL_ARG);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "komira_bind_source: name or source is NULL") == 0);
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");
    CHECK(p_komira_bind_source(ctx, "bound", NULL, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_ERR_NULL_ARG);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "komira_bind_source: name or source is NULL") == 0);
    CHECK(p_komira_bind_source(ctx, "bound", NULL, 0, KOMIRA_BIND_SESSION) == KOMIRA_ERR_NULL_ARG);

    /* A length above the bound is -5, before any read of the source. */
    CHECK(p_komira_bind_source(ctx, "bound", rows.p, (uint64_t)KOMIRA_MAX_INPUT_BYTES + 1, KOMIRA_BIND_SESSION) ==
          KOMIRA_ERR_TOO_LARGE);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "komira_bind_source: source_len is above 67108864 bytes") == 0);
    CHECK(p_komira_bind_source(ctx, "bound", rows.p, UINT64_MAX, KOMIRA_BIND_SESSION) == KOMIRA_ERR_TOO_LARGE);

    /* The engine's refusals, each leaving the source `bound` as it was. */
    static const uint8_t tag_only[1] = {0x0A};
    static const uint8_t none[1] = {0};
    expect_bind_refused(ctx, "bound", fixture.p, fixture.n, 2,
                        "BIND_SCOPE_UNSUPPORTED: bind_source scope=2: only KOMIRA_BIND_SESSION (1) binds a source",
                        "BIND_SCOPE_UNSUPPORTED");
    expect_bind_refused(ctx, "", fixture.p, fixture.n, KOMIRA_BIND_SESSION, "TABLE_NAME_EMPTY: a table name must not be empty",
                        "TABLE_NAME_EMPTY");
    expect_bind_refused(ctx, "bound", tag_only, sizeof tag_only, KOMIRA_BIND_SESSION,
                        "BIND_SOURCE_MALFORMED: bind_source name=bound: the source is not a komira.plan.v1.WireBoundSource",
                        "BIND_SOURCE_MALFORMED");
    expect_bind_refused(ctx, "bound", none, 0, KOMIRA_BIND_SESSION,
                        "BIND_SOURCE_MALFORMED: bind_source name=bound: the source names no kind", "BIND_SOURCE_MALFORMED");
    {
        struct buf gone = {0};
        snprintf(missing, sizeof missing, "%s/no_such_file.parquet", tmp);
        files_source(&gone, missing);
        CHECK(p_komira_bind_source(ctx, "bound", gone.p, gone.n, KOMIRA_BIND_SESSION) == KOMIRA_ERR_ENGINE);
        CHECK(last_error_text(ctx, text, sizeof text)[0] != 0);
        CHECK(p_komira_last_error_step(ctx) == KOMIRA_STEP_BIND);
        free(gone.p);
    }
    expect_bound_path(ctx, "bound", "bound_three.parquet", "two_columns.parquet");

    /* A name that is not UTF-8 is refused before the source is read. */
    CHECK(p_komira_bind_source(ctx, "b\xff", rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_ERR_ENGINE);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "a string argument is not valid UTF-8") == 0);

    /* A good call after a refusal leaves no error. */
    CHECK(p_komira_bind_source(ctx, "bound", rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_OK);
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_OK && len == 0);
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");

    free(fixture.p);
    free(rows.p);
    p_komira_ctx_free(ctx);
}

/* komira_bound_source: the WireParquetSource of a bound name, in the two-call
   protocol. A local binding answers its file's path, an unbound name is refused
   with its named error, and the NULLs are -1 and -2. */
static void bound_source_cases(void) {
    const char *tmp = getenv("TEST_TMPDIR");
    CHECK(tmp != NULL && tmp[0] != 0);
    if (tmp == NULL) return;
    komira_handle ctx = p_komira_ctx_new();
    CHECK(ctx != NULL);
    if (ctx == NULL) return;
    char text[512], three[512];
    uint8_t out[4096];
    uint64_t len = 0;
    CHECK(write_three_rows(ctx, tmp, "bound_source", three, sizeof three) == 0);
    struct buf rows = {0};
    files_source(&rows, three);
    CHECK(p_komira_bind_source(ctx, "rows", rows.p, rows.n, KOMIRA_BIND_SESSION) == KOMIRA_OK);

    /* A local binding answers its source: the file's name. The name is found
       without regard to case. */
    CHECK(p_komira_bound_source(ctx, "rows", out, sizeof out, &len) == KOMIRA_OK);
    CHECK(len > 0 && len < sizeof out && holds(out, len, "bound_source.parquet"));
    uint64_t again = 0;
    CHECK(p_komira_bound_source(ctx, "ROWS", out, sizeof out, &again) == KOMIRA_OK && again == len);

    /* The two-call protocol: capacity 0 and one byte short give -4 and the
       length. */
    uint64_t need = 0;
    CHECK(p_komira_bound_source(ctx, "rows", NULL, 0, &need) == KOMIRA_ERR_BUFFER_TOO_SMALL && need == len);
    need = 0;
    CHECK(p_komira_bound_source(ctx, "rows", out, len - 1, &need) == KOMIRA_ERR_BUFFER_TOO_SMALL && need == len);

    /* A name nothing bound is -3 at step bind with its code. */
    CHECK(p_komira_bound_source(ctx, "nope", out, sizeof out, &len) == KOMIRA_ERR_ENGINE);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text),
                 "BIND_NAME_UNBOUND: no source is bound to 'nope'; no name is bound; bind the name first") == 0);
    expect_error_step_code(ctx, KOMIRA_STEP_BIND, "BIND_NAME_UNBOUND");
    CHECK(p_komira_bound_source(ctx, "b\xff", out, sizeof out, &len) == KOMIRA_ERR_ENGINE);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "a string argument is not valid UTF-8") == 0);

    /* A NULL context is -1; a NULL name or out_len is -2 with the named last
       error. */
    CHECK(p_komira_bound_source(NULL, "rows", out, sizeof out, &len) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_bound_source(ctx, NULL, out, sizeof out, &len) == KOMIRA_ERR_NULL_ARG);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "komira_bound_source: name or out_len is NULL") == 0);
    CHECK(p_komira_bound_source(ctx, "rows", out, sizeof out, NULL) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_bound_source(ctx, "rows", NULL, sizeof out, &len) == KOMIRA_ERR_NULL_ARG);

    free(rows.p);
    p_komira_ctx_free(ctx);
}

#endif
