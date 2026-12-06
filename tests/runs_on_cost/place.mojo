# Where the every-place program is, from what it reads at start: the two
# markers a place sets (AWS_LAMBDA_RUNTIME_API, K_SERVICE) and its --host
# flag. every_place.mojo reads them and serves the router the way this names.

comptime PLACE_LAMBDA = 0
"""AWS_LAMBDA_RUNTIME_API is set: the Lambda pump on AwsLambdaRuntime."""
comptime PLACE_CLOUD_RUN = 1
"""K_SERVICE is set: GcpServerlessEntry."""
comptime PLACE_OWNED_HOST = 2
"""Neither, and --host owned: a listener on PerCoreAsyncRuntime."""
comptime PLACE_SHARED_HOST = 3
"""Neither, and any other --host: a listener on BlockingRuntime."""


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
