# Refused: a program that calls serve is built with no build setting.
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher

from app_entry import serve


struct Hello(RequestDispatcher, Movable, Deinitable):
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


def main() raises:
    serve(Hello())
