- **Arrow IPC files.** `komira.read_feather(path, columns=None, *, session=None)` and
  `komira.pl.scan_ipc(source, *, session=None)` make a lazy frame of one local Arrow IPC file (Feather
  v2, the File format; an uncompressed, lz4 or zstd body), its columns and their exact types read from
  the footer now. `columns=` keeps those columns in that order. An Arrow IPC stream, a Parquet file, a
  file with a column komira does not read (decimal, nested, duration, `utf8_view`, ...) and a missing file
  raise `KomiraError` with the engine's message naming the file. `komira.read_orc` raises
  `AttributeError` saying the engine does not run an ORC scan. They need libkomira ABI 1.13.
