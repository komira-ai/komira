# =============================================================================
# iceberg_catalog/iceberg_catalog.mojo — the READ-path catalog-resolver
#   SEAM: `IcebergCatalog` + `ResolvedTable` + a storage-based conformer.
# =============================================================================
#
# WHAT THIS IS. The catalog-agnostic RESOLVE seam the Iceberg read path
# resolves a table through: it maps `namespace.table` -> the object-store URI
# of the table's current `metadata.json`. Reading the table's data from that
# URI is a table reader's job. Creating and committing tables is not on this
# seam: it is a method of the REST client (`IcebergRestCatalog.create_table`,
# `commit_table`) and the committer (iceberg_commit.mojo), because only that
# one adapter writes so far (docs/design/iceberg_tables.md, "Package
# changes": no new catalog trait until a second adapter exists).
#
# THE SEAM. `IcebergCatalog.load_table[RT](reactor, namespace, table) ->
# ResolvedTable`. The caller passes the reactor of the runtime it runs on (a
# synchronous program, the one of the `BlockingRuntime` it built): a library
# never starts a runtime of its own (docs/design/work_stealing_runtime.md, "A
# library never picks or starts a runtime"). Two conformers ride the SAME seam
# so the read path is catalog-agnostic:
#   * `IcebergRestCatalog[T, P]` (iceberg_rest_catalog_client.mojo) — the
#     STANDARD Iceberg REST protocol (GET /v1/config + GET /v1/{prefix}/
#     namespaces/{ns}/tables/{tbl}), parsing the loadTable JSON into a
#     ResolvedTable.
#   * `StorageBasedCatalog` (below) — the "Hadoop"/bucket+prefix resolver: a
#     table is at a KNOWN metadata-location; resolution is a pure map lookup, no
#     network. This is the OTHER conformer, proving the seam covers BOTH the REST
#     and the storage-based worlds without a leak.
#
# THE LOAD-BEARING OUTPUT is `ResolvedTable.metadata_location` — the object-store
# URI (e.g. `s3://bucket/db/table/metadata/00003-....metadata.json`) of the
# current metadata.json. The storage-based reader is handed exactly this URI. A
# resolution that yields an EMPTY metadata_location is a hard error at the client
# layer (fail loud, never a silent empty string).
#
# ENCAPSULATION. ZERO UnsafePointer in any signature; ZERO wildcard
# origins; ZERO unsafe_from_address. Every field is an owned typed value
# (`String` / `List[String]`). `def`-based, Mojo 1.0.0.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime


# =============================================================================
# §0 — ResolvedTable — the output every catalog conformer's resolve returns.
# =============================================================================


struct ResolvedTable(Copyable, Movable, Deinitable):
    """The result of resolving `namespace.table` through a catalog.

    Field layout:
      var metadata_location: String    — the LOAD-BEARING output: the object-
                                          store URI of the current metadata.json.
                                          This is the bucket+prefix location the
                                          storage-based reader consumes. NEVER
                                          empty on a successful resolution.
      var metadata: String             — the raw table-metadata JSON document (as
                                          returned in the REST loadTable response's
                                          `metadata` key, or "" for a storage-based
                                          resolution that only knows the location).
                                          SURFACED verbatim; the metadata.json
                                          PARSER is a flagged follow-on (see the
                                          module header of the REST client).
      var config_names: List[String]   — per-table config-override keys (parallel
                                          to config_values). From the loadTable
                                          `config` object; empty for storage-based.
      var config_values: List[String]  — per-table config-override values.

    a plain owned-field struct — only `String`/`List[String]` heap fields,
    no pointer field, no wildcard origin, lives only as a value in plain List[T]
    / as a return value. Not stored in any byte-slab."""

    var metadata_location: String
    var metadata: String
    var config_names: List[String]
    var config_values: List[String]

    def __init__(
        out self,
        var metadata_location: String,
        var metadata: String,
        var config_names: List[String],
        var config_values: List[String],
    ):
        self.metadata_location = metadata_location^
        self.metadata = metadata^
        self.config_names = config_names^
        self.config_values = config_values^

    @staticmethod
    def with_location(var metadata_location: String) -> ResolvedTable:
        """A ResolvedTable that carries only the metadata-location (the
        storage-based case — the reader needs only the URI). Empty metadata +
        empty config."""
        return ResolvedTable(
            metadata_location^,
            String(""),
            List[String](),
            List[String](),
        )

    def copy(self) -> Self:
        return ResolvedTable(
            String(self.metadata_location),
            String(self.metadata),
            self.config_names.copy(),
            self.config_values.copy(),
        )

    @always_inline
    def has_location(self) -> Bool:
        """True iff a non-empty metadata-location was resolved. The client
        layer asserts this (a missing/empty metadata-location is a hard error,
        NOT a silent empty string)."""
        return self.metadata_location.byte_length() > 0

    def config_value(self, name: String) -> String:
        """Look up a per-table config-override value by key; empty String if
        absent. (Case-sensitive, matching the REST `config` object keys.)"""
        for i in range(len(self.config_names)):
            if self.config_names[i] == name:
                return String(self.config_values[i])
        return String("")


