"""The rules of affected.bxl that are DATA, not code.

A BXL script cannot read a text file, which is why the rules are Starlark
here. `cases.bxl` holds the shipped rows to the paths that must never be
left out (the build system, the prelude, the pinned buck2, the project
configuration).

  WIDEN   a changed file matching the pattern affects EVERY target of the
          check set: a change to it cannot be mapped to the targets it
          reaches, so none is left out. Each row is (pattern, reason).
  MAPPED  a changed file under a WIDEN row that cannot change how every
          target builds (Markdown, the data list of one check): the selector
          maps it through the graph like any other file, to the targets that
          own it and everything that depends on them (affected.bxl,
          `answer_config`). Each row is (patterns, reason); a file matching
          every pattern of a row is mapped. A rule, toolchain, platform,
          third-party pin or tool is never a row: mapped_cases.bxl holds that
          they still widen.
  INERT   a changed file matching the pattern that no target owns is not a
          reason to widen: it builds nothing. A change made only of such
          files reaches no target, and the selector refuses it (VACUOUS).
  HEAVY   checks that are costly and of a frozen or rarely edited program: a pull
          request that does not touch what a row owns leaves them out (below).
  UNIVERSE the target patterns of the check set: the graph the selector
          answers over, and the targets the aggregate `//ci:pr` holds
          (one file per root, ci/roots/: roots.bzl). The tests cell is its `functional` tree only:
          the rest of that cell fails by design.

A pattern is a path, `dir/**` (everything under dir), `text*` (a path
starting with text) or `*text` (a path ending with text). MAPPED wins over
WIDEN, and WIDEN over INERT. A file no target owns and no INERT row names widens too, so the
list never has to be complete to be safe.

This file lives under tools/build/, so changing it widens too.
"""

WIDEN = [
    (".buckconfig", "the project configuration is part of every target's configuration"),
    (".buckconfig.local.example", "the template of the machine's own configuration"),
    ("buck2", "the wrapper that runs the pinned buck2"),
    ("tools/buck2*", "the pinned buck2 changes how every action runs"),
    ("prelude/**", "the rules every target is declared with"),
    ("tools/build/**", "the Mojo rules, platforms, toolchains and build tooling are loaded by every target"),
    ("third_party/**", "a pinned third-party source or crate version reaches every target that links it"),
]

# Each is read only as a declared input of the targets that own it (a source of a check, a
# file of a package's `:doc_tree`), so the graph names what a change to it reaches.
# Markdown is never loaded by a rule. A Markdown file no target owns (under tools/build/cells/,
# outside UNIVERSE, say) falls to INERT: alone it is VACUOUS, never dropped from a widening.
# One row per line, in sorted order.
MAPPED = [
    (["third_party/**", "*.md"], "documentation: the package's `:doc_tree` and any target that reads the page own it"),
    (["tools/build/**", "*.md"], "documentation: the package's `:doc_tree` and any target that reads the page own it"),
    (["tools/build/lint/interpreter_allowlist.tsv"], "the data of `//tools/build/lint:interpreter_budget` (`allowlist`), read through `//:doc_tree`"),
    (["tools/build/package/release_set.txt"], "the data of `//tools/build/package:release_set_check` and `//release:release_checks_cases`, a source of each"),
    (["tools/build/platforms/limits.tsv"], "the data of `//:limits` (`limits`), read through `//:doc_tree`; no platform or rule reads it"),
    (["tools/build/selftest/graph/libkomira_engine_allowed.tsv"], "the data of the graph check `//tools/build/selftest/graph:libkomira_engine_free` (`allow`), a source of it"),
]

INERT = [
    "*.md",
    "LICENSE",
    ".gitignore",
    ".github/CODEOWNERS",
]

UNIVERSE = [
    # Not the toolchains cell's directory: its targets are toolchain rules, which exist
    # only configured and may not be the dependency of a plain target.
    "komira//... - komira//tools/build/cells/...",
    "tests//functional/...",
]

# The rule kinds that only name a source file or a group of them: building
# one builds nothing, so the aggregate `//ci:pr` need not hold it and the
# completeness guard does not ask for it. Every other kind is a check.
SOURCE_KINDS = [
    "prelude//core_rules.bzl:export_file",
    "prelude//core_rules.bzl:filegroup",
]

# The aggregate every pull request check builds, and its package.
AGGREGATE = "komira//ci:pr"

