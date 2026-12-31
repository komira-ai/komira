/* The certificates the peer of an s2n-tls connection sent, as it sent them.
 *
 * s2n-tls's one call for a peer's chain, s2n_connection_get_peer_cert_chain,
 * gives the chain the X.509 validator built (the peer's certificates up to a
 * root of the trust store), and only after it verified: a client that
 * verifies nothing gets an error, and a client that verifies gets the root it
 * trusts even when the server did not send it. When s2n reads the peer's
 * Certificate message it parses each certificate into
 * conn->x509_validator.cert_chain_from_wire, in the order the peer sent them,
 * whether or not it then verifies them (tls/s2n_x509_validator.c,
 * s2n_x509_validator_read_cert_chain); nothing in s2n's API reads that list,
 * so this file does. It is compiled with s2n-tls's private headers and the
 * defines libs2n is compiled with (//third_party/s2n-tls:private_headers),
 * so it sees struct s2n_connection as libs2n does, and it is linked into the
 * same shared library as libs2n.
 *
 * komira_http_core_peer_cert_chain_wire writes the list as a TLS certificate
 * list (RFC 8446 section 4.4.2 without the extensions: each certificate a
 * 3-byte big-endian length, then its DER) and returns the length of that
 * list:
 *
 *   >= 0  the length; the list was written to `out` when `out_cap` is at
 *         least that, and nothing was written otherwise. 0 when s2n holds no
 *         certificate of the peer (none received yet, or a resumed
 *         handshake, which sends none).
 *   -1    `conn` is NULL, or a certificate could not be encoded.
 *   -2    `conn` is a server-mode connection.
 *
 * Each DER is aws-lc's i2d_X509 of the parsed certificate, as in
 * s2n_connection_get_peer_cert_chain: for a certificate in DER, the bytes
 * the peer sent.
 *
 * FFI-BOUNDARY: `conn` is the s2n_connection_t that http_core's
 * _S2nConnectionHandle owns and frees; this function reads it and keeps no
 * pointer to it. `out` is the caller's buffer of `out_cap` bytes, written
 * and not kept. The DER i2d_X509 allocates for each certificate is freed
 * here before the next.
 */
#include <stdint.h>

#include <openssl/crypto.h>
#include <openssl/x509.h>

#include "tls/s2n_connection.h"

__attribute__((visibility("default"))) int64_t komira_http_core_peer_cert_chain_wire(struct s2n_connection *conn,
                                                                                    uint8_t *out,
                                                                                    uint64_t out_cap) {
    if (conn == NULL) {
        return -1;
    }
    if (conn->mode != S2N_CLIENT) {
        return -2;
    }
    STACK_OF(X509) *chain = conn->x509_validator.cert_chain_from_wire;
    if (chain == NULL) {
        return 0;
    }
    size_t count = sk_X509_num(chain);
    uint64_t total = 0;
    for (size_t i = 0; i < count; i++) {
        int n = i2d_X509(sk_X509_value(chain, i), NULL);
        if (n <= 0 || n > 0xFFFFFF) {
            return -1;
        }
        total += 3 + (uint64_t) n;
    }
    if (out == NULL || out_cap < total) {
        return (int64_t) total;
    }
    uint64_t pos = 0;
    for (size_t i = 0; i < count; i++) {
        uint8_t *der = NULL;
        int n = i2d_X509(sk_X509_value(chain, i), &der);
        if (n <= 0 || pos + 3 + (uint64_t) n > total) {
            OPENSSL_free(der);
            return -1;
        }
        out[pos] = (uint8_t) (n >> 16);
        out[pos + 1] = (uint8_t) (n >> 8);
        out[pos + 2] = (uint8_t) n;
        for (int j = 0; j < n; j++) {
            out[pos + 3 + (uint64_t) j] = der[j];
        }
        OPENSSL_free(der);
        pos += 3 + (uint64_t) n;
    }
    return (int64_t) total;
}
