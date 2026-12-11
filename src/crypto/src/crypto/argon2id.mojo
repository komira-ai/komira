# =============================================================================
# crypto/argon2id.mojo: Argon2id (RFC 9106), over libsodium 1.0.20's Argon2.
# =============================================================================
#
# Argon2id, version 0x13, the memory-hard password hash of RFC 9106. The
# computation is libsodium's (its Argon2 core, built into this package's own
# archive from the pinned release, every symbol renamed); nothing of the
# algorithm is written here. This module holds each number to the 32 bits the
# C interface takes, calls it, and names a refusal.
#
# Every input of RFC 9106 section 3.1 is taken: the password P, the salt S,
# the passes t, the memory m in KiB, the lanes p, the tag length T, the
# secret key K and the associated data X. The lanes are computed one after
# another on the calling thread; `parallelism` changes the result, not the
# threads used. The call allocates m KiB (rounded down to a multiple of 4p,
# and at least 8p) for its duration and wipes it before it returns: the
# caller bounds m.
#
# Refused, by libsodium's own checks, with the ARGON2_* code it gives:
# a salt under 8 bytes (-6), a tag of 1 to 15 bytes (-2; an empty tag can
# meet the null-output check first, -1), no pass (-12), less than 8 KiB a
# lane (-14), no lane (-16), and a failed allocation (-22).
# RFC 9106 allows tags from 4 bytes; libsodium takes 16 at the least.
#
# The surface is Span[UInt8, _] and Int in, List[UInt8] out; no pointer
# crosses it (internal/asm/argon2id_ffi.mojo holds the one call).
# =============================================================================

from crypto.internal.asm.argon2id_ffi import argon2id_ffi


comptime _U32_MAX: Int = 0xFFFF_FFFF


def _u32(what: StaticString, value: Int) raises -> UInt32:
    """`value` as the uint32 the C interface takes, or a named refusal."""
    if value < 0 or value > _U32_MAX:
        raise Error(
            String("argon2id: ")
            + what
            + " is "
            + String(value)
            + ", outside 0 to 4294967295"
        )
    return UInt32(value)


def argon2id(
    password: Span[UInt8, _],
    salt: Span[UInt8, _],
    *,
    iterations: Int,
    memory_kib: Int,
    parallelism: Int,
    tag_bytes: Int,
    secret: Span[UInt8, _],
    associated_data: Span[UInt8, _],
) raises -> List[UInt8]:
    """Argon2id (RFC 9106, version 0x13) of `password` and `salt` with the
    secret key `secret` and the associated data `associated_data`:
    `tag_bytes` bytes, after `iterations` passes over `memory_kib` KiB in
    `parallelism` lanes.

    Raises when a number or a length is outside 0 to 2^32 - 1, and when
    libsodium refuses the input (a salt under 8 bytes, a tag under 16, no
    pass, no lane, under 8 KiB a lane) or cannot allocate the memory; the
    message names the ARGON2_* code.
    """
    var t = _u32("iterations", iterations)
    var m = _u32("memory_kib", memory_kib)
    var p = _u32("parallelism", parallelism)
    var n = _u32("tag_bytes", tag_bytes)
    _ = _u32("the password length", len(password))
    _ = _u32("the salt length", len(salt))
    _ = _u32("the secret length", len(secret))
    _ = _u32("the associated data length", len(associated_data))
    var out = List[UInt8](length=Int(n), fill=UInt8(0))
    var rc = argon2id_ffi(out, password, salt, secret, associated_data, t, m, p)
    if rc != 0:
        raise Error(
            "argon2id: libsodium refused the input (ARGON2 error "
            + String(rc)
            + ")"
        )
    return out^

