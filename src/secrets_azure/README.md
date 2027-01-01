# `secrets_azure`

## Responsibility

A secret store over Azure Key Vault. `resolve[RT]("https://acme-kv.vault.azure.net/secrets/db-password", reactor)`
sends

```text
GET /secrets/db-password?api-version=7.4
Authorization: Bearer <Entra access token>
```

over a fresh connector and the caller's reactor, reads the `value` field of the JSON answer (the
plaintext, JSON-decoded, not base64) and returns it as a zeroizing, redacted
`SecretValue`. The decoder handles every JSON escape, `\uXXXX` including
surrogate pairs, and raw UTF-8; an escape it cannot decode, an unterminated
string or a missing or empty `value` raises rather than returning part of a
value. Any other status raises with the status and a hint (404, 403, 401),
never the response body or the token.

A handle is a secret identifier URI, `https://{vault}.vault.azure.net/secrets/{name}[/{version}]`.
The token is sent only to a Key Vault host, so the host must be a plain DNS name
ending in `.vault.azure.net` (one label of letters, digits and `-`; a port,
userinfo, `#`, `\` or a dotted label is refused), and the path must be exactly
`/secrets/{name}[/{version}]`, the name 1 to 127 and the version 1 to 64 of
letters, digits and `-`: a query (which could override `api-version`), a
fragment, a dot segment, an extra or empty segment, a space or a control byte is
refused, so the handle cannot add request lines or headers. A refused handle
raises before anything is sent, and the refusal never quotes the handle. The
`value` is read as a top-level key of the answer only: a `"value"` nested in
`tags` or inside another string is never taken for it.
`AzureKeyVaultStore.with_dial_host` points the TCP dial at another host (a
private endpoint, or `127.0.0.1` in a test) while the handle's vault stays the
logical identity.

The token comes from an `AzureTokenSource`. The live sources wrap
azure_core's providers and set their audience to Key Vault (the providers
default to Storage, and Key Vault answers 401 to a Storage token):
`ServicePrincipalTokenSource[C]` (client credentials, scope
`https://vault.azure.net/.default`) and `ManagedIdentityTokenSource[C]` (the
Instance Metadata Service, resource `https://vault.azure.net`, system- or
user-assigned). Each re-mints only when the provider's cached token is near
expiry. `StaticAzureTokenSource` returns a canned token and counts mints.

The connector is a non-capturing factory `def () thin -> C`: a TLS connector
against a real vault, a `ScriptedConnector` in a test.

