"""The shared half of Sigil's non-Jac back-ends: AG-IR -> a program for an agent framework.

compiler.jac lowers an AG-IR onto Jac/OSP. The modules beside this one lower the same
document onto the agent frameworks enterprises already run:

    adk_lower.py             Google ADK 2.x            a Workflow graph (function nodes, routed Edges, JoinNode)
    openai_agents_lower.py   OpenAI Agents SDK          Agent objects + the control flow as plain Python
    maf_lower.py             Microsoft Agent Framework  a WorkflowBuilder graph (executors, conditional + fan-in edges)

Every target shares this module's analysis (reachability, loop back-edges, AND-joins,
routing nodes, LOOP caps, tool resolution), its emitters for what is the same
everywhere (declared types, tool bodies, the carry/knowledge tables, slot schemas and
instructions), and one target-neutral PLAN per instruction: what code it runs on the
carry file `st`, which slot it fills, which routes it decides. A target only renders
plans into its own node/agent/edge forms and appends its runtime adapter to the shared
core runtime (assets/agir_core_runtime.py.txt).

The contract is the reference lowering's: mechanical and judgment-free, and anything
that cannot be lowered as written is a recorded DEVIATION (ais-spec §10.3). Whatever
the framework, a model only fills typed slots and never chooses a transition: every
route is a guard evaluated by sigil_decide() in the emitted code.

Pure Python on purpose: it takes the PARSED IR, so the Jac seam (targets.jac) hands it
the document `load_agir` already read, and it is testable against the real frameworks
with no jac toolchain in the loop.
"""

from __future__ import annotations

import keyword
import sys
import os
import re
import textwrap
from typing import Any

try:
    from .agir_expand import expanded as _expanded, recover_back_edges as _recover_back_edges, status_carry as _status_carry
except ImportError:          # standalone (`python -I agir_lower.py` included): import the sibling
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from agir_expand import expanded as _expanded, recover_back_edges as _recover_back_edges, status_carry as _status_carry

SEM_OPS = ("SELECT", "EXTRACT", "MUTATE", "GENERATE", "DELEGATE")
DU_TOOL_OPS = ("OBSERVE", "ACT", "COMPUTE", "LOOP", "BRANCH")
SENTINELS = ("", "otherwise", "default", "else", "always", "true", "_")
LOOP_CAP_KEYS = ("cap", "max_iterations", "max_iters", "max_attempts", "bound", "limit")

_HERE = os.path.dirname(os.path.abspath(__file__))


# The runtime files' text, by file name, when a host hands it over (targets.jac embeds
# them in the program it builds); anything missing is read from assets/ beside this file.
RUNTIME_TEXTS: dict[str, str] = {}


def runtime_text(adapter: str) -> str:
    """The shared core runtime followed by one target's adapter."""
    out = []
    for name in ("agir_core_runtime.py.txt", adapter):
        if name in RUNTIME_TEXTS:
            out.append(RUNTIME_TEXTS[name].rstrip())
            continue
        with open(os.path.join(_HERE, "assets", name), encoding="utf-8") as f:
            out.append(f.read().rstrip())
    return "\n\n\n".join(out)


# ---------------------------------------------------------------- helpers ----
def _list(x: Any) -> list:
    if x is None:
        return []
    if isinstance(x, (list, tuple)):
        return list(x)
    return [x]


def _dict(x: Any) -> dict:
    return x if isinstance(x, dict) else {}


def _ident(s: Any) -> str:
    """A Python identifier for an IR name (ids may hold '-', '.', spaces)."""
    out = re.sub(r"\W", "_", str(s or "_"))
    if not out or out[0].isdigit():
        out = "_" + out
    # only the hard keywords: `type`, `match`, `case` and `_` are soft keywords and
    # valid names; renaming them made a schema field differ from the carry it fills
    if keyword.iskeyword(out):
        out += "_"
    return out


def _field(name: Any) -> tuple[str, str]:
    """A pydantic field for an IR name: (attribute, alias). The alias is the IR name
    whenever the attribute has to differ from it (a keyword, a '-', a leading '_' that
    pydantic would make private), so the schema a model fills and the mapping a result
    dumps to (by_alias) both use the name as written."""
    nm = str(name or "")
    attr = _ident(nm)
    if attr.startswith("_"):
        attr = "f" + attr
    return attr, ("" if attr == nm else nm)


def _field_line(name: Any, ann: str, desc: str) -> str:
    attr, alias = _field(name)
    return f"    {attr}: {ann} = Field(" + (f"alias={alias!r}, " if alias else "") + f"description={desc!r})"


def _camel(s: Any) -> str:
    return "".join(p[:1].upper() + p[1:] for p in re.split(r"[^A-Za-z0-9]+", str(s or "")) if p) or "X"


def _pystr(s: Any) -> str:
    """A Python string literal, triple-quoted when that stays readable."""
    s = str(s or "")
    # a trailing quote would run into the closing delimiter, and a \r would be
    # normalized away inside the literal
    if "\n" in s and "'''" not in s and "\\" not in s and "\r" not in s and not s.endswith("'"):
        return "'''" + s + "'''"
    return repr(s)


def _split_top(s: str) -> list[str]:
    """Split on the commas outside brackets: '(a: dict[str, int], b)' has two params."""
    out, depth, cur = [], 0, ""
    for ch in s:
        depth += (ch in "([{") - (ch in ")]}")
        if ch == "," and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    return out + [cur]


def _parse_sig(sig: Any) -> tuple[list[str], list[str], str]:
    """'(a: str, b) -> (x, y)' -> (['a','b'], ['str',''], '(x, y)')."""
    if not sig:
        return [], [], "any"
    m = re.match(r"\s*\((.*?)\)\s*(->\s*(.*))?$", str(sig).strip(), re.S)
    if not m:
        return [], [], "any"
    params: list[str] = []
    ptypes: list[str] = []
    raw = m.group(1).strip()
    if raw:
        for p in _split_top(raw):
            nm = p.split("=")[0].split(":")[0].strip()
            ty = p.split("=")[0].split(":")[1].strip() if ":" in p.split("=")[0] else ""
            if nm and nm not in params:
                params.append(nm)
                ptypes.append(ty)
    return params, ptypes, (m.group(3) or "any").strip()


