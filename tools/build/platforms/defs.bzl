"""Execution platforms: local by default, remote when `.buckconfig.local` asks.

There is one execution platform per (os, cpu), one row of the platform table
(table.bzl) each: `linux-x86_64`, `linux-arm64` when Linux arm64 workers are
configured, and `darwin-arm64` when macOS workers are configured. A row komira
reserves (`registered = False`) registers none. Each is registered under the label, and
with the configuration, of the target platform of the same name in
//tools/build/platforms, so a tool built to run in an action is configured
exactly like a target built for that OS. Nothing here says which worker of a
remote service runs an action: that is the service's choice, made from the
one property set of the platform.

- `komira_local_execution_platforms`: every action runs on this machine.
  No service, no property set. The one row that matches this host, so a Linux
  x86_64 machine registers `linux-x86_64`; a host with no registered row is
  refused, naming why.
- `komira_execution_platforms`: every action runs remotely, on workers whose
  property set is read from `.buckconfig.local`
  (`[komira_re] linux_x86_64_properties = key=value,...`, and
  `linux_arm64_properties` and `darwin_arm64_properties` for the others), so
  that no service address or worker property is committed.
- `komira_default_execution_platforms`: the first when `[komira_re]` names no
  worker property set, the second when it does. A standalone checkout
  registers this one (//tools/build/platforms/default).

Both kinds register the same labels and configurations, so a target's
configuration, its output paths and the commands of its actions are the same
whichever kind runs them. Only the executor differs, and a remote action's
digest (command, inputs, property set) is the one a remote-only checkout
computes.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load(
    "@komira//tools/build/platforms:table.bzl",
    "PLATFORMS",
    "constraints",
    "host_refusal",
    "host_row",
    "label",
    "registered_names",
    "reserved_names",
    "row",
)

# The constraints of each platform's execution platform, for
# `exec_compatible_with` of a target whose actions run a binary built for that
# platform (every toolchain action runs linux x86_64 binaries today, including
# the unpacking of the macOS toolchain, which only moves bytes). Read from the
# platform table (table.bzl), the one place a platform is stated.
LINUX_X86_64 = constraints("linux-x86_64")

LINUX_ARM64 = constraints("linux-arm64")

DARWIN_ARM64 = constraints("darwin-arm64")

def re_properties(key, required = True):
    """Parse `[komira_re] <key>` into a dict.

    Fails if unset and `required`; returns None if unset and not `required`.
    """
    raw = read_config("komira_re", key, "")
    if not raw.strip():
        if not required:
            return None
        fail(("`[komira_re] {}` is not set. Copy .buckconfig.local.example to " +
              ".buckconfig.local and fill in your remote-execution worker properties.").format(key))
    props = {}
    for pair in raw.split(","):
        pair = pair.strip()
        if not pair:
            continue
        if "=" not in pair:
            fail("`[komira_re] {}`: expected key=value, got `{}`".format(key, pair))
        k, v = pair.split("=", 1)
        props[k.strip()] = v.strip()
    return props

def _remote_platforms_impl(ctx):
    platforms = []
    for name, (constraints_dep, props) in zip(ctx.attrs.names, zip(ctx.attrs.constraints, ctx.attrs.properties)):
        platforms.append(ExecutionPlatformInfo(
            # Named after the platform whose configuration it uses, not after
            # this target: the configuration keys every exec dep (the
            # toolchain), so it appears in their output paths and in every
            # command that reads them. A repository mounting komira declares
            # its own execution platforms; naming both after
            # `komira//tools/build/platforms:<os>-<cpu>` keeps its action keys
            # equal to a standalone checkout's.
            label = constraints_dep.label.raw_target(),
            configuration = constraints_dep[PlatformInfo].configuration,
            executor_config = CommandExecutorConfig(
                local_enabled = False,
                remote_enabled = True,
                remote_execution_properties = props,
                remote_execution_use_case = "buck2-default",
                remote_cache_enabled = True,
                allow_cache_uploads = False,
                use_limited_hybrid = False,
            ),
        ))
    return [DefaultInfo(), ExecutionPlatformRegistrationInfo(platforms = platforms)]

def _local_platforms_impl(ctx):
    platforms = []
    for constraints_dep in ctx.attrs.constraints:
        platforms.append(ExecutionPlatformInfo(
            # Same label and configuration as the remote platform of the same
            # OS (see _remote_platforms_impl).
            label = constraints_dep.label.raw_target(),
            configuration = constraints_dep[PlatformInfo].configuration,
            executor_config = CommandExecutorConfig(
                local_enabled = True,
                remote_enabled = False,
                use_limited_hybrid = False,
            ),
        ))
    return [DefaultInfo(), ExecutionPlatformRegistrationInfo(platforms = platforms)]

local_execution_platforms = rule(
    impl = _local_platforms_impl,
    attrs = {
        "constraints": attrs.list(attrs.dep(providers = [PlatformInfo])),
    },
)

remote_execution_platforms = rule(
    impl = _remote_platforms_impl,
    attrs = {
        "constraints": attrs.list(attrs.dep(providers = [PlatformInfo])),
        "names": attrs.list(attrs.string()),
        "properties": attrs.list(attrs.dict(attrs.string(), attrs.string())),
    },
)

def _host_refused_impl(ctx):
    fail("{}: {}".format(ctx.label, ctx.attrs.message))

host_refused = rule(
    impl = _host_refused_impl,
    doc = "The default target platform of a host no registered row matches: analysing it, which is what a build stating no --target-platforms does, fails with `message`.",
    attrs = {"message": attrs.string()},
)

def komira_host_platform(name, visibility = None):
    """Declares `name`, the target platform of the machine running buck2.

    The detector (`[parser] target_platform_detector_spec` in .buckconfig)
    names it, so a build that states no `--target-platforms` builds for the
    client's own platform: the row of table.bzl whose `host` matches
    `host_info()`. It is an alias of that row's platform, so the platform's
    label, configuration and output paths are the row's own (a Linux x86_64
    client's are the pinned `linux-x86_64` ones). It only SELECTS a row: it
    supplies no tool, path or flag. A host no registered row matches gets a
    target that fails to analyse, naming why (host_refusal), so that stating
    `--target-platforms` still works from such a machine.
    """
    host = host_info()
    matched = host_row(host)
    if matched == None:
        host_refused(name = name, message = host_refusal(host), visibility = visibility)
    else:
        native.alias(name = name, actual = ":" + matched, visibility = visibility)

komira_host_platform = declares_docs(komira_host_platform)

# Registration order matters: a target that states no execution constraint
# gets the first platform, so linux x86_64 comes first, then linux arm64. The
# macOS arm64 platform comes LAST: a platform added later must never become the
# first match of an action that states no os. (Every komira target states its
# os and cpu through its toolchain; the order keeps it so for anything that
# does not.)
_LINUX_PLATFORM = label("linux-x86_64")
_LINUX_ARM64_PLATFORM = label("linux-arm64")
_DARWIN_PLATFORM = label("darwin-arm64")
_DARWIN_LOOPBACK_PLATFORM = label("darwin-arm64-loopback")

# `[komira_re]` key of the linux execution platform's property set: the exact
# REAPI properties the service routes every linux action by. The table row
# names it (`re_key`); the value is the client's, never committed.
LINUX_PROPERTIES_KEY = row("linux-x86_64")["re_key"]

# `[komira_re]` key of the linux arm64 execution platform's property set: the
# exact properties its workers advertise (e.g. `pool=linux-arm64-sized`).
LINUX_ARM64_PROPERTIES_KEY = row("linux-arm64")["re_key"]

# `[komira_re]` key of the macOS arm64 execution platform's property set: the
# exact REAPI properties its workers advertise (e.g. `pool=macos`).
DARWIN_PROPERTIES_KEY = row("darwin-arm64")["re_key"]

# `[komira_re]` key of the pairs a macOS job adds to the macOS workers' set to
# bind and connect Unix sockets below its own directory (what a Mojo
# library's `access = ["loopback"]` asks for, tools/build/mojo/access.bzl):
# which property asks the farm for that is the farm's, so the value is the
# client's, never committed, as the workers' set is.
DARWIN_LOOPBACK_KEY = "darwin_arm64_loopback_properties"

# Keys of a platform komira reserves a row for but does not build for yet
# (the `registered = False` rows of table.bzl; none today). Setting one is
# refused, naming the reason, rather than read as configuration for nothing.
_RESERVED_KEYS = {PLATFORMS[n]["re_key"]: n for n in reserved_names()}

# Keys of earlier layouts: one that split linux actions by worker class and
# NUMA placement, and the two that named a platform by its OS alone
# (`linux_properties`, `darwin_properties`) before there was one key per
# (os, cpu). A `.buckconfig.local` still naming one is refused, naming the key
# that replaces it, rather than read as half a configuration.
_RETIRED_KEYS = {
    "darwin_mojo_compile_properties": DARWIN_PROPERTIES_KEY,
    "darwin_properties": DARWIN_PROPERTIES_KEY,
    "light_properties": LINUX_PROPERTIES_KEY,
    "linux_properties": LINUX_PROPERTIES_KEY,
    "mojo_compile_multi_numa_properties": None,
    "mojo_compile_properties": LINUX_PROPERTIES_KEY,
}

# `[komira_re]` key naming the macOS hosts those workers run on: the value
# `mojo_compile_darwin host-identity` prints on each (the SDK version,
# then a digest of the developer dir, the SDK version and build, the cc and
# ld builds, and the OS build), separated by spaces.
#
# Those are the host's, not inputs of the action, so they must reach the
# action key some other way. The workers advertise no property that tells
# them apart (a worker's property set is its operator's; a pool of macOS
# hosts is typically one set), so the key cannot come from the platform. The
# macOS toolchain puts this list on every compile's command line instead, and
# the compile refuses (exit 2) a host whose identity is not in it. A cached
# result is therefore keyed on the SET of hosts: it was built by one of
# them, which one is not part of the key. To key on one host, give each its
# own worker property and property set.
DARWIN_HOSTS_KEY = "darwin_macos_hosts"

def darwin_macos_hosts():
    """The host identities the root cell names for its macOS workers, sorted.

    Read from the ROOT cell's config, where the execution platforms are
    configured (`.buckconfig.local` belongs to the root cell only).
    """
    return sorted([h for h in read_root_config("komira_re", DARWIN_HOSTS_KEY, "").split(" ") if h])

# The host identity of a compile that runs on the machine running Buck2
# instead of on a named worker. The wrapper (mojo_compile_macos) skips its
# identity comparison for it. It holds no "-", so it is never a well-formed
# identity (darwin_properties_refusal refuses it in `darwin_macos_hosts`), and
# a toolchain carries it only alone, only when the execution mode is `local`
# on a macOS arm64 host and no host is named (`darwin_toolchain_hosts`).
DARWIN_LOCAL_HOST = "local"

def darwin_toolchain_hosts(hosts, mode, host_name):
    """The `--macos-host` values of the macOS toolchain, as `(hosts, local)`.

    `hosts` is `darwin_macos_hosts()`, `mode` is `execution_mode()` and
    `host_name` the platform-table row this machine is (None for none). With
    hosts named the answer is those hosts, unchanged, whatever the mode (the
    farm's action keys do not move). With none, a local build on the
    darwin-arm64 host gets the local sentinel; anything else gets `([], False)`,
    which the toolchain rule refuses at analysis.
    """
    if hosts:
        return hosts, False
    if mode == "local" and host_name == "darwin-arm64":
        return [DARWIN_LOCAL_HOST], True
    return [], False

def darwin_toolchain_hosts_here():
    """`(hosts, local, refusal)` for this checkout.

    Read from the ROOT cell's config, as `darwin_macos_hosts` is and as the
    execution platforms are registered, so a komira mounted as a cell cannot
    decide `local` while its root registers remote platforms. The mode is read
    only when no host is named, and a refused configuration comes back as
    `refusal` (the toolchain rule fails with it when analysed) instead of
    failing the load of the BUCK file.
    """
    hosts = darwin_macos_hosts()
    if hosts:
        h, local = darwin_toolchain_hosts(hosts, None, None)
        return h, local, ""
    mode, refusal = _mode_or_refusal(read_root_config)
    h, local = darwin_toolchain_hosts(hosts, mode, host_row(host_info()))
    return h, local, refusal or ""

def darwin_local_hosts_refusal(hosts, local_execution):
    """Why a toolchain's `macos_hosts` and `local_execution` cannot go together, or None.

    The sentinel is alone or absent: a list that holds it beside anything
    else is refused, as is the sentinel without `local_execution` and
    `local_execution` without exactly the sentinel.
    """
    has_local = DARWIN_LOCAL_HOST in hosts
    if has_local and hosts != [DARWIN_LOCAL_HOST]:
        return "the local host sentinel `{}` is mixed with other hosts {}".format(DARWIN_LOCAL_HOST, hosts)
    if has_local and not local_execution:
        return "the local host sentinel `{}` is not allowed here (local_execution = False)".format(DARWIN_LOCAL_HOST)
    if local_execution and not has_local:
        return "local_execution is set but the host list {} is not the sentinel `{}`".format(hosts, DARWIN_LOCAL_HOST)
    return None

def darwin_properties_refusal(props, hosts):
    """Why a macOS property set cannot be registered, or None.

    `props` is the property dict of the macOS execution platform, `hosts` the
    host identities the toolchain accepts (`darwin_macos_hosts()`). Without
    hosts every compile would refuse its worker, and a property set naming no
    property would match any worker.
    """
    if not props:
        return "`darwin` must name at least one worker property; got {}".format(props)
    if not hosts:
        return ("`darwin` is set ({}), but `[komira_re] {}` of the root cell names no " +
                "macOS host. Set it to what `mojo_compile_darwin host-identity` prints on each " +
                "worker, separated by spaces.").format(props, DARWIN_HOSTS_KEY)
    for h in hosts:
        if "-" not in h or h.startswith("-") or h.endswith("-"):
            return "`[komira_re] {}`: `{}` is not a host identity (<sdk version>-<digest>)".format(DARWIN_HOSTS_KEY, h)
    return None

def darwin_loopback_properties(darwin, loopback):
    """The property set of a macOS job that binds Unix sockets, and why there is none: `(props, refusal)`.

    `darwin` is the macOS workers' property dict, `loopback` the pairs of
    `[komira_re] darwin_arm64_loopback_properties` (DARWIN_LOOPBACK_KEY).
    The set is `darwin` with `loopback` added; `(None, None)` when either is
    not set, so no such platform is registered. A pair naming a key `darwin`
    already has is refused: the added pairs ask for more, they never change
    which workers the set names.
    """
    if not darwin or not loopback:
        return None, None
    for k in sorted(loopback):
        if k in darwin:
            return None, ("`[komira_re] {}` names `{}`, a key of the macOS workers' set `[komira_re] {}`: " +
                          "it may only add pairs").format(DARWIN_LOOPBACK_KEY, k, DARWIN_PROPERTIES_KEY)
    props = dict(darwin)
    props.update(loopback)
    return props, None

def komira_execution_platforms(name, linux = None, darwin = None, linux_arm64 = None, darwin_loopback = None, visibility = None):
    """Registers komira's remote execution platforms, given their worker property sets.

    `linux` is the exact REAPI platform property dict every linux x86_64
    action carries; the service picks the worker. `linux_arm64` is the same
    for linux arm64 actions, and must differ from `linux`, so an arm64 action
    never matches an x86_64 worker. `darwin` is the property
    dict of the macOS arm64 workers that build darwin-arm64 targets; it needs
    the root cell's `[komira_re] darwin_macos_hosts` (see DARWIN_HOSTS_KEY),
    and without it no darwin-arm64 Mojo target can configure. Each is
    optional (a platform without a property set is not registered, so its
    actions cannot run remotely), but at least one is required.
    `darwin_loopback` is the pairs a macOS job that binds Unix sockets adds
    to `darwin` (`darwin_loopback_properties`); with both, a second macOS
    platform, `darwin-arm64-loopback`, is registered last.
    """
    if linux_arm64 != None and not linux_arm64:
        fail("komira_execution_platforms: `linux_arm64` must name at least one worker property; got {}".format(linux_arm64))
    if linux != None and not linux:
        fail("komira_execution_platforms: `linux` must name at least one worker property; got {}".format(linux))
    if linux == None and darwin == None and linux_arm64 == None:
        fail("komira_execution_platforms: name the worker property set of at least one platform (`linux`, `linux_arm64` or `darwin`)")
    names = []
    constraints = []
    properties = []
    if linux != None:
        names.append("linux")
        constraints.append(_LINUX_PLATFORM)
        properties.append(linux)
    if linux_arm64 != None:
        # An arm64 action must never match an x86_64 worker, nor the reverse.
        if linux_arm64 == linux:
            fail("komira_execution_platforms: `linux_arm64` must name arm64 workers, " +
                 "but it equals the linux property set ({})".format(linux_arm64))
        names.append("linux_arm64")
        constraints.append(_LINUX_ARM64_PLATFORM)
        properties.append(linux_arm64)
    if darwin != None:
        # A macOS action must never match a linux worker, nor the reverse.
        if darwin == linux:
            fail("komira_execution_platforms: `darwin` must name macOS workers, " +
                 "but it equals the linux property set ({})".format(darwin))
        refusal = darwin_properties_refusal(darwin, darwin_macos_hosts())
        if refusal:
            fail("komira_execution_platforms: " + refusal)
        names.append("darwin")
        constraints.append(_DARWIN_PLATFORM)
        properties.append(darwin)
        loopback, refusal = darwin_loopback_properties(darwin, darwin_loopback)
        if refusal:
            fail("komira_execution_platforms: " + refusal)
        if loopback != None:
            names.append("darwin_loopback")
            constraints.append(_DARWIN_LOOPBACK_PLATFORM)
            properties.append(loopback)
    remote_execution_platforms(
        name = name,
        names = names,
        constraints = constraints,
        properties = properties,
        visibility = visibility,
    )

def komira_local_execution_platforms(name, visibility = None):
    """Registers komira's execution platform on this machine: the row of the platform table that matches the host.

    Every action runs locally. Fails when no row matches this host (a
    machine komira has no platform for, or one it has reserved a row for but
    does not build for yet), naming the reason; the way out is a
    remote-execution service, which names the platform to build for.
    """
    host = host_info()
    matched = host_row(host)
    if matched == None:
        fail("komira_local_execution_platforms: " + host_refusal(host) +
             " Local execution runs this machine's own platform, so copy " +
             ".buckconfig.local.example to .buckconfig.local and fill it in (DEVELOPMENT.md, step 3).")
    # On a Mac a local job is not sandboxed, so the macOS platform's twin
    # that gives Unix sockets (`darwin-arm64-loopback`) runs here as well.
    platforms = [label(matched)]
    if matched == "darwin-arm64":
        platforms.append(_DARWIN_LOOPBACK_PLATFORM)
    local_execution_platforms(
        name = name,
        constraints = platforms,
        visibility = visibility,
    )

# `[komira] execution`: `auto` (the default) decides by the platform a build
# defaults to, which is this client's own (`platforms:host`). When `[komira_re]`
# names a worker property set for that platform, actions run remotely on it;
# when it does not, they run on this machine, even if it names another
# platform's set (that set is read only by a build that states
# `--target-platforms` for that platform: a client with only another platform's
# set never sends host-platform work to the wrong pool, and never fails because
# of it). A client whose host matches no registered row cannot run locally, so
# any property set selects remote there. `auto` also refuses when
# `[buck2_re_client]` names a service but `[komira_re]` names no property set at
# all. `local` and `remote` force one; `-c komira.execution=local` builds one
# command locally in a checkout configured for a remote service.
EXECUTION_MODES = ("auto", "local", "remote")

# The `[komira_re]` keys that name a platform's worker property set: one per
# registered row of the platform table.
_REMOTE_KEYS = tuple([PLATFORMS[n]["re_key"] for n in registered_names()])

def _set_keys(read = read_config):
    return [k for k in _REMOTE_KEYS if read("komira_re", k, "").strip()]

# The `[buck2_re_client]` keys that name a remote-execution service. A
# checkout that names one but no `[komira_re]` worker property set was meant
# to build remotely; `auto` refuses it rather than building on this machine.
# `address` is buck2's fallback for the other three, so it names a service on
# its own.
_RE_CLIENT_KEYS = ("address", "engine_address", "cas_address", "action_cache_address")

def _retired_refusal(read = read_config):
    """Why a retired or reserved `[komira_re]` key refuses the build, or None. `read` is read_config or read_root_config."""
    for old in sorted(_RETIRED_KEYS):
        if read("komira_re", old, "").strip():
            new = _RETIRED_KEYS[old]
            return (("`[komira_re] {}` is no longer read: komira registers one execution platform " +
                     "per (os, cpu) and says nothing about worker classes or NUMA placement. {}").format(
                old,
                "Rename it to `{}` (one property set for every action of that platform).".format(new) if new else "Delete it.",
            ))
    for key in sorted(_RESERVED_KEYS):
        if read("komira_re", key, "").strip():
            return (("`[komira_re] {}` is reserved for the {} platform, which komira declares " +
                     "(tools/build/platforms/table.bzl) but does not build for yet, so no execution " +
                     "platform reads it. Delete it.").format(key, _RESERVED_KEYS[key]))
    return None

def _host_key():
    """The `[komira_re]` key of this client's own platform (the linux one on a host no row matches)."""
    name = host_row(host_info())
    return PLATFORMS[name]["re_key"] if name != None else LINUX_PROPERTIES_KEY

def _mode_or_refusal(read):
    """`(mode, None)` or `(None, why the configuration is refused)`; `read` is read_config or read_root_config."""
    refusal = _retired_refusal(read)
    if refusal:
        return None, refusal
    mode = read("komira", "execution", "auto").strip() or "auto"
    if mode not in EXECUTION_MODES:
        return None, "`[komira] execution`: expected one of {}, got `{}`".format(EXECUTION_MODES, mode)
    if mode != "auto":
        return mode, None
    host_name = host_row(host_info())
    set_keys = _set_keys(read)
    if host_name == None and set_keys:
        # No row runs here, so nothing can run locally: a set names the
        # service that builds for a platform stated with --target-platforms.
        return "remote", None
    if host_name != None and PLATFORMS[host_name]["re_key"] in set_keys:
        return "remote", None
    if set_keys:
        # Another platform's set only: this client's own platform builds here.
        return "local", None
    named = [k for k in _RE_CLIENT_KEYS if read("buck2_re_client", k, "").strip()]
    if named:
        return None, (("`[buck2_re_client] {}` names a remote-execution service, but `[komira_re]` " +
                       "names no worker property set ({}), so it is not clear whether to build here " +
                       "or there. Set `[komira_re] {}` to build remotely (.buckconfig.local.example), " +
                       "or pass `-c komira.execution=local` to build on this machine.").format(
            named[0],
            ", ".join(_REMOTE_KEYS),
            _host_key(),
        ))
    return "local", None

def execution_mode():
    """`local` or `remote`: where a standalone checkout's actions run."""
    mode, refusal = _mode_or_refusal(read_config)
    if refusal:
        fail(refusal)
    return mode

def _remote_properties(key):
    """The property set of `[komira_re] <key>`, or None; remote mode requires this client's own platform's."""
    props = re_properties(key, required = False)
    if props or key != _host_key():
        return props
    fail(("remote execution is selected (`[komira] execution = remote`, or a `[komira_re]` " +
          "key is set; check `buck2 audit config komira` for the file it comes from, " +
          "such as a ~/.buckconfig.d file), but `[komira_re] {}` " +
          "is not set (it is the key of this client's own platform). Set it (.buckconfig.local.example), or build on " +
          "this machine with `-c komira.execution=local`.").format(key))

def komira_default_execution_platforms(name, visibility = None):
    """Local execution platforms, or remote ones when `.buckconfig.local` names workers.

    See `execution_mode`. Remote mode registers exactly what
    `komira_execution_platforms` registers from `[komira_re]`: the property
    set of every platform that names one, and it requires this client's own
    platform's.
    """
    if execution_mode() == "local":
        komira_local_execution_platforms(name = name, visibility = visibility)
        return
    komira_execution_platforms(
        name = name,
        linux = _remote_properties(LINUX_PROPERTIES_KEY),
        linux_arm64 = _remote_properties(LINUX_ARM64_PROPERTIES_KEY),
        darwin = _remote_properties(DARWIN_PROPERTIES_KEY),
        darwin_loopback = _remote_properties(DARWIN_LOOPBACK_KEY),
        visibility = visibility,
    )

# Each rule and macro a BUCK file calls declares its package's doc_tree
# (tools/build/lint/doc_tree.bzl), so no BUCK file names one.
komira_default_execution_platforms = declares_docs(komira_default_execution_platforms)

def tool_exec_row(mode, host_name):
    """The row the build tools run on, given `execution_mode()` (None for a refused configuration) and the platform-table row this machine is (None for none).

    `darwin-arm64` only for a local build on the darwin-arm64 host, whose one
    execution platform that is; `linux-x86_64` otherwise (remote execution,
    whatever the client's own platform; a Linux client; a refused
    configuration, reported where it is read), which is what every tool states
    today: the actions, their configuration and their keys are unchanged.
    """
    if mode == "local" and host_name == "darwin-arm64":
        return "darwin-arm64"
    return "linux-x86_64"

def tool_exec_name():
    """The row the build tools (the unpackers, zig, the wrappers, the lints) run on; see `tool_exec_row`.

    The mode is read from the ROOT cell's config, as the macOS toolchain's host
    mode is (`darwin_toolchain_hosts_here`), so the two never disagree.
    """
    mode, _ = _mode_or_refusal(read_root_config)
    return tool_exec_row(mode, host_row(host_info()))

# The constraints of the execution platform the build tools run on, for the
# `exec_compatible_with` of a target whose actions run a tool the build itself
# produces or unpacks (see `tool_exec_name`). A target whose binary is a Linux
# product (kcov, the LLVM branch-coverage tools, the tests of Linux-only
# behaviour) states LINUX_X86_64 instead.
TOOL_EXEC = constraints(tool_exec_name())

def tool_unpack_triple():
    """The zig target of a tool that runs on `TOOL_EXEC` (`x86_64-linux-musl`, or `aarch64-macos` for a local build on a Mac)."""
    return row(tool_exec_name())["unpack_triple"]
