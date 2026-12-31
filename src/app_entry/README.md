# app_entry

A program says in its build setting where it runs, and its `main` is the same
for every place: `serve(router)` for a request router, `run(program)` for
anything else. The setting picks the runtime and the request entry, and only
those are compiled into the program.

```text
from app_entry import serve

def main() raises:
    serve(build_app_router())
```

The setting is `runs_on` (and, on a machine, `host`) on the program's
`mojo_binary` or `mojo_test`, or `[build]` in a program's `mopm.toml`
(komira-ai/mopm, `docs/design/build-settings.md`):

| setting | runtime | request entry |
|---|---|---|
| `aws-lambda` | `AwsLambdaRuntime` | `AwsServerlessEntry`: polls the Lambda Runtime API |
| `cloud-run` | `GcpCloudRunRuntime` | `GcpServerlessEntry`: an HTTP listener |
| `machine`, `owned` | `PerCoreAsyncRuntime`, one pinned worker per core | `HttpServer`: an HTTP listener |
| `machine`, `shared` | `BlockingRuntime`, one thread, until the work-stealing runtime lands | `HttpServer`: an HTTP listener |

- `serve(router)` serves a `RequestDispatcher` forever. A listener binds
  0.0.0.0 at the program's `--port <n>` (or `--port=<n>`; 8080 when it is
  not given). On Lambda the router sees the API Gateway authorizer's context
  under the header prefix `x-app-authz-`. It prints one start line,
  `app_entry: runs-on=<place> [host=<host>] runtime=<type> entry=<type>`,
  before it serves.
- `run(program)` builds the setting's runtime and calls the `Program`'s
  `run[RT: Runtime](self, mut rt: RT)` with it once. A command-line tool, a
  batch job or a server with its own listeners is a `Program`.
- `built_choice()` is what the setting builds: `runs_on`, `host`,
  `runtime`, `runtime_model` (the runtime's `RUNTIME_MODEL`) and `entry`.
  It needs the setting like `serve` and `run`, so this example is a
  program's text, not one this README runs (its examples are built with no
  setting); tests/app_entry builds it once per setting value:

```text
from app_entry import built_choice

def main() raises:
    var choice = built_choice()
    # runs-on = "machine", host = "shared":
    #   choice.runs_on == "machine", choice.host == "shared",
    #   choice.runtime == "BlockingRuntime", choice.runtime_model == 2,
    #   choice.entry == "HttpServer"
    print(choice.start_line())
    # app_entry: runs-on=machine host=shared runtime=BlockingRuntime entry=HttpServer
```

A program that calls `serve`, `run` or `built_choice` with no setting does
not compile, and says so:
`serve() needs the build setting: set [build] runs-on in mopm.toml, or pass --runs-on`.
A value the build never writes is refused at compile time too.

```text
from app_entry import Program, run
from async_rt.runtime.runtime_trait import Runtime

struct Tool(Program):
    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        ...   # the program's own work, generic over RT

def main() raises:
    run(Tool())
```

## The start check

A program built for one place refuses to start in another: before `serve`
binds a port or polls an event, and before `run` builds its runtime, the
start check reads the markers the place itself sets, and only those.

| built for | refuses to start when |
|---|---|
| `aws-lambda` | `AWS_LAMBDA_RUNTIME_API` is not set |
| `cloud-run` | `CLOUD_RUN_JOB` is set (it is a Cloud Run job), or `K_SERVICE` is not set |
| `machine` | `AWS_LAMBDA_RUNTIME_API` or `K_SERVICE` is set |

A refused start prints why to standard error and exits with status 2; there
is no override. On Lambda, the value of `AWS_LAMBDA_RUNTIME_API` is also the
address the Runtime API client dials. The check reads through an
`EnvironmentSource`: `serve` and `run` read the process environment
(`ProcessEnvironment`), and a test hands `start_check` a
`FixedEnvironment`, which records every name read:

```mojo module
from app_entry import FixedEnvironment, start_check
from app_entry.places import PLACE_CLOUD_RUN, PLACE_MACHINE_SHARED


def main() raises:
    var env = FixedEnvironment()
    env.set("K_SERVICE", "orders")
    var on_cloud_run = start_check(PLACE_CLOUD_RUN, env)
    if on_cloud_run.refusal:
        raise Error("a Cloud Run service must start in Cloud Run")
    var on_a_machine = start_check(PLACE_MACHINE_SHARED, env)
    if not on_a_machine.refusal:
        raise Error("a machine program must not start in Cloud Run")
    print(on_a_machine.refusal.value())
```

## serve and run with the place as a value

`serve` and `run` are `serve_in` and `run_in` (`app_entry.entry`) with the
place the setting picks and the process environment. The two take the place
(one of `app_entry.places`), the environment and, for `serve_in`, the command
line as values, so they need no setting, and they return the exit status:
2 for a refused start, before the runtime is built or the start line is
printed; 0 when the program or the entry ends. `serve` and `run` end the
process with a status that is not 0.

```mojo module
from app_entry import FixedEnvironment, Program
from app_entry.entry import run_in, serve_in
from app_entry.places import AwsLambdaPlace, SharedMachinePlace
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher


struct Tool(Program):
    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        print("ran on model", Int(RT.RUNTIME_MODEL), "with", rt.worker_count(), "worker")


struct Hello(RequestDispatcher, Movable, Deinitable):
    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        _ = req^
        return HttpResponse.ok(String("hello"))


def main() raises:
    # No place marker: a machine program starts, on one BlockingRuntime thread.
    var here = FixedEnvironment()
    if run_in(SharedMachinePlace(), Tool(), here) != 0:
        raise Error("a machine program must start on a machine")
    # A Lambda program with no AWS_LAMBDA_RUNTIME_API is refused: status 2,
    # the reason on standard error, and the entry is never served.
    var not_lambda = FixedEnvironment()
    if serve_in(AwsLambdaPlace(), Hello(), not_lambda, [String("app")]) != 2:
        raise Error("a Lambda program must not start outside Lambda")
```

Only an entry reads the build setting. Every other library stays generic
over `[RT: Runtime]`, and its `.mojoc` is the same for every place.
