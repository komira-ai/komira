"""komira_error: the one error type every Mojo komira package raises.

`KomiraError` says where a query failed (its `Stage`), with the library's code,
step and status when it came through the C interface, and the message.
`stage_of` is the one table from the library's step and code to a stage.
"""

from .error import (
    ARGUMENT_INVALID,
    COLUMN_NOT_FOUND,
    CONTEXT_NOT_CREATED,
    CPU_UNSUPPORTED,
    EXPRESSION_UNSUPPORTED,
    KomiraError,
    LIBRARY_NOT_LOADED,
    LIBRARY_VERSION_UNSUPPORTED,
    NAME_DUPLICATED,
    RESULT_NOT_READ,
    Stage,
    stage_of,
)
