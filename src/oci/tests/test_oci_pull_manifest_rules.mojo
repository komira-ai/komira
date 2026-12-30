# =============================================================================
# test_oci_pull_manifest_rules.mojo — a pulled manifest is taken only when it
#   hashes to its pin and is an image of the Docker or OCI kind, within the
#   limits; a config is taken only for the pull's platform.
# =============================================================================
#
#   (1) an OCI and a Docker image manifest give their config and layers in
#       order, with the OCI `tar`, OCI `tar+gzip` and Docker `tar.gzip` layer
#       types; a manifest that states no media type is an OCI manifest;
#   (2) every other shape is refused naming the rule: schema, media types,
#       a missing config or layers, foreign or `urls` layers, descriptors
#       without a type, a malformed digest, a size that is not a
#       non-negative integer, bytes that are not a JSON object, bytes that
#       do not hash to the pin;
#   (3) the limits on layers, the config and the total are held, and their
#       boundary values pass;
#   (4) a config that states another platform is refused, one that leaves a
#       field out is not;
#   (5) a config is checked against its size, digest and platform when it is
#       fetched; a manifest the registry does not serve, or above the limit,
#       is refused; a malformed pin is refused before any request; a puller
#       names a registry and a repository.
# =============================================================================

from std.testing import assert_equal, assert_raises, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from oci.oci_auth import OciAuth
from oci.oci_digest import digest_of_bytes
from oci.oci_fake_registry import FakeOciRegistry
from oci.oci_pull import OciPuller
from oci.oci_pull_manifest import (
    MEDIA_TYPE_DOCKER_CONFIG,
    MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP,
    MEDIA_TYPE_OCI_CONFIG,
    MEDIA_TYPE_OCI_LAYER_TAR,
    MEDIA_TYPE_OCI_LAYER_TAR_GZIP,
    PULL_MAX_CONFIG_BYTES,
    PULL_MAX_LAYERS,
    PULL_MAX_MANIFEST_BYTES,
    PULL_MAX_TOTAL_BYTES,
    OciPlatform,
    OciPullKind,
    check_config_platform,
    parse_pulled_manifest,
)
from oci.oci_ref import MEDIA_TYPE_DOCKER_MANIFEST, MEDIA_TYPE_OCI_MANIFEST

# The runtime the test passes to every registry call: the program's own.
comptime _RT = BlockingRuntime[NoopSink]

comptime _HOST: String = "registry.example.com"
comptime _REPO: String = "team/app"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var src = s.as_bytes()
    for i in range(len(src)):
        out.append(src[i])
    return out^


def _hex(n: Int) -> String:
    var two = String("0123456789abcdef")
    var pair = String(two[byte = (n >> 4) & 15]) + String(two[byte = n & 15])
    return String("sha256:") + pair * 32


def _desc(media: String, digest: String, size: Int) -> String:
    return (
        String('{"mediaType":"') + media + String('","digest":"') + digest
        + String('","size":') + String(size) + String("}")
    )


def _doc(head: String, config: String, layers: String) -> List[UInt8]:
    """A manifest: `head` (fields ending in a comma, or empty), then the config
    and layers fields when not empty."""
    var body = String("{") + head
    var parts = List[String]()
    if config.byte_length() > 0:
        parts.append(String('"config":') + config)
    if layers.byte_length() > 0:
        parts.append(String('"layers":') + layers)
    for i in range(len(parts)):
        if i > 0:
            body += String(",")
        body += parts[i]
    return _bytes(body + String("}"))


def _oci_head() -> String:
    return String('"schemaVersion":2,"mediaType":"') + MEDIA_TYPE_OCI_MANIFEST + String('",')


def _good_config() -> String:
    return _desc(MEDIA_TYPE_OCI_CONFIG, _hex(1), 10)


def _kind() -> OciPullKind:
    return OciPullKind(OciPlatform(String("linux"), String("amd64")), False)


