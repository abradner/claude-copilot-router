# Sourced by every script. No secrets here.
# Paths and settings. Non-secret overrides live in $CCR_HOME/router.conf (written by install.sh).

die() { print -r -- "error: ${*//[[:cntrl:]]/ }" >&2; exit 1; }   # shown as it is: no escapes, one line

# Every path below is compared and deleted in canonical form (symlinks and .. resolved).
[[ ${HOME:-} == /?* && -d $HOME ]] || die "HOME must be an existing absolute directory: '${HOME:-}'"
HOME="${HOME:A}"
CCR_HOME="${${XDG_CONFIG_HOME:-$HOME/.config}:A}/claude-copilot-router"
CCR_TOKENS="$CCR_HOME/tokens"
CCR_VENV="$CCR_HOME/venv"
CCR_KEY="$CCR_HOME/master-key"
CCR_HDR="$CCR_HOME/hdr"
CCR_CONF="$CCR_HOME/router.conf"
CCR_MARK=".claude-copilot-router"     # marker in the profile dir: "created" or "adopted"
CCR_LIB="${${(%):-%x}:A:h}"     # this lib directory
umask 077

# Defaults (overridable by install.sh flags, persisted in router.conf)
CCR_PORT=4141
CCR_PROFILE="$HOME/.claude-copilot"
CCR_ALIAS=claude-copilot
CCR_SONNET=claude-sonnet-5.5
CCR_OPUS=claude-opus-5.5
CCR_HAIKU=claude-haiku-5.5
CCR_MAIN=sonnet
CCR_EXTRAS=""     # other Copilot models: space-separated ID or ID@responses
CCR_FORWARD=0    # 1: forward Claude Code's headers to Copilot for the Claude models

# Read router.conf as data (KEY=VALUE lines, known keys only), never as code.
ccr_load_conf() {
  [ -f "$CCR_CONF" ] || return 0
  local line k v
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line == \#* || -z $line ]] && continue
    k="${line%%=*}"; v="${line#*=}"
    case $k in
      CCR_PORT|CCR_PROFILE|CCR_ALIAS|CCR_SONNET|CCR_OPUS|CCR_HAIKU|CCR_MAIN|CCR_EXTRAS|CCR_FORWARD) typeset -g "$k=$v" ;;
      *) echo "warning: ignoring unknown key in $CCR_CONF: $k" >&2 ;;
    esac
  done < "$CCR_CONF"
}

ccr_save_conf() {
  local k
  { echo "# claude-copilot-router settings (not secret). Change with install.sh flags."
    for k in CCR_PORT CCR_PROFILE CCR_ALIAS CCR_SONNET CCR_OPUS CCR_HAIKU CCR_MAIN; do print -r -- "$k=${(P)k}"; done
    # only when used, so a conf without extras is unchanged and an older checkout reads it quietly
    [ -z "$CCR_EXTRAS" ] || print -r -- "CCR_EXTRAS=$CCR_EXTRAS"
    [ "$CCR_FORWARD" = 0 ] || print -r -- "CCR_FORWARD=$CCR_FORWARD"
  } > "$CCR_CONF"   # install.sh checked it is not a link
}

ccr_conf_hint() { [ -f "$CCR_CONF" ] && print -r -- " (saved in $CCR_CONF: pass the flag again, or edit or delete that file)"; }

ccr_validate() {
  local hint="$(ccr_conf_hint)"
  [[ $CCR_PORT == <1024-65535> ]] || die "port must be 1024-65535: $CCR_PORT$hint"
  [ "$CCR_PORT" != 4000 ] || die "port 4000 is not allowed: LiteLLM silently moves to a random port when 4000 is busy$hint"
  [[ $CCR_ALIAS =~ '^[A-Za-z][A-Za-z0-9_-]*$' ]] || die "bad alias name: $CCR_ALIAS$hint"
  [ "$CCR_ALIAS" != claude ] || die "--alias claude would replace your normal claude command$hint"
  ccr_validate_profile
  local m; for m in "$CCR_SONNET" "$CCR_OPUS" "$CCR_HAIKU"; do
    [[ $m =~ '^claude-[a-z0-9.-]+$' ]] || die "model ids must look like claude-<name>: $m$hint"
  done
  [[ $CCR_MAIN == (sonnet|opus|haiku) ]] || die "--main must be sonnet, opus or haiku: $CCR_MAIN$hint"
  [[ $CCR_FORWARD == (0|1) ]] || die "CCR_FORWARD must be 0 or 1: $CCR_FORWARD$hint"
  ccr_validate_extras
}

