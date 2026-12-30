# =============================================================================
# gcp_monitoring — read a project's Cloud Monitoring metrics as
#   metrics_reader's queries and pages.
# =============================================================================
#
#   time_series_list.mojo  the adapter over the generated
#                          `MetricServiceClient.list_time_series`
#                          (gcp_monitoring_client), pure: the request
#                          it builds and refuses (`list_time_series_request`,
#                          `time_series_list_name`), the filter
#                          (`monitoring_filter`, values quoted, label keys
#                          refused unless plain identifiers), and the page it
#                          reads from the response (`time_series_list_page`,
#                          `parse_time_series_list_response`).
#   reader.mojo            `CloudMonitoringMetricsReader`, a reader for one
#                          project with `MetricsReader`'s contract, sending
#                          each GET through the generated client, on the
#                          reactor its caller passes, with a bearer token
#                          from a gcp_core token source.
#
# It reads no environment and starts no runtime: the project, the host, the
# connector, the token source and the runtime are the caller's.
# =============================================================================

from gcp_monitoring.time_series_list import (
    LIST_TIME_SERIES_MAX_PAGE_SIZE,
    MONITORING_DEFAULT_HOST,
    MONITORING_MIN_ALIGNMENT_S,
    RESOURCE_LABEL_PREFIX,
    MonitoringSeries,
    TimeSeriesListPage,
    TimeSeriesListRequest,
    filter_label_selector,
    group_by_field,
    label_key_refusal,
    list_time_series_request,
    monitoring_filter,
    ns_of_timestamp,
    parse_time_series_list_response,
    quote_filter_string,
    time_series_list_name,
    time_series_list_page,
    timestamp_of_ns,
)
from gcp_monitoring.reader import (
    MONITORING_DEFAULT_MAX_PAGES,
    CloudMonitoringMetricsReader,
    monitoring_aligner,
    monitoring_reducer,
)
