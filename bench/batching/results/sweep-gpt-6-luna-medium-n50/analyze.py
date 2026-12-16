"""Verify and summarize the gpt-6-luna evaluation without inference."""
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "tools"))
from luna_analysis import analyze

if __name__ == "__main__":
    analyze(HERE, "chatgpt-plan/gpt-6-luna")
