/* The plan cases of komira_plan_stream, part of the C driver abi_driver.c.
 *
 * abi_driver.c includes this file once, after its own helpers (CHECK, the
 * bound function pointers, struct answer, read_answer, last_error_text,
 * expect_error_step_code, starts_with and write_file), and calls
 * plan_stream_cases() from main. It is a header only in name: it holds the
 * definitions, and nothing else includes it.
 *
 * The driver encodes a WirePlanEnvelope by hand (src/plan_proto/plan.proto),
 * a scan of a Parquet file whose schema is the bytes komira_parquet_schema
 * answers, runs it on a context that binds nothing, and holds the answer to
 * the rows it knows the file holds. The file of three rows is written through
 * the plan door too: a scan of a CSV file (its WireScanBinding is
 * komira_csv_binding's answer) carrying a write target. Each refusal's step
 * (komira_last_error_step) is held: KOMIRA_STEP_LOWER for a plan refused at
 * lower, KOMIRA_STEP_NONE for one refused at decode or for its arguments; a
 * plan that answers leaves no step and no code. */
#ifndef KOMIRA_ABI_DRIVER_PLAN_CASES_H
#define KOMIRA_ABI_DRIVER_PLAN_CASES_H

/* A growable byte string, for the protobuf bytes of a plan. */
struct buf {
    uint8_t *p;
    size_t n, cap;
};

static void buf_put(struct buf *b, const void *src, size_t n) {
    if (b->n + n > b->cap) {
        b->cap = (b->n + n) * 2 + 64;
        b->p = realloc(b->p, b->cap);
        if (b->p == NULL) abort();
    }
    if (n) memcpy(b->p + b->n, src, n);
    b->n += n;
}

static void put_varint(struct buf *b, uint64_t v) {
    uint8_t c;
    do {
        c = v & 0x7f;
        v >>= 7;
        if (v) c |= 0x80;
        buf_put(b, &c, 1);
    } while (v);
}

/* A field of wire type 0 (varint). */
static void put_uint(struct buf *b, unsigned field, uint64_t v) {
    put_varint(b, (uint64_t)field << 3);
    put_varint(b, v);
}

/* A field of wire type 2 (length-delimited). */
static void put_bytes(struct buf *b, unsigned field, const void *src, size_t n) {
    put_varint(b, ((uint64_t)field << 3) | 2);
    put_varint(b, n);
    buf_put(b, src, n);
}

/* The WirePlan (src/plan_proto/plan.proto) of a scan of the Parquet file
   `path` whose WireSchema bytes are `schema`: WirePlan{2 output_schema,
   4 scan}, WireScanNode{1 source, 2 has_schema, 3 schema, 10 source_kind
   (1, columnar)}, WireScanSource{1 parquet}, WireParquetSource{1 paths,
   2 schema, 10 fs_is_local}. The scan's output is its file's schema. */
static void scan_plan(struct buf *plan, const char *path, const uint8_t *schema, size_t schema_len) {
    struct buf pq = {0}, src = {0}, scan = {0};
    put_bytes(&pq, 1, path, strlen(path));
    put_bytes(&pq, 2, schema, schema_len);
    put_uint(&pq, 10, 1);
    put_bytes(&src, 1, pq.p, pq.n);
    put_bytes(&scan, 1, src.p, src.n);
    put_uint(&scan, 2, 1);
    put_bytes(&scan, 3, schema, schema_len);
    put_uint(&scan, 10, 1);
    put_bytes(plan, 2, schema, schema_len);
    put_bytes(plan, 4, scan.p, scan.n);
    free(pq.p);
    free(src.p);
    free(scan.p);
}

/* The WirePlanEnvelope of a scan of the Parquet file `path` whose WireSchema
   bytes are `schema`, declaring `version`: WirePlanEnvelope{1 format_version,
   2 plan}. */
static void scan_envelope(struct buf *out, uint64_t version, const char *path,
                          const uint8_t *schema, size_t schema_len) {
    struct buf plan = {0};
    scan_plan(&plan, path, schema, schema_len);
    put_uint(out, 1, version);
    put_bytes(out, 2, plan.p, plan.n);
    free(plan.p);
}

/* The WirePlanEnvelope of the distinct rows of a scan of the Parquet file
   `path` (the plan of scan_envelope, under WirePlan{2 output_schema,
   11 distinct}, WireDistinctNode{3 child}, no column list: every column).
   A hash aggregation holds the rows it has seen, so a memory budget is
   charged by it. */
