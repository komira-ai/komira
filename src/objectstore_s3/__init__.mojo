"""`objectstore_s3` -- Amazon S3 (and S3-compatible services) as a
objectstore store, built on the generated `aws_s3` client.

- `config.mojo`: `S3Config` (region, endpoint, `AddressingStyle`, FIPS and
  dual-stack, retry policy, `max_inflight`, listing page size and cap,
  `S3StreamConfig`, the fixed pieces of the streamed verbs, the size of one
  copy request, and the CA file of a custom endpoint). Every setting is a
  constructor parameter; nothing reads the environment.
- `errors.mojo`: `classify_http_status` (an S3 answer as a objectstore
  `StoreError` kind, a 409 ConditionalRequestConflict a lost precondition),
  `s3_store_error` (the `StoreError[<KIND>] ...` message every verb raises),
  `s3_write_error` (a streamed write's refusals: ALREADY_EXISTS, CONFLICT),
  `s3_transport_error` and `store_error_kind_from_message`; a body refused
  for its checksum is BAD_DIGEST, a completion's refused part INVALID_PART.
  A request that got no answer is NOT_SENT, STALLED or TRANSPORT by how far
  it got (`s3_send_error`, `s3_send_kind`, not re-exported); one with no
  credential is NOT_SENT (`s3_credentials`).
- `request_headers.mojo` (not re-exported): `s3_request_headers`, the
  headers both transports sign a request with.
- `ranges.mojo`: `S3ByteRange`, the one place a half-open window becomes
  HTTP's closed Range, and the checks a 206's Content-Range must pass.
- `store.mojo`: `S3Store[RT, C, T, K]`, the object verbs (HEAD, GET, ranged and
  suffix GET, ListObjectsV2, DELETE, conditional PUT, multipart, coalesced
  range fetch) over the generated client's request builders and endpoint
  resolvers and aws_core's send, through an HTTP client built from the
  caller's `HttpClientConfig` and paying for retries from the store's own
  `AwsRetryQuota`; a directory bucket's requests are signed with its S3
  Express session. `RT` is the caller's runtime: every store, file system,
  scan opener and the streams take it and a factory of its reactors
  (`mk_reactor`, beside the connector factory), send on a reactor of their
  own from it, and build no runtime.
- `store_types.mojo`: the values the store's verbs answer with
  (`S3UploadedPart`, `S3ListPage`, `S3RangeRead`, `S3RangePlan`,
  `S3SuffixRead`) and `S3_MAX_PART_NUMBER`.
- `s3express.mojo`: S3 Express One Zone sessions: `S3ExpressSessions`, the
  per-bucket cache every copy of the handle shares (one renewal in flight
  per bucket, renewed `S3EXPRESS_RENEW_BEFORE_SECONDS` before expiry),
  `S3ExpressSession`, `S3ExpressSessionMaker` (what makes one: `S3Store`),
  `s3express_session_from_xml` (a CreateSession answer),
  `s3express_create_session_target` (where CreateSession goes) and
  `s3express_session_expired` (S3's refusal of an expired session).
- `url_decode.mojo`: `s3_url_decode`, a name a listing sent URL-encoded.
- `conditional_store.mojo`: `S3ConditionalStore[RT, C, T, K]`, one bucket as
  objectstore's `RefinedStore` and a `RangeFetchStore`, with a GET under
  If-Match, a batch delete and a PUT of a body of a named SHA-256.
- `copy.mojo` (not re-exported): CopyObject, and UploadPartCopy parts for a
  source larger than one copy request moves.
- `delete.mojo`: DeleteObject under If-Match, and DeleteObjects in batches
  of `S3_DELETE_OBJECTS_MAX_KEYS`, each key it did not delete an
  `S3DeleteFailure`.
- `stream.mojo`: `S3Streams[RT, C, K]`, the streamed GET and PUT over aws_core's
  streaming transport: a GET's body read in a fixed window of pieces, a
  PUT's drawn into fixed pieces and sent as one PutObject or a multipart
  upload, part by part, each with its SHA-256 checksum; and the multipart
  verbs of objectstore's `MultipartStore`.
- `trust.mojo` (not re-exported): the connector every transport dials
  through, TLS trusting `S3Config.ca_file` when it names one.
- `s3_fs.mojo`: `S3Fs[RT, C, T, K]`, one bucket as fs's `FileSystem`
  (listing, shallow listing, ranged reads of one object version per file
  handle, one-request footers, multipart writes, delete, and up to the
  in-flight bounds of requests at once), with `S3FileHandle` and
  `S3WriteFile`; `s3_fs_options.mojo`: `S3FsOptions`; `s3_fs_jobs.mojo`
  (not re-exported): the concurrent requests S3Fs runs.
- `inflight.mojo`: `run_bounded_inflight`, N jobs on at most K threads
  (fork_join), each over a store of its own, and `inflight_workers`.
- `s3_endpoint.mojo`: `s3_endpoint_is_plaintext`, `s3_connector_factory`
  and `s3_prod_fs`, which pick the plaintext connector only for an
  `http://` endpoint (or one whose CA file the store's own TLS trusts) and
  TLS otherwise, over http_client's `KernelSchemeConnector`.
- `s3_scan_fs.mojo`: `S3ScanFs[RT, C, T, K]`, fs's `ScanFsOpener` for S3: it
  opens one `S3Fs` per bucket a plan's scan names, with one configuration,
  connector and reactor factories, credential source and clock.
- `presign.mojo`: `S3PresignSigner[T, K]`, presigned GET and PUT URLs as an
  `ObjectUrlSigner`, over aws_core's `sigv4_presign`, signing only
  `host`.
"""

