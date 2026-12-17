// The three things the SQL shell (src/sql_shell, `_input.mojo`) needs of the C
// library to read its input: whether a descriptor is a terminal, a wait for
// input with a time limit, and one read. Mojo's standard library has no poll,
// and the shell's rules keep `read` from being declared in Mojo, so they live
// here, behind calls that take and return scalars and one plain buffer.
//
// The wait is what lets the shell see a Ctrl-C while it waits for a line: the
// SIGINT latch (src/komira/native/komira_mojo_run.c) counts the signal with
// SA_RESTART, so a blocked read would go on waiting; the shell waits at most a
// short time, then asks the latch, then waits again.
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <unistd.h>

// 1 when `fd` is a terminal, else 0.
int32_t komira_sql_input_is_terminal(int32_t fd) { return isatty(fd) ? 1 : 0; }

// Waits at most `ms` milliseconds until a read of `fd` would not block: 1 when
// data, end of input or an error is waiting, 0 when the time passed or a
// signal interrupted the wait, -errno on any other failure.
int32_t komira_sql_input_wait(int32_t fd, int32_t ms) {
  struct pollfd p;
  p.fd = fd;
  p.events = POLLIN;
  p.revents = 0;
  int rc = poll(&p, 1, ms);
  if (rc > 0) return 1;
  if (rc == 0 || errno == EINTR) return 0;
  return -errno;
}

// One read of at most `cap` bytes of `fd` into `buf`: the count, 0 at the end
// of the input, -EINTR when a signal came first, -errno on any other failure.
int64_t komira_sql_input_read(int32_t fd, uint8_t *buf, int64_t cap) {
  ssize_t n = read(fd, buf, (size_t)cap);
  if (n < 0) return -(int64_t)errno;
  return (int64_t)n;
}
