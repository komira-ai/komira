# http_core

The part of the HTTP stack that a client and a server share, used by
`http_client` and `http_server` (which do not depend on each
other). The package root exports nothing; import the submodules:

- `http_core.codec`: HTTP/1.1 as pure functions over byte spans.
  `parse_request_head` parses a request line and header block under
  `ParseLimits` and reports need-more or a typed error with the status to
  answer (400, 413, 414, 417, 431, 501 or 505); `ChunkedDecoder` / `decode_block`
  decode a chunked body incrementally; `HttpRequest`, `HttpResponse` and
  `serialize_response` build the wire form.
- `http_core.codec.h2`: HTTP/2 frames, HPACK (`HpackEncoder`,
  `HpackDecoder`, RFC 7541), stream and connection state, flow control, the
  connection preface and ALPN.
- `http_core.tls`: TLS over s2n-tls (`TlsConfig`, `TlsConnection`,
  `TlsStream`), with certificate verification, SNI, ALPN and session
  resumption. `ServerTls` is a server's TLS: it can ask clients for a
  certificate they need not give, checked against the certificates of a CA
  file, and `swap` serves a new certificate and key from the next connection
  on while open connections keep theirs; `client_cert_chain` is the chain a
  client presented.
- `http_core.transport`: the `IoStream` and `Connector` traits, plain
  TCP on `async_rt`'s reactor, a scripted in-memory stream for tests,
  stream parking, gRPC trailer (with optional `grpc-status-details-bin`)
  and `grpc-timeout` handling, and `GrpcMetadata`, the request header
  fields a gRPC handler is given.

It is not a client or a server: connection pools, routing, redirects and
retries are in the packages above it.

## Examples

Parse an HTTP/1.1 request head; header names come back lowercase and the
body starts at `headers_end_off`:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from http_core.codec import HTTP_METHOD_POST, PARSE_ERR_METHOD_LOWERCASE
from http_core.codec import ParseLimits, parse_request_head


def main() raises:
    def wire(text: String) -> List[UInt8]:
        var bytes = text.as_bytes()
        var out = List[UInt8]()
        for i in range(len(bytes)):
            out.append(bytes[i])
        return out^

    var request = wire("POST /orders?id=7 HTTP/1.1\r\nHost: example.com\r\nContent-Length: 2\r\n\r\n{}")
    var head = parse_request_head(Span(request), ParseLimits.defaults())
    assert_true(head.err.is_ok())
    assert_equal(Int(head.request.method.code), Int(HTTP_METHOD_POST))
    assert_equal(head.request.path, "/orders")
    assert_equal(head.request.query_string, "id=7")
    assert_equal(head.request.headers["host"], "example.com")
    assert_equal(head.content_length, 2)
    assert_equal(len(request) - head.headers_end_off, 2)  # the body
    assert_false(head.connection_close)

    var partial = wire("GET / HTTP/1.1\r\nHost: exa")
    assert_true(parse_request_head(Span(partial), ParseLimits.defaults()).err.is_need_more())

    var bad = wire("get / HTTP/1.1\r\n\r\n")
    var refused = parse_request_head(Span(bad), ParseLimits.defaults())
    assert_equal(Int(refused.err.kind), Int(PARSE_ERR_METHOD_LOWERCASE))
    assert_equal(Int(refused.err.status), 501)
```

A chunked body, decoded:

```mojo module
from std.testing import assert_equal
from http_core.codec import CHUNKED_RES_DONE, ChunkedDecoder, ParseLimits, decode_block


def main() raises:
    var text = "5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".as_bytes()
    var chunked = List[UInt8]()
    for i in range(len(text)):
        chunked.append(text[i])
    var decoder = ChunkedDecoder.init()
    var body = List[UInt8]()
    var result = decode_block(decoder, Span(chunked), ParseLimits.defaults(), body)
    assert_equal(Int(result.outcome), Int(CHUNKED_RES_DONE))
    assert_equal(len(body), 11)  # "hello world"
    assert_equal(body[5], UInt8(ord(" ")))
```

HPACK: a header block encoded and decoded again, and the one-byte static
table entry for `:method: GET`:

```mojo module
from std.testing import assert_equal
from http_core.codec.h2 import HpackDecoder, HpackEncoder, HpackHeader


def main() raises:
    var encoder = HpackEncoder(max_table_size=4096)
    var decoder = HpackDecoder(max_table_size=4096)
    var headers = List[HpackHeader]()
    headers.append(HpackHeader(":method", "POST"))
    headers.append(HpackHeader(":path", "/api"))
    headers.append(HpackHeader("content-type", "application/json"))
    var block = encoder.encode_block(headers^)
    var decoded = decoder.decode_block(Span(block))
    assert_equal(len(decoded), 3)
    assert_equal(decoded[1].name, ":path")
    assert_equal(decoded[2].value, "application/json")

    var indexed: List[UInt8] = [0x82]
    var fresh = HpackDecoder()
    var get = fresh.decode_block(Span(indexed))
    assert_equal(get[0].name, ":method")
    assert_equal(get[0].value, "GET")
```

A TLS client connection over s2n-tls, the C this package links (the static archives
`libkomira_s2n.a` and `libkomira_http_core_peer_chain.a` it ships). The first
`TlsConfig` initialises s2n-tls once for the process; nothing is sent before `handshake`:

```mojo module
from std.testing import assert_equal
from http_core.tls import TlsConfig, TlsConnection


def main() raises:
    var config = TlsConfig()
    var protocols: List[String] = ["h2", "http/1.1"]
    config.set_alpn_protocols(protocols)
    var conn = TlsConnection.new_client(config)
    conn.set_server_name("example.com")
    assert_equal(conn.bytes_buffered(), 0)
```

A client that checks the server's certificate chain and not its host name
(libpq's `verify-ca`; `add_trust_pem` gives the chain its roots): the server
name is still sent, and `skip_host_name_check` keeps s2n from comparing it
with the certificate:

```mojo module
from http_core.tls import TlsConfig, TlsConnection


def main() raises:
    var config = TlsConfig()
    var conn = TlsConnection.new_client(config)
    conn.set_server_name("db.example.com")
    conn.skip_host_name_check()
```

`ServerTls` is a server's TLS. The next two examples use the throwaway test
certificates of `tests/fixtures/tls`, which the helpers at the top of each
example embed as text (`pem`), and `fixture_file` writes one to a file of the
run's private `TMPDIR` for the argument that takes a path. Each handshake runs over a loopback TCP connection that
the helpers at the top of the example open: `handshake` binds a server-mode and a
client-mode `TlsConnection` to its two ends, drives both until each is done or
one fails, and names the two outcomes.

With a client CA file the server asks every client for a certificate that
chains to a certificate of the file, and a client may give none.
`client_cert_chain` is the chain the client presented, leaf first, as DER:

```mojo module
from std.os import getenv
from std.pathlib import Path

from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.tcp_stream import TcpListener
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
)
from std.testing import assert_equal, assert_true

def pem(name: String) raises -> String:
    """The text of one of the library's throwaway test certificates or keys
    (tests/fixtures/tls), embedded so the example needs no file of the
    repository."""
    if name == "client_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIICnjCCAYagAwIBAgIDSzIBMA0GCSqGSIb3DQEBCwUAMCMxITAfBgNVBAMMGGtv
