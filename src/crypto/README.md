# crypto

Cryptographic primitives for Mojo. The heavy algorithms call AWS-LC's
`libcrypto`, and Argon2id calls libsodium's Argon2; the traits, the hex codec
and the DER / X.509 layer are Mojo.
Byte inputs are `Span[UInt8, _]`; fixed-size outputs are `Array[UInt8, N]`.

- Hashes: `sha256`, `Sha256` / `Sha384` / `Sha512` (the streaming `Hash`
  trait), `blake2b_256`, and the streaming `Sha1` plus one-shot `sha1` (kept for
  checksums a protocol demands; `Sha1` is not a `Hash` conformer).
  The streaming `Md5` is kept for the same reason (S3's Content-MD5 and
  single-part ETag) and is not a `Hash` conformer either.
- MACs and KDFs: `hmac_sha256`, the generic `Hmac[H]`, `Hkdf[H]` (extract,
  expand, the TLS 1.3 `hkdf_expand_label`), `pbkdf2_hmac_sha256`.
- Password hashing: `argon2id` (RFC 9106, version 0x13), every input of the
  RFC (a secret key and associated data too, either may be empty) and any
  number of lanes, computed one after another on the calling thread. A
  refused input raises naming libsodium's `ARGON2_*` code: a salt under 8
  bytes, a tag under 16, no pass, no lane, under 8 KiB a lane. The call
  allocates the memory it is given and wipes it before it returns, so the
  caller bounds it. The stored PHC string is `password`'s.
- AEADs: `AesGcm128`, `AesGcm256`, `ChaCha20Poly1305`, sealing and opening
  in place (`[plaintext][16-byte tag]`); opening raises on a tag mismatch.
- Key agreement: `x25519`, `x25519_base_mult`, and a 4-way batched form;
  P-256 ECDH, `p256_ecdh`.
- Signatures: Ed25519 (sign, verify, public key from seed, generate), ECDSA
  P-256 and P-384, RSA-SHA256 PKCS#1 v1.5 sign and verify (with a PEM
  `PRIVATE KEY` reader), RSA-PSS verify. RS256 JWS verification against a
  JWK Set is in `jose`.
- Randomness: `SystemEntropy` / `system_entropy` and a `ChaCha20Drbg`.
- Helpers: `hex_lower` / `hex_upper`, constant-time comparison
  (`constant_time_eq_32`, `constant_time_eq_n`), zeroizing a buffer.
- `crypto.cert`: X.509 parsing and chain validation against a root
  store. Three extensions are decoded for a caller that checks a
  certificate's shape: `x509_subject_alt_names` (DNS names, URIs, IP
  addresses), `x509_extended_key_usage` (the purposes, with
  `x509_oid_kp_server_auth` / `x509_oid_kp_client_auth`) and
  `x509_basic_constraints` (cA and pathLenConstraint); each is None when the
  certificate does not carry the extension.
