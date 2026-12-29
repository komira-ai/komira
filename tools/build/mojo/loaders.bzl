"""`loaders`: which targets run their tests with a directory of a shared library, for BXL scripts.

A test loads a library the build makes when it runs, from a directory the rule gives to the run
(`lib_dirs` of mojo_library; README.md, "Libraries built with buildrules"). The directory reaches a
target by its own `lib_dirs`, or by what its `deps` or `test_deps` carry. `MojoRunLibsInfo` (providers.bzl) is the
answer as the rule resolved it, so nothing here follows an attribute.
"""

load("@komira//tools/build/mojo:providers.bzl", "MojoRunLibsInfo")

def loaders(ctx, labels, makers):
    """The analysis providers of each of the targets `labels` (unconfigured labels, as strings)
    whose runs are given a directory that a target of `makers` (a dict keyed by such labels) makes,
    keyed by unconfigured label. A target that is incompatible with the platform is left out."""
    out = {}
    if not labels:
        return out
    for label, result in ctx.analysis(ctx.cquery().eval("set({})".format(" ".join(labels)))).items():
        providers = result.providers()
        if MojoRunLibsInfo not in providers:
            continue
        if any([d.owner != None and str(d.owner.raw_target()) in makers for d in providers[MojoRunLibsInfo].dirs]):
            out[str(label.raw_target())] = providers
    return out
