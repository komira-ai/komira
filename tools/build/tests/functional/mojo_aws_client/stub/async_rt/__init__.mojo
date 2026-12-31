"""A stub `async_rt` for the mojo_aws_client fixtures.

The real package is komira//src/async_rt. A library of this cell cannot
depend on it (a mojo_library of another cell carries another cell's
MojoPkgTSet type), so this package is kept by hand: only the modules a
client-mode generated module imports (`async_rt.reactor.reactor` and
`async_rt.runtime.runtime_trait`) and what a test needs to build a runtime
and take its reactor (`async_rt.ops.waker_sink` and
`async_rt.runtime.blocking_runtime`), each with the real one's path, names
and signatures as far as those uses go. The reactor does no I/O and the
runtime schedules nothing: the stub aws_core sends nothing, so the
reactor is only handed through.
"""
