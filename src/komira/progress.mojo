"""`Progress`: what `LazyFrame.collect(progress=...)` gives a run's progress to."""

from komira_error import KomiraError


trait Progress:
    """A callback of a run's progress, called as `progress(done, total)` with
    the plan segments the run finished and the segments its plan has.

    `collect` calls it on the thread that called `collect`, each time that
    reading changes while the plan runs, and once more when the plan answered,
    with `done` equal to `total`, if that reading was not yet given. Readings
    only grow. A plan refused before it is checked never calls it. A
    KomiraError it raises cancels the run and is raised from `collect`."""

    def __call__(mut self, done: Int, total: Int) raises KomiraError:
        ...
