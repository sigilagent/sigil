"""The sweep summary: the K-where-accuracy-falls rule, on synthetic aggregates.
Run: jac test bench/batching/tools/summarize.test.jac"""

def _agg(accs_by_k: dict[str, list[float]]) -> dict[str, any] {
    out: dict[str, any] = {};
    for (k, accs) in accs_by_k.items() {
        out[k] = {"acc_mean": sum(accs) / len(accs), "acc_min": min(accs), "acc_max": max(accs)};
    }
    return out;
}

test "K sorts numerically with all last" {
    assert sorted(["all", "8", "1", "16", "2"], key=k_order) == ["1", "2", "8", "16", "all"];
}

test "accuracy falls at the first K whose mean is below the lowest baseline run" {
    f = fall_k(_agg({"1": [0.96, 0.98, 1.0], "2": [0.98, 0.96, 1.0], "4": [0.94, 0.96, 0.98], "8": [0.90, 0.92, 0.94]}));
    # K=2 mean 0.98 and K=4 mean 0.96 are not below the baseline's lowest run (0.96);
    # K=8 mean 0.92 is
    assert f["k"] == "8", f;
    assert f["threshold"] == 0.96, f;
}

test "a K that only dips inside the baseline's own spread is not a fall" {
    f = fall_k(_agg({"1": [0.90, 1.0], "2": [0.92, 0.94], "all": [0.95, 0.91]}));
    assert f["k"] == "", f;
}

test "all can be where accuracy falls, and is checked after every numeric K" {
    f = fall_k(_agg({"1": [1.0], "2": [1.0], "4": [1.0], "8": [1.0], "all": [0.6]}));
    assert f["k"] == "all", f;
}

test "no baseline or no accuracy means no verdict, not a fall" {
    assert fall_k(_agg({"2": [0.5]}))["k"] == "";
    assert fall_k({"1": {"acc_mean": None, "acc_min": None, "acc_max": None}})["k"] == "";
}

test "aggregate averages each (program, size, K) over its runs" {
    rows = [{"program": "p", "size": "5", "k": "1", "run": "0", "accuracy": "1.0", "calls": "5", "prompt_tokens": "100",
             "completion_tokens": "10", "latency_s": "2.0", "fallback_rate": "0", "items_rerun": "0", "tokens_estimated": "True"},
            {"program": "p", "size": "5", "k": "1", "run": "1", "accuracy": "0.8", "calls": "5", "prompt_tokens": "120",
             "completion_tokens": "12", "latency_s": "4.0", "fallback_rate": "0", "items_rerun": "0", "tokens_estimated": "True"}];
    a = aggregate(rows)["p"]["5"]["1"];
    assert (a["runs"], a["acc_min"], a["acc_max"], a["calls"], a["prompt"], a["latency"]) == (2, 0.8, 1.0, 5.0, 110.0, 3.0), a;
    assert abs(a["acc_mean"] - 0.9) < 1e-9, a;
}
