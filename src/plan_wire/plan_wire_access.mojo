# =============================================================================
# plan_wire_access.mojo — `WireScanBinding.access` (field 17) on the wire.
# =============================================================================
#
# A database scan names the credential a session sealed; the plan carries that
# NAME in `WireScanBinding.access.credential` and never a value. The engine's
# `ScanBinding.credential` holds it ("" = no access), and these functions are
# the whole mapping between the two, so plan_wire_codec.mojo (already far over
# a thousand lines) only calls them.
#
# THE ENCODER writes no access for an empty credential and an access holding
# only `credential` otherwise. In the OPTIMIZED context it refuses a credential
# (`OPTIMIZED_FIELD_UNSUPPORTED`): an optimized plan's header declares no
# credential need and its bytes carry no version floor, so a host that read one
# back would run the source with a login nobody checked, and a host that
# skipped it would run it with none.
#
# THE DECODER refuses, by full message:
#   * an access under a declared `format_version` below
#     `PLAN_WIRE_ACCESS_MIN_VERSION` (`PLAN_WIRE_ACCESS_VERSION_UNDERSTATED`).
#     The field is nested in the tree, so the top-level prescan cannot see it;
#     this is the only check that enforces the floor, and a reader pinned at
#     `{4, 5}` is refused earlier, by the version set;
#   * an access with an empty credential (it names nothing);
#   * a credential name that is not 1 to 128 bytes of `[A-Za-z0-9_.-]`;
#   * a non-empty `endpoint`, `region`, `addressing` or `signing_service`: a
#     database binding carries only the credential name, and the object-store
#     slice that uses those fields does not read them off a scan binding.
# Declaring 6 with no access is accepted: the version is a floor.
# =============================================================================

from plan_proto.bound_source import AddressingStyleWire, WireSourceAccess
from plan_proto.plan import WireScanSource
from .plan_wire_admit import (
    PLAN_WIRE_ACCESS_MIN_VERSION,
    PLAN_WIRE_ACCESS_VERSION_UNDERSTATED,
)
from .plan_wire_optimized import OPTIMIZED_FIELD_UNSUPPORTED

comptime PLAN_WIRE_CREDENTIAL_MAX_BYTES: Int = 128
"""The longest credential name the wire carries."""


def _credential_name_is_valid(name: String) -> Bool:
    """Whether `name`, already known to be non-empty, is at most
    `PLAN_WIRE_CREDENTIAL_MAX_BYTES` bytes of `[A-Za-z0-9_.-]`."""
    var n = name.byte_length()
    if n > PLAN_WIRE_CREDENTIAL_MAX_BYTES:
        return False
    var b = name.as_bytes()
    for i in range(n):
        var c = b[i]
        var ok = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("_"))
            or c == UInt8(ord("."))
            or c == UInt8(ord("-"))
        )
        if not ok:
            return False
    return True


def source_has_access(s: WireScanSource) -> Bool:
    """Whether an encoded scan source is a binding that carries an access: the
    fact that raises the envelope's version to 6."""
    return Bool(s.binding) and Bool(s.binding.value().access)


def access_to_wire(
    credential: String, binding_name: String, optimized: Bool
) raises -> Optional[WireSourceAccess]:
    """The `access` of an encoded scan binding: absent for no credential, the
    credential name alone otherwise. Refused in the OPTIMIZED context."""
    if credential.byte_length() == 0:
        return None
    if optimized:
        raise Error(
            OPTIMIZED_FIELD_UNSUPPORTED + ": ScanBinding '" + binding_name
            + "' carries a credential name. An optimized plan declares no"
            + " credential need and carries no version floor for one, so a"
            + " plan whose scan needs a login is not serialized as an"
            + " optimized plan"
        )
    return Optional(
        WireSourceAccess(
            credential.copy(),
            String(),
            String(),
            AddressingStyleWire(0),
            String(),
        )
    )


def access_from_wire(
    access: Optional[WireSourceAccess],
    binding_name: String,
    format_version: UInt32,
    optimized: Bool,
) raises -> String:
    """The credential name of a decoded scan binding: empty when the binding
    carries no access. `format_version` is the envelope's declared version, and
    `optimized` is the context, where no access is admitted."""
    if not access:
        return String()
    if optimized:
        raise Error(
            OPTIMIZED_FIELD_UNSUPPORTED + ": a WireScanBinding '" + binding_name
            + "' in an optimized plan carries access. An optimized plan declares"
            + " no credential need and carries no version floor for one"
        )
    if format_version < PLAN_WIRE_ACCESS_MIN_VERSION:
        raise Error(
            PLAN_WIRE_ACCESS_VERSION_UNDERSTATED
            + ": the scan binding '" + binding_name
            + "' carries `WireScanBinding.access` (field 17) under"
            " format_version=" + String(Int(format_version))
            + ", but a plan whose scan carries an access MUST declare at least "
            + String(Int(PLAN_WIRE_ACCESS_MIN_VERSION))
            + ". THIS BUILD COULD HAVE EXECUTED THEM CORRECTLY AND REFUSES"
            " ANYWAY, on purpose: the version is what makes a reader that does"
            " not know field 17 refuse instead of skipping it, and a reader"
            " that skips it runs the source with no credential. Set"
            " format_version=" + String(Int(PLAN_WIRE_ACCESS_MIN_VERSION))
            + " on the envelope."
        )
    ref a = access.value()
    if a.credential.byte_length() == 0:
        raise Error(
            "PLAN_WIRE_MALFORMED: the scan binding '" + binding_name
            + "' carries an access with no credential. An access names the"
            " credential the session reads the source with; a source that needs"
            " none carries no access"
        )
    if not _credential_name_is_valid(a.credential):
        raise Error(
            "PLAN_WIRE_MALFORMED: the scan binding '" + binding_name
            + "' carries a credential name of "
            + String(a.credential.byte_length())
            + " bytes that is not 1 to " + String(PLAN_WIRE_CREDENTIAL_MAX_BYTES)
            + " bytes of [A-Za-z0-9_.-]"
        )
    var extra = String()
    if a.endpoint.byte_length() > 0:
        extra = "endpoint"
    elif a.region.byte_length() > 0:
        extra = "region"
    elif a.addressing.number() != 0:
        extra = "addressing"
    elif a.signing_service.byte_length() > 0:
        extra = "signing_service"
    if extra.byte_length() > 0:
        raise Error(
            "PLAN_WIRE_MALFORMED: the scan binding '" + binding_name
            + "' sets access." + extra
            + ", which a scan binding does not carry: its access holds only"
            " `credential`"
        )
    return a.credential.copy()
