"""List the models a Copilot seat offers, and which of them the router can serve.

  list_models.py SLOT SLOT SLOT [EXTRA...]     (EXTRA is a Copilot id or ID@responses)

Runs in the router's venv. It lists; it never enables a model or sends one a request.
"""
import re
import sys

CLAUDE_ID = re.compile(r"claude-[a-z0-9.-]+")
EXTRA_ID = re.compile(r"[a-z][a-z0-9._-]{0,63}")      # keep in step with ccr_validate_extras
CHAT, RESPONSES, MESSAGES = "/chat/completions", "/responses", "/v1/messages"


def show(v):
    """Copilot's values go to the terminal: no control characters."""
    return "".join(c if c.isprintable() else "?" for c in str(v))


def part(m, key):
    v = m.get(key)
    return v if isinstance(v, dict) else {}


def usable(models):
    """The entries that have an id; anything else in Copilot's answer is skipped, not fatal."""
    if not isinstance(models, list):
        return []
    return [m for m in models if isinstance(m, dict) and isinstance(m.get("id"), str)]


def policy(m):
    return part(m, "policy").get("state")


def endpoints(m):
    eps = m.get("supported_endpoints")
    return [e for e in eps if isinstance(e, str)] if isinstance(eps, list) else []


def is_claude(m):
    return "claude" in m["id"]


def is_chat(m):
    return part(m, "capabilities").get("type", "chat") == "chat"


def advice(m, route):
    """What to pass to install.sh for a non-Claude model, or why not. `route` is the endpoint
    LiteLLM picks by itself."""
    mid, eps = m["id"], endpoints(m)
    if not EXTRA_ID.fullmatch(mid) or is_claude(m):
        return "can't be used: unexpected id"
    if policy(m) == "disabled":
        return "disabled for this seat"
    if not eps:
        return f"--extra {mid}   (endpoints not listed; LiteLLM would use {route})"
    if RESPONSES in eps and route != RESPONSES:
        return f"--extra {mid}@responses"
    if route in eps:
        return f"--extra {mid}"
    return f"can't be used: LiteLLM would use {route}, which this model doesn't list"


def line(m):
    lim = part(part(m, "capabilities"), "limits")
    return show(f"{m['id']:32} ctx={lim.get('max_context_window_tokens')} "
                f"out={lim.get('max_output_tokens')} policy={policy(m)} endpoints={','.join(endpoints(m))}")


def report(models, route_of):
    out = []
    for m in models:
        if is_claude(m):
            out.append(line(m))
            if not CLAUDE_ID.fullmatch(m["id"]):
                out.append("    can't be used: unexpected id")
    others = [m for m in models if not is_claude(m) and is_chat(m)]
    if others:
        out += ["", "Other models (experimental, see the README): add one with ./install.sh --extra"]
        for m in others:
            out += [line(m), f"    {advice(m, route_of(m['id']))}"]
    return out


def warnings(models, configured):
    by_id = {m["id"]: m for m in models}
    out = []
    for c in configured:
        cid = c.partition("@")[0]
        if cid not in by_id:
            out.append(f"warning: {cid} is configured but Copilot doesn't list it for this seat")
        elif policy(by_id[cid]) == "disabled":
            out.append(f"warning: {cid} is configured but disabled for this seat")
    return out


def litellm_route(mid):
    from litellm.responses.bridge_check import responses_api_bridge_check
    try:
        info, _ = responses_api_bridge_check(model=mid, custom_llm_provider="github_copilot")
    except Exception:
        return "an unknown endpoint"
    return RESPONSES if info.get("mode") == "responses" else CHAT


def main(configured):
    import httpx
    from litellm.llms.github_copilot.authenticator import Authenticator
    from litellm.llms.github_copilot.common_utils import DEFAULT_GITHUB_COPILOT_API_BASE, get_copilot_default_headers
    a = Authenticator()
    key = a.get_api_key()  # first: refreshes api-key.json, which carries the account's endpoint
    base = (a.get_api_base() or DEFAULT_GITHUB_COPILOT_API_BASE).rstrip("/")
    r = httpx.get(f"{base}/models", headers=get_copilot_default_headers(key), timeout=30)
    r.raise_for_status()
    d = r.json()
    models = usable(d.get("data") if isinstance(d, dict) else None)
    print("\n".join(report(models, litellm_route)))
    for w in warnings(models, dict.fromkeys(configured)):
        print(w, file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1:])
