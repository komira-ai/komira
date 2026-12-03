# =============================================================================
# authz_live/decision_cache.mojo: the app's decision cache. What an app may
#   remember of an allow the login service gave it, for how long, and under
#   which key.
# =============================================================================
#
# The identity token says only who the caller is; every permission is asked
# live. To save a round trip on each request, an app may remember an ALLOW
# for a short time. This cache holds those allows and nothing else.
#
# THE BOUND. A revoked permission stops working within 300 seconds of the
# app's last recorded allow. Nothing is pushed to the app when a permission
# is revoked: the bound comes from this cache alone. So:
#
#   * `AUTHZ_DECISION_CACHE_TTL_S` (300) is a constant. `record_allow` takes
#     no lifetime and nothing sets one: a configurable lifetime is one that
#     gets raised during an incident, which is when a revocation has to land.
#   * An entry is served only while
#
#         recorded_at <= now < min(recorded_at + 300, credential_exp)
#
#     The upper end is the smaller of the lifetime and the user token's own
#     `exp`. The token's clock starts at its `iat` and the entry's when the app
#     happens to ask, so two 300-second lifetimes are not the same interval:
#     without the clamp an entry recorded in a token's last second would
#     serve an allow for 299 seconds after the token expired, and a cache hit
#     authenticates nothing (the login service is not asked). `credential_exp`
#     sits inside a `min`, so it can only shorten a window, never lengthen it.
#   * The lower end (`now >= recorded_at`) keeps a clock stepped backwards
#     from making old entries live again. Such an entry is declined, not
#     deleted: the clock is what is in doubt, so a bad reading must not flush
#     the cache.
#   * An allow whose window is empty on arrival (`credential_exp <= now`) is
#     not written at all: a dead entry would still take a slot and could
#     evict a live one.
#   * Recording a key again restarts its window from the fresh answer and
#     re-applies the clamp, so asking again with one token never carries the
#     entry past that token's `exp`.
#
# ALLOWS ONLY. There is no `record_deny`, and an unavailable answer (a 503, a
# 401, a timeout, a reply that cannot be read) is never written and never
# makes an expired entry servable. A cached deny would delay a new
# permission (asked, denied, given, asked again) by up to 300 seconds; a
# cached failure would turn an outage of the login service into an allow.
#
# THE KEY. `(credential fingerprint, resource type, resource id, action,
# scope)`, compared field by field. The fingerprint is the SHA-256 (lower-case
# hex) of the exact user token, never a principal the token claims: the app
# does not verify user tokens, the login service does, so a key on a claimed
# `sub` would let a forged token naming someone else hit that person's allow
# without the login service ever seeing it. A forged or altered token is
# other bytes, so another key, so a miss and a live call. Each of the other
# parts is in the key so one allow never answers another question: a `read`
# is not a `delete`, one resource is not its whole type, one type is not
# another, and an allow inside one scope is not an allow outside it.
#
# BOUNDED, PER CREDENTIAL. At most `AUTHZ_DECISION_CACHE_MAX_CREDENTIALS`
# (512) credentials, each with at most
# `AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL` (64) entries. Entries are
# evicted only from their own credential's bucket, so a caller asking about
# many resources evicts only its own entries. When a new credential needs a
# bucket and all are taken, buckets with no unexpired entry go first, then
# the least recently used one. Eviction only ever costs a round trip: a miss
# is a live call, which returns the current answer.
#
# Not safe to share between threads; a worker holds its own cache. Lookup is
# a linear scan of at most 512 fingerprints and then 64 entries.
#
# ENCAPSULATION: `String`, `AuthzCheckRequest` and `Int64` in; `Bool` and
# `Int` out. No pointer crosses this file's API; the buckets are owned
# `List`s of owned values.
# =============================================================================

from crypto import hex_lower_array_32, sha256_string

from authz_live.authz_check import AuthzCheckRequest


# How long an allow may be served, in seconds. Fixed.
comptime AUTHZ_DECISION_CACHE_TTL_S: Int64 = 300
# How many credentials may hold a bucket.
comptime AUTHZ_DECISION_CACHE_MAX_CREDENTIALS: Int = 512
# How many allows one credential may hold.
comptime AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL: Int = 64


def credential_fingerprint(user_token: String) -> String:
    """The cache's key for a credential: the lower-case hex SHA-256 of its
    exact bytes. It proves nothing about the token; it only keeps two
    different tokens apart."""
    return hex_lower_array_32(sha256_string(user_token))


struct _Decision(Copyable, Movable):
    """One recorded allow: the question and the window it may be served in.
    Its presence is the allow; there is no field that could say deny."""

    var question: AuthzCheckRequest
    var recorded_at: Int64
    var expires_at: Int64

    def __init__(
        out self,
        question: AuthzCheckRequest,
        recorded_at: Int64,
        credential_exp: Int64,
    ):
        self.question = question.copy()
        self.recorded_at = recorded_at
        self.expires_at = recorded_at + AUTHZ_DECISION_CACHE_TTL_S
        if credential_exp < self.expires_at:
            self.expires_at = credential_exp

    def is_live_at(self, now: Int64) -> Bool:
        """Inside the window: `recorded_at <= now < expires_at`."""
        return now >= self.recorded_at and now < self.expires_at

    def is_expired_at(self, now: Int64) -> Bool:
        """Past the window's upper end, for good. Narrower than `not
        is_live_at`: a clock behind `recorded_at` is not expiry."""
        return now >= self.expires_at


