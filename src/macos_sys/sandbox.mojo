# =============================================================================
# macos_sys/sandbox.mojo -- applying a Seatbelt profile.
# =============================================================================
#
# `apply_sandbox_profile` applies a profile's text, with its parameters
# (keys and values, one after the other, which the profile reads with
# `(param "KEY")`), to this process and every process it starts, for good
# (`sandbox_init_with_parameters`). The library allocates as it compiles
# the profile, so a process that applies one between `fork` and `exec` of a
# threaded parent may deadlock: apply it in a process of one thread, such as
# a supervisor started for the one job.
#
# What is checked before the call, as reasons: a text or a parameter that
# holds a NUL byte, an odd number of parameter strings (a key with no
# value), and more than `_SANDBOX_MAX_PARAMS` of them. A profile the library
# refuses is raised with the library's own message.
# =============================================================================

from macos_sys._ffi import _sandbox_apply
from macos_sys.error import MacSysError, _checked, _no_nul

comptime _SANDBOX_MAX_PARAMS = 64
"""The most parameter strings, keys and values together (MACOS_SYS_SANDBOX_MAX
of the shim, which holds them in an array of this length)."""

comptime _MESSAGE_CAP = 1024
"""The bytes of the library's message kept; a longer one is cut."""

comptime _CALL = "sandbox_init_with_parameters"


def _packed(profile: String, params: List[String]) raises MacSysError -> List[UInt8]:
    """The parameter strings one after another, each followed by its NUL, as
    the shim reads them; the refusals of the module header raised."""
    _no_nul(_CALL, "the profile", profile)
    if len(params) % 2 != 0:
        raise MacSysError.refused(
            _CALL,
            String(len(params)) + " parameter strings: a key has no value",
        )
    if len(params) > _SANDBOX_MAX_PARAMS:
        raise MacSysError.refused(
            _CALL,
            String(len(params))
            + " parameter strings: more than "
            + String(_SANDBOX_MAX_PARAMS),
        )
    var bytes = List[UInt8]()
    for i in range(len(params)):
        _no_nul(_CALL, "parameter " + String(i), params[i])
        for b in params[i].as_bytes():
            bytes.append(b)
        bytes.append(0)
    return bytes^


def _sandbox_answer(rc: Int64, message: List[UInt8]) raises MacSysError:
    """The shim's answer: 0 applied; -errno raised by its errno; 1 + n a
    refusal whose message is the first n bytes of `message`."""
    if rc > 0:
        var n = min(Int(rc) - 1, len(message))
        raise MacSysError.refused(
            _CALL, String(from_utf8_lossy=Span(message)[0:n])
        )
    _ = _checked(_CALL, rc)


def apply_sandbox_profile(profile: String, params: List[String]) raises MacSysError:
    """Applies the Seatbelt profile `profile`, with `params` (keys and values
    one after the other), to this process and every process it starts.

    Raises a `MacSysError`: a profile the library refuses, with its message
    as the reason; the refusals of the module header, before the call;
    ENOSYS on a system that is not Darwin.
    """
    var packed = _packed(profile, params)
    var message = List[UInt8](length=_MESSAGE_CAP, fill=UInt8(0))
    var rc = _sandbox_apply(profile, packed, len(params), message)
    _sandbox_answer(rc, message)
