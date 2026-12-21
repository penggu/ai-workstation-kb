#!/usr/bin/env bash
# glimmer.sh - run Muse Glimmer 1.5 30B Uncensored (AtomicChat GGUF) on a pinned llama.cpp image, as a local API endpoint.
# Idempotent, undoable, every run leaves a debug trace (lib.sh). Same shape as qwen4.sh.
#
#   ./glimmer.sh status | download | start | stop | undo      [--dry-run] [--yes]
#   GLIMMER_QUANT=IQ3_S (default) | IQ4_XS      which file to download and serve
#   GLIMMER_NGL=99 (default)   layers on the GPU; lower it when the file does not fit (IQ4_XS: try 48)
#   GLIMMER_CTX=8192 (default) context size; the KV cache is small (2 KV heads, sliding window): 8K to 32K cost about 340 MiB
#   GLIMMER_VISION=off (default) | cpu | gpu   image input: also downloads and loads the vision projector (3.6 GiB).
#             gpu needs about 3.9 GB more VRAM; cpu keeps it in RAM (slower per image). Set it on download AND start.
#   GLIMMER_EFFORT=low|medium|high   default reasoning effort for every request (unset = the model's own default, which
#             thinks for thousands of tokens and fills a Claude Code context quickly); a request can still override it
#
#   download  the model file (12.5 or 14.2 GiB) from Hugging Face, resumable, checked against the SHA-256 in the
#             repository's SHA256SUMS (pinned below, also equal to Hugging Face's LFS hash)
#   start     one container "aiw-glimmer" on 127.0.0.1:8087 (GLIMMER_PORT), API key required, then waits for /health
#   stop      stops it
#   undo      stops it and deletes only the API key and the verified-markers this script created. The model files are
#             NOT deleted: remove the folder printed by `status` yourself.
#
# The model is a dense 28B model, not a mixture of experts: every token reads every weight, so a file that does not fit in
# VRAM (about 13.5 GB usable on a 16 GB card shared with the Windows desktop) is slow, unlike the Qwen4 setup in qwen4.sh.
# The image is the official llama.cpp server-cuda image pinned by digest (build 13537, 2026-12-20); it contains the
# commit the model's author tested (af0cdb0, 2026-12-18) and the BF16 fix of 2026-12-19. Older builds, including the one in
# qwen4.sh, predate Glimmer 1.5 vision/video support. Vision (the mmproj file) is not wired in here yet.
# Container hardening as in qwen4.sh: your user, no capabilities, no-new-privileges, read-only root, models read-only,
# published on 127.0.0.1 only. The model is an "abliterated" one: it answers requests the original refuses.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export AIW_STATE_DIR="${AIW_STATE_DIR:-$HOME/.local/state/ai-workstation/glimmer}"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

NAME=aiw-glimmer
ALIAS=muse-glimmer-1.5-30b
PORT=${GLIMMER_PORT:-8087}
QUANT=${GLIMMER_QUANT:-IQ3_S}
NGL=${GLIMMER_NGL:-99}
CTX=${GLIMMER_CTX:-8192}
EFFORT=${GLIMMER_EFFORT:-}
VISION=${GLIMMER_VISION:-off}
IMAGE='ghcr.io/ggml-org/llama.cpp@sha256:d940224284b7cff401b03b7b66e322ab76afbccfb09107d1a13f8e256ddface3'
MODEL_DIR=${GLIMMER_MODEL_DIR:-/mnt/wsl/llm-data/models/muse-glimmer-1.5-30b-uncensored}
HF_BASE=https://huggingface.co/AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF/resolve/main
KEY_FILE="$STATE_DIR/api-key"
SERVER_LOGS="$STATE_DIR/server-logs"
# name, size in bytes, SHA-256 (SHA256SUMS of the repository, read 2026-12-20; equal to the LFS ETag)
case $QUANT in
  IQ3_S)  FILES=("Muse-Glimmer-1.5-30B-Uncensored-IQ3_S.gguf 12524102336 941fd0ab6ac8eb3ba01f5be1a962608163010f981213f29bc9c7e9c0c834f388") ;;
  IQ4_XS) FILES=("Muse-Glimmer-1.5-30B-Uncensored-IQ4_XS.gguf 15218454464 be1dfc821e7e89b16e372dff19dd22302385d3dde77ecf9c0e4290695734f9c7") ;;
  *) echo "GLIMMER_QUANT must be IQ3_S or IQ4_XS" >&2; exit 2 ;;
