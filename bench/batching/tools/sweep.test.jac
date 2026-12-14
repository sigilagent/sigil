"""The sweep harness: the baseline matching rule, program selection, and K end to
end in the expected call count. Run: jac test bench/batching/tools/sweep.test.jac"""

import os;

def _fx(name: str) -> str {
    return os.path.join(fixtures_dir(), name + ".agir");
}

test "outputs match the baseline up to case, quotes, inner whitespace and trailing punctuation" {
    assert norm("  Positive. ") == "positive";
    assert norm("\"dana.whitfield@northwind.io\"") == "dana.whitfield@northwind.io";
    assert norm("The  review is\nnegative!") == "the review is negative";
    assert norm("positive") != norm("negative");
    assert baseline_accuracy(["Positive.", "neutral", "x"], ["positive", "negative", "x"]) == 2 / 3;
    assert baseline_accuracy([], ["a", "b"]) == 0.0;
}

test "only programs with a batchable PARALLEL and a data file are swept" {
    sel = select([_fx("review_sentiment"), _fx("field_extract"), _fx("neg_tools"), _fx("neg_fixed_branch")],
                 os.path.join(fixtures_dir(), "data"));
    kept = [os.path.basename(str(k[0])) for k in sel[0]];
    assert kept == ["review_sentiment.agir", "field_extract.agir"], kept;
    why = {os.path.basename(str(s[0])): str(s[1]) for s in sel[1]};
    assert "has_tools" in why["neg_tools.agir"], why;
    assert "not_list_source" in why["neg_fixed_branch.agir"], why;
}

test "a directory of programs is discovered in a stable order" {
    found = [os.path.basename(p) for p in discover([fixtures_dir()])];
    assert found == ["field_extract.agir", "neg_fixed_branch.agir", "neg_tools.agir", "review_sentiment.agir"], found;
}

test "K flows end to end into the expected call count" {
    p = _fx("review_sentiment");
    assert calls_per_run(p, 50, "1") == 50;     # K=1: the per-item path
    assert calls_per_run(p, 50, "4") == 13;
    assert calls_per_run(p, 50, "8") == 7;
    assert calls_per_run(p, 50, "all") == 1;
    assert calls_per_run(p, 0, "4") == 0;
    # as the runtime's _batch_k: 1 or less runs per-item, a non-whole number keeps the IR's k (4)
    assert calls_per_run(p, 50, "0") == 50;
    assert calls_per_run(p, 50, "-2") == 50;
    assert calls_per_run(p, 50, "\u00b2") == 13;
    assert calls_per_run(p, 50, "4.0") == 13;
    # a program with nothing to batch keeps one call per item at any K
    assert calls_per_run(_fx("neg_tools"), 20, "4") == 20;
}
