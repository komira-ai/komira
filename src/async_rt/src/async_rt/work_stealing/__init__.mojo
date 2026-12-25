# =============================================================================
# async_rt.work_stealing — pieces of the work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md builds the runtime in steps. This
# package holds what has landed:
#
#   task_state  the task state word and its transitions
#   task_cell   the task cell, its references (`TaskRef`, `Notified`) and the
#               `StealableTask` trait
#
# Import from the modules; there is no facade.
# =============================================================================