bWlyYV9odHRwIFRlc3QgUm9vdCBDQTAeFw0yNjA5MTUwMDAwMDBaFw0zNjA5MTIw
MDAwMDBaMBkxFzAVBgNVBAMMDmhvc3QtYS5leGFtcGxlMFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAEfVJ/jX7cmaSmi2aEi8KyBb+smX7EWhZkLHiSpec9s+uVETJa
p2D5DtyI4RPxL1LYMoVv598Ezz3UTicpblXly6OBrzCBrDAMBgNVHRMBAf8EAjAA
MA4GA1UdDwEB/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDAjA3BgNVHREEMDAu
gg5ob3N0LWEuZXhhbXBsZYYWdXJuOmV4YW1wbGU6cm9sZTphZ2VudIcEwAACBzAd
BgNVHQ4EFgQUoDk8Lq5EZrWNHwO+qCxKXSjIRlcwHwYDVR0jBBgwFoAUM2M353qc
hkPIcADf7MGqvGUzWbUwDQYJKoZIhvcNAQELBQADggEBAE1Q64v5tqAQ4rbOjovK
L7l7BfSEHZdY7rqsWlGlk/r6Z5imCImKlmfGXoHbgux8zjNenss/6BEWHwE4XHon
tPPG5Ywu0wuyxrOMkEG8ei3hikGTngflacocgmSTHfCFl1NMro4xU6U32+Cg5xLO
BZhWSnKr/+gZiwMyxa8Pqe07QJvh50QQdNvy+0NrSZu5vlCnTl+mLiJVrN0L8wYM
SauN2IdzzNAND+cL09aXJJntCuH77dhmR+R7W2psbckZlJYNuVylTyw4TKqgsb7s
2gTjh5UWoylBNbAe10ds1WYo7Mirx7EXr26H14TuhBBD76WONh8ymXtLeQ6Chkyx
xwI=
-----END CERTIFICATE-----
"""
    if name == "client_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQga0AtZT14mobjhnTS
QtM/qdf/GY4T5I1h/zonog3TkByhRANCAAR9Un+NftyZpKaLZoSLwrIFv6yZfsRa
FmQseJKl5z2z65URMlqnYPkO3IjhE/EvUtgyhW/n3wTPPdROJyluVeXL
-----END PRIVATE KEY-----
"""
    if name == "leaf_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIDWDCCAkCgAwIBAgIUI9gxjQig0enNvsyCYkea74tMWB0wDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYa29taXJhX2h0dHAgVGVzdCBSb290IENBMB4XDTI2MDkx
NTAwMDAwMFoXDTMxMDkxNDAwMDAwMFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIB
IjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAnu9ybm4mdJzBlmn8D8vabkWB
abwjRqJJkgr7tD/6yorl/eXbOdquH9Hjdp5eD3Q0UbKRc8yJaHK2TMB1r2i9TaV4
1e/yccbc8pG9mtZ31/Ante2rU+5vCD6UrKNg3RZ4vvnHz5Vinrxit1rgKwZ2zphB
GyEl+vSb8LEMvfZ4IB0lI6g7kul09oI8U3rUdd8PAUztdN12R8bgI12KNOFkGTMH
EvmTGbRoyd0iMXJFZnFzpagPYamG9dzsW9Mqb6epT3A4MG72OPWIkeD4weIj02NA
i/bdfuGNtXip/gg/nKsjdFQ2/n4JjkI8sdcVHApTrgwR2mt2t90aP47NvyWERwID
AQABo4GSMIGPMBoGA1UdEQQTMBGCCWxvY2FsaG9zdIcEfwAAATAMBgNVHRMBAf8E
AjAAMA4GA1UdDwEB/wQEAwIFoDATBgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4E
FgQUbTQyKoYFFxs9eLpkbXumW2EN8oswHwYDVR0jBBgwFoAUM2M353qchkPIcADf
7MGqvGUzWbUwDQYJKoZIhvcNAQELBQADggEBALkbROiZWzsOHQTls4LXO5XJoS9v
fBV5MeAYG0kMdtX5Ty8T5YpBbx5cgPulQ4BXB3bE+xrlUZKSSzjwB3IPrn5YhpKo
n5D/KFHt5ActrLFir0jz/rFWeye5zvRzNEFcy2uPFTxoec4nDLwKGc8q0NjC8sAw
3TW/orwz1tx02FRjASFFi6BNxFjOS933wNl2FlDeisI8rFNViVhdyhw2DioqDFhq
kK7OOsRizL0fXGdA/EtxgAshT2rwPiNV6JhzbbKYDeuHr+Sk+WNgpfKa3Ss13Ggr
ofTxbqx7qs8lPbP7uuYXBS1ArKL/eEb+xAmWpnO+5mg/2hu2r4ALfte60lw=
-----END CERTIFICATE-----
"""
    if name == "leaf_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCe73JubiZ0nMGW
afwPy9puRYFpvCNGokmSCvu0P/rKiuX95ds52q4f0eN2nl4PdDRRspFzzIlocrZM
wHWvaL1NpXjV7/Jxxtzykb2a1nfX8Ce17atT7m8IPpSso2DdFni++cfPlWKevGK3
WuArBnbOmEEbISX69JvwsQy99nggHSUjqDuS6XT2gjxTetR13w8BTO103XZHxuAj
XYo04WQZMwcS+ZMZtGjJ3SIxckVmcXOlqA9hqYb13Oxb0ypvp6lPcDgwbvY49YiR
4PjB4iPTY0CL9t1+4Y21eKn+CD+cqyN0VDb+fgmOQjyx1xUcClOuDBHaa3a33Ro/
js2/JYRHAgMBAAECggEABqV+JD7C/kQX7GcI6CLe7ZbxLy9zojPjM7z12GHckQp3
TRjcWXJbBHBN54X+lP2HupWRyO/tccq/njy7hIGyzkPJ5oMe9mxvN6L/SjGx1/vu
Yoif45CoYAXjSHJEo2TvLmgFAm9S1880/vSeme4D8JEkF92uWEJRIHhRpMK2ifvd
IP6IPPO0i7A0v3MV6aOROqlzBff6yP0ifQ95N4mEN2D2YBapswPYD8vzSfEeQm1l
d65sGVmzsA3Ss5n81WZfwmPP8NXxt4fncJO4AB01m3cNMCnYbY42XoHY8Ee2mMVy
FmWczcC/jdPrZkcSAPr+7O0I/G5QK+NdJDby+cVxMQKBgQDXRawUNqL0iHvY952Y
49xJdkIDXl3684m+ptuaAEYxyJnbsn7ncUTuWPsbHmVmYmUzjM4al95akowI0+X3
Ql6/nM7IiqA38guQLKeR3qGygbbvMOzNLF/Q9yHMkzZ8vzpnEBNYpb592MVmVkaD
kPcvuVqRSibJ0lGMzqhwXsIZ/QKBgQC9ATNGG9RHkeK6Upnp/RraIjziy03nt2Ib
XY/cftQC94BoffYdBeLUdR3FA5GdvCfosO4HPfMOFZWBEgssoh5lvALsUWCoODDe
odTHXNFwEqeWHWsHOWnk52snsh9FJ6oh+MzOVvvztijXpZ/cc6EhGUAs63/222A9
Vh1NTip4kwKBgGLpAEfJUtZIX58xJpg5Gd4nF+20Tjof7ApNYFlCBv6YzRjEyspM
oP9iov2y2aRRUW5+I7TUUrYK34yuz9rsA9zGj7xU9Yi/DdEQs22yfVkngIYmVKdw
3BWHd2Anw8FNm+f+2uTAQuZP02NSANQyp2CmKZbYGzpgCFhKG9qFr2mBAoGASOft
n12cxP7BNp4mQNwhP4N1eQZzRq62aVft5mAF6B8QqT3tccSTeuCyWwzFXtL1kgyt
xJ1g5E3vHZqYNN9UWmnrtrytTDZgo4BJU526LEEF5CH05xR+hI3AB8/tv/9M4U3X
ssBa7+eUWZrJz3/K57mVx74P3mlA9mgBZZCBUYECgYEArz/q+zaINEd9ywTEMG+7
xQg931sRVS4NPjWwzICrq94guVit2O5zCqTdaGxeuQEd+EnSJBDolt6+GIqpyViz
rDk0SBMtuaUQMnLQ9LeiLijq6GKvVw0X+sd1kxymCe13Syl9Mi2PQE2pAZWltaN9
yO1yyz6SBTGY6m3ezKE9FAA=
-----END PRIVATE KEY-----
"""
    if name == "other_ca.pem":
        return """-----BEGIN CERTIFICATE-----
MIIBfjCCASSgAwIBAgIDSzICMAoGCCqGSM49BAMCMCQxIjAgBgNVBAMMGWtvbWly
YV9odHRwIE90aGVyIFRlc3QgQ0EwHhcNMjYwOTE1MDAwMDAwWhcNMzYwOTEyMDAw
MDAwWjAkMSIwIAYDVQQDDBlrb21pcmFfaHR0cCBPdGhlciBUZXN0IENBMFkwEwYH
KoZIzj0CAQYIKoZIzj0DAQcDQgAE9Yd7HoU/b5sRYfDPuGNXYRPbtvW/6/rc5+yH
kYgsOIb24lvkWQ9RayrG6VFgnrPNSJRrVt0sWL7M2C7Ae7AhHqNFMEMwEgYDVR0T
AQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFBaU3Y9i8dQP
UalztwN0CY8xCegjMAoGCCqGSM49BAMCA0gAMEUCIQCnf3Rg6AIDD0Q+TsPQN89n
BnM/4a6gbe6TGs+TCQnkaQIgEe+6iDThQPnpg9F9VsswKaG10nLM4odtD9YLuvm1
X2E=
-----END CERTIFICATE-----
"""
    if name == "other_client_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIB3zCCAYSgAwIBAgIDSzIDMAoGCCqGSM49BAMCMCQxIjAgBgNVBAMMGWtvbWly