esac
[[ $VISION =~ ^(off|cpu|gpu)$ ]] || { echo "GLIMMER_VISION must be off, cpu or gpu" >&2; exit 2; }
case $VISION in   # the projector: BF16 for the GPU, F16 for the CPU (as the model card says); file 2 of FILES
  gpu) FILES+=("mmproj-Muse-Glimmer-1.5-30B-Uncensored-BF16.gguf 3852786720 96ae317bb6741636efe642451abe709c223b6d435977b0ba3134e0483ad2f057") ;;
  cpu) FILES+=("mmproj-Muse-Glimmer-1.5-30B-Uncensored-F16.gguf 3849174048 c59b3318db3e93dda9c60a651b4fcbff81451540946b5ee46ea1dfe1a8d146c7") ;;
esac
[[ $PORT =~ ^[0-9]{4,5}$ ]] || { echo "GLIMMER_PORT must be a number" >&2; exit 2; }
[[ $NGL =~ ^[0-9]{1,3}$ ]] || { echo "GLIMMER_NGL must be a number" >&2; exit 2; }
[[ $CTX =~ ^[0-9]{3,7}$ ]] || { echo "GLIMMER_CTX must be a number" >&2; exit 2; }
[[ -z $EFFORT || $EFFORT =~ ^(low|medium|high)$ ]] || { echo "GLIMMER_EFFORT must be low, medium or high" >&2; exit 2; }

d() { if docker info >/dev/null 2>&1; then docker "$@"; else sudo docker "$@"; fi; }
health_ok() { curl -s --connect-timeout 2 --max-time 3 "http://127.0.0.1:$PORT/health" | grep -q '"ok"'; }
running() { [[ -n $(d ps -q -f "name=^${NAME}\$") ]]; }
model_ok() { # the file has the right size
  local n s h
  for f in "${FILES[@]}"; do read -r n s h <<<"$f"; [[ $(stat -c %s "$MODEL_DIR/$n" 2>/dev/null || echo 0) -eq $s ]] || return 1; done
}

do_download() {
  local n s h got
  if ((DRY_RUN)); then info "[dry-run] would create $MODEL_DIR if missing"; else mkdir -p "$MODEL_DIR"; fi
  for f in "${FILES[@]}"; do
    read -r n s h <<<"$f"
    if [[ -f $STATE_DIR/verified-$h && $(stat -c %s "$MODEL_DIR/$n" 2>/dev/null || echo 0) -eq $s ]]; then ok "already verified: $n"; continue; fi
    if ((DRY_RUN)); then info "[dry-run] would download and verify $n ($((s / 1048576)) MiB)"; continue; fi
    until [[ $(stat -c %s "$MODEL_DIR/$n" 2>/dev/null || echo 0) -eq $s ]]; do
      info "downloading $n (resumes where it stopped)"
      curl -fL -C - --retry 5 --retry-delay 10 --connect-timeout 20 -o "$MODEL_DIR/$n" "$HF_BASE/$n" || { warn "curl failed, retrying in 10 s"; sleep 10; }
    done
    info "verifying SHA-256 of $n (a minute or two)"
    got=$(nice -n 19 ionice -c3 sha256sum "$MODEL_DIR/$n" | cut -d' ' -f1)
    [[ $got == "$h" ]] || die "SHA-256 mismatch for $n: got $got, expected $h. The file was NOT marked verified; delete it and run download again."
    : >"$STATE_DIR/verified-$h"; ok "verified: $n"
  done
}

