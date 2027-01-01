/* The run-handle cases of komira_plan_stream_run, part of the C driver
 * abi_driver.c.
 *
 * abi_driver.c includes this file once, after plan_cases.h (struct buf,
 * scan_envelope, schema_bytes, same_answer) and its own helpers (CHECK, the
 * bound function pointers, struct answer, read_answer, last_error_text,
 * expect_error_step_code, starts_with, cancelled_text, progress_of), and calls
 * plan_run_cases() from main. It is a header only in name: it holds the
 * definitions, and nothing else includes it.
 *
 * They hold komira_plan_stream_run to the run handle's contract: a
 * WirePlanEnvelope encoded by hand (a scan of a Parquet file) on a context
 * that binds nothing. No check depends on how long anything
 * takes: a reading taken while a run is in flight is held only to what every
 * reading must satisfy, and a cancel racing a run may land before or after its
 * last check, so either outcome is accepted and each is checked whole. The NULL
 * arguments of the handle's calls are held too: komira_run_cancel(NULL), and
 * komira_run_progress with a NULL run, done or total, are KOMIRA_ERR_NULL_ARG
 * and write nothing, and komira_run_free(NULL) is ignored. */
#ifndef KOMIRA_ABI_DRIVER_PLAN_RUN_CASES_H
#define KOMIRA_ABI_DRIVER_PLAN_RUN_CASES_H

static const char plan_run_null_text[] = "komira_plan_stream_run: plan, run or out is NULL";

/* `komira_plan_stream_run(ctx, plan, len, run, ...)` refused with `want`:
   *out is left as the driver wrote it, the last error is `error` when `exact`
   or starts with it, with step `step`, and the progress of `run` (unless
   NULL) is what it was. */
static void expect_plan_run_refused(komira_handle ctx, const uint8_t *plan, uint64_t len, komira_handle run,
                                    int32_t want, const char *error, int exact, int32_t step) {
    struct ArrowArrayStream out, before;
    memset(&out, 0xAB, sizeof out);
    memcpy(&before, &out, sizeof out);
    char text[512];
    uint64_t done_before = 0, total_before = 0, done = 0, total = 0;
    if (run != NULL) progress_of(run, &done_before, &total_before);
    int32_t rc = p_komira_plan_stream_run(ctx, plan, len, run, &out);
    if (rc != want) fprintf(stderr, "FAIL: komira_plan_stream_run returned %d, want %d\n", rc, want);
    CHECK(rc == want);
    CHECK(memcmp(&out, &before, sizeof out) == 0);
    const char *got = last_error_text(ctx, text, sizeof text);
    int ok = exact ? strcmp(got, error) == 0 : starts_with(got, error);
    if (!ok) fprintf(stderr, "FAIL: last error '%s', want '%s'%s\n", got, error, exact ? "" : "...");
    CHECK(ok);
    CHECK(p_komira_last_error_step(ctx) == step);
    if (run == NULL) return;
    progress_of(run, &done, &total);
    CHECK(done == done_before && total == total_before);
}

/* One komira_plan_stream_run on a thread of its own. */
struct plan_job {
    komira_handle ctx;
    komira_handle run;
    const struct buf *plan;
    struct ArrowArrayStream out;
    int32_t rc;
    int finished;
};

static void *plan_job_main(void *arg) {
    struct plan_job *j = arg;
    j->rc = p_komira_plan_stream_run(j->ctx, j->plan->p, j->plan->n, j->run, &j->out);
    __atomic_store_n(&j->finished, 1, __ATOMIC_RELEASE);
    return NULL;
}

static int start_plan_job(struct plan_job *j, pthread_t *thread, komira_handle ctx, komira_handle run,
                          const struct buf *plan) {
    memset(j, 0, sizeof *j);
    memset(&j->out, 0xAB, sizeof j->out);
    j->ctx = ctx;
    j->run = run;
    j->plan = plan;
    int started = pthread_create(thread, NULL, plan_job_main, j) == 0;
    CHECK(started);
    return started;
}

