"""The sources a session has bound, and the object stores they read, as plain values.

`BoundSources` holds the Parquet source of each name bound on a session
(`bindings.bind_source`), by name without regard to case. A source bound to an
`s3://`, `az://` or `gs://` location has a descriptor that names the store and
the bucket (`FsDescriptorPod`), as a plan names it. What reaching that bucket
takes is kept in `BoundStores`, one `BoundStore` per bound source: the store,
the bucket (an Azure container), the NAME of the credential and the settings
(endpoint, region, addressing). No credential value is ever held here; the
run reveals the values from the session's credentials when it builds the
file systems it reads through (`bindings.store_opener`).
"""

from scan_source.parquet_source import ParquetSource


@fieldwise_init
struct BoundStore(Copyable, Movable):
    """How one bound source's bucket is reached (module header)."""

    var table: String
    """The name the source is bound under, lower-cased as `BoundSources`
    folds it."""
    var scheme: UInt8
    """`plan_expr`'s `FS_SCHEME_S3`, `FS_SCHEME_AZURE` or `FS_SCHEME_GCS`."""
    var bucket: String
    """The S3 or GCS bucket, or the Azure container."""
    var credential: String
    """The name of the sealed credential the store is read with, or
    `anonymous` (Azure only)."""
    var endpoint: String
    """The store's endpoint; "" for the provider's own."""
    var region: String
    """The S3 region requests are signed for; "" for Azure and GCS."""
    var path_style: Bool
    """Whether the bucket (S3) or the account (Azure) is addressed in the
    path rather than the host; False for GCS, whose gRPC calls name the
    bucket."""
    var account: String
    """The Azure storage account; "" for S3 and GCS."""

    def same_access(self, other: BoundStore) -> Bool:
        """Whether `other` reaches its bucket the same way: the same store,
        bucket, credential name, endpoint, region, addressing and account."""
        return (
            self.scheme == other.scheme
            and self.bucket == other.bucket
            and self.credential == other.credential
            and self.endpoint == other.endpoint
            and self.region == other.region
            and self.path_style == other.path_style
            and self.account == other.account
        )


struct BoundStores(Movable):
    """The `BoundStore` of every source a session holds bound to an object
    store, and the scan node ids those sources carry."""

    var stores: List[BoundStore]
    var _next_node: Int

    def __init__(out self):
        """No store bound."""
        self.stores = List[BoundStore]()
        self._next_node = 0

    def next_node_id(mut self) -> Int:
        """A node id no source bound on this session carries yet."""
        var id = self._next_node
        self._next_node += 1
        return id

    def forget(mut self, table: String):
        """Drop the store of `table` (any case), if it has one."""
        var key = table.lower()
        var kept = List[BoundStore]()
        for i in range(len(self.stores)):
            if self.stores[i].table != key:
                kept.append(self.stores[i].copy())
        self.stores = kept^


struct BoundSources(Movable):
    """The Parquet source of every name a session has bound, found without
    regard to case. A name holds one source: binding it again replaces it."""

    var _names: List[String]
    var _sources: List[ParquetSource]

    def __init__(out self):
        """No source bound."""
        self._names = List[String]()
        self._sources = List[ParquetSource]()

    def _index_of(self, name: String) -> Int:
        var key = name.lower()
        for i in range(len(self._names)):
            if self._names[i] == key:
                return i
        return -1

    def has(self, name: String) -> Bool:
        """Whether a source is bound under `name` (any case)."""
        return self._index_of(name) >= 0

    def source_of(self, name: String) raises -> ParquetSource:
        """A copy of the source bound under `name` (any case).

        Raises:
            Error when no source is bound under `name`.
        """
        var i = self._index_of(name)
        if i < 0:
            raise Error("no source is bound under the name '" + name + "'")
        return self._sources[i].copy()

    def add(mut self, name: String, var source: ParquetSource):
        """Bind `source` under `name` (any case), replacing the source of that
        name."""
        var i = self._index_of(name)
        if i >= 0:
            self._sources[i] = source^
            return
        self._names.append(name.lower())
        self._sources.append(source^)

    def remove(mut self, name: String):
        """Drop the source of `name` (any case), if it has one."""
        var i = self._index_of(name)
        if i < 0:
            return
        _ = self._names.pop(i)
        _ = self._sources.pop(i)
