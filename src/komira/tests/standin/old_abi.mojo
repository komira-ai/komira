"""A stand-in libkomira that reports ABI version 1.10, older than the 1.11
komira needs (komira_parquet_source). komira's test_library expects
LIBRARY_VERSION_UNSUPPORTED naming 1.10."""


@export
def komira_abi_version() abi("C") -> Int32:
    return 1010
