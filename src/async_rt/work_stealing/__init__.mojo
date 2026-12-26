# =============================================================================
# async_rt.work_stealing — pieces of the work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md builds the runtime in steps. This
# package holds what has landed:
#
#   global_queue  the global queue: a list linked through the task cells,
#                 under a lock, with an atomic length
#   idle          parking and waking the workers: the searching and unparked
#                 counts, the parked list, a wait word per worker
#   local_queue   a worker's LIFO slot and its local ring, and the `Stealer`
#                 other workers steal half of the ring with
#   metrics       the runtime's counters and their snapshot
#                 (`WorkStealingMetrics`)
#   runtime       `WorkStealingRuntime`: start, spawn (`TaskLimitError`),
#                 join, shutdown, and the `Runtime` conformance
#   task_state  the task state word and its transitions
#   worker      the worker loop and the worker threads
#   task_cell   the task cell, its references (`TaskRef`, `Notified`) and the
#               `StealableTask` trait
#
# Import from the modules; there is no facade.
# =============================================================================
