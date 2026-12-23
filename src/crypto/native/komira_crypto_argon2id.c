/*
 * The entry crypto's Mojo calls for Argon2id (RFC 9106), over libsodium
 * 1.0.20's Argon2 (src/libsodium/crypto_pwhash/argon2), which BUCK's
 * `:sodium_native` builds from the pinned release archive with every global
 * symbol renamed komira_sodium_X. This file is compiled into that archive, so
 * its names are renamed too: the Mojo side calls
 * komira_sodium_komira_crypto_argon2id.
 *
 * libsodium's own argon2id entries (crypto_pwhash_argon2id*) take no secret
 * and no associated data and fix the salt at 16 bytes, so this calls the
 * Argon2 core, argon2_ctx, which takes every input of RFC 9106 section 3.1
 * and any number of lanes (computed one after another, on the calling
 * thread). It writes nothing but `out`, keeps no pointer past the call, and
 * wipes and frees the Argon2 memory it allocated before it returns
 * (ARGON2_FLAG_CLEAR_MEMORY).
 *
 * The two libsodium functions defined here are the ones the vendored files
 * name but do not define, from parts of libsodium that are not vendored:
 * sodium_misuse (core.c), which libsodium calls on a broken API contract and
 * which aborts as libsodium's does without a handler, and randombytes_buf
 * (randombytes.c), which only argon2_hash (a salt for the encoded form) and
 * sodium_malloc name. Neither is reachable from argon2_ctx, so this
 * randombytes_buf aborts rather than return bytes that are not random.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

#include "argon2.h"
#include "core.h"
#include "randombytes.h"

void
sodium_misuse(void)
{
    abort();
}

void
randombytes_buf(void *const buf, const size_t size)
{
    (void) buf;
    (void) size;
    abort();
}

/*
 * Argon2id version 0x13 of `pwd` and `salt`, with the secret key `secret` and
 * the associated data `ad` (either may be empty), `t_cost` passes over
 * `m_cost` KiB in `lanes` lanes, written as `outlen` bytes to `out`.
 * Answers ARGON2_OK (0) or the negative ARGON2_* code of argon2.h that
 * argon2_ctx gives for the refused input (a salt under 8 bytes, a tag under
 * 16, no pass, no lane, under 8 KiB a lane) or a failed allocation.
 */
__attribute__((visibility("default"))) int
komira_crypto_argon2id(uint8_t *out, uint32_t outlen, const uint8_t *pwd,
                       uint32_t pwdlen, const uint8_t *salt, uint32_t saltlen,
                       const uint8_t *secret, uint32_t secretlen,
                       const uint8_t *ad, uint32_t adlen, uint32_t t_cost,
                       uint32_t m_cost, uint32_t lanes)
{
    argon2_context ctx;

    /* argon2_ctx writes through pwd and secret only under
     * ARGON2_FLAG_CLEAR_PASSWORD and ARGON2_FLAG_CLEAR_SECRET, which are not
     * set: the const is cast away for the struct's field types only. */
    ctx.out       = out;
    ctx.outlen    = outlen;
    ctx.pwd       = (uint8_t *) pwd;
    ctx.pwdlen    = pwdlen;
    ctx.salt      = (uint8_t *) salt;
    ctx.saltlen   = saltlen;
    ctx.secret    = (uint8_t *) secret;
    ctx.secretlen = secretlen;
    ctx.ad        = (uint8_t *) ad;
    ctx.adlen     = adlen;
    ctx.t_cost    = t_cost;
    ctx.m_cost    = m_cost;
    ctx.lanes     = lanes;
    ctx.threads   = lanes;
    ctx.flags     = ARGON2_FLAG_CLEAR_MEMORY;
    return argon2_ctx(&ctx, Argon2_id);
}