def _parsed(bytes: List[UInt8]) raises -> Int:
    """Parse under its own digest; the layer count."""
    return len(parse_pulled_manifest(bytes, digest_of_bytes(Span(bytes)), _kind()).layers)


def _refused(bytes: List[UInt8], needle: String) raises:
    var said = String("")
    try:
        _ = _parsed(bytes)
    except e:
        said = String(e)
    assert_true(
        said.find(needle).or_else(-1) >= 0,
        String("must be refused naming '") + needle + String("', got: '") + said + String("'"),
    )


def _layers(media: String, count: Int, size: Int) -> String:
    var out = String("[")
    for i in range(count):
        if i > 0:
            out += String(",")
        out += _desc(media, _hex(i % 256), size)
    return out + String("]")


def test_image_manifests_give_config_and_layers_in_order() raises:
    var layers = (
        String("[") + _desc(MEDIA_TYPE_OCI_LAYER_TAR, _hex(2), 20) + String(",")
        + _desc(MEDIA_TYPE_OCI_LAYER_TAR_GZIP, _hex(3), 30) + String(",")
        + _desc(MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP, _hex(4), 40) + String("]")
    )
    var bytes = _doc(_oci_head(), _good_config(), layers)
    var pin = digest_of_bytes(Span(bytes))
    var m = parse_pulled_manifest(bytes, pin, _kind())
    assert_equal(m.digest, pin)
    assert_equal(m.index_digest, String(""), "pinned directly, not from an index")
    assert_true(m.bytes == bytes, "the bytes are kept exactly")
    assert_equal(m.config.digest, _hex(1))
    assert_equal(m.config.size, 10)
    assert_equal(m.config.media_type, String(MEDIA_TYPE_OCI_CONFIG))
    assert_equal(len(m.layers), 3)
    assert_equal(m.layers[0].media_type, String(MEDIA_TYPE_OCI_LAYER_TAR))
    assert_equal(m.layers[1].digest, _hex(3))
    assert_equal(m.layers[2].size, 40)

    var docker = _doc(
        String('"schemaVersion":2,"mediaType":"') + MEDIA_TYPE_DOCKER_MANIFEST + String('",'),
        _desc(MEDIA_TYPE_DOCKER_CONFIG, _hex(1), 10),
        String("[") + _desc(MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP, _hex(5), 5) + String("]"),
    )
    var dm = parse_pulled_manifest(docker, digest_of_bytes(Span(docker)), _kind())
    assert_equal(dm.media_type, String(MEDIA_TYPE_DOCKER_MANIFEST))

    var unstated = _doc(String('"schemaVersion":2,'), _good_config(), String("[]"))
    var um = parse_pulled_manifest(unstated, digest_of_bytes(Span(unstated)), _kind())
    assert_equal(um.media_type, String(MEDIA_TYPE_OCI_MANIFEST), "an OCI manifest may leave it out")
    var empty_urls = String("[") + String(
        '{"mediaType":"application/vnd.oci.image.layer.v1.tar","digest":"'
    ) + _hex(6) + String('","size":1,"urls":[]}]')
    assert_equal(_parsed(_doc(_oci_head(), _good_config(), empty_urls)), 1, "no urls is not foreign")
    print("  test_image_manifests_give_config_and_layers_in_order: PASS")


