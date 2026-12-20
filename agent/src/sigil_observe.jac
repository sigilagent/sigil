"""Total token observability — monkeypatch litellm to capture EVERY LLM call.

byLLM routes all cognition through litellm, so wrapping ``litellm.completion`` /
``acompletion`` sees every token that crosses the wire. We capture as much as each
provider exposes and record what it hides (reasoning tokens, cache tokens, cost).

Each call is appended as one JSON line to ``SIGIL_OBS`` the instant it returns
(flushed) — live-observable and crash-resilient. Streaming responses are tapped so
their tokens are captured too. Everything is best-effort and never raises into the
model call.

This module is pure Python-runtime manipulation — it patches a third-party
library's functions with ``functools.wraps`` + async closures and reassigns module
attributes, so the body is Python, in sigil_observe_py.py beside this file;
``install`` / ``read_tail`` are still importable from here
(``import from .sigil_observe { read_tail }``).
"""

import from .sigil_observe_py { install, read_tail }
