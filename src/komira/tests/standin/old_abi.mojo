"""A stand-in libkomira that reports ABI version 1.18, of the major before the
one komira needs (2). komira's test_library expects LIBRARY_VERSION_UNSUPPORTED
naming 1.18."""


@export
def komira_abi_version() abi("C") -> Int32:
    return 1018
