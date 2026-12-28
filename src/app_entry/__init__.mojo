# =============================================================================
# app_entry — a program says where it runs, in its build setting, and is
# compiled for that place.
# =============================================================================
# The entry library of komira-ai/mopm's build settings design
# (docs/design/build-settings.md): the one package that reads the setting
# (`runs_on` and `host` on a mojo_binary or mojo_test, `[build]` in a
# program's mopm.toml) and turns it into a runtime and a request entry.
#
#   serve(router)    a request router, served where the program runs
#   run(program)     a Program's run[RT](rt), with that place's runtime
#   built_choice()   what the setting builds: runtime, model, entry
#
# The start check refuses to start a program in a place it was not built
# for, reading only the markers the place sets through a replaceable
# EnvironmentSource. Every other library stays generic over [RT: Runtime].
# =============================================================================

from .entry import Program, run, serve
from .environment import EnvironmentSource, FixedEnvironment, ProcessEnvironment
from .setting import BuildChoice, built_choice
from .start_check import StartCheck, start_check
