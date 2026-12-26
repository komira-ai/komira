# Argon2idHash: the PHC string form, against strings hostkeeper's Rust
# coordinator wrote. What each case holds:
# - three PHC strings the Rust coordinator wrote (its initial-admin path,
#   the `argon2` crate 0.6.0) verify their passwords and refuse others: its
#   default cost (m 19456, t 2, p 1), and m 64, t 3, p 2 and m 32, t 1,
#   p 4, so lanes above one verify;
# - a changed salt fails: one salt character changed, and another string's
#   salt in its place;
# - a changed tag fails;
# - the cost is read from each string: `cost` gives each string's m, t and
#   p, and the same salt and tag under any one of m, t or p changed fail;
# - create writes `$argon2id$v=19$m=..,t=..,p=..$` with a 22-character salt
#   and a 43-character tag, verifies its password (also rebuilt from its
#   text) and refuses another, states its cost, and two hashes of one
#   password differ in salt; the empty password is one;
# - create refuses a cost verify would not read, and a password over
#   MAX_PASSWORD_BYTES, with exact messages; a 1024-byte password is hashed
#   and verified, a 1025-byte one fails verify;
# - the cost bounds: the least (8 KiB a lane, one pass, one lane) and the
#   most (ARGON2ID_MAX_*) are read; one past each is not;
# - a salt under 8 bytes, or empty, is read but fails verify (libsodium
#   refuses it);
# - every malformed value (separators, algorithm, version, the cost field's
#   shape, order and digits, padding, base64 length, digits and trailing
#   bits, salt and tag widths) fails verify and has no cost, and never
#   raises.

from std.testing import assert_equal, assert_false, assert_true

from password import (
    ARGON2ID_MAX_ITERATIONS,
    ARGON2ID_MAX_MEMORY_KIB,
    ARGON2ID_MAX_PARALLELISM,
    ARGON2ID_SALT_BYTES,
    ARGON2ID_TAG_BYTES,
    MAX_PASSWORD_BYTES,
    Argon2idCost,
    Argon2idHash,
)


# Written by the Rust coordinator (`serve --initial-admin-file`), each for
# the password beside it.
comptime _PW_A = "correct horse battery staple"
comptime _RUST_A = "$argon2id$v=19$m=19456,t=2,p=1$HN4XPoLxyNxd3quepH+lxA$hf1R4mByFf4cXpozskUv6JI+Peke+1711l6qnOQnVk0"
comptime _PW_B = "tangerine-lamp-44"
comptime _RUST_B = "$argon2id$v=19$m=64,t=3,p=2$Ns9JtxZ0JjtiK4yYXzqqmg$FW0F1UjRCCycEpItbpRBiPhuLwlLGIgZTKAsYLQmQFw"
comptime _PW_C = "Zebra crossing at 9pm!"
comptime _RUST_C = "$argon2id$v=19$m=32,t=1,p=4$+q9v0vpFDPL4zKJrUo3u2A$AoODdHPcrNMx2Nnj+eSfF1rqx1ZaF7UGZVVRq6t49FE"

comptime _SALT_B = "Ns9JtxZ0JjtiK4yYXzqqmg"
comptime _TAG_B = "FW0F1UjRCCycEpItbpRBiPhuLwlLGIgZTKAsYLQmQFw"
comptime _SALT_C = "+q9v0vpFDPL4zKJrUo3u2A"


def _phc(cost: String, salt: String, tag: String) -> String:
    return String("$argon2id$v=19$") + cost + "$" + salt + "$" + tag


def _fields(encoded: String) raises -> List[String]:
    var out = List[String]()
    for part in encoded.split("$"):
        out.append(String(part))
    return out^