static void distinct_envelope(struct buf *out, uint64_t version, const char *path,
                              const uint8_t *schema, size_t schema_len) {
    struct buf scan = {0}, distinct = {0}, plan = {0};
    scan_plan(&scan, path, schema, schema_len);
    put_bytes(&distinct, 3, scan.p, scan.n);
    put_bytes(&plan, 2, schema, schema_len);
    put_bytes(&plan, 11, distinct.p, distinct.n);
    put_uint(out, 1, version);
    put_bytes(out, 2, plan.p, plan.n);
    free(scan.p);
    free(distinct.p);
    free(plan.p);
}

/* The WireSchema bytes of the Parquet file `path` (komira_parquet_schema, by
   the two-call protocol), in `b`; 0, or -1 after printing why. */
static int schema_bytes(komira_handle ctx, const char *path, struct buf *b) {
    uint64_t len = 0, again = 0;
    if (p_komira_parquet_schema(ctx, path, NULL, 0, &len) != KOMIRA_ERR_BUFFER_TOO_SMALL || len == 0) {
        fprintf(stderr, "FAIL: komira_parquet_schema of %s gave no length\n", path);
        return -1;
    }
    b->n = 0;
    if (b->cap < len) {
        b->cap = len;
        b->p = realloc(b->p, len);
        if (b->p == NULL) abort();
    }
    if (p_komira_parquet_schema(ctx, path, b->p, len, &again) != KOMIRA_OK || again != len) {
        fprintf(stderr, "FAIL: komira_parquet_schema of %s\n", path);
        return -1;
    }
    b->n = len;
    return 0;
}

/* One varint of msg[0..n) at *i, into *v; 0, or -1 when the bytes end first. */
static int read_varint(const uint8_t *msg, size_t n, size_t *i, uint64_t *v) {
    *v = 0;
    for (int shift = 0; shift < 70 && *i < n; shift += 7) {
        uint8_t c = msg[(*i)++];
        *v |= (uint64_t)(c & 0x7f) << shift;
        if ((c & 0x80) == 0) return 0;
    }
    return -1;
}

/* The first field numbered `field` of the protobuf message msg[0..n): a
   varint field's value in *value, a length-delimited field's bytes in *bytes
   and *len. 0, or -1 when there is none or the message is cut short. */
static int proto_field(const uint8_t *msg, size_t n, unsigned field, const uint8_t **bytes, size_t *len,
                       uint64_t *value) {
    size_t i = 0;
    while (i < n) {
        uint64_t tag = 0, v = 0, l = 0;
        const uint8_t *data = NULL;
        if (read_varint(msg, n, &i, &tag) != 0) return -1;
        switch (tag & 7) {
        case 0:
            if (read_varint(msg, n, &i, &v) != 0) return -1;
            break;
        case 1:
            if (n - i < 8) return -1;
            i += 8;
            break;
        case 2:
            if (read_varint(msg, n, &i, &l) != 0 || l > n - i) return -1;
            data = msg + i;
            i += (size_t)l;
            break;
        case 5:
            if (n - i < 4) return -1;
            i += 4;
            break;
        default:
            return -1;
        }
        if ((tag >> 3) == field) {
            *bytes = data;
            *len = (size_t)l;
            *value = v;
            return 0;
        }
    }
    return -1;
}

/* The WireScanBinding bytes of the CSV file `path` (komira_csv_binding with a
   comma, a header and inferred types, by the two-call protocol), in `b`; 0, or
   -1 after printing why. */
static int csv_binding_of(komira_handle ctx, const char *path, struct buf *b) {
    uint64_t len = 0, again = 0;
    if (p_komira_csv_binding(ctx, path, ',', 1, 0, NULL, 0, &len) != KOMIRA_ERR_BUFFER_TOO_SMALL || len == 0) {
        fprintf(stderr, "FAIL: komira_csv_binding of %s gave no length\n", path);
        return -1;
    }
    b->n = 0;
    if (b->cap < len) {
        b->cap = len;
        b->p = realloc(b->p, len);
        if (b->p == NULL) abort();
    }
    if (p_komira_csv_binding(ctx, path, ',', 1, 0, b->p, len, &again) != KOMIRA_OK || again != len) {
        fprintf(stderr, "FAIL: komira_csv_binding of %s\n", path);
        return -1;
    }
    b->n = len;
    return 0;
}

