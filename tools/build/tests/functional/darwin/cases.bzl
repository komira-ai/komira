"""Load-time cases of `darwin_properties_refusal` (run by tools/build/tests/functional/darwin/BUCK)."""

load("@komira//tools/build/mojo:access.bzl", "access_refusal", "loopback_key_refusal")
load("@komira//tools/build/platforms:defs.bzl", "DARWIN_LOCAL_HOST", "darwin_local_hosts_refusal", "darwin_loopback_properties", "darwin_properties_refusal", "darwin_toolchain_hosts", "tool_exec_row")
load("@komira//tools/build/platforms:with_buildrules.bzl", "extra_platform_kinds", "first_platform_refusal", "loopback_platform_added")

# Load-time cases of `darwin_properties_refusal`: a macOS property set is
# registered only with a non-empty property dict and at least one well-formed
# host identity in `[komira_re] darwin_macos_hosts`. Loading this package
# (tools/build/tests/functional/darwin/check.sh runs `buck2 targets tests//functional/darwin:`)
# fails if any case gets the wrong answer.
_CASES = [
    # (properties, host identities, refused?)
    ({"pool": "macos"}, ["26.5-0123456789abcdef"], False),
    ({"pool": "macos"}, ["26.5-0123456789abcdef", "26.5-fedcba9876543210"], False),
    ({"pool": "macos"}, [], True),
    ({}, ["26.5-0123456789abcdef"], True),
    ({"pool": "macos"}, ["0123456789abcdef"], True),
    ({"pool": "macos"}, ["26.5-"], True),
    # Regression pin: the local sentinel has no `-`, so it is no identity and a worker set cannot list it.
    ({"pool": "macos"}, [DARWIN_LOCAL_HOST], True),
]

# (access, refused?): `access` of a Mojo library (tools/build/mojo/access.bzl).
_ACCESS_CASES = [
    ([], False),
    (["loopback"], False),
    (["loopback", "loopback"], True),
    (["mount"], True),
    (["Loopback"], True),
    ("loopback", True),
]

# (execution mode, `[komira_re] darwin_arm64_loopback_properties`, refused?):
# a library asking for `loopback` built for macOS.
_LOOPBACK_KEY_CASES = [
    ("remote", "net=loopback", False),
    ("remote", "", True),
    ("remote", "  ", True),
    ("local", "", False),
]

# (macOS workers' set, loopback pairs) -> (the loopback platform's set, refused?).
_LOOPBACK_PROPERTY_CASES = [
    ({"pool": "macos"}, {"net": "loopback"}, ({"net": "loopback", "pool": "macos"}, False)),
    ({"pool": "macos"}, {"net": "loopback", "x": "1"}, ({"net": "loopback", "pool": "macos", "x": "1"}, False)),
    # No pairs, or no macOS workers: no such platform, and nothing refused.
    ({"pool": "macos"}, None, (None, False)),
    ({"pool": "macos"}, {}, (None, False)),
    (None, {"net": "loopback"}, (None, False)),
    # The pairs only add: one that names a key of the workers' set is refused.
    ({"pool": "macos"}, {"pool": "other"}, (None, True)),
    ({"pool": "macos"}, {"net": "loopback", "pool": "macos"}, (None, True)),
]

# (hosts, local_execution) -> refused? The toolchain rule's guard.
_LOCAL_CASES = [
    (["26.5-0123456789abcdef"], False, False),
    ([DARWIN_LOCAL_HOST], True, False),
    ([], False, False),
    ([DARWIN_LOCAL_HOST], False, True),
    ([DARWIN_LOCAL_HOST, "26.5-0123456789abcdef"], False, True),
    ([DARWIN_LOCAL_HOST, "26.5-0123456789abcdef"], True, True),
    (["26.5-0123456789abcdef"], True, True),
    ([], True, True),
]

# (hosts named, execution mode, host row) -> (toolchain hosts, local?).
_TOOLCHAIN_CASES = [
    # The farm: hosts named, whatever the mode; nothing changes.
    (["26.5-0123456789abcdef"], "remote", "linux-x86_64", (["26.5-0123456789abcdef"], False)),
    (["26.5-0123456789abcdef"], "local", "darwin-arm64", (["26.5-0123456789abcdef"], False)),
    # A native Mac build: no hosts, local, a Mac.
    ([], "local", "darwin-arm64", ([DARWIN_LOCAL_HOST], True)),
    # Never the sentinel: remote mode, or a host that is not a Mac.
    ([], "remote", "darwin-arm64", ([], False)),
    ([], "remote", "linux-x86_64", ([], False)),
    ([], "local", "linux-x86_64", ([], False)),
    ([], "local", None, ([], False)),
]

