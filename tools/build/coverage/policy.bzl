"""The coverage policy of the build gate (README.md, "The build gate").

With `-c komira.coverage=true`, every mojo_library's conda package (what
ships; tools/build/mojo/README.md, "Coverage builds") waits for `covcheck
gate` over its tests' kcov reports, run in COVERAGE_MODE against
COVERAGE_TARGET_BP. The library itself, and its dependents, do not. Only a fixture of the `tests` cell may name another
mode (`coverage_mode`, tools/build/mojo/coverage.bzl).

Enforce is not reachable with kcov alone: the target is line and branch,
kcov's reports hold no branch record, and covcheck finds BranchNotMeasured
for every measured package while COVERAGE_TARGET_BP is above 0. The branch
source is the branch records of tools/build/coverage/branch, which a gate
reads only for a library of COVERAGE_BRANCH_GATE (below) or a fixture of
the tests cell that does not pass `coverage_branch_gate = False`; every
other library's gate still finds BranchNotMeasured.
So in enforce mode every library with a test outside that list would fail,
whatever its line coverage, and every library with no non-generated
source (a cloud SDK client, whose sources all pass through its generator)
would fail as NotMeasured. (A committed source whose first line contains
`# @generated` is left out of every library's numbers, so it never counts
against a floor; README.md, "Generated sources".) Moving to enforce first needs that list to
cover the libraries (or a decided split of the target into line and
branch) and a decision for generated libraries (README.md, "The build
gate").
"""

# census: findings are listed, never fatal, except a Regression: a metric
# the package holds (its coverage_held marker: README.md, "The 99% threshold
# and holds") below COVERAGE_TARGET_BP or not measured, which fails the gate
# in every mode; neutral: the same; enforce: a package with any finding
# fails its build (covcheck gate exits 3).
COVERAGE_MODE = "census"

# Basis points of line (and branch) coverage per package: 9900 is 99%. A
# package below it reports BelowTarget, which fails nothing until the
# package holds the metric.
COVERAGE_TARGET_BP = 9900

# The mode of every mojo_shared_lib's coverage gate (tools/build/mojo/coverage.bzl,
# coverage_shared_lib): a shared library's drivers are measured and their
# reports and the gate's result are its `[coverage]`, but it has no coverage
# target. Decided: a shared library is the C ABI of code whose own
# libraries are measured and gated by their tests (a library's gate reads its
# own tests' reports only), and one loaded by a program's end-to-end tests
# exists for those tests, so its line coverage is reported, never enforced.
# This is its own constant, not COVERAGE_MODE: moving the libraries to enforce
# moves no shared library. coverage.bzl refuses `enforce` here, and for any
# mojo_shared_lib, a tests-cell fixture included (in analysis); and nothing
# waits for a shared library's coverage runs or gate (it ships no conda
# package), so its published file builds whatever they find. Reported means
# its `[coverage]` (`[coverage][gate][summary]`) when built by name: the
# coverage workflow (.github/ci/coverage_measure.sh) selects
# mojo_library targets only, so no workflow reports a shared library's gate
# yet. That gate counts the shared library's own sources (its C ABI), not
# the code compiled into it from its Mojo dependencies, which their own
# tests measure; what a test that loads the library runs of them is reported
# by the linked census (README.md, "The linked census").
COVERAGE_SHARED_LIB_MODE = "census"

# The directories of test-only packages, relative to a cell's root (the
# layout of src/: test-only packages are under src/tests/<kind>/). A
# package in one of them or under it, at a path-segment boundary, is
# measured and shown as every package is, but held to no target: what
# covcheck finds in it is information (covcheck --info-package), never a
# finding, so its coverage gate never fails on a finding, in any mode, and
# a check run neither fails on it nor annotates it above `notice`. An input
# covcheck refuses (its exit 1 or 2) still fails the gate. Every finding
# of the package is information, BelowTarget included, and a test-only
# package has no coverage_held marker (covcheck refuses one). An entry must be
# a relative directory with no empty, `.` or `..` segment and no trailing
# `/` (tools/build/mojo/coverage.bzl fails at load otherwise). Read by the
# gate and, as written on this one line, by .github/ci/coverage_measure.sh.
COVERAGE_INFO_ONLY_DIRS = ["src/tests"]

# The ledger of libraries that cannot have a coverage gate of their own, by
# label, each with why and where it is gated instead.
# tools/build/coverage/no_gate.bxl holds this list equal to the Mojo
# libraries the gate depends on (covcheck_bin's; the README tool that
# json's README runs through is Zig and adds none), so a row whose
# library leaves that closure fails the check until it is deleted, and a library that joins it fails
# until it has a row (without one, the library would depend on its own
# gate's directory, which depends on the library: a cycle of configured
# targets, whatever waits for the gate). It only shrinks: the check also holds it within the
# frozen list COVERAGE_NO_GATE_CEILING below, so a new row means a reviewed edit
# of that list too, not only a new dependency of covcheck.
#
# Each still has its coverage binaries and runs; its gate is the target
# `<name>_cov_gate`, and its conda package (what ships) waits for both, as
# every library's conda package waits for its runs and its gate.
_CLOSURE = "covcheck_bin, the gate's tool, depends on it"

