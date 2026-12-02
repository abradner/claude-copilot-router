#!/bin/zsh -f
# Auth check, hello, streaming, tool use and model check against the running proxy.
# Usage: ./smoke.sh [copilot-model-id]   (default: your main model)
# A non-Claude id must be a configured --extra. Those are translated, so they get more checks (6 requests,
# not 3): the system prompt, a tool round trip, streamed tool calls, and a turn with earlier thinking.
set -u
here="${0:A:h}"; source "$here/lib/common.sh"; ccr_load_conf; ccr_validate
[ -s "$CCR_HDR" ] || die "missing $CCR_HDR; run ./install.sh"
url="http://127.0.0.1:$CCR_PORT"
case $CCR_MAIN in sonnet) def=$CCR_SONNET ;; opus) def=$CCR_OPUS ;; *) def=$CCR_HAIKU ;; esac
id="${1:-$def}"; extra=""
if [[ $id == claude-* ]]; then
  model="$(ccr_cc_name "$id")"
  [[ $model =~ '^claude-[a-z0-9.-]+$' ]] || die "bad model id: $model"
else
  id="${id%@responses}"
  for e in ${=CCR_EXTRAS}; do [ "${e%@responses}" = "$id" ] && extra=1; done
  [ -n "$extra" ] || die "not a configured extra model: $id (add it with ./install.sh --extra)"
  model="$id"; py="$(ccr_merge_python)"
fi
# Claude: as it always was. Extras may think first, so they get room, and a system prompt to follow.
max=64; tmax=256; sys=""
[ -n "$extra" ] && { max=1500; tmax=1500; sys='"system":"You are a terse test assistant. End every text answer with the word ZEBRA.",'; }
pass=0; fail=0
# Answers are untrusted text: print them raw, on one line, without control characters.
show() { print -r -- "${1//[[:cntrl:]]/ }"; }
ok()  { show "PASS $1"; pass=$((pass+1)); }
bad() { show "FAIL $1"; fail=$((fail+1)); }
post() { curl -q -sS --noproxy '*' --max-time 120 "$url/v1/messages" -H @"$CCR_HDR" \
  -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' "$@"; }

code="$(curl -q -s --noproxy '*' -o /dev/null -w '%{http_code}' --max-time 10 "$url/v1/messages" -H 'content-type: application/json' -d '{}')"
if [ "$code" = 401 ]; then ok "auth enforced (no key -> 401)"; else bad "proxy answered $code without a key"; fi

resp="$(post -D - -d "{\"model\":\"$model\",\"max_tokens\":$max,${sys}\"messages\":[{\"role\":\"user\",\"content\":\"Reply with the single word: pong\"}]}")"
if print -r -- "$resp" | grep -q '"type": *"message"'; then ok "hello"; else bad "hello: $(print -r -- "$resp" | tail -1)"; fi
show "  body model: $(print -r -- "$resp" | sed -n 's/.*"model": *"\([^"]*\)".*/\1/p' | head -1)"
print -r -- "$resp" | grep -i '^x-litellm-model' | LC_ALL=C tr -d '\000-\011\013-\037\177' | sed 's/^/  /'

sout="$(post -N -d "{\"model\":\"$model\",\"max_tokens\":$max,${sys}\"stream\":true,\"messages\":[{\"role\":\"user\",\"content\":\"Count 1 to 5\"}]}")"
if print -r -- "$sout" | grep -q 'message_start' && print -r -- "$sout" | grep -q 'message_stop'; then ok "streaming"; else bad "streaming: $(print -r -- "$sout" | head -5)"; fi

tout="$(post -d "{\"model\":\"$model\",\"max_tokens\":$tmax,${sys}\"tools\":[{\"name\":\"get_time\",\"description\":\"Get current time\",\"input_schema\":{\"type\":\"object\",\"properties\":{\"tz\":{\"type\":\"string\"}},\"required\":[\"tz\"]}}],\"messages\":[{\"role\":\"user\",\"content\":\"What time is it in UTC? Use the tool.\"}]}")"
if print -r -- "$tout" | grep -q '"stop_reason": *"tool_use"'; then ok "tool use"; else bad "tool use: $tout"; fi

if [ -n "$extra" ]; then
  mk() { "$py" -I "$CCR_LIB/smoke_extra.py" "$@"; }
  if print -r -- "${resp##*$'\r\n\r\n'}" | mk has-text ZEBRA; then ok "system prompt followed"; else bad "system prompt: no ZEBRA in the hello"; fi

  if rbody="$(print -r -- "$tout" | mk round-trip "$model")"; then
    rout="$(print -r -- "$rbody" | post --data-binary @-)"
    if print -r -- "$rout" | mk has-text 12:34; then ok "tool round trip"; else bad "tool round trip: $rout"; fi
  else
    bad "tool round trip: no tool call to answer"
  fi

  stout="$(mk stream-tool "$model" | post -N --data-binary @-)"
  if print -r -- "$stout" | grep -q 'input_json_delta' && print -r -- "$stout" | grep -q '"stop_reason": *"tool_use"'; then
    ok "streamed tool call"
  else
    bad "streamed tool call: $(print -r -- "$stout" | tail -5)"
  fi

  hout="$(mk thinking "$model" | post --data-binary @-)"
  if print -r -- "$hout" | mk has-text 41; then ok "turn with earlier thinking"; else bad "turn with earlier thinking: $hout"; fi
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
