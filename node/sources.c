// The calls of the Node addon (komira_addon.c) that register, describe and
// bind sources, render a plan and run SQL: registerParquet, parquetSchema,
// planRender, sql, parquetSource, csvBinding and jsonBinding.
#include "komira_addon.h"

// ---- the operations ---------------------------------------------------------

napi_value js_register_parquet(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  if (!get_args(env, info, 3, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  char *name = get_cstring(env, argv[1], "name");
  if (name == NULL) return NULL;
  char *path = get_cstring(env, argv[2], "path");
  if (path == NULL) {
    free(name);
    return NULL;
  }
  Job *j = new_job(env, OP_REGISTER);
  if (j == NULL) {
    free(name);
    free(path);
    return NULL;
  }
  j->name = name;
  j->path = path;
  return enqueue(env, argv[0], s, j);
}

napi_value js_parquet_schema(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  char *path = get_cstring(env, argv[1], "path");
  if (path == NULL) return NULL;
  Job *j = new_job(env, OP_SCHEMA);
  if (j == NULL) {
    free(path);
    return NULL;
  }
  j->path = path;
  return enqueue(env, argv[0], s, j);
}

napi_value js_plan_render(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  bool is_ta = false;
  napi_typedarray_type type;
  size_t length = 0;
  void *data = NULL;
  if (napi_is_typedarray(env, argv[1], &is_ta) != napi_ok || !is_ta ||
      napi_get_typedarray_info(env, argv[1], &type, &length, &data, NULL, NULL) != napi_ok ||
      type != napi_uint8_array) {
    return fail_type(env, "KOMIRA_ARG", "the plan must be a Uint8Array");
  }
  Job *j = new_job(env, OP_RENDER);
  if (j == NULL) return NULL;
  // A copy: the caller may change or drop its array while the call is queued.
  // An empty plan is a one-byte allocation, not NULL: the library refuses a
  // NULL plan as an argument error, but an empty plan is bytes that are not a
  // plan.
  j->plan = malloc(length > 0 ? length : 1);
  if (j->plan == NULL) {
    free_job(j);
    return fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
  }
  if (length > 0) memcpy(j->plan, data, length);
  j->plan_len = (uint64_t)length;
  return enqueue(env, argv[0], s, j);
}

napi_value js_sql(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.sql_stream == NULL) {
    char msg[4096 + 160];  // the library's path and the versions
    snprintf(msg, sizeof msg, "komira_sql_stream needs libkomira ABI version %d.3; the library at %s is %d.%d",
             ABI_MAJOR, g_api.path, (int)(g_api.version / 1000), (int)(g_api.version % 1000));
    return fail(env, "KOMIRA_ABI_TOO_OLD", msg);
  }
  char *sql = get_cstring(env, argv[1], "the query");
  if (sql == NULL) return NULL;
  Job *j = new_job(env, OP_SQL);
  if (j == NULL) {
    free(sql);
    return NULL;
  }
  j->sql = sql;
  return enqueue(env, argv[0], s, j);
}

// An integer number in int32 range (never a fraction, NaN or a wrapped
// value), or 0 with an exception pending.
int get_int32(napi_env env, napi_value v, const char *what, int32_t *out) {
  napi_valuetype t;
  double d = 0;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_number || napi_get_value_double(env, v, &d) != napi_ok ||
      !(d >= INT32_MIN && d <= INT32_MAX) || d != (double)(int32_t)d) {
    char msg[96];
    snprintf(msg, sizeof msg, "%s must be an integer number", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return 0;
  }
  *out = (int32_t)d;
  return 1;
}

// A path call of the two-call protocol: the job of `op` with its path, or
// NULL with an exception pending.
static Job *path_job(napi_env env, napi_value v, Op op) {
  char *path = get_cstring(env, v, "path");
  if (path == NULL) return NULL;
  Job *j = new_job(env, op);
  if (j == NULL) {
    free(path);
    return NULL;
  }
  j->path = path;
  return j;
}

napi_value js_parquet_source(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  if (!get_args(env, info, 3, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.parquet_source == NULL) return too_old(env, "komira_parquet_source", 11, "");
  Job *j = path_job(env, argv[1], OP_SOURCE);
  if (j == NULL) return NULL;
  if (!get_int32(env, argv[2], "the Hive partitioning mode", &j->hive)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}

// A boolean argument as the int32_t the library takes (1 or 0), or 0 with an
// exception pending.
static int get_flag(napi_env env, napi_value v, const char *what, int32_t *out) {
  bool b = false;
  napi_valuetype t = napi_undefined;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_boolean || napi_get_value_bool(env, v, &b) != napi_ok) {
    char msg[96];
    snprintf(msg, sizeof msg, "%s must be a boolean", what);
    fail_type(env, "KOMIRA_ARG", msg);
    return 0;
  }
  *out = b ? 1 : 0;
  return 1;
}

napi_value js_csv_binding(napi_env env, napi_callback_info info) {
  napi_value argv[5];
  if (!get_args(env, info, 5, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  Job *j = path_job(env, argv[1], OP_CSV);
  if (j == NULL) return NULL;
  int32_t delimiter = -1;
  napi_valuetype t = napi_undefined;
  bool ok = napi_typeof(env, argv[2], &t) == napi_ok && t == napi_number &&
            napi_get_value_int32(env, argv[2], &delimiter) == napi_ok;
  double d = 0;
  // The byte itself: an integer number from 0 to 255, never a fraction or a wrapped value.
  if (!ok || napi_get_value_double(env, argv[2], &d) != napi_ok || d != (double)delimiter || delimiter < 0 || delimiter > 255) {
    free_job(j);
    return fail_type(env, "KOMIRA_ARG", "the delimiter must be an integer from 0 to 255");
  }
  j->delimiter = (uint8_t)delimiter;
  if (!get_flag(env, argv[3], "hasHeader", &j->has_header) || !get_flag(env, argv[4], "allVarchar", &j->all_varchar)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}

napi_value js_json_binding(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  Job *j = path_job(env, argv[1], OP_JSON);
  if (j == NULL) return NULL;
  return enqueue(env, argv[0], s, j);
}
