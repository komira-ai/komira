# =============================================================================
# komira-sql -- the SQL shell's program: it forwards to sql_shell.run_cli
# =============================================================================
#
# The SIGINT latch is taken first, so that from here on a Ctrl-C is counted
# and never ends the program unasked (sql_shell/cli.mojo says what it does).
from std.sys import argv, exit

from sql_shell import ShellStreams, SigintLatch, run_cli


def main():
    var latch = SigintLatch()
    var given = argv()
    var args = List[String]()
    for i in range(1, len(given)):
        args.append(String(given[i]))
    var streams = ShellStreams.process()
    exit(run_cli(args, streams, latch))