# Extra models: any Copilot id, served under that id. LiteLLM sends every id containing "claude" to
# Copilot's native endpoint and translates the rest, so a lookalike such as my-claude is refused.
ccr_validate_extras() {
  local hint=" (./install.sh --no-extras drops the saved extras)" e id n LC_ALL=C
  local -A seen
  for id in "$CCR_SONNET" "$CCR_OPUS" "$CCR_HAIKU"; do seen[$(ccr_cc_name "$id")]=1; done
  for e in ${=CCR_EXTRAS}; do
    id="${e%@responses}"
    [[ $id =~ '^[a-z][a-z0-9._-]{0,63}$' ]] \
      || die "bad extra model: $e (want a Copilot id from ./models.sh, optionally ID@responses)$hint"
    if [[ $id == *claude* ]]; then
      [[ $id =~ '^claude-[a-z0-9.-]+$' ]] || die "extra model ids containing claude must look like claude-<name>: $id$hint"
      [ "$id" = "$e" ] || die "@responses is not for Claude models (they use Copilot's own /v1/messages): $e$hint"
    fi
    n="$(ccr_extra_name "$id")"
    (( ! ${+seen[$n]} )) || die "model $id is configured twice (as $n)$hint"
    seen[$n]=1
  done
}

# The name the proxy serves an extra under: Claude ids as for the slots, anything else verbatim.
ccr_extra_name() { if [[ $1 == claude-* ]]; then ccr_cc_name "$1"; else print -r -- "$1"; fi }

# Add an extra to CCR_EXTRAS; one already there with the same id is replaced (its route may change).
ccr_add_extra() {
  local e; local -a keep
  [[ $1 != *[[:space:]]* && -n $1 ]] || die "bad extra model: '$1'"
  for e in ${=CCR_EXTRAS}; do [ "${e%%@*}" = "${1%%@*}" ] || keep+=("$e"); done
  keep+=("$1")
  CCR_EXTRAS="${(j: :)keep}"
}

# The checks uninstall needs too: profile and router home are paths we may delete.
ccr_validate_profile() {
  local hint="$(ccr_conf_hint)"
  [[ $CCR_PROFILE =~ '^/[A-Za-z0-9._/@+-]+$' ]] || die "profile must be a path of letters, digits and ._/@+- only: $CCR_PROFILE$hint"
  ccr_safe_profile "$CCR_PROFILE" || die "refusing profile path $CCR_PROFILE: $CCR_WHY$hint"
  ccr_safe_home || die "refusing router home $CCR_HOME: $CCR_WHY"
}

