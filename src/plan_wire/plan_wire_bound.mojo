# =============================================================================
# plan_wire_bound.mojo -- the names a plan's scans may read a bound source by.
# =============================================================================
#
# A Parquet scan of a source bound on a session carries the name the source
# was bound under (`WireParquetSource.bound_source`) and not the source's
# store, bucket or credential. The reader resolves the name against the table
# its caller gives (`PlanBoundSources`): the plan door passes its session's
# bindings, and a reader with no session passes an empty table, which refuses
# every bound scan by name (`BIND_NAME_UNBOUND`).
# =============================================================================

from plan_expr.fs_descriptor_pod import FsDescriptorPod


comptime BIND_NAME_UNBOUND = "BIND_NAME_UNBOUND"
"""A scan names a bound source that the reader's table does not bind."""


struct PlanBoundSources(Copyable, Movable):
    """The bound sources a decode resolves scan names against: each name
    (found without regard to case, as the catalog finds table names) with
    the store and bucket its source is read through."""

    var _names: List[String]
    var _stores: List[FsDescriptorPod]

    def __init__(out self):
        """An empty table: every bound scan is refused by name."""
        self._names = List[String]()
        self._stores = List[FsDescriptorPod]()

    def add(mut self, name: String, store: FsDescriptorPod):
        """Bind `name` to `store`, replacing what the name had."""
        var key = name.lower()
        for i in range(len(self._names)):
            if self._names[i] == key:
                self._stores[i] = store.copy()
                return
        self._names.append(key^)
        self._stores.append(store.copy())

    def store_of(self, name: String) raises -> FsDescriptorPod:
        """The store `name` is bound to.

        Raises:
            `BIND_NAME_UNBOUND: no source is bound to '<name>'; bound names:
            <sorted names>; bind the name first`, or `...; no name is bound;
            bind the name first` when the table is empty.
        """
        var key = name.lower()
        for i in range(len(self._names)):
            if self._names[i] == key:
                return self._stores[i].copy()
        var bound = String("no name is bound")
        if len(self._names) > 0:
            bound = "bound names: " + String(", ").join(_sorted(self._names))
        raise Error(
            String(BIND_NAME_UNBOUND) + ": no source is bound to '" + name
            + "'; " + bound + "; bind the name first"
        )


def _sorted(names: List[String]) -> List[String]:
    var out = names.copy()
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j - 1] > out[j]:
            out.swap_elements(j - 1, j)
            j -= 1
    return out^
