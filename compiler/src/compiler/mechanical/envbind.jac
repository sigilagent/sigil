"""Environment binding (SkillRT AOT Pass 2, mechanized).

SkillRT's finding (arXiv 2604.03088 §Pass-2): skills depend on packages and
commands not guaranteed to exist at runtime; a missing dependency costs a
frontier model +56-69% tokens diagnosing the mismatch and drops weak models to
33-67% success. Their fix — extract a dependency manifest at compile time,
probe presence at install time, bind before the skill runs — is fully
mechanical, so it lands in the MECHANICAL half.

Our own caught-live bugs are exactly this class (pipeline B.9): the
slack-gif-creator `core/` module that was never shipped (ModuleNotFoundError
took the walker down AFTER tokens were spent — the OSP zero was a crash, not a
capability gap), the `sys.executable`-is-the-jac-binary trap, the
canvas-design relative bundle path. Every one was found at RUN time by a
debugging session; all were knowable at COMPILE time from the tool bodies.

Three exports:
  extract_manifest(ir)  -> {"py": {mod: {"pip": name, "tools": [...]}},
                            "bin": {cmd: [tools]}}
  probe_manifest(m)     -> {"missing_py": [[mod, pip, tools]],
                            "missing_bin": [[cmd, tools]]}   (probes THIS runtime)
  preflight_src(m)      -> the `_ENV_MANIFEST` + `_env_preflight()` python
                           source injected into every lowered module ("" when
                           the manifest is empty)

The compile-time probe feeds gate G6_ENV (ai/gates.jac); the emitted preflight
re-probes at `run()` entry on the EXECUTION host — SkillRT's install-time /
run-time split. Imports resolve in the hermetic rt-closure interpreter, so a
missing module cannot be fixed from OUTSIDE the artifact (#149: the agent's
`pip install` lands in an interpreter the closure never sees; under `jac run`
`sys.executable` is the jac binary, and `jac -m pip` IS the closure's pip).
The preflight therefore remediates by default: it installs missing modules
into the artifact-local `.jac/pydeps` beside the module via the closure's own
pip and rejoins that dir to sys.path on every run — the artifact owns its
runtime environment, mutating only its own directory, never the host.
SIGIL_ENV_AUTOBIND=0 opts out. Whatever still cannot bind fails LOUD (stderr
+ AGIR_PROGRESS, naming the probed interpreter and a copy-pasteable install
command) and never raises.
"""

import sys;
import json;
import shutil;
import textwrap;

glob PIP_MAP: dict[str, any] = {
    "fitz": "pymupdf",
    "PIL": "pillow",
    "docx": "python-docx",
    "pptx": "python-pptx",
    "cv2": "opencv-python",
    "yaml": "pyyaml",
    "bs4": "beautifulsoup4",
    "sklearn": "scikit-learn",
    "Crypto": "pycryptodome",
    "dateutil": "python-dateutil",
    "dotenv": "python-dotenv",
    "PyPDF2": "pypdf2",
    "pdf2image": "pdf2image",
    "markdown_it": "markdown-it-py",
    "jwt": "pyjwt",
    "magic": "python-magic",
    "gifski": "gifski",
    "moviepy": "moviepy",
    "imageio_ffmpeg": "imageio-ffmpeg",
};

glob _PROVIDED: list[any] = ["byllm", "jaclang", "mtllm", "jac"];

glob _SHELL_NOISE: list[any] = [
    "cd",
    "ls",
    "cat",
    "echo",
    "mkdir",
    "cp",
    "mv",
    "rm",
    "tar",
    "touch",
    "test",
    "true",
    "false",
    "set",
    "export",
    "source",
    "if",
    "then",
    "else",
    "elif",
    "fi",
    "for",
    "while",
    "do",
    "done",
    "case",
    "esac",
    "exit",
    "return",
    "shift",
    "read",
    "wait",
    "trap",
    "printf",
    "pwd",
    "chmod",
    "chown",
    "sleep",
    "head",
    "tail",
    "grep",
    "sed",
    "awk",
    "cut",
    "sort",
    "uniq",
    "wc",
    "tee",
    "xargs",
    "find",
    "which",
    "env",
    "sh",
    "bash",
    "zsh",
    "kill",
    "nohup",
    "ln",
    "date",
    "basename",
    "dirname",
    "const",
    "let",
    "var",
    "function",
    "export",
    "import",
    "module",
    "require",
    "body",
    "html",
    "div",
    "span",
    "class",
    "await",
    "async",
    "def",
    "return",
    "from",
    "with",
    "except",
    "try",
    "raise",
    "pass",
    "elif",
    "lambda",
    "yield",
    "global",
    "nonlocal",
    "del",
    "assert",
    "print",
    "in",
    "is",
    "not",
    "and",
    "or",
    "None",
    "True",
    "False",
];

def _dct(v: any) -> dict[str, any];

def _stdlib_names -> any;

def _top_module(name: any) -> str;

def _body_imports(body: str) -> list[any];

def _command_bins(text: str) -> list[any];

def _looks_shell_body(body: str) -> bool;

def pip_name(mod: str) -> str;

def extract_manifest(ir: any) -> dict[str, any];

def _proc_io_tools(tools: dict[str, any]) -> dict[str, any];

def _unguarded_read_tools(tools: dict[str, any]) -> dict[str, any];

def _fabricated_path_tools(tools: dict[str, any]) -> dict[str, any];

glob _PATHISH_SFX: list[any] = ["_path", "_file", "_dir", "_filename", "_dest", "_target", "_out"];

def _pathish_name(name: str) -> bool;

def _scrape_vars(body: str) -> list[any];

def scraped_path_inputs(tools: any) -> dict[str, any];

glob _OPENER_EXTS: list[list[str]] = [
    [r"(?<![\w.])load_workbook\s*\(|pd\.read_excel\s*\(", ".xlsx"],
    [r"(?<![\w.])Presentation\s*\(", ".pptx"],
    [r"(?<![\w.])Document\s*\(", ".docx"],
    [r"(?<![\w.])(?:PdfReader|PdfFileReader|pdfplumber\.open|fitz\.open)\s*\(", ".pdf"],
    [r"(?<![\w.])pd\.read_csv\s*\(|csv\.(?:DictReader|reader)\s*\(", ".csv"],
    [r"(?<![\w.])yaml\.(?:safe_load|load)\s*\(", ".yaml"],
    [r"(?<![\w.])json\.load\s*\(", ".json"],
];

def path_ext_hint(body: str, name: str) -> list[any];

def exec_subprocess_tools(tools: any) -> list[any];

def runpy_src -> str;

def probe_manifest(manifest: dict[str, any]) -> dict[str, any];

def manifest_empty(manifest: dict[str, any]) -> bool;

def preflight_src(manifest: dict[str, any]) -> str;