COVERAGE_NO_GATE = {
    "komira//src/json:json": _CLOSURE + " (covcheck reads and writes JSON with it)",
    "komira//tools/build/coverage:covcheck": _CLOSURE + " (the library covcheck_bin runs)",
}

# The rows COVERAGE_NO_GATE may hold, frozen: the ledger only shrinks
# (no_gate.bxl). When a row goes, delete it here as well.
COVERAGE_NO_GATE_CEILING = [
    "komira//src/json:json",
    "komira//tools/build/coverage:covcheck",
]

# The libraries whose coverage gate reads their tests' branch records
# (tools/build/coverage/branch/README.md; covcheck's --branch-lcov), by
# label, each with its evidence. Their gates then wait for every branch
# coverage action of their tests (bitcode, instrumented link, run, profile
# applied, classifier), so a branch the classifier refuses fails the
# library's coverage gate in every mode, which blocks its conda package
# (what ships) and nothing else. The classifier refuses what it has no evidence for
# (README.md of tools/build/coverage/branch, "Classes"), and some code has
# shapes it refuses (an `and`/`or` whose result is returned, stored or
# passed on; copies of a function that disagree: that README's "Refusals
# that stay"), so a library joins this list only when its tests' branches
# all classify and its records hold an arm; the sweep of every library
# grows it. A library of the ledger COVERAGE_NO_GATE is read by its
# `<name>_cov_gate`. Joining also
# means covcheck's refusal of two tests' records that give one decision a
# different number of arms (branch_lcov.mojo, DecisionShapes) fails
# the gate in every mode. (Records that give one location a different
# number of decisions are not refused: the tests with the most decisions
# are summed and the others' records at it dropped.) A fixture of the tests cell reads its branch records
# unless it passes `coverage_branch_gate = False` (coverage.bzl). A library
# not on the list keeps BranchNotMeasured. mojo_library looks itself up by
# its label's exact string, so a row whose library moved, or a row spelled
# another way (`//src/x:x`), would be read by nothing: :branch_gate_rows
# (BUCK) fails unless every row names a Mojo library and is spelled as that
# library's label.
#
# A raising call in a `try:` body of its function is a decision of two arms
# (kind `try`: the call returned, it raised into the handler), so a
# library's tests must make each such call raise as well as return; a call
# whose error goes to its caller is not one (branch/README.md, "try"). A
# library whose `try:` bodies hold a shape the classifier refuses leaves
# the list, with the reason, rather than the rule being weakened.
#
# The decision on mutation testing (covcheck's --mutants, README.md "The
# mutants file"): once a package's branch coverage is enforced, mutation
# testing is not its enforced gate; its branch arms are. What the code does
# today: no build action passes --mutants, so mutation never gates a
# package. covcheck itself would still fail an enforce gate on a
# MutantSurvived finding if a gate were given --mutants (any finding exits
# 3 in enforce mode); making mutation results report-only there is future
# work, not done.
COVERAGE_BRANCH_GATE = {
    "komira//src/agg:agg": "its ten tests' branches all classify (228 arms of 7 files)",
    "komira//src/app_framework:app_framework": "its tests' branches all classify",
    "komira//src/app_registry_http:app_registry_http": "its tests' branches all classify",
    "komira//src/async_api:async_api": "its test's branches all classify (2 arms of 1 file)",
    "komira//src/bench:bench": "its two tests' branches all classify (58 arms of 2 files, 2 of them `try` arms)",
    "komira//src/byte_buffer:byte_buffer": "its eighteen tests' branches all classify (314 arms of 8 files)",
    "komira//src/cgroup:cgroup": "its tests' branches all classify",
    "komira//src/cli_flags:cli_flags": "its tests' branches all classify",
    "komira//src/clock:clock": "its test's branches all classify (2 arms of 1 file)",
    "komira//src/column_format:column_format": "its two tests' branches all classify (170 arms of 1 file)",
    "komira//src/compression:compression": "its four tests' branches all classify (100 arms of 6 files, 36 of them `try` arms)",
    "komira//src/counters:counters": "its six tests' branches all classify (80 arms of 3 files, 2 of them `try` arms)",
    "komira//src/db_source:db_source": "its tests' branches all classify",
    "komira//src/db_source_mysql:db_source_mysql": "its tests' branches all classify",
    "komira//src/db_source_postgres:db_source_postgres": "its tests' branches all classify",
    "komira//src/db_source_sqlite:db_source_sqlite": "its tests' branches all classify",
    "komira//src/device_login:device_login": "its tests' branches all classify",
    "komira//src/dynamic_filter:dynamic_filter": "its nine tests' branches all classify (76 arms of 5 files)",
    "komira//src/exec_types:exec_types": "its test's branches all classify (58 arms of 1 file)",
    "komira//src/fork_join:fork_join": "its test's branches all classify (26 arms of 1 file, 2 of them `try` arms)",
    "komira//src/fuse:fuse": "its tests' branches all classify",
    "komira//src/hashing:hashing": "its tests' branches all classify",
    "komira//src/hostkeeper_hook:hostkeeper_hook": "its tests' branches all classify",
    "komira//src/json:json": "its six tests' branches all classify (564 arms of 3 files)",
    "komira//src/jwks:jwks": "its test's branches all classify (6 arms of 2 files)",
    "komira//src/komira:komira": "its tests' branches all classify",
    "komira//src/komira_error:komira_error": "its tests' branches all classify",
    "komira//src/libc:libc": "its eight tests' branches all classify (94 arms of 5 files)",
    "komira//src/lz4:lz4": "its three tests' branches all classify (76 arms of 2 files, 16 of them `try` arms)",
    "komira//src/macos_sys:macos_sys": "its tests' branches all classify",
    "komira//src/name_registry:name_registry": "its test's branches all classify (32 arms of 1 file)",
    "komira//src/nfs3_server:nfs3_server": "its tests' branches all classify",
    "komira//src/oci_runtime:oci_runtime": "its tests' branches all classify",
    "komira//src/optimized_plan:optimized_plan": "its six tests' branches all classify (114 arms of 4 files)",
    # parquet left the list: ten of its tests' branches do not all
    # classify at this head, without the `try` rule as with it. An `or` and
    # an `and` whose result is returned (decode_helpers.mojo 210:9,
    # dict_gather_fused.mojo 144:31), and at calls in `try:` bodies
    # (def_level_bitmap.mojo 99:40 `read_byte(`, footer_header.mojo
    # 325:31, 326:35, 330:38 `byte_at(`) a select and a br on an inlined
    # callee's String flags carried through a `select`, which the String
    # rule does not read: the select refused before the rule, the br, a
    # call's compiler-made branch before, refused in a `try:` body by it.
    "komira//src/parquet_api:parquet_api": "its four tests' branches all classify (124 arms of 2 files)",
    "komira//src/parquet_codec:parquet_codec": "its 16 tests' branches all classify (416 arms of 8 files, 14 of them `try` arms)",
    "komira//src/password:password": "its tests' branches all classify",
    "komira//src/physical_plan:physical_plan": "its two tests' branches all classify (148 arms of 2 files)",
    "komira//src/plan_ir:plan_ir": "its 25 tests' branches all classify (1514 arms of 10 files)",
    "komira//src/plan_stats:plan_stats": "its test's branches all classify (116 arms of 2 files)",
    "komira//src/plist:plist": "its tests' branches all classify",
    "komira//src/protobuf:protobuf": "its two tests' branches all classify (106 arms of 2 files)",
    "komira//src/resources:resources": "its test's branches all classify (2 arms of 1 file)",
    "komira//src/retry:retry": "its six tests' branches all classify (74 arms of 4 files)",
    "komira//src/row_format:row_format": "its tests' branches all classify",
    "komira//src/s3_server:s3_server": "its tests' branches all classify",
    "komira//src/scalar_arithmetic:scalar_arithmetic": "its test's branches all classify (24 arms of 1 file)",
    "komira//src/secret_registry:secret_registry": "its test's branches all classify (16 arms of 2 files)",
    "komira//src/secret_store:secret_store": "its test's branches all classify (10 arms of 2 files)",
    "komira//src/snapshotter:snapshotter": "its two tests' branches all classify (30 arms of 1 file)",
    "komira//src/spsc_ring:spsc_ring": "its four tests' branches all classify (50 arms of 2 files, 2 of them `try` arms)",
    "komira//src/ssh_client:ssh_client": "its tests' branches all classify",
    "komira//src/ssh_keys:ssh_keys": "its tests' branches all classify",
    "komira//src/sync:sync": "its test's branches all classify (4 arms of 1 file)",
    "komira//src/tar:tar": "its tests' branches all classify",
    "komira//src/test_run_id:test_run_id": "its two tests' branches all classify (16 arms of 2 files, 4 of them `try` arms)",
    "komira//src/toml:toml": "its tests' branches all classify",
    "komira//src/trace:trace": "its eight tests' branches all classify (102 arms of 2 files)",
    "komira//src/tstr_codec:tstr_codec": "its tests' branches all classify",
    "komira//src/tstree_codec:tstree_codec": "its tests' branches all classify",
    "komira//src/udf:udf": "its four tests' branches all classify (36 arms of 1 file)",
    "komira//src/unicode_norm:unicode_norm": "its tests' branches all classify",
    "komira//src/uuid:uuid": "its test's branches all classify (84 arms of 2 files)",
    "komira//src/wkt:wkt": "its eight tests' branches all classify (556 arms of 6 files, 2 of them `try` arms)",
    "komira//src/zip:zip": "its tests' branches all classify",
    "komira//src/zip_testing:zip_testing": "its test's branches all classify",
    "komira//src/zlib:zlib": "its test's branches all classify (76 arms of 1 file, 2 of them `try` arms)",
    "komira//src/tests/e2e/komira_udf_e2e:komira_udf_e2e": "its four tests' branches all classify (16 arms of 1 file)",
    "komira//src/tests/helpers/komira_test_minio:komira_test_minio": "its two tests' branches all classify (110 arms of 4 files, 42 of them `try` arms)",
}