def _fields_of(td: Any) -> dict:
    """An object type's fields as {name: definition}. `fields` may be a mapping, or a
    list of `{name: x, type: t}` or `{x: {type: t}}` / `{x: t}` entries."""
    fields = _dict(td).get("fields")
    if isinstance(fields, dict):
        return {str(k): v for k, v in fields.items()}
    out: dict = {}
    for f in _list(fields):
        if isinstance(f, dict) and "name" in f:
            out[str(f["name"])] = f
        elif isinstance(f, dict) and len(f) == 1:
            k = next(iter(f))
            out[str(k)] = f[k]
        elif isinstance(f, str):
            out[f] = "any"
    return out


def _is_sentinel(g: Any) -> bool:
    return g is None or str(g).strip().lower() in SENTINELS


# ---------------------------------------------------------------- lowering ---
class AgirLowering:
    EXPORTS: list = []

    def __init__(self, ir: dict, name: str = ""):
        # ESCALATE's status carry and every `recover:` region are rewrites into ordinary
        # instructions (agir_expand.py); lower the expanded copy, leave the caller's alone
        self.ir = _expanded(ir) if isinstance(ir, dict) else {}
        fm = _dict(self.ir.get("_frontmatter"))
        self.skill = str(fm.get("name") or self.ir.get("name") or name or "agent")
        self.description = str(fm.get("description") or self.ir.get("description") or "")
        self.wname = _ident(self.skill)
        self.types: dict = _dict(self.ir.get("types"))
        self.carries: dict = {str(k): _dict(v) for k, v in _dict(_dict(self.ir.get("walker")).get("carries")).items()}
        if "task" not in self.carries:
            self.carries["task"] = {"type": "str", "role": "input"}
        self.tools: dict = {str(k): _dict(v) for k, v in _dict(self.ir.get("tools")).items()}
        self.knowledge: dict = _dict(self.ir.get("knowledge"))
        self.nodes: list[dict] = [n for n in _list(self.ir.get("nodes")) if isinstance(n, dict) and n.get("id")]
        self.nidx: dict = {str(n["id"]): n for n in self.nodes}
        # §3.1: one sanitized name per instruction, the same everywhere it is used. Two
        # ids that sanitize alike (`a-b`, `a_b`) would define one function twice, the
        # second silently replacing the first: the later one takes a numbered suffix.
        self.pyid: dict[str, str] = {}
        for nid in self.nidx:
            base = k = _ident(nid)
            i = 2
            while k in self.pyid.values():
                k, i = f"{base}_{i}", i + 1
            self.pyid[nid] = k
        self.edges: list[dict] = []
        seen = set()
        for e in _list(self.ir.get("edges")):
            if not isinstance(e, dict):
                continue
            f, t = str(e.get("from") or ""), str(e.get("to") or "")
            if f not in self.nidx or t not in self.nidx:
                continue
            if str(e.get("modality") or "").lower() == "forbidden":
                continue                       # §5.3: a forbidden transition is absent
            key = (f, t, str(e.get("guard") or ""))
            if key in seen:
                continue
            seen.add(key)
            self.edges.append({"from": f, "to": t, "guard": e.get("guard")})
        self.deviations: list[str] = []
        self.wrapped_tools: dict[str, str] = {}     # tool name -> typed FunctionTool wrapper name
        for c in self._guard_names():
            if c not in self.carries:
                self.carries[c] = {"type": "any"}
                self.deviations.append(f"guard reads '{c}', which no carry declares; declared as an `any` carry")

    # ---- analysis ---------------------------------------------------------
    def _guard_names(self) -> list[str]:
        out: list[str] = []
        for e in self.edges:
            g = e.get("guard")
            if _is_sentinel(g):
                continue
            m = re.match(r"\s*(?:not\s+)?([A-Za-z_]\w*)", str(g))
            if m and m.group(1).lower() not in ("true", "false", "not", "len") and m.group(1) not in self.types:
                out.append(m.group(1))
        return out

    def _ntype(self, n: dict) -> str:
        return str(n.get("type") or "").strip().upper()

    def _out(self, nid: str) -> list[dict]:
        return [e for e in self.edges if e["from"] == nid]

    def _in(self, nid: str) -> list[dict]:
        return [e for e in self.edges if e["to"] == nid]

    def _back_edges(self) -> set:
        """Edges that close a cycle, found by DFS from the entry in program order."""
        back: set = set()
        if not self.nodes:
            return back
        color: dict = {}

        def dfs(u: str) -> None:
            color[u] = 1
            for e in self._out(u):
                v = e["to"]
                if color.get(v) == 1:
                    back.add((u, v))
                elif v not in color:
                    dfs(v)
            color[u] = 2

        dfs(str(self.nodes[0]["id"]))
        return back

    def _reaches(self, src: str, dst: str) -> bool:
        seen, stack = {src}, [src]
        while stack:
            u = stack.pop()
            if u == dst:
                return True
            for e in self._out(u):
                if e["to"] not in seen:
                    seen.add(e["to"])
                    stack.append(e["to"])
        return False

    def _reachable(self) -> set:
        if not self.nodes:
            return set()
        seen = {str(self.nodes[0]["id"])}
        stack = list(seen)
        while stack:
            u = stack.pop()
            for e in self._out(u):
                if e["to"] not in seen:
                    seen.add(e["to"])
                    stack.append(e["to"])
        return seen

    def _routing(self, nid: str) -> bool:
        n = self.nidx[nid]
        if any(not _is_sentinel(e.get("guard")) for e in self._out(nid)):
            return True
        return self._ntype(n) == "LOOP" and self._loop_cap(n) > 0 and len(self._out(nid)) > 1

    def _loop_cap(self, n: dict) -> int:
        for k in LOOP_CAP_KEYS:
            v = n.get(k)
            if v is None and isinstance(n.get("loop"), dict):
                v = n["loop"].get(k)
            try:
                if v is not None and int(v) > 0:
                    return int(v)
            except (TypeError, ValueError):
                pass
        return 0

    def _fanout_arms(self, nid: str, fwd: dict) -> list[str]:
        """The successors `nid` starts at once: every forward successor of a plain node,
        the default (unguarded) routes of a routing node — sigil_decide takes them all
        when no guard holds. A capped LOOP takes exactly one route (§4.4.2)."""
        n = self.nidx[nid]
        if self._ntype(n) == "LOOP" and self._loop_cap(n):
            return []
        if self._routing(nid):
            arms = [e["to"] for e in self._out(nid)
                    if e["to"] in fwd.get(nid, []) and _is_sentinel(e.get("guard"))]
        else:
            arms = list(fwd.get(nid, []))
        arms = list(dict.fromkeys(arms))
        return arms if len(arms) >= 2 else []

    def _analyze_joins(self) -> None:
        """Where the branches of each fan-out meet again, and how that AND-join waits.

        A fan-out's join is the nearest instruction (breadth-first) that every one of its
        branches reaches along forward edges. The join waits for one arrival per branch:
        a branch is a CHANNEL, the predecessors of the join it can arrive through. A
        branch that can arrive through several (a BRANCH inside it, whose routes reach the
        join by different ways) gets a synthetic OR-merge, so it still arrives once; so
        does a lone predecessor that routes (only its route to the join may count). A
        fan-out nested in a branch that meets at the same join adds one channel per
        predecessor (a flat join). A predecessor outside every branch (a guarded route
        around the fan-out) reaches the join directly, as a plain edge.

        Sets:
          joins     {join: [channel sources]}   a source is a predecessor or a merge id
          merges    {merge id: {"join": j, "preds": [...]}}
          merge_of  {(pred, join): merge id}
          join_of   {fan-out: join}             (the OpenAI target drives branches to it)
        """
        self.joins, self.merges, self.merge_of, self.join_of = {}, {}, {}, {}
        fwd: dict[str, list[str]] = {}
        for e in self.edges:
            f, t = e["from"], e["to"]
            if (f, t) in self.back or f not in self.reach or t not in self.reach:
                continue
            if t not in fwd.setdefault(f, []):
                fwd[f].append(t)
        memo: dict[str, set] = {}

        def desc(x: str) -> set:
            if x not in memo:
                seen, stack = {x}, [x]
                while stack:
                    for y in fwd.get(stack.pop(), []):
                        if y not in seen:
                            seen.add(y)
                            stack.append(y)
                memo[x] = seen
            return memo[x]

        fanouts = {nid: a for nid in self.nidx if nid in self.reach for a in [self._fanout_arms(nid, fwd)] if a}
        meet: dict[str, str] = {}
        for f, arms in fanouts.items():
            seen, queue = set(), list(arms)
            while queue:
                x = queue.pop(0)
                if x in seen:
                    continue
                seen.add(x)
                if all(x in desc(a) for a in arms):
                    meet[f] = x
                    break
                queue += fwd.get(x, [])
        by_join: dict[str, list[str]] = {}
        for f, j in meet.items():
            by_join.setdefault(j, []).append(f)
        for j, fs in by_join.items():
            outer = [f for f in fs if all(g == f or g in desc(f) for g in fs)]
            if not outer:
                self.deviations.append(
                    f"'{j}' is where the branches of {fs} meet, from fan-outs on separate paths; "
                    "it runs once per arriving branch (no AND-join)")
                continue
            f = outer[0]
            preds = list(dict.fromkeys(e["from"] for e in self._in(j) if e["from"] in fwd and j in fwd[e["from"]]))
            channels: list[list[str]] = []
            placed: list[str] = []
            why = ""
            for a in fanouts[f]:
                if a == j:
                    ps, region = [f], set()
                else:
                    region, stack = {a}, [a]
                    while stack:
                        for y in fwd.get(stack.pop(), []):
                            if y != j and y not in region:
                                region.add(y)
                                stack.append(y)
                    if any(j not in desc(x) for x in region):
                        why = f"its branch at '{a}' can end without reaching it"
                        break
                    ps = [p for p in preds if p in region]
                if any(p in placed for p in ps):
                    why = f"its branch at '{a}' shares a predecessor with another branch"
                    break
                placed += ps
                flat = any(g in region and meet.get(g) == j for g in fanouts)
                channels += [[p] for p in ps] if flat else [ps]
            if why:
                self.deviations.append(
                    f"'{j}' is where the branches of '{f}' meet, but {why}; it runs once per arriving "
                    "branch (no AND-join)")
                continue
            srcs: list[str] = []
            for ch in channels:
                if len(ch) == 1 and not self._routing(ch[0]):
                    srcs.append(ch[0])
                    continue
                mid = f"sigil_merge__{self.pyid[j]}__{len(self.merges) + 1}"
                self.merges[mid] = {"join": j, "preds": ch}
                for p in ch:
                    self.merge_of[(p, j)] = mid
                srcs.append(mid)
            self.joins[j] = srcs
            for g in fs:
                self.join_of[g] = j

    # ---- tool resolution ---------------------------------------------------
    def _node_tool(self, n: dict) -> str:
        nid = str(n["id"])
        for key in ("tool", "op"):
            t = n.get(key)
            if isinstance(t, list):
                t = t[0] if t else None
            if isinstance(t, str) and t in self.tools:
                return t
        for tname, t in self.tools.items():
            if nid in [str(s) for s in _list(t.get("serves"))]:
                return tname
        return nid if nid in self.tools else ""

    # ---- type mapping ------------------------------------------------------
    def _pytype(self, t: Any, quote_objs: bool = False) -> str:
        """IR type -> the Python annotation used in an LLM output schema. `dict` and
        `any` travel as JSON text: structured-output providers reject open objects,
        and the carry coercion parses the text back."""
        s = str(t or "any").strip()
        if s in self.types:
            nm = "T_" + _ident(s)
            # an object type may reference one declared after it: quote it, and
            # emit_types rebuilds every object model once all are defined
            return repr(nm) if quote_objs and _dict(self.types[s]).get("kind") != "enum" else nm
        m = re.match(r"list\s*\[\s*(.+)\s*\]$", s)
        if m:
            inner = self._pytype(m.group(1), quote_objs)
            if inner.startswith("'"):
                return repr("list[" + inner.strip("'") + "]")
            return f"list[{inner}]"
        base = s.lower()
        return {"str": "str", "path": "str", "int": "int", "float": "float", "bool": "bool",
                "list": "list[str]"}.get(base, "str")

    # ---- emitters ----------------------------------------------------------
    def emit_types(self) -> list[str]:
        out: list[str] = []
        enums = [(k, v) for k, v in self.types.items() if _dict(v).get("kind") == "enum"]
        objs = [(k, v) for k, v in self.types.items() if _dict(v).get("kind") != "enum"]
        for k, v in enums:
            mem = ", ".join(repr(str(m)) for m in _list(_dict(v).get("members")))
            out.append(f"T_{_ident(k)} = Literal[{mem}]")
        for k, v in objs:
            out.append(f"class T_{_ident(k)}(BaseModel):")
            fields = _fields_of(v)
            if any(_field(fk)[1] for fk in fields):
                out.append("    model_config = ConfigDict(populate_by_name=True)")
            if not fields:
                out.append("    value: str = Field(description='the value')")
            for fk, fv in fields.items():
                fv = fv if isinstance(fv, dict) else {"type": fv}
                desc = str(fv.get("doc") or fk)
                out.append(_field_line(fk, self._pytype(fv.get("type"), quote_objs=True), desc))
            out.append("")
        for k, _ in objs:
            out.append(f"T_{_ident(k)}.model_rebuild()")
        return out

    def _tool_def(self, tname: str, t: dict) -> list[str]:
        body = textwrap.dedent(str(t.get("body") or "")).strip("\n")
        cmd = str(t.get("command") or "").strip()
        fn = _ident(tname)
        params, _, _ = _parse_sig(t.get("sig"))
        if not body and not cmd:
            bi = _builtin(tname)
            if bi:
                body = textwrap.dedent(str(bi["body"])).strip("\n")
                params, _, _ = _parse_sig(bi["sig"])
        doc = str(t.get("doc") or "").strip()
        lines = [f"# tool `{tname}` — surface {t.get('surface') or '?'}" + (f"; serves {', '.join(map(str, _list(t.get('serves'))))}" if t.get("serves") else "")]
        if body:
            if re.search(r"^def\s+" + re.escape(tname) + r"\s*\(", body, re.M):
                lines.append(body)
                if fn != tname:
                    lines.append(f"{fn} = {tname}")
            elif re.search(r"^def\s+\w+\s*\(", body, re.M):
                first = re.search(r"^def\s+(\w+)\s*\(", body, re.M).group(1)
                lines.append(body)
                lines.append(f"{fn} = {first}")
            else:
                ps = ", ".join(_ident(p) for p in params)
                lines.append(f"def {fn}({ps}):")
                if doc:
                    lines.append(f"    {doc!r}")
                lines.append(textwrap.indent(body, "    "))
            return lines
        if cmd:
            names = list(dict.fromkeys(re.findall(r"\{(\w+)\}", cmd))) or params
            ps = ", ".join(_ident(p) for p in names)
            kw = ", ".join(f"{p!r}: {_ident(p)}" for p in names)
            lines.append(f"def {fn}({ps}):")
            lines.append(f"    return sigil_run_command({cmd!r}, **{{{kw}}})")
            return lines
        self.deviations.append(f"tool '{tname}' has no body, command or builtin; it faults when called (hollow, §9.3)")
        ps = ", ".join(_ident(p) for p in params)
        lines.append(f"def {fn}({ps}):")
        lines.append(f"    raise SigilFault({('hollow tool: ' + tname)!r})")
        return lines

    def emit_tools(self) -> list[str]:
        out: list[str] = []
        for tname, t in self.tools.items():
            out.extend(self._tool_def(tname, t))
            out.append("")
        return out

    def _knowledge_text(self, k: Any) -> str:
        if isinstance(k, dict):
            for key in ("body", "template", "pattern", "value", "text", "content"):
                if k.get(key) is not None:
                    v = k[key]
                    return v if isinstance(v, str) else repr(v)
            return ""
        return str(k or "")

    def emit_tables(self, entry_reads: list[str]) -> list[str]:
        car = {}
        for k, m in self.carries.items():
            car[k] = {kk: m[kk] for kk in ("type", "role", "produced_by", "doc") if m.get(kk) is not None}
            car[k] = {kk: (str(vv) if not isinstance(vv, (str, int, float, bool)) else vv) for kk, vv in car[k].items()}
        out = ["SIGIL_CARRIES = {"]
        for k, v in car.items():
            out.append(f"    {k!r}: {v!r},")
        out.append("}")
        out.append(f"SIGIL_TYPES = {self._plain(self.types)!r}")
        out.append(f"SIGIL_ENTRY_READS = {entry_reads!r}")
        out.append("")
        out.append("# knowledge — the machine's ROM (§5.2), resident on the instructions that read it")
        kn: list[str] = []
        for kname, k in self.knowledge.items():
            var = "K_" + _ident(kname)
            out.append(f"{var} = {_pystr(self._knowledge_text(k))}")
            kn.append(f"{kname!r}: {var}")
        out.append("SIGIL_KNOWLEDGE = {" + ", ".join(kn) + "}")
        return out

    def _plain(self, x: Any) -> Any:
        if isinstance(x, dict):
            return {str(k): self._plain(v) for k, v in x.items()}
        if isinstance(x, (list, tuple)):
            return [self._plain(v) for v in x]
        if isinstance(x, (str, int, float, bool)) or x is None:
            return x
        return str(x)

    def _resident(self, nid: str) -> list[str]:
        out: list[str] = []
        for kname, k in self.knowledge.items():
            if nid in [str(r) for r in _list(_dict(k).get("resident_on"))]:
                out.append(str(kname))
        return out

    def _slot_instruction(self, n: dict, opcode: str) -> str:
        nid = str(n["id"])
        doc = str(n.get("doc") or "").strip()
        if not doc:
            self.deviations.append(f"semantic instruction '{nid}' declares no doc (§4.1 requires one)")
            doc = f"Perform the step `{nid}`."
        parts = [doc]
        for c in _list(n.get("constraints")):
            parts.append("Constraint: " + (str(c.get("doc") or c.get("text") or c) if isinstance(c, dict) else str(c)))
        for kname in self._resident(nid):
            txt = self._knowledge_text(self.knowledge[kname]).strip()
            if txt:
                parts.append(f"Reference — {kname}:\n{txt}")
        shape = {"SELECT": "Choose exactly one of the allowed values.",
                 "EXTRACT": "Fill every field from the operands.",
                 "MUTATE": "Return the revised value(s); change only what must change.",
                 "GENERATE": "Write the content itself, not a description of it.",
                 "DELEGATE": "Use the tools as needed, then return the result."}.get(opcode, "")
        if shape:
            parts.append(shape)
        parts.append("The operands are given in the user message. Respond only with the requested fields.")
        return "\n\n".join(parts)

    def _slot_schema(self, n: dict, writes: list[str]) -> tuple[list[str], str]:
        nid = str(n["id"])
        cls = "Slot_" + self.pyid[nid]
        out_t = str(n.get("output") or "").strip()
        if out_t in self.types and _dict(self.types[out_t]).get("kind") != "enum":
            return [], "T_" + _ident(out_t)
        lines = [f"class {cls}(BaseModel):"]
        if not writes:
            lines.append("    result: str = Field(description='the result')")
        for w in writes:
            t = self.carries.get(w, {}).get("type")
            if out_t in self.types and w == writes[0]:
                t = out_t
            desc = str(self.carries.get(w, {}).get("doc") or "")
            if not desc:
                # a single-output slot's field IS the step's product: describe it by the
                # step's own spec, not by its carry name ("tasks md" helps no model)
                step = str(n.get("doc") or "").strip().split("\n")[0][:300]
                desc = (f"{w}: the result of this step — {step}" if (step and len(writes) == 1)
                        else w.replace("_", " "))
            lines.append(_field_line(w, self._pytype(t), desc))
        if any(_field(w)[1] for w in writes):
            lines.insert(1, "    model_config = ConfigDict(populate_by_name=True)")
        return lines, cls

    def _delegate_tool(self, tname: str) -> str:
        """A typed wrapper so ADK can build a function declaration for the tool."""
        if tname in self.wrapped_tools:
            return self.wrapped_tools[tname]
        t = self.tools.get(tname)
        bi = _builtin(tname)
        if t is None and bi is None:
            self.deviations.append(f"DELEGATE tool '{tname}' is not defined in the module; omitted from its tool surface")
            return ""
        sig = (t or {}).get("sig") or (bi or {}).get("sig")
        if t is None:
            self.tools[tname] = {"surface": bi["surface"], "doc": bi["doc"]}
        params, ptypes, _ = _parse_sig(sig)
        w = "tool__" + _ident(tname)
        self.wrapped_tools[tname] = w
        return w

    def emit_delegate_wrappers(self) -> list[str]:
        out: list[str] = []
        for tname, w in self.wrapped_tools.items():
            t = self.tools.get(tname) or {}
            bi = _builtin(tname)
            sig = t.get("sig") or (bi or {}).get("sig")
            if not str(t.get("body") or t.get("command") or "").strip() and bi:
                sig = bi["sig"]
            params, ptypes, _ = _parse_sig(sig)
            ann = []
            for p, ty in zip(params, ptypes):
                py = {"int": "int", "float": "float", "bool": "bool"}.get(ty.strip().lower(), "str")
                ann.append(f"{_ident(p)}: {py}")
            doc = str(t.get("doc") or (bi or {}).get("doc") or f"The `{tname}` tool.")
            out.append(f"def {w}({', '.join(ann)}) -> str:")
            out.append(f"    {doc!r}")
            call = ", ".join(f"{_ident(p)}={_ident(p)}" for p in params)
            out.append(f"    _r = {_ident(tname)}({call})")
            out.append("    return _r if isinstance(_r, str) else json.dumps(_r, default=str)")
            out.append(f"{w}.__name__ = {tname!r}")
            out.append("")
        return out

    # ---- the target-neutral plan ------------------------------------------
    def plan_node(self, n: dict, back: set) -> dict:
        """What one instruction does, independent of the framework that will run it.

        kind  "slot"      an SU slot: schema / instruction / tools; the target makes the agent
              "workers"   a data-parallel PARALLEL: one worker slot per list element
              "code"      DU lines over the carry file `st` (already target-neutral)
              "return"    RETURN: the report
        routes            [(label, guard|None)] when the node decides its successor in code
        """
        nid = str(n["id"])
        op = self._ntype(n)
        reads = [str(r) for r in _list(n.get("reads"))]
        writes = [str(w) for w in _list(n.get("writes"))]
        tool = self._node_tool(n)
        p: dict = {"id": nid, "op": op, "fn": "n_" + self.pyid[nid], "reads": reads, "writes": writes,
                   "unit": "model" if op in SEM_OPS else "code", "code": [], "routes": None,
                   "cap": 0, "advance": None, "doc": str(n.get("doc") or "").strip().splitlines()[:1],
                   "generated": str(n.get("_generated") or "")}
        if op in SEM_OPS or (op in ("OBSERVE", "COMPUTE") and not tool and not n.get("body")):
            if op not in SEM_OPS:
                self.deviations.append(f"{op} '{nid}' has no tool or body (hollow, §9.3); re-owned to an EXTRACT slot")
                op_eff, p["unit"] = "EXTRACT", "model (re-owned)"
            else:
                op_eff = op
            if op_eff == "MUTATE":
                self.deviations.append(
                    f"MUTATE '{nid}' lowers as a whole-value revision slot (the prior value is an operand), "
                    "not a verified diff (§4.1 SHOULD)")
            # A GENERATE into ONE text carry is unconstrained text (§4.1): a plain-text
            # agent. Wrapping a document body in a JSON string field buys nothing.
            wt = str(self.carries.get(writes[0], {}).get("type") or "str").strip().lower() if len(writes) == 1 else ""
            plain = (op_eff == "GENERATE" and len(writes) == 1 and wt in ("str", "any", "")
                     and not str(n.get("output") or "").strip())
            schema, cls = ([], "") if plain else self._slot_schema(n, writes)
            instr = self._slot_instruction(n, op_eff)
            if plain:
                instr = instr.replace("Respond only with the requested fields.",
                                      "Respond with the content only — no preamble, no commentary.")
            tools: list[str] = []
            if op_eff == "DELEGATE":
                tools = [w for w in (self._delegate_tool(str(x)) for x in _list(_dict(n.get("autonomy")).get("tools"))) if w]
                if not tools:
                    self.deviations.append(f"DELEGATE '{nid}' has no usable tools; it runs as a plain slot")
            p.update(kind="slot", opcode=op_eff, plain=plain, schema=schema, cls=cls, instr=instr,
                     tools=tools, agent="agent_" + self.pyid[nid])
        elif op == "RETURN":
            p.update(kind="return")
        elif op == "PARALLEL" and (
                next((r for r in reads if str(self.carries.get(r, {}).get("type", "")).startswith("list")), "")
                or isinstance(_dict(n.get("concurrency")).get("spawn"), list)):
            list_src = next((r for r in reads if str(self.carries.get(r, {}).get("type", "")).startswith("list")), "")
            spawn = _dict(n.get("concurrency")).get("spawn")
            items = f"_get(st, {list_src!r})" if list_src else repr([str(s) for s in spawn])
            p.update(kind="workers", unit="code (fan-out of model workers)", items=items,
                     agent="worker_" + self.pyid[nid], cls="Worker_" + self.pyid[nid],
                     schema=[f"class Worker_{self.pyid[nid]}(BaseModel):",
                             "    result: str = Field(description='the result for this one sub-task')"],
                     instr=self._slot_instruction(n, "GENERATE")
                     + "\n\nYou are handling exactly ONE sub-task, given in the user message.")
        else:
            p["kind"] = "code"
            code = p["code"]
            # a `recover:` region's instruction reports its outcome into two carries
            # (§10.6) instead of recording an error: the region routes on it
            outc = (f", outcome={[str(n['outcome']), str(n.get('outcome_error') or '')]!r}"
                    if n.get("outcome") else "")
            if op == "CALL":
                proc = str(n.get("procedure") or tool or "").strip()
                if proc and proc in self.tools:
                    surf = str(self.tools[proc].get("surface") or "")
                    code.append(f"sigil_call_tool(st, {nid!r}, {_ident(proc)}, {reads!r}, {writes!r}, {surf!r}{outc})")
                else:
                    self.deviations.append(
                        f"CALL '{nid}' names '{proc}', which is not a tool of this module; it yields an error value (§4.4.3)")
                    if writes:
                        code.append(f"_put(st, {writes[0]!r}, {('[CALL ' + nid + ': procedure ' + repr(proc) + ' is not available in this module]')!r})")
            elif op == "PARALLEL":
                code.append("pass  # structural fan-out: the out-edges run concurrently and rejoin at the join")
            elif op == "ESCALATE":
                p["unit"] = "human"
                code.append(self._escalate_call(n, reads, writes))
            elif tool:
                surf = str(self.tools[tool].get("surface") or op)
                code.append(f"sigil_call_tool(st, {nid!r}, {_ident(tool)}, {reads!r}, {writes!r}, {surf!r}{outc})")
            elif n.get("body") and op in ("COMPUTE", "BRANCH", "LOOP"):
                code.append(f"sigil_compute(st, {nid!r}, {textwrap.dedent(str(n['body'])).strip()!r}, {writes!r}{outc})")
            elif op == "ACT":
                self.deviations.append(
                    f"ACT '{nid}' has no tool; it writes its first text operand to the task's output path (§4.3.2)")
                code.append(f"sigil_act_write(st, {nid!r}, {reads!r}, {writes!r})")
            elif op == "BRANCH" and writes:
                self.deviations.append(f"BRANCH '{nid}' writes {writes} but has no tool to decide them")
        if self._routing(nid):
            p["routes"] = [(self._label(nid, e["to"]), None if _is_sentinel(e.get("guard")) else str(e.get("guard")))
                           for e in self._out(nid)]
            if op == "LOOP" and self._loop_cap(n):
                p["cap"] = self._loop_cap(n)
                # its exits, the routes that do not lead back to it: what it may take
                # once the cap is reached (which edge DFS calls the back edge depends on
                # the order the edges are written in, so it does not tell repeat from exit)
                fwd = [e for e in self._out(nid) if not self._reaches(e["to"], nid)]
                fwd = fwd or [e for e in self._out(nid) if (nid, e["to"]) not in back]
                p["advance"] = [self._label(nid, e["to"]) for e in fwd] or None
                if all(_is_sentinel(e.get("guard")) for e in self._out(nid)):
                    self.deviations.append(
                        f"LOOP '{nid}' has no guarded edge, so no verdict (§4.4.2); it repeats until its "
                        "cap, then goes forward")
        elif op == "LOOP" and len(self._out(nid)) > 1 and not self._loop_cap(n):
            self.deviations.append(f"LOOP '{nid}' declares no cap (§4.4.2); bounded only by the step budget")
        p["headline"] = p["op"] + " · " + p["unit"] + (" — " + p["doc"][0][:140] if p["doc"] else "")
        return p

    def _escalate_call(self, n: dict, reads: list[str], writes: list[str]) -> str:
        """ESCALATE (§4.6): ask a person, write the answer and `<id>__status`."""
        nid = str(n["id"])
        ans = writes[0] if writes else ""
        t = str(self.carries.get(ans, {}).get("type") or "str").strip()
        td = _dict(self.types.get(t))
        options = [str(m) for m in _list(td.get("members"))] if td.get("kind") == "enum" else (
            ["yes", "no"] if t.lower() == "bool" else None)
        try:
            timeout = float(n["timeout"]) if n.get("timeout") is not None else None
        except (TypeError, ValueError):
            timeout = None
            self.deviations.append(f"ESCALATE '{nid}' has a timeout that is not a number; it waits without one")
        doc = str(n.get("doc") or "").strip()
        return (f"sigil_escalate(st, {nid!r}, {doc!r}, {reads!r}, {ans!r}, {_status_carry(nid)!r}, "
                f"{options!r}, {timeout!r})")

    def route_call(self, p: dict, st: str = "st") -> str:
        """The sigil_decide(...) expression for a routing node."""
        rec = ""
        if str(p.get("generated") or "").startswith("recover:"):
            # a recovery region's check: a dead-end there is an unrecovered failure (§10.6)
            base = str(p["generated"])[len("recover:"):]
            if p["id"] == base + "__check":
                n = self.nidx.get(base) or {}
                rec = f", recovering={[base, str(n.get('outcome_error') or '')]!r}"
        return (f"sigil_decide({st}, {p['id']!r}, {p['routes']!r}, loop_cap={p['cap']}, "
                f"advance={p['advance']!r}, visits=_v{rec})")

    def _label(self, src: str, dst: str) -> str:
        return f"{src}->{dst}"

    def prepare(self) -> None:
        """Run the analysis once; every target's emit() starts here."""
        if not self.nodes:
            raise ValueError("AG-IR has no nodes")
        self.back = self._back_edges()
        self.reach = self._reachable()
        self._analyze_joins()
        self.entry = str(self.nodes[0]["id"])
        rets = [n for n in self.nodes if self._ntype(n) == "RETURN"]
        if len(rets) != 1:
            self.deviations.append(f"module has {len(rets)} RETURN instructions (§4.5 requires exactly one)")
        self.plans: list[dict] = []
        for n in self.nodes:
            if str(n["id"]) not in self.reach:
                self.deviations.append(f"instruction '{n['id']}' is unreachable from the entry; not lowered")
                continue
            self.plans.append(self.plan_node(n, self.back))
        # a recovery region's retry edges are bounded by its attempt counter and its one
        # escalation (agir_expand.py), not by a LOOP cap
        cyc = [f"{a}->{b}" for a, b in sorted(self.back - _recover_back_edges(self.ir))]
        if cyc and not any(self._ntype(n) == "LOOP" and self._loop_cap(n) for n in self.nodes):
            self.deviations.append(
                f"cycle(s) {', '.join(cyc)} carry no LOOP cap; bounded only by the step budget (SIGIL_STEP_BUDGET)")

    def successors(self, nid: str) -> list[str]:
        return [e["to"] for e in self._out(nid) if e["to"] in self.reach]

    # ---- whole-module assembly (shared) ------------------------------------
    TARGET = ""            # "adk" | "openai-agents" | "maf"
    FRAMEWORK = ""         # human name, for the docstring
    ADAPTER = ""           # assets/<file> appended after the core runtime
    INSTALL = ""           # the pip line
    RUN_HINTS: list = []   # extra "how to run" lines
    DEFAULT_MODEL = ""
    SHAPE = ""             # one sentence on how the framework carries the structure

    def assemble(self, agents: list[str], body_sections: list[tuple[str, list[str]]], tail: list[str]) -> str:
        devs = list(dict.fromkeys(self.deviations))
        doc = [f'"""{self.skill} — a {self.FRAMEWORK} program compiled by Sigil from AG-IR.', ""]
        if self.description:
            doc += [textwrap.fill(self.description.replace('"""', "'''"), 88), ""]
        doc += [
            "GENERATED — do not edit. Change the AG-IR and re-lower it:",
            f"    sigil lower {self.skill}.agir --target {self.TARGET}",
            "",
            "Run it:",
            f"    {self.INSTALL}",
            '    python agent.py "<task>" [--<input> <value> ...]',
            *[f"    {h}" for h in self.RUN_HINTS],
            "",
            f"Model: SIGIL_MODEL (default {self.DEFAULT_MODEL}).",
            "",
            *textwrap.wrap("Structure, not prompting: " + self.SHAPE + " Every DU instruction is plain Python the "
                           "program runs by construction; a model only fills typed slots and never chooses a "
                           "transition — guards are evaluated in code.", 88),
        ]
        if devs:
            doc += ["", "DEVIATIONS from the AG-IR as written (ais-spec §10.3):"]
            doc += ["  - " + textwrap.shorten(d.replace('"""', "'''"), 200) for d in devs]
        doc.append('"""')
        entry_reads = [str(r) for r in _list(self.nodes[0].get("reads"))]
        tables = self.emit_tables(entry_reads)
        tables.append(f"SIGIL_NODE_IDS = {[p['id'] for p in self.plans]!r}")
        types, tools, wrappers = self.emit_types(), self.emit_tools(), self.emit_delegate_wrappers()
        parts = ["\n".join(doc), runtime_text(self.ADAPTER)]
        parts.append("# ===== TABLES (carry file, types, knowledge) =====\n" + "\n".join(tables))
        if types:
            parts.append("# ===== TYPES =====\n" + "\n".join(types))
        if tools:
            parts.append("# ===== TOOLS (the DU's code, verbatim from the AG-IR) =====\n" + "\n".join(tools))
        if wrappers:
            parts.append("# ===== DELEGATE TOOL SURFACE (typed tool wrappers) =====\n" + "\n".join(wrappers))
        if agents:
            parts.append("# ===== SLOTS (SU: one agent per semantic instruction) =====\n" + "\n".join(agents))
        for title, lines in body_sections:
            parts.append(f"# ===== {title} =====\n" + "\n".join(lines))
        parts.append(f"SIGIL_DEVIATIONS = {devs!r}")
        parts.extend(tail)
        return "\n\n\n".join(p.rstrip() for p in parts) + "\n"

    def slot_schema_lines(self) -> list[str]:
        out: list[str] = []
        for p in self.plans:
            if p.get("schema"):
                out += p["schema"] + [""]
        return out


