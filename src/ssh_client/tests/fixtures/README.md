# The fixtures of `ssh_client`'s tests

The keys are test keys, made for these fixtures only, and the sessions were captured from OpenSSH's
sshd, conda-forge's build of OpenSSH 10.6p2 for linux-64 (the package //third_party/openssh pins).

## Keys

```sh
ssh-keygen -q -t ed25519 -N '' -C 'ssh-client-fixture-ca' -f ca
ssh-keygen -q -t ed25519 -N '' -C 'ssh-client-fixture-host' -f host
ssh-keygen -q -s ca -I operator-1 -n operator -z 1 -V always:forever -O clear -O permit-pty user.pub
```

`user.pub` is the `ssh-ed25519` public key of the seed of 32 bytes of 0x5A (the tests hold the seed;
there is no private key file of it): `ssh-ed25519
AAAAC3NzaC1lZDI1NTE5AAAAIA11UHVOCACl0jfu9YJgNXZrmz5aFYaKlAqyiZWHiOOw`.

| File | What it is |
|---|---|
| `ca_ed25519.pub` | the CA's public key line, `ca.pub`: `SHA256:ow+XKD+WZGnBhkNB4bLw7ZD4YvjMsW4eYfOShmcfo9o` |
| `host_ed25519` | the host's private key file, `host`, the sshd host key of the captures and of the integration test |
| `host_ed25519.pub` | the host's public key line, `host.pub`: `SHA256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY`, the tests' pin |
| `user_cert.b64` | the user certificate `ssh-keygen -s ca` wrote (`user-cert.pub`): its second field, the base64 of the certificate, for the principal `operator`, valid always, with `permit-pty` only |

Only the certificate's base64 is kept: its type, `ssh-ed25519-cert-v01` at `openssh.com`, is also the
first field inside it, and the repository's public-boundary lint reads that name, written whole, as an
e-mail address. The tests put the line back together.

## Sessions

Each session ran `sshd -i -e -f <config>` (one connection over standard input and output) as an
unprivileged user named `operator`, whose shell is `/bin/sh`, and a client that writes what this
package writes, with:

- the software name `komira_ssh_client_test`, a pty of 80 by 24;
- the KEXINIT cookie 0x00, 0x01, ... 0x0f, the X25519 ephemeral secret 32 bytes of 0x77;
- the login `operator` with the seed of 32 bytes of 0x5A and the certificate above.

The configuration every session shares (paths are of the capture's scratch directory):

```
HostKey host
TrustedUserCAKeys ca.pub
AuthorizedPrincipalsFile principals        # the one line `operator`
AuthorizedKeysFile none
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
PidFile none
PrintMotd no
PrintLastLog no
LogLevel DEBUG1
SshdSessionPath libexec/sshd-session
SshdAuthPath libexec/sshd-auth
```

| File | The line put before it | What happened |
|---|---|---|
| `session.txt` | none | the key exchange, the login, the pty and the shell (its prompt `$ `); the client sent `exit` and a line end; the shell echoed it and ended, sshd sent the exit status, end of file and a close; the client answered the close and sent a disconnect |
| `auth_refused.txt` | `TrustedUserCAKeys other_ca.pub`, a CA that did not sign the certificate | sshd answered the login with a failure |
| `pty_refused.txt` | `PermitTTY no` | sshd answered the pty request with a failure |
| `no_curve25519.txt` | `KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,ecdh-sha2-nistp256` | sshd's KEXINIT offers no curve25519-sha256 |
| `no_aes256_gcm.txt` | `Ciphers` with chacha20-poly1305 and aes128-gcm (each at `openssh.com`) and aes256-ctr | sshd's KEXINIT offers no aes256-gcm |
| `no_ed25519_host_key.txt` | `HostKeyAlgorithms ecdsa-sha2-nistp256` and an ECDSA `HostKey` | sshd's KEXINIT offers no ssh-ed25519 host key |

sshd uses the first `TrustedUserCAKeys` line it reads, so the line put first replaces the shared one.

A transcript is one step per line, in the order the steps happened: `client <hex>`, first, is every byte
the client wrote over the whole session; then `server <hex>` is bytes sshd wrote, as one read gave them;
`input <hex>` is the operator's input given to the client (`657869740a`, `exit` and a line end); and
`close` is the client's disconnect. The tests replay the server's bytes and the input in that order and
check that the client writes the `client` bytes exactly. The refused KEXINITs hold the client's
identification and KEXINIT and the server's identification and KEXINIT only. The decrypted session holds
the fixture names and keys above, the prompt, `exit`, and sshd's debug messages naming the certificate's
options; nothing of the host it ran on.
