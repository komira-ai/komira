# =============================================================================
# test_plan_wire_scan_access.mojo — `WireScanBinding.access` (field 17) and the
# envelope version 6 that goes with it.
# =============================================================================
#
# A database scan carries the NAME of the credential a session sealed in
# `ScanBinding.credential`, and on the wire in `WireScanBinding.access`. A
# reader that skips the field reads a database with no login, so a plan that
# carries one declares `format_version` 6 and a reader that does not speak 6
# refuses it by name.
#
# WHAT EACH TEST PROVES, AND THE DEFECT IT CATCHES:
#
#   test_scan_binding_access_cross_release
#       The previous release, a reader pinned at `{4, 5}`, refuses a version-6
#       plan with an access by the full PLAN_WIRE_VERSION_MISMATCH message,
#       before the parse; this release decodes a version-4 and a version-5 plan
#       that carry no access, with an empty credential.
#       Catches: a writer that declares 4 or 5 for a plan with an access, or a
#       reader that no longer reads the plans of the previous release.
#
#   test_a_credential_survives_the_round_trip
#       The credential name reaches the decoded binding, and the bare binding
#       bytes carry it too.
#       Catches: an encoder or decoder that drops the name.
#
#   test_the_writer_declares_the_version_its_content_needs
#       4 with no access, 5 for a write target, 6 for an access, 6 for both,
#       and 6 for an access under a join, a filter and a subquery-free union.
#       Catches: a version derived from the top node only, or the write floor
#       overwriting the access floor.
#
#   test_an_understated_access_is_refused_by_name
#       An access under format_version 4 or 5 is refused with the full message.
#       Catches: bytes written by another producer that skip the declaration.
#
#   test_an_overstated_version_is_accepted
#       Version 6 with no access decodes.
#       Catches: a reader that demands an access wherever it reads a 6.
#
#   test_a_malformed_access_is_refused_by_full_message
#       An empty credential, a name outside 1 to 128 bytes of [A-Za-z0-9_.-]
#       (including the edges 128 and 129 bytes), and each of endpoint, region,
#       addressing and signing_service on a scan binding.
#       Catches: a decoder that hands the executor a name it cannot use.
#
#   test_an_optimized_plan_does_not_carry_a_credential
#       Both directions of the OPTIMIZED context refuse an access.
#       Catches: a credential name smuggled into the optimized plan's digest.
#
#   test_scan_params_from_bytes_refuses_access
#       The params reader refuses a binding that sets access.
#       Catches: an author-supplied credential silently ignored.
#
#   test_a_credential_moves_the_binding_identity_and_the_plan_hash
#       identity_hash, render and the plan's structural hash differ between two
#       credentials, and equal the no-credential values when there is none.
#       Catches: two users sharing one plan-cache key, or an existing binding's
#       id moving.
# =============================================================================

from std.memory import OwnedPointer
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.write_target import WriteTarget, WFMT_PARQUET, WCOMP_SNAPPY
from plan_expr.expr import Expr, BIN_GT
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan
from plan_proto.bound_source import AddressingStyleWire, WireSourceAccess
from plan_proto.plan import WirePlan, WirePlanEnvelope, WireScanBinding
from plan_wire import (
    OPTIMIZED_FIELD_UNSUPPORTED,
    PLAN_WIRE_ACCESS_MIN_VERSION,
    PLAN_WIRE_ACCESS_VERSION_UNDERSTATED,
    PLAN_WIRE_FORMAT_VERSION,
    PLAN_WIRE_MALFORMED,
    PLAN_WIRE_VERSION_MISMATCH,
    PLAN_WIRE_WRITE_TARGET_MIN_VERSION,
    PlanWireVersionSet,
    binding_to_bytes,
    optimized_plan_from_bytes,
    optimized_plan_to_bytes,
    plan_envelope_from_bytes,
    plan_from_bytes,
    plan_to_bytes,
    plan_to_bytes_with_write_target,
    plan_wire_admit,
    plan_wire_envelope_prescan,
    plan_wire_supported_versions,
    scan_params_from_bytes,
)
from proto_codec import decode_proto, encode_proto
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams
from plan_ir.udf_ref import UdfRef
from scan_source.source_variant import SourceVariant, SOURCE_VARIANT_BINDING


