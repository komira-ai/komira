- **ORC files.** `komira.read_orc(path, columns=None, *, session=None)` makes a lazy frame of one local
  ORC file, as pandas' `read_orc` reads it: its columns and their types are read from the footer now,
  and `columns=` keeps the named columns in the
  file's order, not the list's. `dtype_backend` and `filesystem` raise `UnsupportedOperation`. A
  missing file and a file that is not ORC raise `KomiraError`, and a timestamp, decimal, binary or nested
  column, a Hive ACID file and a glob raise `UnsupportedOperation`, each with the engine's message
  naming the file. It needs libkomira ABI 1.16.
