"""A program's release artifacts: one program tree, as a conda package and as
an archive for the platform, and either installed into a clean prefix.

    program_conda(
        name = "komira_sql_conda",
        conda_name = "komira_sql",
        program = ":komira-sql",                 # a mojo_binary
        libs = ["//src/so:libkomira"],           # shared libraries it opens
        doc_files = {"README.md": "//:docs/sql_shell.md"},
        summary = "One line for the channel page.",
    )
    program_archive(name = "komira_sql_archive", program = ":komira-sql", libs = [...], doc_files = {...})
    program_install(name = "conda_prefix", package = ":komira_sql_conda")
    program_install(name = "archive_prefix", package = ":komira_sql_archive", archive = True)

THE TREE is the same in both artifacts: `bin/<program>`, the binary, and
`lib/<program>/`, the Mojo runtime libraries the binary was linked against
(its toolchain's runtime directory) and each of `libs` by its file name. The
binary finds them through its run path, which must hold
`$ORIGIN/../lib/<program>` (`extra_runpath` of the mojo_binary); the packer
refuses a binary without it, and a NEEDED library that is neither packed nor
the C library's own (tools/build/package/pack/program.zig). The conda package
puts the tree at the prefix and depends on no other package but the platform
guard and the glibc floor: the runtime is inside it, so a user of the program
does not install the Mojo compiler; its doc files are under
`share/doc/<conda_name>/` and its licence in `info/licenses/`. The archive puts
the tree under `<program>/`, with the licence and the doc files under
`<program>/share/doc/<program>/`.

Output contract: a DIRECTORY, as a library's conda package is
(tools/build/package/conda.bzl): the artifact's file, `manifest.json`
(`kci.artifact_manifest` 1, artifact_type `CONDA` or `ARCHIVE`) and
`metadata.json` (`kci.conda_metadata` 1, or `kci.archive_metadata` 1 for the
archive), kind `program`. The version is the Mojo compiler version
(`MOJO_COMPILER_VERSION`) and the build string `h<8 hex of the commit>_<N>`,
from the stamp the configuration gives (`-c komira.package_stamp=<N>
-c komira.package_commit=<sha> -c komira.package_timestamp_ms=<ms>`).

Sub-targets: `[manifest]`, `[metadata]`, and `[release]`, the directory copied
after the kcov guard passed (kcov_guard.bzl), which exists only for a stamped
build (a stamp, its source commit and a positive commit time): a release built
without the stamp fails at analysis rather than shipping an unstamped program.
The default output is the same directory, unstamped or not.

`program_install` writes a package into an empty directory, the install's
prefix, as an installer does (`komira_pack conda-install` for the conda
package, `komira_pack archive-install` for the archive, each held to the
package's own list of files), and nothing else: no runtime from the
toolchain. A test runs the installed program from it.

Linux x86_64 only: the packer writes linux-64 packages and reads the binary
as ELF, and the release set is linux-64 (release/release_set.bzl); another
target platform skips these targets.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:providers.bzl", "MojoProgramInfo")
load("@komira//tools/build/native:shared.bzl", "linux_glibc_floor")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load(":conda.bzl", "MOJO_COMPILER_VERSION", "PACKAGE_HOME", "PACKAGE_LICENSE")
load(":kcov_guard.bzl", "KcovGuardInfo", "kcov_guard")
load("@komira//tools/build/bench_salt:bench_salt.bzl", "salted")

_PLATFORM = "linux-x86_64"
_LICENSE_DEST = "info/licenses/LICENSE"

def _stamped(ctx):
    return ctx.attrs.stamp != "0" and ctx.attrs.commit != "" and ctx.attrs.timestamp_ms not in ("", "0")

def _tree_args(ctx):
    """(packer arguments, [path, file] packed) of the program tree: the
    binary, its toolchain's runtime directory and `libs`."""
    info = ctx.attrs.program[MojoProgramInfo]
    exe = ctx.attrs.program[DefaultInfo].default_outputs[0]
    args = [
        "--program",
        cmd_args(exe, format = info.name + "={}"),
        "--runtime-dir",
        info.runtime,
    ]
    packed = [["bin/" + info.name, exe], ["lib/{}/runtime".format(info.name), info.runtime]]
    for lib in ctx.attrs.libs:
        so = lib[DefaultInfo].default_outputs[0]
        args += ["--lib", cmd_args(so, format = so.basename + "={}")]
        packed.append(["lib/{}/{}".format(info.name, so.basename), so])
    return info.name, args, packed

