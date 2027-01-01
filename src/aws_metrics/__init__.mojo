# =============================================================================
# aws_metrics — read a workload's CloudWatch metrics as metrics_reader's
#   queries and pages.
# =============================================================================
#
#   get_metric_data.mojo  GetMetricData, pure: the request body
#                         (`build_get_metric_data_body`), the response parse
#                         (`parse_get_metric_data_response`), the error
#                         (`get_metric_data_error`), the ECS service ARN's
#                         dimensions and the accepted periods.
#   reader.mojo           `CloudWatchMetricsReader`, a reader for one namespace
#                         and a fixed set of dimensions with `MetricsReader`'s
#                         contract, signing and sending each call through
#                         aws_core on the reactor its caller passes.
#
# Hand-written, not generated: generating the CloudWatch client into this
# package is a follow-up (get_metric_data.mojo says which protocol the AWS
# generator chooses from the model, and what changes when it lands).
#
# It reads no environment and starts no runtime: the region, the endpoint, the
# credential source, the transport and the runtime are the caller's.
# =============================================================================

from aws_metrics.get_metric_data import (
    CLOUDWATCH_JSON_CONTENT_TYPE,
    CLOUDWATCH_MAX_DIMENSIONS,
    CLOUDWATCH_SIGNING_NAME,
    GET_METRIC_DATA_MAX_DATAPOINTS,
    GET_METRIC_DATA_TARGET,
    CloudWatchDimension,
    CloudWatchMetricStat,
    CloudWatchPage,
    CloudWatchResult,
    build_get_metric_data_body,
    cloudwatch_period_ok,
    ecs_service_dimensions,
    get_metric_data_error,
    parse_get_metric_data_response,
)
from aws_metrics.reader import (
    CLOUDWATCH_DEFAULT_MAX_PAGES,
    CloudWatchMetricsReader,
    cloudwatch_endpoint,
    cloudwatch_stat,
)
