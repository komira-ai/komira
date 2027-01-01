# =============================================================================
# result_root -- the result segment is in the plan and is its only root
# =============================================================================
#
# A plan's result is the output of one segment, named by its id. A root is a
# segment no other segment depends on: its output is read by nothing in the
# plan. `check_result_root` refuses, with `PHYSICAL_PLAN_RESULT_NOT_ROOT`, a
# result id that names no segment, a result another segment reads, and a root
# that is not the result (its output would be computed and dropped). `lower`
# builds plans that pass; the executor checks a plan it is handed before any
# segment runs (`sdk_exec.engine_execute.run_lowered_plan_with`).
#
# A dependency outside the plan is not this check's to name: it is skipped
# here and refused by `pipeline_exec.plan_check.check_plan`.
# =============================================================================

from physical_plan.physical_plan import SegmentDescPod

comptime PHYSICAL_PLAN_RESULT_NOT_ROOT = "PHYSICAL_PLAN_RESULT_NOT_ROOT"
"""Refusal: the result segment of a plan handed to the executor is not in the
plan, is read by another segment, or is not the plan's only root."""

comptime _ONLY_ROOT = "; the result must be the plan's only root"


def check_result_root(
    ref segments: List[SegmentDescPod], result_seg_id: Int
) raises:
    """Raise `PHYSICAL_PLAN_RESULT_NOT_ROOT` unless `result_seg_id` is the id of
    a segment of `segments` that no segment depends on, and every other segment
    is depended on by one. Checked in this order, and the first segment that
    fails is named: a result outside the plan, a result another segment reads
    (named by the first reader), a root that is not the result (the lowest)."""
    var n = len(segments)
    if result_seg_id < 0 or result_seg_id >= n:
        raise Error(
            String(PHYSICAL_PLAN_RESULT_NOT_ROOT)
            + ": the result is segment "
            + String(result_seg_id)
            + ", and the plan has "
            + String(n)
            + " segments"
        )
    var read = List[Bool](length=n, fill=False)
    for i in range(n):
        for d in range(len(segments[i].deps)):
            var dep = segments[i].deps[d]
            if dep < 0 or dep >= n:
                continue
            if dep == result_seg_id:
                raise Error(
                    String(PHYSICAL_PLAN_RESULT_NOT_ROOT)
                    + ": the result, segment "
                    + String(result_seg_id)
                    + ", is read by segment "
                    + String(i)
                    + _ONLY_ROOT
                )
            read[dep] = True
    for i in range(n):
        if i != result_seg_id and not read[i]:
            raise Error(
                String(PHYSICAL_PLAN_RESULT_NOT_ROOT)
                + ": segment "
                + String(i)
                + " is read by no segment and is not the result (segment "
                + String(result_seg_id)
                + ")"
                + _ONLY_ROOT
            )