YV9odHRwIE90aGVyIFRlc3QgQ0EwHhcNMjYwOTE1MDAwMDAwWhcNMzYwOTEyMDAw
MDAwWjAZMRcwFQYDVQQDDA5ob3N0LWEuZXhhbXBsZTBZMBMGByqGSM49AgEGCCqG
SM49AwEHA0IABCSHoEJlhJCNbNMR/1yhxCdy/2lR+UlOXZK47EX2qsl8FKA+W5ci
p6VtdopAb4vX+hb5Rim1ywsq0w7kw3u7CPmjga8wgawwDAYDVR0TAQH/BAIwADAO
BgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYBBQUHAwIwNwYDVR0RBDAwLoIO
aG9zdC1hLmV4YW1wbGWGFnVybjpleGFtcGxlOnJvbGU6YWdlbnSHBMAAAgcwHQYD
VR0OBBYEFAzHk9yyfRaHMynZ3aigSwmebuXdMB8GA1UdIwQYMBaAFBaU3Y9i8dQP
UalztwN0CY8xCegjMAoGCCqGSM49BAMCA0kAMEYCIQDAoqPoJjTa1RDcqnsgQOei
EZ8EZT0f83baTg8xjX7luAIhAOUwZH7QAdDpEMak5NZhWz8CCt5LYZGjQaXx2ZMU
NIo0
-----END CERTIFICATE-----
"""
    if name == "other_client_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgkD3LlGXux55PQ7je
SBJyxpICpgafl1WnXnf/2gdnqMWhRANCAAQkh6BCZYSQjWzTEf9cocQncv9pUflJ
Tl2SuOxF9qrJfBSgPluXIqelbXaKQG+L1/oW+UYptcsLKtMO5MN7uwj5
-----END PRIVATE KEY-----
"""
    if name == "other_leaf_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIBuzCCAWKgAwIBAgIDSzIEMAoGCCqGSM49BAMCMCQxIjAgBgNVBAMMGWtvbWly
YV9odHRwIE90aGVyIFRlc3QgQ0EwHhcNMjYwOTE1MDAwMDAwWhcNMzYwOTEyMDAw
MDAwWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjOPQMB
BwNCAAROo1950/e3YcwpMIfWJKNQzahLhBo0mFShAlIRks7afEesvlc2A4HKc1zL
cLUbXx2VMnONIYSdSLP9t+isaOC7o4GSMIGPMAwGA1UdEwEB/wQCMAAwDgYDVR0P
AQH/BAQDAgeAMBMGA1UdJQQMMAoGCCsGAQUFBwMBMBoGA1UdEQQTMBGCCWxvY2Fs
aG9zdIcEfwAAATAdBgNVHQ4EFgQUNf+7ZkNkcK7U8HP2Qg4eLQS3cK8wHwYDVR0j
BBgwFoAUFpTdj2Lx1A9RqXO3A3QJjzEJ6CMwCgYIKoZIzj0EAwIDRwAwRAIgPZJD
jC1N4ymLBOB+nJrqXJ4BsworEZ0a4o/+Q1iF330CICX8ro0xXqlyiAV4JBt8a7T5
AaFjtvGVn3gRK+sXYhAN
-----END CERTIFICATE-----
"""
    if name == "other_leaf_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgrvYOge8zgFJ7gqdP
URrPFrBj4NIb0zmI2O+LXskPEbehRANCAAROo1950/e3YcwpMIfWJKNQzahLhBo0
mFShAlIRks7afEesvlc2A4HKc1zLcLUbXx2VMnONIYSdSLP9t+isaOC7
-----END PRIVATE KEY-----
"""
    if name == "root_ca.pem":
        return """-----BEGIN CERTIFICATE-----
MIIDOjCCAiKgAwIBAgIUL+tVwI06lBOxNkCi4+ybAbBf6vIwDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYa29taXJhX2h0dHAgVGVzdCBSb290IENBMB4XDTI2MDkx
NTAwMDAwMFoXDTM2MDkxMjAwMDAwMFowIzEhMB8GA1UEAwwYa29taXJhX2h0dHAg
VGVzdCBSb290IENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAz2xx
ZC7stVW5viy1U4Hfg/OuwuieFX3Mh0bmy1M/Oqp/5VmbK9Ej9NWITuGdaDasVdF1
Pwjtf2AAdUBMTj33ic7V6zBv2KJdKz0lX57OAvkXmFte6BzAfH4x9GD50FN0P5lR
IKRqhqPvdWZ/JapzyT9qCHzAnawnyX7Omwg2lIFyAdxEfF78pHlo/bkmGZoNrWme
ZD+EV1U0qn09AXfvOHu0EYmhS1x7UwtB7dXgVSjbd6QLFYtOootOreCRDvNZL4hb
QrEQluWjrC+Jz+aizK1NFubpztpJzikvFltGipJjXfqdegiQ6AWkhntP88/KpcsB
gbOrBsj0IGWf5v92rwIDAQABo2YwZDAdBgNVHQ4EFgQUM2M353qchkPIcADf7MGq
vGUzWbUwHwYDVR0jBBgwFoAUM2M353qchkPIcADf7MGqvGUzWbUwEgYDVR0TAQH/
BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwDQYJKoZIhvcNAQELBQADggEBAGcV
2S2P/mIMXEdqlWiuFtev7J0kR9UH+ArgER2uF/tBYmatuV1yyGYsUib8MU0YgWA7
OPJRXmUh8r0pgQHJcgxb2rWykDOOLSJ3cCY9IHcCs6fHMgocYKYossVYa6zmZgpV
C8tiCepgvvXdsgnyt3qqWApE/tqcp4Mtr5ivsYzjbnu8DBEt4a245sV/qHgAEz77
moB8gb8OiOttvhmrDNkDaNlD85fPlwJLEUTsO4YpgRpsr+Dy4+xle9DeylZ8PSHB
A5SMd2fS+AH2zDU4fjEJzk4XI4ztVlsOnX9fwPJGcgu6tEOBcNyRuod6wSqAkcdv
syLPHd+jRNKe+6wHopk=
-----END CERTIFICATE-----
"""
    raise Error("no embedded test PEM named " + name)


