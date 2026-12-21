# =============================================================================
# objectstore_s3/s3express.mojo -- S3 Express One Zone sessions
# =============================================================================
#
# A directory bucket (`<base>--<zone-id>--x-s3`) of S3 Express One Zone is
# not signed with the caller's own credentials. The caller first asks the
# bucket for a session (CreateSession, `GET /?session` on the bucket's zonal
# endpoint, signed with SigV4 under the signing name `s3express` with its
# own credentials), and signs every later request with the session's key and
# secret, its token in `x-amz-s3session-token` (aws_core, sigv4.mojo,
# `s3express_session`). A session lives five minutes and cannot be
# extended: a new one is made.
#
# WHICH BUCKET IS ONE. Not decided here: S3's endpoint ruleset reads the
# bucket name, gives a directory bucket its zonal endpoint
# (`https://<bucket>.s3express-<zone-id>.<region>.amazonaws.com`) and the
# auth scheme `sigv4-s3express`, which `aws_signing_target` reports as
# `s3express_session` (store.mojo). The CreateSession request is resolved by
# the same ruleset with `DisableS3ExpressSessionAuth` set, as S3's model
# states for that operation, which answers the same host and plain `sigv4`
# (`s3express_create_session_target`).
#
# THE CACHE. `S3ExpressSessions` is a handle on one table shared by every
# copy, so the stores of one S3Fs or S3ConditionalStore, their clones and
# their worker threads share a bucket's session (each takes a copy of the
# handle, a reference-count bump). The table holds one slot per bucket, each
# with its own lock:
#
#   * A session is used while more than `S3EXPRESS_RENEW_BEFORE_SECONDS`
#     (45 s, botocore's advisory refresh window for these sessions) of its
#     life is left, by the clock the request is signed with, and while it
#     was made with the access key id the request's own credential has (a
#     rotated credential gets a new session; the AWS SDK for Rust keys its
#     cache on the credential too).
#   * Otherwise the caller holding the slot's lock makes a new one, and the
#     lock is held across the CreateSession call: ONE renewal is in flight
#     per bucket, and the other requests for that bucket wait for it and
#     then use what it stored. Requests for other buckets do not wait. The
#     wait is bounded by the CreateSession send itself, which runs under the
#     store's retry policy (attempts and deadline) and HTTP client limits.
#     The lock is a SpinMutex (sync's one lock): a waiter spins on its CPU
#     for that time, which is the cost of one renewal every few minutes.
#   * A failed CreateSession raises for the caller that sent it; the next
#     caller tries again.
#   * A request S3 refused with `ExpiredToken` (the session ran out early, a
#     clock behind S3's) forgets the session it was signed with
#     (`invalidate`, only if the slot still holds that session, so requests
#     refused together renew once), and the store makes a new session and
#     resends the request ONCE (store.mojo).
#
# Slots are never dropped: there is one per bucket a process names.
#
# NOTHING HERE CAN PRINT A CREDENTIAL. No type is Writable or Stringable, and
# no message is built from a key, secret or token.
# =============================================================================

from std.memory import ArcPointer

from aws_core import (
    AWS_TS_ISO8601,
    AwsCredential,
    AwsSigningTarget,
    EndpointRuleSet,
    HttpResult,
    aws_is_error_status,
    aws_response_error_code,
    aws_signing_target,
    aws_xml_child,
    aws_xml_parse,
    aws_xml_string_of,
    aws_xml_ts_of,
)
from aws_s3.aws_s3 import S3EndpointConfig, S3_SERVICE
from sync import SpinMutex
from xml import XmlNode


comptime S3EXPRESS_RENEW_BEFORE_SECONDS = 45
"""A session with this many seconds of life left, or fewer, is renewed before
it signs another request."""

comptime S3EXPRESS_EXPIRED_SESSION_CODE: StaticString = "ExpiredToken"
"""The error code of a request S3 refused because the session it was signed
with has expired."""

comptime S3EXPRESS_CREATE_SESSION_URI: StaticString = "/?session"
"""CreateSession's path and query, joined to the bucket's endpoint."""


@fieldwise_init
struct S3ExpressSession(Copyable, Movable, Deinitable):
    """One S3 Express session: the credentials CreateSession answered, when
    they expire (Unix seconds) and the access key id of the credential the
    CreateSession request was signed with."""

    var credential: AwsCredential
    var expiry_unix_seconds: Int
    var account_key_id: String


def _required_text(creds: XmlNode, name: String) raises -> String:
    var i = aws_xml_child(creds, name)
    if i < 0:
        raise Error("the CreateSession answer has no <" + name + ">")
    var text = aws_xml_string_of(creds.children[i])
    if text.byte_length() == 0:
        raise Error("the CreateSession answer has an empty <" + name + ">")
    return text^


def s3express_session_from_xml(
    body: List[UInt8], account_key_id: String
) raises -> S3ExpressSession:
    """The session a CreateSession answer's body states
    (`<CreateSessionResult><Credentials>` with AccessKeyId, SecretAccessKey,
    SessionToken and Expiration, by name, in any order).

    Refuses a body that is not XML, one without `<Credentials>`, and a
    member that is absent, empty or (Expiration) not an ISO 8601 time,
    naming the member and quoting none of the credentials."""
    var root = aws_xml_parse(body)
    var c = aws_xml_child(root, "Credentials")
    if c < 0:
        raise Error("the CreateSession answer has no <Credentials>")
    ref creds = root.children[c]
    var key = _required_text(creds, "AccessKeyId")
    var secret = _required_text(creds, "SecretAccessKey")
    var token = _required_text(creds, "SessionToken")
    var e = aws_xml_child(creds, "Expiration")
    if e < 0:
        raise Error("the CreateSession answer has no <Expiration>")
    var expiry: Float64
    try:
        expiry = aws_xml_ts_of(creds.children[e], AWS_TS_ISO8601)
    except:
        raise Error("the CreateSession answer's <Expiration> is not an ISO 8601 time")
    return S3ExpressSession(
        AwsCredential(key^, secret^, token^), Int(expiry), account_key_id
    )


