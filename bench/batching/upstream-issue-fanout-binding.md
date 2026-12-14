<!-- Draft of an issue for github.com/sigilagent/sigil. Not filed. To file it:
     gh issue create --repo sigilagent/sigil --title "<title below>" --body-file <this file minus this comment> -->

**Title:** PARALLEL fan-out hands most siblings the last item when the list is longer than the thread pool

### What happens

A list-driven `PARALLEL` is lowered (`src/compiler/mechanical/compiler.jac`, the `PARALLEL` branch of `_emit_walker`) to:

```jac
_tasks = [str(_x) for _x in self.<list_carry>];
_futs = [flow (root spawn <W><Node>Sib(task=_t, idx=_i)) for (_i, _t) in enumerate(_tasks)];
_sibs = [wait _f for _f in _futs];
```

- jac compiles `flow X` to `thread_run(lambda: X)` (jaclang `compiler/backends/py/jcir_gen_pass.impl/stmt.impl.jac`, `exit_concurrent_expr`), and `thread_run` submits that to the shared pool (`JacContext.thread_run`).
- The lambda closes over the comprehension variables `_t`/`_i` **by reference**.
- The pool has min(32, cpu+4) threads. Any sibling still queued when the comprehension finishes runs with the comprehension's final `_t`, which is the last item.

On a 12-CPU machine (16 threads), with a MockLLM subclass that records each worker call's actual `task` argument:

| items | distinct items the worker received |
|---|---|
| 5 | 5 |
| 20 | 17 |
| 50 | 17 (the last item was received 34 times) |

This contradicts AIS spec §4.4.4 ("one sibling per element"). The join still produces N results, so nothing fails loudly: the program just answers the wrong question for most items.

### Repro (jac 0.40.2, sigil `main` @ 2a379f5)

Lower any AG-IR with `PARALLEL` reading a `list[str]` carry, then run it with 64 items and a mock that echoes its `task`. The outputs are not each item's own echo, and fewer than 64 distinct `task` values reach the worker.

### Fix

Launch each sibling through a function, so the sub-task is bound per call:

```jac
def _fork_sib_<node>(t: str, i: int) -> any {
    return flow (root spawn <W><Node>Sib(task=t, idx=i));
}
...
_futs = [_fork_sib_<node>(_t, _i) for (_i, _t) in enumerate(_tasks)];
```

- This changes only the lowering of programs that contain a `PARALLEL`: one line plus the 3-line function.
- A 64-item regression scenario passes with it and fails without it (64 calls, only 17 distinct inputs).
- The same pattern exists in `src/sigil_subagents.jac` (`futures = [flow (root spawn SubAgent(task=t)) for t in tasks]`), so a sub-agent fan-out wider than the pool should have the same problem.

A patch with tests is in our fork (`RileyPaddock23/Batching`, branch `chris-step-0c-fix-fanout-binding`), if useful.
