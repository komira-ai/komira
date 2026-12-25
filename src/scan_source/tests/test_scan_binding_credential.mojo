# =============================================================================
# test_scan_binding_credential.mojo — `ScanBinding.credential`, the NAME of the
# credential a session sealed for a source ("" = none).
#
#   test_a_credential_moves_the_identity_and_the_text
#       Two credential names give two `identity_hash` values and two renders.
#       Catches: two users of one location sharing a plan-cache key.
#
#   test_no_credential_leaves_identity_and_text_unchanged
#       A binding with no credential has the render and the id it had before the
#       field existed (the id pinned as a literal), and copy() keeps both.
#       Catches: every existing binding's `bid=` moving.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, SchemaBuilder
from scan_source.pushdown_gate import PushdownGate
from scan_source.scan_binding import ScanBinding, scan_kind_id
from scan_source.scan_params import ScanParams


def _binding(credential: String) raises -> ScanBinding:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    return ScanBinding(
        kind_id=scan_kind_id(String("komira.postgres.table")),
        kind_name=String("komira.postgres.table"),
        name=String("postgres://db.example.com:5432/d table=public.t"),
        params=ScanParams(),
        schema=sb.build(),
        fingerprint=UInt64(7),
        structural_id=UInt64(7),
        gate=PushdownGate.reject_all(),
        credential=credential.copy(),
    )


def test_a_credential_moves_the_identity_and_the_text() raises:
    var a = _binding(String("uri.aaaaaaaaaaaaaaaa"))
    var b = _binding(String("uri.bbbbbbbbbbbbbbbb"))
    var none = _binding(String())
    assert_true(a.identity_hash() != b.identity_hash(), "two names, two ids")
    assert_true(a.identity_hash() != none.identity_hash(), "a name moves the id")
    assert_equal(
        a.render(),
        "komira.postgres.table(postgres://db.example.com:5432/d table=public.t)"
        " credential=uri.aaaaaaaaaaaaaaaa",
    )
    assert_equal(a.fingerprint, none.fingerprint)
    assert_equal(a.structural_id, none.structural_id)


def test_no_credential_leaves_identity_and_text_unchanged() raises:
    var none = _binding(String())
    assert_equal(
        none.render(),
        "komira.postgres.table(postgres://db.example.com:5432/d table=public.t)",
    )
    # The id this binding had before the field existed: the fold of main's
    # identity_hash, which an empty credential leaves as it was.
    assert_equal(none.identity_hash(), UInt64(6828644734141869561))
    var copy = none.copy()
    assert_equal(copy.credential, String())
    assert_equal(copy.identity_hash(), none.identity_hash())
    var named = _binding(String("uri.cccccccccccccccc")).copy()
    assert_equal(named.credential, String("uri.cccccccccccccccc"))
    assert_equal(
        named.identity_hash(),
        _binding(String("uri.cccccccccccccccc")).identity_hash(),
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_credential_moves_the_identity_and_the_text]()
    suite.test[test_no_credential_leaves_identity_and_text_unchanged]()
    suite^.run()
