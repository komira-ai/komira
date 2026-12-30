# =============================================================================
# oci_pull.mojo — a verified pull from one repository of a registry.
# =============================================================================
#
# `OciPuller[T]` reads an image pinned by its digest:
#
#   * `fetch_manifest` GETs the manifest by digest and takes it only when its
#     bytes hash to that digest and it passes the rules of its kind
#     (`oci_pull_manifest.mojo`). When the kind selects a platform and the pin
#     names an image index or a Docker manifest list, the one manifest the
#     index lists for the platform is fetched by its own digest and checked
#     the same way;
#   * `fetch_config` reads the config whole (it is at most
#     `PULL_MAX_CONFIG_BYTES`), checks its size and digest, and refuses a
#     config that states another platform;
#   * `fetch_blob` streams a layer into a file through an `OciBlobReceiver`:
#     every piece is counted and hashed as it arrives, and the file gets its
#     name only once the whole blob has its declared size and digest. A blob
#     that fails is never at its path.
#
# BEARER SIGN-IN. A request answered 401 with a `WWW-Authenticate: Bearer`
# challenge is answered once: the puller asks the challenge's realm for a
# token (scope: the challenge's, or `repository:<name>:pull`) and sends the
# request again with it; the token is kept for the requests that follow. A
# second 401 is refused: the registry refused the token it issued. A 401 from
# a redirect target on another host is a refusal, never a challenge. The realm
# must be an https URL. The caller's `realm_credentials` go to the token
# request only, and only when the realm is on the registry's own host: a
# realm elsewhere is asked anonymously, and a manifest or blob request
# carries only the token.
#
# REDIRECTS. A GET follows up to `MAX_REDIRECT_HOPS` redirects, refusing a
# plaintext or unreadable `Location` as the copier does; the token goes only
# to a hop on the registry's own host. The token request does not follow
# redirects.
#
# RUNTIME. Every request runs on the reactor the caller passes to the call;
# the puller starts no runtime of its own.
#
# Owned String / List fields and the transport. No pointer, no wildcard
# origin.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_core.codec.types import HTTP_METHOD_GET
from http_client.redirect_policy import (
    MAX_REDIRECT_HOPS,
    carries_credential,
    is_authorization_header,
    is_redirect_status,
    resolve_redirect_location,
)

from .oci_auth import OciAuth
from .oci_bearer import BearerChallenge, parse_bearer_challenge, query_escape, token_from_answer
from .oci_blob_receiver import OciBlobReceiver
from .oci_copy import _body_hint, _resolve_redirect_or_raise
from .oci_digest import digest_of_bytes, validate_digest_format
from .oci_pull_manifest import (
    PULL_MAX_MANIFEST_BYTES,
    OciBlobDescriptor,
    OciPulledManifest,
    OciPullKind,
    check_config_platform,
    names_index,
    parse_pulled_manifest,
    select_index_platform,
)
from .oci_ref import manifest_accept_header
from .oci_transport import OciRequest, OciResponse, OciTransport


