# ssh_keys

OpenSSH key and certificate bytes for Ed25519: public key lines and their `SHA256:` fingerprints, the
unencrypted private key file `ssh-keygen -t ed25519` writes, and OpenSSH user and host certificates of
Ed25519 keys, signed by an Ed25519 CA key. A certificate this package signs is, byte for byte, the one
`ssh-keygen -s` writes for the same CA key, key, nonce, serial, key id, principals, validity and options.

The package writes and reads encoding only. It has no cryptographic code of its own: the SHA-256 of a
fingerprint, the public key of a seed, the Ed25519 signature and its check are `crypto`'s, which calls
aws-lc. It reads no file, clock, network or random source: the caller gives every byte, including the
certificate's nonce (32 random bytes, which `crypto`'s random source can give), its serial and its validity.

- `parse_public_key(line)` reads a line of `authorized_keys` syntax (the type `ssh-ed25519`, the base64
  key blob, an optional comment; at most `MAX_PUBLIC_KEY_LINE` bytes) into an `Ed25519PublicKey`.
  `bytes()` is its 32 bytes, `blob()` the key blob, `line()` the line without a comment, and
  `fingerprint()` what `ssh-keygen -l` prints. `fingerprint(blob)` is the same for any key blob.
  `KEY_TYPE` is `ssh-ed25519`.
- `parse_private_key(text)` reads an unencrypted `openssh-key-v1` file holding one Ed25519 key into an
  `Ed25519PrivateKey`, checking that each part agrees: the check numbers, both copies of the public
  key, and the public key the seed makes. `Ed25519PrivateKey(seed)` makes one from a 32-byte seed.
  `public_key()` is its public key. The key is never copied or written, and zeroes its seed when
  dropped.
- `sign_certificate(ca, key, spec, nonce)` signs a `Certificate` for `key`. The `CertificateSpec` says
  its `CertificateKind` (`USER` or `HOST`), serial, key id, principals, the first second it is valid
  (`valid_after`) and the first second it is not (`valid_before`), its critical options and its
  extensions (each a `CertOption`: a name and a data string). `nonce` is `NONCE_BYTES` (32) bytes.
- `parse_certificate(line)` reads a certificate line (at most `MAX_CERTIFICATE_LINE` bytes, the type
  `CERTIFICATE_TYPE`, the base64 of the certificate and an optional comment) and checks the signature
  under the CA key the certificate names. A `Certificate` gives back its `spec()`, `key()`,
  `signature_key()` (the CA's public key), `nonce()`, `blob()` and `line()`. Whether the CA is one to
  trust, and whether the validity holds now, is the caller's to decide.
- Every refusal raises `SshKeyError`: `refusal` is an `SshKeyRefusal` (`BAD_PUBLIC_KEY`,
  `BAD_PRIVATE_KEY`, `BAD_CERTIFICATE`, `TRUNCATED`, `BAD_SIGNATURE`, `BAD_SPEC`, `CRYPTO`) and the
  error writes a fixed message naming the part that broke the rule. No message holds a byte of the
  input: a private key file is secret.

What is refused: a key type other than `ssh-ed25519`; a key, a private key file or a certificate that ends
inside a field (`TRUNCATED`), or that has bytes after its end; an encrypted private key file, or one of
no key or two; a certificate whose kind is not user or host, whose text is not UTF-8, whose options are
not in strictly increasing order of name (OpenSSH refuses those), whose CA key or signature is not
Ed25519, or whose signature does not verify (`BAD_SIGNATURE`). `sign_certificate` refuses (`BAD_SPEC`) a
nonce that is not 32 bytes, a spec with no principal (OpenSSH reads such a certificate as one for every
principal), a `valid_before` that is not after `valid_after`, options out of order, and a spec whose
certificate line would be longer than `parse_certificate` reads.

What it does not do: RSA and ECDSA keys, and certificates of them; encrypted private key files; writing a
private key file.

## Examples

A user certificate for an operator's key, signed by a CA and read back:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from ssh_keys import (
    CERTIFICATE_TYPE,
    KEY_TYPE,
    NONCE_BYTES,
    CertOption,
    CertificateKind,
    CertificateSpec,
    Ed25519PrivateKey,
    fingerprint,
    parse_certificate,
    parse_public_key,
    sign_certificate,
)

var key = parse_public_key(
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMq6th08HF7m3bjBYo8kBPMbgME80f/l8vFU5zA/AzWC operator"
)
assert_equal(key.fingerprint(), "SHA256:aPYHzj7M6KnV3vjFkExun3T2LSntZAtccmx2Rq86xJI")
assert_equal(fingerprint(Span(key.blob())), key.fingerprint())
assert_equal(key.line(), String(KEY_TYPE, " AAAAC3NzaC1lZDI1NTE5AAAAIMq6th08HF7m3bjBYo8kBPMbgME80f/l8vFU5zA/AzWC"))
assert_equal(key.bytes()[0], 0xCA)

# A CA key from its seed; a real seed comes from crypto's key generator.
var ca = Ed25519PrivateKey(Array[UInt8, 32](fill=UInt8(7)))
var principals = List[String]()
principals.append("hk-host-0001")
var extensions = List[CertOption]()
extensions.append(CertOption("permit-pty"))
var spec = CertificateSpec(
    kind=CertificateKind.USER,
    serial=42,
    key_id="operator-1",
    principals=principals^,
    valid_after=1798761600,
    valid_before=1798790400,
    critical_options=List[CertOption](),
    extensions=extensions^,
)
var nonce = List[UInt8](length=NONCE_BYTES, fill=UInt8(1))
var cert = sign_certificate(ca, key, spec, Span(nonce))
assert_true(cert.line().startswith(String(CERTIFICATE_TYPE, " ")))

var read = parse_certificate(cert.line())
assert_true(read.spec() == spec)
assert_equal(read.spec().kind.value(), 1)
assert_true(read.key() == key)
assert_true(read.signature_key() == ca.public_key())
assert_equal(len(read.nonce()), NONCE_BYTES)
assert_equal(len(read.blob()), len(cert.blob()))
```

A certificate cut short, and text that is not a private key file, are refused by name:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from ssh_keys import (
    CERTIFICATE_TYPE,
    MAX_CERTIFICATE_LINE,
    MAX_PUBLIC_KEY_LINE,
    SshKeyError,
    SshKeyRefusal,
    parse_certificate,
    parse_private_key,
)

# The type and nothing else: the certificate ends inside its first field.
var truncated = String()
try:
    _ = parse_certificate(String(CERTIFICATE_TYPE, " AAAAIHNzaC1lZDI1NTE5LWNlcnQtdjAx"))
except e:
    var kept: SshKeyError = e.copy()
    assert_true(kept.refusal == SshKeyRefusal.TRUNCATED)
    truncated = String(kept)
assert_equal(truncated, "the certificate ends inside a field")

var refusal = String()
try:
    _ = parse_private_key("ssh-ed25519 AAAA")
except failed:
    refusal = String(failed.refusal, ": ", failed)
assert_equal(refusal, "BAD_PRIVATE_KEY: a private key file with text outside its BEGIN and END lines")
assert_true(MAX_PUBLIC_KEY_LINE < MAX_CERTIFICATE_LINE)
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/ssh_keys`, version 0.1.0 (`mopm.toml`). The library is `src/ssh_keys/`, its tests are `tests/`. It depends on crypto and encoding, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.crypto >=0.1,<0.2` and `mojo-komira-ai.encoding >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `ssh_keys` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/ssh_keys:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.ssh_keys-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:ssh_keys` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
