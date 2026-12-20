# Tests for sigil_connect — annex of sigil_connect.jac
# (`jac test src/sigil_connect.jac`). Offline: the tier logic runs on rows built
# here, and nothing signs in, pulls a model or asks Ollama anything.

import os;

def _fake(pid: str, connected: bool, models: list[str]) -> dict[str, any] {
    return {"id": pid, "label": pid, "kind": "", "about": "", "connected": connected,
            "account": "", "detail": "connected" if connected else "not connected", "models": models, "env": ""};
}

test "provider_of: each prefix lands on its route" {
    assert provider_of("chatgpt-plan/gpt-x") == "chatgpt";
    assert provider_of("chatgpt/gpt-x") == "chatgpt";      # the spelling plan_model translates
    assert provider_of("claude-cc/opus") == "claude-code";
    assert provider_of("ollama_chat/qwen3:8b") == "ollama";
    assert provider_of("ollama_chat/glm-5.3:cloud") == "ollama";        # through the signed-in local daemon
    assert provider_of("ollama-cloud/glm-5.3") == "ollama-cloud";       # ollama.com's API directly
    assert provider_of("openrouter/openrouter/auto") == "openrouter";
    assert provider_of("gpt-5") == "openai";
    assert provider_of("chatgpt-4o-latest") == "openai";   # the API model, not the plan
    assert provider_of("anthropic/claude-sonnet-5-5") == "anthropic";
    assert provider_of("claude-sonnet-4-6") == "anthropic";
    assert provider_of("gemini/gemini-2.5-flash") == "gemini";
    assert provider_of("zai/glm-4.6") == "zai";
    assert provider_of("mystery/model") == "";
}

test "suggest_tiers: subscriptions take the frontier, the cheap model the small tier" {
    rows = [_fake("chatgpt", True, ["chatgpt-plan/gpt-a", "chatgpt-plan/gpt-a-mini"]), _fake("openai", True, [])];
    t = suggest_tiers(rows);
    assert t["frontier"] == "chatgpt-plan/gpt-a";
    assert t["chat"] == "chatgpt-plan/gpt-a";
    assert t["small"] == "chatgpt-plan/gpt-a-mini";
    assert t["router"] == t["small"];
}

test "suggest_tiers: Claude Code is a frontier, never the small tier while anything else is there" {
    rows = [_fake("claude-code", True, ["claude-cc/opus"]), _fake("openai", True, [])];
    t = suggest_tiers(rows);
    assert t["frontier"] == "claude-cc/opus";
    assert t["small"] == "openai/gpt-5-mini";
}

test "suggest_tiers: one route alone covers every tier" {
    t = suggest_tiers([_fake("anthropic", True, [])]);
    assert t["frontier"] == "anthropic/claude-sonnet-5-5";
    assert t["small"] == "anthropic/claude-haiku-5-5";
}

test "suggest_tiers: nothing connected suggests nothing" {
    t = suggest_tiers([_fake("chatgpt", False, []), _fake("openai", False, [])]);
    assert t["frontier"] == "";
    assert t["small"] == "";
}

test "tiers_for: the route you picked takes the frontier; a CLI does not take the small tier" {
    rows = [_fake("claude-code", True, ["claude-cc/opus"]), _fake("chatgpt", True, ["chatgpt-plan/gpt-a"])];
    t = tiers_for("claude-code", rows);
    assert t["frontier"] == "claude-cc/opus";
    assert t["small"] == "chatgpt-plan/gpt-a";
    assert tiers_for("openai", rows) == {};   # not connected: nothing to offer
}

test "model_ready: a tier on a disconnected route says why" {
    rows = [_fake("chatgpt", False, []), _fake("openai", True, [])];
    bad = model_ready("chatgpt-plan/default", rows);
    assert not bad["ok"];
    assert bad["provider"] == "chatgpt";
    assert bool(bad["why"]);
    assert model_ready("openai/gpt-5", rows)["ok"];
    assert not model_ready("", rows)["ok"];
}