struct _CredentialBucket(Copyable, Movable):
    """Every allow recorded for one credential fingerprint."""

    var fingerprint: String
    var entries: List[_Decision]
    # When the bucket was last read or written: the order of the outer LRU.
    var touched_at: Int64

    def __init__(out self, fingerprint: String, touched_at: Int64):
        self.fingerprint = fingerprint.copy()
        self.entries = List[_Decision]()
        self.touched_at = touched_at

    def purge_expired(mut self, now: Int64):
        var i = len(self.entries) - 1
        while i >= 0:
            if self.entries[i].is_expired_at(now):
                _ = self.entries.pop(i)
            i -= 1

    def has_unexpired(self, now: Int64) -> Bool:
        for i in range(len(self.entries)):
            if not self.entries[i].is_expired_at(now):
                return True
        return False

    def evict_earliest_expiry(mut self):
        """Drop the entry with the least time left. Called only on a full
        bucket."""
        var victim = 0
        for i in range(1, len(self.entries)):
            if self.entries[i].expires_at < self.entries[victim].expires_at:
                victim = i
        _ = self.entries.pop(victim)


struct AuthzDecisionCache(Movable):
    """A bounded, per-credential cache of allows, each served for at most
    300 seconds and never past its credential's `exp` (see the file
    header)."""

    var _buckets: List[_CredentialBucket]

    def __init__(out self):
        self._buckets = List[_CredentialBucket]()

    def _find(self, fingerprint: String) -> Int:
        for i in range(len(self._buckets)):
            if self._buckets[i].fingerprint == fingerprint:
                return i
        return -1

    def allowed_at(
        mut self, fingerprint: String, question: AuthzCheckRequest, now: Int64
    ) -> Bool:
        """True only when an allow for exactly this fingerprint and question
        is recorded and `now` is inside its window. Anything else (another
        credential, another question, an expired entry, a clock behind the
        entry, an empty cache) is False: ask the login service. An expired
        entry found here is dropped; one the clock is merely behind is
        kept."""
        var b = self._find(fingerprint)
        if b < 0:
            return False
        for i in range(len(self._buckets[b].entries)):
            if not self._buckets[b].entries[i].question.same_question(
                question
            ):
                continue
            if self._buckets[b].entries[i].is_live_at(now):
                self._buckets[b].touched_at = now
                return True
            if self._buckets[b].entries[i].is_expired_at(now):
                _ = self._buckets[b].entries.pop(i)
            return False
        return False

    def record_allow(
        mut self,
        fingerprint: String,
        question: AuthzCheckRequest,
        now: Int64,
        credential_exp: Int64,
    ):
        """Remember that the login service allowed `question` for the
        credential `fingerprint` at `now`, until `min(now + 300,
        credential_exp)`. `credential_exp` is the `exp` of that same
        credential. Writes nothing when `credential_exp <= now`."""
        if credential_exp <= now:
            return
        var b = self._find(fingerprint)
        if b < 0:
            self._make_room(now)
            self._buckets.append(_CredentialBucket(fingerprint, now))
            b = len(self._buckets) - 1
        self._buckets[b].touched_at = now
        self._buckets[b].purge_expired(now)
        for i in range(len(self._buckets[b].entries)):
            if self._buckets[b].entries[i].question.same_question(question):
                self._buckets[b].entries[i] = _Decision(
                    question, now, credential_exp
                )
                return
        if (
            len(self._buckets[b].entries)
            >= AUTHZ_DECISION_CACHE_MAX_ENTRIES_PER_CREDENTIAL
        ):
            self._buckets[b].evict_earliest_expiry()
        self._buckets[b].entries.append(
            _Decision(question, now, credential_exp)
        )

    def _make_room(mut self, now: Int64):
        """Free a bucket for a new credential when all are taken: first every
        bucket with no unexpired entry, then, if none was, the least recently
        used."""
        if len(self._buckets) < AUTHZ_DECISION_CACHE_MAX_CREDENTIALS:
            return
        var i = len(self._buckets) - 1
        while i >= 0:
            if not self._buckets[i].has_unexpired(now):
                _ = self._buckets.pop(i)
            i -= 1
        if len(self._buckets) < AUTHZ_DECISION_CACHE_MAX_CREDENTIALS:
            return
        var victim = 0
        for k in range(1, len(self._buckets)):
            if self._buckets[k].touched_at < self._buckets[victim].touched_at:
                victim = k
        _ = self._buckets.pop(victim)

    def bucket_count(self) -> Int:
        """How many credentials hold a bucket, live or not: the memory the
        outer bound limits."""
        return len(self._buckets)

    def entry_count_for(self, fingerprint: String, now: Int64) -> Int:
        """How many allows of one credential could be served at `now`. An
        expired entry still in memory is not counted."""
        var b = self._find(fingerprint)
        if b < 0:
            return 0
        var live = 0
        for i in range(len(self._buckets[b].entries)):
            if self._buckets[b].entries[i].is_live_at(now):
                live += 1
        return live
