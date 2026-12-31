# =============================================================================
# oci_pull_manifest.mojo — what a verified pull reads: an image manifest pinned
#   by its digest, the one manifest of a platform out of an image index, and
#   the platform a config states.
# =============================================================================
#
# Every check here runs on bytes already in memory, before anything they name
# is fetched:
#
#   * a manifest is taken only when its bytes hash to the digest it was asked
#     for, has schema version 2, is an OCI or Docker image manifest, has a
#     config of the OCI or Docker config type, and has only the layer types a
#     container image uses: OCI `tar`, OCI `tar+gzip` and Docker `tar.gzip`. A
#     foreign layer (a `foreign` media type, or `urls` that serve it from
#     elsewhere than the registry) is refused;
#   * a pull reads at most `PULL_MAX_LAYERS` layers, a config of at most
#     `PULL_MAX_CONFIG_BYTES` and blobs of at most `PULL_MAX_TOTAL_BYTES` in
#     all, as the manifest declares them, so a wrong pin or a hostile
#     registry cannot fill a host's memory or disk;
#   * an image index (or a Docker manifest list) is refused unless the pull's
#     kind selects a platform; then exactly one manifest digest must be listed
#     for the platform (an entry with no variant, or the variant `v8`), and the
#     listed platforms are named, sixteen at most, when none matches.
#
# The descriptors a pull fetches come only out of a manifest that passed these
# checks, so the limits and media types hold for every blob it writes.
#
# Owned String / List fields only. No pointer, no wildcard origin.
# =============================================================================

from json import JsonValue, parse_json_bytes

from .oci_digest import digest_of_bytes, validate_digest_format
from .oci_ref import (
    MEDIA_TYPE_DOCKER_MANIFEST,
    MEDIA_TYPE_DOCKER_MANIFEST_LIST,
    MEDIA_TYPE_OCI_INDEX,
    MEDIA_TYPE_OCI_MANIFEST,
)


comptime MEDIA_TYPE_OCI_CONFIG: String = "application/vnd.oci.image.config.v1+json"
comptime MEDIA_TYPE_DOCKER_CONFIG: String = "application/vnd.docker.container.image.v1+json"
comptime MEDIA_TYPE_OCI_LAYER_TAR: String = "application/vnd.oci.image.layer.v1.tar"
comptime MEDIA_TYPE_OCI_LAYER_TAR_GZIP: String = "application/vnd.oci.image.layer.v1.tar+gzip"
comptime MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP: String = "application/vnd.docker.image.rootfs.diff.tar.gzip"

comptime PULL_MAX_MANIFEST_BYTES: Int = 4 << 20
"""The largest manifest or index a pull reads."""
comptime PULL_MAX_CONFIG_BYTES: Int = 1 << 20
"""The largest config a manifest may declare."""
comptime PULL_MAX_LAYERS: Int = 128
"""The most layers a manifest may list."""
comptime PULL_MAX_TOTAL_BYTES: Int = 16 << 30
"""The largest sum of the config's and the layers' declared sizes."""

comptime _LISTED_PLATFORMS: Int = 16
comptime _ACCEPTED_VARIANT: String = "v8"


struct OciPlatform(Copyable, Movable, Deinitable):
    """The platform an image is for: its `os` and `architecture` as images
    name them (`linux`, `amd64`)."""

    var os: String
    var architecture: String

    def __init__(out self, var os: String, var architecture: String):
        self.os = os^
        self.architecture = architecture^

    @staticmethod
    def linux(machine: String) raises -> OciPlatform:
        """The Linux platform of a machine name (`x86_64`, `aarch64`), as an
        image names it (`amd64`, `arm64`). Raises for another machine."""
        if machine == "x86_64":
            return OciPlatform(String("linux"), String("amd64"))
        if machine == "aarch64":
            return OciPlatform(String("linux"), String("arm64"))
        raise Error(
            String("oci pull: the machine '")
            + machine
            + String("' has no image platform name here")
        )

    def render(self) -> String:
        """`os/architecture`."""
        return self.os + String("/") + self.architecture


