# The request router both programs of this package serve: two routes, the
# same file for every place. A program built for one place and a program
# with every place compiled in differ only in their `main`.

from std.sys import argv

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from http_core.codec.types import HttpMethod, HttpRequest, HttpResponse
from http_server.routing.route import AppRouter, Route, RouteBlock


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


def flag_value(name: String) raises -> String:
    """The value after `name` on the command line, or "" when it is absent."""
    var args = argv()
    for i in range(1, len(args) - 1):
        if String(args[i]) == name:
            return String(args[i + 1])
    return String("")
