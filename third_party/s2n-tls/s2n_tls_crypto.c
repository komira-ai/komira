/*
 * s2n-tls 1.5.6's tls/s2n_crypto.c, built under a name of its own. The
 * library has two sources named s2n_crypto.c (crypto/ and tls/), and an
 * archive member is named by its object's base name, so both objects would
 * be s2n_crypto.c.pic.o; for a Mach-O archive the archiver then tells the
 * two apart by the time it records (1 and 2), which the archive check refuses
 * as not deterministic. This file is compiled in the place of tls/s2n_crypto.c
 * and includes it whole, found through the upstream tree's include directory,
 * so the object holds upstream's code and its __FILE__ strings unchanged.
 *
 * Apache-2.0, as the rest of s2n-tls here (LICENSE of the s2n-tls archive).
 */

#include "tls/s2n_crypto.c"
