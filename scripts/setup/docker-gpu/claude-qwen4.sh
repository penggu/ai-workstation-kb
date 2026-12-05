#!/usr/bin/env bash
# claude-qwen4.sh - one Claude Code session on the Qwen4 server started by qwen4.sh. It only sets this model's name,
# context, port and key file, then runs claude-local.sh in its llama.cpp mode; everything else (the tunnel from another
# machine, the web-search tool, the pinned Claude Code settings) is claude-local.sh. Arguments go to it unchanged:
#
#   ./claude-qwen4.sh [--dry-run | --reuse-tunnel | any claude argument]
#
# From another machine (a Mac): set LOCAL_LLM_SSH_HOST as described in claude-local.sh. The key is then read over ssh
# from the same file name on the GPU machine. Every value below can be overridden by exporting the variable first.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEY="$HOME/.local/state/ai-workstation/qwen4/api-key"
export LOCAL_LLM_PORT=${LOCAL_LLM_PORT:-${QWEN4_PORT:-8085}}
export LOCAL_LLM_MODEL=${LOCAL_LLM_MODEL:-qwen4-35b-a3b}
export LOCAL_LLM_CTX=${LOCAL_LLM_CTX:-131072}
export LOCAL_LLM_KEY_FILE=${LOCAL_LLM_KEY_FILE:-$KEY}
export LOCAL_LLM_REMOTE_KEY_FILE=${LOCAL_LLM_REMOTE_KEY_FILE:-'~/.local/state/ai-workstation/qwen4/api-key'}
exec bash "$HERE/claude-local.sh" --backend llama "$@"
