# The state of komira_test_fake_s3's fake S3 (fake_s3.mojo says what it
# serves): the objects, the uploads and their parts, the faults still to
# inject and the counts of the write verbs, and the small helpers every
# handler writes its answer with.
from sync.spin_mutex import SpinMutex


struct FakeS3State(Movable):
    """The objects of every bucket (`<bucket>/<key>` -> body, ETag, user
    metadata), kept sorted by name, the faults still to inject, and what the
    write verbs did."""

    # Held while a request is answered (FakeS3Stream.try_read).
    var lock: SpinMutex
    var names: List[String]
    var bodies: List[List[UInt8]]
    var etags: List[String]
    # Each object's user metadata: its `x-amz-meta-*` header lines (each
    # ending CRLF), names in the case the write sent them, "" for none.
    var metas: List[String]
    # The `Content-Type` each object's write carried, "" for none.
    var types: List[String]
    var next_etag: Int
    # The next `conflicts` conditional PutObjects (If-Match or
    # If-None-Match) are answered 409 ConditionalRequestConflict, writing
    # nothing.
    var conflicts: Int
    # Requests answered past this many are refused. -1 for no budget.
    var max_requests: Int
    # A request whose decoded target holds this is refused. "" for none.
    var trap: String
    # Once this many GETs and HEADs have been answered, the object the last
    # one read is overwritten (its first byte changed, a new ETag). -1 for
    # never.
    var overwrite_after_reads: Int
    var reads: Int
    var requests: Int
    # Multipart uploads, by index (the id is `up-<index>`): the object name,
    # whether it is still open, and whether each of its parts must carry
    # `x-amz-checksum-sha256` (it was begun with `x-amz-checksum-algorithm:
    # SHA256`); and their parts, flat, each with the base64 SHA-256 it was
    # checked against ("" for none).
    var upload_names: List[String]
    var upload_open: List[Bool]
    var upload_sha256: List[Bool]
    # The `x-amz-meta-*` header lines each upload was created with.
    var upload_metas: List[String]
    # The `Content-Type` each upload was created with, "" for none.
    var upload_types: List[String]
    var part_upload: List[Int]
    var part_number: List[Int]
    var part_bodies: List[List[UInt8]]
    var part_etags: List[String]
    var part_sums: List[String]
    # UploadPart of this part number is answered 403 InjectedFault. -1 for
    # never.
    var fail_part: Int
    # CompleteMultipartUpload is answered 403 InjectedFault.
    var fail_complete: Bool
    # A key DeleteObjects refuses to delete, answering it AccessDenied in its
    # result while it deletes the others. "" for none.
    var delete_refused: String
    # CopyObject of a source longer than this, and UploadPartCopy of a range
    # longer than this, are answered 400 InvalidRequest, as S3 answers a copy
    # over its 5 GiB limit. -1 for no limit.
    var copy_limit: Int
    # The access key id a request must be signed with. "" for any.
    var key_id: String
    # S3 Express: the Expiration of the n-th session (the last repeated),
    # the sessions made, the requests each session (by its number) has
    # signed, and how many it signs before it is refused as expired (-1
    # for never).
    var session_expirations: List[String]
    var sessions_made: Int
    var session_uses: List[Int]
    var expire_session_after: Int
    # Whether a directory bucket answers a request signed without a session
    # (plain SigV4 under `s3express`).
    var directory_plain_auth: Bool
    # Whether each write verb records what the write verbs did as the
    # object `~fake/writes` of bucket `lake` (note_writes).
    var record_writes: Bool
    # What the write verbs did.
    var puts: Int
    var completed: Int
    var aborted: Int
    var deletes: Int
    # The body bytes PutObject and UploadPart requests have brought.
    var put_body_bytes: Int

    def __init__(
        out self,
        conflicts: Int,
        max_requests: Int,
        var trap: String,
        overwrite_after_reads: Int,
        fail_part: Int,
        fail_complete: Bool,
        record_writes: Bool,
        var key_id: String,
        var session_expirations: List[String],
        expire_session_after: Int,
        directory_plain_auth: Bool,
        var delete_refused: String,
        copy_limit: Int,
    ):
        self.lock = SpinMutex()
        self.names = List[String]()
        self.bodies = List[List[UInt8]]()
        self.etags = List[String]()
        self.metas = List[String]()
        self.types = List[String]()
        self.next_etag = 1
        self.conflicts = conflicts
        self.max_requests = max_requests
        self.trap = trap^
        self.overwrite_after_reads = overwrite_after_reads
        self.reads = 0
        self.requests = 0
        self.upload_names = List[String]()
        self.upload_open = List[Bool]()
        self.upload_sha256 = List[Bool]()
        self.upload_metas = List[String]()
        self.upload_types = List[String]()
        self.part_upload = List[Int]()
        self.part_number = List[Int]()
        self.part_bodies = List[List[UInt8]]()
        self.part_etags = List[String]()
        self.part_sums = List[String]()
        self.fail_part = fail_part
        self.fail_complete = fail_complete
        self.delete_refused = delete_refused^
        self.copy_limit = copy_limit
        self.record_writes = record_writes
        self.key_id = key_id^
        self.session_expirations = session_expirations^
        self.sessions_made = 0
        self.session_uses = List[Int]()
        self.expire_session_after = expire_session_after
        self.directory_plain_auth = directory_plain_auth
        self.puts = 0
        self.completed = 0
        self.aborted = 0
        self.deletes = 0
        self.put_body_bytes = 0

    def remove(mut self, name: String):
        var at = self.find(name)
        if at >= 0:
            _ = self.names.pop(at)
            _ = self.bodies.pop(at)
            _ = self.etags.pop(at)
            _ = self.metas.pop(at)
            _ = self.types.pop(at)

    def open_upload(self, name: String, query: String) raises -> Int:
        """The index of the open upload of `name` the query's `uploadId`
        names, or -1 when it names none (S3's 404 NoSuchUpload)."""
        var id_text = _query(query, "uploadId")
        if not id_text.startswith("up-"):
            return -1
        var id = Int(_sub(id_text, 3, id_text.byte_length()))
        if id >= len(self.upload_names) or not self.upload_open[id] or self.upload_names[id] != name:
            return -1
        return id

    def open_uploads(self) -> Int:
        var n = 0
        for i in range(len(self.upload_open)):
            if self.upload_open[i]:
                n += 1
        return n

    def parts_held(self) -> Int:
        """Parts stored for uploads still open."""
        var n = 0
        for i in range(len(self.part_upload)):
            if self.upload_open[self.part_upload[i]]:
                n += 1
        return n

    def note_writes(mut self):
        """With `record_writes`, records what the write verbs did as the
        object `~fake/writes` of bucket `lake`, which a test reads through
        the store."""
        if not self.record_writes:
            return
        _ = self.put(
            String("lake/~fake/writes"),
            _bytes(
                String("created=")
                + String(len(self.upload_names))
                + " open="
                + String(self.open_uploads())
                + " parts_held="
                + String(self.parts_held())
                + " completed="
                + String(self.completed)
                + " aborted="
                + String(self.aborted)
                + " puts="
                + String(self.puts)
                + " deletes="
                + String(self.deletes)
            ),
        )

    def find(self, name: String) -> Int:
        for i in range(len(self.names)):
            if self.names[i] == name:
                return i
        return -1

    def put(
        mut self, name: String, var body: List[UInt8], meta: String = "", content_type: String = ""
    ) -> String:
        """Store `body` as `name` with the user metadata lines `meta` and the
        `content_type` its write carried (none of either by default), in
        place of what `name` held: its new ETag."""
        var etag = String('"etag-') + String(self.next_etag) + '"'
        self.next_etag += 1
        var at = self.find(name)
        if at >= 0:
            self.bodies[at] = body^
            self.etags[at] = etag
            self.metas[at] = meta
            self.types[at] = content_type
            return etag
        var i = 0
        while i < len(self.names) and self.names[i] < name:
            i += 1
        self.names.insert(i, name)
        self.bodies.insert(i, body^)
        self.etags.insert(i, etag)
        self.metas.insert(i, meta)
        self.types.insert(i, content_type)
        return etag


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _text(b: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(b))


