# =============================================================================
# app_record/words.mojo -- the word lists: secret-looking names, cloud names,
#   reserved kind and setting names.
# =============================================================================
#
# A NAME IS SPLIT INTO WORDS at `_`, `-` and before an ASCII uppercase letter
# that follows an ASCII lowercase one, and each word is lowercased (ASCII):
# `client_secret`, `privateKey` and `DB-Password` each hold a secret-looking
# word. Nothing else splits: `client.secret` is one word.
#
# SECRET-LOOKING (docs/design/app_integration_framework.md, "What the registry
#   refuses as secret-looking"): one of the single words below, or one of the
#   adjacent pairs below. Plural and compound forms not listed do not count:
#   `max_tokens` and `tokenizer` hold none.
#
# CLOUD-LOOKING: a record says where an app is, never how it was deployed, so
#   nothing in it names a cloud provider or a cloud account. A name is
#   cloud-looking when it holds one of the single words below, or one of the
#   adjacent pairs below. Like the secret list, the list is exact: `laws` and
#   `clouds` hold none.
#
# Adding a word to either list is not additive (a stored record could start
# to fail), so the lists grow only with a migration that re-checks every
# stored version.
# =============================================================================


def _is_upper(c: UInt8) -> Bool:
    return c >= UInt8(ord("A")) and c <= UInt8(ord("Z"))


def _is_lower(c: UInt8) -> Bool:
    return c >= UInt8(ord("a")) and c <= UInt8(ord("z"))


def split_words(name: String) -> List[String]:
    """The words of `name`, lowercased, in order, with no empty word."""
    var words = List[String]()
    var current = List[UInt8]()
    var b = name.as_bytes()
    for i in range(len(b)):
        var c = b[i]
        if c == UInt8(ord("_")) or c == UInt8(ord("-")):
            if len(current) > 0:
                words.append(String(unsafe_from_utf8=Span(current)))
                current = List[UInt8]()
            continue
        if _is_upper(c) and i > 0 and _is_lower(b[i - 1]) and len(current) > 0:
            words.append(String(unsafe_from_utf8=Span(current)))
            current = List[UInt8]()
        if _is_upper(c):
            current.append(c + UInt8(32))
        else:
            current.append(c)
    if len(current) > 0:
        words.append(String(unsafe_from_utf8=Span(current)))
    # Only ASCII separators were removed and only ASCII letters changed, so
    # each word is well-formed UTF-8.
    return words^


def _secret_words() -> List[String]:
    var w = List[String]()
    w.append(String("apikey"))
    w.append(String("credential"))
    w.append(String("credentials"))
    w.append(String("passphrase"))
    w.append(String("passphrases"))
    w.append(String("passwd"))
    w.append(String("password"))
    w.append(String("passwords"))
    w.append(String("privatekey"))
    w.append(String("secret"))
    w.append(String("secrets"))
    w.append(String("token"))
    return w^


def _secret_pairs() -> List[String]:
    var w = List[String]()
    w.append(String("access key"))
    w.append(String("api key"))
    w.append(String("client secret"))
    w.append(String("private key"))
    return w^


def _cloud_words() -> List[String]:
    var w = List[String]()
    w.append(String("alibabacloud"))
    w.append(String("aliyun"))
    w.append(String("amazon"))
    w.append(String("amazonaws"))
    w.append(String("aws"))
    w.append(String("azure"))
    w.append(String("digitalocean"))
    w.append(String("gcloud"))
    w.append(String("gcp"))
    w.append(String("googlecloud"))
    w.append(String("ibmcloud"))
    return w^


def _cloud_pairs() -> List[String]:
    var w = List[String]()
    w.append(String("alibaba cloud"))
    w.append(String("cloud account"))
    w.append(String("cloud project"))
    w.append(String("cloud provider"))
    w.append(String("cloud subscription"))
    w.append(String("cloud tenant"))
    w.append(String("google cloud"))
    w.append(String("ibm cloud"))
    w.append(String("oracle cloud"))
    return w^


def _contains(list: List[String], s: String) -> Bool:
    for i in range(len(list)):
        if list[i] == s:
            return True
    return False


def _holds(name: String, words: List[String], pairs: List[String]) -> Bool:
    var parts = split_words(name)
    for i in range(len(parts)):
        if _contains(words, parts[i]):
            return True
        if i + 1 < len(parts) and _contains(pairs, parts[i] + " " + parts[i + 1]):
            return True
    return False


def is_secret_looking(name: String) -> Bool:
    """True when `name` holds a secret-looking word or pair."""
    return _holds(name, _secret_words(), _secret_pairs())


def is_cloud_looking(name: String) -> Bool:
    """True when `name` holds a cloud provider's or a cloud account's word or
    pair."""
    return _holds(name, _cloud_words(), _cloud_pairs())


# The kind name the registry publishes for every app.
comptime RESERVED_KIND_NAME: StaticString = "health"


def _reserved_settings() -> List[String]:
    # The flags of the framework library, with `_` for `-`, then those of
    # `http_auth`, which the library configures itself.
    var w = List[String]()
    w.append(String("accept_typ"))
    w.append(String("app_id"))
    w.append(String("audience"))
    w.append(String("copy_claim"))
    w.append(String("credential_key_ref"))
    w.append(String("help"))
    w.append(String("issuer"))
    w.append(String("issuer_url"))
    w.append(String("jwks_alg"))
    w.append(String("jwks_max_stale"))
    w.append(String("jwks_url"))
    w.append(String("leeway_s"))
    w.append(String("max_ttl"))
    w.append(String("notifications_url"))
    w.append(String("registry_url"))
    w.append(String("relay_url"))
    w.append(String("trust_anchor"))
    w.append(String("version"))
    return w^


def is_reserved_setting(name: String) -> Bool:
    """True when `name` is the setting form of a flag the framework library or
    `http_auth` owns."""
    return _contains(_reserved_settings(), name)
