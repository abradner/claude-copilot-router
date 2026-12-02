#!/bin/zsh -f
# Lists the models your Copilot seat offers, with limits, straight from Copilot: Claude ids first,
# then the others with the --extra argument to use. Warns about configured models the seat lacks.
# Use them with: ./install.sh --sonnet ID --opus ID --haiku ID [--extra ID]
set -eu
here="${0:A:h}"; source "$here/lib/common.sh"; ccr_load_conf; ccr_validate; ccr_scrub
py="$(ccr_python)"
"$py" -I "$CCR_LIB/list_models.py" "$CCR_SONNET" "$CCR_OPUS" "$CCR_HAIKU" ${=CCR_EXTRAS}
chmod 600 "$CCR_TOKENS"/* 2>/dev/null || true
