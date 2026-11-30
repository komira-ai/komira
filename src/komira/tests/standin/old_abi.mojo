"""A stand-in libkomira that reports ABI version 1.9, older than the 1.10
komira needs (komira_add_sql_binding). komira's test_library expects
LIBRARY_VERSION_UNSUPPORTED naming 1.9."""


@export
def komira_abi_version() abi("C") -> Int32:
    return 1009
