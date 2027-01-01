"""The natives each mopm package declares: `[native.<id>]` of its `mopm.toml`, as mopm's unit graph has them.

`{package: [id, ...]}` for every package of //release/readme_e2e:packages.bzl. Each package's
`buildrules.mojo.lock.bzl` is mopm's own output for its manifest (`buildrules mojo sync` writes it, and
`buildrules check` fails when it differs); a `[native.<id>]` of a workspace member is a unit
`native:<package>/<id>` of that graph, so the ids here are read from it and nothing re-parses a `mopm.toml`.
`mopm_artifacts` (mopm_artifacts.bzl) holds its `natives` attribute to this table.

`SHARED_NATIVE_IDS` is the same table for the natives that are shared libraries (a native unit whose
`soname` is not an archive's `lib<id>.a`, e.g. komira's `libkomira.so`): `mopm stage --artifacts` reads
those at `lib<id>.so` (linux-64) or `lib<id>.dylib` (osx-arm64), not `lib<id>.a`. It is read from the
graph too, so no table of kinds is written by hand.

A package of the list needs its `load` below and its row; `mopm_artifacts` refuses a package without a row.
"""

load("//src/anomaly:buildrules.mojo.lock.bzl", anomaly = "GRAPH")
load("//src/app_record:buildrules.mojo.lock.bzl", app_record = "GRAPH")
load("//src/arrow:buildrules.mojo.lock.bzl", arrow = "GRAPH")
load("//src/arrow_ipc:buildrules.mojo.lock.bzl", arrow_ipc = "GRAPH")
load("//src/async_api:buildrules.mojo.lock.bzl", async_api = "GRAPH")
load("//src/async_rt:buildrules.mojo.lock.bzl", async_rt = "GRAPH")
load("//src/atomic_alias:buildrules.mojo.lock.bzl", atomic_alias = "GRAPH")
load("//src/auth_store:buildrules.mojo.lock.bzl", auth_store = "GRAPH")
load("//src/awslc:buildrules.mojo.lock.bzl", awslc = "GRAPH")
load("//src/bench:buildrules.mojo.lock.bzl", bench = "GRAPH")
load("//src/bench_report:buildrules.mojo.lock.bzl", bench_report = "GRAPH")
load("//src/broker_proto:buildrules.mojo.lock.bzl", broker_proto = "GRAPH")
load("//src/bump_arena:buildrules.mojo.lock.bzl", bump_arena = "GRAPH")
load("//src/byte_buffer:buildrules.mojo.lock.bzl", byte_buffer = "GRAPH")
load("//src/calendar:buildrules.mojo.lock.bzl", calendar = "GRAPH")
load("//src/calendar_ics:buildrules.mojo.lock.bzl", calendar_ics = "GRAPH")
load("//src/calendar_proto:buildrules.mojo.lock.bzl", calendar_proto = "GRAPH")
load("//src/cgroup:buildrules.mojo.lock.bzl", cgroup = "GRAPH")
load("//src/chat_proto:buildrules.mojo.lock.bzl", chat_proto = "GRAPH")
load("//src/clock:buildrules.mojo.lock.bzl", clock = "GRAPH")
load("//src/codeworks_api:buildrules.mojo.lock.bzl", codeworks_api = "GRAPH")
load("//src/compression:buildrules.mojo.lock.bzl", compression = "GRAPH")
load("//src/contacts_proto:buildrules.mojo.lock.bzl", contacts_proto = "GRAPH")
load("//src/containers:buildrules.mojo.lock.bzl", containers = "GRAPH")
load("//src/content_line:buildrules.mojo.lock.bzl", content_line = "GRAPH")
load("//src/counters:buildrules.mojo.lock.bzl", counters = "GRAPH")
load("//src/crm_proto:buildrules.mojo.lock.bzl", crm_proto = "GRAPH")
load("//src/crypto:buildrules.mojo.lock.bzl", crypto = "GRAPH")
load("//src/datetime:buildrules.mojo.lock.bzl", datetime = "GRAPH")
load("//src/db:buildrules.mojo.lock.bzl", db = "GRAPH")
load("//src/db_sqlite:buildrules.mojo.lock.bzl", db_sqlite = "GRAPH")
load("//src/directory:buildrules.mojo.lock.bzl", directory = "GRAPH")
load("//src/dynamic_filter:buildrules.mojo.lock.bzl", dynamic_filter = "GRAPH")
load("//src/encoding:buildrules.mojo.lock.bzl", encoding = "GRAPH")
load("//src/fork_join:buildrules.mojo.lock.bzl", fork_join = "GRAPH")
load("//src/group_ratchet:buildrules.mojo.lock.bzl", group_ratchet = "GRAPH")
load("//src/hashing:buildrules.mojo.lock.bzl", hashing = "GRAPH")
load("//src/host_probe:buildrules.mojo.lock.bzl", host_probe = "GRAPH")
load("//src/http_core:buildrules.mojo.lock.bzl", http_core = "GRAPH")
load("//src/identity_token:buildrules.mojo.lock.bzl", identity_token = "GRAPH")
load("//src/job_report_proto:buildrules.mojo.lock.bzl", job_report_proto = "GRAPH")
load("//src/jose:buildrules.mojo.lock.bzl", jose = "GRAPH")
load("//src/json:buildrules.mojo.lock.bzl", json = "GRAPH")
load("//src/jwks:buildrules.mojo.lock.bzl", jwks = "GRAPH")
load("//src/kafka_server:buildrules.mojo.lock.bzl", kafka_server = "GRAPH")
load("//src/kg_code:buildrules.mojo.lock.bzl", kg_code = "GRAPH")
load("//src/kg_mode:buildrules.mojo.lock.bzl", kg_mode = "GRAPH")
load("//src/kg_scip:buildrules.mojo.lock.bzl", kg_scip = "GRAPH")
load("//src/kg_spec:buildrules.mojo.lock.bzl", kg_spec = "GRAPH")
load("//src/komira:buildrules.mojo.lock.bzl", komira = "GRAPH")
load("//src/komira_error:buildrules.mojo.lock.bzl", komira_error = "GRAPH")
load("//src/libc:buildrules.mojo.lock.bzl", libc = "GRAPH")
load("//src/log:buildrules.mojo.lock.bzl", log = "GRAPH")
load("//src/login_tokens:buildrules.mojo.lock.bzl", login_tokens = "GRAPH")
load("//src/lz4:buildrules.mojo.lock.bzl", lz4 = "GRAPH")
load("//src/mail_address:buildrules.mojo.lock.bzl", mail_address = "GRAPH")
load("//src/mail_auth:buildrules.mojo.lock.bzl", mail_auth = "GRAPH")
load("//src/mail_message:buildrules.mojo.lock.bzl", mail_message = "GRAPH")
load("//src/managed_mail_proto:buildrules.mojo.lock.bzl", managed_mail_proto = "GRAPH")
load("//src/mcp_server:buildrules.mojo.lock.bzl", mcp_server = "GRAPH")
load("//src/metrics:buildrules.mojo.lock.bzl", metrics = "GRAPH")
load("//src/name_registry:buildrules.mojo.lock.bzl", name_registry = "GRAPH")
load("//src/oci_runtime:buildrules.mojo.lock.bzl", oci_runtime = "GRAPH")
load("//src/parquet_api:buildrules.mojo.lock.bzl", parquet_api = "GRAPH")
load("//src/password:buildrules.mojo.lock.bzl", password = "GRAPH")
load("//src/plan_proto:buildrules.mojo.lock.bzl", plan_proto = "GRAPH")
load("//src/plist:buildrules.mojo.lock.bzl", plist = "GRAPH")
load("//src/proto_codec:buildrules.mojo.lock.bzl", proto_codec = "GRAPH")
load("//src/protobuf:buildrules.mojo.lock.bzl", protobuf = "GRAPH")
load("//src/push_provider:buildrules.mojo.lock.bzl", push_provider = "GRAPH")
load("//src/resources:buildrules.mojo.lock.bzl", resources = "GRAPH")
load("//src/retry:buildrules.mojo.lock.bzl", retry = "GRAPH")
load("//src/rowcell:buildrules.mojo.lock.bzl", rowcell = "GRAPH")
load("//src/runtime_paths:buildrules.mojo.lock.bzl", runtime_paths = "GRAPH")
load("//src/scalar_arithmetic:buildrules.mojo.lock.bzl", scalar_arithmetic = "GRAPH")
load("//src/scip_markdown:buildrules.mojo.lock.bzl", scip_markdown = "GRAPH")
load("//src/scip_mojo:buildrules.mojo.lock.bzl", scip_mojo = "GRAPH")
load("//src/secret_store:buildrules.mojo.lock.bzl", secret_store = "GRAPH")
load("//src/simd_ops:buildrules.mojo.lock.bzl", simd_ops = "GRAPH")
load("//src/snapshotter:buildrules.mojo.lock.bzl", snapshotter = "GRAPH")
load("//src/spsc_ring:buildrules.mojo.lock.bzl", spsc_ring = "GRAPH")
load("//src/ssh_keys:buildrules.mojo.lock.bzl", ssh_keys = "GRAPH")
load("//src/supervisor_proto:buildrules.mojo.lock.bzl", supervisor_proto = "GRAPH")
load("//src/sync:buildrules.mojo.lock.bzl", sync = "GRAPH")
load("//src/test_run_id:buildrules.mojo.lock.bzl", test_run_id = "GRAPH")
load("//src/test_verdict:buildrules.mojo.lock.bzl", test_verdict = "GRAPH")
load("//src/textproto:buildrules.mojo.lock.bzl", textproto = "GRAPH")
load("//src/toml:buildrules.mojo.lock.bzl", toml = "GRAPH")
load("//src/totp:buildrules.mojo.lock.bzl", totp = "GRAPH")
load("//src/trace:buildrules.mojo.lock.bzl", trace = "GRAPH")
load("//src/tstr_codec:buildrules.mojo.lock.bzl", tstr_codec = "GRAPH")
load("//src/unicode_norm:buildrules.mojo.lock.bzl", unicode_norm = "GRAPH")
load("//src/uuid:buildrules.mojo.lock.bzl", uuid = "GRAPH")
load("//src/validation_run:buildrules.mojo.lock.bzl", validation_run = "GRAPH")
load("//src/vcard:buildrules.mojo.lock.bzl", vcard = "GRAPH")
load("//src/websocket:buildrules.mojo.lock.bzl", websocket = "GRAPH")
load("//src/wkt:buildrules.mojo.lock.bzl", wkt = "GRAPH")
load("//src/xml:buildrules.mojo.lock.bzl", xml = "GRAPH")
load("//src/zlib:buildrules.mojo.lock.bzl", zlib = "GRAPH")

