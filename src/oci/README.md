# oci

A native OCI distribution client over the shipped HTTP client, for release
tooling that must move images without an external binary:

- `OciCopier[T]` copies an image from one registry to another by digest:
  it walks the manifest tree (an image index included), mounts or uploads
  every blob, then puts the manifests leaves first. Every manifest and blob it
  moves is checked against the digest that named it; the copy either
  reproduces the source digest at the destination or raises.
- `read_oci_layout` reads and verifies a local OCI layout directory
  (`oci-layout`, `index.json`, `blobs/sha256/*`): exactly one image
  manifest, every blob's size and sha256, the platform from the config.
- `LayoutPusher[T]` pushes a verified layout and tags it: blobs the
  registry already has are skipped, missing ones are uploaded in one PUT each,
  then the manifest by digest, then the tag, and both are read back. The
  outcome is a `PushResult` (`PUSH_UPLOADED`, `PUSH_NOOP` for a re-run,
  `PUSH_TAG_ADDED`, `PUSH_REFUSED` when the tag already names another
  digest, `PUSH_INDETERMINATE`, `PUSH_PARTIAL`, `PUSH_FAILED`).
- `OciPuller[T]` pulls from one repository, verified: `fetch_manifest`
  GETs the manifest by digest and takes it only when its bytes hash to that
  digest and it is a schema 2 OCI or Docker image manifest with OCI or Docker
  config and `tar` / `tar+gzip` layer types (no foreign layers), within the
  limits (`PULL_MAX_LAYERS`, `PULL_MAX_CONFIG_BYTES`, `PULL_MAX_TOTAL_BYTES`,
  `PULL_MAX_MANIFEST_BYTES`). With `OciPullKind(platform, True)` a pin that
  names an image index or a Docker manifest list gives the one manifest the
  index lists for the platform (no variant, or `v8`); otherwise an index is
  refused. `fetch_config` checks the config's size, digest and platform.
  `fetch_blob` streams a layer into a file through an `OciBlobReceiver`:
  each piece is counted and hashed as it arrives, a piece past the declared
  size is refused unwritten, and the file is written as `<path>.partial` and
  linked to `<path>` only once size and digest match; a blob that fails is
  never at `<path>`, and a file already there is never replaced. A 401 with a
  `WWW-Authenticate: Bearer` challenge is answered once from its https realm;
  the caller's realm credentials go only to a realm on the registry's own
  host.
- Helpers: `parse_oci_ref` (`<registry>/<repository>@sha256:...` or
  `:<tag>`), `digest_of_bytes` / `verify_digest` / `validate_digest_format`,
  `validate_oci_tag`, `resolve_upload_location` (refuses an upload session
  on another host or over plain HTTP), `OciAuth` (none, bearer or basic),
  `layout_image_digest`.
- `OciTransport` is the seam the client speaks through (`send`, and
  `fetch_into` for a blob whose body goes to a receiver in pieces);
  `HttpOciTransport` is the real one, `ScriptedOciTransport` and
  `FakeOciRegistry` (an in-process registry) are test doubles, and
  `write_test_layout` writes a real layout directory for tests.