from .config import (
    AddressingStyle,
    S3Config,
    S3StreamConfig,
    S3_DEFAULT_COPY_PART_BYTES,
    S3_DEFAULT_LIST_MAX_PAGES,
    S3_DEFAULT_LIST_PAGE_SIZE,
    S3_DEFAULT_MAX_INFLIGHT,
    S3_DEFAULT_STREAM_PART_PIECES,
    S3_DEFAULT_STREAM_PIECE_BYTES,
    S3_DEFAULT_STREAM_READ_PIECES,
    s3_standard_retry_policy,
)
from .errors import (
    S3_CONDITIONAL_CONFLICT_CODE,
    classify_http_status,
    s3_malformed,
    s3_store_error,
    s3_transport_error,
    s3_write_error,
    store_error_kind_from_message,
    store_error_kind_name,
)
from .ranges import (
    S3ByteRange,
    S3ContentRange,
    s3_check_partial,
    s3_offset_range_header,
    s3_parse_content_range,
    s3_suffix_range_header,
)
from .store import S3Store
from .store_types import (
    S3ListPage,
    S3RangePlan,
    S3RangeRead,
    S3SuffixRead,
    S3UploadedPart,
    S3_MAX_PART_NUMBER,
)
from .stream import S3Streams
from .s3express import (
    S3EXPRESS_CREATE_SESSION_URI,
    S3EXPRESS_EXPIRED_SESSION_CODE,
    S3EXPRESS_RENEW_BEFORE_SECONDS,
    S3ExpressSession,
    S3ExpressSessionMaker,
    S3ExpressSessions,
    s3express_create_session_target,
    s3express_session_expired,
    s3express_session_from_xml,
)
from .url_decode import s3_url_decode
from .conditional_store import S3ConditionalStore
from .delete import S3DeleteFailure, S3_DELETE_OBJECTS_MAX_KEYS
from .presign import S3PresignSigner, S3_UNSIGNED_PAYLOAD
from .inflight import InflightJobs, inflight_workers, run_bounded_inflight
from .s3_fs import S3FileHandle, S3Fs, S3WriteFile
from .s3_endpoint import s3_connector_factory, s3_endpoint_is_plaintext, s3_prod_fs
from .s3_scan_fs import S3ScanFs
from .s3_fs_options import (
    S3FsOptions,
    S3_FS_ALL_RANGES,
    S3_FS_DEFAULT_PART_BYTES,
    S3_FS_DEFAULT_UPLOAD_MAX_INFLIGHT,
    S3_FS_UPLOAD_MAX_INFLIGHT_CAP,
    S3_MAX_PART_BYTES,
    S3_MIN_PART_BYTES,
)
