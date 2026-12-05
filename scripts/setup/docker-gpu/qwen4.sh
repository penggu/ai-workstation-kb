#!/usr/bin/env bash
# qwen4.sh - run Qwen4-35B-A3B (unsloth GGUF, UD-Q4_K_XL) on a pinned llama.cpp image, as a local API endpoint for
# Claude Code (claude-qwen4.sh) and OpenAI clients. Idempotent, undoable, every run leaves a debug trace (lib.sh).
#
#   ./qwen4.sh status | download | start | stop | undo      [--dry-run] [--yes]
#
#   download  the two model files (33.8 GiB) from Hugging Face, resumable, each checked against a pinned SHA-256
#   start     one container "aiw-qwen4" on 127.0.0.1:8085 (QWEN4_PORT), API key required, then waits for /health
#   stop      stops it
#   undo      stops it and deletes only what this script created under its state folder (the key, the markers, the logs
#             of its own runs are kept). The model files are NOT deleted: remove ~/models/gguf/qwen4-35b-a3b yourself.
#
# Why a separate script from local-llm.sh: that one is built around the root-owned controller and one fixed model. This
# user is in the docker group (observed 2026-12-05), so this script calls docker directly; without that access it
# falls back to `sudo docker`. The container itself is restricted like the controller's: runs as you, all capabilities
# dropped, no-new-privileges, read-only root, models mounted read-only, published on 127.0.0.1 only.
#
# The image is the official llama.cpp server-cuda image pinned by digest (build 13004). The older image that
# local-llm.sh uses (build 12033) cannot load this model: "unknown pre-tokenizer type: 'qwen4'".
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export AIW_STATE_DIR="${AIW_STATE_DIR:-$HOME/.local/state/ai-workstation/qwen4}"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

NAME=aiw-qwen4
ALIAS=qwen4-35b-a3b
PORT=${QWEN4_PORT:-8085}
IMAGE='ghcr.io/ggml-org/llama.cpp@sha256:17fc3f82732424c3c12f015838fdfa1ddf3b61340e11c15872a8685364362df8'
MODEL_DIR=${QWEN4_MODEL_DIR:-$HOME/models/gguf/qwen4-35b-a3b/UD-Q4_K_XL}
HF_BASE=https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-Q4_K_XL
KEY_FILE="$STATE_DIR/api-key"
SERVER_LOGS="$STATE_DIR/server-logs"
# file name, size in bytes, SHA-256 (published by Hugging Face for the files downloaded on 2026-12-05)
FILES=(
  "Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf 24719106144 c70ce391c1a6bb464837e52c5c5648292cb48b7ab38fb01b2238ed0676b97cb8"
  "Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf 11520258240 419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4"
)
[[ $PORT =~ ^[0-9]{4,5}$ ]] || { echo "QWEN4_PORT must be a number" >&2; exit 2; }

d() { if docker info >/dev/null 2>&1; then docker "$@"; else sudo docker "$@"; fi; }
health_ok() { curl -s --connect-timeout 2 --max-time 3 "http://127.0.0.1:$PORT/health" | grep -q '"ok"'; }
running() { [[ -n $(d ps -q -f "name=^${NAME}\$") ]]; }
model_ok() { # every file has the right size
  local n s h
  for f in "${FILES[@]}"; do read -r n s h <<<"$f"; [[ $(stat -c %s "$MODEL_DIR/$n" 2>/dev/null || echo 0) -eq $s ]] || return 1; done
}

do_download() {
  local n s h got
  mkdir -p "$MODEL_DIR"
  for f in "${FILES[@]}"; do
    read -r n s h <<<"$f"
    if [[ -f $STATE_DIR/verified-$h && $(stat -c %s "$MODEL_DIR/$n" 2>/dev/null || echo 0) -eq $s ]]; then ok "already verified: $n"; continue; fi
    if ((DRY_RUN)); then info "[dry-run] would download and verify $n ($((s / 1048576)) MiB)"; continue; fi
    until [[ $(stat -c %s "$MODEL_DIR/$n" 2>/dev/null || echo 0) -eq $s ]]; do
      info "downloading $n (resumes where it stopped)"
      curl -fL -C - --retry 5 --retry-delay 10 --connect-timeout 20 -o "$MODEL_DIR/$n" "$HF_BASE/$n" || { warn "curl failed, retrying in 10 s"; sleep 10; }
    done
    info "verifying SHA-256 of $n (a few minutes)"
    got=$(nice -n 19 ionice -c3 sha256sum "$MODEL_DIR/$n" | cut -d' ' -f1)
    [[ $got == "$h" ]] || die "SHA-256 mismatch for $n: got $got, expected $h. The file was NOT marked verified; delete it and run download again."
    : >"$STATE_DIR/verified-$h"; ok "verified: $n"
  done
}

