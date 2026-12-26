# =============================================================================
# src/http_core/tests/test_cov_tls_ffi_wrappers.mojo
# =============================================================================
#
# The thin s2n wrappers of tls/ffi.mojo that the safe surface does not call,
# and PeerKeyUpdate's constructor. Each wrapper is driven on a real config
# (a NULL config is not driven: some of these calls dereference it):
#
#   * s2n_config_set_session_state_lifetime: accepted on a config;
#   * s2n_config_set_verify_host_callback: accepted with no callback;
#   * s2n_config_set_protocol_preferences: one-protocol lists are accepted and
#     a protocol of 256 bytes, one past the extension's limit, is refused;
#   * s2n_cleanup: the per-thread release returns success;
#   * PeerKeyUpdate(value).raw() hands the value back, and values compare.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from http_core.tls import PeerKeyUpdate, tls_init
from http_core.tls.ffi import (
    S2N_FAILURE,
    S2N_KEY_UPDATE_NOT_REQUESTED,
    S2N_KEY_UPDATE_REQUESTED,
    S2N_SUCCESS,
    S2nBytePtr,
    S2nOpaquePtr,
    _S2N_FFI_ORIGIN,
    s2n_cleanup,
    s2n_config_free,
    s2n_config_new,
    s2n_config_set_protocol_preferences,
    s2n_config_set_session_state_lifetime,
    s2n_config_set_verify_host_callback,
)
from http_core.tls.s2n_shim import _null_ptr


def _null() -> S2nOpaquePtr:
    return _null_ptr[NoneType, _S2N_FFI_ORIGIN]()


def _set_protocols(config: S2nOpaquePtr, protocol: String) -> Int32:
    var text = protocol.copy()
    # SAFETY: `text` is a local String, alive across the synchronous call; its
    # bytes are NUL-terminated and s2n copies them into its config before
    # returning. `argv` holds the one pointer and is alive for the call too.
    var bytes = text.as_bytes()
    var argv = List[S2nBytePtr]()
    argv.append(
        bytes.unsafe_ptr()
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[_S2N_FFI_ORIGIN]()
    )
    var argv_ptr = (
        argv.unsafe_ptr()
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[_S2N_FFI_ORIGIN]()
    )
    var rc = s2n_config_set_protocol_preferences(config, argv_ptr, Int32(1))
    # Keep both owners alive past the call (values die after their last use).
    _ = len(argv)
    _ = text.byte_length()
    return rc


def test_session_state_lifetime_is_accepted_on_a_config() raises:
    tls_init()
    var config = s2n_config_new()
    assert_equal(
        s2n_config_set_session_state_lifetime(config, UInt64(3600)), S2N_SUCCESS
    )
    assert_equal(s2n_config_free(config), S2N_SUCCESS)


def test_verify_host_callback_is_accepted_when_unset() raises:
    tls_init()
    var config = s2n_config_new()
    assert_equal(
        s2n_config_set_verify_host_callback(config, _null(), _null()),
        S2N_SUCCESS,
    )
    assert_equal(s2n_config_free(config), S2N_SUCCESS)


def test_protocol_preferences_take_protocols_and_refuse_one_past_255_bytes() raises:
    tls_init()
    var config = s2n_config_new()
    assert_equal(_set_protocols(config, String("http/1.1")), S2N_SUCCESS)
    assert_equal(_set_protocols(config, String("h2")), S2N_SUCCESS)
    assert_equal(_set_protocols(config, String("x") * 256), S2N_FAILURE)
    assert_equal(s2n_config_free(config), S2N_SUCCESS)


def test_peer_key_update_keeps_the_value_it_was_made_from() raises:
    var made = PeerKeyUpdate(S2N_KEY_UPDATE_REQUESTED)
    assert_equal(made.raw(), S2N_KEY_UPDATE_REQUESTED)
    assert_true(PeerKeyUpdate.__eq__(made, PeerKeyUpdate.REQUESTED))
    assert_false(PeerKeyUpdate.__eq__(made, PeerKeyUpdate.NOT_REQUESTED))
    assert_true(PeerKeyUpdate.__ne__(made, PeerKeyUpdate.NOT_REQUESTED))
    assert_equal(
        PeerKeyUpdate(S2N_KEY_UPDATE_NOT_REQUESTED).raw(),
        S2N_KEY_UPDATE_NOT_REQUESTED,
    )
    assert_equal(PeerKeyUpdate(Int32(77)).raw(), Int32(77))


def test_cleanup_releases_the_thread_and_reports_success() raises:
    tls_init()
    assert_equal(s2n_cleanup(), S2N_SUCCESS)


def main() raises:
    test_session_state_lifetime_is_accepted_on_a_config()
    test_verify_host_callback_is_accepted_when_unset()
    test_protocol_preferences_take_protocols_and_refuse_one_past_255_bytes()
    test_peer_key_update_keeps_the_value_it_was_made_from()
    test_cleanup_releases_the_thread_and_reports_success()