struct OciPullKind(Copyable, Movable, Deinitable):
    """What a pull takes: images for `platform`, and whether a pin that names
    an image index is read for that platform's manifest
    (`select_from_index`) or refused."""

    var platform: OciPlatform
    var select_from_index: Bool

    def __init__(out self, var platform: OciPlatform, select_from_index: Bool):
        self.platform = platform^
        self.select_from_index = select_from_index


struct OciBlobDescriptor(Copyable, Movable, Deinitable):
    """A blob a checked manifest names: its media type, digest and size."""

    var media_type: String
    var digest: String
    var size: Int

    def __init__(out self, var media_type: String, var digest: String, size: Int):
        self.media_type = media_type^
        self.digest = digest^
        self.size = size


struct OciPulledManifest(Copyable, Movable, Deinitable):
    """An image manifest that passed the checks of its kind.

    `bytes` are the manifest exactly as served: they hash to `digest`.
    `index_digest` is the index the manifest was picked from, or empty when
    the pin named the manifest itself. `media_type` is the one the manifest
    states, or an OCI image manifest's when it states none."""

    var digest: String
    var index_digest: String
    var media_type: String
    var bytes: List[UInt8]
    var config: OciBlobDescriptor
    var layers: List[OciBlobDescriptor]

    def __init__(
        out self,
        var digest: String,
        var media_type: String,
        var bytes: List[UInt8],
        var config: OciBlobDescriptor,
        var layers: List[OciBlobDescriptor],
    ):
        self.digest = digest^
        self.index_digest = String("")
        self.media_type = media_type^
        self.bytes = bytes^
        self.config = config^
        self.layers = layers^


def _check_pinned(bytes: List[UInt8], pinned: String, what: String) raises:
    var actual = digest_of_bytes(Span(bytes))
    if actual != pinned:
        raise Error(
            String("oci pull: the ")
            + what
            + String(" pinned by ")
            + pinned
            + String(" was served as bytes that hash to ")
            + actual
        )


def _document(bytes: List[UInt8], what: String) raises -> JsonValue:
    var doc = JsonValue.null()
    try:
        doc = parse_json_bytes(bytes)
    except e:
        raise Error(String("oci pull: ") + what + String(" is not JSON: ") + String(e))
    if not doc.is_object():
        raise Error(String("oci pull: ") + what + String(" is not a JSON object"))
    return doc^


def _optional_string(doc: JsonValue, key: String, what: String) raises -> String:
    """`doc[key]` when it is a string, empty when absent; raises otherwise."""
    if not doc.has(key):
        return String("")
    var v = doc.get(key)
    if not v.is_string():
        raise Error(
            String("oci pull: ") + what + String("'s '") + key + String("' is not a string")
        )
    return v.as_string()


def _names_index(doc: JsonValue) raises -> Bool:
    var media = _optional_string(doc, String("mediaType"), String("the manifest"))
    return (
        doc.has(String("manifests"))
        or media == MEDIA_TYPE_OCI_INDEX
        or media == MEDIA_TYPE_DOCKER_MANIFEST_LIST
    )


def names_index(bytes: List[UInt8]) -> Bool:
    """True when `bytes` are a JSON object that is an image index or a Docker
    manifest list (a `manifests` field, or either index media type)."""
    try:
        return _names_index(_document(bytes, String("the manifest")))
    except:
        return False


def _descriptor(d: JsonValue, what: String) raises -> OciBlobDescriptor:
    if not d.is_object():
        raise Error(String("oci pull: ") + what + String(" is not an object"))
    var media = _optional_string(d, String("mediaType"), what)
    if media.byte_length() == 0:
        raise Error(String("oci pull: ") + what + String(" has no mediaType"))
    var digest = _optional_string(d, String("digest"), what)
    validate_digest_format(digest, what)
    if not d.has(String("size")) or not d.get(String("size")).is_integral_number():
        raise Error(String("oci pull: ") + what + String(" has no integer size"))
    var size = Int(d.get(String("size")).as_int64())
    if size < 0:
        raise Error(String("oci pull: ") + what + String(" has a negative size"))
    return OciBlobDescriptor(media^, digest^, size)


def _is_layer_type(media: String) -> Bool:
    return (
        media == MEDIA_TYPE_OCI_LAYER_TAR
        or media == MEDIA_TYPE_OCI_LAYER_TAR_GZIP
        or media == MEDIA_TYPE_DOCKER_LAYER_TAR_GZIP
    )


