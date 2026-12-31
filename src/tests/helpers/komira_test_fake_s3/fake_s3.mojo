# A fake S3 that keeps objects in memory, for tests of S3 clients:
# `FakeS3Connector`, a http_core Connector whose streams parse each
# HTTP/1.1 request written to them and answer it as S3 does, path-style
# (`/<bucket>/<key>`): GET (a `bytes=a-b` range, the open form `bytes=a-`,
# or the suffix form `bytes=-n`), HEAD, ListObjectsV2 (a prefix, a
# delimiter, max-keys and continuation), PutObject (with If-Match, and
# If-None-Match as `*` or an ETag: refused when an object is held, or one
# with that ETag, as S3-compatible servers that take the ETag form do),
# DeleteObject (with If-Match), DeleteObjects, CopyObject, and the multipart
# upload verbs with UploadPartCopy, whose completion takes If-Match and
# If-None-Match as PutObject does. A GET or HEAD carrying If-Match is
# answered 412 unless the ETag matches. The `x-amz-meta-*` headers of a
# PutObject or a CreateMultipartUpload are kept as the object's user
# metadata, names in the case they were sent, answered on its GET and HEAD,
# copied by CopyObject, and replaced by the next write;
# `meta_headers(bucket, key)` gives them as they came. The `Content-Type` of
# a PutObject or a CreateMultipartUpload is kept the same way, and
# `content_type(bucket, key)` gives it. A body is checked against the
# `x-amz-checksum-sha256` or `x-amz-checksum-crc32` it carries
# (fake_s3_writes.mojo says how, and how a copy and a batch delete are
# answered). Its state (fake_s3_state.mojo) lives behind an Arc the connector
# shares with every stream it dials, so it outlives each connection. No
# socket: a test that carries requests over one of its own hands each to
# `FakeS3Connector.serve`. Signatures are not checked.
#
# ONE FAKE FOR SEVERAL CONNECTORS. A connector made with `FakeS3Connector()`
# holds a fake of its own. `FakeS3Connector.shared()` is a connector on the
# process's one shared fake, made on the first call: a store's connector
# factory is a function that captures nothing, so the connectors of a store,
# of its streamed verbs and of its clones reach one fake only this way. A
# test that uses it names a bucket of its own. The state is locked while a
# request is answered, so streams on several threads may share it.
# `put_body_bytes()` is the body bytes every PutObject and UploadPart has
# brought so far, which a test reads while a store writes.
#
# Faults, each off by default and set on the connector: the next
# `conflicts` conditional PutObjects are answered 409
# ConditionalRequestConflict; requests past a budget (`max_requests`) are
# answered 403 RequestBudgetSpent; a request whose decoded target holds
# `trap` is answered 403 TrappedKeyRead; once `overwrite_after_reads` GETs
# and HEADs have been answered, the object the last one read is overwritten
# (a writer racing a reader); UploadPart of part `fail_part`, and with
# `fail_complete` CompleteMultipartUpload, are answered 403 InjectedFault;
# with `key_id` set, a request whose Authorization header does not name that
# access key id (`Credential=<key_id>/`) is answered 403 InvalidAccessKeyId,
# as S3 answers a key it does not know (the rest of the signature is still
# not checked); DeleteObjects answers `delete_refused` AccessDenied in its
# result and deletes the rest; a copy of more than `copy_limit` bytes is
# answered 400 InvalidRequest.
# With `record_writes`, every write verb records the counts of PutObject,
# DeleteObject and the multipart verbs as the object `~fake/writes` of
# bucket `lake`, which a test reads back through the store.
#
# S3 Express One Zone. A bucket whose name ends `--x-s3` is a directory
# bucket. `GET /<bucket>?session` is CreateSession: it must be signed under
# the signing name `s3express` (`/s3express/aws4_request` in its
# Authorization) and carry no session token, and the n-th one (from 1)
# answers the access key id `FAKEEXPRESSKEY<n>`, the token `fake-session-<n>`
# and the n-th of `session_expirations` as its Expiration (the last one
# again once they run out); the count is recorded as the object
# `~fake/sessions` of bucket `lake`. Every other request to a directory
# bucket must be signed with a session: `x-amz-s3session-token:
# fake-session-<n>`, an Authorization naming `Credential=FAKEEXPRESSKEY<n>/`
# and the `s3express` signing name, and no `X-Amz-Security-Token`, or it is
# answered 403 AccessDenied (`key_id` is not checked there: the session's
# key signs). With `directory_plain_auth` set, a directory bucket's request
# with no session token is answered too, as S3 answers one, when it is
# signed under `s3express` with the account's key (`key_id`): SigV4 without
# a session, an STS token in `X-Amz-Security-Token` allowed; one signed
# under another name is answered 403 AccessDenied. With
# `expire_session_after` set, a session has served that
# many requests and the next one it signs is answered 400 ExpiredToken (a
# HEAD's answer has no body, as S3's). A session is told by its token, so a
# token another fake issued is honoured too: the stores of one S3Fs dial
# fakes of their own and share one session. A directory bucket lists its
# keys in reverse key order, as S3 lists them in no order.
#
# Test-only: objectstore_s3's welded tests name it in `test_deps`.
from std.ffi import _Global
from std.memory import ArcPointer

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.transport.io_stream import (
    Connector,
    IoStream,
    NEGOTIATED_HTTP_1_1,
    StreamIo,
    TRANSPORT_KIND_KERNEL_TCP,
)
from http_core.transport.scripted import ScriptedStream

