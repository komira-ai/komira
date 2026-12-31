# identity_token

Five-minute ES256 identity tokens. A token says who is calling and nothing
about what the caller may do: permissions are checked live on each call, so
a revoked principal keeps proving who it is for at most 300 s and can do
nothing in that time. Signing and verification are `jose`'s.

## The claim

`IdentityClaim.for_user(issuer=, subject=, org=, audience=, iat=)`,
`IdentityClaim.for_service(...)` and `IdentityClaim.for_agent(...)` build
the claims, exactly these seven, in this order: `iss`, `sub`, `sub_kind`
(`user`, `service` or `agent`), `aud`, `org`, `iat`, `exp`. An agent is its
own principal: its `sub` is the agent's id, never the person who started
it, and its claim is a person's in every member but `sub_kind`. `sub`,
`aud` and `org` are `Uuid`s, written hyphenated and lower case; `iat` and
`exp` are seconds since the epoch.

- `exp = iat + 300` is computed inside the three constructors; none takes a
  lifetime.
- The units guard: an `iat` of 0 or less, or of `100000000000` or more, is
  refused. A time in microseconds would otherwise give an `exp` far in the
  future, a token no expiry check refuses.
- There is no constructor that takes the kind as a value: a mint names the
  kind it mints in the call.
- The issuer must be non-empty and hold no control character.

`payload_json()` is the claims object, the same bytes for the same claim.

## Keys, mint and rotation