The package never picks or starts a runtime. Every call that talks to a
registry (`copy_by_digest`, `push`, `push_by_digest`, `fetch_manifest`,
`fetch_config`, `fetch_blob`, and the seam's `send` and `fetch_into`) is
generic over `[RT: Runtime]` and takes `mut reactor: Reactor[RT.Sink]`, the
reactor of the runtime its caller drives, as the HTTP client's `send[RT]`
does. A synchronous program passes the reactor of the `BlockingRuntime` it
built. A caller with no such reactor (a task on `WorkStealingRuntime` is
handed none) passes a `Reactor` of its runtime's `Sink` that it owns.

A copy and a push do not do the `WWW-Authenticate` token exchange (the
caller passes a bearer or basic credential; only a pull answers a Bearer
challenge, for a pull token). It does not do chunked uploads (a blob above
`MAX_MONOLITHIC_BLOB_BYTES` is refused), multi-architecture layout pushes,
or tag deletion. `parse_oci_ref` never defaults the registry host or the
`latest` tag.

## Examples

References, digests and tags, all checked locally:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from oci import digest_of_bytes, parse_oci_ref, validate_oci_tag, verify_digest


def main() raises:
    var by_tag = parse_oci_ref("registry.example.com/team/app:v1.2.0")
    assert_equal(by_tag.registry, "registry.example.com")
    assert_equal(by_tag.repository, "team/app")
    assert_equal(by_tag.reference, "v1.2.0")
    assert_false(by_tag.is_digest)

    var nothing = List[UInt8]()
    var empty_digest = digest_of_bytes(Span(nothing))
    assert_equal(
        empty_digest,
        "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    )
    var by_digest = parse_oci_ref("registry.example.com:5000/team/app@" + empty_digest)
    assert_equal(by_digest.registry, "registry.example.com:5000")
    assert_true(by_digest.is_digest)
    assert_equal(by_digest.render(), "registry.example.com:5000/team/app@" + empty_digest)

    with assert_raises():
        _ = parse_oci_ref("team/app")  # no registry host
    with assert_raises():
        _ = parse_oci_ref("registry.example.com/team/app")  # no tag or digest

    verify_digest(Span(nothing), empty_digest, "empty blob")
    with assert_raises():
        verify_digest("x".as_bytes(), empty_digest, "a changed blob")

    validate_oci_tag("release-42")
    with assert_raises():
        validate_oci_tag(".hidden")  # a tag cannot start with a dot
```

Write a two-layer layout into a temporary directory, verify it, and push it
to the in-process `FakeOciRegistry` on the program's `BlockingRuntime`; a
second push of the same digest is a no-op, a push by digest needs no tag, and
a copy by digest from one repository to another keeps the digest:

```mojo module
from std.testing import assert_equal, assert_true
from std.tempfile import TemporaryDirectory
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from oci import PUSH_NOOP, PUSH_UPLOADED, FakeOciRegistry, LayoutPusher, OciAuth, OciCopier
from oci import push_outcome_name, read_oci_layout, write_test_layout


def main() raises:
    comptime Rt = BlockingRuntime[NoopSink]
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))

    # TemporaryDirectory.__exit__ swallows an error raised in its block, so the
    # checks run inside a try and any failure is re-asserted after the block.
    var failure = String()
    with TemporaryDirectory() as dir:
        try:
            var layers = List[List[UInt8]]()
            var layer_one: List[UInt8] = [1, 2, 3, 4]
            var layer_two: List[UInt8] = [5, 6, 7]
            layers.append(layer_one^)
            layers.append(layer_two^)
            var written = write_test_layout(dir, layers)
            var layout = read_oci_layout(dir)
            assert_equal(layout.manifest_digest, written)

            var host = String("registry.example.com")
            var pusher = LayoutPusher[FakeOciRegistry](
                FakeOciRegistry(host), OciAuth.basic("user", "token"), False, 0
            )
            var first = pusher.push[Rt](layout, host, "team/app", "build-1", rt.reactor())
            assert_equal(push_outcome_name(first.outcome), push_outcome_name(PUSH_UPLOADED))
            assert_equal(first.blobs_uploaded, 3)  # two layers and the config
            assert_equal(first.platform, "linux/amd64")
            assert_equal(first.reference(), "registry.example.com/team/app@" + written)
            assert_equal(pusher.transport().tag_digest("team/app", "build-1"), written)

            var again = pusher.push[Rt](layout, host, "team/app", "build-1", rt.reactor())
            assert_equal(push_outcome_name(again.outcome), push_outcome_name(PUSH_NOOP))
            assert_true(pusher.transport().has_manifest("team/app", written))

            var pinned = pusher.push_by_digest[Rt](layout, host, "team/pinned", written, rt.reactor())
            assert_true(pinned.is_success())
            assert_true(pusher.transport().has_manifest("team/pinned", written))

            var source = FakeOciRegistry(host)
            var blobs = layout.push_blobs()
            for i in range(len(blobs)):
                _ = source.seed_blob("team/app", layout.read_blob(blobs[i]))
            _ = source.seed_manifest("team/app", layout.manifest_media_type, layout.manifest_raw)
            var copier = OciCopier[FakeOciRegistry](source^, "token", "token")
            var copied = copier.copy_by_digest[Rt](
                host + "/team/app@" + written, host + "/team/release@" + written, rt.reactor()
            )
            assert_equal(copied, written)
            assert_true(copier.transport().has_manifest("team/release", written))
        except e:
            failure = String(e)
    assert_equal(failure, "")
