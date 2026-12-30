# =============================================================================
# test_oci_pull_index_platform.mojo — a pull pinned to an image index takes
#   the one manifest the index lists for its platform, and nothing else.
# =============================================================================
#
#   (1) from an OCI index and from a Docker manifest list, the platform's
#       manifest is fetched by its own digest and checked; the pull records
#       the index it came from, and its config and layers are fetched;
#   (2) an entry is a candidate only with no variant or the variant `v8`;
#   (3) an index with no entry for the platform names what it lists (sixteen
#       at most), and one with two digests for it is refused;
#   (4) an index is refused when the kind takes a manifest only, an entry
#       that is not an image manifest is refused, and a child that is itself
#       an index is refused;
#   (5) an index or a child whose bytes do not hash to their pin is refused;
#   (6) a malformed index is refused by name;
#   (7) the Linux platform names of the machine names.
# =============================================================================

from std.pathlib import Path
from std.tempfile import mkdtemp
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
    MEDIA_TYPE_OCI_LAYER_TAR_GZIP,
    OciPlatform,
    OciPullKind,
    select_index_platform,
)
from oci.oci_ref import (
    MEDIA_TYPE_DOCKER_MANIFEST,
    MEDIA_TYPE_DOCKER_MANIFEST_LIST,
    MEDIA_TYPE_OCI_INDEX,
    MEDIA_TYPE_OCI_MANIFEST,
)
from oci.oci_transport import OciResponse, ScriptedOciTransport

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


def _seed_image(
    mut reg: FakeOciRegistry,
    os: String,
    arch: String,
    manifest_media: String,
    config_media: String,
    layer_media: String,
) -> String:
    """Seed a one-layer image for `os/arch`; return its manifest digest."""
    var config = _bytes(String('{"os":"') + os + String('","architecture":"') + arch + String('"}'))
    var layer = _bytes(String("layer of ") + os + String("/") + arch)
    var cd = reg.seed_blob(_REPO, config)
    var ld = reg.seed_blob(_REPO, layer)
    var manifest = _bytes(
        String('{"schemaVersion":2,"mediaType":"') + manifest_media
        + String('","config":') + _desc(config_media, cd, len(config))
        + String(',"layers":[') + _desc(layer_media, ld, len(layer)) + String("]}")
    )
    return reg.seed_manifest(_REPO, manifest_media, manifest)


def _entry(media: String, digest: String, os: String, arch: String, variant: String = "") -> String:
    var out = String('{"mediaType":"') + media + String('","digest":"') + digest + String('","size":1')
    if os.byte_length() > 0:
        out += String(',"platform":{"architecture":"') + arch + String('","os":"') + os + String('"')
        if variant.byte_length() > 0:
            out += String(',"variant":"') + variant + String('"')
        out += String("}")
    return out + String("}")


def _index(media: String, entries: List[String]) -> List[UInt8]:
    var body = String('{"schemaVersion":2,"mediaType":"') + media + String('","manifests":[')
    for i in range(len(entries)):
        if i > 0:
            body += String(",")
        body += entries[i]
    return _bytes(body + String("]}"))


def _kind(arch: String, select: Bool = True) -> OciPullKind:
    return OciPullKind(OciPlatform(String("linux"), arch.copy()), select)


def _selected(bytes: List[UInt8], arch: String = "arm64") raises -> String:
    return select_index_platform(bytes, digest_of_bytes(Span(bytes)), _kind(arch))


def _puller(var reg: FakeOciRegistry) raises -> OciPuller[FakeOciRegistry]:
    return OciPuller[FakeOciRegistry](reg^, String(_HOST), String(_REPO), OciAuth.none())


def test_the_platform_is_picked_from_an_oci_index() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var reg = FakeOciRegistry(_HOST)
    var oci_m = String(MEDIA_TYPE_OCI_MANIFEST)
    var amd = _seed_image(reg, "linux", "amd64", oci_m, MEDIA_TYPE_OCI_CONFIG, MEDIA_TYPE_OCI_LAYER_TAR_GZIP)
    var arm = _seed_image(reg, "linux", "arm64", oci_m, MEDIA_TYPE_OCI_CONFIG, MEDIA_TYPE_OCI_LAYER_TAR_GZIP)
    var entries = List[String]()
    entries.append(_entry(oci_m, amd, "linux", "amd64"))
    entries.append(_entry(oci_m, arm, "linux", "arm64"))
    entries.append(_entry(oci_m, arm, "linux", "arm64"))  # listed twice, one digest
    var idx = reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_INDEX, _index(MEDIA_TYPE_OCI_INDEX, entries))
    var puller = _puller(reg^)
    var kind = _kind("arm64")
    var m = puller.fetch_manifest[_RT](idx, kind, rt.reactor())
    assert_equal(m.digest, arm, "the arm64 manifest is the one taken")
    assert_equal(m.index_digest, idx, "the index it came from is recorded")
    assert_equal(m.media_type, oci_m)
    assert_equal(len(m.layers), 1)
    assert_true(
        puller.transport().call_path(1).endswith(String("/manifests/") + arm),
        "the child is fetched by its own digest",
    )
    var config = puller.fetch_config[_RT](m, kind, rt.reactor())
    assert_equal(String(unsafe_from_utf8=Span(config)), String('{"os":"linux","architecture":"arm64"}'))
    var path = mkdtemp() + String("/layer")
    puller.fetch_blob[_RT](m.layers[0], path, rt.reactor())
    assert_equal(Path(path).read_text(), String("layer of linux/arm64"))
    print("  test_the_platform_is_picked_from_an_oci_index: PASS")