def _builtin(name: str) -> dict | None:
    # Lazily: run as a script this module is `__main__` AND, imported by a target
    # module, `agir_lower` — two copies, two tables. Filling whichever copy is asked
    # means a builtin never lowers as hollow just because of how we were started.
    if not BUILTINS:
        load_toolib_builtins()
    return BUILTINS.get(str(name or ""))


# The standard tool library (toolib.py). targets.jac injects the live table; standalone
# use (the tests, the CLI below) imports the same table, so a builtin-named tool
# lowers identically either way.
BUILTINS: dict[str, dict] = {}


def load_toolib_builtins() -> dict:
    try:
        from .toolib import BUILTINS as table
    except ImportError:
        if _HERE not in sys.path:
            sys.path.insert(0, _HERE)
        from toolib import BUILTINS as table
    for k, v in table.items():
        BUILTINS.setdefault(k, v)
    return BUILTINS


TARGETS = {
    "adk": ("adk_lower", "AdkLowering"),
    "openai-agents": ("openai_agents_lower", "OpenAIAgentsLowering"),
    "maf": ("maf_lower", "MafLowering"),
}
TARGET_ALIASES = {"google-adk": "adk", "openai": "openai-agents", "agentkit": "openai-agents",
                  "openai-agentkit": "openai-agents", "agents-sdk": "openai-agents",
                  "microsoft": "maf", "agent-framework": "maf", "microsoft-agent-framework": "maf"}