def fixture_file(name: String) raises -> String:
    """`pem(name)` written to a file of the run's private TMPDIR; its path."""
    var dir = getenv("TMPDIR")
    if not dir:
        raise Error("fixture_file: TMPDIR is not set; the README run gives each example its own")
    var path = dir + "/" + name
    Path(path).write_text(pem(name))
    return path


def outcome(o: UInt8) -> String:
    if o == TLS_OUTCOME_DONE:
        return "DONE"
    if o == TLS_OUTCOME_ERROR:
        return "ERROR"
    if o == TLS_OUTCOME_BLOCKED_ON_READ:
        return "BLOCKED_ON_READ"
    if o == TLS_OUTCOME_BLOCKED_ON_WRITE:
        return "BLOCKED_ON_WRITE"
    return "not run"


def handshake(mut server: TlsConnection, mut client: TlsConnection) raises -> String:
    var listener = TcpListener.bind_loopback(0, 1)
    var client_fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    if try_io_connect(client_fd, Span[UInt8](addr)).is_error():
        close_fd(client_fd)
        raise Error("connect failed")
    _ = wait_readable(listener.fd(), -1, -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        close_fd(client_fd)
        raise Error("accept failed")
    var server_fd = Int32(accepted.value())
    var s = UInt8(255)
    var c = UInt8(255)
    try:
        server.bind_fd(server_fd)
        client.bind_fd(client_fd)
        client.set_server_name("localhost")
        for _ in range(64):
            if s != TLS_OUTCOME_DONE:
                s = server.handshake()
            if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
                c = client.handshake()
            if s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE):
                break
            if s != TLS_OUTCOME_BLOCKED_ON_WRITE and c != TLS_OUTCOME_BLOCKED_ON_WRITE:
                _ = wait_readable(server_fd if s != TLS_OUTCOME_DONE else -1, client_fd if c != TLS_OUTCOME_DONE else -1, -1)
    except e:
        close_fd(server_fd)
        close_fd(client_fd)
        raise e^
    close_fd(server_fd)
    close_fd(client_fd)
    return "server " + outcome(s) + ", client " + outcome(c)
from crypto.cert.x509 import x509_parse_certificate, x509_subject_alt_names
from http_core.tls import ServerTls, client_cert_chain


def client(ca: String, cert: String = "", key: String = "") raises -> TlsConfig:
    """A client that trusts only the CA in `ca` and presents `cert` (its key
    `key`), or no certificate when `cert` is empty."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(pem(ca))
    var alpn: List[String] = ["http/1.1"]
    config.set_alpn_protocols(alpn)
    if cert != "":
        config.load_cert(pem(cert), pem(key))
    return config^


def main() raises:
    var alpn: List[String] = ["http/1.1"]
    var ca_file = fixture_file("root_ca.pem")
    var server_tls = ServerTls(pem("leaf_cert.pem"), pem("leaf_key.pem"), alpn, Optional[String](ca_file))

    # A client with no certificate is served; the chain the server reads is empty.
    var anonymous = client("root_ca.pem")
    var server = server_tls.connection()
    var conn = TlsConnection.new_client(anonymous)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
    assert_equal(len(client_cert_chain(server)), 0)

    # A certificate the CA file's CA issued is served and read back.
    var known = client("root_ca.pem", "client_cert.pem", "client_key.pem")
    server = server_tls.connection()
    conn = TlsConnection.new_client(known)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
    var chain = client_cert_chain(server)
    assert_equal(len(chain), 1)
    var leaf = x509_parse_certificate(Span(chain[0]))
    var names = x509_subject_alt_names(leaf).value().copy()
    assert_equal(names.dns_names[0], "host-a.example")

    # A certificate another CA issued fails the server's handshake.
    var stranger = client("root_ca.pem", "other_client_cert.pem", "other_client_key.pem")
    server = server_tls.connection()
    conn = TlsConnection.new_client(stranger)
    assert_true(handshake(server, conn).startswith("server ERROR"))
```

`swap` serves a new certificate and key from the next `connection()` on. A
connection made before the swap keeps the pair it was made with, and a swap
that fails changes nothing:

```mojo module
from std.os import getenv
from std.pathlib import Path

from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.tcp_stream import TcpListener
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
)
from std.testing import assert_equal, assert_true

def pem(name: String) raises -> String:
    """The text of one of the library's throwaway test certificates or keys
    (tests/fixtures/tls), embedded so the example needs no file of the
    repository."""
    if name == "client_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIICnjCCAYagAwIBAgIDSzIBMA0GCSqGSIb3DQEBCwUAMCMxITAfBgNVBAMMGGtv
bWlyYV9odHRwIFRlc3QgUm9vdCBDQTAeFw0yNjA5MTUwMDAwMDBaFw0zNjA5MTIw
MDAwMDBaMBkxFzAVBgNVBAMMDmhvc3QtYS5leGFtcGxlMFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAEfVJ/jX7cmaSmi2aEi8KyBb+smX7EWhZkLHiSpec9s+uVETJa
p2D5DtyI4RPxL1LYMoVv598Ezz3UTicpblXly6OBrzCBrDAMBgNVHRMBAf8EAjAA
MA4GA1UdDwEB/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDAjA3BgNVHREEMDAu
gg5ob3N0LWEuZXhhbXBsZYYWdXJuOmV4YW1wbGU6cm9sZTphZ2VudIcEwAACBzAd
BgNVHQ4EFgQUoDk8Lq5EZrWNHwO+qCxKXSjIRlcwHwYDVR0jBBgwFoAUM2M353qc
hkPIcADf7MGqvGUzWbUwDQYJKoZIhvcNAQELBQADggEBAE1Q64v5tqAQ4rbOjovK
L7l7BfSEHZdY7rqsWlGlk/r6Z5imCImKlmfGXoHbgux8zjNenss/6BEWHwE4XHon
tPPG5Ywu0wuyxrOMkEG8ei3hikGTngflacocgmSTHfCFl1NMro4xU6U32+Cg5xLO
BZhWSnKr/+gZiwMyxa8Pqe07QJvh50QQdNvy+0NrSZu5vlCnTl+mLiJVrN0L8wYM
SauN2IdzzNAND+cL09aXJJntCuH77dhmR+R7W2psbckZlJYNuVylTyw4TKqgsb7s
2gTjh5UWoylBNbAe10ds1WYo7Mirx7EXr26H14TuhBBD76WONh8ymXtLeQ6Chkyx
xwI=
-----END CERTIFICATE-----
"""
    if name == "client_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQga0AtZT14mobjhnTS