struct OciPuller[T: OciTransport](Movable, Deinitable):
    """Pulls from the repository `repository` of the registry `registry`
    through the transport `T`. See the file header."""

    var _transport: Self.T
    var _registry: String
    var _repository: String
    var _realm_credentials: OciAuth
    var _token: String
    # The host that gave the last answer of `_follow`: a challenge is answered
    # only when it is the registry's own.
    var _last_host: String

    def __init__(
        out self,
        var transport: Self.T,
        var registry: String,
        var repository: String,
        var realm_credentials: OciAuth,
    ) raises:
        """A puller of `registry`/`repository`. `realm_credentials` go to the
        registry's own token realm and nowhere else (`OciAuth.none()` to ask
        anonymously). Raises when the registry or the repository is empty."""
        if registry.byte_length() == 0 or repository.byte_length() == 0:
            raise Error(String("oci pull: a pull names a registry and a repository"))
        self._transport = transport^
        self._registry = registry^
        self._repository = repository^
        self._realm_credentials = realm_credentials^
        self._token = String("")
        self._last_host = String("")

    def transport(ref self) -> ref [self._transport] Self.T:
        """The transport, for a test to read what was sent."""
        return self._transport

    def fetch_manifest[
        RT: Runtime
    ](
        mut self, digest: String, kind: OciPullKind, mut reactor: Reactor[RT.Sink]
    ) raises -> OciPulledManifest:
        """The image manifest `digest` pins, or the one an index it pins lists
        for `kind.platform` when `kind.select_from_index`, read on the
        caller's `reactor`. Raises naming the first check that fails."""
        validate_digest_format(digest, String("the pinned manifest digest"))
        var bytes = self._manifest_bytes[RT](digest, reactor)
        if kind.select_from_index and names_index(bytes):
            var child = select_index_platform(bytes, digest, kind)
            var child_bytes = self._manifest_bytes[RT](child, reactor)
            var picked = parse_pulled_manifest(child_bytes, child, kind)
            picked.index_digest = digest.copy()
            return picked^
        return parse_pulled_manifest(bytes, digest, kind)

    def fetch_config[
        RT: Runtime
    ](
        mut self,
        manifest: OciPulledManifest,
        kind: OciPullKind,
        mut reactor: Reactor[RT.Sink],
    ) raises -> List[UInt8]:
        """The config `manifest` names, read on the caller's `reactor`,
        checked against its size and digest, and refused when it states
        another platform than `kind`'s."""
        var none = Optional[OciBlobReceiver]()
        var response = self._get[RT](
            self._blob_path(manifest.config.digest), String(""), none, reactor
        )
        var bytes = response.take_body()
        if len(bytes) != manifest.config.size:
            raise Error(
                String("oci pull: the config ")
                + manifest.config.digest
                + String(" is ")
                + String(len(bytes))
                + String(" bytes; its descriptor declares ")
                + String(manifest.config.size)
            )
        var actual = digest_of_bytes(Span(bytes))
        if actual != manifest.config.digest:
            raise Error(
                String("oci pull: the config ")
                + manifest.config.digest
                + String(" was served as bytes that hash to ")
                + actual
            )
        check_config_platform(bytes, kind)
        return bytes^

    def fetch_blob[
        RT: Runtime
    ](
        mut self, blob: OciBlobDescriptor, path: String, mut reactor: Reactor[RT.Sink]
    ) raises:
        """Stream the blob `blob` into the file `path`, read on the caller's
        `reactor`. Returns once the file
        holds exactly the blob; raises otherwise, and then nothing is at
        `path` (an existing file there is refused before any request)."""
        var receiver = OciBlobReceiver(blob, path.copy())
        var sink = Optional[OciBlobReceiver](receiver^)
        try:
            _ = self._get[RT](self._blob_path(blob.digest), String(""), sink, reactor)
            sink.value().finish()
        except e:
            sink.value().abandon()
            raise e^

    # -------------------------------------------------------------------------
    # The requests.
    # -------------------------------------------------------------------------

    def _blob_path(self, digest: String) -> String:
        return String("/v2/") + self._repository + String("/blobs/") + digest

    def _manifest_bytes[
        RT: Runtime
    ](mut self, digest: String, mut reactor: Reactor[RT.Sink]) raises -> List[UInt8]:
        var none = Optional[OciBlobReceiver]()
        var path = String("/v2/") + self._repository + String("/manifests/") + digest
        var response = self._get[RT](path, manifest_accept_header(), none, reactor)
        if len(response.body) > PULL_MAX_MANIFEST_BYTES:
            raise Error(
                String("oci pull: the manifest ")
                + digest
                + String(" is above the limit of ")
                + String(PULL_MAX_MANIFEST_BYTES)
                + String(" bytes")
            )
        return response.take_body()

    def _get[
        RT: Runtime
    ](
        mut self,
        path: String,
        accept: String,
        mut sink: Optional[OciBlobReceiver],
        mut reactor: Reactor[RT.Sink],
    ) raises -> OciResponse:
        """GET `path` from the registry, answering one Bearer challenge, and
        return the 2xx answer; raises for any other status."""
        for attempt in range(2):
            var request = OciRequest(HTTP_METHOD_GET, self._registry.copy(), path.copy())
            if accept.byte_length() > 0:
                request.with_header(String("accept"), accept.copy())
            request.with_bearer(self._token)
            var response = self._follow[RT](request^, sink, reactor)
            if response.status != 401 or self._last_host != self._registry:
                if response.status < 200 or response.status >= 300:
                    raise Error(
                        String("oci pull: GET ")
                        + self._registry
                        + path
                        + String(" (last answered by ")
                        + self._last_host
                        + String(") answered ")
                        + String(response.status)
                        + _body_hint(response)
                    )
                return response^
            if attempt == 1:
                break
            var challenge = response.header(String("www-authenticate"))
            if challenge.byte_length() == 0:
                raise Error(
                    String("oci pull: GET ")
                    + self._registry
                    + path
                    + String(" answered 401 with no WWW-Authenticate")
                )
            self._token = self._fetch_token[RT](parse_bearer_challenge(challenge), reactor)
        raise Error(
            String("oci pull: GET ")
            + self._registry
            + path
            + String(": the registry refused the token it issued")
        )

    def _hop[
        RT: Runtime
    ](
        mut self,
        var request: OciRequest,
        mut sink: Optional[OciBlobReceiver],
        mut reactor: Reactor[RT.Sink],
    ) raises -> OciResponse:
        if sink:
            return self._transport.fetch_into[RT](request^, sink.value(), reactor)
        return self._transport.send[RT](request^, reactor)

    def _follow[
        RT: Runtime
    ](
        mut self,
        var request: OciRequest,
        mut sink: Optional[OciBlobReceiver],
        mut reactor: Reactor[RT.Sink],
    ) raises -> OciResponse:
        """Send `request` and follow its redirects. The token is sent again
        only to a hop on the original request's host."""
        var original = request.copy()
        var response = self._hop[RT](request^, sink, reactor)
        var host = original.registry.copy()
        var hops = 0
        while is_redirect_status(response.status):
            if hops >= MAX_REDIRECT_HOPS:
                raise Error(
                    String("oci pull: GET ")
                    + original.registry
                    + original.path
                    + String(" was redirected more than ")
                    + String(MAX_REDIRECT_HOPS)
                    + String(" times")
                )
            hops += 1
            var target = _resolve_redirect_or_raise(host, response.header(String("location")))
            var next = OciRequest(HTTP_METHOD_GET, target.host.copy(), target.path.copy())
            for i in range(len(original.header_names)):
                if is_authorization_header(original.header_names[i]):
                    continue
                next.with_header(
                    String(original.header_names[i]), String(original.header_values[i])
                )
            if carries_credential(original.registry, target.host):
                next.with_bearer(self._token)
            host = target.host.copy()
            response = self._hop[RT](next^, sink, reactor)
        self._last_host = host^
        return response^

    def _fetch_token[
        RT: Runtime
    ](
        mut self, challenge: BearerChallenge, mut reactor: Reactor[RT.Sink]
    ) raises -> String:
        """Ask the challenge's realm for a pull token (file header)."""
        var realm = challenge.realm.copy()
        var fragment = realm.find(String("#")).or_else(-1)
        if fragment >= 0:
            var before = String(realm[byte=:fragment])
            realm = before^
        if not realm.startswith(String("https://")):
            raise Error(
                String("oci pull: the token realm '")
                + realm
                + String("' is not an https URL")
            )
        var target = resolve_redirect_location(self._registry, realm)
        if not target.is_resolved():
            raise Error(
                String("oci pull: the token realm '")
                + realm
                + String("' has no host or no path")
            )
        var path = target.path.copy()
        if path.find(String("?")).or_else(-1) >= 0:
            path += String("&")
        else:
            path += String("?")
        if challenge.service:
            path += String("service=") + query_escape(challenge.service.value()) + String("&")
        var scope = String("repository:") + self._repository + String(":pull")
        if challenge.scope:
            scope = challenge.scope.value().copy()
        path += String("scope=") + query_escape(scope)
        var request = OciRequest(HTTP_METHOD_GET, target.host.copy(), path^)
        if target.host == self._registry:
            self._realm_credentials.apply(request)
        var response = self._transport.send[RT](request^, reactor)
        if response.status < 200 or response.status >= 300:
            raise Error(
                String("oci pull: the token realm on ")
                + target.host
                + String(" answered ")
                + String(response.status)
            )
        return token_from_answer(response.body)
