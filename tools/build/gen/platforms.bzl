"""generated_per_platform: a generator's output, once for each release platform.

    generated_per_platform(name = "x_per_platform", gen = "//src/x:x_gen")

is a directory of `linux-x86_64/`, `linux-arm64/` and `darwin-arm64/`, each the
output of `gen` configured for that target platform, for a test that holds them
equal. The generators are Linux tools (tools/build/cloud:aws_act and its
siblings), so all three run on Linux workers: building this needs no macOS worker.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")

def _to(ref):
    def impl(platform, refs):
        _ = platform
        return getattr(refs, ref)[PlatformInfo]

    return impl

_LINUX_X86_64 = transition(impl = _to("p"), refs = {"p": "komira//tools/build/platforms:linux-x86_64"})
_LINUX_ARM64 = transition(impl = _to("p"), refs = {"p": "komira//tools/build/platforms:linux-arm64"})
_DARWIN_ARM64 = transition(impl = _to("p"), refs = {"p": "komira//tools/build/platforms:darwin-arm64"})

def _impl(ctx):
    outputs = {
        "darwin-arm64": ctx.attrs._darwin_arm64,
        "linux-arm64": ctx.attrs._linux_arm64,
        "linux-x86_64": ctx.attrs._linux_x86_64,
    }
    return [DefaultInfo(default_output = ctx.actions.copied_dir(
        "platforms",
        {p: d[DefaultInfo].default_outputs[0] for p, d in outputs.items()},
    ))]

_per_platform = rule(
    impl = _impl,
    attrs = {
        "_darwin_arm64": attrs.transition_dep(cfg = _DARWIN_ARM64),
        "_linux_arm64": attrs.transition_dep(cfg = _LINUX_ARM64),
        "_linux_x86_64": attrs.transition_dep(cfg = _LINUX_X86_64),
    },
)

def _generated_per_platform(name, gen):
    _per_platform(name = name, _darwin_arm64 = gen, _linux_arm64 = gen, _linux_x86_64 = gen)

generated_per_platform = declares_docs(_generated_per_platform)
