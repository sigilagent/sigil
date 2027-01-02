"""Sessions & transcripts — OpenClaw parity for conversational scope.

A `Session` node holds a rolling transcript of turns keyed by (channel, scope),
where the scope follows the channel's `dm_scope` (main | per-peer | per-channel-peer)
— so two peers on a per-peer channel keep separate transcripts. Transcripts reset
daily (OpenClaw's daily reset). `session_context` projects the recent turns as
run-time context (bounded), and `channels.inbound` records each turn.

A `ChannelChat` node is the same conversation as the chat agent sees it: the
message list a `sigil-agent chat` turn carries (user turns, replies, tool calls and
their results), keyed like the Session. It is what makes a channel an ongoing
chat rather than a string of unrelated tasks. It does not reset daily; it is
bounded instead, and `/new` from the channel starts over. It is its own node, not
a field on Session, so Sessions already on a graph load unchanged.
"""

import time;
import from .sigil_core { awaken, Soul }
import from .hooks { fire_hooks }
import from datetime { date }

edge Sessioned: any --> any {}   # Soul -> Session

node Session {
    has key: str;          # "<channel>:<scope-key>"
    has channel: str = "";
    has scope: str = "";
    has day: str = "";     # yyyy-mm-dd of the current transcript (for the daily reset)
    has turns: list[any] = [];  # [{role, text, ts}]
}

node ChannelChat {
    has key: str;               # same key as the Session: "<channel>:<scope-key>"
    has history: list[any] = [];  # the chat agent's messages, plain JSON
}

def _today() -> str { return date.today().isoformat(); }

def _scope_key(peer: str, dm_scope: str, channel: str) -> str {
    if dm_scope == "main" { return "main"; }
    if dm_scope == "per-channel-peer" { return channel + "/" + peer; }
    return peer;   # per-peer (default)
}

def _sessions(soul: Soul) -> list[Session] { return [soul -->[?:Session]]; }

def _fire_session_start(key: str, why: str) -> None {
    # `session_start` has been a declared hook event with no call site since
    # hooks shipped. A transcript beginning — a new peer, or the daily reset —
    # is the event. A hook that raises must not break the conversation.
    try {
        fire_hooks("session_start", str(key) + " (" + str(why) + ")");
    } except Exception as e {
        return None;
    }
    return None;
}

def _get(channel: str, peer: str, dm_scope: str) -> Session {
    soul = awaken();
    key = channel + ":" + _scope_key(peer, dm_scope, channel);
    for s in _sessions(soul) {
        if s.key == key {
            if s.day != _today() {
                s.turns = [];
                s.day = _today();                # daily reset
                _fire_session_start(key, "day rolled over");
            }
            return s;
        }
    }
    s = Session(key=key, channel=channel, scope=_scope_key(peer, dm_scope, channel), day=_today(), turns=[]);
    soul +>:Sessioned:+> s;
    _fire_session_start(key, "new transcript");
    return s;
}

def session_note(channel: str, peer: str, dm_scope: str, role: str, text: str) -> str {
    s = _get(channel, peer, dm_scope);
    s.turns = s.turns + [{"role": role, "text": text, "ts": time.time()}];
    return s.key;
}

def session_show(channel: str, peer: str, dm_scope: str = "per-peer") -> list[any] {
    return list(_get(channel, peer, dm_scope).turns);
}

def session_context(channel: str, peer: str, dm_scope: str = "per-peer", n: int = 6) -> str {
    recent: list[any] = list(_get(channel, peer, dm_scope).turns)[-n:];
    parts: list = [];
    for t in recent { parts.append(str(t["role"]) + ": " + str(t["text"])); }
    return "\n".join(parts);
}

def session_reset(channel: str, peer: str, dm_scope: str = "per-peer") -> str {
    s = _get(channel, peer, dm_scope);
    s.turns = [];
    return "reset session " + s.key;
}

def _chat_key(channel: str, peer: str, dm_scope: str) -> str {
    return channel + ":" + _scope_key(peer, dm_scope, channel);
}

def chat_history(channel: str, peer: str, dm_scope: str = "per-peer") -> list[any] {
    # The conversation so far for this channel (and peer, per dm_scope).
    soul = awaken();
    key = _chat_key(channel, peer, dm_scope);
    for c in [soul -->[?:ChannelChat]] { if c.key == key { return list(c.history); } }
    return [];
}

def chat_history_save(channel: str, peer: str, dm_scope: str, history: list[any]) -> int {
    soul = awaken();
    key = _chat_key(channel, peer, dm_scope);
    kept = list(history)[-32:];
    for c in [soul -->[?:ChannelChat]] {
        if c.key == key { c.history = kept; return len(kept); }
    }
    soul +>:Sessioned:+> ChannelChat(key=key, history=kept);
    return len(kept);
}

def chat_history_reset(channel: str, peer: str, dm_scope: str = "per-peer") -> str {
    chat_history_save(channel, peer, dm_scope, []);
    return "reset chat " + _chat_key(channel, peer, dm_scope);
}

def session_list() -> list[any] {
    soul = awaken();
    return [{"key": s.key, "day": s.day, "turns": len(list(s.turns))} for s in _sessions(soul)];
}
