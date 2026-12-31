"""generated_per_platform: a generator's output, once for each Linux release platform it is built for.

    generated_per_platform(name = "x_per_platform", gen = "//src/x:x_gen")

is a directory of `linux-x86_64/` and `linux-arm64/`, each the output of `gen`
configured for that target platform whatever platform the dependent is built for,
for a test that holds its own `gen` equal to them. With `linux_arm64 = False` it holds
`linux-x86_64/` only: a library generated from `.proto` files has no `linux-arm64`
configuration, because the protoc toolchain does not serve that target platform yet
(`proto-toolchain-x86-64` of tools/build/platforms/limits.tsv). macOS has no leg here,
so a pull request configures nothing for it: the release's macOS build builds the test
itself for darwin-arm64 (DARWIN_SRC_CHECKS of release/darwin_src.bzl), and its own
`gen` is then the macOS one.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")

def _to(ref):
    def impl(platform, refs):
        _ = platform
        return getattr(refs, ref)[PlatformInfo]

    return impl

_LINUX_X86_64 = transition(impl = _to("p"), refs = {"p": "komira//tools/build/platforms:linux-x86_64"})
_LINUX_ARM64 = transition(impl = _to("p"), refs = {"p": "komira//tools/build/platforms:linux-arm64"})

def _impl(ctx):
    outputs = {"linux-x86_64": ctx.attrs._linux_x86_64}
    if ctx.attrs._linux_arm64:
        outputs["linux-arm64"] = ctx.attrs._linux_arm64
    return [DefaultInfo(default_output = ctx.actions.copied_dir(
        "platforms",
        {p: d[DefaultInfo].default_outputs[0] for p, d in outputs.items()},
    ))]

_per_platform = rule(
    impl = _impl,
    attrs = {
        "_linux_arm64": attrs.option(attrs.transition_dep(cfg = _LINUX_ARM64), default = None),
        "_linux_x86_64": attrs.transition_dep(cfg = _LINUX_X86_64),
    },
)

def _generated_per_platform(name, gen, linux_arm64 = True):
    _per_platform(name = name, _linux_arm64 = gen if linux_arm64 else None, _linux_x86_64 = gen)

generated_per_platform = declares_docs(_generated_per_platform)
