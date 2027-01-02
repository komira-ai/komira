"""The macOS arm64 build of every library of //src: the list //release:darwin_src_libs builds.

    darwin_src_libs(name = "darwin_src_libs", libs = labels_of(glob([DARWIN_SRC_DIR + "/**"]), DARWIN_SRC_DIR))

//release:mopm_darwin_libs (darwin_libs.bzl) is the mopm packages only. This list is every library
target of //src: every target that `kind(DARWIN_SRC_KINDS, DARWIN_SRC_SCOPE)` lists (Mojo libraries,
gated, shared and system libraries, native archives and libraries, and `cxx_library`), except the
targets of DARWIN_SRC_EXCLUDED. release-macos.yml's step `build every //src library for macOS` builds it
for `--target-platforms komira//tools/build/platforms:darwin-arm64` on the farm's macOS workers, so each
Mojo library's welded tests run there, inside its build.

THE LIST IS COMMITTED, ONE EMPTY FILE PER TARGET. A rule's deps are literal labels and no rule can
query the graph, so the targets are committed as files, as the roots of //ci:pr are
(tools/build/ci/roots.bzl, whose encoding this uses): `release/darwin_src/<cell>/<package>:<name>`,
the label with its `//` written as `/`. release/BUCK reads them with a glob. A pull request that adds a
library adds its one file, so two pull requests that add libraries never edit the same file.

THE GUARD. release/darwin_analysis.bxl:check (release-macos.yml's last step) fails when the files are not
the query's answer less DARWIN_SRC_EXCLUDED (`darwin_src_findings`), naming each file to add or delete
and the command that writes them all (DARWIN_SRC_REGENERATE, release/darwin_src.bxl:generate); the
pull request's check runs the same guard (tools/build/ci/cases.bxl). So a
library added under //src fails its own pull request until its file is there, and joins the macOS build
with no other edit. The same step then configures and analyses the list for darwin-arm64, so a library
that is incompatible with darwin-arm64, or fails analysis there, fails release-macos.yml after the merge, as a library of the list.

DARWIN_SRC_EXCLUDED is the library targets left out: label -> why, naming the limit
(tools/build/platforms/limits.tsv) or the issue that keeps it out. A row is deleted in the change that
lifts its limit or closes its issue. A row that names no library of the query fails the guard, so a
deleted or renamed target takes its row with it.

DARWIN_SRC_CHECKS is what the target builds beside the libraries: tests outside //src that compare what a
macOS build uses with what a Linux build uses. A pull request builds them for Linux only.
"""

load("@komira//tools/build/ci:roots.bzl", "root_path")

# The tree of the files, relative to the release package (release/BUCK globs it), and its path in the cell.
DARWIN_SRC_DIR = "darwin_src"
DARWIN_SRC_PATH = "release/" + DARWIN_SRC_DIR

# The query of the library targets of //src: `kind(DARWIN_SRC_KINDS, DARWIN_SRC_SCOPE)`. `kind` matches the
# rule's name by regex, so `gated`, `shared`, `system` and `native` stand for mojo_gated_lib_rule,
# mojo_shared_lib_rule and _c_shared_lib, mojo_system_lib_rule, and native_library_rule,
# _native_shared_library and native_archive.
DARWIN_SRC_SCOPE = "komira//src/..."
DARWIN_SRC_KINDS = "mojo_library|gated|shared|system|native|cxx_library"

# label -> why it is not built for darwin-arm64 (the limit or the issue). One row per line, sorted.
DARWIN_SRC_EXCLUDED = {
    "komira//src/fuse:fuse": "komira-limit:fuse-linux: the Linux kernel's FUSE protocol over /dev/fuse, which no other operating system has; its C answers ENOSYS to every call elsewhere",
    "komira//src/fuse:komira_fuse_dev": "komira-limit:fuse-linux: the Linux kernel's FUSE protocol over /dev/fuse, which no other operating system has; its C answers ENOSYS to every call elsewhere",
    "komira//src/fuse:komira_fuse_native": "komira-limit:fuse-linux: the Linux kernel's FUSE protocol over /dev/fuse, which no other operating system has; its C answers ENOSYS to every call elsewhere",
    "komira//src/so:libkomira_x86_64_v2": "komira-limit:isa-variants-linux-x86-64: a per-CPU-level link of libkomira, x86-64 machine code no other platform builds",
    "komira//src/so:libkomira_x86_64_v3": "komira-limit:isa-variants-linux-x86-64: a per-CPU-level link of libkomira, x86-64 machine code no other platform builds",
    "komira//src/tests/conformance/komira_connect_conformance:komira_connect_conformance": "komira-limit:connect-conformance-linux-x86-64: runs the connectconformance release pinned for linux-x86_64 only",
    "komira//src/tests/conformance/komira_git_pack_conformance:komira_git_pack_conformance": "komira-limit:git-oracle-linux-x86-64: the git oracle of the conformance tests is built for linux-x86_64 only",
    "komira//src/tests/conformance/komira_git_protocol_conformance:komira_git_protocol_conformance": "komira-limit:git-oracle-linux-x86-64: the git oracle of the conformance tests is built for linux-x86_64 only",
    "komira//src/tests/conformance/komira_http_conformance:komira_http_conformance": "komira-limit:h2spec-linux-x86-64: runs h2spec, whose release has amd64 builds only",
    "komira//src/tests/e2e/komira_sql_install_e2e:komira_sql_install_e2e": "komira-limit:program-release-linux-64: installs the SQL shell's release artifacts, which are packed for linux-x86_64 only",
    "komira//src/tests/helpers/komira_test_s3_adapter:komira_test_s3_adapter": "komira-limit:s3-adapter-runner-linux: the embedded MinIO's runner starts the server through setpriv and PR_SET_PDEATHSIG, which only Linux has",
}

