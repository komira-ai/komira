# The fixtures of `ssh_keys`' tests

Every file here was written by OpenSSH's `ssh-keygen` (OpenSSH 10.0), with the commands below, run in an empty
scratch directory. The keys are test keys: they sign nothing but these fixtures.

```sh
ssh-keygen -q -t ed25519 -N '' -C 'ssh-keys-fixture-ca' -f ca
ssh-keygen -q -t ed25519 -N '' -C 'ssh-keys-fixture-user' -f user
ssh-keygen -q -t ed25519 -N '' -C 'ssh-keys-fixture-host' -f host
ssh-keygen -q -s ca -I 'operator-1 for host-0001' -n 'hk-host-0001,maintenance' -z 42 \
    -V '20270101000000Z:20270101080000Z' -O clear -O permit-pty user.pub
ssh-keygen -q -s ca -h -I 'host-0001' -n 'host-0001.example.org' -z 7 \
    -V '20270101000000Z:20280101000000Z' host.pub
```

| File | What it is |
|---|---|
| `ca_ed25519` | the CA's private key file, `ca` above: unencrypted `openssh-key-v1` |
| `ca_ed25519.pub` | the CA's public key line, `ca.pub` |
| `host_cert.b64` | the host certificate `ssh-keygen -s ca -h` wrote (`host-cert.pub`): its second field, the base64 of the certificate |
| `host_ed25519.pub` | the host's public key line, `host.pub` |
| `user_cert.b64` | the user certificate `ssh-keygen -s ca` wrote (`user-cert.pub`): its second field, the base64 of the certificate |
| `user_ed25519.pub` | the user's public key line, `user.pub` |

A certificate file holds the line `<type> <base64> <comment>`. Only the base64 is kept: the type,
`ssh-ed25519-cert-v01` at `openssh.com`, is also the first field inside the certificate, and the
repository's public-boundary lint reads that name, written whole, as an e-mail address. The tests
put the line back together.

The fingerprints `ssh-keygen -l` printed for the keys:

| Key | Fingerprint |
|---|---|
| `ca_ed25519.pub` | `SHA256:gIUYduY7pIGAWzxHD1u+WESHnGCP80xHeTo7QH2/W6Y` |
| `host_ed25519.pub` | `SHA256:hx/5yBFfjz9vwZGpmeADLN+SOy9xj+/aHgZUOeCpYnA` |
| `user_ed25519.pub` | `SHA256:aPYHzj7M6KnV3vjFkExun3T2LSntZAtccmx2Rq86xJI` |

What `ssh-keygen -L` printed for the certificates, besides those fingerprints: the user certificate
has serial 42, key id `operator-1 for host-0001`, the principals `hk-host-0001` and `maintenance`,
validity 1798761600 to 1798790400 (seconds since the epoch, eight hours), no critical option and the
one extension `permit-pty`. The host certificate has serial 7, key id `host-0001`, the principal
`host-0001.example.org`, validity 1798761600 to 1830297600, and no option. The nonces `ssh-keygen`
drew are in the tests (`USER_NONCE`, `HOST_NONCE`): the certificate the package signs equals
`ssh-keygen`'s only for the same nonce.