def _sub(s: String, i: Int, j: Int) -> String:
    return String(s[byte=i:j])


def _hex(c: UInt8) -> Int:
    if c >= 0x30 and c <= 0x39:
        return Int(c) - 0x30
    if c >= 0x41 and c <= 0x46:
        return Int(c) - 0x41 + 10
    if c >= 0x61 and c <= 0x66:
        return Int(c) - 0x61 + 10
    return -1


def unquote_plus(s: String) raises -> String:
    """`s` with each `%XX` decoded to its byte and each `+` to a space, as a
    URL-encoded name or query value is read. Refuses a `%` not followed by
    two hex digits."""
    var b = s.as_bytes()
    var out = List[UInt8](capacity=len(b))
    var i = 0
    while i < len(b):
        var c = b[i]
        if c == UInt8(0x2B):
            out.append(UInt8(0x20))
            i += 1
        elif c == UInt8(0x25):
            if i + 2 >= len(b):
                raise Error("the fake S3 read a name that ends inside an escape: " + s)
            var hi = _hex(b[i + 1])
            var lo = _hex(b[i + 2])
            if hi < 0 or lo < 0:
                raise Error("the fake S3 read a name with a bad escape: " + s)
            out.append(UInt8(hi * 16 + lo))
            i += 3
        else:
            out.append(c)
            i += 1
    return String(unsafe_from_utf8=Span(out))


def _response(status: Int, reason: String, headers: String, body: List[UInt8], head: Bool) -> List[UInt8]:
    var out = _bytes(
        String("HTTP/1.1 ")
        + String(status)
        + " "
        + reason
        + "\r\nContent-Length: "
        + String(len(body))
        + "\r\nConnection: close\r\n"
        + headers
        + "\r\n"
    )
    if not head:
        out.extend(Span(body))
    return out^


def _error(status: Int, reason: String, code: String, head: Bool) -> List[UInt8]:
    if head:
        return _response(status, reason, "", List[UInt8](), True)
    return _response(
        status,
        reason,
        "Content-Type: application/xml\r\n",
        _bytes(String("<Error><Code>") + code + "</Code><Message>fake</Message></Error>"),
        False,
    )


def _query(query: String, name: String) raises -> String:
    var parts = query.split("&")
    for i in range(len(parts)):
        var p = String(parts[i])
        var eq = p.find("=").or_else(-1)
        var k = p if eq < 0 else _sub(p, 0, eq)
        if k == name:
            return unquote_plus(String("") if eq < 0 else _sub(p, eq + 1, p.byte_length()))
    return String("")


def _xml_escape(s: String) -> String:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def _xml_text(s: String, tag: String) -> String:
    """The text of the first `<tag>` element of `s`, "" when absent, with
    the quote entities decoded."""
    var open_tag = String("<") + tag + ">"
    var a = s.find(open_tag).or_else(-1)
    if a < 0:
        return String("")
    a += open_tag.byte_length()
    var b = s.find(String("</") + tag + ">", a).or_else(-1)
    if b < 0:
        return String("")
    return _sub(s, a, b).replace("&quot;", '"').replace("&#34;", '"')
