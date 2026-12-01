"""List the models a Copilot seat offers, and which of them the router can serve.

  list_models.py SLOT SLOT SLOT [EXTRA...]     (EXTRA is a Copilot id or ID@responses)

Runs in the router's venv. It lists; it never enables a model or sends one a request.
"""
import re
import sys

EXTRA_ID = re.compile(r"[a-z][a-z0-9._-]{0,63}")      # keep in step with ccr_validate_extras
CHAT, RESPONSES, MESSAGES = "/chat/completions", "/responses", "/v1/messages"


def policy(m):
    return (m.get("policy") or {}).get("state")


def endpoints(m):
    return m.get("supported_endpoints") or []


def is_claude(m):
    return "claude" in m.get("id", "")


def is_chat(m):
    return (m.get("capabilities") or {}).get("type", "chat") == "chat"


def advice(m, route):
    """What to pass to install.sh for a non-Claude model, or why not. `route` is the endpoint
    LiteLLM picks by itself."""
    mid, eps = m.get("id", ""), endpoints(m)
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
    lim = (m.get("capabilities") or {}).get("limits") or {}
    return (f"{m.get('id', ''):32} ctx={lim.get('max_context_window_tokens')} "
            f"out={lim.get('max_output_tokens')} policy={policy(m)} endpoints={','.join(endpoints(m))}")


def report(models, route_of):
    out = [line(m) for m in models if is_claude(m)]
    others = [m for m in models if not is_claude(m) and is_chat(m)]
    if others:
        out += ["", "Other models (experimental, see the README): add one with ./install.sh --extra"]
        for m in others:
            out += [line(m), f"    {advice(m, route_of(m.get('id', '')))}"]
    return out


def warnings(models, configured):
    by_id = {m.get("id"): m for m in models}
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
    models = r.json().get("data", [])
    print("\n".join(report(models, litellm_route)))
    for w in warnings(models, dict.fromkeys(configured)):
        print(w, file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1:])
