# Prints what its build setting built: the runtime with its model, then the
# request entry. Each program of tests/app_entry/BUCK is this file built with
# one setting, and its expected_stdout holds the two lines. It also compiles
# serve and run for that setting (`--serve`, `--run`), so the build of each
# program generates the place's runtime and request entry; the build's run
# passes neither flag and starts nothing.
from std.sys import argv

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher

from app_entry import Program, built_choice, run, serve


struct Hello(RequestDispatcher, Movable, Deinitable):
    """Answers every request with 200 "hello"."""

    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        _ = req^
        return HttpResponse.ok(String("hello"))


struct ShowModel(Program):
    """Prints the model of the runtime it is handed."""

    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        _ = rt
        print("ran on model", Int(RT.RUNTIME_MODEL))


def main() raises:
    var choice = built_choice()
    print("runtime=" + choice.runtime + " model=" + String(Int(choice.runtime_model)))
    print("entry=" + choice.entry)
    var args = argv()
    if len(args) > 1 and String(args[1]) == "--serve":
        serve(Hello())
    if len(args) > 1 and String(args[1]) == "--run":
        run(ShowModel())
