"""Passwords: the stored hashes and the policy a new password must meet.

| name | does |
|---|---|
| `ARGON2ID_MAX_MEMORY_KIB`, `ARGON2ID_MAX_ITERATIONS`, `ARGON2ID_MAX_PARALLELISM` | the most a stored Argon2id cost may state: 262,144 KiB, 16 passes, 16 lanes |
| `ARGON2ID_SALT_BYTES`, `ARGON2ID_TAG_BYTES` | 16 bytes and 32 bytes, as `create` writes them |
| `Argon2idCost` | the m (KiB), t (passes) and p (lanes) of one Argon2id hash |
| `Argon2idHash` | the stored form `$argon2id$v=19$m=<KiB>,t=<passes>,p=<lanes>$<salt>$<tag>` (the PHC string the Rust `argon2` crate writes): `create` (a fresh 16-byte salt, a 32-byte tag, at an `Argon2idCost`), `from_encoded`, `verify` (at the value's own cost, constant-time; a value that does not parse is False), `cost`, `as_str` (`argon2id_hash.mojo`) |
| `PasswordHash` | the stored form `pbkdf2_sha256$<iterations>$<salt hex>$<key hex>`: `create` (a fresh 16-byte salt, PBKDF2_ITERATIONS), `from_encoded`, `verify` (constant-time; a value that does not parse is False), `as_str`, and `dummy`, the fixed value an unknown email is checked against (`password_hash.mojo`) |
| `PBKDF2_ITERATIONS`, `SALT_BYTES`, `DERIVED_KEY_BYTES` | 600,000 rounds, 16 bytes, 32 bytes |
| `MIN_STORED_ITERATIONS`, `MAX_STORED_ITERATIONS` | the iteration counts a stored value may state: 600,000 to 10,000,000 |
| `MAX_PASSWORD_BYTES` | 1024: a longer password is refused by `create` and fails `verify` (of either form), before any derivation |
| `check_password` | a new password's verdict, a `PasswordCheck` (`ok`, and the message to show when it is not): from MIN_PASSWORD_LEN to MAX_PASSWORD_LEN code points, and not one of twenty common passwords in any ASCII case (`password_policy.mojo`) |
| `MIN_PASSWORD_LEN`, `MAX_PASSWORD_LEN` | 10 and 256 |

No function here stores, logs or returns a plaintext password.
"""

from .argon2id_hash import (
    ARGON2ID_MAX_ITERATIONS,
    ARGON2ID_MAX_MEMORY_KIB,
    ARGON2ID_MAX_PARALLELISM,
    ARGON2ID_SALT_BYTES,
    ARGON2ID_TAG_BYTES,
    Argon2idCost,
    Argon2idHash,
)
from .password_hash import (
    DERIVED_KEY_BYTES,
    MAX_PASSWORD_BYTES,
    MAX_STORED_ITERATIONS,
    MIN_STORED_ITERATIONS,
    PBKDF2_ITERATIONS,
    SALT_BYTES,
    PasswordHash,
)
from .password_policy import (
    MAX_PASSWORD_LEN,
    MIN_PASSWORD_LEN,
    PasswordCheck,
    check_password,
)