def _too_large(what: String, limit: Int) -> Error:
    return Error(
        String("oci pull: ") + what + String(" is above the limit of ") + String(limit)
    )


def parse_pulled_manifest(
    bytes: List[UInt8], pinned: String, kind: OciPullKind
) raises -> OciPulledManifest:
    """Read `bytes`, the image manifest pinned by `pinned`, under the rules of
    the file header. Raises naming the first rule they break."""
    _check_pinned(bytes, pinned, String("manifest"))
    var doc = _document(bytes, String("the manifest ") + pinned)
    if _names_index(doc):
        raise Error(
            String("oci pull: ")
            + pinned
            + String(" is an image index, and this pull takes an image manifest")
        )
    if (
        not doc.has(String("schemaVersion"))
        or not doc.get(String("schemaVersion")).is_integral_number()
        or doc.get(String("schemaVersion")).as_int64() != 2
    ):
        raise Error(
            String("oci pull: the manifest ")
            + pinned
            + String(" does not have schema version 2")
        )
    var media = _optional_string(doc, String("mediaType"), String("the manifest"))
    if media.byte_length() == 0:
        media = String(MEDIA_TYPE_OCI_MANIFEST)
    elif media != MEDIA_TYPE_OCI_MANIFEST and media != MEDIA_TYPE_DOCKER_MANIFEST:
        raise Error(
            String("oci pull: the manifest ")
            + pinned
            + String(" has media type '")
            + media
            + String("'")
        )
    if not doc.has(String("config")):
        raise Error(String("oci pull: the manifest ") + pinned + String(" has no config"))
    var config = _descriptor(doc.get(String("config")), String("the config"))
    if (
        config.media_type != MEDIA_TYPE_OCI_CONFIG
        and config.media_type != MEDIA_TYPE_DOCKER_CONFIG
    ):
        raise Error(
            String("oci pull: the config has media type '")
            + config.media_type
            + String("'")
        )
    if not doc.has(String("layers")) or not doc.get(String("layers")).is_array():
        raise Error(String("oci pull: the manifest ") + pinned + String(" has no layers"))
    var wire = doc.get(String("layers"))
    var count = wire.array_len()
    if count > PULL_MAX_LAYERS:
        raise _too_large(
            String("the manifest's ") + String(count) + String(" layers"), PULL_MAX_LAYERS
        )
    if config.size > PULL_MAX_CONFIG_BYTES:
        raise _too_large(String("the config"), PULL_MAX_CONFIG_BYTES)
    var total = config.size
    var layers = List[OciBlobDescriptor]()
    for i in range(count):
        var entry = wire.element_at(i)
        var what = String("layer ") + String(i)
        var layer = _descriptor(entry, what)
        var foreign = layer.media_type.find(String("foreign")).or_else(-1) >= 0
        if entry.has(String("urls")):
            var urls = entry.get(String("urls"))
            foreign = foreign or not urls.is_array() or urls.array_len() > 0
        if foreign or not _is_layer_type(layer.media_type):
            raise Error(
                String("oci pull: the layer ")
                + layer.digest
                + String(" has media type '")
                + layer.media_type
                + String(
                    "' (or is served from elsewhere than the registry), which"
                    " an image pull does not take"
                )
            )
        # Compared with what is left of the bound before adding, so no sum
        # of declared sizes can overflow: `total` never exceeds the bound.
        if layer.size > PULL_MAX_TOTAL_BYTES - total:
            raise _too_large(String("the image's blobs"), PULL_MAX_TOTAL_BYTES)
        total += layer.size
        layers.append(layer^)
    return OciPulledManifest(pinned.copy(), media^, bytes.copy(), config^, layers^)


def _entry_platform(entry: JsonValue) raises -> Optional[OciPlatform]:
    """The `os` and `architecture` an index entry lists; None when the entry
    lists no platform."""
    if not entry.has(String("platform")):
        return None
    var p = entry.get(String("platform"))
    var what = String("an index entry's platform")
    if not p.is_object():
        raise Error(String("oci pull: ") + what + String(" is not an object"))
    return OciPlatform(
        _optional_string(p, String("os"), what),
        _optional_string(p, String("architecture"), what),
    )