```

Pull an image through an index for one platform from the in-process
`FakeOciRegistry`; the layer is written to a file only once it is verified:

```mojo module
from std.testing import assert_equal, assert_true
from std.pathlib import Path
from std.tempfile import TemporaryDirectory
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from oci import FakeOciRegistry, OciAuth, OciPlatform, OciPullKind, OciPuller
from oci import MEDIA_TYPE_OCI_CONFIG, MEDIA_TYPE_OCI_INDEX
from oci import MEDIA_TYPE_OCI_LAYER_TAR_GZIP, MEDIA_TYPE_OCI_MANIFEST


def main() raises:
    var host = String("registry.example.com")
    var repo = String("team/app")
    var reg = FakeOciRegistry(host)
    var config: List[UInt8] = [123, 125]  # "{}": a config that states no platform
    var layer: List[UInt8] = [1, 2, 3, 4]
    var config_digest = reg.seed_blob(repo, config)
    var layer_digest = reg.seed_blob(repo, layer)

    var manifest_text = (
        String('{"schemaVersion":2,"config":{"mediaType":"') + MEDIA_TYPE_OCI_CONFIG
        + '","digest":"' + config_digest + '","size":2},"layers":[{"mediaType":"'
        + MEDIA_TYPE_OCI_LAYER_TAR_GZIP + '","digest":"' + layer_digest + '","size":4}]}'
    )
    var manifest = List[UInt8]()
    for i in range(manifest_text.byte_length()):
        manifest.append(manifest_text.as_bytes()[i])
    var manifest_digest = reg.seed_manifest(repo, MEDIA_TYPE_OCI_MANIFEST, manifest)

    var index_text = (
        String('{"schemaVersion":2,"manifests":[{"mediaType":"') + MEDIA_TYPE_OCI_MANIFEST
        + '","digest":"' + manifest_digest + '","size":' + String(len(manifest))
        + ',"platform":{"os":"linux","architecture":"arm64"}}]}'
    )
    var index = List[UInt8]()
    for i in range(index_text.byte_length()):
        index.append(index_text.as_bytes()[i])
    var index_digest = reg.seed_manifest(repo, MEDIA_TYPE_OCI_INDEX, index)

    comptime Rt = BlockingRuntime[NoopSink]
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var puller = OciPuller[FakeOciRegistry](reg^, host, repo, OciAuth.none())
    var kind = OciPullKind(OciPlatform.linux("aarch64"), True)
    var picked = puller.fetch_manifest[Rt](index_digest, kind, rt.reactor())
    assert_equal(picked.digest, manifest_digest)
    assert_equal(picked.index_digest, index_digest)
    _ = puller.fetch_config[Rt](picked, kind, rt.reactor())

    # TemporaryDirectory.__exit__ swallows an error raised in its block, so the
    # checks run inside a try and any failure is re-asserted after the block.
    var failure = String()
    with TemporaryDirectory() as dir:
        try:
            var path = dir + "/layer"
            puller.fetch_blob[Rt](picked.layers[0], path, rt.reactor())
            assert_true(Path(path).read_bytes() == layer)
        except e:
            failure = String(e)
    assert_equal(failure, "")
