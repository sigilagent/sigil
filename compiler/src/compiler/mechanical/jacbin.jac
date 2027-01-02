"""Where `jac check` comes from: the command COMPILE type-checks a lowered module with.

sigil is a neojac app, which carries no jaclang, so it checks with an installed
jac: $SIGIL_JAC, then the `jac` on PATH. With neither, COMPILE still lowers the
module and the report says it was not type-checked. (A build sealed onto the
reference jac runtime would check with that runtime's own Python, `-m jaclang
check`; sigil is not such a build.)
"""

import os;
import sys;
import shutil;

def sealed -> bool;

def _embedded -> tuple[list[str], str];

def _installed -> list[str];

def jac_command -> tuple[list[str], dict[str, str]];
