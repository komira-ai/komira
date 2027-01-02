"""One more execution platform, for the buildrules rules, after komira's.

`[build] execution_platforms` names one target (komira//tools/build/platforms/default:default), so
the platform buildrules' rules need is registered by wrapping komira's registration, not by a
second setting.

buildrules' rules say `exec_compatible_with = [buildrules//platforms:linux, :x86_64]`. Komira's
linux execution platform carries komira's own constraints, so it does not match them and komira's
targets are placed exactly as before (its platform stays first, with the same label,
configuration and action keys). The platform added here has buildrules' configuration
(buildrules//platforms:linux_x86_64) and the executor of komira's linux platform: the same
worker property set, or the same local execution, whichever komira's registration chose.

macOS arm64 is the same, one platform over. buildrules' Mojo rules place a package built for macOS
arm64 on `buildrules//platforms:macos_aarch64` (buildrules' docs/contract.md, section 14). Komira's
macOS execution platform (`platforms:darwin-arm64`, registered only when `[komira_re]
darwin_arm64_properties` names workers) carries komira's constraints, which do not match, so
`extra_darwin` names the buildrules platform that gets the executor of komira's macOS platform: the
same worker property set. Without macOS workers komira registers no macOS platform and nothing is
added, as buildrules itself registers none while `[buildrules_re] macos_aarch64_properties` is empty.
That key is what buildrules reads to decide whether the platform exists; the committed `.buckconfig`
points it at `[komira_re] darwin_arm64_properties` (`$(config ...)`), so it is set exactly when komira's
macOS platform is registered and holds no value of its own. (Komira's `darwin-arm64` target platform carries
only the prelude's os and cpu constraints, and no value of buildrules' own: buildrules' Mojo rules choose the
unit graph, the toolchain and the execution platform from those too, so a package built for `darwin-arm64`
selects the macOS graph and this platform.)

A Mojo package that binds Unix sockets in its macOS tests (`mojo_package(access = ["loopback"])`,
src/http_server) has those test runs and its gated library placed on one more buildrules platform,
`buildrules//platforms:macos_aarch64_loopback` (buildrules' rules/platforms.bzl, "Unix sockets on a Mac").
Komira registers the same kind of platform for its own rules, `platforms:darwin-arm64-loopback`: the macOS
workers' set with the pairs of `[komira_re] darwin_arm64_loopback_properties` added, registered only when that
key is set beside the macOS workers, and always on a Mac that builds locally. `extra_darwin_loopback` names
the buildrules platform that gets its executor, so it is registered exactly when komira's is. buildrules reads
`[buildrules_re] macos_loopback_properties` to decide whether a package that asks can be placed; the committed
`.buckconfig` points it at the `[komira_re]` key, so the two agree. Its default is that platform, so a
repository whose platforms/BUCK is a copy of tools/build/platforms/default/BUCK gets it with no edit.
"""

def first_platform_refusal(labels, first_remote):
    """Why komira's registration cannot take buildrules' platforms, or None.

    `labels` are the labels of the registered platforms in order, `first_remote`
    whether the first one executes remotely. Komira's linux-x86_64 comes first.
    The one exception is a local build on a Mac (`komira_local_execution_platforms`),
    whose only platform is darwin-arm64 and runs on this machine: a lone REMOTE
    darwin-arm64 (a Mac client with only macOS workers) is still refused, since
    buildrules' linux-labelled platforms would silently get the macOS executor.
    """
    if len(labels) == 0:
        return "no platform"
    if labels[0].endswith("platforms:linux-x86_64"):
        return None
    if len(labels) == 1 and labels[0].endswith("platforms:darwin-arm64") and not first_remote:
        return None
    return "the first platform must be komira's linux-x86_64 (or, alone and local, a local macOS build's darwin-arm64)"