# Lowering classes handed over by name. A host that ships only the modules it can see
# imported (neojac's build) registers each target's class here, so no target module is
# looked up by string at run time.
LOWERINGS: dict[str, type] = {}


def register_lowering(target: str, cls: type) -> None:
    LOWERINGS[str(target)] = cls


def lowering_class(target: str):
    import importlib
    t = TARGET_ALIASES.get(str(target).lower(), str(target).lower())
    if t not in TARGETS:
        raise ValueError(f"unknown target '{target}' (one of: {', '.join(TARGETS)})")
    if t in LOWERINGS:
        return LOWERINGS[t]
    mod, cls = TARGETS[t]
    if __package__:
        m = importlib.import_module("." + mod, __package__)
    else:
        # standalone (python agir_lower.py, `-I` included): the target modules are siblings
        if _HERE not in sys.path:
            sys.path.insert(0, _HERE)
        m = importlib.import_module(mod)
    return getattr(m, cls)


def lower_to(target: str, ir: dict, name: str = "") -> dict:
    """Lower a parsed AG-IR for one target. Returns {source, deviations, root, target}."""
    lw = lowering_class(target)(ir, name)
    src = lw.emit()
    return {"source": src, "deviations": list(dict.fromkeys(lw.deviations)), "root": lw.wname,
            "target": lw.TARGET, "exports": lw.EXPORTS}


