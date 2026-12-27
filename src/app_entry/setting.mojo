# =============================================================================
# setting.mojo — the build setting, read where the program is compiled.
# =============================================================================
# The build gives a program's compile two defines (komira-ai/mopm,
# docs/design/build-settings.md, section 2; tools/build/mojo/runs_on.bzl):
# MOPM_RUNS_ON = aws-lambda | cloud-run | machine and, on a machine,
# MOPM_HOST = shared | owned. This file owns the mapping from the setting to
# a place, in `with_built_place`'s body. The public entry functions (`serve`
# and `run` in entry.mojo, `built_choice` here) also read MOPM_RUNS_ON, in
# their bodies, to refuse a build with no setting. Every read is in a
# function body: a `.mojoc` holds no machine code, so the read is settled in
# the program's `mojo build`, never in this package's precompile, and the
# package is the same for every setting.
#
# `with_built_place` turns the setting into one of places.mojo's structs and
# hands it to a `PlaceAction`: `serve`, `run` and `built_choice` are three
# actions over the one mapping, so what a program prints that it built is
# what it serves on. Only the branch the setting picks is elaborated, so the
# runtime and the entry of the other places are not generated.
# =============================================================================

from std.sys.defines import get_defined_string

from .places import (
    AwsLambdaPlace,
    CloudRunPlace,
    OwnedMachinePlace,
    PlaceEntry,
    SharedMachinePlace,
)


trait PlaceAction:
    """What to do with the place the build setting names."""

    def act[P: PlaceEntry](mut self, var place: P) raises:
        """Act on `place`, the place the program was built for."""
        ...


def with_built_place[A: PlaceAction](mut action: A) raises:
    """Hand `action` the place the program's build setting names.

    A setting mopm never writes (a hand-written `-D`, a rule's typo) is
    refused at compile time. A program built with no setting, or with an
    empty MOPM_RUNS_ON, compiles no place here: each caller refuses that
    first, with its own message."""
    comptime runs_on = get_defined_string["MOPM_RUNS_ON", ""]()
    comptime host = get_defined_string["MOPM_HOST", ""]()
    comptime if runs_on == "aws-lambda":
        action.act(AwsLambdaPlace())
    elif runs_on == "cloud-run":
        action.act(CloudRunPlace())
    elif runs_on == "machine":
        comptime if host == "owned":
            action.act(OwnedMachinePlace())
        elif host == "shared":
            action.act(SharedMachinePlace())
        else:
            comptime assert False, "unknown MOPM_HOST for MOPM_RUNS_ON=machine; mopm writes shared or owned"
    elif runs_on == "":
        pass
    else:
        comptime assert False, "unknown MOPM_RUNS_ON; mopm writes aws-lambda, cloud-run or machine"


@fieldwise_init
struct BuildChoice(Copyable, Movable):
    """What a build setting builds: the setting, the runtime and the request
    entry."""

    var runs_on: String
    """The place: "aws-lambda", "cloud-run" or "machine"."""
    var host: String
    """On a machine, "shared" or "owned"; "" elsewhere."""
    var runtime: String
    """The runtime type's name, e.g. "AwsLambdaRuntime"."""
    var runtime_model: UInt8
    """The runtime's `RUNTIME_MODEL` (async_rt's `MODEL_*`)."""
    var entry: String
    """The request entry's type name, e.g. "AwsServerlessEntry"."""

    def start_line(self) -> String:
        """The line `serve` prints before it serves."""
        var line = String("app_entry: runs-on=") + self.runs_on
        if self.host.byte_length() > 0:
            line += String(" host=") + self.host
        return line + " runtime=" + self.runtime + " entry=" + self.entry


def choice_of[P: PlaceEntry]() -> BuildChoice:
    """What the place `P` builds."""
    return BuildChoice(
        String(P.RUNS_ON),
        String(P.HOST),
        String(P.RUNTIME_NAME),
        P.RT.RUNTIME_MODEL,
        String(P.ENTRY_NAME),
    )


struct _Choice(PlaceAction, Movable):
    var choice: Optional[BuildChoice]

    def __init__(out self):
        self.choice = None

    def act[P: PlaceEntry](mut self, var place: P) raises:
        _ = place^
        self.choice = choice_of[P]()


def built_choice() raises -> BuildChoice:
    """What this program's build setting builds: the runtime and the request
    entry `serve` serves on, and the runtime `run` hands a program."""
    comptime assert get_defined_string["MOPM_RUNS_ON", ""]() != "", "built_choice() needs the build setting: set [build] runs-on in mopm.toml, or pass --runs-on"
    var action = _Choice()
    with_built_place(action)
    return action.choice.take()
