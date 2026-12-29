# =============================================================================
# app_registry/ports.mojo -- what a Retire passes on, and to whom.
# =============================================================================
#
# A Retire stores the retired version first and then passes it on through two
# ports (docs/design/app_integration_framework.md, "Retire"):
#
#   * `IssuerPort`: the environment's issuer, the login service, stops
#     minting identity and service tokens for the app;
#   * `NotificationPort`: the notification service resolves the app's live
#     notifications with the note `app retired`.
#
# Both calls are idempotent: a store calls them again, through
# `pass_on_retired`, until both have succeeded once. An implementation raises
# when its service did not take the call. The issuer and the notification
# service implement these; the store's tests use fakes.
# =============================================================================

from db import Uuid

from app_registry.envelope import AppKey


trait IssuerPort:
    """The issuer side of a Retire."""

    def disable_app(mut self, app_id: Uuid, key: AppKey) raises:
        """Stop minting tokens for the app. Raises when the issuer did not
        take the call; a repeat is harmless."""
        ...


trait NotificationPort:
    """The notification side of a Retire."""

    def resolve_app_notifications(mut self, app_id: Uuid, key: AppKey) raises:
        """Resolve every live notification of the app with the note `app
        retired`. Raises when the service did not take the call; a repeat is
        harmless."""
        ...


def pass_on[I: IssuerPort, N: NotificationPort](mut issuer: I, mut notifier: N, app_id: Uuid, key: AppKey) -> Optional[String]:
    """Run both ports, the issuer first; None when both took the call,
    otherwise the first one's error text (the second is then not called)."""
    try:
        issuer.disable_app(app_id, key)
        notifier.resolve_app_notifications(app_id, key)
    except e:
        return Optional[String](String(e))
    return Optional[String]()