from .fake_s3_state import (
    FakeS3State,
    _bytes,
    _error,
    _query,
    _response,
    _sub,
    _xml_escape,
    _xml_text,
    unquote_plus,
)
from .fake_s3_writes import (
    FakeS3Sums,
    copy_object,
    delete_object,
    delete_objects,
    refused_checksum,
    upload_part_copy,
)


def _list(mut st: FakeS3State, bucket: String, query: String) raises -> List[UInt8]:
    var prefix = _query(query, "prefix")
    var delimiter = _query(query, "delimiter")
    var after = _query(query, "continuation-token")
    var max_keys = 1000
    var mk = _query(query, "max-keys")
    if mk.byte_length() > 0:
        max_keys = Int(mk)
    var full_prefix = bucket + "/" + prefix
    var skip = bucket.byte_length() + 1
    var body = String('<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Name>')
    body += bucket + "</Name><Prefix>" + _xml_escape(prefix) + "</Prefix>"
    var count = 0
    var truncated = False
    var last = String("")
    var last_prefix = String("")
    var entries = String("")
    var reverse = _is_directory_bucket(bucket)
    for j in range(len(st.names)):
        var i = len(st.names) - 1 - j if reverse else j
        ref name = st.names[i]
        if not name.startswith(full_prefix):
            continue
        var key = _sub(name, skip, name.byte_length())
        if after.byte_length() > 0 and ((key >= after) if reverse else (key <= after)):
            continue
        var group = String("")
        if delimiter.byte_length() > 0:
            var rest = _sub(key, prefix.byte_length(), key.byte_length())
            var d = rest.find(delimiter).or_else(-1)
            if d >= 0:
                group = prefix + _sub(rest, 0, d + delimiter.byte_length())
        if group.byte_length() > 0 and group == last_prefix:
            last = key
            continue
        if count == max_keys:
            truncated = True
            break
        count += 1
        last = key
        if group.byte_length() > 0:
            last_prefix = group
            entries += "<CommonPrefixes><Prefix>" + _xml_escape(group) + "</Prefix></CommonPrefixes>"
        else:
            entries += (
                "<Contents><Key>"
                + _xml_escape(key)
                + "</Key><Size>"
                + String(len(st.bodies[i]))
                + "</Size><ETag>"
                + _xml_escape(st.etags[i])
                + "</ETag></Contents>"
            )
    body += "<KeyCount>" + String(count) + "</KeyCount><MaxKeys>" + String(max_keys) + "</MaxKeys>"
    body += "<IsTruncated>" + ("true" if truncated else "false") + "</IsTruncated>"
    body += entries
    if truncated:
        body += "<NextContinuationToken>" + _xml_escape(last) + "</NextContinuationToken>"
    body += "</ListBucketResult>"
    return _response(200, "OK", "Content-Type: application/xml\r\n", _bytes(body), False)


def _is_directory_bucket(bucket: String) -> Bool:
    return bucket.endswith("--x-s3")


