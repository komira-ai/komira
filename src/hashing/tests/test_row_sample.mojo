# =============================================================================
# test_row_sample.mojo — the row sample's hash, key, mix and range rule
# =============================================================================
#
# Known answers for sample version 1, computed with a port of upstream xxHash
# v0.8.3 that reproduces upstream's published vectors: H(seed, id), the key
# (H xor 2^63 as Int64) and mix(a, b), at the seeds 0, 7, 2^64-1 and PRIME64
# over ids that include negative ones and Int64.MIN. Plus the properties the
# definitions give: the order of keys is the unsigned order of H; the range
# rule at both edges with and without an upper bound; mix is order-sensitive
# and equals the seeded xxh3 over the 16 little-endian bytes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hashing import (
    ROW_SAMPLE_KEY_FLIP,
    ROW_SAMPLE_VERSION,
    row_sample_hash,
    row_sample_in_range,
    row_sample_key,
    row_sample_mix,
    xxh3_64_seeded_span,
)


comptime _PRIME64: UInt64 = 0x9E3779B185EBCA8D
comptime _MAX_SEED: UInt64 = 0xFFFFFFFFFFFFFFFF
comptime _BIG_ID: Int64 = 4611686018427387904


def _check(seed: UInt64, id: Int64, h: UInt64, key: Int64) raises:
    assert_equal(row_sample_hash(seed, id), h, "H of " + String(id))
    assert_equal(row_sample_key(seed, id), key, "key of " + String(id))


def test_sample_version_and_key_flip_constants() raises -> None:
    """Sample version 1 flips the top bit, 2^63, to order keys like H."""
    assert_equal(ROW_SAMPLE_VERSION, UInt32(1))
    assert_equal(ROW_SAMPLE_KEY_FLIP, UInt64(1) << UInt64(63))


def test_hash_and_key_at_seed_zero() raises -> None:
    _check(0, 0, 0xC77B3ABB6F87ACD9, 5150775175532752089)
    _check(0, 1, 0x2FBC593564DB792E, -5783649735590315730)
    _check(0, -1, 0x5111C7E47D784413, -3381702061007027181)
    _check(0, 7, 0x81671E58D6B596AF, 101082883547305647)
    _check(0, 1000, 0x8B128E30F237258D, 797856424871273869)
    _check(0, _BIG_ID, 0xC41DA58624FD81ED, 4908261164468503021)
    _check(0, Int64.MIN, 0x828F2476789A0E5F, 184406200993582687)


def test_hash_and_key_at_seed_seven() raises -> None:
    _check(7, 0, 0x473E2C8CD5D46BE9, -4089782428211319831)
    _check(7, 1, 0xA6B5AA3EEF10ACC4, 2789322731501432004)
    _check(7, -1, 0x3EA937A3184E65C1, -4708170761812154943)
    _check(7, 7, 0xD73A59B507010C1A, 6285434863990410266)
    _check(7, 1000, 0x0AF7CBA65DDD50BB, -8433047861828169541)
    _check(7, _BIG_ID, 0x719A2730F5E24D2A, -1037473672918315734)
    _check(7, Int64.MIN, 0xC896B99A559F0845, 5230572089749997637)


def test_hash_and_key_at_largest_seed() raises -> None:
    _check(_MAX_SEED, 0, 0x278EE7FDE0BA32CC, -6372901345099631924)
    _check(_MAX_SEED, 1, 0x7928E38151286E3C, -492894014645178820)
    _check(_MAX_SEED, -1, 0xDA8F77A4D5C399EA, 6525565934927845866)
    _check(_MAX_SEED, 7, 0xEEAB51D59CF4CA5B, 7974557543092767323)
    _check(_MAX_SEED, 1000, 0x34CFEA4AE5A36548, -5417854219302247096)
    _check(_MAX_SEED, _BIG_ID, 0x284F86E2CC8C491F, -6318683443525039841)
    _check(_MAX_SEED, Int64.MIN, 0xC91F577A3C1A4966, 5269026271552751974)


def test_hash_and_key_at_prime64_seed() raises -> None:
    _check(_PRIME64, 0, 0x97FE2C8C681481DE, 1728868288510067166)
    _check(_PRIME64, 1, 0xCA6B50899245A99B, 5362468333109488027)
    _check(_PRIME64, -1, 0x85470CBC44617A95, 380286696276720277)
    _check(_PRIME64, 7, 0xE9864A4C501AF47E, 7603846712483574910)
    _check(_PRIME64, 1000, 0x494150F5D01B37D2, -3944782781911189550)
    _check(_PRIME64, _BIG_ID, 0x0A8EE3511C1466BE, -8462576712279628098)
    _check(_PRIME64, Int64.MIN, 0x549179299196B1B0, -3129587046602591824)


