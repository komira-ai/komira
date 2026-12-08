# Where the every-place program is, from what it reads at start: the two
# markers a place sets (AWS_LAMBDA_RUNTIME_API, K_SERVICE) and its --host and
# --port flags. every_place.mojo's `main` reads the markers and the command
# line and hands them to `run_every_place` with the servers it serves on;
# test_runs_on_cost.mojo hands it a server that records the call instead.

from app_router import cli_port, flag_in


comptime PLACE_LAMBDA = 0
"""AWS_LAMBDA_RUNTIME_API is set: the Lambda pump on AwsLambdaRuntime."""
comptime PLACE_CLOUD_RUN = 1
"""K_SERVICE is set: GcpServerlessEntry."""
comptime PLACE_OWNED_HOST = 2
"""Neither, and --host owned: a listener on PerCoreAsyncRuntime."""
comptime PLACE_SHARED_HOST = 3
"""Neither, and any other --host: a listener on BlockingRuntime."""


trait PlaceServer:
    """How the every-place program serves the router in each place."""

    def serve_on_lambda(mut self, api_address: String) raises:
        """Serve Lambda invocations from the Runtime API at `api_address`."""
        ...

    def serve_on_cloud_run(mut self, port: UInt16) raises:
        """Serve with GcpServerlessEntry on `port`."""
        ...

    def serve_on_owned_host(mut self, port: UInt16) raises:
        """Serve a listener on `port` with one worker per core."""
        ...

    def serve_on_shared_host(mut self, port: UInt16) raises:
        """Serve a listener on `port` on this thread alone."""
        ...


def place_of(lambda_api: String, k_service: String, host: String) -> Int:
    """The place the three values name. A Lambda marker wins over a Cloud Run
    one, and either wins over the flag."""
    if lambda_api.byte_length() > 0:
        return PLACE_LAMBDA
    if k_service.byte_length() > 0:
        return PLACE_CLOUD_RUN
    if host == "owned":
        return PLACE_OWNED_HOST
    return PLACE_SHARED_HOST


def run_every_place[
    S: PlaceServer
](
    args: List[String], lambda_api: String, k_service: String, mut server: S
) raises:
    """The every-place program's command line: `args` (`args[0]` the program,
    then `[--port <n>] [--host shared|owned]`) and the two markers' values
    (empty when unset) choose the place, and `server` serves there."""
    var place = place_of(lambda_api, k_service, flag_in(args, String("--host")))
    if place == PLACE_LAMBDA:
        server.serve_on_lambda(lambda_api)
        return
    var port = cli_port(args)
    if place == PLACE_CLOUD_RUN:
        server.serve_on_cloud_run(port)
    elif place == PLACE_OWNED_HOST:
        server.serve_on_owned_host(port)
    else:
        server.serve_on_shared_host(port)