def declared_natives(graph):
    """The ids of the `[native.<id>]` of the package whose unit graph is `graph`, sorted.

    A native unit's id is `native:<package>/<id>`, `<package>` being the name the graph gives the
    package: its full name `<namespace>/<name>` in a graph of format 6 (mopm 0.0.113), which itself
    holds a `/`. So the id is what follows that whole prefix, never what follows the first `/`.
    """
    package = graph["package"].partition("@")[0]
    prefix = "native:" + package + "/"
    ids = []
    for unit in graph["units"]:
        if unit["kind"] == "native" and unit["package"] == package and unit["id"].startswith(prefix):
            ids.append(unit["id"][len(prefix):])
    return sorted(ids)

def declared_shared_natives(graph):
    """The ids of the declared natives of `graph` that are shared libraries (their `soname` does not end in `.a`), sorted."""
    package = graph["package"].partition("@")[0]
    prefix = "native:" + package + "/"
    ids = []
    for unit in graph["units"]:
        if unit["kind"] == "native" and unit["package"] == package and unit["id"].startswith(prefix) and not unit["soname"].endswith(".a"):
            ids.append(unit["id"][len(prefix):])
    return sorted(ids)

_GRAPHS = {
    "anomaly": anomaly,
    "app_record": app_record,
    "arrow": arrow,
    "arrow_ipc": arrow_ipc,
    "async_api": async_api,
    "async_rt": async_rt,
    "atomic_alias": atomic_alias,
    "auth_store": auth_store,
    "awslc": awslc,
    "bench": bench,
    "bench_report": bench_report,
    "broker_proto": broker_proto,
    "bump_arena": bump_arena,
    "byte_buffer": byte_buffer,
    "calendar": calendar,
    "calendar_ics": calendar_ics,
    "calendar_proto": calendar_proto,
    "cgroup": cgroup,
    "chat_proto": chat_proto,
    "clock": clock,
    "codeworks_api": codeworks_api,
    "compression": compression,
    "contacts_proto": contacts_proto,
    "containers": containers,
    "content_line": content_line,
    "counters": counters,
    "crm_proto": crm_proto,
    "crypto": crypto,
    "datetime": datetime,
    "db": db,
    "db_sqlite": db_sqlite,
    "directory": directory,
    "dynamic_filter": dynamic_filter,
    "encoding": encoding,
    "fork_join": fork_join,
    "group_ratchet": group_ratchet,
    "hashing": hashing,
    "host_probe": host_probe,
    "http_core": http_core,
    "identity_token": identity_token,
    "job_report_proto": job_report_proto,
    "jose": jose,
    "json": json,
    "jwks": jwks,
    "kafka_server": kafka_server,
    "kg_code": kg_code,
    "kg_mode": kg_mode,
    "kg_scip": kg_scip,
    "kg_spec": kg_spec,
    "komira": komira,
    "komira_error": komira_error,
    "libc": libc,
    "log": log,
    "login_tokens": login_tokens,
    "lz4": lz4,
    "mail_address": mail_address,
    "mail_auth": mail_auth,
    "mail_message": mail_message,
    "managed_mail_proto": managed_mail_proto,
    "mcp_server": mcp_server,
    "metrics": metrics,
    "name_registry": name_registry,
    "oci_runtime": oci_runtime,
    "parquet_api": parquet_api,
    "password": password,
    "plan_proto": plan_proto,
    "plist": plist,
    "proto_codec": proto_codec,
    "protobuf": protobuf,
    "push_provider": push_provider,
    "resources": resources,
    "retry": retry,
    "rowcell": rowcell,
    "runtime_paths": runtime_paths,
    "scalar_arithmetic": scalar_arithmetic,
    "scip_markdown": scip_markdown,
    "scip_mojo": scip_mojo,
    "secret_store": secret_store,
    "simd_ops": simd_ops,
    "snapshotter": snapshotter,
    "spsc_ring": spsc_ring,
    "ssh_keys": ssh_keys,
    "supervisor_proto": supervisor_proto,
    "sync": sync,
    "test_run_id": test_run_id,
    "test_verdict": test_verdict,
    "textproto": textproto,
    "toml": toml,
    "totp": totp,
    "trace": trace,
    "tstr_codec": tstr_codec,
    "unicode_norm": unicode_norm,
    "uuid": uuid,
    "validation_run": validation_run,
    "vcard": vcard,
    "websocket": websocket,
    "wkt": wkt,
    "xml": xml,
    "zlib": zlib,
}

NATIVE_IDS = {package: declared_natives(graph) for package, graph in _GRAPHS.items()}

# `{package: [id, ...]}` of the natives of `NATIVE_IDS` that are shared libraries.
SHARED_NATIVE_IDS = {package: declared_shared_natives(graph) for package, graph in _GRAPHS.items()}

# `{package: unit graph}` of the same packages, for the other checks that read what mopm planned of each
# (tools/build/gen/mopm_generated.bzl: the libraries that are their generator's output).
PACKAGE_GRAPHS = _GRAPHS
