"""Request bodies and answer checks for smoke.sh's extra-model checks. Stdlib only; sends nothing.

  round-trip MODEL   read the answer holding a tool call on stdin, print the request that answers it
  stream-tool MODEL  print a streaming request that should call the tool
  thinking MODEL     print a request whose history carries another model's thinking
  has-text WORD      exit 0 if the answer on stdin has WORD in its text
"""
import json
import sys

TOOLS = [{"name": "get_time", "description": "Get current time",
          "input_schema": {"type": "object", "properties": {"tz": {"type": "string"}}, "required": ["tz"]}}]
ASK = {"role": "user", "content": "What time is it in UTC? Use the tool."}


def body(model, messages, **more):
    return {"model": model, "max_tokens": 1500, "messages": messages, **more}


def answer(text):
    try:
        d = json.loads(text)
    except ValueError:
        return []
    content = d.get("content") if isinstance(d, dict) else None
    return [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []


def round_trip(model, text):
    content = answer(text)
    results = [{"type": "tool_result", "tool_use_id": b["id"], "content": "12:34 UTC"}
               for b in content if b.get("type") == "tool_use" and "id" in b]
    if not results:
        return None
    # the model's own content goes back as it came: some upstreams sign their tool calls
    return body(model, [ASK, {"role": "assistant", "content": content},
                        {"role": "user", "content": results}], tools=TOOLS)


def stream_tool(model):
    return body(model, [ASK], tools=TOOLS, stream=True)


def thinking(model):
    return body(model, [
        {"role": "user", "content": "Remember the number 41."},
        {"role": "assistant", "content": [
            {"type": "thinking", "thinking": "The user wants me to remember 41.", "signature": "c2ln"},
            {"type": "text", "text": "Noted."}]},
        {"role": "user", "content": "Which number? Digits only."}],
        thinking={"type": "adaptive"}, output_config={"effort": "low"})


def has_text(word, text):
    return word in " ".join(str(b.get("text", "")) for b in answer(text) if b.get("type") == "text")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("round-trip", "stream-tool", "thinking", "has-text"):
        sys.exit(__doc__)
    cmd, arg = sys.argv[1:]
    if cmd == "has-text":
        sys.exit(not has_text(arg, sys.stdin.read()))
    b = {"round-trip": lambda: round_trip(arg, sys.stdin.read()),
         "stream-tool": lambda: stream_tool(arg), "thinking": lambda: thinking(arg)}[cmd]()
    if b is None:
        sys.exit(1)
    print(json.dumps(b))