QtM/qdf/GY4T5I1h/zonog3TkByhRANCAAR9Un+NftyZpKaLZoSLwrIFv6yZfsRa
FmQseJKl5z2z65URMlqnYPkO3IjhE/EvUtgyhW/n3wTPPdROJyluVeXL
-----END PRIVATE KEY-----
"""
    if name == "leaf_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIDWDCCAkCgAwIBAgIUI9gxjQig0enNvsyCYkea74tMWB0wDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYa29taXJhX2h0dHAgVGVzdCBSb290IENBMB4XDTI2MDkx
NTAwMDAwMFoXDTMxMDkxNDAwMDAwMFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIB
IjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAnu9ybm4mdJzBlmn8D8vabkWB
abwjRqJJkgr7tD/6yorl/eXbOdquH9Hjdp5eD3Q0UbKRc8yJaHK2TMB1r2i9TaV4
1e/yccbc8pG9mtZ31/Ante2rU+5vCD6UrKNg3RZ4vvnHz5Vinrxit1rgKwZ2zphB
GyEl+vSb8LEMvfZ4IB0lI6g7kul09oI8U3rUdd8PAUztdN12R8bgI12KNOFkGTMH
EvmTGbRoyd0iMXJFZnFzpagPYamG9dzsW9Mqb6epT3A4MG72OPWIkeD4weIj02NA
i/bdfuGNtXip/gg/nKsjdFQ2/n4JjkI8sdcVHApTrgwR2mt2t90aP47NvyWERwID
AQABo4GSMIGPMBoGA1UdEQQTMBGCCWxvY2FsaG9zdIcEfwAAATAMBgNVHRMBAf8E
AjAAMA4GA1UdDwEB/wQEAwIFoDATBgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4E
FgQUbTQyKoYFFxs9eLpkbXumW2EN8oswHwYDVR0jBBgwFoAUM2M353qchkPIcADf
7MGqvGUzWbUwDQYJKoZIhvcNAQELBQADggEBALkbROiZWzsOHQTls4LXO5XJoS9v
fBV5MeAYG0kMdtX5Ty8T5YpBbx5cgPulQ4BXB3bE+xrlUZKSSzjwB3IPrn5YhpKo
n5D/KFHt5ActrLFir0jz/rFWeye5zvRzNEFcy2uPFTxoec4nDLwKGc8q0NjC8sAw
3TW/orwz1tx02FRjASFFi6BNxFjOS933wNl2FlDeisI8rFNViVhdyhw2DioqDFhq
kK7OOsRizL0fXGdA/EtxgAshT2rwPiNV6JhzbbKYDeuHr+Sk+WNgpfKa3Ss13Ggr
ofTxbqx7qs8lPbP7uuYXBS1ArKL/eEb+xAmWpnO+5mg/2hu2r4ALfte60lw=
-----END CERTIFICATE-----
"""
    if name == "leaf_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCe73JubiZ0nMGW
afwPy9puRYFpvCNGokmSCvu0P/rKiuX95ds52q4f0eN2nl4PdDRRspFzzIlocrZM
wHWvaL1NpXjV7/Jxxtzykb2a1nfX8Ce17atT7m8IPpSso2DdFni++cfPlWKevGK3
WuArBnbOmEEbISX69JvwsQy99nggHSUjqDuS6XT2gjxTetR13w8BTO103XZHxuAj
XYo04WQZMwcS+ZMZtGjJ3SIxckVmcXOlqA9hqYb13Oxb0ypvp6lPcDgwbvY49YiR
4PjB4iPTY0CL9t1+4Y21eKn+CD+cqyN0VDb+fgmOQjyx1xUcClOuDBHaa3a33Ro/
js2/JYRHAgMBAAECggEABqV+JD7C/kQX7GcI6CLe7ZbxLy9zojPjM7z12GHckQp3
TRjcWXJbBHBN54X+lP2HupWRyO/tccq/njy7hIGyzkPJ5oMe9mxvN6L/SjGx1/vu
Yoif45CoYAXjSHJEo2TvLmgFAm9S1880/vSeme4D8JEkF92uWEJRIHhRpMK2ifvd
IP6IPPO0i7A0v3MV6aOROqlzBff6yP0ifQ95N4mEN2D2YBapswPYD8vzSfEeQm1l
d65sGVmzsA3Ss5n81WZfwmPP8NXxt4fncJO4AB01m3cNMCnYbY42XoHY8Ee2mMVy
FmWczcC/jdPrZkcSAPr+7O0I/G5QK+NdJDby+cVxMQKBgQDXRawUNqL0iHvY952Y
49xJdkIDXl3684m+ptuaAEYxyJnbsn7ncUTuWPsbHmVmYmUzjM4al95akowI0+X3
Ql6/nM7IiqA38guQLKeR3qGygbbvMOzNLF/Q9yHMkzZ8vzpnEBNYpb592MVmVkaD
kPcvuVqRSibJ0lGMzqhwXsIZ/QKBgQC9ATNGG9RHkeK6Upnp/RraIjziy03nt2Ib
XY/cftQC94BoffYdBeLUdR3FA5GdvCfosO4HPfMOFZWBEgssoh5lvALsUWCoODDe
odTHXNFwEqeWHWsHOWnk52snsh9FJ6oh+MzOVvvztijXpZ/cc6EhGUAs63/222A9
Vh1NTip4kwKBgGLpAEfJUtZIX58xJpg5Gd4nF+20Tjof7ApNYFlCBv6YzRjEyspM
oP9iov2y2aRRUW5+I7TUUrYK34yuz9rsA9zGj7xU9Yi/DdEQs22yfVkngIYmVKdw
3BWHd2Anw8FNm+f+2uTAQuZP02NSANQyp2CmKZbYGzpgCFhKG9qFr2mBAoGASOft
n12cxP7BNp4mQNwhP4N1eQZzRq62aVft5mAF6B8QqT3tccSTeuCyWwzFXtL1kgyt
xJ1g5E3vHZqYNN9UWmnrtrytTDZgo4BJU526LEEF5CH05xR+hI3AB8/tv/9M4U3X
ssBa7+eUWZrJz3/K57mVx74P3mlA9mgBZZCBUYECgYEArz/q+zaINEd9ywTEMG+7
xQg931sRVS4NPjWwzICrq94guVit2O5zCqTdaGxeuQEd+EnSJBDolt6+GIqpyViz
rDk0SBMtuaUQMnLQ9LeiLijq6GKvVw0X+sd1kxymCe13Syl9Mi2PQE2pAZWltaN9
yO1yyz6SBTGY6m3ezKE9FAA=
-----END PRIVATE KEY-----
"""
    if name == "other_ca.pem":
        return """-----BEGIN CERTIFICATE-----
MIIBfjCCASSgAwIBAgIDSzICMAoGCCqGSM49BAMCMCQxIjAgBgNVBAMMGWtvbWly
YV9odHRwIE90aGVyIFRlc3QgQ0EwHhcNMjYwOTE1MDAwMDAwWhcNMzYwOTEyMDAw
MDAwWjAkMSIwIAYDVQQDDBlrb21pcmFfaHR0cCBPdGhlciBUZXN0IENBMFkwEwYH
KoZIzj0CAQYIKoZIzj0DAQcDQgAE9Yd7HoU/b5sRYfDPuGNXYRPbtvW/6/rc5+yH
kYgsOIb24lvkWQ9RayrG6VFgnrPNSJRrVt0sWL7M2C7Ae7AhHqNFMEMwEgYDVR0T
AQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFBaU3Y9i8dQP
UalztwN0CY8xCegjMAoGCCqGSM49BAMCA0gAMEUCIQCnf3Rg6AIDD0Q+TsPQN89n
BnM/4a6gbe6TGs+TCQnkaQIgEe+6iDThQPnpg9F9VsswKaG10nLM4odtD9YLuvm1
X2E=
-----END CERTIFICATE-----
"""
    if name == "other_client_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIB3zCCAYSgAwIBAgIDSzIDMAoGCCqGSM49BAMCMCQxIjAgBgNVBAMMGWtvbWly
YV9odHRwIE90aGVyIFRlc3QgQ0EwHhcNMjYwOTE1MDAwMDAwWhcNMzYwOTEyMDAw
MDAwWjAZMRcwFQYDVQQDDA5ob3N0LWEuZXhhbXBsZTBZMBMGByqGSM49AgEGCCqG
SM49AwEHA0IABCSHoEJlhJCNbNMR/1yhxCdy/2lR+UlOXZK47EX2qsl8FKA+W5ci
p6VtdopAb4vX+hb5Rim1ywsq0w7kw3u7CPmjga8wgawwDAYDVR0TAQH/BAIwADAO
BgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYBBQUHAwIwNwYDVR0RBDAwLoIO
aG9zdC1hLmV4YW1wbGWGFnVybjpleGFtcGxlOnJvbGU6YWdlbnSHBMAAAgcwHQYD
VR0OBBYEFAzHk9yyfRaHMynZ3aigSwmebuXdMB8GA1UdIwQYMBaAFBaU3Y9i8dQP
UalztwN0CY8xCegjMAoGCCqGSM49BAMCA0kAMEYCIQDAoqPoJjTa1RDcqnsgQOei
EZ8EZT0f83baTg8xjX7luAIhAOUwZH7QAdDpEMak5NZhWz8CCt5LYZGjQaXx2ZMU
NIo0
-----END CERTIFICATE-----
"""
    if name == "other_client_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgkD3LlGXux55PQ7je