/* The run handle through the plan door: cancel and progress. */
static void plan_run_cases(void) {
    const char *tmp = getenv("TEST_TMPDIR");
    CHECK(tmp != NULL && tmp[0] != 0);
    if (tmp == NULL) return;
    komira_handle ctx = p_komira_ctx_new();
    CHECK(ctx != NULL);
    if (ctx == NULL) return;
    struct ArrowArrayStream out, before;
    struct answer a, by_plan;
    char text[512];
    uint64_t done = 0, total = 0;
    struct buf schema = {0}, plan = {0}, two_schema = {0}, two = {0};

    /* A Parquet file of three rows (k = 1, 2, 3), written through the plan
       door, and the scan of it komira_plan_stream answers. */
    char parquet[512];
    CHECK(write_three_rows(ctx, tmp, "plan_run_three", parquet, sizeof parquet) == 0);
    CHECK(schema_bytes(ctx, parquet, &schema) == 0);
    scan_envelope(&plan, 4, parquet, schema.p, schema.n);
    CHECK(p_komira_plan_stream(ctx, plan.p, plan.n, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &by_plan) == 0);
    CHECK(by_plan.rows == 3 && by_plan.n_values == 3 && by_plan.values[0] == 1 && by_plan.values[2] == 3);

    /* NULL arguments: -1 for the context, untouched; -2 for the plan, the run
       or the out, with the named last error and no step; *out as written and
       the handle's progress at 0 of 0. */
    komira_handle run = p_komira_run_new();
    CHECK(run != NULL);
    if (run == NULL) return;
    /* A NULL run for komira_run_cancel, and a NULL run or slot for
       komira_run_progress, are -2 and nothing is written. */
    CHECK(p_komira_run_cancel(NULL) == KOMIRA_ERR_NULL_ARG);
    done = 7;
    total = 7;
    CHECK(p_komira_run_progress(NULL, &done, &total) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_run_progress(run, NULL, &total) == KOMIRA_ERR_NULL_ARG);
    CHECK(p_komira_run_progress(run, &done, NULL) == KOMIRA_ERR_NULL_ARG);
    CHECK(done == 7 && total == 7);
    memset(&out, 0xAB, sizeof out);
    memcpy(&before, &out, sizeof out);
    CHECK(p_komira_plan_stream_run(NULL, plan.p, plan.n, run, &out) == KOMIRA_ERR_NULL_CTX);
    CHECK(memcmp(&out, &before, sizeof out) == 0);
    expect_plan_run_refused(ctx, NULL, plan.n, run, KOMIRA_ERR_NULL_ARG, plan_run_null_text, 1, KOMIRA_STEP_NONE);
    expect_plan_run_refused(ctx, plan.p, plan.n, NULL, KOMIRA_ERR_NULL_ARG, plan_run_null_text, 1, KOMIRA_STEP_NONE);
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");
    CHECK(p_komira_plan_stream_run(ctx, plan.p, plan.n, run, NULL) == KOMIRA_ERR_NULL_ARG);
    CHECK(strcmp(last_error_text(ctx, text, sizeof text), plan_run_null_text) == 0);
    progress_of(run, &done, &total);
    CHECK(done == 0 && total == 0);

    /* A plan_len past the bound is -5 before any byte of the 3-byte buffer is
       read, and nothing is counted. */
    {
        static const uint8_t garbage[3] = {0xFF, 0x00, 0x01};
        char msg[128];
        snprintf(msg, sizeof msg, "komira_plan_stream_run: plan_len is above %llu bytes",
                 (unsigned long long)KOMIRA_MAX_INPUT_BYTES);
        expect_plan_run_refused(ctx, garbage, (uint64_t)KOMIRA_MAX_INPUT_BYTES + 1, run, KOMIRA_ERR_TOO_LARGE, msg, 1,
                                KOMIRA_STEP_NONE);
        expect_plan_run_refused(ctx, garbage, UINT64_MAX, run, KOMIRA_ERR_TOO_LARGE, msg, 1, KOMIRA_STEP_NONE);
    }

    /* A run nobody cancels answers what komira_plan_stream answers (names,
       formats, flags, rows and values), leaves no error and every segment it
       counted done; a second run given the handle doubles both counts. */
    CHECK(p_komira_plan_stream_run(ctx, plan.p, plan.n, run, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &a) == 0 && same_answer(&a, &by_plan));
    uint64_t len = 99;
    CHECK(p_komira_last_error(ctx, NULL, 0, &len) == KOMIRA_OK && len == 0);
    expect_error_step_code(ctx, KOMIRA_STEP_NONE, "");
    uint64_t first = 0;
    progress_of(run, &done, &first);
    CHECK(first > 0 && done == first);
    CHECK(p_komira_plan_stream_run(ctx, plan.p, plan.n, run, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &a) == 0 && same_answer(&a, &by_plan));
    progress_of(run, &done, &total);
    CHECK(total == 2 * first && done == total);
    /* The no-row fixture crosses with its two columns, as by komira_plan_stream. */
    CHECK(schema_bytes(ctx, "two_columns.parquet", &two_schema) == 0);
    scan_envelope(&two, 4, "two_columns.parquet", two_schema.p, two_schema.n);
    {
        struct answer two_plan, two_run;
        CHECK(p_komira_plan_stream(ctx, two.p, two.n, &out) == KOMIRA_OK);
        CHECK(read_answer(&out, &two_plan) == 0);
        CHECK(p_komira_plan_stream_run(ctx, two.p, two.n, run, &out) == KOMIRA_OK);
        CHECK(read_answer(&out, &two_run) == 0);
        CHECK(same_answer(&two_run, &two_plan) && two_run.n_fields == 2 && two_run.rows == 0);
    }

    /* Cancelled before the call (twice): -6, *out untouched, the named error
       word for word with step execute and code QUERY_CANCELLED; the run
       counted its segments and finished none. */
    CHECK(p_komira_run_cancel(run) == KOMIRA_OK);
    CHECK(p_komira_run_cancel(run) == KOMIRA_OK);
    uint64_t done_before = 0, total_before = 0;
    progress_of(run, &done_before, &total_before);
    memset(&out, 0xAB, sizeof out);
    memcpy(&before, &out, sizeof out);
    int32_t rc = p_komira_plan_stream_run(ctx, plan.p, plan.n, run, &out);
    if (rc != KOMIRA_ERR_CANCELLED) fprintf(stderr, "FAIL: a cancelled plan run returned %d\n", rc);
    CHECK(rc == KOMIRA_ERR_CANCELLED);
    CHECK(memcmp(&out, &before, sizeof out) == 0);
    const char *got = last_error_text(ctx, text, sizeof text);
    if (strcmp(got, cancelled_text) != 0) fprintf(stderr, "FAIL: last error '%s'\n", got);
    CHECK(strcmp(got, cancelled_text) == 0);
    expect_error_step_code(ctx, KOMIRA_STEP_EXECUTE, "QUERY_CANCELLED");
    progress_of(run, &done, &total);
    CHECK(done == done_before && total > total_before);

    /* A plan refused before it runs keeps its own refusal under the cancelled
       handle, and counts nothing: bytes that are not a plan at decode, a scan
       of a missing file at lower. */
    {
        static const uint8_t garbage[3] = {0xFF, 0x00, 0x01};
        char missing[512];
        struct buf gone = {0};
        expect_plan_run_refused(ctx, garbage, sizeof garbage, run, KOMIRA_ERR_ENGINE, "decode: ", 0, KOMIRA_STEP_NONE);
        snprintf(missing, sizeof missing, "%s/plan_run_missing.parquet", tmp);
        scan_envelope(&gone, 4, missing, schema.p, schema.n);
        expect_plan_run_refused(ctx, gone.p, gone.n, run, KOMIRA_ERR_ENGINE, "lower: ", 0, KOMIRA_STEP_LOWER);
        CHECK(strstr(last_error_text(ctx, text, sizeof text), "plan_run_missing.parquet") != NULL);
        free(gone.p);
    }

    /* The context answers the next plan, with or without a handle. */
    CHECK(p_komira_plan_stream(ctx, plan.p, plan.n, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &a) == 0 && same_answer(&a, &by_plan));
    komira_handle fresh = p_komira_run_new();
    CHECK(fresh != NULL && fresh != run);
    CHECK(p_komira_plan_stream_run(ctx, plan.p, plan.n, fresh, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &a) == 0 && same_answer(&a, &by_plan));
    p_komira_run_free(fresh);
    p_komira_run_free(run);
    /* A NULL handle is ignored: komira_run_free(NULL) does nothing. */
    p_komira_run_free(NULL);

    /* Progress read from this thread while the plan runs on another: every
       reading has done at most total, and none is below the one before. */
    struct plan_job job;
    pthread_t thread;
    run = p_komira_run_new();
    CHECK(run != NULL);
    if (run == NULL) return;
    if (start_plan_job(&job, &thread, ctx, run, &plan)) {
        uint64_t last_done = 0, last_total = 0;
        long readings = 0;
        int finished = 0;
        do {
            finished = __atomic_load_n(&job.finished, __ATOMIC_ACQUIRE);
            progress_of(run, &done, &total);
            CHECK(done >= last_done && total >= last_total);
            last_done = done;
            last_total = total;
            readings++;
        } while (!finished);
        pthread_join(thread, NULL);
        CHECK(readings > 0);
        CHECK(job.rc == KOMIRA_OK);
        if (job.rc == KOMIRA_OK) CHECK(read_answer(&job.out, &a) == 0 && same_answer(&a, &by_plan));
        /* The reading after the run's end is its last: every segment done. */
        CHECK(done == total && total > 0);
    }
    p_komira_run_free(run);

    /* A cancel from this thread while the plan runs on another: it lands
       before the run's last check (-6, *out untouched, the named error) or
       after it (the answer). The context answers the next plan either way. */
    run = p_komira_run_new();
    CHECK(run != NULL);
    if (run == NULL) return;
    if (start_plan_job(&job, &thread, ctx, run, &plan)) {
        CHECK(p_komira_run_cancel(run) == KOMIRA_OK);
        pthread_join(thread, NULL);
        CHECK(job.rc == KOMIRA_OK || job.rc == KOMIRA_ERR_CANCELLED);
        if (job.rc == KOMIRA_OK) {
            CHECK(read_answer(&job.out, &a) == 0 && same_answer(&a, &by_plan));
        } else {
            uint8_t sentinel[sizeof job.out];
            memset(sentinel, 0xAB, sizeof sentinel);
            CHECK(memcmp(&job.out, sentinel, sizeof sentinel) == 0);
            CHECK(starts_with(last_error_text(ctx, text, sizeof text), "QUERY_CANCELLED: execute: "));
        }
    }
    p_komira_run_free(run);
    CHECK(p_komira_plan_stream(ctx, plan.p, plan.n, &out) == KOMIRA_OK);
    CHECK(read_answer(&out, &a) == 0 && same_answer(&a, &by_plan));

    p_komira_ctx_free(ctx);
    free(schema.p);
    free(plan.p);
    free(two_schema.p);
    free(two.p);
}

#endif /* KOMIRA_ABI_DRIVER_PLAN_RUN_CASES_H */
