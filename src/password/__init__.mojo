"""Passwords: the stored hash and the policy a new password must meet.

| name | does |
|---|---|
| `PasswordHash` | the stored form `pbkdf2_sha256$<iterations>$<salt hex>$<key hex>`: `create` (a fresh 16-byte salt, PBKDF2_ITERATIONS), `from_encoded`, `verify` (constant-time; a value that does not parse is False), `as_str`, and `dummy`, the fixed value an unknown email is checked against (`password_hash.mojo`) |
| `PBKDF2_ITERATIONS`, `SALT_BYTES`, `DERIVED_KEY_BYTES` | 600,000 rounds, 16 bytes, 32 bytes |
| `MIN_STORED_ITERATIONS`, `MAX_STORED_ITERATIONS` | the iteration counts a stored value may state: 600,000 to 10,000,000 |
| `MAX_PASSWORD_BYTES` | 1024: a longer password is refused by `create` and fails `verify`, before any derivation |
| `check_password` | a new password's verdict, a `PasswordCheck` (`ok`, and the message to show when it is not): from MIN_PASSWORD_LEN to MAX_PASSWORD_LEN code points, and not one of twenty common passwords in any ASCII case (`password_policy.mojo`) |
| `MIN_PASSWORD_LEN`, `MAX_PASSWORD_LEN` | 10 and 256 |

No function here stores, logs or returns a plaintext password.
"""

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