SBJyxpICpgafl1WnXnf/2gdnqMWhRANCAAQkh6BCZYSQjWzTEf9cocQncv9pUflJ
Tl2SuOxF9qrJfBSgPluXIqelbXaKQG+L1/oW+UYptcsLKtMO5MN7uwj5
-----END PRIVATE KEY-----
"""
    if name == "other_leaf_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIBuzCCAWKgAwIBAgIDSzIEMAoGCCqGSM49BAMCMCQxIjAgBgNVBAMMGWtvbWly
YV9odHRwIE90aGVyIFRlc3QgQ0EwHhcNMjYwOTE1MDAwMDAwWhcNMzYwOTEyMDAw
MDAwWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjOPQMB
BwNCAAROo1950/e3YcwpMIfWJKNQzahLhBo0mFShAlIRks7afEesvlc2A4HKc1zL
cLUbXx2VMnONIYSdSLP9t+isaOC7o4GSMIGPMAwGA1UdEwEB/wQCMAAwDgYDVR0P
AQH/BAQDAgeAMBMGA1UdJQQMMAoGCCsGAQUFBwMBMBoGA1UdEQQTMBGCCWxvY2Fs
aG9zdIcEfwAAATAdBgNVHQ4EFgQUNf+7ZkNkcK7U8HP2Qg4eLQS3cK8wHwYDVR0j
BBgwFoAUFpTdj2Lx1A9RqXO3A3QJjzEJ6CMwCgYIKoZIzj0EAwIDRwAwRAIgPZJD
jC1N4ymLBOB+nJrqXJ4BsworEZ0a4o/+Q1iF330CICX8ro0xXqlyiAV4JBt8a7T5
AaFjtvGVn3gRK+sXYhAN
-----END CERTIFICATE-----
"""
    if name == "other_leaf_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgrvYOge8zgFJ7gqdP
URrPFrBj4NIb0zmI2O+LXskPEbehRANCAAROo1950/e3YcwpMIfWJKNQzahLhBo0
mFShAlIRks7afEesvlc2A4HKc1zLcLUbXx2VMnONIYSdSLP9t+isaOC7
-----END PRIVATE KEY-----
"""
    if name == "root_ca.pem":
        return """-----BEGIN CERTIFICATE-----
MIIDOjCCAiKgAwIBAgIUL+tVwI06lBOxNkCi4+ybAbBf6vIwDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYa29taXJhX2h0dHAgVGVzdCBSb290IENBMB4XDTI2MDkx
NTAwMDAwMFoXDTM2MDkxMjAwMDAwMFowIzEhMB8GA1UEAwwYa29taXJhX2h0dHAg
VGVzdCBSb290IENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAz2xx
ZC7stVW5viy1U4Hfg/OuwuieFX3Mh0bmy1M/Oqp/5VmbK9Ej9NWITuGdaDasVdF1
Pwjtf2AAdUBMTj33ic7V6zBv2KJdKz0lX57OAvkXmFte6BzAfH4x9GD50FN0P5lR
IKRqhqPvdWZ/JapzyT9qCHzAnawnyX7Omwg2lIFyAdxEfF78pHlo/bkmGZoNrWme
ZD+EV1U0qn09AXfvOHu0EYmhS1x7UwtB7dXgVSjbd6QLFYtOootOreCRDvNZL4hb
QrEQluWjrC+Jz+aizK1NFubpztpJzikvFltGipJjXfqdegiQ6AWkhntP88/KpcsB
gbOrBsj0IGWf5v92rwIDAQABo2YwZDAdBgNVHQ4EFgQUM2M353qchkPIcADf7MGq
vGUzWbUwHwYDVR0jBBgwFoAUM2M353qchkPIcADf7MGqvGUzWbUwEgYDVR0TAQH/
BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwDQYJKoZIhvcNAQELBQADggEBAGcV
2S2P/mIMXEdqlWiuFtev7J0kR9UH+ArgER2uF/tBYmatuV1yyGYsUib8MU0YgWA7
OPJRXmUh8r0pgQHJcgxb2rWykDOOLSJ3cCY9IHcCs6fHMgocYKYossVYa6zmZgpV
C8tiCepgvvXdsgnyt3qqWApE/tqcp4Mtr5ivsYzjbnu8DBEt4a245sV/qHgAEz77
moB8gb8OiOttvhmrDNkDaNlD85fPlwJLEUTsO4YpgRpsr+Dy4+xle9DeylZ8PSHB
A5SMd2fS+AH2zDU4fjEJzk4XI4ztVlsOnX9fwPJGcgu6tEOBcNyRuod6wSqAkcdv
syLPHd+jRNKe+6wHopk=
-----END CERTIFICATE-----
"""
    raise Error("no embedded test PEM named " + name)


def fixture_file(name: String) raises -> String:
    """`pem(name)` written to a file of the run's private TMPDIR; its path."""
    var dir = getenv("TMPDIR")
    if not dir:
        raise Error("fixture_file: TMPDIR is not set; the README run gives each example its own")
    var path = dir + "/" + name
    Path(path).write_text(pem(name))
    return path


def outcome(o: UInt8) -> String:
    if o == TLS_OUTCOME_DONE:
        return "DONE"
    if o == TLS_OUTCOME_ERROR:
        return "ERROR"
    if o == TLS_OUTCOME_BLOCKED_ON_READ:
        return "BLOCKED_ON_READ"
    if o == TLS_OUTCOME_BLOCKED_ON_WRITE:
        return "BLOCKED_ON_WRITE"
    return "not run"


def handshake(mut server: TlsConnection, mut client: TlsConnection) raises -> String:
    var listener = TcpListener.bind_loopback(0, 1)
    var client_fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    if try_io_connect(client_fd, Span[UInt8](addr)).is_error():
        close_fd(client_fd)
        raise Error("connect failed")
    _ = wait_readable(listener.fd(), -1, -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        close_fd(client_fd)
        raise Error("accept failed")
    var server_fd = Int32(accepted.value())
    var s = UInt8(255)
    var c = UInt8(255)
    try:
        server.bind_fd(server_fd)
        client.bind_fd(client_fd)
        client.set_server_name("localhost")
        for _ in range(64):
            if s != TLS_OUTCOME_DONE:
                s = server.handshake()
            if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
                c = client.handshake()
            if s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE):
                break
            if s != TLS_OUTCOME_BLOCKED_ON_WRITE and c != TLS_OUTCOME_BLOCKED_ON_WRITE:
                _ = wait_readable(server_fd if s != TLS_OUTCOME_DONE else -1, client_fd if c != TLS_OUTCOME_DONE else -1, -1)
    except e:
        close_fd(server_fd)
        close_fd(client_fd)
        raise e^
    close_fd(server_fd)
    close_fd(client_fd)
    return "server " + outcome(s) + ", client " + outcome(c)


def client(ca: String, cert: String = "", key: String = "") raises -> TlsConfig:
    """A client that trusts only the CA in `ca` and presents `cert` (its key
    `key`), or no certificate when `cert` is empty."""
    var config = TlsConfig()
    config.wipe_trust()
    config.add_trust_pem(pem(ca))
    var alpn: List[String] = ["http/1.1"]
    config.set_alpn_protocols(alpn)
    if cert != "":
        config.load_cert(pem(cert), pem(key))
    return config^
from http_core.tls import ServerTls


