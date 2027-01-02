"""Where the sigil program starts: it hands its command line to sigil's main and exits with its status.

The commands are in sigil.jac, which sigil's test suite imports too. `neojac run sigil -- <args>`
and the built app both give the arguments as sys.argv[1:], behind a `--` under `neojac run`.
"""

import sys;

with entry {
    av = [str(a) for a in sys.argv[1:]];
    if av and (av[0] == "--") {
        av = av[1:];
    }
    sys.exit(main(av));
}