# (execution mode, host row) -> the row the build tools run on (TOOL_EXEC). Only a
# local build on the Mac moves it; remote execution never does, so the farm's
# action keys cannot change. (`auto` is resolved to local or remote before this,
# by the configuration, which the farm build and the Mac proof exercise.)
_TOOL_EXEC_CASES = [
    ("remote", "darwin-arm64", "linux-x86_64"),
    ("local", "darwin-arm64", "darwin-arm64"),
    ("local", "linux-x86_64", "linux-x86_64"),
    ("remote", "linux-x86_64", "linux-x86_64"),
    ("local", None, "linux-x86_64"),
    (None, "darwin-arm64", "linux-x86_64"),
]

_L = "komira//tools/build/platforms:linux-x86_64"
_D = "komira//tools/build/platforms:darwin-arm64"
_DL = "komira//tools/build/platforms:darwin-arm64-loopback"

# (registered platform labels, first one remote?) -> refused? buildrules' platforms
# are added only after komira's linux, or after a lone LOCAL darwin.
_BUILDRULES_CASES = [
    ([_L], False, False),
    ([_L, _D], True, False),
    ([_D], False, False),
    ([_D], True, True),
    ([_D, _L], False, True),
    ([], False, True),
]

# (registered platform labels) -> (buildrules' linux platform added?, buildrules' macOS platform added?).
# A local build on a Mac registers darwin-arm64 alone and gets only the macOS platform; the linux
# platform would otherwise run on the Mac under a linux label.
_EXTRA_CASES = [
    ([_L], (True, False)),
    ([_L, _D], (True, True)),
    ([_D], (False, True)),
    ([], (False, False)),
    ([_D, _L], (False, True)),
]

# (registered platform labels) -> buildrules' macOS platform that gives Unix sockets added? It takes the
# executor of komira's darwin-arm64-loopback, so it comes exactly with that platform and buildrules' macOS
# platform: macOS workers with the loopback key, or a local build on a Mac; never without komira's twin,
# and never from the twin alone.
_LOOPBACK_EXTRA_CASES = [
    ([_L, _D, _DL], True),
    ([_D, _DL], True),
    ([_L, _D], False),
    ([_D], False),
    ([_L], False),
    ([_L, _DL], False),
    ([_DL], False),
    ([], False),
]

def darwin_properties_cases():
    for access, refused in _ACCESS_CASES:
        got = access_refusal("//x:y", access)
        if (got != None) != refused:
            fail("access_refusal({}) = {}, expected {}".format(repr(access), repr(got), "a refusal" if refused else "None"))

    for mode, value, refused in _LOOPBACK_KEY_CASES:
        got = loopback_key_refusal("//x:y", mode, value)
        if (got != "") != refused:
            fail("loopback_key_refusal({}, {}) = {}, expected {}".format(repr(mode), repr(value), repr(got), "a refusal" if refused else "\"\""))

    for darwin, loopback, want in _LOOPBACK_PROPERTY_CASES:
        props, refusal = darwin_loopback_properties(darwin, loopback)
        if (props, refusal != None) != want:
            fail("darwin_loopback_properties({}, {}) = {}, expected {}".format(repr(darwin), repr(loopback), repr((props, refusal)), repr(want)))

    for mode, host_name, want in _TOOL_EXEC_CASES:
        got = tool_exec_row(mode, host_name)
        if got != want:
            fail("tool_exec_row({}, {}) = {}, expected {}".format(repr(mode), repr(host_name), repr(got), repr(want)))

    for labels, want in _EXTRA_CASES:
        got = extra_platform_kinds(labels)
        if got != want:
            fail("extra_platform_kinds({}) = {}, expected {}".format(repr(labels), repr(got), repr(want)))

    for labels, want in _LOOPBACK_EXTRA_CASES:
        got = loopback_platform_added(labels)
        if got != want:
            fail("loopback_platform_added({}) = {}, expected {}".format(repr(labels), repr(got), repr(want)))

    for labels, remote, refused in _BUILDRULES_CASES:
        got = first_platform_refusal(labels, remote)
        if (got != None) != refused:
            fail("first_platform_refusal({}, {}) = {}, expected {}".format(repr(labels), repr(remote), repr(got), "a refusal" if refused else "None"))

    for props, hosts, refused in _CASES:
        got = darwin_properties_refusal(props, hosts)
        if (got != None) != refused:
            fail("darwin_properties_refusal({}, {}) = {}, expected {}".format(
                props,
                repr(hosts),
                repr(got),
                "a refusal" if refused else "None",
            ))

    for hosts, mode, host_name, want in _TOOLCHAIN_CASES:
        got = darwin_toolchain_hosts(hosts, mode, host_name)
        if got != want:
            fail("darwin_toolchain_hosts({}, {}, {}) = {}, expected {}".format(repr(hosts), repr(mode), repr(host_name), repr(got), repr(want)))

    for hosts, local, refused in _LOCAL_CASES:
        got = darwin_local_hosts_refusal(hosts, local)
        if (got != None) != refused:
            fail("darwin_local_hosts_refusal({}, {}) = {}, expected {}".format(repr(hosts), repr(local), repr(got), "a refusal" if refused else "None"))
