// The two things the Mojo package (src/komira) needs of the C library to run
// a plan under a run handle, as `_lib.mojo` does for `LazyFrame.collect` and
// the sinks: a SIGINT latch, so that Ctrl-C cancels the run rather than ending
// the program, and a helper thread that makes the plan's call while the
// calling thread waits for it with a time limit. Mojo has neither a signal
// API nor a mutable global for a handler to write, and the sizes of
// `struct sigaction`, `pthread_t` and the condition variable differ between
// Linux and macOS, so both live here, behind calls that take and return
// scalars and plain pointers.
//
// The latch. `komira_mojo_sigint_take` is called before a run and
// `komira_mojo_sigint_give` after it, once each, with the ticket the first
// returned. While at least one run holds it, SIGINT's handler counts each
// signal instead of ending the program; the action it had before is put back
// when the last run gives it up. A run asks `komira_mojo_sigint_since`
// whether a SIGINT came after its ticket. The latch is set unless SIGINT is
// ignored when the first run takes it: a program that ignores SIGINT keeps
// that, and every run of it gets the ticket -1, which no SIGINT reaches. Any
// other action SIGINT had (the default, the handler a Mojo program starts
// with, or one of the program's own) is set aside while a run holds the latch
// and put back after; a Ctrl-C then cancels the run and does not reach it.
// Runs that overlap (a collect from two threads, or one made inside another's
// progress callback) share the latch: one Ctrl-C cancels each of them, and the
// action is put back when the last of them gives the latch up.
//
// The run. `komira_mojo_run_start` starts a thread that calls the function at
// `fn` (komira_plan_stream_run, whose address the caller looked up in the
// library) with the five arguments it is given, and returns the job. The
// thread's stack is RUN_STACK bytes, a main thread's usual size, since the
// call decodes and lowers the plan on it (macOS gives a thread 512 KiB by
// default). When no
// thread can be started it makes the call itself, on the calling thread, which
// then cannot cancel it; the job's memory not to be had ends the process, as
// Mojo's own allocator does. `komira_mojo_run_wait` waits at most `ms` milliseconds for the call
// to return and says whether it did, measured on a clock the wall clock's
// steps do not move. `komira_mojo_run_finish` joins the
// thread, frees the job and returns the call's status; it is called once per
// job, and the caller keeps every argument alive until it returns.
//
// The last three calls are for the package's tests (tests/test_run_handle.mojo):
// they raise SIGINT in the calling thread and set, read and put back its
// action.
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// ---- the SIGINT latch -------------------------------------------------------------

static pthread_mutex_t latch_mu = PTHREAD_MUTEX_INITIALIZER;
static int latch_users;          // runs holding the latch now
static int latch_set;            // whether the handler below is SIGINT's
static struct sigaction latch_before;  // SIGINT's action before it was
static int64_t sigints;          // SIGINTs the handler counted, ever

static void on_sigint(int sig) {
  (void)sig;
  __atomic_add_fetch(&sigints, 1, __ATOMIC_SEQ_CST);
}

int64_t komira_mojo_sigint_take(void) {
  pthread_mutex_lock(&latch_mu);
  if (latch_users == 0) {
    struct sigaction now;
    latch_set = 0;
    if (sigaction(SIGINT, NULL, &now) == 0 && ((now.sa_flags & SA_SIGINFO) || now.sa_handler != SIG_IGN)) {
      struct sigaction counting;
      memset(&counting, 0, sizeof counting);
      counting.sa_handler = on_sigint;
      counting.sa_flags = SA_RESTART;
      sigemptyset(&counting.sa_mask);
      if (sigaction(SIGINT, &counting, NULL) == 0) {
        latch_before = now;
        latch_set = 1;
      }
    }
  }
  int64_t ticket = -1;
  if (latch_set) {
    latch_users++;
    ticket = __atomic_load_n(&sigints, __ATOMIC_SEQ_CST);
  }
  pthread_mutex_unlock(&latch_mu);
  return ticket;
}

int32_t komira_mojo_sigint_since(int64_t ticket) {
  if (ticket < 0) return 0;
  return __atomic_load_n(&sigints, __ATOMIC_SEQ_CST) != ticket;
}

void komira_mojo_sigint_give(int64_t ticket) {
  if (ticket < 0) return;
  pthread_mutex_lock(&latch_mu);
  if (latch_users > 0 && --latch_users == 0 && latch_set) {
    sigaction(SIGINT, &latch_before, NULL);
    latch_set = 0;
  }
  pthread_mutex_unlock(&latch_mu);
}

// ---- the run on a helper thread -----------------------------------------------------

// The stack of the thread a plan's call runs on: 8 MiB.
#define RUN_STACK ((size_t)8 << 20)

typedef int32_t (*plan_run_fn)(void *, const uint8_t *, uint64_t, void *, void *);

typedef struct {
  plan_run_fn fn;
  void *ctx;
  const uint8_t *plan;
  uint64_t plan_len;
  void *run;
  void *out;
  pthread_mutex_t mu;
  pthread_cond_t returned;
  int done;
  int32_t status;
  pthread_t thread;
  int joinable;  // whether `thread` runs the call (else it was made inline)
} Job;

