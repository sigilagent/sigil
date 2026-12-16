"""KeyedMock: a MockLLM whose reply is a function of the slot call, not of call order.

MockLLM answers from a FIFO queue. Under a PARALLEL fan-out the siblings run on a
thread pool (`flow`), so whichever sibling reaches the queue first takes the next
output: a gold-ordered queue hands item 7's answer to item 3. The pop is also
unlocked. Retries make it worse, since each one consumes another output.

KeyedMock keeps MockLLM's whole response path (the string/structured encoding in
`_mock_turn`, usage, finish_reason) and changes only WHERE the reply comes from:
`invoke` records the slot's name and its real argument values for the calling
thread, and `_next_reply` asks `responder(slot, args)` for the reply, queues it and
lets MockLLM consume it, all under one lock. Each reply is therefore a pure
function of what the slot was asked, whatever order the siblings run in.

It also counts calls per slot and keeps each rendered prompt and reply, so a dry
run can report call counts and token ESTIMATES without any model.
"""

import json;
import threading;
import from jaclang.byllm.lib { MockLLM }

obj KeyedMock(MockLLM) {
    # responder(slot_name: str, args: dict[str, any]) -> reply. A reply may be a
    # str, a Python value for a typed slot, or anything MockLLM's queue accepts
    # (MockError, MockToolCall, (value, usage) tuples).
    has responder: any = None,
        calls_by_slot: dict[str, int] = {},
        prompts: list[str] = [],
        replies: list[str] = [],
        arg_log: list[dict[str, any]] = [],
        _lock: any = None,
        _tls: any = None;

    override def postinit -> None {
        super.postinit();
        self._lock = threading.Lock();
        self._tls = threading.local();
        self.calls_by_slot = {};
        self.prompts = [];
        self.replies = [];
        self.arg_log = [];
    }

    override def invoke(mt_run: any) -> any {
        slot = "";
        args: dict[str, any] = {};
        try {
            slot = str(mt_run.mtir.caller.__name__);
            args = dict(mt_run.mtir.args);
        } except Exception {
            slot = "";
        }
        self._tls.slot = slot;
        self._tls.args = args;
        return super.invoke(mt_run);
    }

    override def _next_reply(params: dict[str, any]) -> any {
        slot = str(getattr(self._tls, "slot", ""));
        args = getattr(self._tls, "args", {}) or {};
        reply = self.responder(slot, args) if self.responder else "ok";
        with self._lock {
            self.calls_by_slot[slot] = int(self.calls_by_slot.get(slot, 0)) + 1;
            # what this call was actually asked: lets a run show which item each
            # worker received (repr, truncated), independent of the reply logic
            self.arg_log.append({"slot": slot, "thread": threading.get_ident(),
                                 "args": {str(k): repr(v)[:80] for (k, v) in dict(args).items()}});
            self.outputs.append(reply);
            turn = super._next_reply(params);
            self.prompts.append(str(self.seen_prompts[-1]) if self.seen_prompts else "");
            self.replies.append(reply if isinstance(reply, str) else json.dumps(reply, `default=str));
        }
        return turn;
    }

    def total_calls -> int {
        return sum([int(v) for v in self.calls_by_slot.values()]);
    }
}