/* Write a Parquet file of one BIGINT column `k` holding 1, 2 and 3 to
   `<tmp>/<name>.parquet` (left in `parquet`), through the plan door: a scan of
   the CSV file `<tmp>/<name>.csv`, written first, under a write target of one
   uncompressed Parquet file. The binding's schema and orientation are the
   scan's: WireScanBinding{5 schema, 12 orientation}, WireScanSource{2 binding}.
   The envelope declares 5, the version of a write: WirePlanEnvelope{3
   write_target}, WireWriteTarget{1 path, 2 format (1, Parquet), 3 codec (2,
   uncompressed)}. The answer is the Count of the rows written. 0, or -1 after
   printing why; every -1 is counted as a failure. */
static int write_three_rows(komira_handle ctx, const char *tmp, const char *name, char *parquet, size_t cap) {
    char csv_name[128], csv[512];
    snprintf(csv_name, sizeof csv_name, "%s.csv", name);
    snprintf(parquet, cap, "%s/%s.parquet", tmp, name);
    if (write_file(tmp, csv_name, "k\n1\n2\n3\n", csv, sizeof csv) != 0) return -1;
    struct buf binding = {0}, source = {0}, scan = {0}, plan = {0}, target = {0}, env = {0};
    const uint8_t *schema = NULL, *unused = NULL;
    size_t schema_len = 0, unused_len = 0;
    uint64_t orientation = 0, unused_value = 0;
    int rc = -1;
    if (csv_binding_of(ctx, csv, &binding) != 0) {
        failures++;
        goto done;
    }
    if (proto_field(binding.p, binding.n, 5, &schema, &schema_len, &unused_value) != 0 ||
        proto_field(binding.p, binding.n, 12, &unused, &unused_len, &orientation) != 0) {
        fprintf(stderr, "FAIL: the binding of %s has no schema or no orientation\n", csv);
        failures++;
        goto done;
    }
    put_bytes(&source, 2, binding.p, binding.n);
    put_bytes(&scan, 1, source.p, source.n);
    put_uint(&scan, 2, 1);
    put_bytes(&scan, 3, schema, schema_len);
    put_uint(&scan, 10, orientation);
    put_bytes(&plan, 2, schema, schema_len);
    put_bytes(&plan, 4, scan.p, scan.n);
    put_bytes(&target, 1, parquet, strlen(parquet));
    put_uint(&target, 2, 1);
    put_uint(&target, 3, 2);
    put_uint(&env, 1, 5);
    put_bytes(&env, 2, plan.p, plan.n);
    put_bytes(&env, 3, target.p, target.n);
    {
        struct ArrowArrayStream out;
        struct answer a;
        memset(&out, 0, sizeof out);
        if (p_komira_plan_stream(ctx, env.p, env.n, &out) != KOMIRA_OK) {
            char text[512];
            fprintf(stderr, "FAIL: writing %s: %s\n", parquet, last_error_text(ctx, text, sizeof text));
            failures++;
        } else if (read_answer(&out, &a) != 0) {
            failures++;
        } else {
            CHECK(a.n_fields == 1 && strcmp(a.names[0], "Count") == 0 && strcmp(a.formats[0], "l") == 0);
            CHECK(a.rows == 1 && a.n_values == 1 && a.values[0] == 3);
            rc = 0;
        }
    }
done:
    free(binding.p);
    free(source.p);
    free(scan.p);
    free(plan.p);
    free(target.p);
    free(env.p);
    return rc;
}

/* Two answers are the same: fields (name, format, flags), rows and the values
   of the first column. */
static int same_answer(const struct answer *a, const struct answer *b) {
    if (a->n_fields != b->n_fields || a->rows != b->rows || a->n_values != b->n_values) return 0;
    for (int64_t i = 0; i < a->n_fields; i++) {
        if (strcmp(a->names[i], b->names[i]) != 0 || strcmp(a->formats[i], b->formats[i]) != 0 ||
            a->flags[i] != b->flags[i])
            return 0;
    }
    for (int64_t i = 0; i < a->n_values; i++) {
        if (a->values[i] != b->values[i]) return 0;
    }
    return 1;
}

/* `komira_plan_stream(ctx, plan, len, ...)` refused with `want`: *out is left
   as the driver wrote it, and the last error is `error` when `exact`, or
   starts with it. Then the good plan `good` on the same context answers
   `expect`. */