def s3express_create_session_target(
    rules: EndpointRuleSet,
    config: S3EndpointConfig,
    bucket: String,
    region: String,
) raises -> AwsSigningTarget:
    """Where CreateSession for `bucket` goes and how it is signed: S3's
    endpoint ruleset over `config`, with `Bucket` and
    `DisableS3ExpressSessionAuth` set as S3's model sets them for that
    operation. For a directory bucket that is the zonal endpoint and plain
    `sigv4` under the signing name `s3express`. Raises the ruleset's own
    message when it chooses no endpoint (a name that is not a directory
    bucket's, S3 Accelerate)."""
    var params = config.endpoint_params()
    params.set_string(String("Bucket"), bucket)
    params.set_bool(String("DisableS3ExpressSessionAuth"), True)
    var outcome = rules.resolve(params)
    if outcome.is_error:
        raise Error(
            String("objectstore_s3: the endpoint ruleset chose no endpoint for CreateSession: ")
            + outcome.error
        )
    return aws_signing_target(outcome.endpoint, region, String(S3_SERVICE))


def s3express_session_expired(res: HttpResult) -> Bool:
    """`res` is S3's refusal of a request signed with an expired session: an
    error status whose code is `S3EXPRESS_EXPIRED_SESSION_CODE`."""
    return aws_is_error_status(res.status) and aws_response_error_code(
        res
    ) == S3EXPRESS_EXPIRED_SESSION_CODE


trait S3ExpressSessionMaker:
    """What `S3ExpressSessions.session_for` needs from its caller: a new
    session for a bucket (CreateSession), and the time sessions are judged
    at, read after the slot's lock is taken. `S3Store` is one."""

    def create_s3express_session(
        mut self, bucket: String, account: AwsCredential
    ) raises -> S3ExpressSession:
        """A new session for `bucket`, CreateSession signed with
        `account`."""
        ...

    def s3express_now_unix_seconds(mut self) -> Int:
        """The time, in Unix seconds, a session's expiry is compared with."""
        ...


struct _S3ExpressSlot(Movable, Deinitable):
    """One bucket's session, and the lock its renewal holds."""

    var mutex: SpinMutex
    var session: Optional[S3ExpressSession]

    def __init__(out self):
        self.mutex = SpinMutex()
        self.session = None


struct _S3ExpressTable(Movable, Deinitable):
    """The slot of each bucket, and the lock that guards the list (never
    held while a slot's lock is taken)."""

    var mutex: SpinMutex
    var buckets: List[String]
    var slots: List[ArcPointer[_S3ExpressSlot]]

    def __init__(out self):
        self.mutex = SpinMutex()
        self.buckets = List[String]()
        self.slots = List[ArcPointer[_S3ExpressSlot]]()


struct S3ExpressSessions(Copyable, Movable, Deinitable):
    """The S3 Express sessions of every bucket, shared by every copy of this
    handle (module header)."""

    var _table: ArcPointer[_S3ExpressTable]

    def __init__(out self):
        """An empty cache."""
        self._table = ArcPointer[_S3ExpressTable](_S3ExpressTable())

    def _slot(mut self, bucket: String) -> ArcPointer[_S3ExpressSlot]:
        ref table = self._table[]
        table.mutex.lock()
        for i in range(len(table.buckets)):
            if table.buckets[i] == bucket:
                var found = table.slots[i].copy()
                table.mutex.unlock()
                return found^
        var made = ArcPointer[_S3ExpressSlot](_S3ExpressSlot())
        table.buckets.append(bucket)
        table.slots.append(made.copy())
        table.mutex.unlock()
        return made^

    def session_for[
        M: S3ExpressSessionMaker
    ](
        mut self, bucket: String, account: AwsCredential, mut maker: M
    ) raises -> AwsCredential:
        """The session credential to sign a request to `bucket` with: the
        cached one while it is fresh for `account` (module header), else a
        new one from `maker`, stored for every copy of this handle. One
        renewal per bucket is in flight; other callers for the bucket wait
        for it. Raises what `maker` raises."""
        var slot = self._slot(bucket)
        ref s = slot[]
        s.mutex.lock()
        try:
            if s.session:
                ref cur = s.session.value()
                var now = maker.s3express_now_unix_seconds()
                if (
                    cur.account_key_id == account.access_key_id
                    and now + S3EXPRESS_RENEW_BEFORE_SECONDS < cur.expiry_unix_seconds
                ):
                    var kept = cur.credential.copy()
                    s.mutex.unlock()
                    return kept^
            var made = maker.create_s3express_session(bucket, account)
            var cred = made.credential.copy()
            s.session = Optional[S3ExpressSession](made^)
            s.mutex.unlock()
            return cred^
        except e:
            s.mutex.unlock()
            raise e^

    def invalidate(mut self, bucket: String, session_token: String):
        """Forgets `bucket`'s session if it is still the one whose token is
        `session_token` (S3 refused it as expired), so the next
        `session_for` makes a new one. A session another caller already
        renewed is kept."""
        var slot = self._slot(bucket)
        ref s = slot[]
        s.mutex.lock()
        if s.session and s.session.value().credential.session_token == session_token:
            s.session = None
        s.mutex.unlock()
