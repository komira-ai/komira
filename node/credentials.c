// The credential calls of the Node addon (komira_addon.c): sealCredential,
// addSqlBinding and bindSource. A credential's values are copied out of JavaScript when
// the call is made and zeroed through g_wipe once the library has its own
// copy, or when the call never runs; no message quotes one.
#include "komira_addon.h"

// memset through a volatile pointer, so the compiler cannot drop the store
// as a write to memory about to be freed.
static void *(*volatile g_wipe)(void *, int, size_t) = memset;

// Zeroes and frees the credential's values; the session thread calls it once
// the library has its own copy, and free_job for a call that never ran.
void wipe_fields(Job *j) {
  for (uint32_t i = 0; i < j->nfields; i++) {
    if (j->fields[i].value != NULL) g_wipe(j->fields[i].value, 0, (size_t)j->fields[i].len);
    free(j->fields[i].value);
  }
  free(j->fields);
  j->fields = NULL;
  j->nfields = 0;
}

// The property `key` of the object `obj`, or NULL with an exception pending.
static napi_value get_property(napi_env env, napi_value obj, const char *key) {
  napi_value v;
  if (napi_get_named_property(env, obj, key, &v) != napi_ok) {
    fail(env, "KOMIRA_NAPI", "cannot read the credential");
    return NULL;
  }
  return v;
}

// A malloc'd copy of the UTF-8 bytes of the JavaScript string `v` (NUL bytes
// included, never NULL), its length in `*len`, or NULL with an exception
// pending. The message never quotes the value.
static uint8_t *get_bytes(napi_env env, napi_value v, uint64_t *len) {
  napi_valuetype t;
  size_t n = 0;
  if (napi_typeof(env, v, &t) != napi_ok || t != napi_string || napi_get_value_string_utf8(env, v, NULL, 0, &n) != napi_ok) {
    fail_type(env, "KOMIRA_ARG", "a credential value must be a string");
    return NULL;
  }
  uint8_t *b = malloc(n + 1);
  size_t got = 0;
  if (b == NULL) {
    fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    return NULL;
  }
  if (napi_get_value_string_utf8(env, v, (char *)b, n + 1, &got) != napi_ok || got != n) {
    g_wipe(b, 0, n + 1);
    free(b);
    fail(env, "KOMIRA_NAPI", "cannot read a string");
    return NULL;
  }
  *len = (uint64_t)n;
  return b;
}

// Fills the job's credential from `cred`: { kind, name, fields: [[field, value], ...] }.
// Returns 0 with an exception pending.
static int get_credential(napi_env env, napi_value cred, Job *j) {
  napi_value kind, name, fields;
  bool is_array = false;
  uint32_t n = 0;
  if ((kind = get_property(env, cred, "kind")) == NULL || !get_int32(env, kind, "the credential kind", &j->cred_kind) ||
      (name = get_property(env, cred, "name")) == NULL ||
      (j->cred_name = get_cstring(env, name, "the credential name")) == NULL ||
      (fields = get_property(env, cred, "fields")) == NULL) {
    return 0;
  }
  if (napi_is_array(env, fields, &is_array) != napi_ok || !is_array || napi_get_array_length(env, fields, &n) != napi_ok) {
    fail_type(env, "KOMIRA_ARG", "the credential fields must be an array");
    return 0;
  }
  j->fields = calloc(n > 0 ? n : 1, sizeof *j->fields);
  if (j->fields == NULL) {
    fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    return 0;
  }
  for (uint32_t i = 0; i < n; i++) {
    napi_value pair, field, value;
    bool is_pair = false;
    if (napi_get_element(env, fields, i, &pair) != napi_ok || napi_is_array(env, pair, &is_pair) != napi_ok || !is_pair ||
        napi_get_element(env, pair, 0, &field) != napi_ok || napi_get_element(env, pair, 1, &value) != napi_ok) {
      fail_type(env, "KOMIRA_ARG", "a credential field must be a [field, value] pair");
      return 0;
    }
    if (!get_int32(env, field, "a credential field", &j->fields[i].field)) return 0;
    j->fields[i].value = get_bytes(env, value, &j->fields[i].len);
    if (j->fields[i].value == NULL) return 0;
    j->nfields = i + 1;
  }
  return 1;
}

