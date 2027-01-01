- **The engine library is ABI 2.0.** `komira.abi_version()` is `2000` or more, and the package loads a
  libkomira of major 2 only: a library of another major is refused with `LibraryLoadError` naming its
  version. Every call the package binds is required of a library of major 2, and the library has no SQL
  call (`komira_sql_stream`, the `komira_register_*` calls and `komira_add_sql_binding` are gone), so a
  frame's plan always runs under a run handle. A refusal that names the binding of a `komira.files`
  source now starts `bind_source name=<name>:`, where it started `add_sql_binding name=<name>:`.
