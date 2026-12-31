// The C half of the `snappy` fixture: a round trip through snappy's C API
// (komira_snappy_*, //third_party/snappy:snappy), called from snappy.mojo.
// Returns 0, or the number of the step that failed.

#include <stddef.h>
#include <string.h>

#include <snappy-c.h>

// A static program's C is compiled for musl (tools/build/mojo/static.bzl).
// glibc's headers define __GLIBC__ (any libc header includes features.h);
// musl's define no such name, so this file compiles only against musl.
#if defined(__GLIBC__)
#error "compiled against glibc's headers: the C of a static program's closure must be compiled for musl"
#endif

int komira_static_snappy_roundtrip(void) {
    static const char text[] = "static static static static static static static static";
    char packed[128];
    char unpacked[sizeof(text)];
    size_t packed_len = sizeof(packed);
    size_t unpacked_len = sizeof(unpacked);
    if (snappy_max_compressed_length(sizeof(text)) > sizeof(packed)) return 1;
    if (snappy_compress(text, sizeof(text), packed, &packed_len) != SNAPPY_OK) return 2;
    if (packed_len >= sizeof(text)) return 3;
    if (snappy_uncompress(packed, packed_len, unpacked, &unpacked_len) != SNAPPY_OK) return 4;
    if (unpacked_len != sizeof(text) || memcmp(unpacked, text, sizeof(text)) != 0) return 5;
    return 0;
}
