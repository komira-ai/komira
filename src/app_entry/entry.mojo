# =============================================================================
# entry.mojo — what a program calls: serve(router), run(program), Program.
# =============================================================================
# A program's `main` is the same for every place; the build setting picks the
# runtime and the request entry (setting.mojo, places.mojo):
#
#   def main() raises:
#       serve(build_app_router())       # a request router
#
#   def main() raises:
#       run(MyProgram())                # anything else: MyProgram.run(rt)
#
# Both refuse to compile with no build setting, with the message of their
# `comptime assert`. Both run the start check (start_check.mojo) against the
# process environment before anything starts, and exit with status 2 when the
# program is not in the place it was built for.
#
# `serve_in` and `run_in` are the bodies, with the place, the environment and
# (for `serve_in`) the command line as values, so a test drives them with a
# fixed environment. They return the exit status (2 for a refused start, 0
# when the entry or the program ends); only `serve` and `run` end the process
# with it.
# =============================================================================

from std.sys import argv, exit
from std.sys.defines import get_defined_string

from async_rt.runtime.runtime_trait import Runtime
from http_server.dispatch import RequestDispatcher
from http_server.serving.serverless_entry import parse_serve_port

from .environment import EnvironmentSource, ProcessEnvironment
from .places import PlaceEntry
from .setting import PlaceAction, choice_of, with_built_place
from .start_check import REFUSED_EXIT_STATUS, start_or_refuse


trait Program(Movable, Deinitable):
    """A program that is not a request router: a command-line tool, a batch
    job, a server with its own listeners. `run` builds the runtime the build
    setting names and calls `run` with it once."""

    def run[RT: Runtime](self, mut rt: RT) raises:
        """The program's work, generic over the runtime it is given."""
        ...


def process_args() -> List[String]:
    """This process's command line, `args[0]` the program."""
    var args = List[String]()
    for a in argv():
        args.append(String(a))
    return args^


def port_flag(args: List[String]) -> UInt16:
    """The port a listener serves on: the program's `--port <n>` or
    `--port=<n>` in `args` (`args[0]` is the program; the first one given
    counts), read as http_server's `parse_serve_port` reads it: 8080 when it
    is absent, empty, not a number or out of range."""
    for i in range(1, len(args)):
        if args[i] == "--port":
            if i + 1 < len(args):
                return parse_serve_port(args[i + 1])
            return parse_serve_port(String(""))
        if args[i].startswith("--port="):
            return parse_serve_port(String(args[i][byte=7:]))
    return parse_serve_port(String(""))


def serve_in[
    P: PlaceEntry, R: RequestDispatcher, E: EnvironmentSource
](var place: P, var router: R, mut env: E, args: List[String]) raises -> Int:
    """`serve`'s body for the place `place`: the start check in `env`, the
    start line, then `place`'s request entry on `router`, with the port of
    `args`. Returns 2 for a refused start, before the start line; 0 when the
    entry ends."""
    var lambda_runtime_api = start_or_refuse(P.PLACE, env)
    if not lambda_runtime_api:
        return REFUSED_EXIT_STATUS
    print(choice_of[P]().start_line(), flush=True)
    place.serve(router^, lambda_runtime_api.value(), port_flag(args))
    return 0


def run_in[
    P: PlaceEntry, G: Program, E: EnvironmentSource
](var place: P, var program: G, mut env: E) raises -> Int:
    """`run`'s body for the place `place`: the start check in `env`, then
    `program.run` with the runtime `place` builds. Returns 2 for a refused
    start, before the runtime is built; 0 when the program returns."""
    if not start_or_refuse(P.PLACE, env):
        return REFUSED_EXIT_STATUS
    var rt = place.new_runtime()
    program.run(rt)
    return 0


struct _Serve[R: RequestDispatcher](PlaceAction, Movable):
    var router: Optional[Self.R]

    def __init__(out self, var router: Self.R):
        self.router = Optional(router^)

    def act[P: PlaceEntry](mut self, var place: P) raises:
        var env = ProcessEnvironment()
        var status = serve_in(place^, self.router.take(), env, process_args())
        if status != 0:
            exit(status)


struct _Run[G: Program](PlaceAction, Movable):
    var program: Optional[Self.G]

    def __init__(out self, var program: Self.G):
        self.program = Optional(program^)

    def act[P: PlaceEntry](mut self, var place: P) raises:
        var env = ProcessEnvironment()
        var status = run_in(place^, self.program.take(), env)
        if status != 0:
            exit(status)


def serve[R: RequestDispatcher](var router: R) raises:
    """Serve `router` where the program's build setting says it runs, with
    that place's runtime and request entry, forever. Refuses to compile
    with no build setting. Exits with status 2 when the program is not in
    that place; raises when the entry ends."""
    comptime assert get_defined_string["MOPM_RUNS_ON", ""]() != "", "serve() needs the build setting: set [build] runs-on in mopm.toml, or pass --runs-on"
    var action = _Serve[R](router^)
    with_built_place(action)


def run[G: Program](var program: G) raises:
    """Build the runtime the program's build setting names and call
    `program.run` with it. Refuses to compile with no build setting. Exits
    with status 2 when the program is not in that place."""
    comptime assert get_defined_string["MOPM_RUNS_ON", ""]() != "", "run() needs the build setting: set [build] runs-on in mopm.toml, or pass --runs-on"
    var action = _Run[G](program^)
    with_built_place(action)
