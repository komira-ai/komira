"""Second-factor codes: RFC 6238 time-based one-time codes over HMAC-SHA256,
the `otpauth://` URI an authenticator app reads, and single-use recovery codes
stored only as hashes.

| function / constant | does |
|---|---|
| `totp_generate` | the 6-digit code of a secret at a Unix time, step 30 s (`totp.mojo`) |
| `totp_verify` | True when a code is the code of the current step or of one step either side (`totp.mojo`) |
| `totp_secret_generate`, `totp_secret_b32` | a new 20-byte secret; a secret as unpadded base32 (`totp.mojo`) |
| `otpauth_uri` | the provisioning URI with `algorithm=SHA256&digits=6&period=30` (`totp.mojo`) |
| `TOTP_DIGITS`, `TOTP_STEP_SECONDS`, `TOTP_SKEW_STEPS`, `TOTP_SECRET_BYTES` | the parameters (`totp.mojo`) |
| `recovery_codes_generate`, `recovery_codes_from_bytes` | 10 codes of 20 hex characters, from the system's random source or from given bytes (`recovery_codes.mojo`) |
| `recovery_code_hash`, `recovery_hashes_json` | one code's SHA-256 hex; a set's stored form, a JSON array of hashes (`recovery_codes.mojo`) |
| `recovery_code_consume` | the stored array without a presented code's hash, or `None` (`recovery_codes.mojo`) |
| `RECOVERY_CODE_COUNT`, `RECOVERY_CODE_BYTES` | the size of a set and of a code (`recovery_codes.mojo`) |

Nothing here reads a clock, keeps state or does I/O: the time is the caller's,
and a store keeps the secret and the hash array.
"""

from .recovery_codes import (
    RECOVERY_CODE_BYTES,
    RECOVERY_CODE_COUNT,
    recovery_code_consume,
    recovery_code_hash,
    recovery_codes_from_bytes,
    recovery_codes_generate,
    recovery_hashes_json,
)
from .totp import (
    TOTP_DIGITS,
    TOTP_SECRET_BYTES,
    TOTP_SKEW_STEPS,
    TOTP_STEP_SECONDS,
    otpauth_uri,
    totp_generate,
    totp_secret_b32,
    totp_secret_generate,
    totp_verify,
)
