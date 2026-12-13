# neojac spike

Does neojac build what `sigilc` needs, on Windows? Two apps, checked by
`.github/workflows/neojac-spike.yml` on a Windows runner and on Linux:

- `probe`: CPython's `ast` on a tool body, PyYAML on an AG-IR, files written to an
  output directory, and a child process. These are what `sigilc check` and
  `sigilc lower` use, and they keep the app on CPython, so it builds only on the
  platform it is for.
- `tiers`: model classes (`obj Small(LLM)`, `by Small(model=picked)`) and no Python,
  so it cross-builds. No model is asked.

Not part of Sigil; delete with the branch.