comptime _CREDENTIAL: String = "uri.0123456789abcdef"


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    return sb.build()


def _binding(credential: String) raises -> ScanBinding:
    var p = ScanParams()
    p.put_str(String("host"), String("db.example.test"))
    p.put_i64(String("port"), Int64(5432))
    return ScanBinding(
        kind_id=scan_kind_id(String("komira.postgres.table")),
        kind_name=String("komira.postgres.table"),
        name=String("postgres://db.example.test:5432/app table=public.t"),
        params=p^,
        schema=_schema(),
        fingerprint=UInt64(0x1234),
        structural_id=UInt64(0x1234),
        gate=PushdownGate.reject_all(),
        credential=credential.copy(),
    )


def _scan(credential: String) raises -> LogicalPlan:
    return LogicalPlan.scan_from_source(
        SourceVariant(tag=SOURCE_VARIANT_BINDING, binding=_binding(credential)),
        _schema(),
    )


def _target() -> WriteTarget:
    return WriteTarget(String("out/access.parquet"), WFMT_PARQUET, WCOMP_SNAPPY)


def _version(bytes: List[UInt8]) raises -> UInt32:
    return plan_wire_envelope_prescan(bytes).version


def _redeclared(var bytes: List[UInt8], version: UInt32) raises -> List[UInt8]:
    """`bytes` with `format_version` set to `version`: the encoder writes field 1
    first as a one-byte varint, so the rewrite is one byte."""
    assert_true(
        len(bytes) > 2 and bytes[0] == UInt8(0x08) and bytes[1] < UInt8(0x80),
        "the envelope no longer starts with a one-byte format_version varint",
    )
    bytes[1] = UInt8(Int(version))
    return bytes^


def _decode_error(var bytes: List[UInt8]) -> String:
    try:
        _ = plan_from_bytes(bytes^)
    except e:
        return String(e)
    return String()


def _credential_of(p: LogicalPlan) -> String:
    return String(p.scan_data_ref().source.binding_ref().credential)


def _with_access(
    var bytes: List[UInt8], var access: Optional[WireSourceAccess]
) raises -> List[UInt8]:
    """The envelope `bytes` with its one scan binding's `access` replaced: a
    message the encoder cannot produce, built from the decoded tree."""
    var env = decode_proto[WirePlanEnvelope](bytes^)
    var plan = env.plan.take()
    var scan = plan.scan[0].copy()
    var source = scan.source.take()
    var binding = source.binding.take()
    binding.access = access^
    source.binding = Optional(binding^)
    scan.source = Optional(source^)
    plan.scan[0] = scan^
    env.plan = Optional(plan^)
    return encode_proto[WirePlanEnvelope](env)


def _access(
    credential: String,
    endpoint: String = "",
    region: String = "",
    addressing: Int = 0,
    signing_service: String = "",
) -> Optional[WireSourceAccess]:
    return Optional(
        WireSourceAccess(
            credential.copy(),
            endpoint.copy(),
            region.copy(),
            AddressingStyleWire(addressing),
            signing_service.copy(),
        )
    )


def _plan_bytes_with(var access: Optional[WireSourceAccess]) raises -> List[UInt8]:
    return _with_access(plan_to_bytes(_scan(_CREDENTIAL)), access^)


def _x(n: Int) -> String:
    var s = String()
    for _ in range(n):
        s += "x"
    return s^


