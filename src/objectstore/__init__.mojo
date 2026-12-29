"""`objectstore` — vendor-neutral cloud object-storage abstraction.

The network-free core:
  * Path (normalized /-delimited path; .. / . rejected)
  * objectstore_uri.parse (s3://, gs://, az://, abfs://, file://)
  * types.* (ObjectMeta, GetRange, RangeSet, GetOptions, ListResult,
             CoalescePolicy, StoreError)
  * user_metadata.* (UserMetadata, ContentType, PutOptions: the user
             metadata a write names and `head` answers, and the content
             type a write names)
  * refined_store.* (the refining traits: StreamingStore, PagedListStore,
             ConditionalDeleteStore, MultipartStore, CopyStore and
             RefinedStore, which has them all), and the FaultStore and
             GateStore test wrappers over a RefinedStore
  * ObjectStore trait (a narrowed surface — sync metadata only; the
             byte-fetch methods live with the HTTP-backed conformers)
  * ObjectStoreHttpStub trait (the local HTTP-client seam; see the
             notes in store.mojo for how a real client replaces it)
  * RequestCore[Http] (a skeleton parameterized over the
             ObjectStoreHttpStub bound; production HTTP client + the
             in-memory test conformer both monomorphize through it)
  * coalesce.mojo (the range-coalescing PLAN)

The real S3/GCS/Azure backends live in their own per-cloud packages.

Per placement:
  * The abstract `CredentialProvider` trait lives in the core packages
    (NOT in this package) — runtime-free, vendor-neutral, so it sits
    below the per-cloud `_core` packages that conform to it.
  * `ByteBuf` (= `ByteBuffer`) and `ByteBufMut` (= `ByteView[mut=True]`)
    are existing the core packages types — consumed, not
    redefined.
"""

from .path import Path
from .objectstore_uri import (
    ObjectStoreUri,
    Scheme,
    SCHEME_S3,
    SCHEME_GS,
    SCHEME_AZ,
    SCHEME_ABFS,
    SCHEME_FILE,
    parse,
)
from .types import (
    CoalescePolicy,
    GetOptions,
    GetRange,
    GET_RANGE_BOUNDED,
    GET_RANGE_OFFSET,
    GET_RANGE_SUFFIX,
    ListResult,
    ObjectMeta,
    RangeSet,
    StoreError,
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_CONFLICT,
    STORE_ERR_INVALID_KEY,
    STORE_ERR_INVALID_PART,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_NOT_IMPLEMENTED,
    STORE_ERR_NOT_SENT,
    STORE_ERR_PERMISSION_DENIED,
    STORE_ERR_THROTTLED,
    STORE_ERR_PRECONDITION,
    STORE_ERR_STALLED,
    STORE_ERR_TOO_LARGE,
    STORE_ERR_TRANSPORT,
    STORE_ERR_MALFORMED,
    WritePrecondition,
    WRITE_PRECOND_NONE,
    WRITE_PRECOND_IF_NONE_MATCH_STAR,
    WRITE_PRECOND_IF_MATCH,
    WRITE_PRECOND_IF_NONE_MATCH,
)
# The user metadata of an object (S3's x-amz-meta-*): what a write names in its
# PutOptions and `head` answers in ObjectMeta.user_metadata.
from .user_metadata import (
    ContentType,
    PutOptions,
    USER_METADATA_MAX_BYTES,
    UserMetadata,
)
from .store import (
    AsyncCasStore,
    CAS_OP_ERR,
    CAS_OP_PENDING,
    CAS_OP_READY,
    CasOpProgress,
    CasReadResult,
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
    ObjectStoreHttpStub,
)
from .cas_manifest import (
    AppendResult,
    CasManifestStore,
    CatalogSidecar,
    LIFECYCLE_PUBLISHED,
    LIFECYCLE_SCHEDULED_FOR_DELETE,
    LIFECYCLE_STAGED,
    LogStart,
    ManifestHead,
    MetadataStore,
    RetryPolicy,
    catalog_key,
    chunk_key,
    decode_chunk_body,
    decode_chunk_record_count,
    decode_head,
    decode_log_start,
    encode_chunk,
    encode_head,
    encode_log_start,
    head_key,
    lifecycle_name,
    log_start_key,
    moved_tombstone_key,
    tombstone_key,
)
# The object-store READINESS predicate every object-store-backed managed app answers
# `GET /healthz` with: ONE sentinel-prefix hierarchical listing, which
# unlike a `head` on a missing object — separates "bucket absent / unauthorized"
# (error => NOT ready) from "prefix empty" (success => ready).
from .store_readiness import (
    object_store_reachable,
    STORE_READINESS_PROBE_PREFIX,
)
# The refining traits (streamed get and put, a paged flat listing,
# delete_if_match, multipart upload, copy) and the fault and gate test
# wrappers over a store that has them all.
from .refined_store import (
    ByteWindow,
    ChunkSink,
    ChunkSource,
    CompletedPart,
    ConditionalDeleteStore,
    CopyStore,
    ListCursor,
    ListPage,
    MULTIPART_MAX_PARTS,
    MultipartStore,
    PagedListStore,
    RefinedStore,
    StreamingStore,
    UploadId,
    resolve_window,
)
from .store_ops import (
    STORE_OP_ABORT_UPLOAD,
    STORE_OP_COMPLETE_UPLOAD,
    STORE_OP_COPY,
    STORE_OP_CREATE_UPLOAD,
    STORE_OP_DELETE,
    STORE_OP_DELETE_IF_MATCH,
    STORE_OP_GET,
    STORE_OP_HEAD,
    STORE_OP_LIST,
    STORE_OP_PUT,
    STORE_OP_UPLOAD_PART,
)
from .fault_store import FaultStore, StoreCall
from .gate_store import GATE_POST, GATE_PRE, GateStore, StoreGate
from .in_memory_conditional_store import InMemoryConditionalStore
from .delimiter_faithful_conditional_store import (
    DelimiterFaithfulConditionalStore,
)
from .shared_in_memory_conditional_store import (
    SharedInMemoryConditionalStore,
)
from .shared_in_memory_slow_cas_store import SharedInMemorySlowCasStore
from .shared_in_memory_latency_store import SharedInMemoryLatencyStore
from .local_fs_conditional_store import LocalFsConditionalStore
from .request_core import RequestCore
from .coalesce import (
    AbsoluteRange,
    CoalescePlan,
    CoalescedRange,
    OriginalSlice,
    plan_coalesce,
)
# The neutral, low-level shard-id + sub-lineage PATH KERNEL. It lives here,
# low in the dependency graph, so the pgsql/table-store index-sharding path can
# reuse it WITHOUT importing the search packages; the search metastore
# re-exports it.
from .sublineage_shard_keys import (
    LINEAGE_BASE_SHARD,
    is_reserved_shard_id,
    make_shard_id,
    shard_manifest_prefix,
    _discover_shard_ids,
)

# PRESIGN SEAM — the cloud-neutral `ObjectUrlSigner` trait plus the
# `PresignedUrl` value it mints. See presign.mojo's header for why this is a
# trait and not a GCS function: a managed app deploys into the CUSTOMER's cloud,
# and all three object stores have this primitive with a different algorithm.
from .presign import (
    PRESIGN_MAX_TTL_SECONDS,
    presign_percent_encode,
    presign_is_unreserved,
    PRESIGN_MIN_TTL_SECONDS,
    ObjectUrlSigner,
    PresignedHeader,
    PresignedUrl,
    check_presign_ttl,
)
