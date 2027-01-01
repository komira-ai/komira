"""What :sdk_exec_closure_test reads: a Mojo library's deps and the closure the build computes of them.

`mojo_closure_facts` writes, at analysis, one fact per line, `<kind>` and `<name>` separated by a tab:

    library <the import name of `lib`>
    deps    <import name>, one line per library `lib` lists in `deps` (MojoInfo.direct)
    closure <import name>, one line per library of the closure of those deps

The closure is the package set the compiler is handed (MojoInfo.pkgs, the transitive set of every
library's `.mojoc`, one per package, whose file name is the package's import name), without `lib`'s
own package. Both lists are sorted and hold each name once. Nothing is built: the rule reads the
providers and writes the text, so the test needs no compile of `lib`.

Whether the two lists agree is closure_test.zig's to say, so the rule holds no logic a case would
have to cover.
"""

load("@komira//tools/build/mojo:providers.bzl", "MojoInfo")

_SUFFIX = ".mojoc"

def _mojo_closure_facts_impl(ctx):
    info = ctx.attrs.lib[MojoInfo]
    closure = {}
    for pkg in info.pkgs.traverse():
        if not pkg.basename.endswith(_SUFFIX):
            fail("{}: `{}` in the closure of {} is not a `.mojoc` package".format(ctx.label.raw_target(), pkg.basename, ctx.attrs.lib.label.raw_target()))
        closure[pkg.basename[:-len(_SUFFIX)]] = True
    closure.pop(info.import_name, None)
    lines = ["library\t" + info.import_name]
    lines += ["deps\t" + name for name in sorted({name: True for name in info.direct}.keys())]
    lines += ["closure\t" + name for name in sorted(closure.keys())]
    out = ctx.actions.write(ctx.label.name + ".txt", "".join([line + "\n" for line in lines]))
    return [DefaultInfo(default_output = out)]

mojo_closure_facts = rule(
    impl = _mojo_closure_facts_impl,
    doc = "The import names of `lib`'s `deps` and of the closure of those deps, one `<kind>\\t<name>` per line (closure_facts.bzl).",
    attrs = {
        "lib": attrs.dep(providers = [MojoInfo]),
    },
)