static void expect_plan_refused(komira_handle ctx, const uint8_t *plan, uint64_t len, int32_t want,
                                const char *error, int exact, int32_t step, const struct buf *good,
                                const struct answer *expect) {
    struct ArrowArrayStream out, before;
    memset(&out, 0xAB, sizeof out);
    memcpy(&before, &out, sizeof out);
    char text[512];
    int32_t rc = p_komira_plan_stream(ctx, plan, len, &out);
    if (rc != want) fprintf(stderr, "FAIL: komira_plan_stream returned %d, want %d\n", rc, want);
    CHECK(rc == want);
    CHECK(memcmp(&out, &before, sizeof out) == 0);
    const char *got = last_error_text(ctx, text, sizeof text);
    int ok = exact ? strcmp(got, error) == 0 : starts_with(got, error);
    if (!ok) fprintf(stderr, "FAIL: last error '%s', want '%s'%s\n", got, error, exact ? "" : "...");
    CHECK(ok);
    int32_t got_step = p_komira_last_error_step(ctx);
    if (got_step != step) fprintf(stderr, "FAIL: last error step %d, want %d\n", got_step, step);
    CHECK(got_step == step);
    struct answer a;
    CHECK(p_komira_plan_stream(ctx, good->p, good->n, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &a) == 0 && same_answer(&a, expect));
    /* A plan that answers clears the error, its step and its code. */
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");
}

