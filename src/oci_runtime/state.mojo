# =============================================================================
# oci_runtime/state.mojo — what `crun state <id>` prints.
# =============================================================================
#
# `crun state` prints the container's state as a JSON object (the runtime
# spec's state: `ociVersion`, `id`, `status`, `pid`, `bundle`, and `crun`'s
# own `rootfs`, `created`, `owner`). jobscheduler's Rust driver reads its
# `pid` alone, as a whole number of 0 or more (`Crun::pid`). `parse_state`
# reads the `pid` the same way, and also gives the `id`, `status` and
# `bundle` when they are strings; every other member is ignored, and a
# member of those three that is not a string is taken as absent. Of a
# member named twice the last is read, as `serde_json` reads it, so what
# the Rust driver reads this reads the same.
# =============================================================================

from json import JsonValue, parse_json_value

from oci_runtime.error import OciRuntimeError, OciRuntimeErrorKind


struct ContainerState(Copyable, Movable):
    """A container's state as `crun state` printed it. `pid` is its first
    process on the host (0 for a container that is not running)."""

    var pid: UInt64
    var id: Optional[String]
    var status: Optional[String]
    """`creating`, `created`, `running`, `stopped`, or what else `crun`
    printed, as it printed it."""
    var bundle: Optional[String]

    def __init__(
        out self,
        pid: UInt64,
        var id: Optional[String] = None,
        var status: Optional[String] = None,
        var bundle: Optional[String] = None,
    ):
        self.pid = pid
        self.id = id^
        self.status = status^
        self.bundle = bundle^


def _refused(text: String, why: String) -> OciRuntimeError:
    return OciRuntimeError(
        OciRuntimeErrorKind.BAD_STATE,
        String("crun state: ", why, " in '", text.strip(), "'"),
    )


def _last(doc: JsonValue, name: String) -> Optional[JsonValue]:
    """The value of the last member `name` of the object `doc`: what
    `serde_json` keeps of a member named twice (`JsonValue.get` gives the
    first)."""
    var i = len(doc.obj_keys)
    while i > 0:
        i -= 1
        if doc.obj_keys[i] == name:
            return Optional[JsonValue](doc.children[i].copy())
    return None


def _text_member(doc: JsonValue, name: String) -> Optional[String]:
    """The last member `name` of `doc` when it is a string."""
    var member = _last(doc, name)
    if not member:
        return None
    try:
        return Optional[String](member.value().as_string())
    except:
        return None  # Not a string.


def parse_state(text: String) raises OciRuntimeError -> ContainerState:
    """The state in `text`, what `crun state` printed. Refuses
    (`BAD_STATE`) text that is not a JSON object, and one with no `pid`
    that is a whole number from 0 to 2^64 - 1 (a string, a fraction, an
    exponent or a negative number is not); the message holds the text,
    without its surrounding white space."""
    var doc = JsonValue.null()
    try:
        doc = parse_json_value(text)
    except:
        pass  # Left null: not JSON.
    if not doc.is_object():
        raise _refused(text, "no JSON object")
    var pid: Optional[UInt64] = None
    var member = _last(doc, "pid")
    if member and member.value().is_number():
        try:
            pid = member.value().as_uint64()
        except:
            pass  # Not a whole number of 64 bits.
    if not pid:
        raise _refused(text, "no pid")
    var id = _text_member(doc, "id")
    var status = _text_member(doc, "status")
    var bundle = _text_member(doc, "bundle")
    return ContainerState(pid.value(), id^, status^, bundle^)
