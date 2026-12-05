# The router built for one place, Cloud Run: only the Cloud Run entry and its
# runtime (GcpServerlessEntry on GcpCloudRunRuntime) are compiled in.
#
#   one_place [--port <n>]      (default 8080, Cloud Run's)

from http_server.serving.serverless_entry import (
    GcpServerlessEntry,
    parse_serve_port,
)

from app_router import build_app_router, flag_value


def main() raises:
    GcpServerlessEntry(port=parse_serve_port(flag_value("--port"))).serve(
        build_app_router()
    )
