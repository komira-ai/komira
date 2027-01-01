"""Which staged set the README e2e of the release installs from.

`-c komira_release.staged=<which>`:

  assembled (the default)  //release/readme_e2e:staged, written by a build action from the
                           packages the build made. Hermetic: the pull request check builds
                           it, offline.
  stage                    //release/staged_set:taken, the files `mopm stage` wrote in the
                           release workflow (job `mopm-stage`), checked against their plan
                           and written into the checkout by the job that tries them (job
                           `mopm-try`), the set that is published, copied by one action so
                           that the farm gets them once (not once per target).
                           `mopm stage` asks the registry about each version, so it cannot
                           run as a build action. The workflow gives every package the version
                           of its run first, so the release passes
                           `-c komira_release.beta_version=0.1.<n>` with it (optional: without
                           it the version is the one of `packages.bzl`).

Any other value is an error, so a typo cannot test the wrong set.
"""

STAGED = {
    "assembled": "//release/readme_e2e:staged",
    "stage": "//release/staged_set:taken",
}

def _which():
    which = read_config("komira_release", "staged", "assembled")
    if which not in STAGED:
        fail("komira_release.staged is `{}`: it is one of {}".format(which, sorted(STAGED.keys())))
    return which

def staged_label():
    """The label of the staged set the e2e targets take as `staged`."""
    return STAGED[_which()]

def staged_version(release_version):
    """The version the e2e expects of each package: `release_version` (the one of packages.bzl), or
    the version of the run, `-c komira_release.beta_version`, taken with the `stage` set when given
    (the release workflow gives every package the version of its run before it stages). The
    `assembled` set always has `release_version`."""
    which = _which()
    if which == "assembled":
        return release_version
    beta = read_config("komira_release", "beta_version", "")
    if not beta and which == "stage":
        return release_version
    if not beta:
        fail("komira_release.beta_version names the version of the run: -c komira_release.beta_version=<0.1.n>")
    if beta.count(".") != 2:
        fail("komira_release.beta_version is `{}`: it is MAJOR.MINOR.PATCH".format(beta))
    return beta
