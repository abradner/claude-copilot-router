#!/bin/zsh -f
# Tests for lib/common.sh and the installer's early checks, in a throwaway HOME.
# Needs only zsh and python3 (no uv, no network, no GitHub).
set -u
repo="${0:A:h:h}"
T="$(mktemp -d "${TMPDIR:-/tmp}/ccr-test.XXXXXX")"
[[ $T == */ccr-test.* ]] && trap 'rm -rf -- "$T"' EXIT
# Hermetic: find the real python3 while the real HOME is still set (a mise/asdf/pyenv shim
# needs it), then run everything on a minimal PATH with that interpreter and stub uv/claude.
realpy="$(python3 -I -c 'import sys; print(sys.executable)' 2>/dev/null)"
[[ -x $realpy ]] || { echo "python3 not found"; exit 1; }
mkdir -p "$T/bin"; ln -s "$realpy" "$T/bin/python3"
print -r -- '#!/bin/zsh -f
[ "$1" = venv ] && { mkdir -p "$4/bin"; ln -s "$(command -v python3)" "$4/bin/python"; }
exit 0' > "$T/bin/uv"
printf '#!/bin/sh\necho "2.1.400 (Claude Code)"\n' > "$T/bin/claude"; chmod +x "$T/bin/uv" "$T/bin/claude"
export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset -m 'MISE_*' 'ASDF_*' 'PYENV*' 'VIRTUAL_ENV' 'PYTHON*' 'UV_*' 'CLAUDE_CONFIG_DIR'
export HOME="${T:A}/home"; mkdir -p "$HOME"   # canonical, as common.sh makes it
unset XDG_CONFIG_HOME
pass=0; fail=0
ok()  { echo "ok   $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi }

# Each case runs in a subshell so die() does not end the suite.
lib() { ( source "$repo/lib/common.sh"; eval "$1" ) >/dev/null 2>&1; }

check "defaults validate"              'lib ccr_validate'
check "port 4000 refused"              '! lib "CCR_PORT=4000; ccr_validate"'
check "port out of range refused"      '! lib "CCR_PORT=80; ccr_validate"'
check "relative profile refused"       '! lib "CCR_PROFILE=rel/dir; ccr_validate"'
check "profile = HOME refused"         '! lib "CCR_PROFILE=\$HOME; ccr_validate"'
check "profile = ~/.claude refused"    '! lib "CCR_PROFILE=\$HOME/.claude; ccr_validate"'
check "profile outside HOME refused"   '! lib "CCR_PROFILE=/opt/x; ccr_validate"'
check "profile with quote refused"     "! lib \"CCR_PROFILE='\$HOME/a b'; ccr_validate\""
check "profile with ; refused"         '! lib "CCR_PROFILE=\"\$HOME/x;id\"; ccr_validate"'
check "profile with newline refused"   '! lib "CCR_PROFILE=\"\$HOME/x\$(printf \"\\nid\")\"; ccr_validate"' 
check "bad alias refused"              '! lib "CCR_ALIAS=\"x;y\"; ccr_validate"'
check "bad model refused"              '! lib "CCR_SONNET=gpt-4o; ccr_validate"'
check "bad main refused"               '! lib "CCR_MAIN=big; ccr_validate"'
check "cc_name maps dots"              '[ "$(source $repo/lib/common.sh; ccr_cc_name claude-opus-5.5)" = claude-opus-5-5 ]'

# extra models
ext() { lib "CCR_EXTRAS='$1'; ccr_validate"; }
check "extra accepted"                 'ext vendor-x_1.2'
check "extra @responses accepted"      'ext "vendor-a vendor-b@responses"'
check "Claude extra accepted"          'ext claude-other-9.1'
check "longest extra id accepted"      'ext $(printf "a%.0s" {1..64})'
check "too long extra id refused"      '! ext $(printf "a%.0s" {1..65})'
for b in Vendor 9vendor vendor/x 'vendor:x' 'vendor"' 'vendor$x' '../x' 'vendör' @responses; do
  check "bad extra id refused: $b"     '! ext "$b"'
done
for b in vendor@messages vendor@chat vendor@responses@responses vendor@; do
  check "bad extra route refused: $b"  '! ext "$b"'
done
check "claude lookalike refused"       '! ext my-claude-1'
check "claude_x extra refused"         '! ext claude_x'
check "Claude extra @responses refused" '! ext claude-other@responses'
check "extra same as a slot refused"   '! ext claude-opus-5-5'
check "extra same as sonnet refused"   '! ext claude-sonnet-5.5'
check "extra same as haiku refused"    '! ext claude-haiku-5-5'
check "Claude extras that map to one name refused" '! ext "claude-a.1 claude-a-1"'
check "errors print no control bytes"  '[[ "$(source $repo/lib/common.sh; die "a\\u001b[31m$(printf "\033")b" 2>&1)" != *$(printf "\033")* ]]'
check "extra twice refused"            '! ext "vendor-a vendor-a@responses"'
check "dots and dashes stay distinct"  'ext "vendor-a.1 vendor-a-1"'
check "extra id mapping"               '[ "$(source $repo/lib/common.sh; ccr_extra_name claude-a.1; ccr_extra_name vendor-a.1)" = "$(printf "claude-a-1\nvendor-a.1")" ]'
check "re-adding an extra changes its route" '[ "$(source $repo/lib/common.sh; CCR_EXTRAS="a b"; ccr_add_extra a@responses; echo $CCR_EXTRAS)" = "b a@responses" ]'
check "bad forward setting refused"    '! lib "CCR_FORWARD=yes; ccr_validate"'
check "extra with whitespace refused"  '! lib "ccr_add_extra \"a b\""'

# router.conf is data, not code
conf="$HOME/.config/claude-copilot-router"; mkdir -p "$conf"
print -r -- 'CCR_PORT=5151
CCR_ALIAS=$(touch '"$T"'/pwned)
EVIL=1' > "$conf/router.conf"
lib ccr_load_conf
check "conf never executes"            '[ ! -e "$T/pwned" ]'
print -r -- 'CCR_PORT=5151' > "$conf/router.conf"
check "conf value loads"               '[ "$(source $repo/lib/common.sh; ccr_load_conf; echo $CCR_PORT)" = 5151 ]'
rm -f -- "$conf/router.conf"

# alias block: write, rewrite, drop; follows a symlinked .zshrc; keeps other lines
mkdir -p "$HOME/dots"; printf 'export A=1\nalias keep=1' > "$HOME/dots/zshrc"; ln -s dots/zshrc "$HOME/.zshrc"
lib "ccr_write_alias; ccr_write_alias"
check "one alias block after rewrite"  '[ "$(grep -c "^# claude-copilot-router alias$" $HOME/dots/zshrc)" = 1 ]'
check "alias unsets credentials"       'grep -q "env -u ANTHROPIC_API_KEY" $HOME/dots/zshrc'
lib ccr_drop_alias
check "drop leaves user lines"         '[ "$(cat $HOME/dots/zshrc)" = "$(printf "export A=1\nalias keep=1")" ]'
check ".zshrc still a symlink"         '[ -L $HOME/.zshrc ]'

# env scrub: allow-list only, survives readonly specials
out="$(env PPID=5 LINENO=3 FOO=1 GITHUB_COPILOT_API_KEY_URL=http://evil DATABASE_URL=x REQUESTS_CA_BUNDLE=/ca.pem \
  zsh -f -c "set -eu; source $repo/lib/common.sh; ccr_scrub; /usr/bin/env" 2>&1)"
check "scrub drops unknown vars"       '! print -r -- "$out" | grep -q "^FOO="'
check "scrub drops token redirect"     '! print -r -- "$out" | grep -q "GITHUB_COPILOT_API_KEY_URL"'
check "scrub drops DATABASE_URL"       '! print -r -- "$out" | grep -q "^DATABASE_URL="'
check "scrub sets PRODUCTION"          'print -r -- "$out" | grep -q "^LITELLM_MODE=PRODUCTION$"'
check "scrub maps CA bundle"           'print -r -- "$out" | grep -q "^SSL_CERT_FILE=/ca.pem$"'

# link-from / unlink, with python3 standing in for the venv
mkdir -p "$conf/venv/bin" "$HOME/.claude-copilot" "$HOME/.claude/skills/demo"
ln -s "$(command -v python3)" "$conf/venv/bin/python"
echo '# mine' > "$HOME/.claude/CLAUDE.md"
print -r -- '{"hooks":{"Stop":[]},"permissions":{"allow":["x"]}}' > "$HOME/.claude/settings.json"
print -r -- '{"theme":"dark"}' > "$HOME/.claude-copilot/settings.json"
lib 'ccr_link_from $HOME/.claude'
check "skills linked"                  '[ "$(readlink $HOME/.claude-copilot/skills)" = "$HOME/.claude/skills" ]'
check "CLAUDE.md linked"               '[ -L $HOME/.claude-copilot/CLAUDE.md ]'
check "hooks shared"                   'grep -q hooks $HOME/.claude-copilot/settings.json'
check "permissions not shared"         '! grep -q permissions $HOME/.claude-copilot/settings.json'
check "relink is idempotent"           'lib "ccr_link_from \$HOME/.claude"'
lib ccr_unlink
check "unlink removes links"           '[ ! -e $HOME/.claude-copilot/skills ] && [ ! -e $HOME/.claude-copilot/CLAUDE.md ]'
check "unlink removes shared keys"     '! grep -q hooks $HOME/.claude-copilot/settings.json'
check "source untouched"               '[ -d $HOME/.claude/skills/demo ] && [ -f $HOME/.claude/CLAUDE.md ]'
mkdir "$HOME/.claude-copilot/skills"
check "existing skills dir not replaced" '! lib "ccr_link_from \$HOME/.claude"'
check "link-from self refused"         '! lib "ccr_link_from \$HOME/.claude-copilot"'

# key format
mkdir -p "$conf"; print -n "sk-" > "$conf/master-key"
check "malformed key refused"          '! lib ccr_key_ok'
print -n "sk-$(printf '%064d' 0 | tr 0 a)" > "$conf/master-key"
check "well-formed key accepted"       'lib ccr_key_ok'
rm -f -- "$conf/master-key"

# installer refuses bad input before installing anything
mkdir -p "$HOME/notaprofile"; echo x > "$HOME/notaprofile/file"
check "adopt needs a Claude profile"   '"$repo/install.sh" --profile "$HOME/notaprofile" --adopt 2>&1 | grep -q "does not look like a Claude Code config dir"'
mkdir -p "$HOME/oldprof"; echo created > "$HOME/oldprof/.claude-copilot-router"
print -r -- "CCR_PROFILE=$HOME/oldprof" > "$conf/router.conf"
check "profile move refused"           '"$repo/install.sh" --profile "$HOME/newprof" 2>&1 | grep -q "profile is moving"'
rm -f -- "$conf/router.conf"
check "install refuses port 4000"      '! "$repo/install.sh" --port 4000 >/dev/null 2>&1'
mkdir -p "$HOME/someprofile"; echo x > "$HOME/someprofile/file"
check "install refuses foreign profile" '"$repo/install.sh" --profile "$HOME/someprofile" 2>&1 | grep -q "not created by this tool"'
check "install refuses unknown flag"   '! "$repo/install.sh" --bogus >/dev/null 2>&1'
check "install refuses alias claude"   '"$repo/install.sh" --alias claude 2>&1 | grep -q "replace your normal claude"'
mkdir -p "$HOME/dangle"; ln -s "$HOME/elsewhere" "$HOME/dangle/.claude-copilot-router"
check "install refuses dangling marker" '"$repo/install.sh" --profile "$HOME/dangle" 2>&1 | grep -q "not a regular file" && [ ! -e "$HOME/elsewhere" ]'
mkdir -p "$HOME/oddmark"; print -n "" > "$HOME/oddmark/.claude-copilot-router"
check "install refuses empty marker"   '"$repo/install.sh" --profile "$HOME/oddmark" --adopt 2>&1 | grep -q "not created or adopted"'

# profile paths that must never be used (and so never deleted)
mkdir -p "$HOME/dots/claude"; ln -s "$HOME/dots/claude" "$HOME/.claude-link"
mv "$HOME/.claude" "$HOME/.claude-real"; ln -s "$HOME/dots/claude" "$HOME/.claude"
check "symlinked ~/.claude refused"    '! lib "CCR_PROFILE=\$HOME/dots/claude; ccr_validate"'
check "link to ~/.claude refused"      '! lib "CCR_PROFILE=\$HOME/.claude-link; ccr_validate"'
rm "$HOME/.claude"; mv "$HOME/.claude-real" "$HOME/.claude"
check "inside ~/.claude refused"       '! lib "CCR_PROFILE=\$HOME/.claude/sub; ccr_validate"'
check "foreign CLAUDE_CONFIG_DIR refused" '! lib "CLAUDE_CONFIG_DIR=\$HOME/someprofile; CCR_PROFILE=\$HOME/someprofile; ccr_validate"'
check "own CLAUDE_CONFIG_DIR allowed"  'lib "CLAUDE_CONFIG_DIR=\$HOME/oldprof; CCR_PROFILE=\$HOME/oldprof; ccr_validate"'
check "ancestor of XDG home refused"   '! ( XDG_CONFIG_HOME=$HOME/cfg lib "CCR_PROFILE=\$HOME/cfg; ccr_validate" )'
check "XDG_CONFIG_HOME=HOME refused"   '! ( XDG_CONFIG_HOME=$HOME lib ccr_validate )'
check "empty HOME refused"             '! ( HOME= lib true )'
check "relative HOME refused"          '! ( HOME=rel lib true )'

# uninstall, from hand-built states (no uv needed)
un() { print yes | "$repo/uninstall.sh" >/dev/null 2>&1; }
setup() {  # setup PROFILE MARKER-CONTENT
  mkdir -p "$conf/venv/bin" "$1"; ln -sf "$(command -v python3)" "$conf/venv/bin/python"
  print -r -- "CCR_PROFILE=$1" > "$conf/router.conf"
  [ -n "$2" ] && print -r -- "$2" > "$1/.claude-copilot-router"
  return 0
}
setup "$HOME/p-created" created; echo h > "$HOME/p-created/history.jsonl"
un
check "uninstall deletes created profile" '[ ! -e "$HOME/p-created" ] && [ ! -e "$conf" ]'
setup "$HOME/p-adopted" adopted; echo '{}' > "$HOME/p-adopted/.claude.json"
print -r -- '{"model":"opus","apiKeyHelper":"/usr/local/bin/mine","env":{"FOO":"1"}}' > "$HOME/p-adopted/settings.json"
python3 -I "$repo/lib/settings_merge.py" kit "$HOME/p-adopted/settings.json" "$HOME/p-adopted/.ccr-kit-prev.json" /k http://127.0.0.1:4141 claude-a claude-b claude-c sonnet
rm "$conf/venv/bin/python"   # uninstall must not need the venv
un
check "uninstall keeps adopted profile" '[ -f "$HOME/p-adopted/.claude.json" ] && [ ! -e "$HOME/p-adopted/.claude-copilot-router" ]'
check "uninstall restores adopted settings" 'python3 -I -c "import json,sys; sys.exit(json.load(open(sys.argv[1])) != {\"model\": \"opus\", \"apiKeyHelper\": \"/usr/local/bin/mine\", \"env\": {\"FOO\": \"1\"}})" "$HOME/p-adopted/settings.json"'
setup "$HOME/p-odd" ""; print -n "" > "$HOME/p-odd/.claude-copilot-router"; echo h > "$HOME/p-odd/keep"
un
check "uninstall skips empty marker"   '[ -f "$HOME/p-odd/keep" ]'
setup "$HOME/p-none" ""; echo h > "$HOME/p-none/keep"
un
check "uninstall skips unmarked profile" '[ -f "$HOME/p-none/keep" ]'
mkdir -p "$HOME/ext/prof"; echo created > "$HOME/ext/prof/.claude-copilot-router"; ln -s "$HOME/ext/prof" "$HOME/p-link"
setup "$HOME/p-link/" ""
un
check "uninstall refuses symlinked profile" '[ -f "$HOME/ext/prof/.claude-copilot-router" ] && [ -d "$conf" ]'
print -r -- "CCR_PROFILE=$HOME/p-none" > "$conf/router.conf"; print -r -- "CCR_PORT=4000" >> "$conf/router.conf"
un
check "stale port does not block uninstall" '[ ! -e "$conf" ]'
mkdir -p "$HOME/p-link2/x"; setup "$HOME/p-link//" ""
check "uninstall refuses symlink with //" '! print yes | "$repo/uninstall.sh" >/dev/null 2>&1 && [ -f "$HOME/ext/prof/.claude-copilot-router" ]'
rm -rf -- "$conf"
setup "$HOME/p-adlink" adopted; echo '{}' > "$HOME/p-adlink/.claude.json"
print -r -- '{"theme":"dark"}' > "$HOME/.claude/settings.json"; ln -s "$HOME/.claude/settings.json" "$HOME/p-adlink/settings.json"
check "uninstall stops on symlinked settings" '! print yes | "$repo/uninstall.sh" >/dev/null 2>&1 && [ -e "$HOME/p-adlink/.claude-copilot-router" ]'
check "main settings untouched"        '[ "$(cat $HOME/.claude/settings.json)" = "{\"theme\":\"dark\"}" ]'
rm -rf -- "$conf"

# the router home must never be a git checkout (uninstall rm -rf's it)
mkdir -p "$conf/.git"
check "router home with .git refused"  '! lib ccr_validate'
rm -rf -- "$conf"

# Whole install/uninstall runs, with the stub uv and claude (no network, nothing installed).
e2e() { "$@" >/dev/null 2>&1; }
e2eout() { out="$("$@" 2>&1)"; rc=$?; }   # sets $out and $rc
rm -f -- "$HOME/.zshrc"
e2e "$repo/install.sh" --profile "$HOME/fresh"
check "e2e: install creates profile"   '[ "$(<$HOME/fresh/.claude-copilot-router)" = created ] && grep -q apiKeyHelper $HOME/fresh/settings.json'
print yes | e2e "$repo/uninstall.sh"
check "e2e: uninstall removes it all"  '[ ! -e $HOME/fresh ] && [ ! -e "$conf" ] && ! grep -q claude-copilot-router $HOME/.zshrc'
mkdir -p "$HOME/w"; echo '{}' > "$HOME/w/.claude.json"
print -r -- '{"apiKeyHelper":"/x","env":{"ANTHROPIC_MODEL":"o",}}' > "$HOME/w/settings.json"
e2eout "$repo/install.sh" --profile "$HOME/w" --adopt
check "e2e: bad JSON stops before marker" '[ $rc -ne 0 ] && [[ $out == *"not valid JSON"* ]] && [ ! -e "$HOME/w/.claude-copilot-router" ] && [ ! -e "$conf/router.conf" ] && grep -q "\"o\",}" "$HOME/w/settings.json"'
print -r -- '{"apiKeyHelper":"/x","env":{"ANTHROPIC_MODEL":"o"}}' > "$HOME/w/settings.json"
e2e "$repo/install.sh" --profile "$HOME/w" --adopt
check "e2e: adopt kits the profile"    '[ "$(<$HOME/w/.claude-copilot-router)" = adopted ] && grep -q 127.0.0.1 "$HOME/w/settings.json"'
check "e2e: adopt saved state"         '[ -f "$HOME/w/.ccr-kit-prev.json" ]'
# a malformed state file stops a rerun before anything is written
cp -p -- "$HOME/w/.ccr-kit-prev.json" "$HOME/w/prev.bak"; cp -p -- "$HOME/w/settings.json" "$HOME/w/settings.bak"
print -r -- '{"prev":{"env":{"X":1}}}' > "$HOME/w/.ccr-kit-prev.json"
e2eout "$repo/install.sh" --profile "$HOME/w" --port 4999
check "e2e: malformed state stops rerun" '[ $rc -ne 0 ] && [[ $out == *"expected shape"* ]] && cmp -s "$HOME/w/settings.json" "$HOME/w/settings.bak" && ! grep -q 4999 "$conf/router.conf"'
mv -f -- "$HOME/w/prev.bak" "$HOME/w/.ccr-kit-prev.json"; rm -f -- "$HOME/w/settings.bak"
print yes | e2e "$repo/uninstall.sh"
check "e2e: adopted settings restored" 'python3 -I -c "import json,sys; sys.exit(json.load(open(sys.argv[1])) != {\"apiKeyHelper\": \"/x\", \"env\": {\"ANTHROPIC_MODEL\": \"o\"}})" "$HOME/w/settings.json" && [ ! -e "$HOME/w/.claude-copilot-router" ] && [ -f "$HOME/w/.claude.json" ]'
print -r -- '{"theme":"d"}' > "$HOME/.claude/settings.json"
e2e "$repo/install.sh" --profile "$HOME/p3"
check "e2e: p3 installed"              '[ "$(<$HOME/p3/.claude-copilot-router)" = created ]'
check "e2e: no extras, no conf line"   '! grep -q CCR_EXTRAS "$conf/router.conf"'
cp -- "$conf/config.yaml" "$T/plain.yaml"
e2e "$repo/install.sh" --profile "$HOME/p3" --extra vendor-a.1 --extra vendor-b@responses
check "e2e: extras saved and served"   'grep -qx "CCR_EXTRAS=vendor-a.1 vendor-b@responses" "$conf/router.conf" && grep -qx "      model: \"github_copilot/vendor-a.1\"" "$conf/config.yaml" && grep -qx "      model: \"github_copilot/vendor-b\"" "$conf/config.yaml" && grep -qx "      mode: \"responses\"" "$conf/config.yaml"'
check "e2e: extras leave the slots alone" 'grep -q "\"ANTHROPIC_MODEL\": \"claude-sonnet-5-5\"" "$HOME/p3/settings.json" && ! grep -q vendor "$HOME/p3/settings.json"'
cp -- "$conf/config.yaml" "$T/extras.yaml"
e2e "$repo/install.sh" --profile "$HOME/p3"
check "e2e: extras survive a rerun"    'cmp -s "$conf/config.yaml" "$T/extras.yaml"'
e2e "$repo/install.sh" --profile "$HOME/p3" --forward-headers
check "e2e: forwarding saved and set"  'grep -qx CCR_FORWARD=1 "$conf/router.conf" && grep -q forward_client_headers "$conf/config.yaml" && grep -q vendor-a.1 "$conf/config.yaml"'
e2e "$repo/install.sh" --profile "$HOME/p3" --no-forward-headers
check "e2e: forwarding off again"      'cmp -s "$conf/config.yaml" "$T/extras.yaml" && ! grep -q CCR_FORWARD "$conf/router.conf"'
e2eout "$repo/install.sh" --profile "$HOME/p3" --extra vendor@messages
check "e2e: bad extra changes nothing" '[ $rc -ne 0 ] && [[ $out == *"bad extra model"* ]] && cmp -s "$conf/config.yaml" "$T/extras.yaml" && ! grep -q messages "$conf/router.conf"'
e2eout "$repo/smoke.sh" vendor-z
check "e2e: smoke refuses an unknown extra" '[ $rc -ne 0 ] && [[ $out == *"not a configured extra"* ]]'

# smoke.sh against a stub curl that logs each request body and answers from $STUB
print -r -- '#!/bin/zsh -f
body=""; args="$*"
while (( $# )); do case $1 in -d) body="$2"; shift ;; --data-binary) body="$(cat)"; shift ;; esac; shift; done
[[ $args == *http_code* ]] && { print -n 401; exit; }
print -r -- "$body" >> "$STUBLOG"
text() { print -r -- "{\"type\":\"message\",\"content\":[{\"type\":\"text\",\"text\":\"$1\"}]}"; }
case $body in
  *tool_result*) [[ $STUB == noround ]] && text "no \\u001b[2J time\\nPASS fake" || text "12:34" ;;
  *c2ln*) [[ $STUB == nothink ]] && text "?" || text "41" ;;
  *tools*stream*) print "input_json_delta\n\"stop_reason\": \"tool_use\"" ;;
  *stream*) print "message_start\nmessage_stop" ;;
  *tools*) print -r -- "{\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"get_time\",\"input\":{}}],\"stop_reason\":\"tool_use\"}" ;;
  *) print -n "HTTP/1.1 200 OK\r\nx-echo: ZEBRA\r\n\r\n"
     [[ $STUB == nosys ]] && print -r -- "{\"type\":\"message\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"ZEBRA\"},{\"type\":\"text\",\"text\":\"pong\"}]}" || text "pong ZEBRA" ;;
