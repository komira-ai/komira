"""`metrics` -- the metrics model.

Per-operator `MetricsSet`s (counters, time, gauges), attribute-set interning,
the per-worker series and histogram tables with their export sweep, the
EXPLAIN ANALYZE collector and renderer, and labelled families (`family`)
rendered as a Prometheus text page (`text_format`).

Per-worker state is indexed by the worker id: each worker owns a disjoint
slot, so recording needs no thread-local storage and no atomics on the hot
path.

Public API: import directly from sub-modules. No facade.

Dependency direction (DAG, leaf-ish):
  metrics -> the core packages (Slab), name_registry (comptime name
                    ids), hashing (FNV-1a constants), clock

metrics MUST NOT depend on engine packages, on `trace` or on
`log`. The embedder constructs a `MetricsSet` and hands it to the engine
by borrowed reference, and holds its `Family` values itself; there are no
process-global registries.
"""
