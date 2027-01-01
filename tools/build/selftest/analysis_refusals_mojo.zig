//! analysis_refusals_mojo: the Mojo rules' analysis refusals, each with its
//! exact message (tools/build/mojo/defs.bzl, test_runtime.bzl, test_deps.bzl,
//! defines.bzl, runs_on.bzl, test_limit.bzl).
//!
//!   - a binary naming a library's `[ungated]` sub-target in `deps` (no gate
//!     bypass), and a `deps` entry that is neither a Mojo package nor a C/C++
//!     library: catches `[ungated]` returning MojoInfo, or such deps skipped;
//!   - a mojo_shared_lib with empty `exports`: catches the empty-exports
//!     `fail()` deleted;
//!   - test_data and test_deps refusals (a bad data destination, a
//!     destination both file and directory, data keyed to no test, an env
//!     name the runner owns or that is no shell name, a test_deps entry that
//!     is no package or is also in deps): catches the shell-name check of
//!     test_runtime.bzl deleted;
//!   - assert level, defines and memory cap refusals: catches the
//!     define-twice `fail()` deleted;
//!   - a Mojo task tree whose examples import a package the release does
//!     not publish, and a task run naming both a task and a probe
//!     (task_examples.bzl): catches package_deps or the one-program check
//!     deleted;
//!   - an optimization level `mojo build` does not accept (opt_level.bzl):
//!     catches the level check of opt_level_args deleted;
//!   - the build setting's refusals (runs_on.bzl): each refused input of
//!     the table of mopm's spec/build-settings.md on Linux, with `runs_on`
//!     and `host` for its `[build]` and `mopm_runs_on` and `mopm_host` for
//!     its flags (tests//negative/runs_on), on a mojo_binary, a mojo_test and
//!     a mojo_shared_lib, and a `defines` entry naming MOPM_RUNS_ON or
//!     MOPM_HOST: catches a check of the resolver deleted, the `-c` value not
//!     checked when it replaces the attribute, or a rule not calling it;
//!   - a package named in `closure_excludes` reached through `deps`, one row
//!     per package the host profile's, the lowering package's and the plan
//!     expressions' closures refuse (tests//negative/closure_excludes names
//!     them): catches the closure check deleted, or the names compared by
//!     prefix.
const std = @import("std");
const lib = @import("lib/lib.zig");

