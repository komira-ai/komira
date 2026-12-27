# =============================================================================
# start_check.mojo — a program built for one place refuses to start in another.
# =============================================================================
# Before `serve` binds a port or polls an event, and before `run` builds its
# runtime, the start check reads the markers the place itself sets, and only
# those (they are markers of where a program runs, not configuration):
#
#   built for             refuses to start when
#   aws-lambda            AWS_LAMBDA_RUNTIME_API is not set
#   cloud-run             CLOUD_RUN_JOB is set (read first: a job may carry
#                         K_SERVICE-shaped variables too)
#   cloud-run             K_SERVICE is not set
#   machine (either host) AWS_LAMBDA_RUNTIME_API is set, or K_SERVICE is set
#
# A refused start prints the message to standard error, and `serve` and `run`
# end the process with status 2. There is no override. A set marker with an empty value reads as unset.
# On Lambda the check's read of AWS_LAMBDA_RUNTIME_API is also the address the
# Runtime API client dials, so the variable is read once.
# =============================================================================

from std.io import FileDescriptor

from .environment import EnvironmentSource
from .places import PLACE_AWS_LAMBDA, PLACE_CLOUD_RUN


comptime AWS_LAMBDA_RUNTIME_API: StaticString = "AWS_LAMBDA_RUNTIME_API"
"""Set by AWS Lambda: the Runtime API's address."""
comptime K_SERVICE: StaticString = "K_SERVICE"
"""Set by Cloud Run for a service."""
comptime CLOUD_RUN_JOB: StaticString = "CLOUD_RUN_JOB"
"""Set by Cloud Run for a job."""

comptime REFUSED_EXIT_STATUS = 2
"""The exit status of a refused start."""

comptime NOT_IN_LAMBDA = 'this program was built for AWS Lambda (runs-on = "aws-lambda"), and AWS_LAMBDA_RUNTIME_API is not set: it is not running in Lambda. Build it for this place with mopm build --runs-on <place>.'
comptime CLOUD_RUN_AS_JOB = 'this program was built for a Cloud Run service (runs-on = "cloud-run"), and CLOUD_RUN_JOB is set: it is running as a Cloud Run job. A job is not a request router; see open question 2.'
comptime NOT_IN_CLOUD_RUN = 'this program was built for Cloud Run (runs-on = "cloud-run"), and K_SERVICE is not set: it is not running as a Cloud Run service. Build it for this place with mopm build --runs-on <place>.'
comptime MACHINE_IN_LAMBDA = 'this program was built for a machine (runs-on = "machine"), and AWS_LAMBDA_RUNTIME_API is set: it is running in AWS Lambda. Build it with mopm build --runs-on aws-lambda.'
comptime MACHINE_IN_CLOUD_RUN = 'this program was built for a machine (runs-on = "machine"), and K_SERVICE is set: it is running as a Cloud Run service. Build it with mopm build --runs-on cloud-run.'


@fieldwise_init
struct StartCheck(Copyable, Movable):
    """The start check's answer."""

    var refusal: Optional[String]
    """Why the program must not start here, or None when it may."""
    var lambda_runtime_api: String
    """The Runtime API's address on Lambda (the check's read of
    AWS_LAMBDA_RUNTIME_API); "" elsewhere."""


def _set(value: String) -> Bool:
    return value.byte_length() > 0


def _refused(message: StaticString) -> StartCheck:
    return StartCheck(Optional(String(message)), String(""))


def start_check[
    E: EnvironmentSource
](place: UInt8, mut env: E) -> StartCheck:
    """Whether a program built for `place` (a `PLACE_*` code) may start in
    the environment `env`, which it reads only for the markers of the table
    above. Every code other than Lambda's and Cloud Run's is a machine."""
    if place == PLACE_AWS_LAMBDA:
        var api = env.get(AWS_LAMBDA_RUNTIME_API)
        if not _set(api):
            return _refused(NOT_IN_LAMBDA)
        return StartCheck(None, api^)
    if place == PLACE_CLOUD_RUN:
        if _set(env.get(CLOUD_RUN_JOB)):
            return _refused(CLOUD_RUN_AS_JOB)
        if not _set(env.get(K_SERVICE)):
            return _refused(NOT_IN_CLOUD_RUN)
        return StartCheck(None, String(""))
    if _set(env.get(AWS_LAMBDA_RUNTIME_API)):
        return _refused(MACHINE_IN_LAMBDA)
    if _set(env.get(K_SERVICE)):
        return _refused(MACHINE_IN_CLOUD_RUN)
    return StartCheck(None, String(""))


def start_or_refuse[
    E: EnvironmentSource
](place: UInt8, mut env: E) -> Optional[String]:
    """Run the start check for `place` in `env`. A refused start prints its
    message to standard error and returns None; a start that passes returns
    the Runtime API's address (Lambda) or ""."""
    var check = start_check(place, env)
    if check.refusal:
        print(check.refusal.value(), file=FileDescriptor(2))
        return None
    return check.lambda_runtime_api.copy()
