"""`komira_secret_store_conformance`: the secret stores of komira that talk to
a service, used through secret_store's `SecretStore` trait.

Test-only; nothing depends on it. The module has no code of its own. Its test
cannot live in secret_store: a package's tests may not depend on a package
that depends on it, and every store depends on secret_store. Each case of
tests/ resolves a handle with code generic over `[S: SecretStore]`, over
`ScriptedConnector`: no socket, no DNS, no service.
"""