def _create_session(mut st: FakeS3State, authorization: String, session_token: String) -> List[UInt8]:
    """CreateSession (module header)."""
    if authorization.find("/s3express/aws4_request").or_else(-1) < 0 or session_token.byte_length() > 0:
        return _error(403, "Forbidden", "AccessDenied", False)
    st.sessions_made += 1
    var n = st.sessions_made
    var at = min(n, len(st.session_expirations)) - 1
    var expiration = st.session_expirations[at] if at >= 0 else String("")
    _ = st.put(String("lake/~fake/sessions"), _bytes(String(n)))
    var body = (
        String('<?xml version="1.0" encoding="UTF-8"?>')
        + '<CreateSessionResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Credentials>'
        + "<SessionToken>fake-session-"
        + String(n)
        + "</SessionToken><SecretAccessKey>fake-express-secret-"
        + String(n)
        + "</SecretAccessKey><AccessKeyId>FAKEEXPRESSKEY"
        + String(n)
        + "</AccessKeyId><Expiration>"
        + expiration
        + "</Expiration></Credentials></CreateSessionResult>"
    )
    return _response(200, "OK", "Content-Type: application/xml\r\n", _bytes(body), False)


def _session_refusal(
    mut st: FakeS3State, authorization: String, session_token: String, security_token: Bool, head: Bool
) -> Optional[List[UInt8]]:
    """The answer to a directory bucket's request not signed with a live
    session, or None when it is (module header)."""
    var prefix = String("fake-session-")
    if security_token or not session_token.startswith(prefix):
        return _error(403, "Forbidden", "AccessDenied", head)
    var number = _sub(session_token, prefix.byte_length(), session_token.byte_length())
    if (
        authorization.find("Credential=FAKEEXPRESSKEY" + number + "/").or_else(-1) < 0
        or authorization.find("/s3express/aws4_request").or_else(-1) < 0
    ):
        return _error(403, "Forbidden", "AccessDenied", head)
    var n: Int
    try:
        n = Int(number)
    except:
        return _error(403, "Forbidden", "AccessDenied", head)
    while len(st.session_uses) <= n:
        st.session_uses.append(0)
    if st.expire_session_after >= 0 and st.session_uses[n] >= st.expire_session_after:
        return _error(400, "Bad Request", "ExpiredToken", head)
    st.session_uses[n] += 1
    return None


