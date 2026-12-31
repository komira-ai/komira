"""The cases of tests//negative/adopt_deps (its BUCK file says what each must refuse)."""

load("@komira//tools/build/lint:doc_tree.bzl", "package_docs")
load("@komira//tools/build/mojo:adopt.bzl", "mojo_adopted_library")
load("@komira//tools/build/mojo:defs.bzl", "mojo_library")
load("@komira//tools/build/mojo:native_facts.bzl", "native_refusal_test")

# resources is built from one sibling package, runtime_paths ([dependencies] of its mopm.toml).
_LIB = "komira//src/resources:lib"
_TEST = "komira//src/resources:test"
_RUNTIME_PATHS = "komira//src/runtime_paths:runtime_paths"
_JSON = "komira//src/json:json"

# The `native_*` cases adopt metrics' `:lib`, which links the C of its own (`libkomira_metrics_ea_flag.a`,
# so its `MojoNativeArchiveInfo` gives the adopted label a `c_link`), and name the library's closure.
_METRICS_LIB = "komira//src/metrics:lib"
_METRICS_TEST = "komira//src/metrics:test"
_METRICS_DEPS = [
    "komira//src/atomic_alias:atomic_alias",
    "komira//src/clock:clock",
    "komira//src/containers:containers",
    "komira//src/hashing:hashing",
    "komira//src/name_registry:name_registry",
]
_C_FLAG = "komira//src/metrics:komira_metrics_ea_flag"

# The `native_*` cases: an adopted library that links C of its own (`c_deps`), a library that depends on it, and
# the check that the dependent's closure ships every C library it links (native_facts.bzl, `native_refusal_test`).
# `native_static` is whether the adopted library ships its C as a static archive; `unshipped` is what the check
# states the closure still links with no owner.
_NATIVE_CASES = {
    "native_unshipped": (False, []),
    "native_unshipped_stated": (False, [_C_FLAG]),
    "native_static": (True, []),
}

def _native_case(case):
    static, unshipped = _NATIVE_CASES[case]
    mojo_adopted_library(
        name = "adopted",
        c_deps = [_C_FLAG],
        deps = _METRICS_DEPS,
        import_name = "metrics",
        lib = _METRICS_LIB,
        native_static = static,
        srcs = ["resources/__init__.mojo"],
        test_runs = _METRICS_TEST,
        test_srcs = [],
    )
    mojo_library(
        name = "native_user",
        srcs = ["native_user/__init__.mojo"],
        test_srcs = ["native_user/tests/test_native_user.mojo"],
        deps = [":adopted"],
    )
    native_refusal_test(
        name = "native_closure",
        lib = ":native_user",
        unshipped = unshipped,
    )

# The `shared_native*` cases adopt komira's `:lib`, whose `[native.komira]` is libkomira, a provided shared native the
# package opens by its bare name: a dependent's link does not take it, so the adopted label must name its directory.
_KOMIRA_DEPS = [
    "komira//src/arrow:arrow",
    "komira//src/arrow_ipc:arrow_ipc",
    "komira//src/komira_error:komira_error",
    "komira//src/plan_proto:plan_proto",
    "komira//src/proto_codec:proto_codec",
]

def _shared_native_case(lib_dirs):
    mojo_adopted_library(
        name = "adopted",
        c_deps = ["komira//src/komira:komira_mojo_run"],
        deps = _KOMIRA_DEPS,
        import_name = "komira",
        lib = "komira//src/komira:lib",
        lib_dirs = lib_dirs,
        srcs = ["resources/__init__.mojo"],
        test_runs = "komira//src/komira:test",
        test_srcs = [],
    )

def adopt_deps_case():
    # Every package declares its doc_tree (tests//:doc_tree collects it), with or without a case.
    package_docs()
    case = read_config("adopt_deps", "case", "")
    if case == "agree":
        deps = [_RUNTIME_PATHS]
    elif case == "missing":
        deps = []
    elif case == "extra":
        deps = [_RUNTIME_PATHS, _JSON]
    elif case in _NATIVE_CASES:
        _native_case(case)
        return
    elif case == "shared_native":
        _shared_native_case(["komira//src/so:libkomira[mojo_host_dist]"])
        return
    elif case == "shared_native_no_lib_dirs":
        _shared_native_case([])
        return
    elif case:
        fail("adopt_deps.case: unknown case `{}`".format(case))
    else:
        return
    mojo_adopted_library(
        name = "adopted",
        deps = deps,
        import_name = "resources",
        lib = _LIB,
        srcs = ["resources/__init__.mojo"],
        test_runs = _TEST,
        test_srcs = [],
    )
