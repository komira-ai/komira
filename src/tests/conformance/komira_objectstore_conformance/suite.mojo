# =============================================================================
# komira_objectstore_conformance/suite.mojo -- run one case, or every case
#   with its clean-up, and report.
# =============================================================================
#
# `run_suite` runs every case, in case order, each under `<root><case>/`
# (which should hold nothing), whatever the cases before it found; then it
# deletes every key under that prefix and checks that the prefix lists
# nothing. A case's outcome is its first violation, or, if it found none,
# the first its clean-up found: a store that cannot be emptied fails.
# =============================================================================

from objectstore.refined_store import RefinedStore
from objectstore.types import ObjectMeta

from .calls import LIST_ALL_KEYS, PAGE_BOUND, listed, remove, walk
from .cases_list import list_case, pages_case
from .cases_race import create_race
from .cases_read import delete_case, head_case, range_case
from .cases_write import claims, create_only, identical_put, streamed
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


def check_case[S: RefinedStore](
    case_id: UInt8, store: S, prefix: String, identical: IdenticalPut
) raises Violation:
    """Run case `case_id` against `store` under `prefix`, which should hold nothing,
    and raise the first violation it finds. What the case wrote is left
    under the prefix. `identical` is what the store answers to a create of
    the bytes a key holds. A `case_id` outside 1..`CASE_LAST` is a violation of
    its own."""
    if case_id == CASE_CLAIMS:
        claims(store, prefix)
    elif case_id == CASE_CREATE_ONLY:
        create_only(store, prefix)
    elif case_id == CASE_IDENTICAL_PUT:
        identical_put(store, prefix, identical)
    elif case_id == CASE_CREATE_RACE:
        create_race(store, prefix, identical)
    elif case_id == CASE_STREAMED:
        streamed(store, prefix)
    elif case_id == CASE_RANGE:
        range_case(store, prefix)
    elif case_id == CASE_HEAD:
        head_case(store, prefix)
    elif case_id == CASE_DELETE:
        delete_case(store, prefix)
    elif case_id == CASE_LIST:
        list_case(store, prefix)
    elif case_id == CASE_PAGES:
        pages_case(store, prefix)
    else:
        raise Violation(
            case_id, String("check_case"), prefix,
            String("a case 1..") + String(CASE_LAST), String(case_id),
        )


def clean[S: RefinedStore](case_id: UInt8, store: S, prefix: String) raises Violation:
    """Delete every key under `prefix`; the prefix must then list nothing."""
    var left = walk(case_id, store, prefix, LIST_ALL_KEYS, PAGE_BOUND)
    for i in range(len(left)):
        remove(case_id, store, left[i].location)
    listed(case_id, store, prefix, List[ObjectMeta]())


def run_suite[S: RefinedStore](store: S, root: String, identical: IdenticalPut) -> Report:
    """Run every case against `store`, each under `<root><case>/`, clean up
    after each, and report what each found (module header). `identical` is
    what the store answers to a create of the bytes a key holds."""
    var report = Report()
    for n in range(1, Int(CASE_LAST) + 1):
        var case_id = UInt8(n)
        var prefix = root + case_name(case_id) + "/"
        var found = Optional[Violation]()
        try:
            check_case(case_id, store, prefix, identical)
        except v:
            found = v^
        try:
            clean(case_id, store, prefix)
        except v:
            if not found:
                found = v^
        report.outcomes.append(Outcome(case_id, found^))
    return report^
