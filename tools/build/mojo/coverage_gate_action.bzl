"""The `mojo_cov_gate` action of a coverage gate (coverage.bzl): `cov_gate`
over a MojoCoverageGateInfo's staged sources and reports, in a coverage
mode, with `--info-package` for a test-only package (its package's
directory in its cell is one of COVERAGE_INFO_ONLY_DIRS, policy.bzl, or
under one). A library's gate, a `<name>_cov_gate` and a mojo_shared_lib's
gate all declare it through gate_action."""

load("@komira//tools/build/coverage:policy.bzl", "COVERAGE_INFO_ONLY_DIRS", "COVERAGE_TARGET_BP")

def _checked_info_dirs(dirs):
    """COVERAGE_INFO_ONLY_DIRS (policy.bzl), each a directory relative to a
    cell's root: not empty, no leading or trailing `/`, no empty, `.` or
    `..` segment. Fails at load naming the entry otherwise: a malformed
    entry would match no package and hold the test-only packages it meant
    to the target, silently."""
    for d in dirs:
        if type(d) != "string" or d == "" or d.startswith("/") or d.endswith("/") or [s for s in d.split("/") if s in ("", ".", "..")]:
            fail("COVERAGE_INFO_ONLY_DIRS (tools/build/coverage/policy.bzl): {} is not a directory relative to a cell's root (no leading or trailing /, no empty, . or .. segment)".format(repr(d)))
    return dirs

_INFO_DIRS = _checked_info_dirs(COVERAGE_INFO_ONLY_DIRS)

def _info_only(label):
    """Whether `label`'s package is test-only: its directory, relative to its
    cell's root, is one of COVERAGE_INFO_ONLY_DIRS (policy.bzl) or under one,
    at a segment boundary (`src/tests` covers `src/tests/x`, not
    `src/testsuite`)."""
    for d in _INFO_DIRS:
        if label.package == d or label.package.startswith(d + "/"):
            return True
    return False

def gate_action(actions, bb, gate_dir, mode, info, prefix):
    """Declares the `mojo_cov_gate` action of `info` (MojoCoverageGateInfo):
    `cov_gate` of `gate_dir` (a cov_gate_dir dependency) in `mode` over
    `info.files` staged as `<prefix>root` and the list of its test sources
    `<prefix>tests.txt`, and its hold (`info.held`, or a marker that holds
    nothing, `<prefix>held`), writing `<prefix>result.json`, `<prefix>summary.md`
    and `<prefix>gate.passed`. The branch records follow the reports after
    the argument `--branch-lcov` (none, and no such argument, for a library
    with no test). For a test-only package (_info_only), `--info-package`
    and its package come before the reports."""
    d = gate_dir[DefaultInfo].default_outputs[0]
    root = actions.copied_dir(prefix + "root", info.files)
    tests = actions.write(prefix + "tests.txt", "".join([t + "\n" for t in info.test_paths]))
    held = info.held or actions.write(prefix + "held", "# Not held: the package has no coverage_held.\n")
    result = actions.declare_output(prefix + "result.json")
    summary = actions.declare_output(prefix + "summary.md")
    marker = actions.declare_output(prefix + "gate.passed")
    actions.run(
        cmd_args(
            d.project("cov_gate"),
            bb,
            "{} [coverage gate]".format(info.label),
            info.package,
            mode,
            str(COVERAGE_TARGET_BP),
            root,
            tests,
            held,
            result.as_output(),
            summary.as_output(),
            marker.as_output(),
            ["--info-package", info.package] if _info_only(info.label) else [],
            info.reports,
            ["--branch-lcov"] + info.branch_infos if info.branch_infos else [],
            hidden = d,
        ),
        category = "mojo_cov_gate",
    )
    return struct(marker = marker, result = result, summary = summary)
