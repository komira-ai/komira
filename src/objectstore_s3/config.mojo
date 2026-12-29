# =============================================================================
# objectstore_s3/config.mojo -- S3Config, the store's configuration
# =============================================================================
#
# Every setting a store takes is a constructor parameter: the region, the
# endpoint (a custom one for MinIO or LocalStack), the addressing style, FIPS
# and dual-stack, the retry policy of each request, the page size of a
# listing, and the bound on a range fetch's requests. Nothing here reads the
# environment. A caller that wants the AWS SDKs' standard settings
# (`AWS_ENDPOINT_URL_S3`, `AWS_REGION`, a profile) resolves them through
# aws_core's credential chain and its endpoint settings reader, and passes
# the values in. The credential source and the signing clock are the
# store's own type parameters (store.mojo), so they are parameters too.
#
# THE MEMORY OF THE STREAMED VERBS (`S3StreamConfig`) is fixed here too: the
# pieces a streamed GET is read in and a streamed PUT is drawn into
# (stream.mojo). A store that streams takes them once and never more.
#
# A PRIVATE CA. A custom `https://` endpoint whose certificate a private CA
# signed is reached with `ca_file`: the PEM file of the certificates the
# store trusts for it, and no others (trust.mojo). The file is read when a
# store is built, never at a request.
#
# WHERE A REQUEST GOES is not decided here. The config becomes the generated
# client's `S3EndpointConfig`, and S3's published endpoint ruleset picks the
# host, the addressing and the signing scope per call.
# =============================================================================

from aws_s3.aws_s3 import S3EndpointConfig
from aws_core import aws_standard_retry_policy
from retry import RetryPolicy

from .s3_fs_options import S3_MAX_PART_BYTES, S3_MIN_PART_BYTES


comptime S3_DEFAULT_MAX_INFLIGHT = 64
"""The default bound on the requests one range fetch plans, as the
prefetch depth S3's guidance suggests for a standard bucket."""

comptime S3_DEFAULT_LIST_PAGE_SIZE = 1000
"""S3's own page size for ListObjectsV2 (`MaxKeys`)."""

comptime S3_DEFAULT_LIST_MAX_PAGES = 100_000
"""The pages one listing may read before it is refused: a listing that
never ends is a server fault, not a large bucket (10^8 keys at the default
page size)."""


comptime S3_DEFAULT_STREAM_PIECE_BYTES = 1024 * 1024
"""The size of each piece a streamed body is read in or drawn into."""

comptime S3_DEFAULT_STREAM_READ_PIECES = 2
"""The pieces a streamed GET holds at most: one handed on, one read
ahead."""

comptime S3_DEFAULT_STREAM_PART_PIECES = 8
"""The pieces a streamed PUT holds at most: one part of 8 MiB at the
default piece size."""

comptime S3_DEFAULT_COPY_PART_BYTES = S3_MAX_PART_BYTES
"""The most bytes one copy request moves: S3's limit for a CopyObject and
for each UploadPartCopy, 5 GiB."""

comptime _ADDRESSING_RULESET = UInt8(1)
comptime _ADDRESSING_PATH = UInt8(2)


