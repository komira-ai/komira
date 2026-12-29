# =============================================================================
# src/relay/relay_service.mojo
#   `Relay`: the connection table, the ledger of spent tickets, the issuer's
#   keys and the clock, behind the two things that step it: the connect
#   admission of the WebSocket listener and the admin requests of the HTTP
#   listener.
# =============================================================================
#
# One `Relay` value is the whole relay process's state. It is all in memory
# and all rebuilt without help after a restart (docs/design/environment_relay.md,
# section 7): clients reconnect with new tickets, and a ticket spent before
# the restart is refused by `issued_before_start`, so the ledger need not
# survive. Nothing it holds is a signing key.
#
# `admit(head)` answers a connect request's head with section 4.3's checks in
# order:
#   0  the start window: for the first `leeway` seconds after the relay
#      started every connect gets 503 `relay_starting`, with `Retry-After` the
#      seconds left;
#   1-3  the request (ws_handshake.parse_connect): 400 `bad_upgrade`; 426 with
#      `Sec-WebSocket-Version: 13`; 401 `ticket_missing`;
#   4-8  the ticket (relay_ticket.check_ticket): 401 with its code;
#   9  the ledger: 401 `ticket_reused`, or 503 `relay_full` with
#      `Retry-After: 5` when it is full. A ticket is spent here, so one that
#      fails a later check stays spent.
#
# `Relay` is `http_server`'s `RequestDispatcher` for the admin listener:
# `dispatch` is `handle_admin` (relay_admin) at the clock's time. The relay
# is stepped from one thread: the caller interleaves `serve_one_iteration`
# (relay_serve) on the WebSocket listener with the HTTP server's dispatch
# step on the admin listener, both passed the same `Relay`.
#
# The issuer's keys come in as a `jose` `JwsVerifier` pinned to the issuer's
# one algorithm; fetching and refreshing them is the caller's.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_auth import AuthClock
from http_core.codec import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher
from jose import JOSE_MAX_TTL_S, JWT_TYP_AT_JWT, ClaimPolicy, JwsVerifier

from .relay_admin import handle_admin as _answer_admin
from .relay_core import RelayRegistry
from .relay_ticket import (
    RELAY_DEFAULT_MAX_TICKET_IDS,
    TICKET_MAX_BYTES,
    Ticket,
    TicketLedger,
    TicketPolicy,
    check_ticket,
)
from .ws_handshake import parse_connect


@fieldwise_init
struct Admission(Movable):
    """The answer to a connect request. When `ticket` is set the request is
    admitted and `sec_key` is its `Sec-WebSocket-Key`; otherwise
    `status_line` (`401 Unauthorized`), `code` (the response body) and
    `extra_header` (a header line without CRLF, or "") are the refusal."""

    var status_line: String
    var code: String
    var extra_header: String
    var sec_key: String
    var ticket: Optional[Ticket]


def _refusal(
    status_line: String, code: String, extra_header: String = ""
) -> Admission:
    return Admission(
        status_line.copy(),
        code.copy(),
        extra_header.copy(),
        String(""),
        Optional[Ticket](),
    )


struct Relay[C: AuthClock](Movable, RequestDispatcher):
    """The relay process's state (see the file header). `C` is the clock:
    `SystemAuthClock` in a server, a `FixedAuthClock` in a test."""

    var _reg: RelayRegistry
    var _ledger: TicketLedger
    var _verifier: JwsVerifier
    var _policy: TicketPolicy
    var _token_policy: ClaimPolicy
    var _clock: Self.C
    var _started_at: Int64

    def __init__(
        out self,
        policy: TicketPolicy,
        var verifier: JwsVerifier,
        var clock: Self.C,
        max_ticket_ids: Int = RELAY_DEFAULT_MAX_TICKET_IDS,
    ) raises:
        """A relay that starts now by `clock`, checking tickets and service
        tokens with `verifier` (the issuer's key set) against `policy`, and
        holding at most `max_ticket_ids` spent ticket ids. Raises when the
        clock reads a negative time."""
        self._started_at = clock.now_unix_seconds()
        self._token_policy = ClaimPolicy(
            issuer=policy.issuer,
            audience=policy.audience,
            accept_typ=JWT_TYP_AT_JWT,
            now=self._started_at,
            leeway_s=policy.leeway_s,
            max_ttl_s=JOSE_MAX_TTL_S,
        )
        self._reg = RelayRegistry()
        self._ledger = TicketLedger(max_ticket_ids)
        self._verifier = verifier^
        self._policy = policy.copy()
        self._clock = clock^

    def registry(ref self) -> ref [self._reg] RelayRegistry:
        """The connection table."""
        return self._reg

    def started_at(self) -> Int64:
        """When the relay started, in Unix seconds by its clock."""
        return self._started_at

    def now(mut self) -> Int64:
        """The clock's time."""
        return self._clock.now_unix_seconds()

    def spent_ticket_count(self) -> Int:
        """How many spent ticket ids the ledger holds."""
        return len(self._ledger)

    def admit(mut self, head: String) -> Admission:
        """Answer a connect request's head (see the file header)."""
        var now = self._clock.now_unix_seconds()
        var opens_at = self._started_at + self._policy.leeway_s
        if now < opens_at:
            return _refusal(
                "503 Service Unavailable",
                "relay_starting",
                String("Retry-After: ") + String(opens_at - now),
            )
        var req = parse_connect(head, TICKET_MAX_BYTES)
        if req.code == "bad_upgrade":
            return _refusal("400 Bad Request", req.code)
        if req.code == "bad_version":
            return _refusal(
                "426 Upgrade Required", req.code, "Sec-WebSocket-Version: 13"
            )
        if req.code != "ok":
            return _refusal("401 Unauthorized", req.code)
        var outcome = check_ticket(
            req.ticket, self._verifier, self._policy, now, self._started_at
        )
        if not outcome.ok():
            return _refusal("401 Unauthorized", outcome.code)
        ref ticket = outcome.ticket.value()
        var spent = self._ledger.spend(
            ticket.jti, ticket.exp + self._policy.leeway_s, now
        )
        if spent == "ticket_reused":
            return _refusal("401 Unauthorized", spent)
        if spent != "ok":
            return _refusal("503 Service Unavailable", spent, "Retry-After: 5")
        return Admission(
            String("101 Switching Protocols"),
            String("ok"),
            String(""),
            req.sec_key.copy(),
            Optional[Ticket](ticket.copy()),
        )

    def handle_admin(mut self, req: HttpRequest) -> HttpResponse:
        """Answer one admin request at the clock's time."""
        var now = self._clock.now_unix_seconds()
        return _answer_admin(
            self._reg, req, self._verifier, self._token_policy, now
        )

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        """The admin listener's dispatch: `handle_admin`. Never raises."""
        return self.handle_admin(req)
