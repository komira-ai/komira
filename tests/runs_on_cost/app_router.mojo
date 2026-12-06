# The request router both programs of this package serve: two routes, the
# same file for every place. The program built for one place and the program
# with every place compiled in both serve it.

from std.sys import argv

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from http_core.codec.types import HttpMethod, HttpRequest, HttpResponse
from http_server.routing.route import AppRouter, Route, RouteBlock
from http_server.serving.serverless_entry import parse_serve_port


struct HealthzRoute(Movable, Deinitable, Route):
    """GET /healthz -> 200 "ok"."""

    comptime METHOD = HttpMethod.get()
    comptime PATTERN = "/healthz"

    def __init__(out self):
        pass

    def handle[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        _ = req^
        return HttpResponse.ok(String("ok"))


struct HelloRoute(Movable, Deinitable, Route):
    """GET /hello/:name -> 200 "hello, <name>"."""

    comptime METHOD = HttpMethod.get()
    comptime PATTERN = "/hello/:name"

    def __init__(out self):
        pass

    def handle[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        var name = String("")
        var got = req.path_params.find(String("name"))
        if got:
            name = got.value()
        _ = req^
        return HttpResponse.ok(String("hello, ") + name)


comptime AppRouterType = AppRouter[HealthzRoute, HelloRoute]


def build_app_router() raises -> AppRouterType:
    return AppRouterType(
        RouteBlock[HealthzRoute, HelloRoute](HealthzRoute(), HelloRoute())
    )


def process_args() raises -> List[String]:
    """This process's command line, `args[0]` the program."""
    var args = List[String]()
    for a in argv():
        args.append(String(a))
    return args^


def cli_port(args: List[String]) -> UInt16:
    """The port both programs listen on: `--port <n>` in `args`, read as
    GcpServerlessEntry's `parse_serve_port` reads it (8080 when absent)."""
    return parse_serve_port(flag_in(args, String("--port")))


def flag_in(args: List[String], name: String) -> String:
    """The value after `name` in `args` (`args[0]` is the program), or "" when
    `name` is absent or is the last argument."""
    for i in range(1, len(args) - 1):
        if args[i] == name:
            return args[i + 1].copy()
    return String("")
