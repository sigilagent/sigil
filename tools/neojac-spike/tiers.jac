"""Model tiers as classes: the one answering a call is chosen per class, its model ID at run time."""

import from stdjac { LLM, Effort }

obj Frontier(LLM) {
    has effort: Effort = Effort.HIGH;
}

obj Small(LLM) {}

def plan(task: str) -> str by Frontier();

def run_step(step: str, picked: str) -> str by Small(model=picked);

sem plan = "Write a step-by-step plan for a task.";
sem run_step = "Carry out one step.";

with entry {
    print("tiers built; no model is asked");
}
