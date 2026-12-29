# ssh_client

A minimal SSH client transport that opens a shell on a host. It speaks one key exchange
(`curve25519-sha256`), one cipher (AES-256-GCM, as OpenSSH offers it), one host key type and one user
key type (`ssh-ed25519`, the user's key carried in an Ed25519 user certificate) and no compression. A
server that offers none of these is refused by name. The host key is checked against pinned `SHA256:`
fingerprints before any credential is sent; the certificate then logs in as the user, and the client opens
one session channel and asks for a pty and a shell.

The package writes encoding and protocol only. X25519, SHA-256, AES-256-GCM and Ed25519 are `crypto`'s,
which calls aws-lc; the certificate and the fingerprint are `ssh_keys`'. It does no I/O and reads no clock:
the caller carries the bytes both ways, over a socket, a tunnel or a captured session, and gives the
random bytes.

- `SshClient(software, pins, login, columns, rows, random)` is one connection. It identifies as
  `SSH-2.0-<software>`, trusts a host whose key's fingerprint is one of `pins`, logs in with `login` and
  asks for a pty of `columns` by `rows`. Its identification and KEXINIT are ready at once.
  - `outgoing()` takes the bytes to write to the server; `receive(bytes)` takes bytes the server sent, in
    any pieces.
  - `is_open()` says the shell is open. Then `send(data)` sends input and says how many bytes it took
    (as many as the host's window and `MAX_PENDING` allow; none before the shell is open), `output()`
    takes what the shell wrote (standard output and standard error), `resize(columns, rows)` tells the
    host the terminal's new size, and `shell_ended()` says the host sent end of file or closed the
    channel.
  - `close()` sends a disconnect.
- `ShellLogin(user, seed, certificate)` is the login: the user, the 32-byte seed of the user's Ed25519 key
  and an `ssh_keys` user certificate of that key. The seed is zeroed when the login is dropped.
- `ClientRandom(cookie, ephemeral_secret)` is the random bytes of one connection; `ClientRandom.draw()`
  takes them from `crypto`'s system random source.
- Every refusal raises `SshClientError`: `refusal` is an `SshClientRefusal` and the error writes a fixed
  message that holds no byte the server sent and none of the login. The refusals are `BAD_CONFIG`,
  `BAD_IDENTIFICATION`, `NO_KEY_EXCHANGE`, `NO_HOST_KEY_TYPE`, `NO_CIPHER`, `NO_COMPRESSION_NONE`,
  `HOST_KEY_NOT_PINNED`, `BAD_HOST_SIGNATURE`, `BAD_KEY_EXCHANGE`, `BAD_PACKET`, `BAD_TAG`,
  `AUTH_REFUSED`, `SHELL_REFUSED`, `REKEY`, `DISCONNECTED` and `CLOSED`. A refusal stops the client;
  once stopped it takes nothing more (`CLOSED`).
- `KEY_EXCHANGE`, `HOST_KEY_TYPE` and `CIPHER` are the names it offers; `TERM` (`xterm-256color`) is the
  terminal type of the pty.

Bounds: a server packet is at most `MAX_PACKET` bytes, one channel data message at most `MAX_DATA`; the
shell's output the client holds is at most `WINDOW` bytes, the window it grants, which it gives back once
half has been taken; `send` takes no input that would leave more than `MAX_PENDING` bytes to write out,
the packets' framing counted, however small the host's packet size.

What it does not do: other key exchanges, ciphers, MACs or key types; compression; a second key exchange
(a server that starts one is refused with `REKEY`; OpenSSH starts one only after far more data than a
terminal session moves); password or keyboard-interactive logins; more than one channel; port forwarding.

## Examples

A client for a host pinned by its fingerprint, logging in as `operator` with a certificate an operator's
CA signed. Before the server speaks, it has its identification and its KEXINIT to send, and nothing it
sends is taken as input:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from ssh_keys import (
    CertOption,
    CertificateKind,
    CertificateSpec,
    Ed25519PrivateKey,
    sign_certificate,
)
from ssh_client import ClientRandom, ShellLogin, SshClient

# The operator's key and the CA's, from their seeds; real seeds come from a key generator.
var seed = Array[UInt8, 32](fill=UInt8(0x5A))
var ca = Ed25519PrivateKey(Array[UInt8, 32](fill=UInt8(7)))
var principals = List[String]()
principals.append("operator")
var extensions = List[CertOption]()
extensions.append(CertOption("permit-pty"))
var spec = CertificateSpec(
    CertificateKind.USER, 1, "operator-1", principals^, 0, 0xFFFFFFFFFFFFFFFF,
    List[CertOption](), extensions^,
)
var nonce = List[UInt8](length=32, fill=UInt8(3))
var certificate = sign_certificate(ca, Ed25519PrivateKey(seed).public_key(), spec, Span(nonce))

var pins = List[String]()
pins.append("SHA256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY")
var client = SshClient(
    "komira", pins^, ShellLogin("operator", seed, certificate), 80, 24, ClientRandom.draw()
)
var first = client.outgoing()
assert_equal(String(unsafe_from_utf8=Span(first)[0:16]), "SSH-2.0-komira\r\n")
assert_false(client.is_open())
var input = List[UInt8](length=4, fill=UInt8(0x61))
assert_equal(client.send(Span(input)), 0)
```

A host whose key is not pinned is refused before the client sends anything past its key exchange value;
the refusal names itself and the client takes nothing more:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from ssh_client import SshClientError, SshClientRefusal

var error = SshClientError(
    SshClientRefusal.HOST_KEY_NOT_PINNED, "the host's key is not one of the pinned keys"
)
assert_equal(String(error.refusal), "HOST_KEY_NOT_PINNED")
assert_equal(String(error), "the host's key is not one of the pinned keys")
```