- `crypto.cert` also issues certificates, over aws-lc's own X.509 code (no
  certificate encoding is written in Mojo): `P256PrivateKey` (generate; read
  and write PKCS#8 DER, PKCS#8 PEM `PRIVATE KEY` and SEC1 PEM
  `EC PRIVATE KEY`; the public key as a SubjectPublicKeyInfo; and
  `matches_certificate`, the check that a key is a certificate's), PKCS#10
  `csr_parse` (which checks the request's self-signature) and `csr_build`
  (deterministic: the RFC 6979 nonce), and `certificate_sign` /
  `certificate_self_sign` over a `CertificateTemplate` (serial, validity,
  one commonName, URI, DNS and IP-address subjectAltNames,
  basicConstraints, keyUsage, extKeyUsage). `match_hostname` tells whether a
  certificate names the host or IP address a client dialled (RFC 6125). A
  refusal's message starts with its kind: `NotDer`, `NotP256`,
  `BadSignature`, `KeyMismatch` or `BadField`, and `LibraryFailure` when
  aws-lc fails in a step no input makes fail.

It is not a TLS stack (the record layer and handshake are in
`http_core`). Base64 and base32 are in `encoding`.

## Examples

Digests and MACs against published vectors (FIPS 180-2, RFC 4231 test case
2, RFC 7914 section 11):

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from crypto import constant_time_eq_32, hex_lower, hex_lower_array_32
from crypto import hmac_sha256, pbkdf2_hmac_sha256, sha256, sha256_string


def main() raises:
    assert_equal(
        hex_lower_array_32(sha256_string("abc")),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    )
    assert_true(constant_time_eq_32(sha256("abc".as_bytes()), sha256_string("abc")))
    assert_false(constant_time_eq_32(sha256_string("abc"), sha256_string("abd")))

    var mac = hmac_sha256("Jefe".as_bytes(), "what do ya want for nothing?".as_bytes())
    assert_equal(
        hex_lower_array_32(mac),
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    )

    var dk = pbkdf2_hmac_sha256("password".as_bytes(), "salt".as_bytes(), 1, 32)
    assert_equal(
        hex_lower(Span(dk)),
        "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
    )
```

A streaming MD5 (RFC 1321, appendix A.5): the digest does not depend on how
the bytes are cut into updates.

```mojo module
from std.testing import assert_equal
from crypto import Md5, hex_lower


def main() raises:
    var h = Md5()
    h.update("message ".as_bytes())
    h.update("digest".as_bytes())
    var digest = Array[UInt8, 16](fill=0)
    h.finalize_into(digest)
    assert_equal(hex_lower(Span(digest)), "f96b697d7cb7938d525a2f31aaf161d0")
```

Ed25519 (RFC 8032 section 7.1, test 1) and X25519 key agreement (RFC 7748
section 6.1):

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from crypto import ed25519_pubkey_from_seed, ed25519_sign, ed25519_verify
from crypto import hex_lower, hex_lower_array_32, x25519, x25519_base_mult
from encoding import hex_decode


def main() raises:
    var seed = hex_decode("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
    var pubkey = ed25519_pubkey_from_seed(Span(seed))
    assert_equal(
        hex_lower_array_32(pubkey),
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
    )
    var empty = List[UInt8]()
    var sig = ed25519_sign(Span(seed), Span(empty))
    assert_equal(
        hex_lower(Span[UInt8, origin_of(sig)](sig)),
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
    )
    assert_true(ed25519_verify(
        Span[UInt8, origin_of(pubkey)](pubkey), Span(empty), Span[UInt8, origin_of(sig)](sig)
    ))
    assert_false(ed25519_verify(
        Span[UInt8, origin_of(pubkey)](pubkey), "x".as_bytes(), Span[UInt8, origin_of(sig)](sig)
    ))

    var alice = hex_decode("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    var bob = hex_decode("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
    var alice_pub = x25519_base_mult(Span(alice))
    var bob_pub = x25519_base_mult(Span(bob))
    assert_equal(
        hex_lower_array_32(alice_pub),
        "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
    )
    var shared = x25519(Span(alice), Span[UInt8, origin_of(bob_pub)](bob_pub))
    assert_equal(hex_lower_array_32(shared), hex_lower_array_32(x25519(Span(bob), Span[UInt8, origin_of(alice_pub)](alice_pub))))
    assert_equal(
        hex_lower_array_32(shared),
        "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742",
    )
```

Sealing and opening with ChaCha20-Poly1305: the buffer holds the plaintext
followed by room for the 16-byte tag, and a changed byte fails to open:

```mojo module
from std.testing import assert_equal, assert_raises, assert_true
from crypto import ChaCha20Poly1305


def main() raises:
    var key = Array[UInt8, 32](fill=7)
    var nonce = Array[UInt8, 12](fill=1)
    var aad = "header".as_bytes()
    var cipher = ChaCha20Poly1305(key)

    var message = "attack at dawn".as_bytes()
    var buf = List[UInt8]()
    for i in range(len(message)):
        buf.append(message[i])
    for _ in range(16):
        buf.append(0)  # room for the tag
    cipher.seal_in_place(nonce, aad, Span(buf))
    assert_true(buf[0] != UInt8(ord("a")))  # encrypted in place

    var copy = buf.copy()
    cipher.open_in_place(nonce, aad, Span(buf))
    for i in range(len(message)):
        assert_equal(buf[i], message[i])  # the plaintext is back

    copy[3] ^= 1
    with assert_raises():
        cipher.open_in_place(nonce, aad, Span(copy))
```

Argon2id against RFC 9106 section 5.3 (3 passes over 32 KiB in 4 lanes, with
a secret key and associated data), and a salt libsodium refuses:

```mojo module
from std.testing import assert_equal, assert_raises
from crypto import argon2id, hex_lower
from encoding import hex_decode


def main() raises:
    var password = hex_decode("0101010101010101010101010101010101010101010101010101010101010101")
    var salt = hex_decode("02020202020202020202020202020202")
    var secret = hex_decode("0303030303030303")
    var ad = hex_decode("040404040404040404040404")
    var tag = argon2id(
        Span(password),
        Span(salt),
        iterations=3,
        memory_kib=32,
        parallelism=4,
        tag_bytes=32,
        secret=Span(secret),
        associated_data=Span(ad),
    )
    assert_equal(
        hex_lower(Span(tag)),
        "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659",
    )

    var short_salt = hex_decode("02020202020202")
    with assert_raises(contains="ARGON2 error -6"):
        _ = argon2id(
            Span(password),
            Span(short_salt),
            iterations=3,
            memory_kib=32,
            parallelism=4,
            tag_bytes=32,
            secret=Span(secret),
            associated_data=Span(ad),
        )
```

The three X.509 decoders on the roots `mozilla_root_store` ships: each root
is a CA certificate, so `x509_basic_constraints` gives cA with no
pathLenConstraint, and a root carries neither a subjectAltName nor an
extKeyUsage, so the other two decoders give None. `mozilla_root_ders` gives
the same roots as DER, in the same order, for a TLS library's trust store:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from crypto.cert import mozilla_root_ders, mozilla_root_store
from crypto.cert import x509_basic_constraints
from crypto.cert import x509_extended_key_usage, x509_subject_alt_names


def main() raises:
    var roots = mozilla_root_store()
    assert_true(len(roots) > 0)
    assert_equal(len(mozilla_root_ders()), len(roots))
    for i in range(len(roots)):
        var constraints = x509_basic_constraints(roots[i]).value().copy()
        assert_true(constraints.ca)
        assert_false(Bool(constraints.path_len))
        assert_false(Bool(x509_subject_alt_names(roots[i])))
        assert_false(Bool(x509_extended_key_usage(roots[i])))
```

A server's certificate carries the two extensions a root does not. The
decoders read `cert.extensions`, where each value is the extension's DER, so
here a parsed root is given the values a server certificate holds: its names
come back as `SubjectAltNames` and its purposes as `ExtendedKeyUsage`. An
extension that appears twice, or an extKeyUsage with no purpose, is refused:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from crypto.cert import Extension, mozilla_root_store
from crypto.cert import x509_extended_key_usage, x509_oid_kp_client_auth
from crypto.cert import x509_oid_kp_server_auth, x509_subject_alt_names


def main() raises:
    # subjectAltName (2.5.29.17): SEQUENCE { dNSName "a.example", iPAddress 192.0.2.7 }
    var san_oid: List[UInt32] = [2, 5, 29, 17]
    var san: List[UInt8] = [0x30, 0x11, 0x82, 0x09]
    for b in "a.example".as_bytes():
        san.append(b)
    var address: List[UInt8] = [0x87, 0x04, 192, 0, 2, 7]
    for i in range(len(address)):
        san.append(address[i])
    # extKeyUsage (2.5.29.37): SEQUENCE { id-kp-serverAuth (1.3.6.1.5.5.7.3.1) }
    var eku_oid: List[UInt32] = [2, 5, 29, 37]
    var eku: List[UInt8] = [0x30, 0x0A, 0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]

    var roots = mozilla_root_store()
    var cert = roots[0].copy()
    cert.extensions.append(Extension(san_oid.copy(), False, san.copy()))
    cert.extensions.append(Extension(eku_oid.copy(), False, eku^))

    var names = x509_subject_alt_names(cert).value().copy()
    assert_equal(len(names.dns_names), 1)
    assert_equal(names.dns_names[0], "a.example")
    assert_equal(len(names.uris), 0)
    assert_equal(len(names.ip_addresses), 1)
    assert_equal(len(names.ip_addresses[0]), 4)
    assert_equal(names.ip_addresses[0][0], UInt8(192))
    assert_equal(names.ip_addresses[0][3], UInt8(7))
    assert_equal(names.other_names, 0)

    var usage = x509_extended_key_usage(cert).value().copy()
    assert_equal(len(usage.purposes), 1)
    assert_true(usage.has(x509_oid_kp_server_auth()))
    assert_false(usage.has(x509_oid_kp_client_auth()))

    cert.extensions.append(Extension(san_oid^, False, san^))
    with assert_raises(contains="subjectAltName: the extension appears more than once"):
        _ = x509_subject_alt_names(cert)

    var bare = roots[1].copy()
    var no_purpose: List[UInt8] = [0x30, 0x00]
    bare.extensions.append(Extension(eku_oid^, False, no_purpose^))
    with assert_raises(contains="extKeyUsage: no key purpose"):
        _ = x509_extended_key_usage(bare)
```

A CA, a host's request, and the host's certificate issued from it. The
request's self-signature is checked as it is parsed; the certificate carries
the request's key, and a key that is not the CA's is refused as the issuer
key:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from crypto.cert import (
    CertificateTemplate,
    KeyUsage,
    P256PrivateKey,
    certificate_self_sign,
    certificate_sign,
    csr_build,
    csr_parse,
    x509_parse_certificate,
    x509_subject_alt_names,
)


def main() raises:
    var ca_key = P256PrivateKey.generate()
    var ca = CertificateTemplate(1, 1796083200, 2427235200, "Example CA")
    ca.is_ca = True
    ca.path_len = 0
    ca.key_usage = KeyUsage(False, True, True)  # keyCertSign, cRLSign
    var ca_cert = certificate_self_sign(ca, ca_key)

    # The forms of a key: PKCS#8 DER and PEM, SEC1 PEM, and its public key.
    var host_key = P256PrivateKey.from_pem(P256PrivateKey.generate().sec1_pem())
    var pkcs8 = host_key.pkcs8_der()
    var again = P256PrivateKey.from_pkcs8_der(Span(pkcs8))
    assert_equal(again.pkcs8_pem(), host_key.pkcs8_pem())
    assert_true(again.pkcs8_pem().startswith("-----BEGIN PRIVATE KEY-----"))
    var spki = host_key.public_key_der()
    assert_equal(len(spki), 91)  # a P-256 SubjectPublicKeyInfo, uncompressed point

    var request = csr_parse(Span(csr_build(host_key, "host:pending")))
    assert_equal(request.subject_common_name.value(), "host:pending")
    assert_equal(len(request.public_key_der), len(spki))
    for i in range(len(spki)):
        assert_equal(request.public_key_der[i], spki[i])  # the request carries the key

    var host = CertificateTemplate(2, 1796083200, 1796688000, "host:h-1")
    host.uri_names.append("urn:example:host-role:host")
    host.dns_names.append("h-1")
    host.key_usage = KeyUsage(True, False, False)  # digitalSignature
    host.client_auth = True
    var cert = certificate_sign(host, Span(request.public_key_der), ca_key, Span(ca_cert))

    assert_true(host_key.matches_certificate(Span(cert)))
    assert_false(ca_key.matches_certificate(Span(cert)))
    var names = x509_subject_alt_names(x509_parse_certificate(Span(cert))).value().copy()
    assert_equal(names.dns_names[0], "h-1")

    var refused = String()
    try:
        _ = certificate_sign(host, Span(request.public_key_der), host_key, Span(ca_cert))
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "KeyMismatch: certificate_sign: the issuer key is not the key of the issuer certificate",
    )
```

A server that clients dial by address: `ip_addresses` holds each address in
network byte order, 4 bytes for IPv4 and 16 for IPv6, written after the URI
and DNS names. `match_hostname` takes the address as the client dialled it,
and an address of any other length is refused before anything is signed:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from crypto.cert import (
    CertificateTemplate,
    KeyUsage,
    P256PrivateKey,
    certificate_self_sign,
    certificate_sign,
    match_hostname,
    x509_parse_certificate,
    x509_subject_alt_names,
)


def main() raises:
    var ca_key = P256PrivateKey.generate()
    var ca = CertificateTemplate(1, 1796083200, 2427235200, "Example CA")
    ca.is_ca = True
    ca.key_usage = KeyUsage(False, True, True)  # keyCertSign, cRLSign
    var ca_cert = certificate_self_sign(ca, ca_key)

    var server = CertificateTemplate(2, 1796083200, 1796688000, "coordinator")
    server.dns_names.append("coordinator.example")
    var v4: List[UInt8] = [192, 0, 2, 7]  # 192.0.2.7
    server.ip_addresses.append(v4^)
    var v6: List[UInt8] = [0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7]
    server.ip_addresses.append(v6^)  # 2001:db8::7
    server.key_usage = KeyUsage(True, False, False)  # digitalSignature
    server.server_auth = True
    var spki = P256PrivateKey.generate().public_key_der()
    var cert = x509_parse_certificate(
        Span(certificate_sign(server, Span(spki), ca_key, Span(ca_cert)))
    )

    var names = x509_subject_alt_names(cert).value().copy()
    assert_equal(names.dns_names[0], "coordinator.example")
    assert_equal(len(names.ip_addresses), 2)
    assert_equal(len(names.ip_addresses[1]), 16)
    assert_true(match_hostname(cert, "192.0.2.7"))
    assert_true(match_hostname(cert, "2001:db8::7"))
    assert_false(match_hostname(cert, "192.0.2.8"))

    var five: List[UInt8] = [192, 0, 2, 7, 0]
    server.ip_addresses.append(five^)
    var refused = String()
    try:
        _ = certificate_sign(server, Span(spki), ca_key, Span(ca_cert))
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "BadField: certificate_sign: an IP address is 5 bytes, not 4 (IPv4) or 16 (IPv6)",
    )
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `crypto`, version 0.1.0
(`mopm.toml`). The library is `src/crypto/` (the Mojo files), its tests are `tests/`. It depends on two
packages, sibling directories (`[dependencies]` of `mopm.toml`): `awslc` and `encoding`, each as
`{ path = "../<name>", version = "0.1" }`. `awslc` is aws-lc as a static archive (`libawslc.a`, every symbol
renamed `komira_awslc_X`) and a program that links this package links that archive once, however many packages
depend on it (`uuid` is one, and `tests/test_awslc_one_copy.mojo` builds a program from both).
`uuid` is a dev-dependency of the tests only.

The C this package owns is the wrapper over aws-lc's SHA-256 block functions, `native/komira_crypto_sha256_hw.c`,
`[native.komira_crypto_sha256_hw]` of `mopm.toml`: `mojo_package` compiles it into
`libkomira_crypto_sha256_hw.a`, links it, and the archive of `awslc`, into the tests of this package and of
every package that depends on it, and packs the wrapper into the package under `lib/`.

Argon2id is libsodium 1.0.20's Argon2 (ISC; its Argon2 and BLAKE2b files are CC0), `[native.komira_sodium]` of
`mopm.toml` (`provided = true`): BUCK's `native_library` `:sodium_native` builds `libkomira_sodium.a` from the
release archive, pinned by url, sha256 and size, staging only the files it compiles (Argon2 with the portable
block function, its BLAKE2b, `sodium/utils.c` and `sodium/codecs.c`) and the archive's `LICENSE`, with every
global symbol renamed `komira_sodium_X`. The archive also holds `native/komira_crypto_argon2id.c`, the entry the
Mojo calls (over libsodium's `argon2_ctx`, which takes a secret key, associated data and any number of lanes) and
the two libsodium functions the vendored files name from parts that are not vendored. `mojo_package(natives = ...)`
links it into the tests of this package and of every package that depends on it, and packs it under `lib/`.
The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies, the native library, where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies, as `mopm lock` writes them (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the siblings; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a
test, the C file or a manifest of this package or of a sibling, run `buildrules mojo sync`, commit what it writes,
and build `komira//src/crypto:lib` on the farm.

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.crypto-0.1.0-mojo1.1.0_0.conda`): the `.mojoc`,
`lib/libkomira_crypto_sha256_hw.a` and `lib/libkomira_sodium.a`, with `awslc` and `encoding` as dependencies. `:crypto` is
`:lib` as komira's Mojo rules take it (`mojo_adopted_library`): a package that lists it in `deps` links the same
archives. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`. The shared
library `libkomira_crypto_native.so.1` (`:komira_crypto_native`) is the release set's older packaging of the
same C, of libsodium's Argon2 and of aws-lc.
