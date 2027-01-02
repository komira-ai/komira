# =============================================================================
# src/http_server/src/http_server/serving/__init__.mojo — the per-cloud serving seam.
# =============================================================================
#
# MULTICLOUD PHASE 1 FOUNDATION. `serving/` holds the `ServerlessEntry` trait —
# a per-cloud serving driver, generic over ANY `RequestDispatcher`, where each
# cloud packages its own `Runtime` — so a per-app binary `main` becomes trivial
# (`GcpServerlessEntry().serve(build_my_app_router())`).
#
# Here: the trait + the Cloud Run conformer (`GcpServerlessEntry`). The
# Lambda conformer, `AwsServerlessEntry`, is in `aws_lambda_http`, beside the
# invoke loop it runs (that package depends on this one). An Azure conformer
# is not built.
# =============================================================================

from .serverless_entry import (
    DEFAULT_SERVE_PORT,
    GcpServerlessEntry,
    ServerlessEntry,
    parse_serve_port,
    serve_one_iteration_chained_over,
    serve_one_iteration_over,
)
