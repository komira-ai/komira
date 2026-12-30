# =============================================================================
# src/http_core/transport/grpc_metadata.mojo — the request metadata a gRPC
# handler is given
# =============================================================================
#
# The h2 serve loop builds one `GrpcMetadata` per gRPC call from the call's
# decoded request header block and passes it, borrowed, to
# `GrpcDispatch.dispatch_grpc` and `GrpcStreamDispatch.dispatch_grpc_stream`
# (grpc_emit.mojo). That is how a service reads `authorization`, `user-agent`
# or any Custom-Metadata a client sent (grpc/doc/PROTOCOL-HTTP2.md).
#
# WHAT IS IN IT: every request header field except the pseudo headers
# (`:method`, `:scheme`, `:path`, `:authority`), in the order the client sent
# them, a repeated field once per occurrence. The transport's own fields stay
# in and read as sent: `content-type`, `te`, `grpc-timeout`, `grpc-encoding`,
# `user-agent`. A `-bin` field's value is the base64 text the client sent, not
# decoded. Header names are lowercase on HTTP/2 (the serve loop refuses a
# block with an uppercase name), and a lookup lowercases the name it is given.
#
# Plain owned data (a list of name/value pairs) with read-only accessors and
# no pointer: a handler that keeps it past the call (to record the caller)
# copies it.
# =============================================================================

from http_core.codec.h2.hpack import HpackHeader


struct GrpcMetadata(Copyable, Movable, Deinitable, Sized):
    """A gRPC call's request metadata: its header fields without the pseudo
    headers. Read with `get` and `get_all`; built by the serve loop."""

    var _fields: List[HpackHeader]

    def __init__(out self):
        """Empty metadata: a call that carried no regular header field."""
        self._fields = List[HpackHeader]()

    @staticmethod
    def from_request_headers(headers: List[HpackHeader]) -> GrpcMetadata:
        """The metadata of a decoded HTTP/2 request header block: every field
        whose name does not start with `:`, in order."""
        var md = GrpcMetadata()
        for i in range(len(headers)):
            var name = headers[i].name.as_bytes()
            if len(name) > 0 and name[0] == UInt8(ord(":")):
                continue
            md._fields.append(headers[i])
        return md^

    def __len__(self) -> Int:
        """The number of fields, a repeated field counted once per
        occurrence."""
        return len(self._fields)

    def get(self, name: String) -> Optional[String]:
        """The value of the first field named `name`, or None when the call
        carried no such field. `name` is lowercased before the comparison."""
        var want = name.lower()
        for i in range(len(self._fields)):
            if self._fields[i].name == want:
                return self._fields[i].value
        return None

    def get_all(self, name: String) -> List[String]:
        """Every value of the fields named `name`, in the order sent; empty
        when there is none. `name` is lowercased before the comparison."""
        var want = name.lower()
        var out = List[String]()
        for i in range(len(self._fields)):
            if self._fields[i].name == want:
                out.append(self._fields[i].value)
        return out^