def test_negative_id_hashes_its_twos_complement_bytes() raises -> None:
    """-1 hashes the eight 0xFF bytes: a bitcast, not a value conversion."""
    var ff = List[UInt8](length=8, fill=0xFF)
    assert_equal(
        row_sample_hash(7, -1), xxh3_64_seeded_span(Span(ff), UInt64(7))
    )


def test_key_order_equals_unsigned_hash_order() raises -> None:
    """For every pair of ids, key(a) < key(b) exactly when H(a) < H(b)."""
    var ids: List[Int64] = [0, 1, -1, 7, 1000, _BIG_ID, Int64.MIN, Int64.MAX, 42, -42]
    for seed in [UInt64(0), UInt64(7), _MAX_SEED, _PRIME64]:
        for a in ids:
            for b in ids:
                assert_equal(
                    row_sample_key(seed, a) < row_sample_key(seed, b),
                    row_sample_hash(seed, a) < row_sample_hash(seed, b),
                    "seed " + String(seed) + " ids " + String(a) + " " + String(b),
                )


def test_mix_known_answers() raises -> None:
    assert_equal(row_sample_mix(0, 0), -3411922682318255768)
    assert_equal(row_sample_mix(0, 1), 935533381143019749)
    assert_equal(row_sample_mix(1, 0), 2806482627441532945)
    assert_equal(row_sample_mix(1, 2), 571542372673154031)
    assert_equal(row_sample_mix(-1, -1), 8226423055709418259)
    assert_equal(row_sample_mix(2, 1), -336420445500852088)
    assert_equal(row_sample_mix(Int64.MAX, Int64.MIN), -8201361829718769286)
    assert_equal(row_sample_mix(-1, 0), 2930962154396670229)


def test_mix_is_order_sensitive() raises -> None:
    assert_true(row_sample_mix(1, 2) != row_sample_mix(2, 1))
    assert_true(row_sample_mix(0, 1) != row_sample_mix(1, 0))


def test_mix_is_seed_zero_xxh3_of_both_little_endian_words() raises -> None:
    """mix(a, b) is xxh3 seed 0 over le64(a) followed by le64(b)."""
    var bytes: List[UInt8] = [
        0x01, 0, 0, 0, 0, 0, 0, 0,
        0x02, 0, 0, 0, 0, 0, 0, 0,
    ]
    var expected = xxh3_64_seeded_span(Span(bytes), UInt64(0))
    assert_equal(UInt64(row_sample_mix(1, 2)), expected)
    assert_equal(expected, UInt64(0x07EE86C281446BEF))


def test_in_range_lower_bound_is_inclusive() raises -> None:
    var h = row_sample_hash(0, 1000)
    assert_true(row_sample_in_range(0, h, h + 1, True, 1000))
    assert_false(row_sample_in_range(0, h + 1, h + 2, True, 1000))


def test_in_range_upper_bound_is_exclusive() raises -> None:
    var h = row_sample_hash(0, 1000)
    assert_false(row_sample_in_range(0, 0, h, True, 1000))
    assert_true(row_sample_in_range(0, 0, h + 1, True, 1000))


def test_in_range_without_upper_bound_keeps_everything_from_lo() raises -> None:
    var h = row_sample_hash(0, 1000)
    assert_true(row_sample_in_range(0, 0, 0, False, 1000))
    assert_true(row_sample_in_range(0, h, 0, False, 1000))
    assert_false(row_sample_in_range(0, h + 1, 0, False, 1000))


def test_in_range_without_upper_bound_ignores_hi() raises -> None:
    var h = row_sample_hash(0, 1000)
    assert_true(row_sample_in_range(0, 0, 1, False, 1000))
    assert_true(row_sample_in_range(0, h, h, False, 1000))


def test_in_range_empty_ranges_keep_nothing() raises -> None:
    var h = row_sample_hash(0, 1000)
    assert_false(row_sample_in_range(0, h, h, True, 1000))  # lo == hi
    assert_false(row_sample_in_range(0, 5, 5, True, 1000))
    assert_false(row_sample_in_range(0, 0, 0, True, 1000))  # hi = 0 is a bound


def test_in_range_uses_the_seed_and_unsigned_order() raises -> None:
    """H of id 7 at seed 0 is above 2^63: unsigned order, not signed, decides."""
    assert_equal(row_sample_hash(0, 7), UInt64(0x81671E58D6B596AF))
    assert_true(row_sample_in_range(0, UInt64(1) << UInt64(63), 0, False, 7))
    assert_false(row_sample_in_range(0, 0, UInt64(1) << UInt64(63), True, 7))
    # Seed 7 gives id 7 a different H (0xD73A59B507010C1A), so the bound moves.
    assert_false(row_sample_in_range(7, 0, 0xD73A59B507010C1A, True, 7))
    assert_true(row_sample_in_range(7, 0, 0xD73A59B507010C1B, True, 7))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