# =============================================================================
# §1 — IcebergCatalog — the resolve seam.
# =============================================================================


trait IcebergCatalog(Movable, Deinitable):
    """The READ-path catalog every Iceberg-table resolution goes through. ONE
    method: `load_table[RT](reactor, namespace, table) -> ResolvedTable`. A
    REST catalog resolves over HTTP on the caller's `reactor`; a storage-based
    catalog resolves by a known location and leaves the reactor alone. No
    UnsafePointer crosses the boundary — the caller's reactor and two
    `String`s in, a `ResolvedTable` out.

    Resolve only: creating and committing are methods of
    `IcebergRestCatalog`, the one adapter that writes, until a second adapter
    gives this trait a second implementation of them."""

    def load_table[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        namespace: String,
        table: String,
    ) raises -> ResolvedTable:
        """Resolve `namespace.table` -> its current metadata-location (+ the raw
        metadata JSON + per-table config, when the catalog surfaces them). RAISES
        on a resolution failure — a 404 namespace/table, a transport error, a
        malformed loadTable response, or a MISSING metadata-location (fail loud,
        never a silent empty string). A catalog that sends a request drives it
        on `reactor`, the caller's; none starts a runtime of its own."""
        ...


# =============================================================================
# §2 — StorageBasedCatalog — the bucket+prefix conformer (no network).
# =============================================================================


struct StorageBasedCatalog(IcebergCatalog, Movable, Deinitable):
    """The "Hadoop"/bucket+prefix catalog conformer: a table's current
    metadata-location is KNOWN (registered up front, or derived by a
    version-hint pointer read the caller has already done), so resolution is a
    pure in-memory map lookup — ZERO network. This is the OTHER `IcebergCatalog`
    conformer, proving the seam covers the storage-based world too: the read
    path can be handed EITHER an `IcebergRestCatalog` or a `StorageBasedCatalog`
    and behaves identically (it calls `load_table` and consumes the returned
    metadata-location).

    Register `(namespace, table) -> metadata_location` via `register`; a later
    `register` of the same identifier replaces its location (the table's
    metadata moved). `load_table` matches namespace AND table as two separate
    strings, so namespace `a.b` + table `c` and namespace `a` + table `b.c` are
    different tables (Iceberg names may contain `.`).

    a plain owned-field struct — three parallel `List[String]` registries, no
    pointer field, no wildcard origin."""

    var _namespaces: List[String]
    var _tables: List[String]
    var _locations: List[String]

    def __init__(out self):
        self._namespaces = List[String]()
        self._tables = List[String]()
        self._locations = List[String]()

    def register(
        mut self,
        namespace: String,
        table: String,
        var metadata_location: String,
    ):
        """Register the KNOWN current metadata-location for `(namespace,
        table)`, replacing any location registered for it before. The
        storage-based resolver's whole job (in the read path the caller
        typically derives this from the version-hint pointer / a fixed prefix)."""
        var i = self._find(namespace, table)
        if i >= 0:
            self._locations[i] = metadata_location^
            return
        self._namespaces.append(namespace)
        self._tables.append(table)
        self._locations.append(metadata_location^)

    def load_table[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        namespace: String,
        table: String,
    ) raises -> ResolvedTable:
        """The location registered for `namespace.table`. No I/O: `reactor`
        is not used."""
        var i = self._find(namespace, table)
        if i >= 0:
            return ResolvedTable.with_location(String(self._locations[i]))
        raise Error(
            String("IcebergCatalogError: no table registered for '")
            + _table_key(namespace, table)
            + String("' (StorageBasedCatalog)")
        )

    def _find(self, namespace: String, table: String) -> Int:
        """The index of the `(namespace, table)` registration, or -1."""
        for i in range(len(self._tables)):
            if self._namespaces[i] == namespace and self._tables[i] == table:
                return i
        return -1


# =============================================================================
# §3 — shared helper.
# =============================================================================


def _table_key(namespace: String, table: String) -> String:
    """The `namespace.table` display name, for error messages only. Not an
    identity: `a.b`+`c` and `a`+`b.c` render the same, so lookups compare the
    two parts separately."""
    return namespace + String(".") + table