# The aggregate of the same check set without the roots of HEAVY (ci/BUCK declares it from
# the generated lists), which a change that owns none of them builds instead of AGGREGATE.
DEFAULT = "komira//ci:pr_default"

# Checks left off the default set. Each row is (target, own, roots, reason):
#   target  the heavy target: one compile action that needs several GB and minutes.
#   own     the paths whose change keeps it: a change with a file matching one of these
#           (patterns as in WIDEN) builds it and everything above it; a change with none
#           leaves out the target and every check that depends on it, WIDENED or not.
#   roots   the roots of the check set (ci/roots/, roots.bzl) that reach the target: DEFAULT is
#           the check set without them, and `default_guard.bxl:check` fails when DEFAULT
#           still reaches the target or a root here reaches nothing heavy.
#   reason  why it is left off.
# What a row costs: a change outside `own` that breaks the target is not found by the pull
# request check. The release builds neither of these roots, so it is not found there either.
HEAVY = [
    (
        "komira//src/so:libkomira_compile_threads_probe",
        [
            ".buckconfig",
            "ci/**",
            "src/so/BUCK",
            "tools/build/ci/**",
            "tools/build/mojo/compile.bzl",
            "tools/build/mojo/threads_probe.bzl",
            "tools/build/mojo/tools/threads_probe*",
            "tools/build/platforms/table.bzl",
            "tools/build/toolchains/BUCK",
            "tools/build/toolchains/defs.bzl",
        ],
        ["komira//src/so:libkomira_compile_threads_probe"],
        "one compile of libkomira's object on every thread (about 384 s of worker time) whose answer only a change to the Mojo compiler's pin (tools/build/platforms/table.bzl, the toolchains) or to the C-ABI compile rules can move",
    ),
]

# The kinds of buildrules' `mojo_package` (rules/mojo/defs.bzl) that only measure coverage: the
# kcov run of each test (`<stem>__cov`), its branch-count link, run, annotation and classification
# (`<stem>__pgo`, `__profdata`, `__ir`, `__info`) and the package's summary (`:coverage`). The
# two compiles of a test for them are `mojo_unit_rule`, the kind of its release compile too, so
# they are told apart by name: `<stem>__cov_bin` (the -O0 build kcov runs) and `<stem>__bc` (the
# bitcode). So is the linux-64 copy of a pinned system library that only those runs load, in a
# package whose graph has several subdirs (`syslib_<name>__linux_64`, a `mojo_system_lib_rule`
# beside the test runs' `syslib_<name>`). One per line, in sorted order.
_COVERAGE_KINDS = [
    "mojo_cov_branch_annotate_rule",
    "mojo_cov_branch_classify_rule",
    "mojo_cov_branch_run_rule",
    "mojo_cov_pgo_rule",
    "mojo_cov_run_rule",
    "mojo_cov_summary_rule",
]
_COVERAGE_COMPILES = [
    "bc",
    "cov_bin",
]

# The buildrules `mojo_package` packages whose `:coverage` no `:coverage_floor` reads (they have no
# `coverage_floor.txt`). A list, not a query of the graph: the check that holds the roots with a
# buildrules query (tools/build/side_by_side) answers each EXCLUDED row over a store that holds
# this repository's targets only, where a `deps` or `rdeps` that reaches the buildrules cell
# cannot be answered, so the row filters named packages by kind and name alone.
# coverage_selection_cases.bxl fails when the list is not exactly those packages, naming each to
# add or delete. One per line, in sorted order.
UNFLOORED_COVERAGE_PACKAGES = [
    "komira//src/app_record",
    "komira//src/arrow",
    "komira//src/arrow_ipc",
    "komira//src/async_rt",
    "komira//src/atomic_alias",
    "komira//src/auth_store",
    "komira//src/awslc",
    "komira//src/broker_proto",
    "komira//src/calendar_proto",
    "komira//src/chat_proto",
    "komira//src/contacts_proto",
    "komira//src/crm_proto",
    "komira//src/db",
    "komira//src/db_sqlite",
    "komira//src/directory",
    "komira//src/group_ratchet",
    "komira//src/http_core",
    "komira//src/identity_token",
    "komira//src/job_report_proto",
    "komira//src/jose",
    "komira//src/jwks",
    "komira//src/kg_code",
    "komira//src/kg_scip",
    "komira//src/komira",
    "komira//src/komira_error",
    "komira//src/mail_auth",
    "komira//src/managed_mail_proto",
    "komira//src/oci_runtime",
    "komira//src/plan_proto",
    "komira//src/plist",
    "komira//src/push_provider",
    "komira//src/scip_markdown",
    "komira//src/scip_mojo",
    "komira//src/ssh_keys",
    "komira//src/supervisor_proto",
    "komira//src/toml",
    "komira//src/unicode_norm",
    "komira//src/websocket",
]

