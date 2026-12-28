"""The s3_server package: the server side of the S3 REST API, over any objectstore
`RefinedStore`, on http_server's streamed-body round; and `FakeS3`, the
server over objectstore's shared in-memory store on a loopback port, a fake
S3 that checks every request's signature.

| name | does |
|---|---|
| `S3ServerConfig`, `S3AccessKey` | the bucket, region, accepted keys, virtual-host domains and sizes, fixed at start (`config.mojo`) |
| `S3Handler` | one request: SigV4 through aws_core, the target, the operation, the answer; an http_server `StreamedRequestDispatcher` (`handler.mojo`) |
| `S3Error`, `s3_error_status`, `error_document` | a refusal, its status, S3's error document (`s3_error.mojo`) |
| `FakeS3` | the handler over an in-memory store on 127.0.0.1, served from its own thread under the runtime type its caller names (`fake.mojo`) |

What a request may name (`request.mojo`), how a body is checked as it
passes (`body.mojo`), the listing walk (`listing.mojo`), the object verbs
(`objects.mojo`), multipart uploads and DeleteObjects (`uploads.mojo`) and the
XML documents (`xml_bodies.mojo`) are each in their module's header. Every
operation the handler does not serve is refused by name: 501 NotImplemented.

See README.md.
"""

from .config import (
    DEFAULT_MAX_GET_BYTES,
    DEFAULT_MAX_XML_BYTES,
    DEFAULT_PIECE_BYTES,
    S3AccessKey,
    S3ServerConfig,
)
from .fake import FakeS3, FakeHandler
from .handler import S3Handler
from .s3_error import S3Error, error_document, s3_error_status