Every call that can send a request (`resolve`, `build_request` and
`access_token`, which mints the token) takes the runtime type `RT` and its
reactor (`mut reactor: Reactor[RT.Sink]`) from its caller and starts no
runtime of its own
([work_stealing_runtime.md](https://github.com/komira-ai/komira/blob/main/docs/design/work_stealing_runtime.md),
"A library never picks or starts a runtime"). A synchronous program passes the
reactor of the `BlockingRuntime` it built, as the example below does. The
store conforms to `SecretStore` (see
[secret_store](https://github.com/komira-ai/komira/blob/main/src/secret_store/src/secret_store/__init__.mojo)),
whose `resolve[RT](secret_ref, reactor)` takes the caller's reactor too, so
code generic over `[S: SecretStore]` takes it; it returns a zeroizing
`SecretValue`.

## API

| name | file | what it is |
|---|---|---|
| `AzureKeyVaultStore[C, T]` | [azure_key_vault_store.mojo](https://github.com/komira-ai/komira/blob/main/src/secrets_azure/azure_key_vault_store.mojo) | the store |
| `parse_key_vault_ref`, `KeyVaultRef`, `build_kv_request_headers` | [azure_key_vault_store.mojo](https://github.com/komira-ai/komira/blob/main/src/secrets_azure/azure_key_vault_store.mojo) | the handle grammar and the read request |
| `AzureTokenSource` | [azure_token_source.mojo](https://github.com/komira-ai/komira/blob/main/src/secrets_azure/azure_token_source.mojo) | the access-token seam |
| `ServicePrincipalTokenSource[C]`, `ManagedIdentityTokenSource[C]`, `StaticAzureTokenSource` | [azure_token_source.mojo](https://github.com/komira-ai/komira/blob/main/src/secrets_azure/azure_token_source.mojo) | the live sources and the canned double |

## Examples

Resolve a secret over a scripted connector (no socket) on the reactor of the
`BlockingRuntime` the program built, and see a handle that does not name a Key
Vault refused:

<!-- mojo-hidden
from std.testing import assert_equal, assert_true
-->
```mojo module
from std.testing import assert_raises
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from secrets_azure import (
    AzureKeyVaultStore,
    StaticAzureTokenSource,
    build_kv_request_headers,
    parse_key_vault_ref,
)


def answer_200() -> ScriptedConnector:
    var body = String('{"value":"p\\u0026ss","id":"x"}')
    var reply = String("HTTP/1.1 200 OK\r\nContent-Length: ") + String(body.byte_length())
    reply += "\r\nContent-Type: application/json\r\n\r\n" + body
    var script = List[UInt8]()
    script.extend(Span(reply.as_bytes()))
    return ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(script^))


def main() raises:
    var kv = parse_key_vault_ref("https://acme-kv.vault.azure.net/secrets/db-password/v1")
    assert_equal(kv.host, "acme-kv.vault.azure.net")
    assert_equal(kv.path, "/secrets/db-password/v1")
    assert_equal(
        build_kv_request_headers("tok").get("Authorization").value(), "Bearer tok"
    )

    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    var store = AzureKeyVaultStore[ScriptedConnector, StaticAzureTokenSource].with_dial_host(
        answer_200, StaticAzureTokenSource("tok"), "127.0.0.1"
    )
    var v = store.resolve[BlockingRuntime[NoopSink]](
        "https://acme-kv.vault.azure.net/secrets/db-password", rt.reactor()
    )
    assert_equal(v.len(), 4)  # "p&ss": the service's & is decoded
    assert_equal(String(v), "SecretValue(<redacted:4B>)")

    with assert_raises(contains="not a plain"):
        _ = parse_key_vault_ref("https://evil.example#.vault.azure.net/secrets/x")
```

`build_request[RT](secret_ref, reactor)` returns the request `resolve` would
send without sending it, and `access_token[RT](reactor)` mints a token. Both
take the caller's reactor. Here a service principal mints its token from a
scripted Entra answer:

```mojo module
from std.testing import assert_equal, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from secrets_azure import (
    AzureKeyVaultStore,
    ServicePrincipalTokenSource,
    StaticAzureTokenSource,
)


def entra_200() -> ScriptedConnector:
    var body = String('{"token_type":"Bearer","expires_in":3599,"access_token":"sp-tok"}')
    var reply = String("HTTP/1.1 200 OK\r\nContent-Length: ") + String(body.byte_length())
    reply += "\r\nContent-Type: application/json\r\n\r\n" + body
    var script = List[UInt8]()
    script.extend(Span(reply.as_bytes()))
    return ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(script^))


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))

    var store = AzureKeyVaultStore[ScriptedConnector, StaticAzureTokenSource].with_dial_host(
        entra_200, StaticAzureTokenSource("tok"), "127.0.0.1"
    )
    var req = store.build_request[BlockingRuntime[NoopSink]](
        "https://acme-kv.vault.azure.net/secrets/db-password/v1", rt.reactor()
    )
    var wire = String(unsafe_from_utf8=Span(req.request_bytes))
    assert_true(wire.startswith("GET /secrets/db-password/v1?api-version=7.4 HTTP/1.1\r\n"))
    assert_true(wire.find("\r\nauthorization: Bearer tok\r\n").or_else(-1) >= 0)

    var sp = ServicePrincipalTokenSource[ScriptedConnector](
        entra_200, "tenant.example", "app-id", "app-secret"
    )
    assert_equal(sp.access_token[BlockingRuntime[NoopSink]](rt.reactor()), "sp-tok")
```
