# =============================================================================
# komira_objectstore_conformance/cases_race.mojo -- create-race: concurrent
#   writers of one key.
# =============================================================================
#
# `RACE_WRITERS` writers, each on a thread of its own (`fork_join`), create
# one key at once, each through a clone of the store:
#
#   different  whole creates of different bytes: exactly one writer creates
#              the key, and every read gives its bytes;
#   streamed   the same with streamed creates;
#   same       whole creates of the same bytes: one writer creates the key,
#              or all do when the store accepts an identical create.
#
# A writer that lost is refused as a create of a used key, or answered
# CONFLICT, which S3 may answer to writers of one key that race and which
# does not say whether the write landed. So at most the wanted number of
# writers create the key, at least that many create it or are answered
# CONFLICT, and the key holds the bytes of a writer that created it (or, if
# none did, of one answered CONFLICT). Catches a create that checks for the
# key and writes in a second step, a loser's bytes kept, and writers that all
# vanished.
#
# The suite asks nothing of the order the writers run in: every answer above
# is what a store that creates atomically gives in any order.
# =============================================================================

from std.memory import ArcPointer

from fork_join import ForkJoinBody, fork_join
from sync import SpinMutex

from objectstore.path import Path
from objectstore.refined_store import RefinedStore
from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_CONFLICT,
    STORE_ERR_PRECONDITION,
    WritePrecondition,
)

from .bodies import PieceSource, body, bytes_got, same_bytes
from .calls import (
    WRITE_CHUNK,
    holds,
    path_of,
    read_window,
    refusal_of,
    refusal_text,
    stream_create,
    whole_create,
)
from .violation import CASE_CREATE_RACE, IdenticalPut, Violation


comptime RACE_WRITERS = 8
"""How many writers race for one key."""

comptime RACE_BYTES = 256
"""The length of each writer's body."""

comptime _CREATED = 1
comptime _REFUSED = 2
comptime _CONFLICT = 3
comptime _OTHER = 4


struct _Answers(Movable, Deinitable):
    """What each writer was answered, by its thread id."""

    var lock: SpinMutex
    var codes: List[Int]
    var texts: List[String]

    def __init__(out self, n: Int):
        self.lock = SpinMutex()
        self.codes = List[Int](length=n, fill=0)
        self.texts = List[String](length=n, fill=String(""))


struct _Writers[S: RefinedStore](ForkJoinBody, Movable, Deinitable):
    """The writers of one race: writer `tid` creates `key` with
    `bodies[tid]`, whole or streamed, through a clone of its own of the
    store, and records its answer."""

    var stores: List[Self.S]
    var key: String
    var bodies: List[List[UInt8]]
    var streamed: Bool
    var answers: ArcPointer[_Answers]

    def __init__(
        out self, store: Self.S, key: String, var bodies: List[List[UInt8]], streamed: Bool
    ):
        self.stores = List[Self.S]()
        for _ in range(len(bodies)):
            self.stores.append(store.clone())
        self.key = key
        self.bodies = bodies^
        self.streamed = streamed
        self.answers = ArcPointer[_Answers](_Answers(len(self.bodies)))

    def run(self, tid: Int) raises:
        var path = Path.parse(self.key)
        var answer: Optional[String]
        if self.streamed:
            var source = PieceSource(self.bodies[tid].copy(), 7)
            answer = stream_create(self.stores[tid], path, source, WRITE_CHUNK)
        else:
            answer = whole_create(
                self.stores[tid], path, self.bodies[tid], WritePrecondition.if_none_match_star()
            )
        var code = _CREATED
        var text = String("")
        if answer:
            text = answer.value()
            var kind = refusal_of(text)
            if kind == STORE_ERR_ALREADY_EXISTS or (
                not self.streamed and kind == STORE_ERR_PRECONDITION
            ):
                code = _REFUSED
            elif kind == STORE_ERR_CONFLICT:
                code = _CONFLICT
            else:
                code = _OTHER
        ref answers = self.answers[]
        answers.lock.lock()
        answers.codes[tid] = code
        answers.texts[tid] = text^
        answers.lock.unlock()


def race[S: RefinedStore](
    store: S, key: String, var bodies: List[List[UInt8]], streamed: Bool, want: Int
) raises Violation:
    """Runs one race for `key` (module header) and checks its answers and
    the bytes the key then holds."""
    var case_id = CASE_CREATE_RACE
    _ = path_of(case_id, key)
    var call = String("put_stream") if streamed else String("conditional_put")
    var writers = _Writers(store, key, bodies^, streamed)
    try:
        fork_join(writers, RACE_WRITERS)
    except e:
        raise Violation(
            case_id, String("fork_join"), key,
            String(RACE_WRITERS) + " writers on threads of their own", String(e),
        )
    ref answers = writers.answers[]
    var created = List[Int]()
    var conflicted = List[Int]()
    for tid in range(RACE_WRITERS):
        var code = answers.codes[tid]
        if code == _OTHER:
            var b = UInt8(0) if streamed else STORE_ERR_PRECONDITION
            raise Violation(
                case_id, call, key, String("success or ") + refusal_text(STORE_ERR_ALREADY_EXISTS, b),
                answers.texts[tid],
            )
        if code == _CREATED:
            created.append(tid)
        elif code == _CONFLICT:
            conflicted.append(tid)
    if len(created) > want or len(created) + len(conflicted) < want:
        raise Violation(
            case_id, call, key,
            String(want) + " of " + String(RACE_WRITERS) + " writers created",
            String(len(created)) + " created, " + String(len(conflicted)) + " answered CONFLICT",
        )
    var candidates = created.copy() if len(created) > 0 else conflicted.copy()
    var what = (
        String(" bytes of a writer that created the key") if len(created) > 0
        else String(" bytes of a writer answered CONFLICT")
    )
    var got = read_window(case_id, store, key, None)
    for i in range(len(candidates)):
        if same_bytes(writers.bodies[candidates[i]], got.bytes):
            holds(case_id, store, key, got.bytes)
            return
    raise Violation(
        case_id, String("get_stream"), key, String(RACE_BYTES) + what,
        bytes_got(writers.bodies[candidates[0]], got.bytes),
    )


def create_race[S: RefinedStore](store: S, p: String, identical: IdenticalPut) raises Violation:
    """Concurrent writers of one key (module header)."""
    var different = List[List[UInt8]]()
    var streamed = List[List[UInt8]]()
    var same = List[List[UInt8]]()
    for w in range(RACE_WRITERS):
        different.append(body(w + 1, RACE_BYTES))
        streamed.append(body(w + 11, RACE_BYTES))
        same.append(body(9, RACE_BYTES))
    race(store, p + "different", different^, False, 1)
    race(store, p + "streamed", streamed^, True, 1)
    race(store, p + "same", same^, False, RACE_WRITERS if identical.accepts() else 1)
