# =============================================================================
# notify_client/notice.mojo -- what a producer publishes, and the request
#   body it becomes.
# =============================================================================
#
#   {"kind":..., "severity":...?, "title":..., "body":...?, "sourceRef":...?,
#    "link":...?, "dedupeKey":...?, "recipients":[{"iss":...,"sub":...}]?,
#    "resolve":true?}
#
# in that order, compact, every string escaped as RFC 8259 says. A field the
# notice leaves out is left out of the body, never sent empty: an absent
# severity is the kind's default, an absent key a notification that is never
# collapsed. `recipients` is sent whenever the notice names a list, an empty
# one included: an explicit empty list writes nothing (the service answers
# `{notification: null}`), which is not the same as naming nobody (the app's
# owner and subscribers). `resolve` is sent only on a resolve.
#
# The client checks nothing here that the service decides (lengths, the
# severity's name, the link's scheme, the kind's declaration): the service is
# the one authority and answers each with its own error code, which the
# outcome carries. The key builders (key.mojo) are where a producer checks
# its key before it is sent.
#
# A title and a body are the producer's own fixed words plus ids and counts,
# never the subject's text (a job's name, a comment, a mail subject): the
# service shows real content by having the client fetch `sourceRef` or `link`
# with its own token.
# =============================================================================

from json import write_json_bool, write_json_string


comptime SEVERITY_INFO: String = "info"
comptime SEVERITY_WARNING: String = "warning"
comptime SEVERITY_ERROR: String = "error"
comptime SEVERITY_CRITICAL: String = "critical"


@fieldwise_init
struct NotifyPerson(Copyable, Movable):
    """A person, as the login system's token names them: issuer and subject."""

    var iss: String
    var sub: String


struct Notice(Copyable, Movable):
    """One notification as a producer publishes it (the file header)."""

    var kind: String
    var title: String
    var severity: Optional[String]
    var body: Optional[String]
    var source_ref: Optional[String]
    var link: Optional[String]
    var dedupe_key: Optional[String]
    var recipients: Optional[List[NotifyPerson]]

    def __init__(
        out self,
        var kind: String,
        var title: String,
        *,
        var severity: Optional[String] = None,
        var body: Optional[String] = None,
        var source_ref: Optional[String] = None,
        var link: Optional[String] = None,
        var dedupe_key: Optional[String] = None,
        var recipients: Optional[List[NotifyPerson]] = None,
    ):
        self.kind = kind^
        self.title = title^
        self.severity = severity^
        self.body = body^
        self.source_ref = source_ref^
        self.link = link^
        self.dedupe_key = dedupe_key^
        self.recipients = recipients^


def _put(mut buf: List[UInt8], text: String):
    buf.extend(Span(text.as_bytes()))


def _member(mut buf: List[UInt8], key: String, value: String):
    _put(buf, ",")
    write_json_string(buf, key)
    _put(buf, ":")
    write_json_string(buf, value)


def _optional_member(mut buf: List[UInt8], key: String, value: Optional[String]):
    if value:
        _member(buf, key, value.value())


def notice_json(notice: Notice, resolve: Bool) -> String:
    """The request body of a publish (`resolve` False) or a resolve (True)."""
    var buf = List[UInt8]()
    _put(buf, "{")
    write_json_string(buf, "kind")
    _put(buf, ":")
    write_json_string(buf, notice.kind)
    _optional_member(buf, "severity", notice.severity)
    _member(buf, "title", notice.title)
    _optional_member(buf, "body", notice.body)
    _optional_member(buf, "sourceRef", notice.source_ref)
    _optional_member(buf, "link", notice.link)
    _optional_member(buf, "dedupeKey", notice.dedupe_key)
    if notice.recipients:
        _put(buf, ",")
        write_json_string(buf, "recipients")
        _put(buf, ":[")
        ref people = notice.recipients.value()
        for i in range(len(people)):
            if i > 0:
                _put(buf, ",")
            _put(buf, "{")
            write_json_string(buf, "iss")
            _put(buf, ":")
            write_json_string(buf, people[i].iss)
            _member(buf, "sub", people[i].sub)
            _put(buf, "}")
        _put(buf, "]")
    if resolve:
        _put(buf, ",")
        write_json_string(buf, "resolve")
        _put(buf, ":")
        write_json_bool(buf, True)
    _put(buf, "}")
    # Every byte is ASCII punctuation or comes from a `String` through
    # `write_json_string`, which passes UTF-8 through unchanged, so the
    # buffer is UTF-8.
    return String(unsafe_from_utf8=Span(buf))