def test_a_docker_manifest_list_is_read_the_same_way() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var reg = FakeOciRegistry(_HOST)
    var dm = String(MEDIA_TYPE_DOCKER_MANIFEST)
    var amd = _seed_image(reg, "linux", "amd64", dm, MEDIA_TYPE_DOCKER_CONFIG, MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP)
    var arm = _seed_image(reg, "linux", "arm64", dm, MEDIA_TYPE_DOCKER_CONFIG, MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP)
    var entries = List[String]()
    entries.append(_entry(dm, arm, "linux", "arm64", "v8"))
    entries.append(_entry(dm, amd, "linux", "amd64"))
    var lst = reg.seed_manifest(
        _REPO, MEDIA_TYPE_DOCKER_MANIFEST_LIST, _index(MEDIA_TYPE_DOCKER_MANIFEST_LIST, entries)
    )
    var puller = _puller(reg^)
    var m = puller.fetch_manifest[_RT](lst, _kind("amd64"), rt.reactor())
    assert_equal(m.digest, amd)
    assert_equal(m.media_type, dm)
    assert_equal(m.layers[0].media_type, String(MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP))
    var arm_m = puller.fetch_manifest[_RT](lst, _kind("arm64"), rt.reactor())
    assert_equal(arm_m.digest, arm, "the v8 variant is a candidate")
    print("  test_a_docker_manifest_list_is_read_the_same_way: PASS")


def test_only_no_variant_or_v8_is_a_candidate() raises:
    var oci_m = String(MEDIA_TYPE_OCI_MANIFEST)
    var only_v7 = List[String]()
    only_v7.append(_entry(oci_m, _hex(4), "linux", "arm64", "v7"))
    with assert_raises(contains="lists no linux/arm64 manifest; it lists 'linux/arm64/v7'"):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, only_v7))
    var v8 = List[String]()
    v8.append(_entry(oci_m, _hex(5), "linux", "arm64", "v8"))
    assert_equal(_selected(_index(MEDIA_TYPE_OCI_INDEX, v8)), _hex(5))
    print("  test_only_no_variant_or_v8_is_a_candidate: PASS")


def test_an_index_without_the_platform_names_what_it_lists() raises:
    var oci_m = String(MEDIA_TYPE_OCI_MANIFEST)
    var others = List[String]()
    others.append(_entry(oci_m, _hex(1), "", ""))
    others.append(_entry(oci_m, _hex(2), "darwin", "arm64"))
    others.append(_entry(oci_m, _hex(3), "linux", "amd64"))
    with assert_raises(contains="it lists 'darwin/arm64', 'linux/amd64'"):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, others))
    var unnamed = List[String]()
    unnamed.append(_entry(oci_m, _hex(1), "", ""))
    with assert_raises(contains="it lists nothing"):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, unnamed))
    with assert_raises(contains="it lists nothing"):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, List[String]()))

    var many = List[String]()
    for n in range(20):
        many.append(_entry(oci_m, _hex(n), "linux", String("a") + String(n)))
    var said = String("")
    try:
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, many))
    except e:
        said = String(e)
    assert_true(said.find(String("'linux/a15'")).or_else(-1) >= 0, said)
    assert_true(said.find(String("a16")).or_else(-1) < 0, String("sixteen at most: ") + said)
    assert_true(said.endswith(String(", and 4 more")), said)
    var sixteen = List[String]()
    for n in range(16):
        sixteen.append(_entry(oci_m, _hex(n), "linux", String("a") + String(n)))
    said = String("")
    try:
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, sixteen))
    except e:
        said = String(e)
    assert_true(said.find(String("more")).or_else(-1) < 0, String("exactly sixteen: ") + said)
    print("  test_an_index_without_the_platform_names_what_it_lists: PASS")


def test_two_manifests_for_the_platform_are_refused() raises:
    var oci_m = String(MEDIA_TYPE_OCI_MANIFEST)
    var two = List[String]()
    two.append(_entry(oci_m, _hex(1), "linux", "arm64"))
    two.append(_entry(oci_m, _hex(2), "linux", "arm64", "v8"))
    with assert_raises(contains="lists more than one linux/arm64 manifest: " + _hex(1) + ", " + _hex(2)):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, two))
    print("  test_two_manifests_for_the_platform_are_refused: PASS")