def _entry_variant(entry: JsonValue) raises -> String:
    return _optional_string(
        entry.get(String("platform")), String("variant"), String("an index entry's platform")
    )


def _listed(names: List[String]) -> String:
    if len(names) == 0:
        return String("nothing")
    var out = String("")
    var shown = min(len(names), _LISTED_PLATFORMS)
    for i in range(shown):
        if i > 0:
            out += String(", ")
        out += String("'") + names[i] + String("'")
    if len(names) > _LISTED_PLATFORMS:
        out += String(", and ") + String(len(names) - _LISTED_PLATFORMS) + String(" more")
    return out^


def select_index_platform(
    bytes: List[UInt8], pinned: String, kind: OciPullKind
) raises -> String:
    """The digest of the one manifest `bytes`, the index pinned by `pinned`,
    lists for `kind.platform`. Raises when the bytes do not hash to `pinned`,
    when no entry or more than one digest is listed for the platform, or when
    the entry is not an image manifest."""
    _check_pinned(bytes, pinned, String("index"))
    var doc = _document(bytes, String("the index ") + pinned)
    if not doc.has(String("manifests")) or not doc.get(String("manifests")).is_array():
        raise Error(String("oci pull: the index ") + pinned + String(" has no manifests list"))
    var entries = doc.get(String("manifests"))
    var want = kind.platform.render()
    var names = List[String]()
    var found = List[String]()
    var found_types = List[String]()
    for i in range(entries.array_len()):
        var entry = entries.element_at(i)
        var listed = _entry_platform(entry)
        if not listed:
            continue
        var variant = _entry_variant(entry)
        var name = listed.value().render()
        if variant.byte_length() > 0:
            name += String("/") + variant
        names.append(name^)
        if (
            listed.value().os != kind.platform.os
            or listed.value().architecture != kind.platform.architecture
            or (variant.byte_length() > 0 and variant != _ACCEPTED_VARIANT)
        ):
            continue
        var what = String("the index entry for ") + want
        var digest = _optional_string(entry, String("digest"), what)
        validate_digest_format(digest, what)
        var seen = False
        for j in range(len(found)):
            seen = seen or found[j] == digest
        if not seen:
            found.append(digest^)
            found_types.append(_optional_string(entry, String("mediaType"), what))
    if len(found) == 0:
        raise Error(
            String("oci pull: the index ")
            + pinned
            + String(" lists no ")
            + want
            + String(" manifest; it lists ")
            + _listed(names)
        )
    if len(found) > 1:
        var digests = String("")
        for j in range(len(found)):
            if j > 0:
                digests += String(", ")
            digests += found[j]
        raise Error(
            String("oci pull: the index ")
            + pinned
            + String(" lists more than one ")
            + want
            + String(" manifest: ")
            + digests
        )
    var media = found_types[0].copy()
    if media == MEDIA_TYPE_OCI_INDEX or media == MEDIA_TYPE_DOCKER_MANIFEST_LIST:
        raise Error(
            String("oci pull: the index entry ")
            + found[0]
            + String(" is itself an image index, and this pull takes an image manifest")
        )
    if media != MEDIA_TYPE_OCI_MANIFEST and media != MEDIA_TYPE_DOCKER_MANIFEST:
        raise Error(
            String("oci pull: the index entry ")
            + found[0]
            + String(" has media type '")
            + media
            + String("'")
        )
    return found[0].copy()


def check_config_platform(config: List[UInt8], kind: OciPullKind) raises:
    """Refuse a config that states another `os` or `architecture` than
    `kind.platform`. A field the config leaves out is not checked."""
    var doc = _document(config, String("the config"))
    var os = _optional_string(doc, String("os"), String("the config"))
    var arch = _optional_string(doc, String("architecture"), String("the config"))
    var os_ok = os.byte_length() == 0 or os == kind.platform.os
    var arch_ok = arch.byte_length() == 0 or arch == kind.platform.architecture
    if os_ok and arch_ok:
        return
    if os.byte_length() == 0:
        os = String("unstated")
    if arch.byte_length() == 0:
        arch = String("unstated")
    raise Error(
        String("oci pull: the config is for ")
        + os
        + String("/")
        + arch
        + String(", not ")
        + kind.platform.render()
    )