def main() raises:
    var alpn: List[String] = ["http/1.1"]
    var server_tls = ServerTls(pem("leaf_cert.pem"), pem("leaf_key.pem"), alpn)
    var trusts_old = client("root_ca.pem")
    var trusts_new = client("other_ca.pem")

    var made_before = server_tls.connection()
    server_tls.swap(pem("other_leaf_cert.pem"), pem("other_leaf_key.pem"))

    # The next connection is served the new certificate, which the other CA issued.
    var server = server_tls.connection()
    var conn = TlsConnection.new_client(trusts_new)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
    server = server_tls.connection()
    conn = TlsConnection.new_client(trusts_old)
    assert_true(handshake(server, conn).endswith("client ERROR"))

    # The connection made before the swap is served the old one.
    conn = TlsConnection.new_client(trusts_old)
    assert_equal(handshake(made_before, conn), "server DONE, client DONE")

    # A key that is not the certificate's is refused, and the new pair stays.
    var message = String("no error")
    try:
        server_tls.swap(pem("leaf_cert.pem"), pem("other_leaf_key.pem"))
    except e:
        message = String(e)
    assert_true(message.startswith("TlsConfig.load_cert: "), message)
    server = server_tls.connection()
    conn = TlsConnection.new_client(trusts_new)
    assert_equal(handshake(server, conn), "server DONE, client DONE")
```

`server_cert_chain(conn)` is the chain the server of a client-mode connection
sent, leaf first, each certificate as DER, in the order the server sent it.
Read it once `handshake()` has returned DONE; no application data need have
been sent.
Before that it raises `SERVER_CERT_CHAIN_BEFORE_HANDSHAKE` (a handshake that
failed never returns DONE), and on a server-mode connection
`SERVER_CERT_CHAIN_SERVER_MODE`. On a connection that verifies it is the chain
as sent, not the one the client built: a root the server did not send is not
in it. s2n keeps at most seven certificates.

Its one use without verification is a caller that pins a CA by hash and does
not trust it yet. `UnverifiedChainProbe` is a client connection that verifies
nothing and has no `send` or `recv`: the caller runs its handshake only to read
the chain, checks the SHA-256 of the certificate the chain ends in, closes, and
then opens a new connection that trusts that CA alone and verifies. The
example serves the test leaf and its root, and runs both handshakes over
loopback TCP:

```mojo module
from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.tcp_stream import TcpListener
from crypto import sha256
from encoding import pem_decode, pem_encode
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    UnverifiedChainProbe,
    server_cert_chain,
)
from std.testing import assert_equal, assert_true

def pem(name: String) raises -> String:
    """The text of one of the library's throwaway test certificates or keys
    (tests/fixtures/tls), embedded so the example needs no file of the
    repository."""
    if name == "leaf_cert.pem":
        return """-----BEGIN CERTIFICATE-----
MIIDWDCCAkCgAwIBAgIUI9gxjQig0enNvsyCYkea74tMWB0wDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYa29taXJhX2h0dHAgVGVzdCBSb290IENBMB4XDTI2MDkx
NTAwMDAwMFoXDTMxMDkxNDAwMDAwMFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIB
IjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAnu9ybm4mdJzBlmn8D8vabkWB
abwjRqJJkgr7tD/6yorl/eXbOdquH9Hjdp5eD3Q0UbKRc8yJaHK2TMB1r2i9TaV4
1e/yccbc8pG9mtZ31/Ante2rU+5vCD6UrKNg3RZ4vvnHz5Vinrxit1rgKwZ2zphB
GyEl+vSb8LEMvfZ4IB0lI6g7kul09oI8U3rUdd8PAUztdN12R8bgI12KNOFkGTMH
EvmTGbRoyd0iMXJFZnFzpagPYamG9dzsW9Mqb6epT3A4MG72OPWIkeD4weIj02NA
i/bdfuGNtXip/gg/nKsjdFQ2/n4JjkI8sdcVHApTrgwR2mt2t90aP47NvyWERwID
AQABo4GSMIGPMBoGA1UdEQQTMBGCCWxvY2FsaG9zdIcEfwAAATAMBgNVHRMBAf8E
AjAAMA4GA1UdDwEB/wQEAwIFoDATBgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4E
FgQUbTQyKoYFFxs9eLpkbXumW2EN8oswHwYDVR0jBBgwFoAUM2M353qchkPIcADf
7MGqvGUzWbUwDQYJKoZIhvcNAQELBQADggEBALkbROiZWzsOHQTls4LXO5XJoS9v
fBV5MeAYG0kMdtX5Ty8T5YpBbx5cgPulQ4BXB3bE+xrlUZKSSzjwB3IPrn5YhpKo
n5D/KFHt5ActrLFir0jz/rFWeye5zvRzNEFcy2uPFTxoec4nDLwKGc8q0NjC8sAw
3TW/orwz1tx02FRjASFFi6BNxFjOS933wNl2FlDeisI8rFNViVhdyhw2DioqDFhq
kK7OOsRizL0fXGdA/EtxgAshT2rwPiNV6JhzbbKYDeuHr+Sk+WNgpfKa3Ss13Ggr
ofTxbqx7qs8lPbP7uuYXBS1ArKL/eEb+xAmWpnO+5mg/2hu2r4ALfte60lw=
-----END CERTIFICATE-----
"""
    if name == "leaf_key.pem":
        return """-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCe73JubiZ0nMGW
afwPy9puRYFpvCNGokmSCvu0P/rKiuX95ds52q4f0eN2nl4PdDRRspFzzIlocrZM
wHWvaL1NpXjV7/Jxxtzykb2a1nfX8Ce17atT7m8IPpSso2DdFni++cfPlWKevGK3
WuArBnbOmEEbISX69JvwsQy99nggHSUjqDuS6XT2gjxTetR13w8BTO103XZHxuAj
XYo04WQZMwcS+ZMZtGjJ3SIxckVmcXOlqA9hqYb13Oxb0ypvp6lPcDgwbvY49YiR
4PjB4iPTY0CL9t1+4Y21eKn+CD+cqyN0VDb+fgmOQjyx1xUcClOuDBHaa3a33Ro/
js2/JYRHAgMBAAECggEABqV+JD7C/kQX7GcI6CLe7ZbxLy9zojPjM7z12GHckQp3
TRjcWXJbBHBN54X+lP2HupWRyO/tccq/njy7hIGyzkPJ5oMe9mxvN6L/SjGx1/vu
Yoif45CoYAXjSHJEo2TvLmgFAm9S1880/vSeme4D8JEkF92uWEJRIHhRpMK2ifvd
IP6IPPO0i7A0v3MV6aOROqlzBff6yP0ifQ95N4mEN2D2YBapswPYD8vzSfEeQm1l
d65sGVmzsA3Ss5n81WZfwmPP8NXxt4fncJO4AB01m3cNMCnYbY42XoHY8Ee2mMVy
FmWczcC/jdPrZkcSAPr+7O0I/G5QK+NdJDby+cVxMQKBgQDXRawUNqL0iHvY952Y
49xJdkIDXl3684m+ptuaAEYxyJnbsn7ncUTuWPsbHmVmYmUzjM4al95akowI0+X3
Ql6/nM7IiqA38guQLKeR3qGygbbvMOzNLF/Q9yHMkzZ8vzpnEBNYpb592MVmVkaD
kPcvuVqRSibJ0lGMzqhwXsIZ/QKBgQC9ATNGG9RHkeK6Upnp/RraIjziy03nt2Ib
XY/cftQC94BoffYdBeLUdR3FA5GdvCfosO4HPfMOFZWBEgssoh5lvALsUWCoODDe
odTHXNFwEqeWHWsHOWnk52snsh9FJ6oh+MzOVvvztijXpZ/cc6EhGUAs63/222A9
Vh1NTip4kwKBgGLpAEfJUtZIX58xJpg5Gd4nF+20Tjof7ApNYFlCBv6YzRjEyspM
oP9iov2y2aRRUW5+I7TUUrYK34yuz9rsA9zGj7xU9Yi/DdEQs22yfVkngIYmVKdw
3BWHd2Anw8FNm+f+2uTAQuZP02NSANQyp2CmKZbYGzpgCFhKG9qFr2mBAoGASOft
n12cxP7BNp4mQNwhP4N1eQZzRq62aVft5mAF6B8QqT3tccSTeuCyWwzFXtL1kgyt
xJ1g5E3vHZqYNN9UWmnrtrytTDZgo4BJU526LEEF5CH05xR+hI3AB8/tv/9M4U3X
ssBa7+eUWZrJz3/K57mVx74P3mlA9mgBZZCBUYECgYEArz/q+zaINEd9ywTEMG+7
xQg931sRVS4NPjWwzICrq94guVit2O5zCqTdaGxeuQEd+EnSJBDolt6+GIqpyViz
rDk0SBMtuaUQMnLQ9LeiLijq6GKvVw0X+sd1kxymCe13Syl9Mi2PQE2pAZWltaN9
yO1yyz6SBTGY6m3ezKE9FAA=
-----END PRIVATE KEY-----
"""
    if name == "root_ca.pem":
        return """-----BEGIN CERTIFICATE-----
MIIDOjCCAiKgAwIBAgIUL+tVwI06lBOxNkCi4+ybAbBf6vIwDQYJKoZIhvcNAQEL
BQAwIzEhMB8GA1UEAwwYa29taXJhX2h0dHAgVGVzdCBSb290IENBMB4XDTI2MDkx
NTAwMDAwMFoXDTM2MDkxMjAwMDAwMFowIzEhMB8GA1UEAwwYa29taXJhX2h0dHAg
VGVzdCBSb290IENBMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAz2xx
ZC7stVW5viy1U4Hfg/OuwuieFX3Mh0bmy1M/Oqp/5VmbK9Ej9NWITuGdaDasVdF1
Pwjtf2AAdUBMTj33ic7V6zBv2KJdKz0lX57OAvkXmFte6BzAfH4x9GD50FN0P5lR
IKRqhqPvdWZ/JapzyT9qCHzAnawnyX7Omwg2lIFyAdxEfF78pHlo/bkmGZoNrWme
ZD+EV1U0qn09AXfvOHu0EYmhS1x7UwtB7dXgVSjbd6QLFYtOootOreCRDvNZL4hb
QrEQluWjrC+Jz+aizK1NFubpztpJzikvFltGipJjXfqdegiQ6AWkhntP88/KpcsB
gbOrBsj0IGWf5v92rwIDAQABo2YwZDAdBgNVHQ4EFgQUM2M353qchkPIcADf7MGq
vGUzWbUwHwYDVR0jBBgwFoAUM2M353qchkPIcADf7MGqvGUzWbUwEgYDVR0TAQH/
BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwDQYJKoZIhvcNAQELBQADggEBAGcV
2S2P/mIMXEdqlWiuFtev7J0kR9UH+ArgER2uF/tBYmatuV1yyGYsUib8MU0YgWA7
OPJRXmUh8r0pgQHJcgxb2rWykDOOLSJ3cCY9IHcCs6fHMgocYKYossVYa6zmZgpV
C8tiCepgvvXdsgnyt3qqWApE/tqcp4Mtr5ivsYzjbnu8DBEt4a245sV/qHgAEz77
moB8gb8OiOttvhmrDNkDaNlD85fPlwJLEUTsO4YpgRpsr+Dy4+xle9DeylZ8PSHB
A5SMd2fS+AH2zDU4fjEJzk4XI4ztVlsOnX9fwPJGcgu6tEOBcNyRuod6wSqAkcdv
syLPHd+jRNKe+6wHopk=
-----END CERTIFICATE-----
"""
    raise Error("no embedded test PEM named " + name)