def _stamp_args(ctx):
    return [
        "--stamp",
        ctx.attrs.stamp,
        "--timestamp-ms",
        ctx.attrs.timestamp_ms,
        ["--commit", ctx.attrs.commit] if ctx.attrs.commit else [],
        "--mojo-pin",
        MOJO_COMPILER_VERSION,
        "--glibc-floor",
        linux_glibc_floor(),
        "--label",
        str(ctx.label.raw_target()),
    ]

def _doc_args(ctx, packed, doc_dir):
    args = []
    for rel, f in sorted(ctx.attrs.doc_files.items()):
        args += ["--doc-file", cmd_args(f, format = rel + "={}")]
        packed.append([doc_dir + rel, f])
    return args

def _published(ctx, raw, packed):
    """The artifact's providers: the packer's directory copied after the kcov
    guard passed, and `[release]`, a second copy, only for a stamped build."""
    guarded = kcov_guard(ctx, ctx.attrs._kcov_guard, ctx.label.name, packed)
    tool = ctx.attrs._pkg_act[RunInfo]

    def copy(dst):
        ctx.actions.run(
            cmd_args(tool, "copy-dir", raw, dst.as_output(), hidden = [guarded]),
            env = salted(),
            category = "program_join",
            identifier = dst.short_path,
        )

    out = ctx.actions.declare_output("out", dir = True)
    copy(out)
    subs = {
        "kcov_guard": [DefaultInfo(default_output = guarded)],
        "manifest": [DefaultInfo(default_output = out.project("manifest.json"))],
        "metadata": [DefaultInfo(default_output = out.project("metadata.json"))],
    }
    if _stamped(ctx):
        rel = ctx.actions.declare_output("release", dir = True)
        copy(rel)
        subs["release"] = [DefaultInfo(
            default_output = rel,
            sub_targets = {
                "manifest": [DefaultInfo(default_output = rel.project("manifest.json"))],
                "metadata": [DefaultInfo(default_output = rel.project("metadata.json"))],
            },
        )]
    return [DefaultInfo(default_output = out, sub_targets = subs)]

def _conda_impl(ctx):
    program, tree, packed = _tree_args(ctx)
    packed.append([_LICENSE_DEST, ctx.attrs._license_file])
    raw = ctx.actions.declare_output("raw/" + ctx.label.name, dir = True)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._pack[RunInfo],
            "program-conda",
            "--name",
            ctx.attrs.conda_name,
            tree,
            _stamp_args(ctx),
            "--subdir",
            "linux-64",
            "--license",
            PACKAGE_LICENSE,
            "--summary",
            ctx.attrs.summary,
            "--home",
            PACKAGE_HOME,
            "--extra-file",
            cmd_args(ctx.attrs._license_file, format = _LICENSE_DEST + "={}"),
            _doc_args(ctx, packed, "share/doc/{}/".format(ctx.attrs.conda_name)),
            "--out-dir",
            raw.as_output(),
        ),
        env = salted(),
        category = "program_conda",
        identifier = program,
    )
    return _published(ctx, raw, packed)

