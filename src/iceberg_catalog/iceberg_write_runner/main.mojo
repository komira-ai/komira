# =============================================================================
# iceberg_write_runner -- the program behind the `:iceberg_write_komira` build
#   action. Everything is `run_iceberg_write_runner`
#   (iceberg_readback_tables.mojo, whose header describes the flag, the tables
#   and the files); this file only hands it the arguments.
# =============================================================================

from std.sys import argv

from iceberg_catalog.iceberg_readback_tables import run_iceberg_write_runner


def main() raises:
    var all = argv()
    var args = List[String]()
    for i in range(1, len(all)):
        args.append(String(all[i]))
    run_iceberg_write_runner(args)
