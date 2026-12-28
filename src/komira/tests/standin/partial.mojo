"""A stand-in libkomira that reports ABI version 1.11 and lacks every call but
komira_abi_version and komira_ctx_new. komira's test_library expects
LIBRARY_VERSION_UNSUPPORTED naming komira_ctx_new_with_options, the first call
missing in the order komira checks them."""


@export
def komira_abi_version() abi("C") -> Int32:
    return 1011


@export
def komira_ctx_new() abi("C") -> Int:
    return 0