# One library of each kind the query names (kind -> label), so a query that stopped finding one fails
# release/darwin_src.bxl's `real_cases`. No library of //src is a mojo_system_lib_rule: no package
# declares a system library (`[native-dependencies]`), so that kind has no row.
DARWIN_SRC_ONE_OF_EACH = {
    "_c_shared_lib": "komira//src/udf_python:komira_udf_python",
    "_native_shared_library": "komira//src/async_rt:komira_async_native",
    "cxx_library": "komira//src/async_rt:komira_async_posix",
    "mojo_gated_lib_rule": "komira//src/atomic_alias:lib",
    "mojo_library_rule": "komira//src/agg:agg",
    "mojo_shared_lib_rule": "komira//src/so:libkomira",
    "native_archive": "komira//src/awslc:awslc_native_archive",
    "native_library_rule": "komira//src/awslc:awslc_native",
}

# The checks //release:darwin_src_libs builds beside the libraries (see above). One label per line, sorted; each
# is visible to //release:.
DARWIN_SRC_CHECKS = [
    # Every generated library's sources are the same for macOS as for Linux.
    "komira//tools/build/gen:built_from_generator",
]

# The command that writes every file from the graph (release/darwin_src.bxl says why it is this shape).
DARWIN_SRC_REGENERATE = "out=$(./buck2 bxl komira//release/darwin_src.bxl:generate) && [ -d \"$out\" ] && [ \"$out\" != / ] && git rm -rqf --ignore-unmatch release/darwin_src && git clean -fdq -- release/darwin_src && cp -rL --no-preserve=mode \"$out\"/. release/ && git add release/darwin_src"

def darwin_src_files(libraries, excluded = DARWIN_SRC_EXCLUDED):
    """The sorted cell-relative paths of the files the list needs: one per label of `libraries` that is
    not a key of `excluded`."""
    return sorted(["{}/{}".format(DARWIN_SRC_PATH, root_path(l)) for l in libraries if l not in excluded])

def darwin_src_findings(libraries, have, excluded = DARWIN_SRC_EXCLUDED):
    """The guard's failure text, or "" when the committed files are current.

    `libraries` is the labels the query lists, `have` the cell-relative paths of the files under
    release/darwin_src/, `excluded` the table. A row of the table that names no library, or gives no
    reason, is refused; a library with no file is missing (a new library); a file no library needs is
    stale (its target is gone or excluded, or its path names no label). Each file is named by its path."""
    out = []
    known = {l: True for l in libraries}
    gone = sorted([l for l in excluded if l not in known])
    if gone:
        out.append("DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) names {} target(s) that are no library of {} (delete each row): {}".format(len(gone), DARWIN_SRC_SCOPE, " ".join(gone)))
    blank = sorted([l for l, why in excluded.items() if not why.strip()])
    if blank:
        out.append("DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) gives no reason for {} target(s) (name the limit or the issue that keeps each out): {}".format(len(blank), " ".join(blank)))
    want = darwin_src_files(libraries, excluded)
    want_set = {p: True for p in want}
    have_set = {p: True for p in have}
    missing = [p for p in want if p not in have_set]
    stale = sorted([p for p in have if p not in want_set])
    if missing:
        out.append("{} library target(s) of {} have no file {}, add each as an empty file: {}".format(len(missing), DARWIN_SRC_SCOPE, "(first {})".format(min(len(missing), 10)), " ".join(missing[:10])))
    if stale:
        out.append("{} file(s) name no library of the list {}, delete each: {}".format(len(stale), "(first {})".format(min(len(stale), 10)), " ".join(stale[:10])))
    if not out:
        return ""
    return "the macOS list of the //src libraries (//release:darwin_src_libs, release/darwin_src/) is out of date: {}. Write every file from the graph: {}".format("; ".join(out), DARWIN_SRC_REGENERATE)