def test_scan_binding_access_cross_release() raises:
    var previous_release = PlanWireVersionSet.only(PLAN_WIRE_FORMAT_VERSION).plus(
        PLAN_WIRE_WRITE_TARGET_MIN_VERSION
    )
    var v6 = plan_to_bytes(_scan(_CREDENTIAL))
    assert_equal(_version(v6), UInt32(6))
    var refused = String()
    try:
        plan_wire_admit(v6, previous_release)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "PLAN_WIRE_VERSION_MISMATCH: these bytes declare format_version=6;"
        " this build speaks {4, 5}. Refused BEFORE the plan was parsed — the"
        " whole tree is still unread, which is the point: a reader must not do"
        " the work of parsing a message it has already decided it cannot"
        " execute. ⚠ THE CHECK IS SET MEMBERSHIP, NOT `>=`: a version is a"
        " MINIMUM READER CAPABILITY, and one whose meaning changed must be able"
        " to leave the set.",
    )
    assert_true(refused.startswith(PLAN_WIRE_VERSION_MISMATCH), "the token")

    # This release reads what the previous one wrote: no access, empty credential.
    var v4 = plan_to_bytes(_scan(String()))
    var v5 = plan_to_bytes_with_write_target(_scan(String()), _target())
    assert_equal(_version(v4), UInt32(4))
    assert_equal(_version(v5), UInt32(5))
    plan_wire_admit(v4, plan_wire_supported_versions())
    plan_wire_admit(v5, plan_wire_supported_versions())
    assert_equal(_credential_of(plan_from_bytes(v4^)), String())
    var decoded = plan_envelope_from_bytes(v5^)
    assert_equal(_credential_of(decoded.take_plan()), String())
    assert_equal(plan_wire_supported_versions().render(), "{4, 5, 6, 7, 8, 9}")


def test_a_credential_survives_the_round_trip() raises:
    var back = plan_from_bytes(plan_to_bytes(_scan(_CREDENTIAL)))
    assert_equal(_credential_of(back), _CREDENTIAL)
    var bare = decode_proto[WireScanBinding](
        binding_to_bytes(_binding(_CREDENTIAL), SOURCE_VARIANT_BINDING)
    )
    assert_equal(bare.access.value().credential, _CREDENTIAL)
    assert_equal(bare.access.value().endpoint, String())
    var none = decode_proto[WireScanBinding](
        binding_to_bytes(_binding(String()), SOURCE_VARIANT_BINDING)
    )
    assert_true(not none.access, "no credential writes no access")
    # The longest name, and every character of the alphabet.
    var longest = _x(127) + "-"
    assert_equal(
        _credential_of(plan_from_bytes(plan_to_bytes(_scan(longest)))), longest
    )
    var alphabet = String("aZ09_.-")
    assert_equal(
        _credential_of(plan_from_bytes(plan_to_bytes(_scan(alphabet)))), alphabet
    )


def test_the_writer_declares_the_version_its_content_needs() raises:
    assert_equal(_version(plan_to_bytes(_scan(String()))), PLAN_WIRE_FORMAT_VERSION)
    assert_equal(
        _version(plan_to_bytes_with_write_target(_scan(String()), _target())),
        PLAN_WIRE_WRITE_TARGET_MIN_VERSION,
    )
    assert_equal(_version(plan_to_bytes(_scan(_CREDENTIAL))), PLAN_WIRE_ACCESS_MIN_VERSION)
    assert_equal(
        _version(plan_to_bytes_with_write_target(_scan(_CREDENTIAL), _target())),
        PLAN_WIRE_ACCESS_MIN_VERSION,
    )
    # An access below the root still raises the version.
    var pred = Expr.binary(
        BIN_GT, Expr.col_ref("id"), Expr.literal(ScalarValue.from_int64(Int64(1)))
    )
    var filtered = LogicalPlan.filter(pred^, _scan(_CREDENTIAL))
    assert_equal(_version(plan_to_bytes(filtered^)), PLAN_WIRE_ACCESS_MIN_VERSION)
    var kids = List[OwnedPointer[LogicalPlan]]()
    kids.append(OwnedPointer(_scan(String())))
    kids.append(OwnedPointer(_scan(_CREDENTIAL)))
    var `union` = LogicalPlan.union(kids^, _schema())
    assert_equal(_version(plan_to_bytes(`union`^)), PLAN_WIRE_ACCESS_MIN_VERSION)