do_start() {
  model_ok || die "model file missing or incomplete in $MODEL_DIR (run: GLIMMER_QUANT=$QUANT $0 download)"
  if running; then
    if health_ok; then ok "already running and answering"; else warn "already running but /health does not answer (still loading, or stuck): wait, or run: $0 stop"; return 1; fi
    return 0
  fi
  for f in "${FILES[@]}"; do read -r _ _ h <<<"$f"; [[ -f $STATE_DIR/verified-$h ]] || die "model file was not verified (run: GLIMMER_QUANT=$QUANT $0 download)"; done
  if ((DRY_RUN)); then info "[dry-run] would start $NAME ($QUANT, ngl $NGL, ctx $CTX, effort ${EFFORT:-model default}, vision $VISION) on 127.0.0.1:$PORT with image $IMAGE"; return 0; fi
  d image inspect "$IMAGE" >/dev/null 2>&1 || { info "pulling the pinned image"; d pull "$IMAGE"; }
  mkdir -p "$SERVER_LOGS"
  [[ -s $KEY_FILE ]] || ( umask 077; python3 -I -c 'import secrets;print(secrets.token_hex(24))' >"$KEY_FILE" )
  local key envf="$TMPD/key.env" extra=()
  [[ $VISION == off ]] || extra+=(--mmproj "/models/${FILES[1]%% *}" --image-max-tokens 4096)
  [[ $VISION != cpu ]] || extra+=(--no-mmproj-offload)
  [[ -z $EFFORT ]] || extra+=(--chat-template-kwargs "{\"reasoning_effort\":\"$EFFORT\"}")
  # shellcheck disable=SC2034  # write_key_envfile reads it by name, so the value is never on a traced command line
  key=$(cat "$KEY_FILE")
  write_key_envfile "$envf" key
  d run -d --rm --name "$NAME" --gpus all --user "$(id -u):$(id -g)" \
    --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:rw,nosuid,nodev,size=1g --pids-limit 1024 \
    -e HOME=/tmp --env-file "$envf" -v "$MODEL_DIR":/models:ro -v "$SERVER_LOGS":/logs \
    -p "127.0.0.1:$PORT:8080" --entrypoint /app/llama-server "$IMAGE" \
    -m "/models/${FILES[0]%% *}" --alias "$ALIAS" -c "$CTX" -np 1 -ngl "$NGL" -fa on --jinja \
    --temp 1.0 --top-p 0.95 --top-k 64 "${extra[@]}" \
    --log-file "/logs/server-$(date +%Y%m%d-%H%M%S).log" --log-timestamps --no-webui --host 0.0.0.0 --port 8080 >/dev/null
  rm -f "$envf"
  local i
  for i in $(seq 1 "${GLIMMER_WAIT_STEPS:-90}"); do
    if health_ok; then ok "ready after about $((i * 3)) s: http://127.0.0.1:$PORT (model $ALIAS, $QUANT, key in $KEY_FILE)"; return 0; fi
    running || die "the container exited; see the newest file in $SERVER_LOGS"
    sleep 3
  done
  d stop -t 30 "$NAME" >/dev/null 2>&1 || true   # a half-loaded server would make the next start report success
  die "not ready after $((${GLIMMER_WAIT_STEPS:-90} * 3)) s (container stopped); a cold start can take longer, so run start again; see the newest file in $SERVER_LOGS"
}

do_stop() { if running; then d stop -t 30 "$NAME" >/dev/null; ok "stopped"; else info "not running"; fi; }

do_status() {
  info "model folder: $MODEL_DIR (quant $QUANT, ngl $NGL, ctx $CTX, vision $VISION)"
  if model_ok; then ok "model file present (size matches)"; else warn "model file missing or incomplete"; fi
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
  case "$cmd" in help|-h|--help) sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
  init_logging "glimmer-$cmd"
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
