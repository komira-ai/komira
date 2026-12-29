# =============================================================================
# objectstore_s3/request_headers.mojo -- the headers a signed S3 request
# carries
# =============================================================================
#
# Both transports of a store (store.mojo's buffered send, stream.mojo's
# streamed one) sign a request with the generated client's `send_with`
# headers: the endpoint's (an S3 Express zonal endpoint names some), then
# the request's, Content-Type passed on its own.
# =============================================================================

from aws_core import AwsRequest, AwsSigningTarget, Header


def s3_request_headers(
    req: AwsRequest, target: AwsSigningTarget, mut extra: List[Header]
) -> String:
    """Append `target`'s headers, then `req`'s but its Content-Type, to
    `extra`; return the Content-Type ("" when `req` names none)."""
    for i in range(len(target.header_names)):
        extra.append(Header(target.header_names[i].copy(), target.header_values[i].copy()))
    var content_type = String("")
    for i in range(len(req.header_names)):
        var n = req.header_names[i].copy()
        if n.lower() == String("content-type"):
            content_type = req.header_values[i].copy()
        else:
            extra.append(Header(n^, req.header_values[i].copy()))
    return content_type^