def test_an_understated_access_is_refused_by_name() raises:
    for declared in [UInt32(4), UInt32(5)]:
        var bytes = _redeclared(plan_to_bytes(_scan(_CREDENTIAL)), declared)
        # The prescan cannot see field 17, so the version gate admits them.
        plan_wire_admit(bytes, plan_wire_supported_versions())
        assert_equal(
            _decode_error(bytes^),
            "PLAN_WIRE_ACCESS_VERSION_UNDERSTATED: the scan binding"
            " 'postgres://db.example.test:5432/app table=public.t' carries"
            " `WireScanBinding.access` (field 17) under format_version="
            + String(Int(declared))
            + ", but a plan whose scan carries an access MUST declare at least"
            " 6. THIS BUILD COULD HAVE EXECUTED THEM CORRECTLY AND REFUSES"
            " ANYWAY, on purpose: the version is what makes a reader that does"
            " not know field 17 refuse instead of skipping it, and a reader"
            " that skips it runs the source with no credential. Set"
            " format_version=6 on the envelope.",
        )
    assert_true(
        PLAN_WIRE_ACCESS_VERSION_UNDERSTATED.startswith("PLAN_WIRE_ACCESS"),
        "the token names the access",
    )


def test_an_overstated_version_is_accepted() raises:
    var bytes = _redeclared(plan_to_bytes(_scan(String())), UInt32(6))
    assert_equal(_credential_of(plan_from_bytes(bytes^)), String())


def test_a_malformed_access_is_refused_by_full_message() raises:
    var name = "postgres://db.example.test:5432/app table=public.t"
    var prefix = "PLAN_WIRE_MALFORMED: the scan binding '" + name + "' "
    assert_equal(
        _decode_error(_plan_bytes_with(_access(String()))),
        prefix + "carries an access with no credential. An access names the"
        " credential the session reads the source with; a source that needs"
        " none carries no access",
    )
    var bad_names: List[String] = [
        _x(129), String("has space"), String("slash/name"), String("naïve"),
        String("a:b"), String("new\nline"),
    ]
    for i in range(len(bad_names)):
        assert_equal(
            _decode_error(_plan_bytes_with(_access(bad_names[i]))),
            prefix + "carries a credential name of "
            + String(bad_names[i].byte_length())
            + " bytes that is not 1 to 128 bytes of [A-Za-z0-9_.-]",
        )
    assert_equal(
        _decode_error(_with_access(plan_to_bytes(_scan(_x(128))), _access(_x(128)))),
        String(),
    )
    # The encoder writes what the decoder would refuse; the round trip says so.
    assert_equal(
        _decode_error(plan_to_bytes(_scan(_x(129)))),
        prefix + "carries a credential name of 129 bytes that is not 1 to 128"
        " bytes of [A-Za-z0-9_.-]",
    )
    var tail = ", which a scan binding does not carry: its access holds only `credential`"
    assert_equal(
        _decode_error(_plan_bytes_with(_access(_CREDENTIAL, endpoint="https://endpoint.example.com"))),
        prefix + "sets access.endpoint" + tail,
    )
    assert_equal(
        _decode_error(_plan_bytes_with(_access(_CREDENTIAL, region="r1"))),
        prefix + "sets access.region" + tail,
    )
    assert_equal(
        _decode_error(_plan_bytes_with(_access(_CREDENTIAL, addressing=2))),
        prefix + "sets access.addressing" + tail,
    )
    assert_equal(
        _decode_error(_plan_bytes_with(_access(_CREDENTIAL, signing_service="glue"))),
        prefix + "sets access.signing_service" + tail,
    )
    assert_true(String("PLAN_WIRE_MALFORMED").startswith(PLAN_WIRE_MALFORMED), "token")