def _serve(mut st: FakeS3State, written: List[UInt8]) raises -> List[UInt8]:
    """The answer to the one request in `written`."""
    st.requests += 1
    var n = len(written)
    var end = -1
    for i in range(n - 3):
        if written[i] == 13 and written[i + 1] == 10 and written[i + 2] == 13 and written[i + 3] == 10:
            end = i
            break
    if end < 0:
        raise Error("the fake S3 read no complete request head")
    var head = String(unsafe_from_utf8=Span(written)[0:end])
    var lines = head.split("\r\n")
    var request_line = String(lines[0]).split(" ")
    var method = String(request_line[0])
    var target = String(request_line[1])
    var body = List[UInt8]()
    body.extend(Span(written)[end + 4 : n])
    var is_head = method == "HEAD"
    if st.max_requests >= 0 and st.requests > st.max_requests:
        return _error(403, "Forbidden", "RequestBudgetSpent", is_head)
    if st.trap.byte_length() > 0 and unquote_plus(target).find(st.trap).or_else(-1) >= 0:
        return _error(403, "Forbidden", "TrappedKeyRead", is_head)
    var if_match = String("")
    var if_none_match = String("")
    var range_ = String("")
    var authorization = String("")
    var session_token = String("")
    var security_token = False
    var sums = FakeS3Sums.none()
    var copy_source = String("")
    var copy_source_if_match = String("")
    var copy_source_range = String("")
    var meta = String("")
    var content_type = String("")
    for i in range(1, len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon < 0:
            continue
        var name = _sub(line, 0, colon).lower()
        var value = String(_sub(line, colon + 1, line.byte_length()).strip())
        if name == "if-match":
            if_match = value
        elif name == "if-none-match":
            if_none_match = value
        elif name == "range":
            range_ = value
        elif name == "authorization":
            authorization = value
        elif name == "x-amz-s3session-token":
            session_token = value
        elif name == "x-amz-security-token":
            security_token = True
        elif name == "x-amz-checksum-sha256":
            sums.sha256 = value
        elif name == "x-amz-checksum-crc32":
            sums.crc32 = value
        elif name == "x-amz-checksum-algorithm":
            sums.algorithm = value
        elif name == "x-amz-copy-source":
            copy_source = value
        elif name == "x-amz-copy-source-if-match":
            copy_source_if_match = value
        elif name == "x-amz-copy-source-range":
            copy_source_range = value
        elif name.startswith("x-amz-meta-"):
            meta += _sub(line, 0, colon) + ": " + value + "\r\n"
        elif name == "content-type":
            content_type = value
    var q = target.find("?").or_else(-1)
    var path = target if q < 0 else _sub(target, 0, q)
    var query = String("") if q < 0 else _sub(target, q + 1, target.byte_length())
    var slash = path.find("/", 1).or_else(-1)
    var directory = _is_directory_bucket(_sub(path, 1, slash if slash >= 0 else path.byte_length()))
    var create_session = directory and slash < 0 and method == "GET" and query == "session"
    var plain_directory = (
        directory and not create_session and st.directory_plain_auth and session_token.byte_length() == 0
    )
    if plain_directory and authorization.find("/s3express/aws4_request").or_else(-1) < 0:
        return _error(403, "Forbidden", "AccessDenied", is_head)
    if directory and not create_session and not plain_directory:
        var refused = _session_refusal(st, authorization, session_token, security_token, is_head)
        if refused:
            return refused.take()
    elif st.key_id.byte_length() > 0 and authorization.find("Credential=" + st.key_id + "/").or_else(-1) < 0:
        return _error(403, "Forbidden", "InvalidAccessKeyId", is_head)
    if create_session:
        return _create_session(st, authorization, session_token)
    if slash < 0:
        var bucket = _sub(path, 1, path.byte_length())
        if method == "GET" and query.find("list-type=2").or_else(-1) >= 0:
            return _list(st, bucket, query)
        if method == "POST" and query.find("delete").or_else(-1) >= 0:
            return delete_objects(st, bucket, body, sums)
        return _error(400, "Bad Request", "NotImplemented", is_head)
    var name = unquote_plus(_sub(path, 1, path.byte_length()))
    if method == "PUT" and copy_source.byte_length() > 0:
        if query.find("uploadId=").or_else(-1) >= 0:
            return upload_part_copy(st, name, query, copy_source, copy_source_if_match, copy_source_range)
        return copy_object(st, name, copy_source, copy_source_if_match)
    if method == "POST" or (method == "PUT" and query.find("uploadId=").or_else(-1) >= 0) or (
        method == "DELETE" and query.find("uploadId=").or_else(-1) >= 0
    ):
        var answer = _multipart(
            st, method, name, query, body^, if_match, if_none_match, sums, meta, content_type
        )
        st.note_writes()
        return answer^
    var at = st.find(name)
    if method == "PUT":
        var refused = refused_checksum(sums, body)
        if refused:
            return refused.take()
        if if_match.byte_length() > 0 or if_none_match.byte_length() > 0:
            if st.conflicts > 0:
                st.conflicts -= 1
                return _error(409, "Conflict", "ConditionalRequestConflict", False)
        if _none_match_held(st, at, if_none_match):
            return _error(412, "Precondition Failed", "PreconditionFailed", False)
        if if_match.byte_length() > 0:
            if at < 0:
                return _error(404, "Not Found", "NoSuchKey", False)
            if st.etags[at] != if_match:
                return _error(412, "Precondition Failed", "PreconditionFailed", False)
        st.put_body_bytes += len(body)
        var etag = st.put(name, body^, meta, content_type)
        st.puts += 1
        st.note_writes()
        return _response(200, "OK", String("ETag: ") + etag + "\r\n", List[UInt8](), False)
    if method == "DELETE":
        return delete_object(st, name, if_match)
    if method == "GET" or is_head:
        if at < 0:
            return _error(404, "Not Found", "NoSuchKey", is_head)
        if if_match.byte_length() > 0 and st.etags[at] != if_match:
            return _error(412, "Precondition Failed", "PreconditionFailed", is_head)
        var answer = _read(st, at, range_, is_head)
        st.reads += 1
        if st.reads == st.overwrite_after_reads:
            var changed = st.bodies[at].copy()
            changed[0] = changed[0] ^ UInt8(0x20)
            var kept = st.metas[at]
            var kept_type = st.types[at]
            _ = st.put(name, changed^, kept, kept_type)
        return answer^
    return _error(405, "Method Not Allowed", "MethodNotAllowed", is_head)




def _none_match_held(st: FakeS3State, at: Int, if_none_match: String) -> Bool:
    """Whether `If-None-Match` refuses a write to the object at `at` (-1:
    none): `*` refuses any held object, an ETag one holding that ETag."""
    if at < 0 or if_none_match.byte_length() == 0:
        return False
    return if_none_match == "*" or st.etags[at] == if_none_match


def _multipart(
    mut st: FakeS3State,
    method: String,
    name: String,
    query: String,
    var body: List[UInt8],
    if_match: String,
    if_none_match: String,
    sums: FakeS3Sums,
    meta: String,
    content_type: String,
) raises -> List[UInt8]:
    """CreateMultipartUpload (POST ?uploads), UploadPart (PUT ?partNumber
    &uploadId), CompleteMultipartUpload (POST ?uploadId, under `if_match`
    or `if_none_match` as a PutObject: a refused one leaves the upload
    open) and AbortMultipartUpload (DELETE ?uploadId) of the object
    `name`, each part checked against its checksums (fake_s3_writes.mojo).
    The object a completion makes has the user metadata lines `meta` and
    the `content_type` its creation carried."""
    if method == "POST" and query.find("uploads").or_else(-1) >= 0:
        var id = len(st.upload_names)
        st.upload_names.append(name)
        st.upload_open.append(True)
        st.upload_sha256.append(sums.algorithm.upper() == "SHA256")
        st.upload_metas.append(meta)
        st.upload_types.append(content_type)
        return _response(
            200,
            "OK",
            "Content-Type: application/xml\r\n",
            _bytes(
                String("<InitiateMultipartUploadResult><UploadId>up-")
                + String(id)
                + "</UploadId></InitiateMultipartUploadResult>"
            ),
            False,
        )
    var id = st.open_upload(name, query)
    if id < 0:
        return _error(404, "Not Found", "NoSuchUpload", False)
    if method == "DELETE":
        st.upload_open[id] = False
        st.aborted += 1
        return _response(204, "No Content", "", List[UInt8](), False)
    if method == "PUT":
        var number = Int(_query(query, "partNumber"))
        if number == st.fail_part:
            return _error(403, "Forbidden", "InjectedFault", False)
        if st.upload_sha256[id] and sums.sha256.byte_length() == 0:
            return _error(400, "Bad Request", "InvalidRequest", False)
        var refused = refused_checksum(sums, body)
        if refused:
            return refused.take()
        var etag = String('"p-') + String(id) + "-" + String(number) + '"'
        st.put_body_bytes += len(body)
        st.part_upload.append(id)
        st.part_number.append(number)
        st.part_bodies.append(body^)
        st.part_etags.append(etag)
        st.part_sums.append(sums.sha256)
        return _response(200, "OK", String("ETag: ") + etag + "\r\n", List[UInt8](), False)
    # POST ?uploadId: the completion, its parts in the order listed.
    if st.fail_complete:
        return _error(403, "Forbidden", "InjectedFault", False)
    if if_match.byte_length() > 0 or if_none_match.byte_length() > 0:
        if st.conflicts > 0:
            st.conflicts -= 1
            return _error(409, "Conflict", "ConditionalRequestConflict", False)
    var held = st.find(name)
    if _none_match_held(st, held, if_none_match):
        return _error(412, "Precondition Failed", "PreconditionFailed", False)
    if if_match.byte_length() > 0:
        if held < 0:
            return _error(404, "Not Found", "NoSuchKey", False)
        if st.etags[held] != if_match:
            return _error(412, "Precondition Failed", "PreconditionFailed", False)
    var doc = String(unsafe_from_utf8=Span(body))
    var listed = doc.split("<Part>")
    var whole = List[UInt8]()
    for i in range(1, len(listed)):
        var entry = String(listed[i])
        var number = Int(_xml_text(entry, "PartNumber"))
        var etag = _xml_text(entry, "ETag")
        var found = -1
        for p in range(len(st.part_upload)):
            if st.part_upload[p] == id and st.part_number[p] == number:
                found = p
        if found < 0 or st.part_etags[found] != etag:
            return _error(400, "Bad Request", "InvalidPart", False)
        if st.upload_sha256[id] and _xml_text(entry, "ChecksumSHA256") != st.part_sums[found]:
            return _error(400, "Bad Request", "InvalidPart", False)
        whole.extend(Span(st.part_bodies[found]))
    st.upload_open[id] = False
    st.completed += 1
    var made_meta = st.upload_metas[id]
    var made_type = st.upload_types[id]
    var etag = st.put(name, whole^, made_meta, made_type)
    return _response(
        200,
        "OK",
        "Content-Type: application/xml\r\n",
        _bytes(
            String("<CompleteMultipartUploadResult><ETag>")
            + _xml_escape(etag)
            + "</ETag></CompleteMultipartUploadResult>"
        ),
        False,
    )


def _read(st: FakeS3State, at: Int, range_: String, is_head: Bool) raises -> List[UInt8]:
    """The answer to a GET or HEAD of the object at `at`: `bytes=a-b`, the
    open form `bytes=a-` and the suffix form `bytes=-n`."""
    ref obj = st.bodies[at]
    var etag_header = String("ETag: ") + st.etags[at] + "\r\n" + st.metas[at]
    if range_.byte_length() > 0 and not is_head:
        var spec = _sub(range_, 6, range_.byte_length())
        var dash = spec.find("-").or_else(-1)
        var first: Int
        var last: Int
        if dash == 0:
            var want = Int(_sub(spec, 1, spec.byte_length()))
            if len(obj) == 0:
                return _error(416, "Requested Range Not Satisfiable", "InvalidRange", False)
            first = max(0, len(obj) - want)
            last = len(obj) - 1
        else:
            first = Int(_sub(spec, 0, dash))
            last = len(obj) - 1
            if dash + 1 < spec.byte_length():
                last = Int(_sub(spec, dash + 1, spec.byte_length()))
        if first >= len(obj):
            return _error(416, "Requested Range Not Satisfiable", "InvalidRange", False)
        last = min(last, len(obj) - 1)
        var part = List[UInt8]()
        part.extend(Span(obj)[first : last + 1])
        return _response(
            206,
            "Partial Content",
            etag_header
            + "Content-Range: bytes "
            + String(first)
            + "-"
            + String(last)
            + "/"
            + String(len(obj))
            + "\r\n",
            part^,
            False,
        )
    var whole = obj.copy()
    return _response(200, "OK", etag_header, whole^, is_head)


struct FakeS3Stream(IoStream, Movable, Deinitable):
    """Keeps what is written; answers the first read from the shared
    state."""

    var _state: ArcPointer[FakeS3State]
    var _written: List[UInt8]
    var _answer: ScriptedStream
    var _answered: Bool

    def __init__(out self, var state: ArcPointer[FakeS3State]):
        self._state = state^
        self._written = List[UInt8]()
        self._answer = ScriptedStream()
        self._answered = False

    def try_read[
        RT: Runtime, o: Origin[mut=True],
    ](mut self, mut reactor: Reactor[RT.Sink], dst: Span[UInt8, o]) raises -> StreamIo:
        if not self._answered:
            self._answered = True
            ref st = self._state[]
            st.lock.lock()
            var answer: List[UInt8]
            try:
                answer = _serve(st, self._written)
            except e:
                st.lock.unlock()
                raise e^
            st.lock.unlock()
            self._answer = ScriptedStream.from_read_script(answer^)
        return self._answer.try_read[RT, o](reactor, dst)

    def try_write[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], src: Span[UInt8, _]
    ) raises -> StreamIo:
        self._written.extend(src)
        return StreamIo.ready(Int64(len(src)))

    def unread(mut self, src: Span[UInt8, _]) raises:
        self._answer.unread(src)

    def close(var self):
        pass

    def negotiated_protocol(self) -> UInt8:
        return NEGOTIATED_HTTP_1_1

    def fd(self) -> Int32:
        return Int32(-1)