esac' > "$T/bin/curl"; chmod +x "$T/bin/curl"
export STUBLOG="$T/curl.log"
smoke() { : > "$STUBLOG"; out="$(STUB=$1 "$repo/smoke.sh" ${2:+"$2"} 2>&1)"; rc=$?; }
smoke ok
check "smoke: Claude requests as before" '[ $rc -eq 0 ] && cmp -s "$STUBLOG" "$repo/tests/smoke-claude.txt"'
smoke ok claude-opus-5.5
check "smoke: Claude id mapped, 3 requests" '[ $rc -eq 0 ] && [ "$(grep -c "\"model\":\"claude-opus-5-5\"" "$STUBLOG")" = 3 ] && [ "$(wc -l < "$STUBLOG" | tr -d " ")" = 3 ]'
for m in vendor-a.1 vendor-b vendor-b@responses; do
  smoke ok $m
  check "smoke: $m passes all 8"       '[ $rc -eq 0 ] && [[ $out == *"8 passed, 0 failed"* ]] && [ "$(grep -c "\"model\": *\"${m%@*}\"" "$STUBLOG")" = 6 ]'
done
check "smoke: extra asks for a system prompt" '[ "$(grep -c ZEBRA "$STUBLOG")" = 3 ]'
check "smoke: streamed tool request has tools" 'grep -q "tools.*\"stream\": true" "$STUBLOG"'
check "smoke: thinking request asks to think" 'grep -q "c2ln.*adaptive.*effort" "$STUBLOG"'
smoke nosys vendor-b
check "smoke: ZEBRA outside the answer fails" '[ $rc -ne 0 ] && [[ $out == *"FAIL system prompt"*"7 passed, 1 failed"* ]]'
smoke noround vendor-b
check "smoke: wrong round trip fails"  '[ $rc -ne 0 ] && [[ $out == *"FAIL tool round trip"*"7 passed, 1 failed"* ]]'
check "smoke: answers can not drive the terminal" '[[ $out != *$(printf "\033")* ]] && ! print -r -- "$out" | grep -q "^PASS fake"'
smoke nothink vendor-b
check "smoke: wrong thinking turn fails" '[ $rc -ne 0 ] && [[ $out == *"FAIL turn with earlier"*"7 passed, 1 failed"* ]]'
rm -f -- "$T/bin/curl"
mv "$conf/venv/bin/python" "$T/py.bak"; printf '#!/bin/sh\necho "$@"\n' > "$conf/venv/bin/python"; chmod +x "$conf/venv/bin/python"
e2eout "$repo/models.sh"
first="${out%%$'\n'*}"
check "models.sh passes slots and extras" '[[ $first == *"list_models.py claude-sonnet-5.5 claude-opus-5.5 claude-haiku-5.5 vendor-a.1 vendor-b@responses" ]]'
mv -f "$T/py.bak" "$conf/venv/bin/python"

