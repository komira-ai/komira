# =============================================================================
# async_rt.work_stealing.global_queue — the runtime's global queue
# =============================================================================
# The queue of docs/design/work_stealing_runtime.md, "Queues and stealing",
# that every worker and every thread outside the runtime can push to: a spawn
# or a wake from outside a worker, and the overflow of a full local ring.
#
# It is tokio's inject queue (`runtime/scheduler/inject/shared.rs`): a list
# linked through the task cells (`_TaskList` in `task_cell.mojo`) under a
# mutex, with an atomic length that a worker reads without the lock. A push
# links the task's own cell, so it needs no storage and cannot fail. The
# queue has no storage limit. Its length is at most the number of tasks
# alive, since a task is in at most one queue; the runtime's spawn limit
# (`max_tasks`, step 4 of the design) bounds that number.
#
# Each thread holds its own `GlobalQueue` handle (`clone`), and every method
# reaches the shared list through the handle's `ArcPointer`. A `mut` method on
# the shared value itself would tell the compiler that no other thread touches
# it during the call, which is false for a value under a lock.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc

from atomic_alias import AtomicI64
from sync import SpinMutex

from async_rt.work_stealing.task_cell import (
    Notified,
    StealableTask,
    _TaskList,
)


struct _GlobalShared[T: StealableTask](Movable, Deinitable):
    var lock: SpinMutex
    # Touched only under `lock`.
    var list: _TaskList[Self.T]
    # The list's length, stored under `lock` and read without it.
    var len: OwnedPointer[AtomicI64]

    def __init__(out self):
        self.lock = SpinMutex()
        self.list = _TaskList[Self.T]()
        var raw = unsafe_alloc[AtomicI64](1)
        # SAFETY: `raw` is a fresh allocation of one AtomicI64 that only this
        # constructor holds; it is initialised once and handed to the
        # OwnedPointer, which frees it with the queue.
        raw[] = AtomicI64(Int64(0))
        self.len = OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct GlobalQueue[T: StealableTask](Movable, Deinitable):
    """A handle to the global queue: FIFO, shared by every thread of the
    runtime. `clone` makes another handle to the same queue; the queue, and
    any task still in it, is dropped with the last handle. `push` takes the
    queue's lock. `pop` reads the length first and takes the lock only when
    it is not 0, so a pop may miss a push that happens at the same time.
    `len` does not take the lock."""

    var _shared: ArcPointer[_GlobalShared[Self.T]]

    def __init__(out self):
        """A new, empty queue."""
        self._shared = ArcPointer[_GlobalShared[Self.T]](
            _GlobalShared[Self.T]()
        )

    def __init__(out self, *, var shared: ArcPointer[_GlobalShared[Self.T]]):
        self._shared = shared^

    def clone(self) -> Self:
        return Self(
            shared=ArcPointer[_GlobalShared[Self.T]](copy=self._shared)
        )

    def len(self) -> Int:
        """The tasks in the queue, read without the lock: a push or a pop on
        another thread may change it at once."""
        return Int(self._shared[].len[].load())

    def push(mut self, var task: Notified[Self.T]):
        """Put `task` at the back."""
        self._shared[].lock.lock()
        self._shared[].list.push_back(task^)
        self._store_len()
        self._shared[].lock.unlock()

    def pop(mut self) -> Optional[Notified[Self.T]]:
        """The task at the front; nothing when the queue is empty."""
        if self.len() == 0:
            return Optional[Notified[Self.T]]()
        self._shared[].lock.lock()
        var task = self._shared[].list.pop_front()
        self._store_len()
        self._shared[].lock.unlock()
        return task^

    def _push_list(mut self, mut batch: _TaskList[Self.T]):
        """Move every task of `batch` to the back, in order, under one lock.
        For the overflow of a local ring."""
        self._shared[].lock.lock()
        self._shared[].list.append(batch)
        self._store_len()
        self._shared[].lock.unlock()

    def _pop_list(mut self, max: Int) -> _TaskList[Self.T]:
        """Up to `max` tasks from the front, in order, under one lock. For a
        pull into a local ring."""
        var out = _TaskList[Self.T]()
        if self.len() == 0:
            return out^
        self._shared[].lock.lock()
        while out.len() < max:
            var task = self._shared[].list.pop_front()
            if not task:
                break
            out.push_back(task.take())
        self._store_len()
        self._shared[].lock.unlock()
        return out^

    def _store_len(mut self):
        """Publish the list's length. The caller holds the lock."""
        self._shared[].len[].store(Int64(self._shared[].list.len()))
