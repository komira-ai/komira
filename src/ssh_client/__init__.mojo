# =============================================================================
# ssh_client — a minimal SSH client transport that opens a shell on a host.
# =============================================================================
#
#   * `SshClient(software, pins, login, columns, rows, random)`: one
#     connection, over bytes the caller carries: `receive` takes what the
#     server sent, `outgoing` gives what to write. It speaks one key exchange
#     (`curve25519-sha256`), one cipher (AES-256-GCM), `ssh-ed25519` host
#     keys checked against `pins` (`SHA256:` fingerprints) before any
#     credential, no compression; it logs in with the login's Ed25519
#     certificate, and opens one session channel with a pty and a shell.
#     `is_open`, `send`, `output`, `resize`, `shell_ended` and `close` then
#     carry the terminal (client.mojo).
#   * `ShellLogin(user, seed, certificate)`: the user, the seed of the
#     user's Ed25519 key and an `ssh_keys` user certificate of that key
#     (login.mojo).
#   * `ClientRandom(cookie, ephemeral_secret)` or `ClientRandom.draw()`: the
#     random bytes of one connection (login.mojo).
#   * `SshClientError`, `SshClientRefusal`: every refusal, with a message that
#     holds no byte the server sent and none of the login (error.mojo).
#
# No cryptography is written here: X25519, SHA-256, AES-256-GCM and Ed25519
# are `crypto`'s, over aws-lc; the certificate and the `SHA256:` fingerprint
# are `ssh_keys`'. The package does no I/O and reads no clock.
#
# Deps: `crypto`, `ssh_keys`, and the rest of the closure: `awslc`,
# `encoding`.
# =============================================================================

from ssh_client.client import MAX_DATA, MAX_PENDING, TERM, WINDOW, SshClient
from ssh_client.error import SshClientError, SshClientRefusal
from ssh_client.kex import CIPHER, HOST_KEY_TYPE, KEY_EXCHANGE
from ssh_client.login import MAX_USER, ClientRandom, ShellLogin
from ssh_client.packet import MAX_PACKET