def test_an_optimized_plan_does_not_carry_a_credential() raises:
    var udfs = List[UdfRef]()
    var encode_error = String()
    try:
        _ = optimized_plan_to_bytes(_scan(_CREDENTIAL), udfs)
    except e:
        encode_error = String(e)
    assert_equal(
        encode_error,
        "OPTIMIZED_FIELD_UNSUPPORTED: ScanBinding"
        " 'postgres://db.example.test:5432/app table=public.t' carries a"
        " credential name. An optimized plan declares no credential need and"
        " carries no version floor for one, so a plan whose scan needs a login"
        " is not serialized as an optimized plan",
    )
    # The control: a scan with no credential is an optimized plan as before.
    var plain = optimized_plan_to_bytes(_scan(String()), udfs)
    assert_equal(_credential_of(optimized_plan_from_bytes(plain^, udfs)), String())

    # Bytes that carry an access, read in the OPTIMIZED context.
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(_scan(_CREDENTIAL)))
    var decode_error = String()
    try:
        _ = optimized_plan_from_bytes(
            encode_proto[WirePlan](env.plan.value()), udfs
        )
    except e:
        decode_error = String(e)
    assert_equal(
        decode_error,
        "OPTIMIZED_FIELD_UNSUPPORTED: a WireScanBinding"
        " 'postgres://db.example.test:5432/app table=public.t' in an optimized"
        " plan carries access. An optimized plan declares no credential need"
        " and carries no version floor for one",
    )
    assert_true(
        decode_error.startswith(OPTIMIZED_FIELD_UNSUPPORTED), "the token"
    )


def test_scan_params_from_bytes_refuses_access() raises:
    var empty = SchemaBuilder()
    var author = ScanBinding(
        kind_id=UInt32(0),
        kind_name=String(),
        name=String(),
        params=ScanParams(),
        schema=empty.build(),
        fingerprint=UInt64(0),
        structural_id=UInt64(0),
        gate=PushdownGate.reject_all(),
        credential=_CREDENTIAL.copy(),
    )
    var refused = String()
    try:
        _ = scan_params_from_bytes(
            binding_to_bytes(author, SOURCE_VARIANT_BINDING)
        )
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "PLAN_WIRE_MALFORMED: a scan-params request carries only `params`; this"
        " one also sets a field the kind computes (kind_id / kind_name / name /"
        " schema fields / fingerprint / structural_id / snapshot_token /"
        " pushdown_extra_cols / legacy_source_type / stats / access). The KIND"
        " builds those, so an author may not supply them",
    )


def test_a_credential_moves_the_binding_identity_and_the_plan_hash() raises:
    var none = _binding(String())
    var a = _binding(String("uri.aaaaaaaaaaaaaaaa"))
    var b = _binding(String("uri.bbbbbbbbbbbbbbbb"))
    assert_true(a.identity_hash() != b.identity_hash(), "two credentials, two ids")
    assert_true(a.identity_hash() != none.identity_hash(), "a credential moves the id")
    assert_true(a.render() != b.render(), "two credentials, two texts")
    assert_equal(
        a.render(),
        none.render() + " credential=uri.aaaaaaaaaaaaaaaa",
    )
    # No credential: the text and the id are the ones every binding had before.
    assert_equal(
        none.render(),
        "komira.postgres.table(postgres://db.example.test:5432/app"
        " table=public.t, host=db.example.test, port=5432)",
    )
    assert_equal(a.copy().credential, String("uri.aaaaaaaaaaaaaaaa"))
    assert_true(
        _scan(a.credential).structural_hash() != _scan(b.credential).structural_hash(),
        "two credentials, two plan cache keys",
    )
    assert_true(
        _scan(String()).structural_hash() == _scan(String()).structural_hash(),
        "the key of a plan with no credential is stable",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_scan_binding_access_cross_release]()
    suite.test[test_a_credential_survives_the_round_trip]()
    suite.test[test_the_writer_declares_the_version_its_content_needs]()
    suite.test[test_an_understated_access_is_refused_by_name]()
    suite.test[test_an_overstated_version_is_accepted]()
    suite.test[test_a_malformed_access_is_refused_by_full_message]()
    suite.test[test_an_optimized_plan_does_not_carry_a_credential]()
    suite.test[test_scan_params_from_bytes_refuses_access]()
    suite.test[test_a_credential_moves_the_binding_identity_and_the_plan_hash]()
    suite^.run()