- `identity_signer(d)` is an ES256 `JwsSigner` from the 32-byte P-256
  scalar whose `kid` is the EC key id `base64url(SHA-256(x || y))` of its
  public key (jose's `KidForm.ec_xy_sha256()`).
- `identity_keyring(publish_lead_s=, now=)` is jose's `Keyring` for ES256
  with a longest token lifetime of 300 s. The publish lead is at least
  300 s, the time a verifier may cache the key set. The keyring enforces the
  rotation: `rotate` stages the next key, `render_jwks` publishes it beside
  the signing key, `promote` lets it sign only after the publish lead, and
  `retire` removes the old key only 360 s (the lifetime plus jose's fixed
  60 s retirement margin) after it stopped signing. The key set holds public
  members only.
- `mint_identity_token(keyring, claim, now)` signs the claim with the
  header `{"alg":"ES256","kid":...,"typ":"JWT"}`. It refuses a keyring of
  another algorithm, and the keyring refuses a claim whose `exp` is more
  than 300 s after `now`.

## Verification

`IdentityTokenVerifier(keys, issuer=, audience=)` takes the published key
set (a `jwks.JwkSet`). `verify(token, now)` returns the `IdentityClaim` or
raises naming the first check that refused the token:

- before any key work, `alg` must be ES256 (`none` and `HS*` are refused by
  name), `typ` must be `JWT` and `kid` non-empty;
- the `kid` selects one key; an unknown `kid` is refused and the other keys
  are never tried;
- the signature must verify;
- `iss` and `aud` must equal the issuer and the audience exactly; a token is
  refused at `exp` (`exp <= now`, no leeway), when `iat` is after `now`, and
  when `exp - iat` is above 300 s;
- `sub` and `org` must be hyphenated lower-case UUIDs and `sub_kind`
  exactly `user`, `service` or `agent`.

The verified claim's `subject_kind()` is `SubjectKind.user()`,
`.service()` or `.agent()`. An app that keeps an operation for people
refuses any other kind from the claim alone, before it asks anything live;
the agent example below does that.

Other members of the payload are ignored. jose's refusals raise
`JoseError: <fixed text>`, this package's `IdentityTokenError: <fixed
text>`; no text carries any byte of the token.

http_auth's ES256 trust anchor (`TrustAnchor.es256`) verifies these tokens
too: `typ` `JWT`, at most 300 s, leeway 0.

## The refreshing source

`RefreshingIdentityTokenSource(d, issuer=, subject=, org=, audience=)` is
the caller side for an app that calls another app: it signs `service`
tokens with the app's own key, for one audience fixed at construction.
`token_at(now)` serves the cached token while `now + 60 < exp` and
`now >= iat`, and otherwise mints a new one. A refresh that fails raises and
drops the cache: it never serves the old token. `mint_count()` and
`cached_expiry()` say what the cache did.

## Example

A person's token minted by a keyring and verified against the key set it
publishes; 300 s after it was issued it is refused.

```mojo module
from std.testing import assert_equal, assert_true
from identity_token import (
    IdentityClaim,
    IdentityTokenVerifier,
    SubjectKind,
    identity_keyring,
    identity_signer,
    mint_identity_token,
)
from jwks import parse_jwk_set
from secret_store import SecretValue
from uuid.uuid import from_hyphenated


def main() raises:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(0x40)
    var now: Int64 = 1800000000
    var ring = identity_keyring(publish_lead_s=300, now=now - 300)
    var signer = identity_signer(SecretValue(Span(d)))
    var kid = signer.kid()
    ring.rotate(signer^, now - 300)
    _ = ring.render_jwks(now - 300)
    ring.promote(kid, now)

    var person = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60a1")
    var org = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2")
    var app = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3")
    var claim = IdentityClaim.for_user(
        issuer="https://login.example.com",
        subject=person,
        org=org,
        audience=app,
        iat=now,
    )
    var token = mint_identity_token(ring, claim, now)

    var verifier = IdentityTokenVerifier(
        parse_jwk_set(ring.render_jwks(now)),
        issuer="https://login.example.com",
        audience=app,
    )
    var verified = verifier.verify(token, now + 299)
    assert_true(verified.subject() == person)
    assert_true(verified.subject_kind() == SubjectKind.user())

    var refused = String("")
    try:
        _ = verifier.verify(token, now + 300)
    except e:
        refused = String(e)
    assert_equal(refused, "JoseError: the token has expired")
```

An app that calls another app signs its own `service` tokens with a
refreshing source. The source reuses its token until 60 s before `exp`,
then mints the next one, and the callee verifies the token against the
caller's public key.

```mojo module
from std.testing import assert_equal, assert_true
from identity_token import (
    IdentityTokenVerifier,
    RefreshingIdentityTokenSource,
    SubjectKind,
    identity_signer,
)
from jwks import Jwk, parse_jwk_set, render_jwk_set
from secret_store import SecretValue
from uuid.uuid import from_hyphenated


def main() raises:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(0x41)
    var caller = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60d4")
    var org = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2")
    var callee = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3")
    var source = RefreshingIdentityTokenSource(
        SecretValue(Span(d)),
        issuer="https://caller.example.com",
        subject=caller,
        org=org,
        audience=callee,
    )
    assert_true(source.subject() == caller)
    assert_true(source.audience() == callee)

    var now: Int64 = 1800000000
    var first = source.token_at(now)
    assert_equal(source.cached_expiry().value(), now + 300)
    assert_equal(source.token_at(now + 239), first)
    assert_equal(source.mint_count(), 1)
    var second = source.token_at(now + 240)
    assert_true(second != first)
    assert_equal(source.mint_count(), 2)
    assert_equal(source.cached_expiry().value(), now + 540)

    var keys = List[Jwk]()
    keys.append(identity_signer(SecretValue(Span(d))).public_jwk())
    var verifier = IdentityTokenVerifier(
        parse_jwk_set(render_jwk_set(keys)),
        issuer="https://caller.example.com",
        audience=callee,
    )
    var claim = verifier.verify(second, now + 240)
    assert_true(claim.subject() == caller)
    assert_true(claim.subject_kind() == SubjectKind.service())
```

An agent's token is minted and verified like a person's. The verified claim
says it is an agent, so an app that keeps an operation for people refuses
it from the claim alone, before it asks anything live.

```mojo module
from std.testing import assert_equal, assert_true
from identity_token import (
    IdentityClaim,
    IdentityTokenVerifier,
    SubjectKind,
    identity_keyring,
    identity_signer,
    mint_identity_token,
)
from jwks import parse_jwk_set
from secret_store import SecretValue
from uuid.uuid import from_hyphenated


def main() raises:
    var d = List[UInt8](length=32, fill=UInt8(0))
    d[31] = UInt8(0x42)
    var now: Int64 = 1800000000
    var ring = identity_keyring(publish_lead_s=300, now=now - 300)
    var signer = identity_signer(SecretValue(Span(d)))
    var kid = signer.kid()
    ring.rotate(signer^, now - 300)
    _ = ring.render_jwks(now - 300)
    ring.promote(kid, now)

    var agent = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60e5")
    var org = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60b2")
    var app = from_hyphenated("0190ab1c-3d4e-7f80-8a1b-2c3d4e5f60c3")
    var token = mint_identity_token(
        ring,
        IdentityClaim.for_agent(
            issuer="https://login.example.com",
            subject=agent,
            org=org,
            audience=app,
            iat=now,
        ),
        now,
    )
    var verifier = IdentityTokenVerifier(
        parse_jwk_set(ring.render_jwks(now)),
        issuer="https://login.example.com",
        audience=app,
    )
    var caller = verifier.verify(token, now)
    assert_true(caller.subject() == agent)
    assert_true(caller.subject_kind() == SubjectKind.agent())

    # An approval is for people: anything but a user is refused here.
    var approval = String("allowed")
    if caller.subject_kind() != SubjectKind.user():
        approval = String("refused: approvals are for people")
    assert_equal(approval, "refused: approvals are for people")
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/identity_token`, version 0.1.0 (`mopm.toml`). The library is `src/identity_token/`, its tests are `tests/`. It depends on jose, json, jwks, secret_store and uuid, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.jose >=0.1,<0.2`, `mojo-komira-ai.json >=0.1,<0.2`, `mojo-komira-ai.jwks >=0.1,<0.2`, `mojo-komira-ai.secret_store >=0.1,<0.2` and `mojo-komira-ai.uuid >=0.1,<0.2` as dependencies and holds none of those packages' files: installing `identity_token` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/identity_token:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.identity_token-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:identity_token` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