def loopback_pair() raises -> Tuple[Int32, Int32]:
    """The two ends (server, client) of a loopback TCP connection."""
    var listener = TcpListener.bind_loopback(0, 1)
    var client_fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    if try_io_connect(client_fd, Span[UInt8](addr)).is_error():
        close_fd(client_fd)
        raise Error("connect failed")
    _ = wait_readable(listener.fd(), -1, -1)
    var accepted = listener.try_accept()
    if not accepted.is_ready():
        close_fd(client_fd)
        raise Error("accept failed")
    return (Int32(accepted.value()), client_fd)


def step(mut server: TlsConnection, s: UInt8, server_fd: Int32, c: UInt8, client_fd: Int32) raises -> UInt8:
    """One server handshake step, after waiting for either end to be readable
    when neither is blocked on a write."""
    if s != TLS_OUTCOME_BLOCKED_ON_WRITE and c != TLS_OUTCOME_BLOCKED_ON_WRITE:
        _ = wait_readable(server_fd if s != TLS_OUTCOME_DONE else -1, client_fd if c != TLS_OUTCOME_DONE else -1, 1000)
    return server.handshake() if s != TLS_OUTCOME_DONE else s


def ended(s: UInt8, c: UInt8) -> Bool:
    return s == TLS_OUTCOME_ERROR or c == TLS_OUTCOME_ERROR or (s == TLS_OUTCOME_DONE and c == TLS_OUTCOME_DONE)


def main() raises:
    var server_config = TlsConfig()
    server_config.load_cert(pem("leaf_cert.pem") + pem("root_ca.pem"), pem("leaf_key.pem"))
    var root_pem = pem("root_ca.pem")
    var pin = sha256(Span(pem_decode(root_pem.as_bytes(), "CERTIFICATE")))

    # 1. Probe: verify nothing, send no application data, read the chain.
    var fds = loopback_pair()
    var server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var probe = UnverifiedChainProbe()
    probe.set_server_name("localhost")
    probe.bind_fd(fds[1])
    var s = UInt8(255)
    var c = UInt8(255)
    for _ in range(64):
        s = step(server, s, fds[0], c, fds[1])
        if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
            c = probe.handshake()
        if ended(s, c):
            break
    assert_equal(c, TLS_OUTCOME_DONE)
    var chain = probe.server_cert_chain()
    close_fd(fds[0])
    close_fd(fds[1])
    assert_equal(len(chain), 2)  # the leaf, then the root, as the server sent them

    # 2. The CA the chain ends in is the pinned one.
    var ca = chain[len(chain) - 1].copy()
    var got = sha256(Span(ca))
    for i in range(32):
        assert_equal(got[i], pin[i])

    # 3. A new connection that trusts that CA alone and verifies.
    var trusted = TlsConfig()
    trusted.wipe_trust()
    trusted.add_trust_pem(pem_encode("CERTIFICATE", Span(ca)))
    fds = loopback_pair()
    server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var conn = TlsConnection.new_client(trusted)
    conn.set_server_name("localhost")
    conn.bind_fd(fds[1])
    s = UInt8(255)
    c = UInt8(255)
    for _ in range(64):
        s = step(server, s, fds[0], c, fds[1])
        if c != TLS_OUTCOME_DONE and s != TLS_OUTCOME_ERROR:
            c = conn.handshake()
        if ended(s, c):
            break
    assert_equal(c, TLS_OUTCOME_DONE)
    assert_equal(len(server_cert_chain(conn)), 2)
    close_fd(fds[0])
    close_fd(fds[1])
```

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/http_core`, version 0.1.0 (`mopm.toml`). The library is `src/http_core/`, its tests are `tests/`. It depends on async_rt, awslc, clock, containers, crypto and encoding, sibling directories (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.<name> >=0.1,<0.2` for each of them as a dependency and holds none of those packages' files: installing `http_core` installs them with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/http_core:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.http_core-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:http_core` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