def _repeat(c: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += c
    return out^


def _assert_cost(h: Argon2idHash, m: Int, t: Int, p: Int) raises:
    var cost = h.cost()
    assert_true(Bool(cost), "the value has a cost")
    assert_equal(cost.value().memory_kib, m)
    assert_equal(cost.value().iterations, t)
    assert_equal(cost.value().parallelism, p)


def _assert_unreadable(encoded: String) raises:
    var h = Argon2idHash.from_encoded(encoded)
    assert_false(h.verify(_PW_B), encoded)
    assert_false(Bool(h.cost()), encoded)


def _create_error(plaintext: String, cost: Argon2idCost) -> String:
    try:
        _ = Argon2idHash.create(plaintext, cost)
    except e:
        return String(e)
    return String("no error")


def test_rust_coordinator_hashes_verify() raises:
    var a = Argon2idHash.from_encoded(_RUST_A)
    assert_true(a.verify(_PW_A))
    assert_false(a.verify(_PW_A + " "))
    assert_false(a.verify(_PW_B))
    var b = Argon2idHash.from_encoded(_RUST_B)
    assert_true(b.verify(_PW_B))
    assert_false(b.verify("tangerine-lamp-45"))
    var c = Argon2idHash.from_encoded(_RUST_C)
    assert_true(c.verify(_PW_C))
    assert_false(c.verify("zebra crossing at 9pm!"))
    assert_equal(a.as_str(), _RUST_A)


def test_changed_salt_fails() raises:
    var one_char = _phc("m=64,t=3,p=2", "Ms9JtxZ0JjtiK4yYXzqqmg", _TAG_B)
    assert_false(Argon2idHash.from_encoded(one_char).verify(_PW_B))
    var other = _phc("m=64,t=3,p=2", _SALT_C, _TAG_B)
    assert_false(Argon2idHash.from_encoded(other).verify(_PW_B))
    # The unchanged parts still verify: only the salt was changed.
    var same = _phc("m=64,t=3,p=2", _SALT_B, _TAG_B)
    assert_true(Argon2idHash.from_encoded(same).verify(_PW_B))


def test_changed_tag_fails() raises:
    var changed = _phc(
        "m=64,t=3,p=2", _SALT_B, "GW0F1UjRCCycEpItbpRBiPhuLwlLGIgZTKAsYLQmQFw"
    )
    assert_false(Argon2idHash.from_encoded(changed).verify(_PW_B))


def test_cost_read_from_each_string() raises:
    _assert_cost(Argon2idHash.from_encoded(_RUST_A), 19456, 2, 1)
    _assert_cost(Argon2idHash.from_encoded(_RUST_B), 64, 3, 2)
    _assert_cost(Argon2idHash.from_encoded(_RUST_C), 32, 1, 4)
    # The same salt and tag under one cost changed: m, t, p in turn.
    for cost in [
        String("m=72,t=3,p=2"),
        String("m=64,t=4,p=2"),
        String("m=64,t=3,p=1"),
        String("m=64,t=2,p=2"),
    ]:
        var h = Argon2idHash.from_encoded(_phc(cost, _SALT_B, _TAG_B))
        assert_true(Bool(h.cost()), cost)
        assert_false(h.verify(_PW_B), cost)


def test_create_round_trip() raises:
    var cost = Argon2idCost(memory_kib=64, iterations=1, parallelism=1)
    var h = Argon2idHash.create(_PW_A, cost)
    var stored = h.as_str()
    assert_true(stored.startswith("$argon2id$v=19$m=64,t=1,p=1$"))
    var f = _fields(stored)
    assert_equal(len(f), 6)
    # 16 and 32 bytes in unpadded base64.
    assert_equal(ARGON2ID_SALT_BYTES, 16)
    assert_equal(ARGON2ID_TAG_BYTES, 32)
    assert_equal(f[4].byte_length(), 22)
    assert_equal(f[5].byte_length(), 43)
    assert_true(h.verify(_PW_A))
    assert_false(h.verify(_PW_B))
    assert_true(Argon2idHash.from_encoded(stored).verify(_PW_A))
    _assert_cost(h, 64, 1, 1)
    assert_true(stored.find(_PW_A).or_else(-1) == -1, "the value holds no password")
    var again = Argon2idHash.create(_PW_A, cost)
    assert_true(_fields(again.as_str())[4] != f[4], "a fresh salt each time")
    assert_true(again.verify(_PW_A))
    var empty = Argon2idHash.create("", cost)
    assert_true(empty.verify(""))
    assert_false(empty.verify(" "))


def test_create_and_verify_length_cap() raises:
    var cost = Argon2idCost(memory_kib=8, iterations=1, parallelism=1)
    var longest = _repeat("a", MAX_PASSWORD_BYTES)
    var h = Argon2idHash.create(longest, cost)
    assert_true(h.verify(longest))
    var over = longest + "a"
    assert_false(h.verify(over))
    assert_equal(
        _create_error(over, cost),
        "Argon2idHash.create: the password is longer than 1024 bytes",
    )


def test_create_refuses_unreadable_cost() raises:
    assert_equal(
        _create_error(
            _PW_A, Argon2idCost(memory_kib=15, iterations=1, parallelism=2)
        ),
        "Argon2idHash.create: the cost m=15,t=1,p=2 is outside what verify"
        " reads",
    )
    assert_equal(
        _create_error(
            _PW_A,
            Argon2idCost(
                memory_kib=64,
                iterations=ARGON2ID_MAX_ITERATIONS + 1,
                parallelism=1,
            ),
        ),
        "Argon2idHash.create: the cost m=64,t=17,p=1 is outside what verify"
        " reads",
    )


def test_cost_bounds() raises:
    # The least: 8 KiB a lane, one pass, one lane.
    _assert_cost(
        Argon2idHash.from_encoded(_phc("m=8,t=1,p=1", _SALT_B, _TAG_B)), 8, 1, 1
    )
    _assert_cost(
        Argon2idHash.from_encoded(_phc("m=16,t=1,p=2", _SALT_B, _TAG_B)),
        16,
        1,
        2,
    )
    # The most.
    var most = (
        String("m=")
        + String(ARGON2ID_MAX_MEMORY_KIB)
        + ",t="
        + String(ARGON2ID_MAX_ITERATIONS)
        + ",p="
        + String(ARGON2ID_MAX_PARALLELISM)
    )
    _assert_cost(
        Argon2idHash.from_encoded(_phc(most, _SALT_B, _TAG_B)),
        262144,
        16,
        16,
    )
    # One past each.
    for cost in [
        String("m=7,t=1,p=1"),
        String("m=15,t=1,p=2"),
        String("m=262145,t=1,p=1"),
        String("m=64,t=0,p=1"),
        String("m=64,t=17,p=1"),
        String("m=64,t=1,p=0"),
        String("m=512,t=1,p=17"),
    ]:
        _assert_unreadable(_phc(cost, _SALT_B, _TAG_B))


def test_short_salt_fails_verify() raises:
    # 6 bytes, and none: read, refused by libsodium at verify.
    for salt in [String("AAAAAAAA"), String("")]:
        var h = Argon2idHash.from_encoded(_phc("m=64,t=3,p=2", salt, _TAG_B))
        assert_true(Bool(h.cost()), salt)
        assert_false(h.verify(_PW_B), salt)


def test_malformed_values_refused() raises:
    var tag15 = _repeat("A", 20)
    # 20 characters: 15 bytes; 86: 64 bytes.
    var tag64 = _repeat("A", 86)
    # 87 characters: 65 bytes.
    var salt65 = _repeat("A", 87)
    # The widths at the bounds are read: a 15-byte tag is not, 16 is.
    _assert_cost(
        Argon2idHash.from_encoded(
            _phc("m=64,t=3,p=2", _SALT_B, _repeat("A", 22))
        ),
        64,
        3,
        2,
    )
    _assert_cost(
        Argon2idHash.from_encoded(_phc("m=64,t=3,p=2", _SALT_B, tag64)),
        64,
        3,
        2,
    )
    for bad in [
        String(""),
        String("$argon2id$v=19$m=64,t=3,p=2$") + _SALT_B,
        String("x$argon2id$v=19$m=64,t=3,p=2$") + _SALT_B + "$" + _TAG_B,
        String(_RUST_B) + "$",
        String("$argon2i$v=19$m=64,t=3,p=2$") + _SALT_B + "$" + _TAG_B,
        String("$argon2d$v=19$m=64,t=3,p=2$") + _SALT_B + "$" + _TAG_B,
        String("$argon2id$v=16$m=64,t=3,p=2$") + _SALT_B + "$" + _TAG_B,
        String("$argon2id$m=64,t=3,p=2$") + _SALT_B + "$" + _TAG_B,
        _phc("m=64,t=3", _SALT_B, _TAG_B),
        _phc("m=64,t=3,p=2,x=1", _SALT_B, _TAG_B),
        _phc("t=3,m=64,p=2", _SALT_B, _TAG_B),
        _phc("m=064,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m=,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m=6a,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m=-64,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m=10000000000,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m:64,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m,t=3,p=2", _SALT_B, _TAG_B),
        _phc("M=64,t=3,p=2", _SALT_B, _TAG_B),
        _phc("m=64,t=3,p=2", String(_SALT_B) + "==", _TAG_B),
        _phc("m=64,t=3,p=2", "Ns9Jt", _TAG_B),
        _phc("m=64,t=3,p=2", "Ns9JtxZ0JjtiK4yYXzqqmh", _TAG_B),
        _phc("m=64,t=3,p=2", "Ns9Jtx!0JjtiK4yYXzqqmg", _TAG_B),
        _phc("m=64,t=3,p=2", salt65, _TAG_B),
        _phc("m=64,t=3,p=2", _SALT_B, tag15),
        _phc("m=64,t=3,p=2", _SALT_B, salt65),
        _phc("m=64,t=3,p=2", _SALT_B, String(_TAG_B) + "="),
    ]:
        _assert_unreadable(bad)


def main() raises:
    test_rust_coordinator_hashes_verify()
    test_changed_salt_fails()
    test_changed_tag_fails()
    test_cost_read_from_each_string()
    test_create_round_trip()
    test_create_and_verify_length_cap()
    test_create_refuses_unreadable_cost()
    test_cost_bounds()
    test_short_salt_fails_verify()
    test_malformed_values_refused()
    print("test_argon2id_hash: PASS")