def write_package(source: str, out_dir: str, package: str, exports: list[str]) -> str:
    """<out_dir>/<package>/agent.py (+ an __init__.py re-exporting the entry objects,
    the layout `adk web` and the MAF DevUI discover). Returns the agent.py path."""
    pkg_dir = os.path.join(out_dir, _ident(package))
    os.makedirs(pkg_dir, exist_ok=True)
    path = os.path.join(pkg_dir, "agent.py")
    with open(path, "w", encoding="utf-8") as f:
        f.write(source)
    os.chmod(path, 0o755)
    with open(os.path.join(pkg_dir, "__init__.py"), "w", encoding="utf-8") as f:
        f.write("from . import agent\n" + "".join(f"from .agent import {e}\n" for e in exports))
    return path


def parse_agir_file(text: str) -> dict:
    """A plain-YAML reader for standalone use (the Jac seam uses load_agir instead)."""
    import yaml
    fm: dict = {}
    text = text.lstrip()
    m = re.match(r"^---\n(.*?)\n---\n(.*)$", text, re.S)
    if m:
        fm = yaml.safe_load(m.group(1)) or {}
        text = m.group(2)
    ir = yaml.safe_load(text) or {}
    ir["_frontmatter"] = fm
    return ir


def main(argv: list[str]) -> int:
    """python agir_lower.py <file.agir> [out_dir] [--target adk|openai-agents|maf]"""
    target, args = "adk", []
    i = 0
    while i < len(argv):
        if argv[i] == "--target" and i + 1 < len(argv):
            target = argv[i + 1]
            i += 2
            continue
        args.append(argv[i])
        i += 1
    if not args:
        print(main.__doc__)
        return 2
    load_toolib_builtins()
    res = lower_to(target, parse_agir_file(open(args[0], encoding="utf-8").read()),
                   os.path.splitext(os.path.basename(args[0]))[0])
    p = write_package(res["source"], args[1] if len(args) > 1 else ".", res["root"], res["exports"])
    print(p)
    for d in res["deviations"]:
        print("  deviation:", d)
    return 0


if __name__ == "__main__":
    import sys
    sys.exit(main(sys.argv[1:]))
