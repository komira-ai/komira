# =============================================================================
# test_xxh3_seeded.mojo — the seeded xxh3-64 entry against published vectors
# =============================================================================
#
# `xxh3_64_seeded_span` against upstream's published seeded vectors
# (`xxHash/cli/xsum_sanity_check.c`, `XSUM_XXH3_testdata`, seed PRIME64 =
# 0x9E3779B185EBCA8D) over the same `XSUM_fillTestBuffer` input as
# `test_xxh3.mojo`, at lengths 0 / 1 / 6 / 12 / 24 / 48 / 80 / 195; the
# equality of seed 0 with the unseeded entry at every admitted length; the
# refusal of 241 bytes; and values at the seeds 7 and 2^64-1 over 8 and 16
# bytes (the lengths the row sample hashes), computed with a port of upstream
# xxHash v0.8.3 that reproduces every published vector.
# =============================================================================

from std.testing import TestSuite, assert_equal

from hashing import (
    XXH3_MAX_KEY_LEN,
    xxh3_64_scalar_span,
    xxh3_64_seeded_span,
)


comptime _XSUM_PRIME32: UInt64 = 2654435761
comptime _XSUM_PRIME64: UInt64 = 11400714785074694797


def _fill_test_buffer(n: Int) -> List[UInt8]:
    """`XSUM_fillTestBuffer(buf, n)`: the upstream test input."""
    var out = List[UInt8](capacity=n)
    var byte_gen: UInt64 = _XSUM_PRIME32
    for _ in range(n):
        out.append(UInt8(Int(byte_gen >> UInt64(56)) & 0xFF))
        byte_gen = byte_gen * _XSUM_PRIME64
    return out^


def _seeded(n: Int, seed: UInt64) raises -> UInt64:
    var buf = _fill_test_buffer(n)
    return xxh3_64_seeded_span(Span(buf), seed)


def test_seeded_published_vectors_at_prime64_seed() raises -> None:
    """Every published PRIME64-seeded vector is reproduced, one per length bucket."""
    assert_equal(_seeded(0, _XSUM_PRIME64), UInt64(0xA8A6B918B2F0364A))
    assert_equal(_seeded(1, _XSUM_PRIME64), UInt64(0x032BE332DD766EF8))
    assert_equal(_seeded(6, _XSUM_PRIME64), UInt64(0x84589C116AB59AB9))
    assert_equal(_seeded(12, _XSUM_PRIME64), UInt64(0xE7303E1B2336DE0E))
    assert_equal(_seeded(24, _XSUM_PRIME64), UInt64(0x850E80FC35BDD690))
    assert_equal(_seeded(48, _XSUM_PRIME64), UInt64(0xADC2CBAA44ACC616))
    assert_equal(_seeded(80, _XSUM_PRIME64), UInt64(0xC6DD0CB699532E73))
    assert_equal(_seeded(195, _XSUM_PRIME64), UInt64(0xBA68003D370CB3D9))


def test_seeded_published_vectors_at_seed_zero() raises -> None:
    """The published seed-0 vectors are reproduced by the seeded entry."""
    assert_equal(_seeded(0, 0), UInt64(0x2D06800538D394C2))
    assert_equal(_seeded(1, 0), UInt64(0xC44BDFF4074EECDB))
    assert_equal(_seeded(6, 0), UInt64(0x27B56A84CD2D7325))
    assert_equal(_seeded(12, 0), UInt64(0xA713DAF0DFBB77E7))
    assert_equal(_seeded(24, 0), UInt64(0xA3FE70BF9D3510EB))
    assert_equal(_seeded(48, 0), UInt64(0x397DA259ECBA1F11))
    assert_equal(_seeded(80, 0), UInt64(0xBCDEFBBB2C47C90A))
    assert_equal(_seeded(195, 0), UInt64(0xCD94217EE362EC3A))


def test_seeded_at_seed_zero_equals_unseeded_at_every_length() raises -> None:
    """At seed 0 the seeded entry equals the unseeded span entry for 0..240 bytes."""
    for n in range(XXH3_MAX_KEY_LEN + 1):
        var buf = _fill_test_buffer(n)
        assert_equal(
            xxh3_64_seeded_span(Span(buf), UInt64(0)),
            xxh3_64_scalar_span(Span(buf)),
            "length " + String(n),
        )


def test_seeded_values_at_8_and_16_bytes_for_seeds_7_and_max() raises -> None:
    """The seed changes the hash of the 8 and 16 byte inputs the row sample hashes."""
    var max_seed = UInt64(0xFFFFFFFFFFFFFFFF)
    assert_equal(_seeded(8, 0), UInt64(0x24CCC9ACAA9F65E4))
    assert_equal(_seeded(8, _XSUM_PRIME64), UInt64(0x8F973410999B8F6B))
    assert_equal(_seeded(8, 7), UInt64(0xC362F375D2F9D9CF))
    assert_equal(_seeded(8, max_seed), UInt64(0xDE4A4A7227FF7BC6))
    assert_equal(_seeded(16, 0), UInt64(0x981B17D36C7498C9))
    assert_equal(_seeded(16, _XSUM_PRIME64), UInt64(0x663F29333B4DB6B1))
    assert_equal(_seeded(16, 7), UInt64(0x75D232093013F922))
    assert_equal(_seeded(16, max_seed), UInt64(0xD0C256853EE744CA))


def test_seeded_refuses_241_bytes_by_name() raises -> None:
    """241 bytes are refused, naming the entry, the length and the cap."""
    var buf = List[UInt8](length=XXH3_MAX_KEY_LEN + 1, fill=0)
    var message = String("")
    try:
        _ = xxh3_64_seeded_span(Span(buf), UInt64(7))
    except e:
        message = String(e)
    assert_equal(message, "xxh3_64_seeded_span: len 241 exceeds 240")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