def extra_platform_kinds(labels):
    """Which of buildrules' platforms get komira's executor, as `(linux, darwin)`.

    `labels` are the labels of the registered platforms in order. buildrules' linux platform
    (`extra`) takes the executor of komira's linux platform, so it is added only when komira's
    linux-x86_64 comes first. A local build on a Mac registers darwin-arm64 alone: there the linux
    platform must not appear (it would run on the Mac as if it were linux), and buildrules' macOS
    platform (`extra_darwin`) takes the Mac's executor. With macOS workers beside linux, both.
    """
    linux = len(labels) > 0 and labels[0].endswith("platforms:linux-x86_64")
    darwin = len([l for l in labels if l.endswith("platforms:darwin-arm64")]) > 0
    return linux, darwin

def loopback_platform_added(labels):
    """Whether buildrules' macOS platform that gives Unix sockets (`extra_darwin_loopback`) is added.

    `labels` are the labels of the registered platforms in order. It takes the executor of komira's
    `darwin-arm64-loopback`, so it is added exactly when that platform is registered and buildrules'
    macOS platform is added beside it (`extra_platform_kinds`): komira registers the loopback twin
    only with its macOS platform, remote or local.
    """
    _, darwin = extra_platform_kinds(labels)
    return darwin and len([l for l in labels if l.endswith("platforms:darwin-arm64-loopback")]) > 0

def _impl(ctx):
    base = ctx.attrs.base[ExecutionPlatformRegistrationInfo].platforms
    labels = [str(p.label) for p in base]
    refusal = first_platform_refusal(labels, not ctx.attrs.local)
    if refusal:
        fail("{}: {} (of {}), got {}".format(ctx.label, refusal, ctx.attrs.base.label, labels))
    use_linux, use_darwin = extra_platform_kinds(labels)
    extra = []
    if use_linux:
        extra += [
            ExecutionPlatformInfo(
                label = p.label.raw_target(),
                configuration = p[PlatformInfo].configuration,
                executor_config = base[0].executor_config,
            )
            for p in ctx.attrs.extra
        ]
    darwin = [p for p in base if str(p.label).endswith("platforms:darwin-arm64")]
    if use_darwin:
        extra += [
            ExecutionPlatformInfo(
                label = p.label.raw_target(),
                configuration = p[PlatformInfo].configuration,
                executor_config = darwin[0].executor_config,
            )
            for p in ctx.attrs.extra_darwin
        ]
    if loopback_platform_added(labels):
        loopback = [p for p in base if str(p.label).endswith("platforms:darwin-arm64-loopback")]
        extra += [
            ExecutionPlatformInfo(
                label = p.label.raw_target(),
                configuration = p[PlatformInfo].configuration,
                executor_config = loopback[0].executor_config,
            )
            for p in ctx.attrs.extra_darwin_loopback
        ]
    return [DefaultInfo(), ExecutionPlatformRegistrationInfo(platforms = base + extra)]

execution_platforms_plus = rule(
    impl = _impl,
    attrs = {
        "base": attrs.dep(providers = [ExecutionPlatformRegistrationInfo]),
        # Whether komira registered local execution (`execution_mode() == "local"`, read by the
        # BUCK file: a rule cannot read the configuration). A lone darwin-arm64 platform is
        # accepted only then (first_platform_refusal).
        "local": attrs.bool(default = False),
        "extra": attrs.list(attrs.dep(providers = [PlatformInfo])),
        # Platforms that get the executor of komira's macOS arm64 platform, when komira registers one.
        "extra_darwin": attrs.list(attrs.dep(providers = [PlatformInfo]), default = []),
        # Platforms that get the executor of komira's macOS platform that gives Unix sockets
        # (`darwin-arm64-loopback`), when komira registers one: buildrules' twin of it.
        "extra_darwin_loopback": attrs.list(
            attrs.dep(providers = [PlatformInfo]),
            default = ["buildrules//platforms:macos_aarch64_loopback"],
        ),
    },
)
