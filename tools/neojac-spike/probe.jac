"""What sigilc needs of a platform: CPython's ast, PyYAML, files and a child process."""

import ast;
import json;
import os;
import subprocess;
import sys;
import textwrap;
import yaml;

glob AGIR: str = """
name: refund
nodes:
  - {id: fetch, type: TOOL, writes: [amount]}
  - {id: approve, type: ESCALATE, reads: [amount], writes: [approved]}
tools:
  fetch: |
    def fetch(order_id: str) -> int:
        return len(order_id) * 10
""";

def tool_names(source: str) -> list[str];

with entry {
    if len(sys.argv) > 1 and sys.argv[1] == "--child" {
        print("42");
        sys.exit(0);
    }
    out = sys.argv[1] if len(sys.argv) > 1 else "out";
    doc = yaml.safe_load(AGIR);
    names = tool_names(doc["tools"]["fetch"]);
    os.makedirs(os.path.join(out, "refund"), exist_ok=True);
    path = os.path.join(out, "refund", "agent.py");
    with open(path, "w") as f {
        f.write(doc["tools"]["fetch"]);
    }
    child = subprocess.run([sys.executable, "--child"], capture_output=True, text=True, timeout=60);
    summary = {
        "platform": sys.platform,
        "nodes": len(doc["nodes"]),
        "tools": names,
        "written": os.path.exists(path),
        "child": child.stdout.strip(),
        "executable": sys.executable,
    };
    print(json.dumps(summary));
    if names != ["fetch"] or not summary["written"] or summary["child"] != "42" {
        sys.exit(1);
    }
}
