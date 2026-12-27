"""Test-only: the object-store conformance suite, what a create-only object
store must do, written once, generic over any `ConformingStore`: a store
with the verbs the cases call (an `objectstore` `RefinedStore` is one).

  violation.mojo     the cases (`CASE_*`, `case_name`), `Violation`,
                     `IdenticalPut`, and a run's `Report`
  bodies.mojo        the bytes the cases write, `PieceSource` and `Collect`
  calls.mojo         `ConformingStore`, and the store calls the cases make,
                     each turning a wrong answer into a `Violation`
  cases_write.mojo   claims, create-only, identical-put, streamed
  cases_race.mojo    create-race: concurrent writers of one key
  cases_read.mojo    range, head, delete
  cases_list.mojo    list, pages
  suite.mojo         `check_case` (one case) and `run_suite` (every case,
                     each cleaned up after, and the `Report`)
  defect_store.mojo  `DefectStore`: a store broken one way at a time, to
                     show that each case finds its defect
"""

from .bodies import PieceSource
from .calls import ConformingStore
from .defect_store import (
    DEFECT_ABSENT_FORBIDDEN,
    DEFECT_ACCEPTS_IDENTICAL,
    DEFECT_ACCEPTS_ZERO_MAX_KEYS,
    DEFECT_CUTS_LAST_BYTE,
    DEFECT_DELETE_ABSENT_FAILS,
    DEFECT_DROPS_NON_ASCII,
    DEFECT_FLIPS_BYTE,
    DEFECT_HEAD_FINDS_ABSENT,
    DEFECT_HEAD_FAILS,
    DEFECT_IGNORES_MAX_KEYS,
    DEFECT_KEEPS_FAILED_BODY,
    DEFECT_LARGE_CHUNKS,
    DEFECT_LISTS_DELETED,
    DEFECT_LONG_HEAD,
    DEFECT_LOSERS_CONFLICT,
    DEFECT_NEVER_ENDS,
    DEFECT_NONE,
    DEFECT_OVERWRITES,
    DEFECT_PAST_END_EMPTY,
    DEFECT_PUT_FAILS,
    DEFECT_RANGE_WRONG,
    DEFECT_RACY_CHECK,
    DEFECT_STORES_LOSER,
    DEFECT_STREAM_OVERWRITES,
    DEFECT_SWALLOWS_BODY_ERROR,
    DEFECT_UNORDERED,
    DEFECT_VANISHING_CONFLICT,
    DEFECT_WRONG_ETAG,
    DefectStore,
)
from .suite import check_case, run_suite
from .violation import (
    CASE_CLAIMS,
    CASE_CREATE_ONLY,
    CASE_CREATE_RACE,
    CASE_DELETE,
    CASE_HEAD,
    CASE_IDENTICAL_PUT,
    CASE_LAST,
    CASE_LIST,
    CASE_PAGES,
    CASE_RANGE,
    CASE_STREAMED,
    IdenticalPut,
    Outcome,
    Report,
    Violation,
    case_name,
)