test "model_ready: an Ollama model has to be pulled, not just Ollama running" {
    rows = [_fake("ollama", True, ["ollama_chat/qwen3:8b"])];
    assert model_ready("ollama_chat/qwen3:8b", rows)["ok"];
    assert not model_ready("ollama_chat/llama3:70b", rows)["ok"];
}

test "model_ready: a provider Sigil cannot check is not blocked" {
    assert model_ready("mystery/model", [])["ok"];
}

test "gate_on: default on, and the flag turns it off" {
    old = os.environ.get("SIGIL_REQUIRE_CONNECTION");
    if "SIGIL_REQUIRE_CONNECTION" in os.environ { del os.environ["SIGIL_REQUIRE_CONNECTION"]; }
    assert gate_on();
    for v in ["0", "false", "off", "no"] {
        os.environ["SIGIL_REQUIRE_CONNECTION"] = v;
        assert not gate_on(), v;
    }
    os.environ["SIGIL_REQUIRE_CONNECTION"] = "1";
    assert gate_on();
    if old is None { del os.environ["SIGIL_REQUIRE_CONNECTION"]; } else { os.environ["SIGIL_REQUIRE_CONNECTION"] = str(old); }
}

test "_billions: Ollama's parameter sizes" {
    assert _billions("8.2B") == 8.2;
    assert _billions("500M") == 0.5;
    assert _billions("") == 0.0;
}

test "every route has a status row and a way to connect it" {
    for p in PROVIDERS {
        assert bool(how_to(str(p[0]))), str(p[0]);
        assert str(_row(str(p[0]))["id"]) == str(p[0]);
    }
    for k in KEYED.keys() { assert str(KEYED[k][0]).endswith("_API_KEY"), str(k); }
}

test "is_cloud_tag: Ollama's cloud suffixes" {
    assert is_cloud_tag("ollama_chat/glm-5.3:cloud");
    assert is_cloud_tag("gpt-oss:120b-cloud");
    assert not is_cloud_tag("ollama_chat/qwen3:8b");
}

test "model_ready: a :cloud model through a running Ollama needs no pull" {
    rows = [_fake("ollama", True, ["ollama_chat/qwen3:8b"])];
    assert model_ready("ollama_chat/glm-5.3:cloud", rows)["ok"];
    assert not model_ready("ollama_chat/glm-5.3:cloud", [_fake("ollama", False, [])])["ok"];
}

test "suggest_tiers: the Ollama Cloud API alone covers every tier" {
    t = suggest_tiers([_fake("ollama-cloud", True, [])]);
    assert t["frontier"].startswith("ollama-cloud/");
    assert t["small"].startswith("ollama-cloud/");
}

test "search providers: listed as connections, never a tier" {
    for pid in SEARCH_IDS {
        assert str(_row(pid)["role"]) == "search", pid;
        assert tiers_for(pid, [_fake(pid, True, [])]) == {}, pid;
    }
    assert str(_row("chatgpt")["role"]) == "model";
    rows = [_fake("tavily", True, []), _fake("serper", True, []), _fake("openai", True, [])];
    rows[0]["role"] = "search";
    rows[1]["role"] = "search";
    assert [str(r["id"]) for r in model_rows(rows)] == ["openai"];
    # Connected search alone suggests no model for any tier.
    t = suggest_tiers([_fake("tavily", True, []), _fake("serper", True, [])]);
    assert t["frontier"] == "" and t["small"] == "", str(t);
    assert "sigil-agent connect tavily" in how_to("tavily");
    import from .sigil_search { SPECS }
    for pid in SEARCH_SIGNIN {
        assert pid in SEARCH_IDS and pid in dict(SPECS), pid;
        assert ("sigil-agent connect " + pid) in how_to(pid), pid;
    }
}

test "tavily: a fresh SIGIL_HOME is not signed in, and the row says so" {
    import tempfile;
    prev = os.environ.get("SIGIL_HOME");
    os.environ["SIGIL_HOME"] = tempfile.mkdtemp();
    st = provider_status("tavily");
    if prev is None { os.environ.pop("SIGIL_HOME", None); } else { os.environ["SIGIL_HOME"] = prev; }
    assert not st["connected"];
    assert str(st["detail"]) == "not signed in";
    assert st["models"] == [];
}
