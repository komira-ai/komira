"""`zig_sample` and `zig_unresolved_report`: Zig files of another package as
one directory, and the table of their references, for scip_zig's reference
tests and its unresolved report (README.md, "Tests").

`zig_sample`: `package` is a target whose default outputs are the files of one
package (buildrules' `:scrub_files`, which holds every file of its package).
The directory holds each file `files` names, at its path in that package, and
`files.txt`, those paths one per line in the order given. A name the package
does not hold fails analysis by name.

`zig_unresolved_report`: runs `runner` (unresolved_report/main.mojo) over the
directory of `sample`; its output is the table `zig_unresolved_report`
writes:

    unresolved_report --dir <directory> --prefix <prefix> --out <report.tsv>

Nothing here reads an environment variable; the program takes its settings
as flags.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:providers.bzl", "MojoRunnableInfo")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")

def _zig_sample_impl(ctx):
    held = {f.short_path: f for f in ctx.attrs.package[DefaultInfo].default_outputs}
    mapping = {}
    for name in ctx.attrs.files:
        if name not in held:
            fail("{}: {} holds no file `{}`".format(ctx.label.raw_target(), ctx.attrs.package.label.raw_target(), name))
        mapping[name] = held[name]
    mapping["files.txt"] = ctx.actions.write("sample_files.txt", "".join([name + "\n" for name in ctx.attrs.files]))
    return [DefaultInfo(default_output = ctx.actions.copied_dir("sample", mapping))]

_zig_sample = rule(
    impl = _zig_sample_impl,
    doc = "The files `files` of the package whose files are the outputs of `package`, as one directory with files.txt.",
    attrs = {
        "files": attrs.list(attrs.string()),
        "package": attrs.dep(),
    },
)

zig_sample = declares_docs(_zig_sample)

def _report_impl(ctx):
    report = ctx.actions.declare_output("report.tsv")
    ctx.actions.run(
        cmd_args(
            ctx.attrs.runner[MojoRunnableInfo].command,
            "--dir",
            ctx.attrs.sample[DefaultInfo].default_outputs[0],
            "--prefix",
            ctx.attrs.prefix,
            "--out",
            report.as_output(),
        ),
        category = "zig_unresolved_report",
    )
    return [DefaultInfo(default_output = report)]

_report = rule(
    impl = _report_impl,
    doc = "unresolved_report's table of the files of `sample` (a zig_sample), each path after `prefix`.",
    attrs = {
        "prefix": attrs.string(),
        "runner": attrs.exec_dep(providers = [MojoRunnableInfo]),
        "sample": attrs.dep(),
    },
)

def _report_macro(**kwargs):
    # The report runs a Mojo binary, built for linux x86_64.
    if "exec_compatible_with" not in kwargs:
        kwargs["exec_compatible_with"] = LINUX_X86_64
    _report(**kwargs)

zig_unresolved_report = declares_docs(_report_macro)