struct FakeS3Connector(Connector, Movable, Deinitable):
    """Each dial is a stream over the one shared state."""

    comptime Stream = FakeS3Stream

    var _state: ArcPointer[FakeS3State]

    def __init__(
        out self,
        conflicts: Int = 0,
        max_requests: Int = -1,
        trap: String = "",
        overwrite_after_reads: Int = -1,
        fail_part: Int = -1,
        fail_complete: Bool = False,
        record_writes: Bool = False,
        key_id: String = "",
        session_expirations: String = "2026-09-21T14:18:20Z",
        expire_session_after: Int = -1,
        directory_plain_auth: Bool = False,
        delete_refused: String = "",
        copy_limit: Int = -1,
    ):
        """A fake S3 holding no object. Each argument is a fault or a
        record, off by default: see FakeS3State's fields.
        `session_expirations` is the sessions' Expirations, comma-separated,
        in the order they are made; the default is five minutes after
        1790000000, the time the tests' fixed clock reads."""
        var expirations = List[String]()
        for part in session_expirations.split(","):
            expirations.append(String(part))
        self._state = ArcPointer[FakeS3State](
            FakeS3State(
                conflicts,
                max_requests,
                trap,
                overwrite_after_reads,
                fail_part,
                fail_complete,
                record_writes,
                key_id,
                expirations^,
                expire_session_after,
                directory_plain_auth,
                delete_refused,
                copy_limit,
            )
        )

    def __init__(out self, *, var _state: ArcPointer[FakeS3State]):
        """A connector on `_state`, which other connectors hold too."""
        self._state = _state^

    @staticmethod
    def shared() raises -> FakeS3Connector:
        """A connector on the process's one shared fake (module header),
        which holds no fault and records nothing."""
        # SAFETY: `get_or_create_ptr` points at the storage the Mojo runtime
        # keeps for this name for the life of the process, initialised once
        # (by `_new_shared_state`, under the runtime's own init-once guard)
        # before any caller sees it. The Arc is copied out at once and the
        # pointer is not kept; the Arc's count is atomic.
        return FakeS3Connector(_state=_SHARED_STATE.get_or_create_ptr()[].copy())

    def serve(mut self, request: List[UInt8]) raises -> List[UInt8]:
        """The fake's answer to `request`, one whole HTTP/1.1 request (its
        head and its body), for a test that carries the request over a
        connection of its own (a TLS server on loopback)."""
        ref st = self._state[]
        st.lock.lock()
        var answer: List[UInt8]
        try:
            answer = _serve(st, request)
        except e:
            st.lock.unlock()
            raise e^
        st.lock.unlock()
        return answer^

    def put_body_bytes(self) -> Int:
        """The body bytes every PutObject and UploadPart answered so far has
        brought to this connector's fake."""
        ref st = self._state[]
        st.lock.lock()
        var n = st.put_body_bytes
        st.lock.unlock()
        return n

    def meta_headers(self, bucket: String, key: String) -> String:
        """The `x-amz-meta-*` header lines (each ending CRLF) the object
        `key` of `bucket` was written with, names in the case the write sent
        them; "" for none or no object."""
        ref st = self._state[]
        st.lock.lock()
        var at = st.find(bucket + "/" + key)
        var out = String("") if at < 0 else st.metas[at]
        st.lock.unlock()
        return out^

    def content_type(self, bucket: String, key: String) -> String:
        """The `Content-Type` the write that made the object `key` of
        `bucket` carried; "" for none or no object."""
        ref st = self._state[]
        st.lock.lock()
        var at = st.find(bucket + "/" + key)
        var out = String("") if at < 0 else st.types[at]
        st.lock.unlock()
        return out^

    def seed(mut self, key: String, body: String):
        """Stores `body` as `key` of bucket `lake` before any request."""
        self.seed_in("lake", key, _bytes(body))

    def seed_bytes(mut self, key: String, var body: List[UInt8]):
        """Stores `body` as `key` of bucket `lake` before any request."""
        self.seed_in("lake", key, body^)

    def seed_in(mut self, bucket: String, key: String, var body: List[UInt8]):
        """Stores `body` as `key` of `bucket` before any request."""
        ref st = self._state[]
        st.lock.lock()
        _ = st.put(bucket + "/" + key, body^)
        st.lock.unlock()

    def connect[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], ip_be: UInt32, port: UInt16
    ) raises -> FakeS3Stream:
        _ = ip_be
        _ = port
        return FakeS3Stream(self._state.copy())

    def transport_kind(self) -> UInt8:
        return TRANSPORT_KIND_KERNEL_TCP

    def is_tls(self) -> Bool:
        return False

    def set_dial_host(mut self, var host: String):
        _ = host^


def _new_shared_state() -> ArcPointer[FakeS3State]:
    """`_Global` init_fn: the state of the process's shared fake, as a
    connector with no fault or record holds it."""
    return FakeS3Connector()._state.copy()


comptime _SHARED_STATE = _Global["komira_test_fake_s3_shared_state", _new_shared_state]


def fake_s3_error_response(status: Int, reason: String, code: String) -> List[UInt8]:
    """The bytes of an S3 error response as the fake answers one: the status
    line, Content-Length, `Connection: close`, and an XML `<Error>` with
    `code` and the message `fake`. For a ScriptedStream's read script."""
    return _error(status, reason, code, False)
