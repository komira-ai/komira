"""A shared library that is not libkomira: it has no komira_abi_version.
komira's test_library opens it and expects LIBRARY_VERSION_UNSUPPORTED."""


@export
def standin_marker() abi("C") -> Int32:
    return 1
