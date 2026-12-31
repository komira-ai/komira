- **gzip, bzip2 and xz need no library on the host.** zlib, bzip2 and liblzma are now linked into
  libkomira, as zstd and lz4 already were, so no codec needs a libz, libbz2 or liblzma on the host,
  and no query raises `compression: cannot load <library>`.
