# =============================================================================
# async_rt.work_stealing — pieces of the work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md builds the runtime in steps. This
# package holds what has landed:
#
#   blocking_pool the blocking pool: its fixed threads, its bounded queue
#                 (`BlockingQueueFullError`), `BlockingPool.spawn_blocking`
#                 and the `BlockingCall` a job's result comes through
#   global_queue  the global queue: a list linked through the task cells,
#                 under a lock, with an atomic length
#   handler_task  `HandlerTask`: a `SuspendableHandler` run as a stealable
#                 task, and `TaskReactor`, the `ReactorHandle` it hands the
#                 handler
#   idle          parking and waking the workers: the searching and unparked
#                 counts, the parked list, a wait word per worker
#   local_queue   a worker's LIFO slot and its local ring, and the `Stealer`
#                 other workers steal half of the ring with
#   metrics       the runtime's counters and their snapshot
#                 (`WorkStealingMetrics`)
#   runtime       `WorkStealingRuntime`: start, spawn (`TaskLimitError`),
#                 join, cancel, shutdown, and the `Runtime` conformance
#   shared_reactor the shared reactor: one epoll set (kqueue), the
#                 registration table (`Registration`,
#                 `RegistrationLimitError`, the completion entries), the
#                 timer wheel and the driver
#   step_io       what a worker hands to each step: the cooperative budget
#                 and the task's waiter token
#   task_slots    the live tasks by waiter token
#   task_state  the task state word and its transitions
#   timers      timers on the shared reactor's timer wheel (`Timer`) and the
#               driver's turn
#   waits       what the waits on a completion entry share: the signal, the
#               posted list, `WaitPoll`, the waiter queue
#               (`WaiterLimitError`)
#   worker      the worker loop, its turns at the driver, and the worker
#               threads
#   task_cell   the task cell, its references (`TaskRef`, `Notified`) and the
#               `StealableTask` trait
#   task_channel an mpsc channel whose receiver is a task (`task_channel`,
#               `TaskSender`, `TaskReceiver`)
#   task_join   `TaskJoin`: the join a task waits on
#   task_mutex  `TaskMutex`: a mutex that tasks wait on
#   task_notify `TaskNotify`: a notify that tasks wait on
#
# Import from the modules; there is no facade.
# =============================================================================
