# =============================================================================
# segment_deps -- whether a segment a descriptor reads from is among the
# segments it waits on (`SegmentDescPod.deps`)
# =============================================================================

from physical_plan.physical_plan import SegmentDescPod


def is_dependency(ref desc: SegmentDescPod, seg_id: Int) -> Bool:
    """True when `seg_id` is among `desc`'s dependencies."""
    for i in range(len(desc.deps)):
        if desc.deps[i] == seg_id:
            return True
    return False


def check_reads_a_dependency(ref desc: SegmentDescPod, producer: Int) raises:
    """Raise unless `producer` is among the dependencies of `desc`."""
    if is_dependency(desc, producer):
        return
    raise Error(
        "pipeline_exec: segment "
        + String(desc.seg_id)
        + " reads the output of segment "
        + String(producer)
        + ", which is not among its dependencies"
    )
