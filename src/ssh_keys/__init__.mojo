# =============================================================================
# ssh_keys — OpenSSH key and certificate bytes over `crypto`'s Ed25519.
# =============================================================================
#
#   * `parse_public_key(line)`: the `Ed25519PublicKey` of an `authorized_keys`
#     line; `blob()`, `line()` and `fingerprint()` (the `SHA256:` form
#     `ssh-keygen -l` prints) write it back (public_key.mojo).
#   * `fingerprint(blob)`: the `SHA256:` fingerprint of any key blob.
#   * `parse_private_key(text)`: the `Ed25519PrivateKey` of an unencrypted
#     `openssh-key-v1` file; `Ed25519PrivateKey(seed)` makes one from its
#     32-byte seed. It is never copied or written, and zeroes its seed when
#     dropped (private_key.mojo).
#   * `sign_certificate(ca, key, spec, nonce)`: the `Certificate` of an
#     Ed25519 key, user or host (`CertificateKind`), saying a
#     `CertificateSpec` (serial, key id, principals, validity, `CertOption`s),
#     signed by the CA key: the bytes `ssh-keygen -s` writes for the same.
#     `parse_certificate(line)` reads one back and checks its signature under
#     the CA key it names (certificate.mojo).
#   * `SshKeyError`, `SshKeyRefusal`: every refusal, with a message that holds
#     no byte of the input (error.mojo).
#
# No cryptography is written here: the hash, the public key of a seed, the
# signature and its check are `crypto`'s, over aws-lc. The package reads no
# file, clock, network or random source: the caller gives every byte,
# including the nonce, the serial and the validity.
#
# Deps: `crypto` and `encoding`, and the rest of the closure: `awslc`.
# =============================================================================

from ssh_keys.certificate import (
    CERTIFICATE_TYPE,
    MAX_CERTIFICATE_LINE,
    NONCE_BYTES,
    CertOption,
    Certificate,
    CertificateKind,
    CertificateSpec,
    parse_certificate,
    sign_certificate,
)
from ssh_keys.error import SshKeyError, SshKeyRefusal
from ssh_keys.private_key import Ed25519PrivateKey, parse_private_key
from ssh_keys.public_key import (
    KEY_TYPE,
    MAX_PUBLIC_KEY_LINE,
    Ed25519PublicKey,
    fingerprint,
    parse_public_key,
)