// Queues the call `op`, OP_BIND or OP_BIND_SOURCE, of the arguments (session,
// name, source, credential) on the session `s`.
static napi_value enqueue_bind(napi_env env, napi_value *argv, Session *s, Op op) {
  bool is_ta = false;
  napi_typedarray_type type;
  size_t length = 0;
  void *data = NULL;
  if (napi_is_typedarray(env, argv[2], &is_ta) != napi_ok || !is_ta ||
      napi_get_typedarray_info(env, argv[2], &type, &length, &data, NULL, NULL) != napi_ok ||
      type != napi_uint8_array) {
    return fail_type(env, "KOMIRA_ARG", "the source must be a Uint8Array");
  }
  napi_valuetype cred_type;
  if (napi_typeof(env, argv[3], &cred_type) != napi_ok || (cred_type != napi_null && cred_type != napi_object)) {
    return fail_type(env, "KOMIRA_ARG", "the credential must be an object or null");
  }
  Job *j = new_job(env, op);
  if (j == NULL) return NULL;
  j->name = get_cstring(env, argv[1], "name");
  j->plan = malloc(length > 0 ? length : 1);
  if (j->name == NULL || j->plan == NULL || (cred_type == napi_object && !get_credential(env, argv[3], j))) {
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && !pending) fail(env, "KOMIRA_ERR_NOMEM", "out of memory");
    free_job(j);
    return NULL;
  }
  if (length > 0) memcpy(j->plan, data, length);
  j->plan_len = (uint64_t)length;
  return enqueue(env, argv[0], s, j);
}

napi_value js_add_sql_binding(napi_env env, napi_callback_info info) {
  napi_value argv[4];
  if (!get_args(env, info, 4, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.add_sql_binding == NULL) {
    char msg[4096 + 160];  // the library's path and the versions
    snprintf(msg, sizeof msg, "komira_add_sql_binding needs libkomira ABI version %d.10; the library at %s is %d.%d",
             ABI_MAJOR, g_api.path, (int)(g_api.version / 1000), (int)(g_api.version % 1000));
    return fail(env, "KOMIRA_ABI_TOO_OLD", msg);
  }
  return enqueue_bind(env, argv, s, OP_BIND);
}

// bindSource(session, name, source, credential): addSqlBinding, then
// komira_bound_source of the name, as one queued call, so no other call of
// the session comes between them.
napi_value js_bind_source(napi_env env, napi_callback_info info) {
  napi_value argv[4];
  if (!get_args(env, info, 4, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.bound_source == NULL) return too_old(env, "komira_bound_source", 15, "");
  return enqueue_bind(env, argv, s, OP_BIND_SOURCE);
}

// sealCredential(session, credential): komira_credential_add, _set for each
// field and _seal in the session scope, as addSqlBinding seals one, with no
// source bound after it.
napi_value js_seal_credential(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  if (!get_args(env, info, 2, argv) || !require_loaded(env)) return NULL;
  Session *s = get_session(env, argv[0]);
  if (s == NULL) return NULL;
  if (g_api.credential_add == NULL || g_api.credential_set == NULL || g_api.credential_seal == NULL) {
    return too_old(env, "komira_credential_add", 2, " and does not export it");
  }
  napi_valuetype t = napi_undefined;
  if (napi_typeof(env, argv[1], &t) != napi_ok || t != napi_object) {
    return fail_type(env, "KOMIRA_ARG", "the credential must be an object");
  }
  Job *j = new_job(env, OP_SEAL);
  if (j == NULL) return NULL;
  if (!get_credential(env, argv[1], j)) {
    free_job(j);
    return NULL;
  }
  return enqueue(env, argv[0], s, j);
}