# The router's own state dir, which uninstall rm -rf's.
ccr_safe_home() {
  CCR_WHY="it must be a real directory named claude-copilot-router below \$HOME (check XDG_CONFIG_HOME)"
  [[ $CCR_HOME == "$HOME"/?* && ${CCR_HOME:t} == claude-copilot-router && $CCR_HOME == ${CCR_HOME:A} ]] || return 1
  # never this repo's own checkout, e.g. cloned to ~/.config/claude-copilot-router
  CCR_WHY="it is a git checkout; clone this repo anywhere except $CCR_HOME"
  [[ ! -e $CCR_HOME/.git ]] || return 1
  CCR_WHY="this repo (${CCR_LIB:h}) is inside it; put the repo somewhere else"
  [[ ${CCR_LIB:h} != "$CCR_HOME" && ${CCR_LIB:h} != "$CCR_HOME"/* ]]
}

# Files the router writes in its home are never symlinks.
ccr_no_links() {
  local f; for f; do [ ! -L "$f" ] || die "$f is a symlink; the router never writes through links. Remove it, then rerun"; done
}

# A profile path we are willing to create, and later rm -rf (with the marker present).
# Compared canonically, so a symlink to ~/.claude (or anything else listed) is refused too.
# On refusal CCR_WHY says why.
ccr_safe_profile() {
  local p="${1:A}" x
  CCR_WHY="it must be a directory below \$HOME"
  [[ $p == "$HOME"/?* ]] || return 1
  # never HOME's main Claude Code profile, ~/.config, the router home, or an XDG config dir
  local -A label=("${HOME}/.claude" "~/.claude (your main Claude Code profile)" "${HOME}/.config" "~/.config"
    "$CCR_HOME" "the router home" "${XDG_CONFIG_HOME:-/nonexistent}" "XDG_CONFIG_HOME (${XDG_CONFIG_HOME-})")
  for x in "$HOME/.claude" "$HOME/.config" "$CCR_HOME" ${XDG_CONFIG_HOME:+"$XDG_CONFIG_HOME"}; do
    CCR_WHY="it is, contains or is inside ${label[$x]}"
    x="${x:A}"
    [[ $p == "$x" || $p == "$x"/* || $x == "$p"/* ]] && return 1
  done
  # nor the profile in use right now, unless it is this router's own profile
  CCR_WHY="it is the active CLAUDE_CONFIG_DIR of this shell; run from a shell without it"
  if [[ -n ${CLAUDE_CONFIG_DIR:-} && $p == ${CLAUDE_CONFIG_DIR:A} && ! -f $p/$CCR_MARK ]]; then
    return 1
  fi
  return 0
}

# Claude Code wants Anthropic-style names (dashes); Copilot ids may use dots.
ccr_cc_name() { print -r -- "${1//./-}"; }

# Allow-list the exported environment: anything else could make LiteLLM log
# headers, open ports, migrate a DB, load foreign Python or remote config, or
# send the GitHub token elsewhere. LITELLM_MODE=PRODUCTION stops LiteLLM loading
# a .env file (e.g. ~/.env) that would undo this.
ccr_scrub() {
  local v
  for v in ${(k)parameters[(R)*export*]}; do
    case $v in
      HOME|PATH|USER|LOGNAME|SHELL|TMPDIR|LANG|LC_*|TERM|HTTPS_PROXY|HTTP_PROXY|NO_PROXY|ALL_PROXY|https_proxy|http_proxy|no_proxy|all_proxy|SSL_CERT_FILE|SSL_CERT_DIR|REQUESTS_CA_BUNDLE) ;;
      # unset on a readonly special (PPID, status, LINENO) is fatal in zsh: un-export those instead
      *) if [[ ${parameters[$v]} == *readonly* ]]; then typeset -g +x -- "$v"; else unset -- "$v"; fi ;;
    esac
  done
  # LiteLLM reads SSL_CERT_FILE (else certifi), not REQUESTS_CA_BUNDLE or the macOS Keychain
  [[ -z ${SSL_CERT_FILE-} && -n ${REQUESTS_CA_BUNDLE-} ]] && export SSL_CERT_FILE="$REQUESTS_CA_BUNDLE"
  export GITHUB_COPILOT_TOKEN_DIR="$CCR_TOKENS" LITELLM_MODE=PRODUCTION \
    LITELLM_LOCAL_MODEL_COST_MAP=True DISABLE_ADMIN_UI=True
}

ccr_python() {
  [ -x "$CCR_VENV/bin/python" ] || die "LiteLLM not installed; run ./install.sh"
  print -r -- "$CCR_VENV/bin/python"
}
# settings_merge.py is stdlib-only: any python3 will do, so uninstall works without the venv.
ccr_merge_python() {
  if [ -x "$CCR_VENV/bin/python" ]; then print -r -- "$CCR_VENV/bin/python"
  elif command -v python3 >/dev/null; then command -v python3
  else die "no python3 found (needed to edit the profile's settings.json)"; fi
}
ccr_key_ok() {
  [ -s "$CCR_KEY" ] || die "missing $CCR_KEY; run ./install.sh"
  [[ "$(<"$CCR_KEY")" =~ '^sk-[0-9a-f]{64}$' ]] || die "$CCR_KEY is malformed; delete it and rerun ./install.sh"
}

# ~/.zshrc alias block: a marker line plus one alias line.
ccr_drop_alias() {
  local zrc="$HOME/.zshrc"
  [ -f "$zrc" ] || return 0
  /usr/bin/sed -i '' '/^# claude-copilot-router alias$/{N;/\nalias [A-Za-z][A-Za-z0-9_-]*=/d;}' "${zrc:A}" \
    || echo "remove the claude-copilot-router alias from ~/.zshrc by hand"
}
ccr_write_alias() {
  local zrc="$HOME/.zshrc"
  ccr_drop_alias
  [ -s "$zrc" ] && [ -n "$(tail -c1 "$zrc")" ] && echo >> "$zrc"
  # Unset any exported Anthropic credentials or provider switches so only the proxy key is used.
  print -r -- "# claude-copilot-router alias
alias $CCR_ALIAS='env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_OAUTH_TOKEN -u ANTHROPIC_PROFILE -u CLAUDE_CODE_USE_BEDROCK -u CLAUDE_CODE_USE_VERTEX -u CLAUDE_CODE_USE_FOUNDRY -u ANTHROPIC_CUSTOM_HEADERS CLAUDE_CONFIG_DIR=$CCR_PROFILE claude'" >> "$zrc"
}

# Share an existing Claude Code profile: link skills + CLAUDE.md, copy hooks etc.
ccr_link_one() {  # ccr_link_one SRC NAME
  local from="$1/$2" to="$CCR_PROFILE/$2"
  [ -e "$from" ] || { echo "skip $2: $from missing"; return 0; }
  if [ -L "$to" ]; then
    [ "$(readlink "$to")" = "$from" ] && { echo "ok   $2 already linked"; return 0; }
    die "$to is a link to $(readlink "$to"); remove it first"
  fi
  [ -e "$to" ] && die "$to already exists in the profile; move it aside first"
  ln -s "$from" "$to" && echo "link $2 -> $from"
}
ccr_link_from() {  # ccr_link_from SRC [--no-hooks]
  local src="${1%/}"
  [ -d "$src" ] || die "--link-from: $src is not a directory"
  [ "${src:A}" != "${CCR_PROFILE:A}" ] || die "--link-from cannot be the router profile itself"
  ccr_link_one "$src" skills
  ccr_link_one "$src" CLAUDE.md
  [ ! -L "$CCR_PROFILE/.ccr-linked-from" ] || die "$CCR_PROFILE/.ccr-linked-from is a symlink; remove it"
  print -r -- "$src" > "$CCR_PROFILE/.ccr-linked-from"
  if [ "${2:-}" != --no-hooks ] && [ -f "$src/settings.json" ]; then
    "$(ccr_merge_python)" -I "$CCR_LIB/settings_merge.py" share "$src/settings.json" "$CCR_PROFILE/settings.json" "$CCR_PROFILE/.ccr-shared-keys.json"
  fi
}
ccr_unlink() {  # state lives in the profile, so this always undoes that profile's links
  local src n
  [ -f "$CCR_PROFILE/.ccr-linked-from" ] && src="$(<"$CCR_PROFILE/.ccr-linked-from")"
  if [ -n "${src:-}" ]; then
    for n in skills CLAUDE.md; do
      if [ -L "$CCR_PROFILE/$n" ] && [ "$(readlink "$CCR_PROFILE/$n")" = "$src/$n" ]; then
        rm -- "$CCR_PROFILE/$n" && echo "unlinked $n"
      fi
    done
    rm -f -- "$CCR_PROFILE/.ccr-linked-from"
  fi
  if [ -f "$CCR_PROFILE/.ccr-shared-keys.json" ]; then
    "$(ccr_merge_python)" -I "$CCR_LIB/settings_merge.py" unshare "$CCR_PROFILE/settings.json" "$CCR_PROFILE/.ccr-shared-keys.json"
  fi
}
