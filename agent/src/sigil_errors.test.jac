# Tests for sigil_errors — annex of sigil_errors.jac (`jac test sigil_errors.jac`).
# The friendly mapping is pure string work; log_error is exercised against a
# throwaway SIGIL_HOME. install_error_log is NOT run here — it mutates
# process-global logging, which would eat the test runner's own output.

test "a provider 404 names the rejected model and the tier fix" {
    e = ("litellm.APIConnectionError: claude-cc: the CLI failed (404): There's an "
         + "issue with the selected model (opus-4-8). It may not exist or you may "
         + "not have access to it. Run --model to pick a different model.");
    msg = friendly_llm_error(e, "", "chat");
    assert "opus-4-8" in msg;                       # pulled from the provider text
    assert "isn't available" in msg;
    assert "sigil-agent configure chat_model" in msg;
    assert "error.log" in msg;                      # points at the full story
    assert "Traceback" not in msg;
}

test "the wrapping APIConnectionError does not misroute a 404 to 'network'" {
    # litellm wraps provider failures in APIConnectionError — the class name
    # must not trip the network branch when the payload is a plain 404.
    msg = friendly_llm_error("litellm.APIConnectionError: NotFoundError: no model");
    assert "isn't available" in msg;
}

test "auth, rate-limit, timeout and refused-connection each get their own sentence" {
    a = friendly_llm_error("AuthenticationError: invalid x-api-key", "gpt-4o", "chat");
    assert "credentials" in a and "gpt-4o" in a;
    r = friendly_llm_error("RateLimitError: 429 too many requests");
    assert "rate-limiting or overloaded" in r;
    t = friendly_llm_error("claude chat timed out after 300s (SIGIL_CLAUDE_TIMEOUT)");
    assert "timed out" in t;
    c = friendly_llm_error("APIConnectionError: [Errno 61] Connection refused", "ollama_chat/qwen3:8b");
    assert "couldn't reach" in c and "ollama_chat/qwen3:8b" in c;
}

test "a stubbed-out byLLM is reported as a missing install, not a bad model" {
    # What byLLM raises when jac provisioned no `llm` capability: the _optdeps
    # stub has no `completion`, and the AttributeError says nothing about models.
    msg = friendly_llm_error(
        "AttributeError: 'types.SimpleNamespace' object has no attribute 'completion'",
        "gpt-5", "frontier"
    );
    assert "LLM backend isn't installed" in msg;
    assert "jac install" in msg;
    assert "[byllm]" in msg;
    assert "sigil-agent configure" not in msg;          # not a config problem
    m2 = friendly_llm_error("ModuleNotFoundError: No module named 'litellm'");
    assert "LLM backend isn't installed" in m2;
}

test "an unrecognized failure falls back to its first line, truncated" {
    msg = friendly_llm_error("SomethingOdd: weird\nsecond line never shows");
    assert "the model call failed: SomethingOdd: weird" in msg;
    assert "second line" not in msg;
}

test "without a tier the fix points at `sigil-agent models set`" {
    msg = friendly_llm_error("404 model does not exist");
    assert "sigil-agent models set" in msg;
}

test "log_error appends context + traceback to the sigil error log" {
    import os;
    import tempfile;
    old = os.environ.get("SIGIL_HOME");
    tmp = tempfile.mkdtemp();
    os.environ["SIGIL_HOME"] = tmp;
    try {
        p = log_error("unit test turn", ValueError("boom"));
        assert p.startswith(tmp);
        assert p.endswith(os.path.join("log", "error.log"));
        with open(p) as f { body = f.read(); }
        assert "unit test turn" in body;
        assert "boom" in body;
        # a second entry appends, never truncates
        _ = log_error("second entry", None);
        with open(p) as f { body2 = f.read(); }
        assert "unit test turn" in body2 and "second entry" in body2;
    } finally {
        if old { os.environ["SIGIL_HOME"] = old; }
        else { _ = os.environ.pop("SIGIL_HOME", None); }
    }
}

test "a missing Claude CLI is an install/PATH problem, not an unavailable model" {
    # `claude` absent raises FileNotFoundError, and lowercased
    # "filenotfounderror" CONTAINS "notfounderror" — so the generic 404 branch
    # used to match first and blame the model, advising `sigil-agent models set`,
    # which cannot fix a PATH.
    e = ("FileNotFoundError: [Errno 2] No such file or directory: 'claude'\n"
         + "src.sigil_claude_cc.ClaudeCCError: `claude` not found on PATH — "
         + "install Claude Code or set SIGIL_CLAUDE_BIN");
    msg = friendly_llm_error(e, "claude-cc/opus", "frontier");
    assert "Claude Code CLI isn't installed" in msg;
    assert "SIGIL_CLAUDE_BIN" in msg;
    assert "isn't available on this provider" not in msg;
}

test "a session limit reports when it resets, not just 'try again'" {
    # The reset time is the only actionable part and was reaching the error log
    # while stderr said only "wait a moment".
    e = ("claude-cc: the CLI failed (429): You've hit your session limit · "
         + "resets 11:20am (America/Detroit)");
    msg = friendly_llm_error(e, "claude-cc/opus", "frontier");
    assert "session limit" in msg;
    assert "11:20am" in msg;
    # an ordinary rate limit keeps the generic sentence
    r = friendly_llm_error("litellm.RateLimitError: 429 slow down", "gpt-5");
    assert "rate-limiting or overloaded" in r;
}

test "an empty provider balance says so instead of 'wait a moment'" {
    o = friendly_llm_error("litellm.RateLimitError: RateLimitError: OpenAIException - You have no credits remaining. Add credits to continue using the API", "gpt-5", "frontier");
    assert ("no credits left" in o) and ("gpt-5" in o), o;
    assert "wait a moment" not in o, o;
    a = friendly_llm_error("BadRequestError: Your credit balance is too low to access the Anthropic API", "claude-sonnet-4-5");
    assert "no credits left" in a, a;
    q = friendly_llm_error("Error code: 429 - {'error': {'code': 'insufficient_quota'}}", "gpt-5");
    assert "no credits left" in q, q;
}

test "a graph-store failure is not blamed on the model" {
    s = friendly_llm_error("PgWireError: {'C': '08006', 'M': 'connection lost mid-transaction; retry'}", "gpt-5");
    assert "graph store" in s, s;
    assert "model call failed" not in s, s;
    l = friendly_llm_error("55P03 canceling statement due to lock timeout", "gpt-5");
    assert ("graph store" in l) and ("timed out" not in l), l;
}

test "a provider Sigil owns keeps its own sentence" {
    # sigil_chatgpt already names the fix; the generic 429 branch would say
    # "wait a moment" instead of where the limit is managed.
    m = friendly_llm_error("litellm.AuthenticationError: chatgpt: your ChatGPT plan's usage limit for Sigil is reached — see https://chatgpt.com/settings/usage LiteLLM Retried: 0 times", "chatgpt/default", "frontier");
    assert m.startswith("your ChatGPT plan's usage limit for Sigil is reached"), m;
    assert "chatgpt.com/settings/usage" in m, m;
    assert "LiteLLM Retried" not in m, m;
    assert "wait a moment" not in m, m;
}