def test_a_manifest_outside_the_image_rules_is_refused() raises:
    var cfg = _good_config()
    var one = String("[") + _desc(MEDIA_TYPE_OCI_LAYER_TAR_GZIP, _hex(2), 1) + String("]")
    _refused(_doc(String('"schemaVersion":1,'), cfg, one), String("does not have schema version 2"))
    _refused(_doc(String(""), cfg, one), String("does not have schema version 2"))
    _refused(
        _doc(String('"schemaVersion":2,"mediaType":"application/vnd.example",'), cfg, one),
        String("has media type 'application/vnd.example'"),
    )
    _refused(_doc(_oci_head(), String(""), one), String("has no config"))
    _refused(
        _doc(_oci_head(), _desc("application/vnd.example.config", _hex(1), 1), one),
        String("the config has media type 'application/vnd.example.config'"),
    )
    _refused(_doc(_oci_head(), cfg, String("")), String("has no layers"))
    _refused(_doc(_oci_head(), cfg, String("{}")), String("has no layers"))
    var not_taken = String("which an image pull does not take")
    _refused(
        _doc(_oci_head(), cfg, _layers("application/vnd.oci.image.layer.v1.tar+zstd", 1, 1)),
        not_taken,
    )
    _refused(
        _doc(_oci_head(), cfg, _layers("application/vnd.docker.image.rootfs.foreign.diff.tar.gzip", 1, 1)),
        not_taken,
    )
    var served_elsewhere = String("[") + String(
        '{"mediaType":"application/vnd.oci.image.layer.v1.tar+gzip","digest":"'
    ) + _hex(6) + String('","size":1,"urls":["https://elsewhere.example.net/l"]}]')
    _refused(_doc(_oci_head(), cfg, served_elsewhere), not_taken)
    _refused(
        _doc(_oci_head(), cfg, String('[{"digest":"') + _hex(6) + String('","size":1}]')),
        String("layer 0 has no mediaType"),
    )
    _refused(
        _doc(_oci_head(), cfg, String('[{"mediaType":5}]')), String("layer 0's 'mediaType' is not a string")
    )
    _refused(_doc(_oci_head(), cfg, String("[7]")), String("layer 0 is not an object"))
    _refused(
        _doc(_oci_head(), cfg, String("[") + _desc(MEDIA_TYPE_OCI_LAYER_TAR, String("sha256:ABC"), 1) + String("]")),
        String("malformed digest in layer 0"),
    )
    _refused(
        _doc(_oci_head(), _desc(MEDIA_TYPE_OCI_CONFIG, String("sha256:ABC"), 1), one),
        String("malformed digest"),
    )
    _refused(
        _doc(_oci_head(), String('{"mediaType":"') + MEDIA_TYPE_OCI_CONFIG + String('","digest":"') + _hex(1) + String('"}'), one),
        String("the config has no integer size"),
    )
    _refused(
        _doc(_oci_head(), String('{"mediaType":"') + MEDIA_TYPE_OCI_CONFIG + String('","digest":"') + _hex(1) + String('","size":"9"}'), one),
        String("the config has no integer size"),
    )
    _refused(
        _doc(_oci_head(), _desc(MEDIA_TYPE_OCI_CONFIG, _hex(1), -1), one), String("the config has a negative size")
    )
    _refused(_bytes(String("[]")), String("is not a JSON object"))
    _refused(_bytes(String("{")), String("is not JSON"))
    _refused(
        _bytes(String('{"schemaVersion":9,"manifests":[]}')),
        String("is an image index, and this pull takes an image manifest"),
    )

    var bytes = _doc(_oci_head(), cfg, one)
    with assert_raises(contains="the manifest pinned by " + _hex(9) + " was served as bytes that hash to"):
        _ = parse_pulled_manifest(bytes, _hex(9), _kind())
    print("  test_a_manifest_outside_the_image_rules_is_refused: PASS")


def test_the_limits_are_held_at_their_boundaries() raises:
    var cfg = _good_config()
    var media = String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP)
    assert_equal(_parsed(_doc(_oci_head(), cfg, _layers(media, PULL_MAX_LAYERS, 1))), PULL_MAX_LAYERS)
    _refused(
        _doc(_oci_head(), cfg, _layers(media, PULL_MAX_LAYERS + 1, 1)),
        String("the manifest's 129 layers is above the limit of 128"),
    )
    var at_cap = _desc(MEDIA_TYPE_OCI_CONFIG, _hex(1), PULL_MAX_CONFIG_BYTES)
    assert_equal(_parsed(_doc(_oci_head(), at_cap, _layers(media, 1, 1))), 1)
    _refused(
        _doc(_oci_head(), _desc(MEDIA_TYPE_OCI_CONFIG, _hex(1), PULL_MAX_CONFIG_BYTES + 1), _layers(media, 1, 1)),
        String("the config is above the limit of 1048576"),
    )
    # 16 GiB in all: a config of 1 byte and two layers whose sum reaches the cap.
    var cfg1 = _desc(MEDIA_TYPE_OCI_CONFIG, _hex(1), 1)
    var exact = String("[") + _desc(media, _hex(2), 8 << 30) + String(",") + _desc(media, _hex(3), (8 << 30) - 1) + String("]")
    assert_equal(_parsed(_doc(_oci_head(), cfg1, exact)), 2)
    var over = String("[") + _desc(media, _hex(2), 8 << 30) + String(",") + _desc(media, _hex(3), 8 << 30) + String("]")
    _refused(_doc(_oci_head(), cfg1, over), String("the image's blobs is above the limit of 17179869184"))
    print("  test_the_limits_are_held_at_their_boundaries: PASS")