const ROWS = [_]lib.Row{
    .{
        .name = "gate_bypass_refused",
        .target = "tests//negative/libgate_bad:bypass_consumer",
        .text = " provides neither MojoInfo (a Mojo package) nor MergedLinkInfo (a C/C++ library)",
        .also = &.{ "tests//negative/libgate_bad:bypass_consumer (", ": dep tests//negative/libgate_bad:libgate_bad[ungated] (" },
    },
    .{
        .name = "sharedlib_empty_exports_refused",
        .target = "tests//negative/shared_lib:empty_exports",
        .text = "`exports` is empty: a gate that expects no symbol checks nothing",
        .also = &.{ "tests//negative/shared_lib:empty_exports (" },
    },
    .{
        .name = "td_bad_dest",
        .target = "tests//negative/test_data:bad_dest",
        .text = "tests//negative/test_data:bad_dest: test_data[\"tests/test_reads_declared.mojo\"]: data destination \"../escape.txt\" holds an empty, `.` or `..` segment",
    },
    .{
        .name = "td_bad_dest_clash",
        .target = "tests//negative/test_data:bad_dest_clash",
        .text = "tests//negative/test_data:bad_dest_clash: test_data[\"tests/test_reads_declared.mojo\"]: data destination \"a\" is both a file and the directory of \"a/b.txt\"",
    },
    .{
        .name = "td_bad_data_entry",
        .target = "tests//negative/test_data:bad_data_entry",
        .text = "tests//negative/test_data:bad_data_entry: test_data[\"tests/test_nope.mojo\"]: not a test_srcs entry (entries: tests/test_reads_declared.mojo). Data keyed to no test is staged for nothing.",
    },
    .{
        .name = "td_bad_env_owned",
        .target = "tests//negative/test_data:bad_env_owned",
        .text = "tests//negative/test_data:bad_env_owned: test_env: env sets TEST_TMPDIR, which the test runner sets itself (runner-owned: PATH, LD_LIBRARY_PATH, LD_PRELOAD, DYLD_LIBRARY_PATH, DYLD_FALLBACK_LIBRARY_PATH, DYLD_INSERT_LIBRARIES, TMPDIR, TEST_TMPDIR, HOME, PWD)",
    },
    .{
        .name = "td_test_deps_not_mojo",
        .target = "tests//negative/test_deps:not_mojo",
        .text = "tests//negative/test_deps:not_mojo: test_deps entry tests//negative/test_deps:not_a_package is not a Mojo package (a mojo_library); test_deps holds test-support packages only",
    },
    .{
        .name = "td_test_deps_also_in_deps",
        .target = "tests//negative/test_deps:also_in_deps",
        .text = "tests//negative/test_deps:also_in_deps: tests//functional/test_deps:tdhelper is in both deps and test_deps; a test already sees every dep, so name it once, in deps",
    },
    .{
        .name = "td_bad_env_name",
        .target = "tests//negative/test_data:bad_env_name",
        .text = "tests//negative/test_data:bad_env_name: env: env name \"NOT-A-NAME\" is not a shell variable name",
    },
    .{
        .name = "assert_level_bad_level",
        .target = "tests//negative/assert_level:bad_level",
        .text = "tests//negative/assert_level:bad_level: test_assert_level `fast` is not one of none, warn, safe, all",
    },
    .{
        .name = "assert_level_bad_binary_level",
        .target = "tests//negative/assert_level:bad_binary_level",
        .text = "tests//negative/assert_level:bad_binary_level: assert_level `off` is not one of none, warn, safe, all",
    },
    .{
        .name = "assert_level_define_assert",
        .target = "tests//negative/assert_level:define_assert",
        .text = "tests//negative/assert_level:define_assert: test_defines sets ASSERT; set `test_assert_level` instead",
    },
    .{
        .name = "assert_level_define_not_identifier",
        .target = "tests//negative/assert_level:define_not_identifier",
        .text = "tests//negative/assert_level:define_not_identifier: defines entry \"1ST=x\" is not NAME or NAME=VALUE with NAME an identifier",
    },
    .{
        .name = "assert_level_define_twice",
        .target = "tests//negative/assert_level:define_twice",
        .text = "tests//negative/assert_level:define_twice: defines sets KOMIRA_X twice",
    },
    .{
        .name = "assert_level_bad_cap",
        .target = "tests//negative/assert_level:bad_cap",
        .text = "tests//negative/assert_level:bad_cap: test_memory_cap_mib is -1; it must be a number of MiB, or 0 for no cap",
    },
    .{
        .name = "hang_limit_zero",
        .target = "tests//negative/mojo_hang:bad_limit",
        .text = "tests//negative/mojo_hang:bad_limit: test_hang_limit_s = 0 must be a positive number of seconds",
    },
    .{
        .name = "mojo_task_examples_not_a_package",
        .target = "tests//negative/mojo_task_examples/not_a_package:examples",
        .text = "mojo_task_examples: `no_such_package` is not a package of release/readme_e2e/packages.bzl, so a reader cannot install what its examples import",
        .cfg = &.{ "mojo_task_examples.case=not_a_package" },
    },
    .{
        .name = "mojo_task_examples_task_and_probe",
        .target = "tests//negative/mojo_task_examples/task_and_probe:both",
        .text = "tests//negative/mojo_task_examples/task_and_probe:both: name exactly one of task and probe",
    },
    .{
        .name = "opt_bad_level",
        .target = "tests//negative/opt_level:bad_level",
        .text = "tests//negative/opt_level:bad_level: optimization level `fast` is not one of 0, 1, 2, 3",
    },
    .{
        .name = "runs_on_attr_empty_place",
        .target = "tests//negative/runs_on:attr_empty_place",
        .text = "tests//negative/runs_on:attr_empty_place: runs_on = \"\" is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\"",
    },
    .{
        .name = "runs_on_attr_host_no_place",
        .target = "tests//negative/runs_on:attr_host_no_place",
        .text = "tests//negative/runs_on:attr_host_no_place: host is only for runs_on = \"machine\"; this target sets no runs_on (set runs_on = \"machine\")",
    },
    .{
        .name = "runs_on_attr_host_on_aws_lambda",
        .target = "tests//negative/runs_on:attr_host_on_aws_lambda",
        .text = "tests//negative/runs_on:attr_host_on_aws_lambda: host is only for runs_on = \"machine\"; a Lambda function does not own its host (remove host)",
    },
    .{
        .name = "runs_on_attr_host_on_cloud_run",
        .target = "tests//negative/runs_on:attr_host_on_cloud_run",
        .text = "tests//negative/runs_on:attr_host_on_cloud_run: host is only for runs_on = \"machine\"; a Cloud Run service does not own its host (remove host)",
    },
    .{
        .name = "runs_on_attr_machine_no_host",
        .target = "tests//negative/runs_on:attr_machine_no_host",
        .text = "tests//negative/runs_on:attr_machine_no_host: runs_on = \"machine\" needs host = \"shared\" or host = \"owned\"",
    },
    .{
        .name = "runs_on_attr_unknown_host",
        .target = "tests//negative/runs_on:attr_unknown_host",
        .text = "tests//negative/runs_on:attr_unknown_host: host = \"dedicated\" is not a host mopm knows; use \"shared\" or \"owned\"",
    },
    .{
        .name = "runs_on_attr_unknown_place",
        .target = "tests//negative/runs_on:attr_unknown_place",
        .text = "tests//negative/runs_on:attr_unknown_place: runs_on = \"lambda\" is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\"",
    },
    .{
        .name = "runs_on_cfg_aws_lambda_host",
        .target = "tests//negative/runs_on:cfg_aws_lambda_host",
        .text = "tests//negative/runs_on:cfg_aws_lambda_host: -c mopm.host=owned: host is only for runs_on = \"machine\"; this build runs on \"aws-lambda\"",
    },
    .{
        .name = "runs_on_cfg_host_on_aws_lambda",
        .target = "tests//negative/runs_on:cfg_host_on_aws_lambda",
        .text = "tests//negative/runs_on:cfg_host_on_aws_lambda: -c mopm.host=shared: host is only for runs_on = \"machine\"; this build runs on \"aws-lambda\"",
    },
    .{
        .name = "runs_on_cfg_host_on_cloud_run",
        .target = "tests//negative/runs_on:cfg_host_on_cloud_run",
        .text = "tests//negative/runs_on:cfg_host_on_cloud_run: -c mopm.host=owned: host is only for runs_on = \"machine\"; this build runs on \"cloud-run\"",
    },
    .{
        .name = "runs_on_cfg_machine_no_host",
        .target = "tests//negative/runs_on:cfg_machine_no_host",
        .text = "tests//negative/runs_on:cfg_machine_no_host: -c mopm.runs_on=machine: runs_on = \"machine\" needs -c mopm.host=shared or -c mopm.host=owned",
    },
    .{
        .name = "runs_on_cfg_only_host",
        .target = "tests//negative/runs_on:cfg_only_host",
        .text = "tests//negative/runs_on:cfg_only_host: -c mopm.host=owned: host is only for runs_on = \"machine\"; this build names no place (pass -c mopm.runs_on=machine)",
    },
    .{
        .name = "runs_on_cfg_only_machine",
        .target = "tests//negative/runs_on:cfg_only_machine",
        .text = "tests//negative/runs_on:cfg_only_machine: -c mopm.runs_on=machine: runs_on = \"machine\" needs -c mopm.host=shared or -c mopm.host=owned",
    },
    .{
        .name = "runs_on_cfg_unknown_host",
        .target = "tests//negative/runs_on:cfg_unknown_host",
        .text = "tests//negative/runs_on:cfg_unknown_host: -c mopm.host=dedicated: \"dedicated\" is not a host mopm knows; use \"shared\" or \"owned\"",
    },
    .{
        .name = "runs_on_cfg_unknown_place",
        .target = "tests//negative/runs_on:cfg_unknown_place",
        .text = "tests//negative/runs_on:cfg_unknown_place: -c mopm.runs_on=lambda: \"lambda\" is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\"",
    },
    .{
        .name = "runs_on_cfg_unknown_place_over_attr",
        .target = "tests//negative/runs_on:cfg_unknown_place_over_attr",
        .text = "tests//negative/runs_on:cfg_unknown_place_over_attr: -c mopm.runs_on=lambda: \"lambda\" is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\"",
    },
    .{
        .name = "runs_on_defines_runs_on",
        .target = "tests//negative/runs_on:defines_runs_on",
        .text = "tests//negative/runs_on:defines_runs_on: defines sets MOPM_RUNS_ON; set `runs_on` instead",
    },
    .{
        .name = "runs_on_so_attr_unknown_place",
        .target = "tests//negative/runs_on:so_attr_unknown_place",
        .text = "tests//negative/runs_on:so_attr_unknown_place: runs_on = \"lambda\" is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\"",
    },
    .{
        .name = "runs_on_test_cfg_host_on_cloud_run",
        .target = "tests//negative/runs_on:test_cfg_host_on_cloud_run",
        .text = "tests//negative/runs_on:test_cfg_host_on_cloud_run: -c mopm.host=owned: host is only for runs_on = \"machine\"; this build runs on \"cloud-run\"",
    },
    .{
        .name = "runs_on_test_defines_host",
        .target = "tests//negative/runs_on:test_defines_host",
        .text = "tests//negative/runs_on:test_defines_host: defines sets MOPM_HOST; set `host` instead",
    },
    .{
        .name = "c_dep_kind",
        .target = "tests//negative/c_deps:bad_dep",
        .text = " provides neither MojoInfo (a Mojo package) nor MergedLinkInfo (a C/C++ library)",
        .also = &.{ "tests//negative/c_deps:bad_dep (", ": dep tests//negative/c_deps:not_a_library (" },
    },
    .{
        .name = "closure_excludes_fs",
        .target = "tests//negative/closure_excludes:fs",
        .text = "tests//negative/closure_excludes:fs: `fs` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_objectstore",
        .target = "tests//negative/closure_excludes:objectstore",
        .text = "tests//negative/closure_excludes:objectstore: `objectstore` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_async_runtime",
        .target = "tests//negative/closure_excludes:async_runtime",
        .text = "tests//negative/closure_excludes:async_runtime: `async_rt` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_shuffle",
        .target = "tests//negative/closure_excludes:shuffle",
        .text = "tests//negative/closure_excludes:shuffle: `shuffle` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_row_format",
        .target = "tests//negative/closure_excludes:row_format",
        .text = "tests//negative/closure_excludes:row_format: `row_format` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_engine_runtime",
        .target = "tests//negative/closure_excludes:engine_runtime",
        .text = "tests//negative/closure_excludes:engine_runtime: `engine_runtime` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_optimizer",
        .target = "tests//negative/closure_excludes:optimizer",
        .text = "tests//negative/closure_excludes:optimizer: `optimizer` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
    .{
        .name = "closure_excludes_sql",
        .target = "tests//negative/closure_excludes:sql",
        .text = "tests//negative/closure_excludes:sql: `sql` is in the closure of `deps`, which `closure_excludes` refuses; remove the dependency that brings it",
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&ROWS);
}

pub fn main() u8 {
    return lib.main(body);
}