def _impl(ctx):
    outputs = []
    for lib in ctx.attrs.libs + ctx.attrs.checks:
        info = lib[DefaultInfo]
        outputs.extend(info.default_outputs)
        outputs.extend(info.other_outputs)
    listing = ctx.actions.write_json(ctx.label.name + ".json", [str(lib.label.raw_target()) for lib in ctx.attrs.libs])
    return [DefaultInfo(default_output = listing, other_outputs = outputs)]

_darwin_src_libs = rule(
    impl = _impl,
    doc = "Builds the outputs of every library of `libs` and of every check of `checks`; its own output is the list of the libraries' labels.",
    attrs = {
        "checks": attrs.list(attrs.dep(), default = []),
        "libs": attrs.list(attrs.dep()),
    },
)

def darwin_src_libs(name, libs, **kwargs):
    """See the module documentation. `libs` are the labels of the committed files; DARWIN_SRC_CHECKS are built with them."""
    if not libs:
        fail("{}: no library: release/{} holds no file (write them: {})".format(name, DARWIN_SRC_DIR, DARWIN_SRC_REGENERATE))
    for l in libs:
        if l in DARWIN_SRC_EXCLUDED:
            fail("{}: {} is in DARWIN_SRC_EXCLUDED and has a file under release/{}: delete the file".format(name, l, DARWIN_SRC_DIR))
    _darwin_src_libs(name = name, checks = DARWIN_SRC_CHECKS, libs = libs, **kwargs)

# ---- the cases of darwin_src_findings, run when release/BUCK loads (darwin_src_cases) ----------------------

_LIBS = ["komira//src/a:a", "komira//src/b:lib", "komira//src/x:x"]
_EXCL = {"komira//src/x:x": "x is Linux only"}
_CURRENT = ["release/darwin_src/komira/src/a:a", "release/darwin_src/komira/src/b:lib"]

def _case(name, got, want):
    if got != want:
        fail("darwin_src_findings, {}: got '{}', want '{}'".format(name, got, want))

def darwin_src_cases():
    """Fails when `darwin_src_findings` or `darwin_src_files` gets a case wrong; each failure text whole."""
    pre = "the macOS list of the //src libraries (//release:darwin_src_libs, release/darwin_src/) is out of date: "
    post = ". Write every file from the graph: " + DARWIN_SRC_REGENERATE
    _case("the files of the libraries less the excluded", darwin_src_files(_LIBS, _EXCL), _CURRENT)
    _case("a current tree", darwin_src_findings(_LIBS, _CURRENT, _EXCL), "")
    _case("a current tree, listed in another order", darwin_src_findings(list(reversed(_LIBS)), list(reversed(_CURRENT)), _EXCL), "")
    _case("a new library with no file", darwin_src_findings(_LIBS + ["komira//src/new:new"], _CURRENT, _EXCL), pre + "1 library target(s) of komira//src/... have no file (first 1), add each as an empty file: release/darwin_src/komira/src/new:new" + post)
    _case("a file whose library is gone", darwin_src_findings(_LIBS, _CURRENT + ["release/darwin_src/komira/src/gone:gone"], _EXCL), pre + "1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/gone:gone" + post)
    _case("a file of an excluded library", darwin_src_findings(_LIBS, _CURRENT + ["release/darwin_src/komira/src/x:x"], _EXCL), pre + "1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/x:x" + post)
    _case("a file whose path names no label", darwin_src_findings(_LIBS, _CURRENT + ["release/darwin_src/komira/src/a_a"], _EXCL), pre + "1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/a_a" + post)
    _case("an excluded row that names no library", darwin_src_findings(_LIBS, _CURRENT, dict(_EXCL, **{"komira//src/gone:gone": "gone is Linux only"})), pre + "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) names 1 target(s) that are no library of komira//src/... (delete each row): komira//src/gone:gone" + post)
    _case("an excluded row with a blank reason", darwin_src_findings(_LIBS, _CURRENT, {"komira//src/x:x": " "}), pre + "DARWIN_SRC_EXCLUDED (release/darwin_src.bzl) gives no reason for 1 target(s) (name the limit or the issue that keeps each out): komira//src/x:x" + post)
    _case("a library and a file swapped, both named", darwin_src_findings(["komira//src/a:a"], ["release/darwin_src/komira/src/b:b"], {}), pre + "1 library target(s) of komira//src/... have no file (first 1), add each as an empty file: release/darwin_src/komira/src/a:a; 1 file(s) name no library of the list (first 1), delete each: release/darwin_src/komira/src/b:b" + post)
    many = ["komira//src/m:" + c for c in "abcdefghijkl".elems()]
    _case("twelve missing files counted, the first ten named", darwin_src_findings(many, [], {}), pre + "12 library target(s) of komira//src/... have no file (first 10), add each as an empty file: " + " ".join(darwin_src_files(many, {})[:10]) + post)
    _case("an empty list and no file", darwin_src_findings([], [], {}), "")