def _archive_impl(ctx):
    program, tree, packed = _tree_args(ctx)
    doc_dir = "share/doc/{}/".format(program)
    packed.append([doc_dir + "LICENSE", ctx.attrs._license_file])
    raw = ctx.actions.declare_output("raw/" + ctx.label.name, dir = True)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._pack[RunInfo],
            "program-archive",
            tree,
            _stamp_args(ctx),
            "--platform",
            _PLATFORM,
            "--license-file",
            ctx.attrs._license_file,
            _doc_args(ctx, packed, doc_dir),
            "--out-dir",
            raw.as_output(),
        ),
        env = salted(),
        category = "program_archive",
        identifier = program,
    )
    return _published(ctx, raw, packed)

_TREE_ATTRS = {
    "commit": attrs.string(default = ""),
    # Files installed under share/doc/ of the package, {path there: source}.
    "doc_files": attrs.dict(attrs.string(), attrs.source(), default = {}),
    # Shared libraries the program opens at run time, packed in lib/<program>/
    # by their file name (each target's default output).
    "libs": attrs.list(attrs.dep(), default = []),
    "program": attrs.dep(providers = [MojoProgramInfo]),
    "stamp": attrs.string(),
    "timestamp_ms": attrs.string(),
    "_kcov_guard": attrs.exec_dep(default = "komira//tools/build/package:kcov_guard", providers = [KcovGuardInfo]),
    "_license_file": attrs.source(default = "komira//:LICENSE"),
    "_pack": attrs.exec_dep(default = "komira//tools/build/package:komira_pack", providers = [RunInfo]),
    "_pkg_act": attrs.exec_dep(default = "komira//tools/build/package:pkg_act", providers = [RunInfo]),
}

_program_conda = rule(
    impl = _conda_impl,
    attrs = _TREE_ATTRS | {
        # The package's name: lowercase letters, digits and `_`.
        "conda_name": attrs.string(),
        "summary": attrs.string(),
    },
)

_program_archive = rule(
    impl = _archive_impl,
    attrs = _TREE_ATTRS,
)

def _with_stamp(rule_fn, **kwargs):
    # The stamp is read here, in the macro, so it keys only the packages and
    # never a compile (conda.bzl's conda_package does the same).
    rule_fn(
        commit = read_config("komira", "package_commit", ""),
        stamp = read_config("komira", "package_stamp", "0"),
        timestamp_ms = read_config("komira", "package_timestamp_ms", "0"),
        exec_compatible_with = LINUX_X86_64,
        target_compatible_with = LINUX_X86_64,  # komira-limit:program-release-linux-64
        **kwargs
    )

def program_conda(**kwargs):
    """The program tree as a conda package; see the module documentation."""
    _with_stamp(_program_conda, **kwargs)

def program_archive(**kwargs):
    """The program tree as an archive for the platform; see the module
    documentation."""
    _with_stamp(_program_archive, **kwargs)

def _install_impl(ctx):
    package = ctx.attrs.package[DefaultInfo].default_outputs[0]
    prefix = ctx.actions.declare_output("prefix", dir = True)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._pack[RunInfo],
            "archive-install" if ctx.attrs.archive else "conda-install",
            "--dir",
            package,
            "--prefix",
            prefix.as_output(),
        ),
        env = salted(),
        category = "program_install",
    )
    return [DefaultInfo(default_output = prefix)]

_program_install = rule(
    impl = _install_impl,
    attrs = {
        # True: `package` is a program_archive; False: a program_conda.
        "archive": attrs.bool(default = False),
        "package": attrs.dep(),
        "_pack": attrs.exec_dep(default = "komira//tools/build/package:komira_pack", providers = [RunInfo]),
    },
)

def program_install(**kwargs):
    """A program package installed into an empty directory (its default
    output); see the module documentation."""
    _program_install(
        exec_compatible_with = LINUX_X86_64,
        target_compatible_with = LINUX_X86_64,  # komira-limit:program-release-linux-64
        **kwargs
    )

program_conda = declares_docs(program_conda)
program_archive = declares_docs(program_archive)
program_install = declares_docs(program_install)
