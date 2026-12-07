# The router built for one place, Cloud Run: only the Cloud Run entry and its
# runtime (GcpServerlessEntry on GcpCloudRunRuntime) are compiled in.
#
#   one_place [--port <n>]      (default 8080, Cloud Run's)

from http_server.serving.serverless_entry import GcpServerlessEntry

from app_router import build_app_router, cli_port, process_args


def main() raises:
    GcpServerlessEntry(port=cli_port(process_args())).serve(build_app_router())