static void *job_main(void *arg) {
  Job *job = arg;
  int32_t status = job->fn(job->ctx, job->plan, job->plan_len, job->run, job->out);
  pthread_mutex_lock(&job->mu);
  job->status = status;
  job->done = 1;
  pthread_cond_broadcast(&job->returned);
  pthread_mutex_unlock(&job->mu);
  return NULL;
}

void *komira_mojo_run_start(void *fn, void *ctx, const uint8_t *plan, uint64_t plan_len, void *run, void *out) {
  Job *job = calloc(1, sizeof *job);
  if (job == NULL) abort();
  memcpy(&job->fn, &fn, sizeof job->fn);
  job->ctx = ctx;
  job->plan = plan;
  job->plan_len = plan_len;
  job->run = run;
  job->out = out;
  pthread_mutex_init(&job->mu, NULL);
  pthread_condattr_t cattr;
  pthread_condattr_init(&cattr);
#ifndef __APPLE__
  pthread_condattr_setclock(&cattr, CLOCK_MONOTONIC);
#endif
  pthread_cond_init(&job->returned, &cattr);
  pthread_condattr_destroy(&cattr);
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, RUN_STACK);
  if (pthread_create(&job->thread, &attr, job_main, job) == 0) {
    job->joinable = 1;
  } else {
    job_main(job);
  }
  pthread_attr_destroy(&attr);
  return job;
}

int32_t komira_mojo_run_wait(void *job_ptr, int32_t ms) {
  Job *job = job_ptr;
#ifdef __APPLE__
  // macOS has no monotonic condition variable; it waits a relative time.
  struct timespec span = {(time_t)(ms / 1000), (long)(ms % 1000) * 1000000};
  pthread_mutex_lock(&job->mu);
  if (!job->done) pthread_cond_timedwait_relative_np(&job->returned, &job->mu, &span);
#else
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  int64_t ns = (int64_t)now.tv_nsec + (int64_t)ms * 1000000;
  struct timespec until;
  until.tv_sec = now.tv_sec + (time_t)(ns / 1000000000);
  until.tv_nsec = (long)(ns % 1000000000);
  pthread_mutex_lock(&job->mu);
  int rc = 0;
  while (!job->done && rc != ETIMEDOUT) rc = pthread_cond_timedwait(&job->returned, &job->mu, &until);
#endif
  int done = job->done;
  pthread_mutex_unlock(&job->mu);
  return done;
}

int32_t komira_mojo_run_finish(void *job_ptr) {
  Job *job = job_ptr;
  if (job->joinable) pthread_join(job->thread, NULL);
  int32_t status = job->status;
  pthread_cond_destroy(&job->returned);
  pthread_mutex_destroy(&job->mu);
  free(job);
  return status;
}

// ---- for the package's tests ----------------------------------------------------------

// SIGINT raised in the calling thread, as a Ctrl-C at the terminal delivers
// it while that thread runs: its handler has run when this returns.
int32_t komira_mojo_sigint_raise(void) { return raise(SIGINT); }

static int64_t program_sigints;  // SIGINTs the program's own handler below counted
static struct sigaction replaced;  // the action the last set below replaced

static void on_program_sigint(int sig) {
  (void)sig;
  __atomic_add_fetch(&program_sigints, 1, __ATOMIC_SEQ_CST);
}

// Sets SIGINT's action to `mode`: 0 the default, 1 ignored, 2 a handler of
// the program's own, which counts (komira_mojo_sigint_program_count); 5 puts
// back the action the last set of 0, 1 or 2 replaced; -1 leaves it. Answers
// the mode it had: 0, 1 or 2, 3 for the latch's handler, 4 for any other
// action.
int32_t komira_mojo_sigint_mode(int32_t mode) {
  struct sigaction before;
  if (sigaction(SIGINT, NULL, &before) != 0) return 4;
  int32_t had = 4;
  if (before.sa_flags & SA_SIGINFO) {
    had = 4;
  } else if (before.sa_handler == SIG_DFL) {
    had = 0;
  } else if (before.sa_handler == SIG_IGN) {
    had = 1;
  } else if (before.sa_handler == on_program_sigint) {
    had = 2;
  } else if (before.sa_handler == on_sigint) {
    had = 3;
  }
  if (mode >= 0 && mode <= 2) {
    struct sigaction next;
    memset(&next, 0, sizeof next);
    next.sa_handler = mode == 0 ? SIG_DFL : mode == 1 ? SIG_IGN : on_program_sigint;
    sigemptyset(&next.sa_mask);
    sigaction(SIGINT, &next, &replaced);
  } else if (mode == 5) {
    sigaction(SIGINT, &replaced, NULL);
  }
  return had;
}

int64_t komira_mojo_sigint_program_count(void) { return __atomic_load_n(&program_sigints, __ATOMIC_SEQ_CST); }
