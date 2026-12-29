# =============================================================================
# config.mojo -- what an S3 server answers for, fixed when it starts
# =============================================================================
#
# `S3ServerConfig` names the one bucket the server serves, the region its
# signatures are scoped to, the access keys it accepts, the host names under
# which a bucket is addressed as a virtual host, and the sizes the server
# holds itself to: the piece a body is read and written in, the most bytes
# one GET answers, and the most bytes of an XML request body. Every value is
# a constructor parameter; nothing is read from the environment. A value the
# server cannot work with is refused here, by name, before any request.
# =============================================================================

comptime DEFAULT_PIECE_BYTES = 1 << 20
"""A body is read from the connection, and handed to the store, in pieces of
at most this many bytes (1 MiB)."""
comptime DEFAULT_MAX_GET_BYTES = 64 << 20
"""The most bytes one GET answers (64 MiB): the answer is held whole until it
is sent, so a larger window is refused and the client asks for ranges."""
comptime DEFAULT_MAX_XML_BYTES = 1 << 20
"""The most bytes of a request body that is an XML document (1 MiB): the
DeleteObjects and CompleteMultipartUpload bodies, which are read whole."""


@fieldwise_init
struct S3AccessKey(Copyable, Movable):
    """One access key the server accepts: its id and its secret."""

    var key_id: String
    var secret: String


struct S3ServerConfig(Copyable, Movable):
    """What an S3 server answers for (module header).

    `region` is the region a signature's scope must name, `bucket` the one
    bucket served (any other is NoSuchBucket), `keys` the access keys
    accepted. A request addressed to `<bucket>.<domain>` for a domain of
    `virtual_host_domains` (lower case, compared without a port) is a
    virtual-host request; any other is path style (`/<bucket>/<key>`).
    """

    var region: String
    var bucket: String
    var keys: List[S3AccessKey]
    var virtual_host_domains: List[String]
    var piece_bytes: Int
    var max_get_bytes: Int
    var max_xml_bytes: Int

    def __init__(
        out self,
        region: String,
        bucket: String,
        var keys: List[S3AccessKey],
        *,
        var virtual_host_domains: List[String] = List[String](),
        piece_bytes: Int = DEFAULT_PIECE_BYTES,
        max_get_bytes: Int = DEFAULT_MAX_GET_BYTES,
        max_xml_bytes: Int = DEFAULT_MAX_XML_BYTES,
    ) raises:
        """Raises, naming the value, for an empty region or bucket, no keys,
        an empty or repeated key id, an empty secret, an empty or upper-case
        domain, or a size below 1."""
        if region.byte_length() == 0:
            raise Error("S3ServerConfig: the region is empty")
        if bucket.byte_length() == 0:
            raise Error("S3ServerConfig: the bucket name is empty")
        if len(keys) == 0:
            raise Error("S3ServerConfig: no access key is accepted")
        for i in range(len(keys)):
            if keys[i].key_id.byte_length() == 0:
                raise Error("S3ServerConfig: an access key id is empty")
            if keys[i].secret.byte_length() == 0:
                raise Error("S3ServerConfig: the secret of " + keys[i].key_id + " is empty")
            for j in range(i):
                if keys[j].key_id == keys[i].key_id:
                    raise Error("S3ServerConfig: the access key id " + keys[i].key_id + " is named twice")
        for d in virtual_host_domains:
            if d.byte_length() == 0:
                raise Error("S3ServerConfig: a virtual-host domain is empty")
            if d != d.lower():
                raise Error("S3ServerConfig: the virtual-host domain " + d + " is not lower case")
        if piece_bytes < 1 or max_get_bytes < 1 or max_xml_bytes < 1:
            raise Error("S3ServerConfig: piece_bytes, max_get_bytes and max_xml_bytes must each be at least 1")
        self.region = region
        self.bucket = bucket
        self.keys = keys^
        self.virtual_host_domains = virtual_host_domains^
        self.piece_bytes = piece_bytes
        self.max_get_bytes = max_get_bytes
        self.max_xml_bytes = max_xml_bytes

    def secret_of(self, key_id: String) -> Optional[String]:
        """The secret of the accepted key `key_id`, or none."""
        for k in self.keys:
            if k.key_id == key_id:
                return Optional[String](k.secret)
        return Optional[String]()