def test_layer_sizes_that_would_overflow_the_total_are_refused() raises:
    var media = String(MEDIA_TYPE_OCI_LAYER_TAR_GZIP)
    var cfg1 = _desc(MEDIA_TYPE_OCI_CONFIG, _hex(1), 1)
    var refusal = String("the image's blobs is above the limit of 17179869184")
    # 1 + Int64.max wraps negative in a running sum.
    var wraps = String("[") + _desc(media, _hex(2), 9223372036854775807) + String("]")
    _refused(_doc(_oci_head(), cfg1, wraps), refusal)
    # Two layers whose sum passes Int64.max, each far above the bound.
    var both = (
        String("[") + _desc(media, _hex(2), 1 << 62) + String(",")
        + _desc(media, _hex(3), 1 << 62) + String("]")
    )
    _refused(_doc(_oci_head(), cfg1, both), refusal)
    # One layer one byte past the bound.
    var just_over = String("[") + _desc(media, _hex(2), PULL_MAX_TOTAL_BYTES) + String("]")
    _refused(_doc(_oci_head(), cfg1, just_over), refusal)
    # Exactly at the bound.
    var at_bound = String("[") + _desc(media, _hex(2), PULL_MAX_TOTAL_BYTES - 1) + String("]")
    assert_equal(_parsed(_doc(_oci_head(), cfg1, at_bound)), 1)
    print("  test_layer_sizes_that_would_overflow_the_total_are_refused: PASS")


def test_a_config_for_another_platform_is_refused() raises:
    var kind = _kind()
    check_config_platform(_bytes(String("{}")), kind)
    check_config_platform(_bytes(String('{"os":"linux","architecture":"amd64"}')), kind)
    with assert_raises(contains="the config is for linux/arm64, not linux/amd64"):
        check_config_platform(_bytes(String('{"os":"linux","architecture":"arm64"}')), kind)
    with assert_raises(contains="the config is for unstated/arm64, not linux/amd64"):
        check_config_platform(_bytes(String('{"architecture":"arm64"}')), kind)
    with assert_raises(contains="the config is for windows/unstated, not linux/amd64"):
        check_config_platform(_bytes(String('{"os":"windows"}')), kind)
    with assert_raises(contains="the config is not JSON"):
        check_config_platform(_bytes(String("os=linux")), kind)
    print("  test_a_config_for_another_platform_is_refused: PASS")


def _image(mut reg: FakeOciRegistry, config: List[UInt8], declared: List[UInt8]) -> String:
    """Seed a manifest whose config descriptor is `declared`'s digest and size,
    and serve `config` under that digest."""
    var cd = digest_of_bytes(Span(declared))
    reg.seed_blob_as(_REPO, cd, config)
    var bytes = _doc(
        _oci_head(),
        _desc(MEDIA_TYPE_OCI_CONFIG, cd, len(declared)),
        String("[") + _desc(MEDIA_TYPE_OCI_LAYER_TAR_GZIP, _hex(2), 1) + String("]"),
    )
    return reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_MANIFEST, bytes)


