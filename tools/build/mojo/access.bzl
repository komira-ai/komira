"""`access`: what a Mojo library's macOS actions ask the farm for beyond what every macOS job has.

Every macOS job of the farm has TCP and UDP on the Mac's loopback and nothing else of the network: the
job service runs it under a sandbox profile that refuses a Unix socket. A library whose welded tests or
README examples bind and connect Unix sockets (a server listening on `<name>.sock` below the test's
directory) asks for them, as buildrules' `blackbox_test` does (its rules/blackbox/README.md, "Loopback and
a mount on a Mac"):

| `access` | what the library's macOS jobs may then also do |
|---|---|
| `loopback` | bind and connect Unix sockets below the job's own directory |

`access = ["loopback"]` places every action of the library built for macOS on the execution platform
`komira//tools/build/platforms:darwin-arm64-loopback` (`exec_compatible_with` its `mac_loopback`
constraint): the macOS workers' property set with the pairs of `[komira_re]
darwin_arm64_loopback_properties` added, the farm's way of asking for Unix sockets
(tools/build/platforms/defs.bzl, `darwin_loopback_properties`). Built for Linux nothing changes: a Linux
job has loopback and Unix sockets in a network namespace of its own. An unknown name, or one named twice,
is refused when the BUCK file loads. With remote execution and the key unset, the library fails when it
is analysed for macOS, naming the key; on a Mac building locally no key is needed (a local job is not
sandboxed).
"""

load("@komira//tools/build/platforms:defs.bzl", "DARWIN_LOOPBACK_KEY", "execution_mode")

# The names `access` takes, each with what it gives a macOS job.
ACCESS = {
    "loopback": "bind and connect Unix sockets below the job's own directory",
}

_LOOPBACK_CONSTRAINT = "komira//tools/build/platforms:mac_loopback"
_MACOS = "prelude//os/constraints:macos"

def access_refusal(who, access):
    """Why `access` (a list of names of `ACCESS`) cannot be taken, or None."""
    if type(access) != type([]):
        return "{}: `access` is a list of names, got {}".format(who, repr(access))
    seen = {}
    for name in access:
        if name not in ACCESS:
            return "{}: `access` names {}, which is none of {}".format(who, repr(name), ", ".join(sorted(ACCESS)))
        if name in seen:
            return "{}: `access` names {} twice".format(who, repr(name))
        seen[name] = True
    return None

def loopback_key_refusal(who, mode, value):
    """Why a library that asks for `loopback` cannot be built for macOS, or "" when it can.

    `mode` is `execution_mode()`, `value` the text of `[komira_re] darwin_arm64_loopback_properties`.
    A local build needs no key; a remote one needs the key, since the macOS workers' set alone is refused
    every Unix socket.
    """
    if mode == "local" or value.strip():
        return ""
    return ("{}: `access = [\"loopback\"]` builds its macOS actions on a farm job that may bind Unix sockets, " +
            "but `[komira_re] {}` is not set: set it to the pairs (key=value, comma separated) with which the farm " +
            "gives a macOS job Unix sockets below its directory, beside `[komira_re] darwin_arm64_properties` " +
            "(tools/build/mojo/access.bzl)").format(who, DARWIN_LOOPBACK_KEY)

def macos_loopback(who):
    """For an action of a macOS target that binds sockets on loopback, outside a mojo_library: the
    execution constraints that place it on `darwin-arm64-loopback`, and the refusal its rule raises
    when the farm cannot be asked (`loopback_key_refusal`), in which case the constraints are none."""
    refusal = loopback_key_refusal(who, execution_mode(), read_root_config("komira_re", DARWIN_LOOPBACK_KEY, ""))
    return struct(constraints = [] if refusal else [_LOOPBACK_CONSTRAINT], refusal = refusal)

def access_kwargs(kwargs):
    """Takes `access` out of the kwargs of a mojo_library or a mojo_adopted_library (adopt.bzl): refuses a wrong one, and for `loopback` sets the
    macOS execution constraint and the refusal the rule raises when the farm cannot be asked."""
    access = kwargs.pop("access", [])
    who = "//{}:{}".format(native.package_name(), kwargs.get("name", "?"))
    refusal = access_refusal(who, access)
    if refusal:
        fail(refusal)
    if "loopback" not in access:
        return
    if "exec_compatible_with" in kwargs:
        fail("{}: `access` sets `exec_compatible_with`; name one or the other".format(who))
    key_refusal = loopback_key_refusal(who, execution_mode(), read_root_config("komira_re", DARWIN_LOOPBACK_KEY, ""))
    # Without the key no platform gives Unix sockets, so the library is left on the macOS platform, where
    # the rule fails naming the key instead of buck2 finding no execution platform.
    kwargs["exec_compatible_with"] = select({
        _MACOS: [] if key_refusal else [_LOOPBACK_CONSTRAINT],
        "DEFAULT": [],
    })
    kwargs["access_refusal"] = select({
        _MACOS: key_refusal,
        "DEFAULT": "",
    })