/* The plan cases of komira_plan_stream. */
static void plan_stream_cases(void) {
    const char *tmp = getenv("TEST_TMPDIR");
    CHECK(tmp != NULL && tmp[0] != 0);
    if (tmp == NULL) return;
    komira_handle ctx = p_komira_ctx_new();
    CHECK(ctx != NULL);
    if (ctx == NULL) return;
    struct ArrowArrayStream out;
    struct answer by_plan;
    char text[512], parquet[512];
    struct buf schema = {0}, plan = {0};

    /* A Parquet file of three rows, written through the plan door: the answer
       of the write is the BIGINT Count of the rows written. */
    CHECK(write_three_rows(ctx, tmp, "plan_three", parquet, sizeof parquet) == 0);

    /* A scan of it, run on a context that binds nothing, answers the column
       k, BIGINT, and the rows 1, 2 and 3. */
    CHECK(schema_bytes(ctx, parquet, &schema) == 0);
    scan_envelope(&plan, 4, parquet, schema.p, schema.n);
    memset(&out, 0, sizeof out);
    CHECK(p_komira_plan_stream(ctx, plan.p, plan.n, &out) == KOMIRA_OK);
    CHECK(out.release != NULL);
    uint64_t len = 99;
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_OK && len == 0);
    CHECK(read_answer(&out, &by_plan) == 0);
    CHECK(by_plan.n_fields == 1 && strcmp(by_plan.names[0], "k") == 0 && strcmp(by_plan.formats[0], "l") == 0);
    CHECK(by_plan.rows == 3 && by_plan.n_values == 3 && by_plan.values[0] == 1 && by_plan.values[1] == 2 &&
          by_plan.values[2] == 3);

    /* The no-row fixture: its two columns cross with no row, the BIGINT `i64`
       and the nullable string `s`. */
    {
        struct buf two_schema = {0}, two = {0};
        struct answer two_plan;
        CHECK(schema_bytes(ctx, "two_columns.parquet", &two_schema) == 0);
        scan_envelope(&two, 4, "two_columns.parquet", two_schema.p, two_schema.n);
        CHECK(p_komira_plan_stream(ctx, two.p, two.n, &out) == KOMIRA_OK);
        CHECK(read_answer(&out, &two_plan) == 0);
        CHECK(two_plan.n_fields == 2);
        CHECK(strcmp(two_plan.names[0], "i64") == 0 && strcmp(two_plan.formats[0], "l") == 0);
        CHECK(strcmp(two_plan.names[1], "s") == 0 && strcmp(two_plan.formats[1], "u") == 0);
        CHECK((two_plan.flags[1] & ARROW_FLAG_NULLABLE) != 0);
        CHECK(two_plan.rows == 0);
        free(two_schema.p);
        free(two.p);
    }

    /* Refusals: *out untouched, the reason in the last error, and the context
       runs the plan again. Bytes that are text are not a plan. */
    static const char select1[] = "SELECT 1 AS n";
    static const uint8_t garbage[3] = {0xFF, 0x00, 0x01};
    expect_plan_refused(ctx, (const uint8_t *)select1, sizeof select1 - 1, KOMIRA_ERR_ENGINE, "decode: ", 0, KOMIRA_STEP_NONE,
                        &plan, &by_plan);
    expect_plan_refused(ctx, garbage, sizeof garbage, KOMIRA_ERR_ENGINE, "decode: ", 0, KOMIRA_STEP_NONE, &plan, &by_plan);
    {
        /* A version this build does not speak. */
        struct buf v3 = {0};
        scan_envelope(&v3, 3, parquet, schema.p, schema.n);
        expect_plan_refused(ctx, v3.p, v3.n, KOMIRA_ERR_ENGINE, "decode: ", 0, KOMIRA_STEP_NONE, &plan, &by_plan);
        free(v3.p);
    }
    {
        /* A scan of a file that is not there is refused when it is lowered. */
        char missing[512];
        struct buf gone = {0};
        snprintf(missing, sizeof missing, "%s/plan_missing.parquet", tmp);
        scan_envelope(&gone, 4, missing, schema.p, schema.n);
        CHECK(p_komira_plan_stream(ctx, gone.p, gone.n, &out) == KOMIRA_ERR_ENGINE);
        CHECK(strstr(last_error_text(ctx, text, sizeof text), "plan_missing.parquet") != NULL);
        expect_plan_refused(ctx, gone.p, gone.n, KOMIRA_ERR_ENGINE, "lower: ", 0, KOMIRA_STEP_LOWER, &plan, &by_plan);
        free(gone.p);
    }
    expect_plan_refused(ctx, NULL, plan.n, KOMIRA_ERR_NULL_ARG, "komira_plan_stream: plan or out is NULL", 1, KOMIRA_STEP_NONE,
                        &plan, &by_plan);
    {
        char msg[128];
        snprintf(msg, sizeof msg, "komira_plan_stream: plan_len is above %llu bytes",
                 (unsigned long long)KOMIRA_MAX_INPUT_BYTES);
        /* The pointer is a 3-byte buffer: a length past the bound is refused
           before any byte is read. */
        expect_plan_refused(ctx, garbage, (uint64_t)KOMIRA_MAX_INPUT_BYTES + 1, KOMIRA_ERR_TOO_LARGE, msg, 1, KOMIRA_STEP_NONE, &plan,
                            &by_plan);
        expect_plan_refused(ctx, garbage, UINT64_MAX, KOMIRA_ERR_TOO_LARGE, msg, 1, KOMIRA_STEP_NONE, &plan, &by_plan);
    }
    {
        /* Exactly the bound is read: being garbage, it is the decoder's -3. */
        uint8_t *big = malloc((size_t)KOMIRA_MAX_INPUT_BYTES);
        CHECK(big != NULL);
        if (big != NULL) {
            memset(big, 0xFF, (size_t)KOMIRA_MAX_INPUT_BYTES);
            expect_plan_refused(ctx, big, (uint64_t)KOMIRA_MAX_INPUT_BYTES, KOMIRA_ERR_ENGINE, "decode: ", 0, KOMIRA_STEP_NONE, &plan,
                                &by_plan);
            free(big);
        }
    }
    struct ArrowArrayStream untouched;
    memset(&untouched, 0xAB, sizeof untouched);
    CHECK(p_komira_plan_stream(NULL, plan.p, plan.n, &untouched) == KOMIRA_ERR_NULL_CTX);
    CHECK(p_komira_plan_stream(ctx, plan.p, plan.n, NULL) == KOMIRA_ERR_NULL_ARG);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), "komira_plan_stream: plan or out is NULL") == 0);
    {
        uint8_t sentinel[sizeof untouched];
        memset(sentinel, 0xAB, sizeof sentinel);
        CHECK(memcmp(&untouched, sentinel, sizeof sentinel) == 0);
    }

    /* A stream outlives its context. */
    CHECK(p_komira_plan_stream(ctx, plan.p, plan.n, &out) == KOMIRA_OK);
    p_komira_ctx_free(ctx);
    CHECK(read_answer(&out, &by_plan) == 0 && by_plan.rows == 3 && by_plan.n_values == 3 && by_plan.values[0] == 1 &&
          by_plan.values[2] == 3);
    free(schema.p);
    free(plan.p);
}

#endif /* KOMIRA_ABI_DRIVER_PLAN_CASES_H */