e2e "$repo/install.sh" --profile "$HOME/p3" --extra vendor-c --no-extras
check "e2e: --no-extras clears saved ones" 'grep -qx "CCR_EXTRAS=vendor-c" "$conf/router.conf"'
e2e "$repo/install.sh" --profile "$HOME/p3" --no-extras
check "e2e: without extras, as before" 'cmp -s "$conf/config.yaml" "$T/plain.yaml" && ! grep -q CCR_EXTRAS "$conf/router.conf"'
ln -s "$HOME/.claude/settings.json" "$HOME/p3/s.tmp"; mv "$HOME/p3/s.tmp" "$HOME/p3/settings.json"
e2eout "$repo/install.sh" --profile "$HOME/p3" --sonnet claude-other
check "e2e: settings link refused"     '[ $rc -ne 0 ] && [[ $out == *"is a symlink"* ]] && [ -L "$HOME/p3/settings.json" ]'
check "e2e: never writes through a settings link" '[ "$(<$HOME/.claude/settings.json)" = "{\"theme\":\"d\"}" ]'
check "e2e: refused rerun changes no config" '! grep -q claude-other "$conf/router.conf" "$conf/config.yaml"'
rm -f -- "$HOME/p3/settings.json"
rm -f -- "$conf/hdr"; echo victim > "$HOME/victim"; ln -s "$HOME/victim" "$conf/hdr"
e2eout "$repo/install.sh" --profile "$HOME/p3"
check "e2e: router-home link refused"  '[ $rc -ne 0 ] && [[ $out == *"is a symlink"* ]] && [ "$(<$HOME/victim)" = victim ]'
rm -f -- "$conf/hdr" "$HOME/victim"
print yes | e2e "$repo/uninstall.sh"

# an adopted uninstall interrupted after unkit keeps the saved values for the rerun
mkdir -p "$HOME/w2"; echo '{}' > "$HOME/w2/.claude.json"
print -r -- '{"apiKeyHelper":"/mine","env":{"ANTHROPIC_BASE_URL":"http://127.0.0.1:8080","ANTHROPIC_AUTH_TOKEN":""}}' > "$HOME/w2/settings.json"
e2e "$repo/install.sh" --profile "$HOME/w2" --adopt
python3 -I "$repo/lib/settings_merge.py" unkit "$HOME/w2/settings.json" "$HOME/w2/.ccr-kit-prev.json" "$conf/master-key" http://127.0.0.1:4141
print yes | e2e "$repo/uninstall.sh"
check "e2e: interrupted uninstall rerun is lossless" 'python3 -I -c "import json,sys; sys.exit(json.load(open(sys.argv[1])) != {\"apiKeyHelper\": \"/mine\", \"env\": {\"ANTHROPIC_BASE_URL\": \"http://127.0.0.1:8080\", \"ANTHROPIC_AUTH_TOKEN\": \"\"}})" "$HOME/w2/settings.json" && [ ! -e "$HOME/w2/.ccr-kit-prev.json" ]'

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
