"""The write target of a frame's plan and the envelope version it needs.

`write_target` is where a sink writes the plan's rows: a file, or, with
partition columns, a Hive-partitioned directory. `envelope_version` is the
format version of an envelope carrying such a target, the least a reader must
understand to run it (src/plan_wire/README.md): 4 with no target, 5 with one,
7 when the target carries partition columns
(`plan_wire.PLAN_WIRE_PARTITIONED_WRITE_MIN_VERSION`).
"""

from plan_proto.plan import WireWriteTarget
from plan_proto.plan_vocabulary import WriteCompression, WriteFormat

comptime FORMAT_VERSION: UInt32 = 4
"""The envelope version of a plan with no write target."""

comptime WRITE_FORMAT_VERSION: UInt32 = 5
"""The envelope version of a plan with a write target, the version that
carries one."""

comptime PARTITIONED_FORMAT_VERSION: UInt32 = 7
"""The envelope version of a plan whose write target carries partition
columns (`WireWriteTarget.partition_by`), the version that carries them."""


def write_target(path: String, file_format: Int, codec: Int) -> WireWriteTarget:
    """A write of the plan's rows to the file `path`, as `file_format` (a
    WriteFormat) compressed with `codec` (a WriteCompression)."""
    return write_target(path, file_format, codec, List[String]())


def write_target(path: String, file_format: Int, codec: Int, var partition_by: List[String]) -> WireWriteTarget:
    """A write of the plan's rows to `path`, as `file_format` (a WriteFormat)
    compressed with `codec` (a WriteCompression): a file, or with
    `partition_by` not empty a Hive-partitioned directory with one level per
    column, in order."""
    # The target's oneof is case 1, `path`; case 2, `database`, is not a file.
    return WireWriteTarget(WriteFormat(file_format), WriteCompression(codec), partition_by^, None, 1, Optional(path), None)


def envelope_version(target: Optional[WireWriteTarget]) -> UInt32:
    """The envelope version of a plan written to `target`: 4 with none, 5
    with one, 7 when it carries partition columns."""
    if not target:
        return FORMAT_VERSION
    if len(target.value().partition_by) > 0:
        return PARTITIONED_FORMAT_VERSION
    return WRITE_FORMAT_VERSION