```

The transport seam itself: `send` and `fetch_into` take the caller's runtime
as `[RT]` and its reactor, like every registry call. `ScriptedOciTransport`
replays queued answers and records each request; its `fetch_into` is the
seam's default, which hands a 2xx body to the receiver in pieces:

```mojo module
from std.testing import assert_equal, assert_true
from std.pathlib import Path
from std.tempfile import TemporaryDirectory
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_core.codec.types import HTTP_METHOD_GET
from oci import MEDIA_TYPE_OCI_LAYER_TAR_GZIP, OciBlobDescriptor, OciBlobReceiver
from oci import OciRequest, OciResponse, ScriptedOciTransport, digest_of_bytes


def main() raises:
    comptime Rt = BlockingRuntime[NoopSink]
    var rt = Rt.new(NoopSink(_placeholder=UInt8(0)))
    var layer: List[UInt8] = [1, 2, 3, 4]
    var digest = digest_of_bytes(Span(layer))
    var path = String("/v2/team/app/blobs/") + digest

    var transport = ScriptedOciTransport()
    var found = OciResponse(200)
    found.with_body(layer.copy())
    transport.queue(found^)
    var again = OciResponse(200)
    again.with_body(layer.copy())
    transport.queue(again^)

    var got = transport.send[Rt](OciRequest(HTTP_METHOD_GET, "registry.example.com", path.copy()), rt.reactor())
    assert_equal(got.status, 200)
    assert_true(got.body == layer)
    assert_equal(transport.call_path(0), path)

    # TemporaryDirectory.__exit__ swallows an error raised in its block, so the
    # checks run inside a try and any failure is re-asserted after the block.
    var failure = String()
    with TemporaryDirectory() as dir:
        try:
            var file = dir + "/layer"
            var receiver = OciBlobReceiver(
                OciBlobDescriptor(String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP), digest.copy(), len(layer)), file.copy()
            )
            var streamed = transport.fetch_into[Rt](
                OciRequest(HTTP_METHOD_GET, "registry.example.com", path.copy()), receiver, rt.reactor()
            )
            assert_equal(streamed.status, 200)
            assert_equal(len(streamed.body), 0)  # the body went to the receiver
            receiver.finish()
            assert_true(Path(file).read_bytes() == layer)
        except e:
            failure = String(e)
    assert_equal(failure, "")
    assert_equal(transport.call_count(), 2)
```

The bearer sign-in's pieces, as the puller uses them: read a registry's
`WWW-Authenticate` challenge, escape the scope for the token request, and read
the token out of the realm's answer:

```mojo module
from std.testing import assert_equal, assert_raises, assert_true
from oci import parse_bearer_challenge, query_escape, token_from_answer


def main() raises:
    var challenge = parse_bearer_challenge(
        'Bearer realm="https://registry.example.com/token",'
        + 'service="registry.example.com",scope="repository:team/app:pull"'
    )
    assert_equal(challenge.realm, "https://registry.example.com/token")
    assert_equal(challenge.service.value(), "registry.example.com")
    assert_equal(challenge.scope.value(), "repository:team/app:pull")
    with assert_raises():
        _ = parse_bearer_challenge('Basic realm="registry"')  # only Bearer is answered

    assert_equal(query_escape("repository:team/app:pull"), "repository:team/app:pull")
    assert_equal(query_escape("a b&c"), "a%20b%26c")

    var answer: List[UInt8] = [123, 34, 116, 111, 107, 101, 110, 34, 58, 34, 116, 34, 125]  # {"token":"t"}
    assert_equal(token_from_answer(answer), "t")
    var empty: List[UInt8] = [123, 125]  # {}
    with assert_raises():
        _ = token_from_answer(empty)  # an answer with no token
```
