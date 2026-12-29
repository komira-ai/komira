# =============================================================================
# async_rt.work_stealing.task_slots — the runtime's table of live tasks
# =============================================================================
# A waiter field of the registration table (shared_reactor.mojo) names a
# parked task with a token, not a typed reference: the table is shared by
# every task of the runtime and knows no body type. This table maps a token
# to the task. It has one slot per task the runtime may hold alive
# (`max_tasks`), made at start:
#
#   token   (generation << 32) | (slot + 1); 0 names no task
#
# `spawn` takes a slot and keeps a reference to the task in it; the task's
# completion frees the slot and moves its generation on. A token whose
# generation is not the slot's names a task that has completed: it finds
# nothing, so a waiter field left naming a finished task wakes nothing. That
# is why a completing task does not visit the waiter fields it filled.
#
# The slot's reference is one of the task's references in the design's
# sense ("Tasks and the task state word"): a parked task with no join handle
# is held by its slot alone.
#
# The table's lock is held only to read or change a slot. A reference taken
# out of a slot is dropped, or woken, after the lock is released: dropping
# the last reference to a task drops its body, which may free a
# registration and take the reactor's free-entry lock.
#
# `_TaskSlots` is a handle: the table itself is behind an `ArcPointer`, as
# `GlobalQueue`'s is, and every method reaches it through that pointer. A
# method that changed the lists through its own `mut self` would let the
# compiler treat them as memory no other thread touches during the call,
# and move a change of them across the lock.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer

from containers.slab import Slab
from sync import SpinMutex

from async_rt.work_stealing.task_cell import (
    StealableTask,
    TaskRef,
)


comptime _SLOT_MASK: UInt64 = 0xFFFF_FFFF


def _token(slot: Int, generation: UInt32) -> UInt64:
    return (UInt64(generation) << 32) | UInt64(slot + 1)


struct _SlotTable[T: StealableTask](Movable, Deinitable):
    """One slot per task the runtime may hold alive. Every size is fixed
    when it is made."""

    var lock: SpinMutex
    # Touched only under `lock`.
    var tasks: Slab[Optional[TaskRef[Self.T]]]
    var generations: List[UInt32]
    var free: List[Int]

    def __init__(out self, slots: Int):
        self.lock = SpinMutex()
        self.tasks = Slab[Optional[TaskRef[Self.T]]].with_capacity(slots)
        self.generations = List[UInt32](length=slots, fill=UInt32(0))
        self.free = List[Int](capacity=slots)
        for i in range(slots):
            self.tasks.append(Optional[TaskRef[Self.T]]())
            self.free.append(slots - 1 - i)



struct _TaskSlots[T: StealableTask](Movable, Deinitable):
    """A handle to the runtime's slot table (`_SlotTable`), shared by every
    thread of the runtime through the `_Shared` state that holds it."""

    var _table: ArcPointer[_SlotTable[Self.T]]

    def __init__(out self, slots: Int):
        self._table = ArcPointer[_SlotTable[Self.T]](
            _SlotTable[Self.T](slots)
        )

    def claim(mut self, var task: TaskRef[Self.T]) -> UInt64:
        """Keep `task` in a free slot and return its token. The runtime
        claims a slot only after it has counted the task alive, and frees
        one before it counts a task gone, so a slot is always free here."""
        self._table[].lock.lock()
        var slot = self._table[].free.pop()
        self._table[].tasks[slot] = Optional[TaskRef[Self.T]](task^)
        var token = _token(slot, self._table[].generations[slot])
        self._table[].lock.unlock()
        return token

    def release(mut self, token: UInt64):
        """Free the slot of `token` and move its generation on. A token that
        is 0 or no longer the slot's does nothing."""
        var dropped = Optional[TaskRef[Self.T]]()
        self._table[].lock.lock()
        var slot = self._live_slot(token)
        if slot >= 0:
            swap(dropped, self._table[].tasks[slot])
            self._table[].generations[slot] += 1
            self._table[].free.append(slot)
        self._table[].lock.unlock()
        _ = dropped^

    def task(mut self, token: UInt64) -> Optional[TaskRef[Self.T]]:
        """A reference to the task `token` names; nothing when it has
        completed."""
        var found = Optional[TaskRef[Self.T]]()
        self._table[].lock.lock()
        var slot = self._live_slot(token)
        if slot >= 0 and self._table[].tasks[slot]:
            found = Optional[TaskRef[Self.T]](
                self._table[].tasks[slot].value().clone()
            )
        self._table[].lock.unlock()
        return found^

    def retire_all(mut self):
        """Free every slot, for a runtime that has stopped: its tasks are
        then held only by their join handles. Every token in use stops
        naming its task."""
        var dropped = Slab[TaskRef[Self.T]].with_capacity(
            len(self._table[].tasks)
        )
        self._table[].lock.lock()
        for slot in range(len(self._table[].tasks)):
            if self._table[].tasks[slot]:
                var held = Optional[TaskRef[Self.T]]()
                swap(held, self._table[].tasks[slot])
                dropped.append(held.take())
                self._table[].generations[slot] += 1
                self._table[].free.append(slot)
        self._table[].lock.unlock()
        _ = dropped^

    def _live_slot(self, token: UInt64) -> Int:
        """The slot `token` names if its generation is the slot's; else -1.
        The caller holds the lock."""
        var slot = Int(token & _SLOT_MASK) - 1
        if slot < 0 or slot >= len(self._table[].generations):
            return -1
        if UInt32(token >> 32) != self._table[].generations[slot]:
            return -1
        return slot