def unfloored_coverage_pattern(packages):
    """The uquery expression of the coverage of `packages` (package labels, `komira//src/x`),
    each a `mojo_package` with no floor: their targets of `_COVERAGE_KINDS` (`:coverage` among
    them), their `mojo_unit_rule` compiles `<stem>__bc` and `<stem>__cov_bin`, and the coverage
    runs' system libraries `syslib_<name>__linux_64`. In a package with no floor each of these is
    coverage only; a package with a floor is never listed, since its floor is a check of the pull
    request."""
    scope = "({})".format(" + ".join([p + ":" for p in packages]))
    kinds = "kind('^({})$', {})".format("|".join(_COVERAGE_KINDS), scope)
    compiles = "attrregexfilter(name, '__({})$', kind('^mojo_unit_rule$', {}))".format("|".join(_COVERAGE_COMPILES), scope)
    libs = "attrregexfilter(name, '^syslib_.+__linux_64$', kind('^mojo_system_lib_rule$', {}))".format(scope)
    return "{} + {} + {}".format(kinds, compiles, libs)

def twins_pattern(package):
    """The uquery expression of the macOS twins of the common-task examples of `package` and
    their aggregate (python/task_examples.bzl, tools/build/mojo/task_examples.bzl): its targets
    named `<target>_macos_arm64`."""
    return "attrregexfilter(name, '_macos_arm64$', {}:)".format(package)

# The checks `//ci:pr` leaves out on purpose, each a (pattern, reason): the Python checks, and
# targets built on request and never by a pull request (integration targets, macOS builds, a
# benchmark of the engine in process). On the Python ones:
# Python serves only the Python SDK and its py_tests (tests/python_closure_allowlist.bzl,
# PYTHON_SURFACE). The aggregate holds no Python rule; `python_guard.bxl:check` fails when it
# reaches one. A pattern that no longer names a package fails the generator and the guards: delete
# the row with the package. (The README e2e's targets, tools/build/readme_e2e/README.md, were
# a row here while the pinned mopm lacked `--overlay`; they are Python-free and in the check now.)
_Q6_PROBE = "the Q6 phase probe (src/sql_shell/bench_q6_phases/README.md), the program and the targets that run it: a measurement of the engine in process, the program compiled with the phase timers at -O3 and run over TPC-H scale factor 1 at up to 88 threads, a benchmark and not a build-and-unit-test check (B9); it is built on request (`./buck2 build komira//src/sql_shell:q6_phase_probe`). The library's welded tests (`komira//src/sql_shell:bench_q6_phases`: the phases, the JSON, the plan text and the refusals of a probe run) and TPC-H q6's answer at scale factor 1 (`komira//src/sql_shell:bench_plan_answers`) stay in the check; the staging program, `komira//src/sql_shell:komira_bench_q6_stage_main`, stays in the check through `komira//src/tpch_answers:tpch_sf1`"

_MCP_OFF = "the MCP server of a docs_site (buildrules rules/docs, `:<name>_mcp`), red by design with `mcp-off` while its docs.toml declares no `[api.mcp]`: buildrules gives it no docs_site label, so no change selects it, and it is built only when asked for"