do_start() {
  model_ok || die "model files missing or incomplete in $MODEL_DIR (run: $0 download)"
  if running; then
    if health_ok; then ok "already running and answering"; else warn "already running but /health does not answer (still loading, or stuck): wait, or run: $0 stop"; return 1; fi
    return 0
  fi
  for f in "${FILES[@]}"; do read -r _ _ h <<<"$f"; [[ -f $STATE_DIR/verified-$h ]] || die "model files were not verified (run: $0 download)"; done
  if ((DRY_RUN)); then info "[dry-run] would start $NAME on 127.0.0.1:$PORT with image $IMAGE"; return 0; fi
  d image inspect "$IMAGE" >/dev/null 2>&1 || { info "pulling the pinned image"; d pull "$IMAGE"; }
  mkdir -p "$SERVER_LOGS"
  [[ -s $KEY_FILE ]] || ( umask 077; python3 -I -c 'import secrets;print(secrets.token_hex(24))' >"$KEY_FILE" )
  local key envf="$TMPD/key.env"
  # shellcheck disable=SC2034  # write_key_envfile reads it by name, so the value is never on a traced command line
  key=$(cat "$KEY_FILE")
  write_key_envfile "$envf" key
  d run -d --rm --name "$NAME" --gpus all --user "$(id -u):$(id -g)" \
    --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:rw,nosuid,nodev,size=1g --pids-limit 1024 \
    -e HOME=/tmp --env-file "$envf" -v "$MODEL_DIR":/models:ro -v "$SERVER_LOGS":/logs \
    -p "127.0.0.1:$PORT:8080" --entrypoint /app/llama-server "$IMAGE" \
    -m "/models/${FILES[0]%% *}" --alias "$ALIAS" -c 131072 -np 1 -ngl 99 --fit off \
    --load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU --cpu-moe --moe-cache-mib 5632 --moe-cache-cpu-share 0.0 \
    -fa on -ctk q8_0 -ctv q8_0 --jinja --reasoning-budget 8192 \
    --spec-type draft-mtp --spec-draft-n-max 2 --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0 \
    --log-file "/logs/server-$(date +%Y%m%d-%H%M%S).log" --log-timestamps --no-webui --host 0.0.0.0 --port 8080 >/dev/null
  rm -f "$envf"
  local i
  for i in $(seq 1 "${QWEN4_WAIT_STEPS:-90}"); do
    if health_ok; then ok "ready after about $((i * 3)) s: http://127.0.0.1:$PORT (model $ALIAS, key in $KEY_FILE)"; return 0; fi
    running || die "the container exited; see the newest file in $SERVER_LOGS"
    sleep 3
  done
  d stop -t 30 "$NAME" >/dev/null 2>&1 || true   # a half-loaded server would make the next start report success
  die "not ready after $((${QWEN4_WAIT_STEPS:-90} * 3)) s (container stopped); a cold start can take longer, so run start again; see the newest file in $SERVER_LOGS"
}

do_stop() { if running; then d stop -t 30 "$NAME" >/dev/null; ok "stopped"; else info "not running"; fi; }

do_status() {
  if model_ok; then ok "model files present (sizes match)"; else warn "model files missing or incomplete in $MODEL_DIR"; fi
  local n s h
  for f in "${FILES[@]}"; do
    read -r n s h <<<"$f"
    if [[ -f $STATE_DIR/verified-$h ]]; then ok "verified: $n"; else info "not verified yet: $n"; fi
  done
  if d image inspect "$IMAGE" >/dev/null 2>&1; then ok "image present"; else info "image not pulled yet (start pulls it)"; fi
  if running; then ok "running: $(d ps --filter "name=^${NAME}\$" --format '{{.Status}}')"; else info "not running"; fi
}

do_undo() {
  do_stop
  if ((DRY_RUN)); then info "[dry-run] would delete $KEY_FILE and the verified-* markers"; return 0; fi
  confirm "Delete the API key and markers this script created? (model files are kept)" || die "aborted"
  rm -f -- "$KEY_FILE" "$STATE_DIR"/verified-*
  ok "undone; model files untouched in $MODEL_DIR"
}

main() {
  DRY_RUN=0
  local cmd=${1:-help}; (($#)) && shift
  while (($#)); do case "$1" in --dry-run) DRY_RUN=1 ;; --yes|-y) ASSUME_YES=1 ;; -h|--help) cmd=help ;; *) echo "unknown option: $1" >&2; exit 2 ;; esac; shift; done
  case "$cmd" in help|-h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
  init_logging "qwen4-$cmd"
  info "command: $cmd (dry-run=$DRY_RUN)"; snapshot
  case "$cmd" in
    status)   do_status ;;
    download) do_download ;;
    start)    do_start ;;
    stop)     do_stop ;;
    undo)     do_undo ;;
    *)        die "unknown command: $cmd (status | download | start | stop | undo)" ;;
  esac
  record "$cmd" run "done"
}
main "$@"
