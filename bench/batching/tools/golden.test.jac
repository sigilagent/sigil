"""Flag-off guard for the batching work: with every batching flag unset, the
lowering of each bench program must hash exactly as recorded from `chris`.
Run: jac test bench/batching/tools/golden.test.jac"""

test "batching off lowers every bench program byte-identically to chris" {
    probs = compare(flag_off_hashes(), load_golden());
    assert probs == [], "\n".join(probs);
}

test "the lowering is deterministic within one process" {
    assert flag_off_hashes() == flag_off_hashes();
}

test "a batching flag in the environment does not leak into the reference hashes" {
    import os;
    os.environ["SIGIL_SLOT_BUDGET"] = "0";
    os.environ["SIGIL_BATCH"] = "1";
    try {
        probs = compare(flag_off_hashes(), load_golden());
    } finally {
        del os.environ["SIGIL_SLOT_BUDGET"];
        del os.environ["SIGIL_BATCH"];
    }
    assert probs == [], "\n".join(probs);
}