EXCLUDED = [
    ("komira//node/docs/tasks:docs_mcp", _MCP_OFF),
    ("komira//python/docs/tasks:docs_mcp", _MCP_OFF),
    ("komira//skills/komira:docs_mcp", _MCP_OFF),
    ("komira//src/cgroup/integration:cgroup_integration", "the cases of the cgroup package on the host's real cgroup v2: it reads /proc/self/cgroup and /sys/fs/cgroup and makes a child of the process's own cgroup, so it is run on the farm by name (`buck2 test //src/cgroup/integration:cgroup_integration`) and never by a pull request (the scratch-tree tests of the package are the aggregate's)"),
    ("komira//src/db_source_mysql:db_source_mysql_integration", "komira's MySQL scan kinds against the pinned MySQL server it starts, held to the pinned DuckDB's mysql extension: a named integration target that runs on the farm and never in the pull request's check (B9; docs/design/database_source.md, \"What runs on the farm outside the check\"); it is run on request (`./buck2 test komira//src/db_source_mysql:db_source_mysql_integration`), and the same kinds are held against the fake server in the check by db_source_mysql's welded tests"),
    ("komira//src/db_source_postgres:db_source_postgres_integration", "komira's Postgres scan kinds against the pinned PostgreSQL server it starts, held to the pinned DuckDB's postgres extension: a named integration target that runs on the farm and never in the pull request's check (B9; docs/design/database_source.md, \"What runs on the farm outside the check\"); it is run on request (`./buck2 test komira//src/db_source_postgres:db_source_postgres_integration`), and the same kinds are held against the fake server in the check by db_source_postgres's welded tests"),
    ("komira//src/sql_shell:komira_bench_q6_phases_main", _Q6_PROBE),
    ("komira//src/sql_shell:q6_phase_probe", _Q6_PROBE),
    ("komira//src/sql_shell:q6_phase_probe_decode_sweep", _Q6_PROBE),
    ("komira//src/sql_shell:q6_phase_probe_repeat", _Q6_PROBE),
    ("komira//third_party/python/...", "the pinned CPython and wheels: inputs of Python tests only"),
    ("tests//functional/surface_capability_matrix/src/tests/e2e/pandas_e2e:test_mac", "the surface capability matrix's fixture of a test incompatible with Linux (its negative `incompatible`): the lint only analyses it, and a change that selects it by name, such as one to src/scip_mojo/libraries.bzl, would fail the Linux build as incompatible"),
    ("tests//negative/proto/messages_only:svc_full_proto", "a negative fixture that fails to compile on purpose (its generated client imports `grpc`, which its `deps` do not name; tools/build/selftest/red_builds_proto.zig holds that failure): tests//functional/proto/messages_only:svc_full_proto_client reads only its `[gen]` sub-target, which puts the fixture in the selector's graph, so a change that reaches the toolchain's closure (release/readme_e2e/packages.bzl, which tools/build/lint/BUCK loads) would select it by name and fail the build"),
    ("komira//release/ci/tests:", "py_test of the CI scripts, not of the Python SDK"),
    ("komira//release:darwin_src_libs", "the macOS arm64 build of every //src library: it is built for the darwin-arm64 platform on the farm's macOS workers by release-macos.yml (step `build every //src library for macOS`), never by a pull request; cases.bxl holds its committed files to the graph (release/darwin_src.bxl), and release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl), and a Linux build of its libraries is the aggregate's own"),
    ("komira//release:mopm_darwin_libs", "the macOS arm64 build of the release: it is built for the darwin-arm64 platform on the farm's macOS workers by release-macos.yml (job release-macos) and never by the Linux part of the check (a Linux build of its libraries is the aggregate's own)"),
    ("komira//release:mopm_release_artifacts", "the directory release.yml's mopm-stage stages: //release:mopm_artifacts and the macOS set, which its transition configures for darwin-arm64, so it needs the macOS execution platform that only the step building it registers (and it is incompatible without -c komira_release.mac_tree=true); release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl), and both its halves are checked on their own (//release:mopm_artifacts by the aggregate, the macOS set by release-macos.yml)"),
    ("komira//python:komira_wheel_macos_arm64", "the macOS arm64 wheel: it is built for the darwin-arm64 platform on the farm's macOS workers by pypi.yml (job build-macos-arm64), and by the examples' macOS twins (the row of twins_pattern below), never by a pull request (the Linux wheel and the wheel rule's own cases are the aggregate's)"),
    ("komira//python:tpch_via_wheel_test", "TPC-H q1 to q22 at scale factor 1 through the installed wheel against DuckDB: 22 engine queries over staged sf1 data, a validation run and not a build-and-unit-test check (B9); it is built on request (`./buck2 build komira//python:tpch_via_wheel_test`), and the answer check it uses is held in the pull request by `//python/tests:tpch_compare_test`"),
    ("komira//python:wheel_install_test_macos_arm64", "the macOS arm64 wheel's install test: it runs on the farm's macOS workers in pypi.yml (job build-macos-arm64), and never in a pull request (the Linux install tests are the aggregate's)"),
    (twins_pattern("komira//python/docs/tasks"), "the macOS twins of the common-task examples and their aggregate, `komira//python/docs/tasks:<target>_macos_arm64` (python/task_examples.bzl): each example and probe run on the macOS arm64 wheel, configured for darwin-arm64 alone, so the Linux part never builds them; release-macos.yml builds the aggregate after the merge (step `build the macOS Python harness tests`); each example's Linux run, `komira//python/docs/tasks:<rank>-<slug>`, is the aggregate's, through `komira//python/docs/tasks:examples`"),
    (twins_pattern("komira//src/komira/docs/tasks"), "the macOS twins of the Mojo common-task examples and of the runner's passing case, and the twins' aggregate, `komira//src/komira/docs/tasks:<target>_macos_arm64` (tools/build/mojo/task_examples.bzl): each run compiled against the komira package built for darwin-arm64 and run on a farm Mac, configured for darwin-arm64 alone, so the Linux part never builds them; release-macos.yml builds them after the merge (step `build the macOS Python harness tests`); each run's Linux twin is the aggregate's, through `komira//src/komira/docs/tasks:examples` and the runner's cases"),
    (unfloored_coverage_pattern(UNFLOORED_COVERAGE_PACKAGES), "the coverage of each buildrules `mojo_package` with no `coverage_floor.txt`, UNFLOORED_COVERAGE_PACKAGES (`:coverage`, each test's kcov run and its -O0 compile `<stem>__cov`, `<stem>__cov_bin`, its branch counts `<stem>__bc`, `__pgo`, `__profdata`, `__ir`, `__info`, and the system libraries only those runs load, `syslib_<name>__linux_64`): no check of the pull request reads it, as no check reads a `mojo_library`'s coverage, which exists only with `-c komira.coverage=true`; coverage.yml builds it after the merge (`:coverage[reports]`, `:coverage[branches]`) and checks the package's `coverage_held` against it. The `:coverage` of a package with a floor is read by its `:coverage_floor`, a check, and stays (coverage_selection_cases.bxl)"),
    ("komira//python/docs/task_tree_fixture/...", "the two task trees of tools/build/ci/tasks_cases.bzl, configured by cases.bxl to hold that a task directory added changes no generated target list; their wheel and driver are placeholders, so they are analysed and never built (a change to them alone selects only these, so the selector answers with the whole aggregate)"),
    ("komira//python/tests:pyarrow-25.0.1-cp311-cp311-macosx_12_0_arm64.whl", "the pinned macOS arm64 pyarrow wheel of CPython 3.11, which only the common-task examples' macOS run on 3.11 reads (komira//python/docs/tasks:examples_py311_macos_arm64, built by release-macos.yml): it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python/tests:pyarrow-25.0.1-cp312-cp312-macosx_12_0_arm64.whl", "the pinned macOS arm64 pyarrow wheel of CPython 3.12, which only the common-task examples' macOS run on 3.12 reads (komira//python/docs/tasks:examples_py312_macos_arm64, built by release-macos.yml): it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python/tests:pyarrow-25.0.1-cp313-cp313-macosx_12_0_arm64.whl", "the pinned macOS arm64 pyarrow wheel, which only the macOS wheel's install test and the examples' macOS twins read (komira//python:wheel_install_test_macos_arm64, above): it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python/tests:pyarrow-25.0.1-cp314-cp314-macosx_12_0_arm64.whl", "the pinned macOS arm64 pyarrow wheel of CPython 3.14, which only the common-task examples' macOS run on 3.14 reads (komira//python/docs/tasks:examples_py314_macos_arm64, built by release-macos.yml): it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python/tests:protobuf-7.36.2-cp310-abi3-macosx_10_9_universal2.whl", "the pinned macOS protobuf wheel, which only the macOS wheel's install test and the examples' macOS twins read (komira//python:wheel_install_test_macos_arm64, above): it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python/tests:protobuf-5.29.1-cp38-abi3-macosx_10_9_universal2.whl", "the pinned macOS file of the protobuf lower edge, which only the CPython 3.13 edge wheel (komira//python/tests:protobuf-5.29.1) reads when it is configured for macOS: it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python/tests:protobuf-5.28.3-cp38-abi3-macosx_10_9_universal2.whl", "the pinned macOS file of the protobuf release below the range, which only the CPython 3.13 edge wheel (komira//python/tests:protobuf-5.28.3) reads when it is configured for macOS: it is compatible with darwin-arm64 alone, so a change to python/tests/BUCK that selects it by name would fail the Linux build as incompatible"),
    ("komira//python:wheel_libs_macos_arm64", "the macOS arm64 wheel read back, its libraries loaded from it alone: built for darwin-arm64 by pypi.yml (job build-macos-arm64) only, never by a pull request (the Linux wheel's check and the tool's unit tests are the aggregate's)"),
    ("komira//python:wheel_same_macos_arm64", "the macOS arm64 wheel held to the Linux wheel's package: built for darwin-arm64 by pypi.yml (job build-macos-arm64) only, never by a pull request (the tool's unit tests are the aggregate's)"),
    ("komira//python/smoke:pypi_smoke_macos_arm64", "the smoke driver built for macOS arm64, which pypi.yml's smoke jobs run on a hosted macOS runner; built for darwin-arm64 by pypi.yml (job build-macos-arm64) only (the Linux driver and its unit tests are the aggregate's)"),
    ("komira//node/docs/tasks:install_from_npmjs", "the TypeScript task examples against a staged npm version as npmjs.com serves it: npm.yml's staged-test job downloads its tarballs from the registry into node/docs/tasks/npmjs/ (not in the repository) and then builds it on the farm; in a checkout the folder is empty, so the install fails, and the Linux run against the tarballs built here, //node/docs/tasks:install_from_registry, is the aggregate's"),
    ("komira//node/docs/tasks:install_from_npmjs_macos_arm64", "the same on macOS arm64: npm.yml's staged-test-macos-arm64 job builds it on the farm's macOS workers after downloading the tarballs, never a pull request; release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl)"),
    ("komira//node/docs/tasks:install_from_registry_macos_arm64", "the TypeScript task examples against the npm packages installed by name from a loopback registry on macOS arm64: they run on the farm's macOS workers in npm.yml (job build-macos-arm64), and never in a pull request (the Linux run, //node/docs/tasks:install_from_registry, is the aggregate's); release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl)"),
    ("komira//node:package_macos_arm64", "the macOS arm64 npm platform package: it is built for the darwin-arm64 platform on the farm's macOS workers by npm.yml (job build-macos-arm64), and never by a pull request (the linux-x64 package and the npm rule's own cases are the aggregate's); release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl)"),
    ("komira//node:install_test_macos_arm64", "the npm packages' macOS arm64 install test: it runs on the farm's macOS workers in npm.yml (job build-macos-arm64), and never in a pull request (the Linux install test, //node:install_test, is the aggregate's); release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl)"),
    ("komira//release:npm_packages_macos_arm64", "the npm release set with the macOS arm64 package, which its transition configures for darwin-arm64, so it needs the macOS execution platform that only npm.yml's macOS job registers (and it is incompatible without -c komira_release.mac_tree=true); release-macos.yml's last step configures and analyses it (release/darwin_analysis.bxl), and its Linux half is the aggregate's (//release:npm_packages, //node:package_with_macos_arm64)"),
    ("komira//src/tests/e2e/komira_tls_interop_e2e:test_komira_client_vs_cpython_server", "runs a CPython peer, not a test of the Python SDK"),
    ("komira//third_party/duckdb:mysql_scanner.duckdb_extension.gz", "the pinned DuckDB mysql extension, which only komira//src/db_source_mysql:db_source_mysql_integration (above) loads"),
    ("komira//third_party/duckdb:mysql_scanner_extension", "the pinned DuckDB mysql extension, unpacked, which only komira//src/db_source_mysql:db_source_mysql_integration (above) loads"),
    ("komira//third_party/duckdb:postgres_scanner.duckdb_extension.gz", "the pinned DuckDB postgres extension, which only komira//src/db_source_postgres:db_source_postgres_integration (above) loads"),
    ("komira//third_party/duckdb:postgres_scanner_extension", "the pinned DuckDB postgres extension, unpacked, which only komira//src/db_source_postgres:db_source_postgres_integration (above) loads"),
    ("komira//third_party/mysql/...", "the pinned MySQL server and its libraries, which only komira//src/db_source_mysql:db_source_mysql_integration (above) runs"),
    ("komira//third_party/postgresql/...", "the pinned PostgreSQL server and its libraries, which only komira//src/db_source_postgres:db_source_postgres_integration (above) runs"),
    ("komira//src/tests/e2e/komira_tls_interop_e2e:test_cpython_client_vs_komira_server", "runs a CPython peer, not a test of the Python SDK"),
    ("komira//src/tests/e2e/komira_tls_interop_e2e:test_komira_client_refuses_cpython_server", "runs a CPython peer, not a test of the Python SDK"),
]
