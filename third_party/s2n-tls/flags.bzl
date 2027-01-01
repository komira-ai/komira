"""The flags libs2n is compiled with, for every compile that must see s2n-tls as libs2n does.

BUCK's :s2n, :s2n_native and :private_headers compile with them. So does
//src/http_core:komira_http_core_peer_chain_native, which reads a field of
struct s2n_connection: the feature defines change that struct's layout.
"""

load("@komira//tools/build/platforms:table.bzl", "static_setting_name")
load(":features.bzl", "S2N_FEATURES")
load(":features_macos.bzl", "S2N_FEATURES_MACOS")
load(":features_musl.bzl", "S2N_FEATURES_MUSL")

# CMake's flags for the library target in a Release build (its warning
# flags aside), and one -D per passing feature probe (S2N_STACKTRACE follows
# S2N_EXECINFO_AVAILABLE).
S2N_C_FLAGS = [
    "-std=gnu99",
    "-O3",
    "-fvisibility=hidden",
    "-Wa,--noexecstack",
    "-w",
]

_FEATURE_DEFINES = {
    os: ["-D" + f for f in features] + (["-DS2N_STACKTRACE"] if "S2N_EXECINFO_AVAILABLE" in features else [])
    for os, features in [("linux", S2N_FEATURES), ("linux_static", S2N_FEATURES_MUSL), ("macos", S2N_FEATURES_MACOS)]
}

S2N_DEFINES = [
    "-DNDEBUG",
    "-DS2N_EXPORTS",
    "-D_POSIX_C_SOURCE=200809L",
    "-D_FORTIFY_SOURCE=2",
] + select({
    "DEFAULT": _FEATURE_DEFINES["linux"],
    # The closure of a static program: compiled for musl (tools/build/mojo/static.bzl).
    "komira//tools/build/toolchains:" + static_setting_name("linux-x86_64"): _FEATURE_DEFINES["linux_static"],
    "prelude//os/constraints:macos": _FEATURE_DEFINES["macos"],
})
