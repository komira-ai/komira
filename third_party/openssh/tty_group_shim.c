// Test-only, loaded into sshd with LD_PRELOAD by
// //src/ssh_client:ssh_client_openssh_integration, which runs sshd as the
// build worker's own user, not as root. Two lookups find nothing; every other
// call is glibc's.
//
// getgrnam("tty"): when it opens the pty, sshd gives the pty to the user and
// to the group `tty` when that group exists (pty_setowner, sshpty.c). A
// process that is not root cannot give a file to a group it is not in, so
// sshd stops there. With no `tty` group, sshd leaves the pty with the user's
// own group, mode 0600, which the user can set: the same pty, opened
// without root.
//
// getspnam(any name): the worker's account has no password (`!` in its
// shadow entry), which sshd built without PAM reads as a locked account and
// refuses before it looks at the certificate (platform_locked_account,
// platform.c). With no shadow entry, sshd reads the password field of the
// passwd entry, `x`, which is not locked.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <grp.h>
#include <shadow.h>
#include <stddef.h>
#include <string.h>

typedef struct group *(*getgrnam_fn)(const char *);

__attribute__((visibility("default"))) struct group *getgrnam(const char *name) {
    if (name != NULL && strcmp(name, "tty") == 0) {
        return NULL;
    }
    getgrnam_fn next = (getgrnam_fn)dlsym(RTLD_NEXT, "getgrnam");
    return next != NULL ? next(name) : NULL;
}

__attribute__((visibility("default"))) struct spwd *getspnam(const char *name) {
    (void)name;
    return NULL;
}