def test_a_fetched_config_is_checked_against_its_descriptor() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var good = _bytes(String('{"os":"linux","architecture":"amd64"}'))
    var swapped = _bytes(String('{"os":"linux","architecture":"AMD64"}'))
    var short = _bytes(String("{}"))
    var arm = _bytes(String('{"os":"linux","architecture":"arm64"}'))
    var reg = FakeOciRegistry(_HOST)
    var ok = _image(reg, good, good)
    var bad_digest = _image(reg, swapped, _bytes(String('{"os":"linux","architecture":"amd65"}')))
    var bad_size = _image(reg, short, _bytes(String('{"os":"linux"}')))
    var other = _image(reg, arm, arm)
    var puller = OciPuller[FakeOciRegistry](reg^, String(_HOST), String(_REPO), OciAuth.none())
    var kind = _kind()
    var m = puller.fetch_manifest[_RT](ok, kind, rt.reactor())
    assert_true(puller.fetch_config[_RT](m, kind, rt.reactor()) == good, "the config's bytes")
    with assert_raises(contains="was served as bytes that hash to " + digest_of_bytes(Span(swapped))):
        _ = puller.fetch_config[_RT](puller.fetch_manifest[_RT](bad_digest, kind, rt.reactor()), kind, rt.reactor())
    with assert_raises(contains="is 2 bytes; its descriptor declares 14"):
        _ = puller.fetch_config[_RT](puller.fetch_manifest[_RT](bad_size, kind, rt.reactor()), kind, rt.reactor())
    with assert_raises(contains="the config is for linux/arm64"):
        _ = puller.fetch_config[_RT](puller.fetch_manifest[_RT](other, kind, rt.reactor()), kind, rt.reactor())
    print("  test_a_fetched_config_is_checked_against_its_descriptor: PASS")


def test_a_manifest_the_registry_will_not_give_is_refused() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var reg = FakeOciRegistry(_HOST)
    var huge = List[UInt8](length=PULL_MAX_MANIFEST_BYTES + 1, fill=UInt8(32))
    var big = reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_MANIFEST, huge)
    var garbage = reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_MANIFEST, _bytes(String("not json")))
    var puller = OciPuller[FakeOciRegistry](reg^, String(_HOST), String(_REPO), OciAuth.none())
    with assert_raises(contains="answered 404"):
        _ = puller.fetch_manifest[_RT](_hex(3), _kind(), rt.reactor())
    with assert_raises(contains="is above the limit of 4194304 bytes"):
        _ = puller.fetch_manifest[_RT](big, _kind(), rt.reactor())
    var selecting = OciPullKind(OciPlatform(String("linux"), String("amd64")), True)
    with assert_raises(contains="is not JSON"):
        _ = puller.fetch_manifest[_RT](garbage, selecting, rt.reactor())
    var calls = puller.transport().call_count()
    with assert_raises(contains="malformed digest"):
        _ = puller.fetch_manifest[_RT](String("sha256:ABC"), _kind(), rt.reactor())
    assert_equal(puller.transport().call_count(), calls, "a malformed pin sends nothing")
    with assert_raises(contains="a pull names a registry and a repository"):
        _ = OciPuller[FakeOciRegistry](FakeOciRegistry(_HOST), String(""), String(_REPO), OciAuth.none())
    with assert_raises(contains="a pull names a registry and a repository"):
        _ = OciPuller[FakeOciRegistry](FakeOciRegistry(_HOST), String(_HOST), String(""), OciAuth.none())
    print("  test_a_manifest_the_registry_will_not_give_is_refused: PASS")


def main() raises:
    test_image_manifests_give_config_and_layers_in_order()
    test_a_manifest_outside_the_image_rules_is_refused()
    test_the_limits_are_held_at_their_boundaries()
    test_layer_sizes_that_would_overflow_the_total_are_refused()
    test_a_config_for_another_platform_is_refused()
    test_a_fetched_config_is_checked_against_its_descriptor()
    test_a_manifest_the_registry_will_not_give_is_refused()
    print("test_oci_pull_manifest_rules: ALL PASS")