def test_an_index_is_refused_where_a_manifest_is_taken() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var reg = FakeOciRegistry(_HOST)
    var oci_m = String(MEDIA_TYPE_OCI_MANIFEST)
    var arm = _seed_image(reg, "linux", "arm64", oci_m, MEDIA_TYPE_OCI_CONFIG, MEDIA_TYPE_OCI_LAYER_TAR_GZIP)
    var entries = List[String]()
    entries.append(_entry(oci_m, arm, "linux", "arm64"))
    var idx = reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_INDEX, _index(MEDIA_TYPE_OCI_INDEX, entries))
    # A child listed as a manifest whose bytes are an index.
    var nested_child = reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_INDEX, _index(MEDIA_TYPE_OCI_INDEX, List[String]()))
    var lying = List[String]()
    lying.append(_entry(oci_m, nested_child, "linux", "arm64"))
    var outer = reg.seed_manifest(_REPO, MEDIA_TYPE_OCI_INDEX, _index(MEDIA_TYPE_OCI_INDEX, lying))
    var puller = _puller(reg^)
    with assert_raises(contains="is an image index, and this pull takes an image manifest"):
        _ = puller.fetch_manifest[_RT](idx, _kind("arm64", False), rt.reactor())
    with assert_raises(contains=nested_child + " is an image index"):
        _ = puller.fetch_manifest[_RT](outer, _kind("arm64"), rt.reactor())

    var nested = List[String]()
    nested.append(_entry(MEDIA_TYPE_OCI_INDEX, _hex(7), "linux", "arm64"))
    with assert_raises(contains="is itself an image index"):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, nested))
    var odd = List[String]()
    odd.append(_entry("application/vnd.example.other", _hex(8), "linux", "arm64"))
    with assert_raises(contains="has media type 'application/vnd.example.other'"):
        _ = _selected(_index(MEDIA_TYPE_OCI_INDEX, odd))
    print("  test_an_index_is_refused_where_a_manifest_is_taken: PASS")


def test_bytes_that_do_not_hash_to_their_pin_are_refused() raises:
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    var entries = List[String]()
    entries.append(_entry(MEDIA_TYPE_OCI_MANIFEST, _hex(9), "linux", "arm64"))
    var index = _index(MEDIA_TYPE_OCI_INDEX, entries)
    with assert_raises(contains="the index pinned by " + _hex(1) + " was served as bytes that hash to"):
        _ = select_index_platform(index, _hex(1), _kind("arm64"))

    # Through the puller: the index is right, the child is not.
    var t = ScriptedOciTransport()
    var first = OciResponse(200)
    first.with_body(index.copy())
    t.queue(first^)
    var second = OciResponse(200)
    second.with_body(_bytes(String('{"schemaVersion":2}')))
    t.queue(second^)
    var puller = OciPuller[ScriptedOciTransport](t^, String(_HOST), String(_REPO), OciAuth.none())
    with assert_raises(contains="the manifest pinned by " + _hex(9) + " was served as bytes that hash to"):
        _ = puller.fetch_manifest[_RT](digest_of_bytes(Span(index)), _kind("arm64"), rt.reactor())
    print("  test_bytes_that_do_not_hash_to_their_pin_are_refused: PASS")


def test_a_malformed_index_is_refused_by_name() raises:
    with assert_raises(contains="has no manifests list"):
        _ = _selected(_bytes(String('{"mediaType":"') + MEDIA_TYPE_OCI_INDEX + String('"}')))
    with assert_raises(contains="an index entry's platform is not an object"):
        _ = _selected(_bytes(String('{"manifests":[{"digest":"x","platform":7}]}')))
    with assert_raises(contains="'os' is not a string"):
        _ = _selected(_bytes(String('{"manifests":[{"platform":{"os":1}}]}')))
    with assert_raises(contains="malformed digest"):
        _ = _selected(
            _bytes(String('{"manifests":[{"digest":"sha256:x","platform":{"os":"linux","architecture":"arm64"}}]}'))
        )
    with assert_raises(contains="is not JSON"):
        _ = _selected(_bytes(String("{not json")))
    print("  test_a_malformed_index_is_refused_by_name: PASS")


def test_the_linux_platform_of_a_machine() raises:
    assert_equal(OciPlatform.linux(String("x86_64")).render(), String("linux/amd64"))
    assert_equal(OciPlatform.linux(String("aarch64")).render(), String("linux/arm64"))
    with assert_raises(contains="the machine 'riscv64' has no image platform name"):
        _ = OciPlatform.linux(String("riscv64"))
    print("  test_the_linux_platform_of_a_machine: PASS")


def main() raises:
    test_the_platform_is_picked_from_an_oci_index()
    test_a_docker_manifest_list_is_read_the_same_way()
    test_only_no_variant_or_v8_is_a_candidate()
    test_an_index_without_the_platform_names_what_it_lists()
    test_two_manifests_for_the_platform_are_refused()
    test_an_index_is_refused_where_a_manifest_is_taken()
    test_bytes_that_do_not_hash_to_their_pin_are_refused()
    test_a_malformed_index_is_refused_by_name()
    test_the_linux_platform_of_a_machine()
    print("test_oci_pull_index_platform: ALL PASS")
