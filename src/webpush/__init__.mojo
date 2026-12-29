"""`webpush`: Web Push message encryption, and sending as a push provider.

  - content_coding.mojo  the "aes128gcm" HTTP content coding (RFC 8188):
                         header, key and nonce derivation, one-record
                         encryption, multi-record decryption
  - message.mojo         Web Push message encryption (RFC 8291) on P-256
                         ECDH: `webpush_encrypt` (a fresh salt and sender
                         key per message), `webpush_encrypt_with` (the
                         salt and sender key from a `WebPushRandomness`),
                         `webpush_decrypt` (the user agent's side)
  - vapid.mojo           the application server's identity (VAPID, RFC
                         8292): `VapidKey` (the P-256 key pair, its ES256
                         token and `Authorization` header),
                         `vapid_audience`, `check_vapid_subject`, the
                         `VapidClock` trait and `SystemVapidClock`
  - provider.mojo        sending (RFC 8030): `WebPushProvider`, the
                         push_provider seam's Web Push transport, with
                         `WebPushSubscription` (a credential read and
                         checked), `WebPushEndpoints` and `webpush_outcome`
                         (2xx ACCEPTED, 404 and 410 DEAD, else TRANSIENT);
                         each send runs on its caller's reactor, and
                         `WebPushOnReactor` binds a provider to one for a
                         `ProviderRegistry`
"""

from .content_coding import (
    Aes128GcmHeader,
    Aes128GcmKeys,
    aes128gcm_decrypt,
    aes128gcm_encrypt,
    aes128gcm_keys,
    aes128gcm_parse_header,
)
from .message import (
    AUTH_SECRET_SIZE,
    MAX_PLAINTEXT_SIZE,
    PUBLIC_KEY_SIZE,
    RECORD_SIZE,
    SystemWebPushRandomness,
    WebPushRandomness,
    p256_public_key,
    webpush_decrypt,
    webpush_encrypt,
    webpush_encrypt_with,
    webpush_ikm,
)
from .provider import (
    WEBPUSH_CONTENT_ENCODING,
    WEBPUSH_CONTENT_TYPE,
    WEBPUSH_PORT,
    WEBPUSH_TTL_SECONDS,
    WEBPUSH_URGENCY,
    WebPushEndpoints,
    WebPushOnReactor,
    WebPushProvider,
    WebPushSubscription,
    webpush_outcome,
)
from .vapid import (
    VAPID_TOKEN_LIFETIME_SECONDS,
    SystemVapidClock,
    VapidClock,
    VapidKey,
    check_vapid_subject,
    vapid_audience,
)