@fieldwise_init
struct AddressingStyle(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """How a bucket is addressed.

    `virtual_hosted()` leaves it to S3's endpoint ruleset: the bucket is in
    the host (`<bucket>.s3.<region>.amazonaws.com`) unless it cannot be a
    host name (a dotted bucket under TLS, an IP-literal endpoint), when the
    ruleset puts it in the path. `path()` always puts it in the path
    (`<endpoint>/<bucket>/<key>`), as MinIO and LocalStack are usually
    addressed; it is the ruleset's `ForcePathStyle`."""

    var tag: UInt8

    @staticmethod
    def virtual_hosted() -> AddressingStyle:
        return AddressingStyle(_ADDRESSING_RULESET)

    @staticmethod
    def path() -> AddressingStyle:
        return AddressingStyle(_ADDRESSING_PATH)

    def is_path(self) -> Bool:
        return self.tag == _ADDRESSING_PATH


struct S3StreamConfig(Copyable, Movable, Deinitable):
    """The fixed memory of a store's streamed verbs (stream.mojo).

    - `piece_bytes`: the size of each piece.
    - `read_pieces`: the pieces a streamed GET's body is read in; at most
      this many are held at once, whatever the size of the object.
    - `part_pieces`: the pieces a streamed PUT's body is drawn into; at most
      this many are held at once. A body that does not end before they are
      full is a multipart upload whose parts are `part_bytes()` long, so
      `part_bytes()` is within S3's part sizes (`S3_MIN_PART_BYTES` to
      `S3_MAX_PART_BYTES`), and an object is at most 10000 parts.
    """

    var piece_bytes: Int
    var read_pieces: Int
    var part_pieces: Int

    def __init__(
        out self,
        *,
        piece_bytes: Int = S3_DEFAULT_STREAM_PIECE_BYTES,
        read_pieces: Int = S3_DEFAULT_STREAM_READ_PIECES,
        part_pieces: Int = S3_DEFAULT_STREAM_PART_PIECES,
    ) raises:
        """Refuses a count or size below 1, and a part outside S3's part
        sizes, naming the setting."""
        if piece_bytes < 1:
            raise Error(String("S3StreamConfig: piece_bytes must be >= 1, got ") + String(piece_bytes))
        if read_pieces < 1:
            raise Error(String("S3StreamConfig: read_pieces must be >= 1, got ") + String(read_pieces))
        if part_pieces < 1:
            raise Error(String("S3StreamConfig: part_pieces must be >= 1, got ") + String(part_pieces))
        if part_pieces > S3_MAX_PART_BYTES // piece_bytes or part_pieces * piece_bytes < S3_MIN_PART_BYTES:
            raise Error(
                String("S3StreamConfig: part_pieces * piece_bytes must be ")
                + String(S3_MIN_PART_BYTES)
                + " to "
                + String(S3_MAX_PART_BYTES)
                + " bytes, got "
                + String(part_pieces)
                + " * "
                + String(piece_bytes)
            )
        self.piece_bytes = piece_bytes
        self.read_pieces = read_pieces
        self.part_pieces = part_pieces

    @staticmethod
    def defaults() -> S3StreamConfig:
        """Pieces of `S3_DEFAULT_STREAM_PIECE_BYTES`, `read_pieces` of
        `S3_DEFAULT_STREAM_READ_PIECES` and `part_pieces` of
        `S3_DEFAULT_STREAM_PART_PIECES`: 2 MiB read, parts of 8 MiB."""
        return S3StreamConfig(
            _piece_bytes=S3_DEFAULT_STREAM_PIECE_BYTES,
            _read_pieces=S3_DEFAULT_STREAM_READ_PIECES,
            _part_pieces=S3_DEFAULT_STREAM_PART_PIECES,
        )

    def __init__(out self, *, _piece_bytes: Int, _read_pieces: Int, _part_pieces: Int):
        """The unchecked form `defaults()` uses: its values are in range."""
        self.piece_bytes = _piece_bytes
        self.read_pieces = _read_pieces
        self.part_pieces = _part_pieces

    def part_bytes(self) -> Int:
        """The size of each part of a streamed PUT but the last."""
        return self.piece_bytes * self.part_pieces


struct S3Config(Copyable, Movable, Deinitable):
    """An S3 store's configuration. Every field is set by the caller.

    - `region`: the signing and endpoint region, such as "us-east-1".
    - `endpoint`: a custom endpoint URL (`http://127.0.0.1:9000` for a local
      MinIO), or "" for AWS's own, which the ruleset derives from the region.
    - `addressing`: virtual-hosted (the ruleset decides) or path.
    - `use_fips`, `use_dual_stack`: the ruleset's FIPS and dual-stack
      endpoints.
    - `retry`: the policy of every request's retry loop (attempts, backoff,
      deadline). aws_core's classifier decides what is retried.
    - `max_inflight`: the most requests of one range fetch in flight at
      once: the concurrency of its plan, and the cap on
      `S3FsOptions.prefetch_max_inflight` (S3Fs sends them on stores of its
      own, one per thread).
    - `list_page_size`: `MaxKeys` of each ListObjectsV2 page.
    - `list_max_pages`: the pages one listing may read before it is refused.
    - `s3express_session_auth`: an S3 Express One Zone directory bucket's
      requests are signed with a session made by CreateSession (True, the
      AWS SDKs' default), or with plain SigV4 under the signing name
      `s3express` and the caller's own credential (False: S3's ruleset
      parameter `DisableS3ExpressSessionAuth`, which the AWS SDKs expose as
      `disable_s3_express_session_auth`). S3 accepts both; AWS documents a
      session as lowering each request's authorization latency. No other
      bucket is affected.
    - `streams`: the fixed memory of the streamed GET and PUT
      (`S3StreamConfig`; `S3StreamConfig.defaults()` unless set).
    - `copy_part_bytes`: the most bytes one copy request moves. A copy of a
      larger object is a multipart upload of UploadPartCopy parts of this
      size (copy.mojo). S3's limit (`S3_DEFAULT_COPY_PART_BYTES`) unless set,
      for a service whose limit is lower; `S3_MIN_PART_BYTES` at least.
    - `ca_file`: for a custom `https://` endpoint, the PEM file of the CAs
      the store trusts, and no others; "" for the public CAs.
    """

    var region: String
    var endpoint: String
    var addressing: AddressingStyle
    var use_fips: Bool
    var use_dual_stack: Bool
    var retry: RetryPolicy
    var max_inflight: Int
    var list_page_size: Int
    var list_max_pages: Int
    var s3express_session_auth: Bool
    var streams: S3StreamConfig
    var copy_part_bytes: Int
    var ca_file: String

    def __init__(
        out self,
        region: String,
        *,
        endpoint: String = "",
        addressing: AddressingStyle = AddressingStyle.virtual_hosted(),
        use_fips: Bool = False,
        use_dual_stack: Bool = False,
        var retry: RetryPolicy,
        max_inflight: Int = S3_DEFAULT_MAX_INFLIGHT,
        list_page_size: Int = S3_DEFAULT_LIST_PAGE_SIZE,
        list_max_pages: Int = S3_DEFAULT_LIST_MAX_PAGES,
        s3express_session_auth: Bool = True,
        streams: S3StreamConfig = S3StreamConfig.defaults(),
        copy_part_bytes: Int = S3_DEFAULT_COPY_PART_BYTES,
        ca_file: String = "",
    ) raises:
        """Refuses an empty region, a `max_inflight` below 1, a page size
        outside S3's 1..1000, a `copy_part_bytes` outside S3's part sizes,
        and a `ca_file` for any endpoint but a custom `https://` one."""
        if region.byte_length() == 0:
            raise Error("S3Config: the region is empty")
        if max_inflight < 1:
            raise Error(
                String("S3Config: max_inflight must be >= 1, got ")
                + String(max_inflight)
            )
        if list_page_size < 1 or list_page_size > 1000:
            raise Error(
                String("S3Config: list_page_size must be 1 to 1000, got ")
                + String(list_page_size)
            )
        if list_max_pages < 1:
            raise Error(
                String("S3Config: list_max_pages must be >= 1, got ")
                + String(list_max_pages)
            )
        if copy_part_bytes < S3_MIN_PART_BYTES or copy_part_bytes > S3_MAX_PART_BYTES:
            raise Error(
                String("S3Config: copy_part_bytes must be ")
                + String(S3_MIN_PART_BYTES)
                + " to "
                + String(S3_MAX_PART_BYTES)
                + ", got "
                + String(copy_part_bytes)
            )
        if ca_file.byte_length() > 0 and not endpoint.lower().startswith("https://"):
            raise Error(
                "S3Config: ca_file is for a custom https:// endpoint, and the endpoint is '"
                + endpoint
                + "'"
            )
        self.region = region
        self.endpoint = endpoint
        self.addressing = addressing
        self.use_fips = use_fips
        self.use_dual_stack = use_dual_stack
        self.retry = retry^
        self.max_inflight = max_inflight
        self.list_page_size = list_page_size
        self.list_max_pages = list_max_pages
        self.s3express_session_auth = s3express_session_auth
        self.streams = streams.copy()
        self.copy_part_bytes = copy_part_bytes
        self.ca_file = ca_file

    @staticmethod
    def aws(region: String) raises -> S3Config:
        """AWS's own endpoint for `region`, the ruleset's addressing, and
        the AWS SDKs' standard retry policy."""
        return S3Config(region, retry=s3_standard_retry_policy())

    @staticmethod
    def custom_endpoint(region: String, endpoint: String) raises -> S3Config:
        """An S3-compatible service at `endpoint` (MinIO, LocalStack),
        addressed by path, with the standard retry policy."""
        if endpoint.byte_length() == 0:
            raise Error("S3Config.custom_endpoint: the endpoint is empty")
        return S3Config(
            region,
            endpoint=endpoint,
            addressing=AddressingStyle.path(),
            retry=s3_standard_retry_policy(),
        )

    def endpoint_config(self) -> S3EndpointConfig:
        """The generated client's ruleset parameters for this config."""
        var c = S3EndpointConfig(self.region)
        if self.endpoint.byte_length() > 0:
            c.endpoint = Optional[String](self.endpoint)
        if self.addressing.is_path():
            c.force_path_style = Optional[Bool](True)
        if self.use_fips:
            c.use_fips = Optional[Bool](True)
        if self.use_dual_stack:
            c.use_dual_stack = Optional[Bool](True)
        if not self.s3express_session_auth:
            c.disable_s3_express_session_auth = Optional[Bool](True)
        return c^


def s3_standard_retry_policy() raises -> RetryPolicy:
    """The AWS SDKs' standard retry mode (aws_core's
    `aws_standard_retry_policy`): three sends, full-jitter backoff from 1 s
    doubling to 20 s, within the window a credential is guaranteed to stay
    valid."""
    return aws_standard_retry_policy()
