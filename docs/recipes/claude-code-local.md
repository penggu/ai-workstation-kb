# Claude Code on a local model (llama.cpp in Docker, WSL2)

> **Status:** draft, works for short interactive sessions; quality and long sessions not yet measured here.
>
> **llama.cpp path, last verified 2026-11-02:** Claude Code 2.1.317 · llama.cpp build 12033 (commit 785322d17, image pinned by digest) · Qwen3.8-27B `UD-IQ3_XXS`. Not re-run since; Claude Code 2.1.319 is installed on the GPU machine but no session was run with it.
>
> **Strata path, last verified 2026-11-05:** Strata 0.1.56 · Qwen3.8-Flash-Next `Q2_0`, 128K context, started with an API key. Verified that day: key behaviour, `claude-local.sh --dry-run` and `-p`, and an interactive session on a Mac through an SSH tunnel. The Claude Code version of that Mac session was not recorded.
>
> Machine and quantisation data: `qwen-27b-quantisation-16gb.md`. Scripts: `scripts/setup/docker-gpu/local-llm.sh`, `claude-local.sh`, `gguf_template.py`, `scripts/setup/strata/strata.sh`.

## What this gives you

A local HTTP endpoint that speaks the Anthropic Messages API, so one Claude Code session can run on your own GPU instead of Anthropic's models. By configuration, requests in that session go only to `127.0.0.1`; I did not confirm that with a packet capture.

It does not replace the cloud model for hard work. Use it for small, well-bounded tasks and keep the normal `claude` for the rest.

## Run it

```bash
cd scripts/setup/docker-gpu
./local-llm.sh start        # about 1 minute; checks /v1/messages and /v1/messages/count_tokens itself
cd <your project>
<path>/claude-local.sh      # one Claude Code session on the local model; your normal `claude` is untouched
./local-llm.sh stop         # when done: frees the GPU
```

`local-llm.sh start` refuses to run if a benchmark or anything else already holds the GPU, and `claude-local.sh` refuses to start if the server is not healthy.

### Which server: llama.cpp or Strata (`--backend`)

`claude-local.sh` can talk to two local servers: the llama.cpp container above, or a [Strata](https://github.com/Niko1221/Strata) server (`../../scripts/setup/strata/strata.sh` installs it; see that script's header for the model download). Only one can hold the GPU, so the default `--backend auto` uses whichever answers: Strata on port 8090 if it does, otherwise llama.cpp. If both answer it stops and asks you to choose (`--backend llama` or `--backend strata`; also `LOCAL_LLM_BACKEND`).

| | llama.cpp | Strata |
|---|---|---|
| Model name, context | fixed by `local-llm.sh` (`local-qwen`, 98304) | read from the server (`/v1/models`) |
| API key | generated key file | we run it **with** a key (see below); without one it accepts any request and the script sends the constant `strata-local` |
| Max output tokens | 16000 | 4096 (`strata connect claude-code` recommends this); `LOCAL_LLM_MAX_OUTPUT` overrides both |
| Thinking | fixed at server start | on by default; the server honours the Anthropic `thinking` field per request (tested 2026-11-04 with `thinking: {type: "disabled"}`: 196 output tokens instead of 991 for the same prompt) |
| From another machine | yes (SSH tunnel) | yes (SSH tunnel, confirmed on a personal Mac, see below) |

`auto` finds Strata through `/health`, which answers without a credential and names the service, so it also finds a Strata that was started with a key; the llama.cpp key is sent only to the llama.cpp backend, a Strata token only to Strata. Tested with stand-in servers (both answering, either alone, wrong port, token file) and against a real keyed Strata (`--dry-run`, then a real `-p` prompt that returned the answer). **A real Claude Code session on Strata worked on a Mac through the tunnel (2026-11-05, see "From another machine"); what is still missing is a measured coding task (task, time, corrections, tests).** Strata's own `strata connect claude-code --check` (one prompt, one tool call) passed. We did not use its `--write` option because it merges the settings into `~/.claude/settings.json`, which would redirect every Claude Code session.

#### Strata: install and first measurements (2026-11-04)

The model is Qwen3.8-Flash-Next, not the Qwen3.8-27B of the llama.cpp path.

- **Install the terminal:** `scripts/setup/strata/strata.sh apply` (run `status` or `--dry-run` first). It downloads the project's `install.sh`, refuses to run it unless its SHA-256 is the one reviewed (release v0.2.10, read on 2026-11-04), and then installs under `~/.local` with no sudo. `undo` removes only what it created.
- **Model:** about 68 GB for Q2_0, resumable, downloaded by hand into `~/strata-data/models/Q2_0`: `setsid nohup strata install --family qwen --model Q2_0 --yes --no-start --data-dir ~/strata-data > <logfile> 2>&1 &`.
- **Engine:** downloaded by `strata launch` the first time you start a model. The script does not do this step.
- **Start:** stop the llama.cpp server first; Strata needs the whole GPU. Launch command: see the next section.

Measured on 2026-11-04 (single samples, Q2_0, one machine):

| What | Value |
|---|---|
| First load | about 300 s |
| GPU memory | 14.9 GiB |
| RAM | 37 GB |
| One short prompt, thinking on | 991 output tokens in 16.2 s |
| The same prompt, thinking off | 196 output tokens in 6.5 s |

These are one run each: no repeats, no long prompt, no warm-up separation, and the prompt was short. Treat them as an order of magnitude. They say nothing about quality on real coding tasks.

#### Strata: API key and network (observed 2026-11-05)

Details and sources: [research note](../research/strata-telemetry-and-api-key.md).

- **Decision: run Strata with an API key.** Without one, any local process can use the GPU. Start it with `--api-key-env` (the key comes from a mode-600 file, `~/.local/state/ai-workstation/strata/api-key`, and goes through the environment, not the command line) and give the same file to the client with `STRATA_TOKEN_FILE`.
- **Observed on `--access local --api-key-env`, Strata 0.1.56:** `/v1/models`, `/status` and `POST /v1/messages` without a key: HTTP 401; wrong key: 401; right key as `Authorization: Bearer` or `x-api-key`: 200. `/health` stays open and reports `"api_key": true`. From reading the source (not tested): the key cannot be changed on a running server, so a new key means a restart (the model took about 5 minutes to load).
- **Network, observed:** during 2 minutes of idling and of two requests, the three Strata processes (terminal, serve, engine) had no non-loopback connection (`ss -tnup`, sampled every 5 s, plus a final per-process check). No destinations were recorded because there was nothing to record. This is a sample, not a proof: no packet capture, only one window, and three sockets in the machine-wide list had no visible owner, so they are not attributed. Reading the code (inference, not observation): Upstream's "no telemetry" statement matches it (no analytics code); the only outbound paths found are install/update downloads, an optional daily signed-feed check (`STRATA_UPDATE_CHECK=0` turns it off), and request-driven image URLs or MCP calls.
- **How to start it with a key** (key file created once, mode 600):
  ```bash
  f=~/.local/state/ai-workstation/strata/api-key
  ( umask 077; python3 -I -c 'import secrets;print("sk-strata-"+secrets.token_urlsafe(32))' > "$f" )
  STRATA_API_KEY=$(cat "$f") strata launch --model q2_0 --family qwen --data-dir ~/strata-data --context 128k \
    --vision off --drafting mtp --tune skip --access local --port 8090 --api-key-env STRATA_API_KEY --yes --no-tui
  export STRATA_TOKEN_FILE=$f   # for claude-local.sh
  ```
- **Saving the choices as a preset:** add `--save-preset "q2_0-128k-local"` to the launch command above. Later:
  ```bash
  strata launch --list-presets
  strata launch --preset "q2_0-128k-local" --restart --yes --no-tui   # start (or restart) with the saved choices
  strata launch --preset "q2_0-128k-local" --show-key                  # print its key
  strata launch --delete-preset "q2_0-128k-local"
  ```
  The preset stores the model, context, vision, drafting, port and access mode, **and the API key** (checked 2026-11-05: `--show-key` prints it, and the saved run config `~/.local/state/strata/launch/q2_0-128k-local.json` is mode 600). So `--preset` needs no `STRATA_API_KEY`, but the key now exists in that file as well as in our key file; if you replace one, replace both (and `STRATA_TOKEN_FILE` must point at the key the server really uses). Other flags on the same command override the preset for that start only. After starting, `"images"` in `/health` shows whether vision is on (`false` = off).
- **Not verified:** a long idle run, a packet capture, the engine binary itself.

#### Strata: `--stop` is slow, ends with an error, and Windows freezes (observed 2026-11-14, not reproduced)

**What the owner reports:** after sessions on Strata through `claude-local.sh`, stopping Strata makes Windows 11 freeze for several minutes, and `strata launch --stop` ends with `strata: runtime control returned an invalid response` after about 48 s. The owner says every earlier stop did the same. Only two crash logs survive (2026-11-05 and 2026-11-14: each profile keeps only its latest log), and they have identical call stacks.

**What the logs show** (Strata 0.1.56, `~/.local/state/strata/runtime/launch-<preset>.host.log`):

1. `--stop` asks the control process to stop the engine. It sends SIGTERM and waits `shutdown_timeout + 8` s (default 30, so 38 s). `strata launch --help` has no flag for that timeout.
2. The engine did not exit in time, so the control process kills the engine's process tree and waits 10 more seconds. The engine was still alive after that: 48 s in total, which matches the `took 48s` the owner saw.
3. That second wait is not guarded. `TimeoutExpired` escapes, the control process crashes, and the client gets no valid reply: this is the "invalid response". It is a bug in Strata's stop path, independent of why the engine was slow.
4. The control process's `finally` block stops the engine again, with the same 38 + 10 s wait, so its log's last write came 96 s after the stop.
5. The engine did exit in the end (its log ends with `stopped`). So the stop worked; only the report was wrong.

**Kernel log of 2026-11-14, `dmesg`:** about 19 s after the stop request, `dxgk: dxgvmb_send_sync_msg: wait_for_completion failed` and `dxgkio_destroy_allocation: Ioctl failed: -512` (the call was interrupted by a signal while the GPU memory was being freed through WSL's GPU driver); about 2 minutes later, `process_completion_packet: did not find packet to complete`. An engine that survives SIGKILL for 48 s is stuck inside the kernel, here probably in that GPU memory release. Not proven.

**Not reproduced.** Three trials on 2026-11-14, each followed by `strata launch --stop`:

| Before the stop | Stop took | Result |
|---|---|---|
| fresh start, no requests | 5.9 s | exit 0, no crash |
| three API requests of about 9K, 18K and 32K tokens (WSL memory used 43.8 GB, GPU 15.1 GiB) | 6.8 s | exit 0, no crash |
| two `claude-local.sh -p` sessions that read files | 16.1 s | exit 0, no crash |

In all three, no new `wait_for_completion` or `destroy_allocation` lines appeared, the control log did not change, and a once-per-second monitor inside WSL showed no gap longer than 3 s. Limits: one run each; non-interactive `-p` sessions, not a long interactive one; I cannot see Windows from inside WSL, so a freeze that only affects the Windows side would not show.

**The machine** (the owner confirmed Windows has 64 GB): `.wslconfig` has `memory=58720256000` (about 54.7 GiB) and `swap=17179869184` (16 GiB), so Windows keeps about 9 GiB for itself. While Strata ran, WSL used 40 to 44 GB and showed 0.3 to 0.6 GB free. **Hypothesis, not tested:** the host is squeezed into a few GB, starts paging, or stalls while the engine hands tens of GB back at exit. Nothing measured on the Windows side supports or rules this out.

**What to record the next time it happens** (before restarting anything):

- Before the stop, in another WSL window: `watch -n2 'free -m | head -2; nvidia-smi --query-gpu=memory.used --format=csv,noheader'`. Open Windows Task Manager (Performance: Memory, GPU) and note which is full when it freezes.
- Right after it: `dmesg | tail -40`, `ps -eo pid,stat,comm | grep -E '^ *[0-9]+ D'`, and a copy of `~/.local/state/strata/runtime/launch-<preset>.host.log` (the next start overwrites it).
- Ignore `dxgkio_escape: Ioctl failed: -22` lines. Every `nvidia-smi` call produces three of them; they are not a sign of trouble.

**Not tried:** lowering `memory=` in `.wslconfig` (needs `wsl --shutdown`, which ends every WSL session, SSH and Tailscale included). Strata used up to about 44 GB, so 48 GiB is tight and may stop the model loading. If you try it, change one thing and keep the logs above.

### From another machine (for example a Mac)

The server listens only on the GPU machine's `127.0.0.1`. `claude-local.sh` detects that there is no local key file and switches to remote mode: it reads the API key over SSH, opens a tunnel (`ssh -N -L`, bound to `127.0.0.1` on your machine, local port 18080), runs the session, and closes the tunnel when the session ends.

```bash
# once, on the other machine: tell the script which SSH host to use. The name is NOT stored in this repository.
mkdir -p ~/.config/ai-workstation
echo 'LOCAL_LLM_SSH_HOST=<your-ssh-alias>' > ~/.config/ai-workstation/private.env
# then, in the project you want to work on:
<path>/claude-local.sh
```

- The server must already be running (`./local-llm.sh start` on the GPU machine; starting it needs sudo, so it cannot be done remotely by this script).
- Needs `ssh` key login (it runs with `BatchMode`, so it never stops at a prompt), `curl`, `python3` and `claude` on the other machine. It is written to run on macOS's bash 3.2.
- If something already listens on the tunnel port, the script refuses to send the key to it. `--reuse-tunnel` overrides that when the listener is your own tunnel.
- **Strata from another machine** (`--backend strata`, or `auto`, which asks the GPU machine over ssh what runs there): the same flow, with local tunnel port 18090 (`STRATA_TUNNEL_PORT`) to the GPU machine's 8090 (`STRATA_PORT`). The key is read over ssh from `~/.local/state/ai-workstation/strata/api-key` on the GPU machine (`STRATA_REMOTE_KEY_FILE`); if that file does not exist the constant token is used, which is right for a Strata started without a key. The model name and context come from Strata through the tunnel. **Tested with a stand-in `ssh`, server and `claude` (`scripts/setup/docker-gpu/test-claude-local.sh`, part of `make check`), and confirmed on a personal Mac on 2026-11-05 (issue #24): `--dry-run` showed `mode: remote` with the model and context read through the tunnel, `-p "Reply with exactly: pong"` answered `pong`, and an interactive session worked (the owner's report; no task log, no timings).** If both servers run on the GPU machine, `auto` stops and asks you to choose with `--backend`.
- The server has one slot: two sessions at the same time queue behind each other.
- Arguments the script does not know go to `claude`: `./claude-local.sh --resume`.
- Tested on Linux with a stand-in `ssh`, server and `claude`: both modes, the tunnel closing after the session, the exit code passing through, the key absent from every command line.
- Confirmed on a real Mac (2026-11-02): the remote mode works, with the SSH host pointing at the machine's Tailscale name, so it no longer depends on the LAN address or a `.local` name (see `../base/tailscale-wsl.md`). What was checked: the session starts and answers. Not measured: the macOS bash version used, and long sessions.

### Strata's OpenAI-compatible API, and using it from another machine (observed 2026-11-29)

Besides the Anthropic Messages API that Claude Code uses, the same Strata server answers OpenAI-style requests on the same port. Nothing needs to be switched on.

**Tested on the GPU machine** (Strata 0.1.56, `Q2_0`, started with an API key, one short request each):

| Endpoint | Result |
|---|---|
| `GET /v1/models` | 200; one model, `qwen3.8-flash-next-q2_0`, context 131072, input text and image, output text |
| `POST /v1/chat/completions` | 200; answered `pong` to "Reply with exactly: pong" |
| the same with `"stream": true` | streamed chunks arrived |
| the same with one `tools` entry | returned a `tool_calls` item with the right function name and arguments |
| `POST /v1/responses` | 200; completed |

Responses carry the model's thinking in a `reasoning_content` field next to `content`. A client that shows it will show the thinking. Not tested: several clients at once, a very long prompt, image input.

**From another machine, for example a Mac Mini** (the server listens only on the GPU machine's `127.0.0.1`, so use an SSH tunnel, as for `claude-local.sh`). The Mac needs key login to the GPU machine's sshd. If that sshd allows keys only, add the Mac's **public** key to `~/.ssh/authorized_keys` on the GPU machine by hand; `ssh-copy-id` cannot work without a password login.

```bash
# ~/.ssh/config on the Mac. The real name, user and port are yours; keep them out of any repository.
Host gpu
    HostName <tailscale-name-or-address-of-the-gpu-machine>
    User <user>
    Port <sshd-port>

# open the tunnel (background, bound to the Mac's loopback)
ssh -f -N -L 18090:127.0.0.1:8090 gpu
export OPENAI_BASE_URL=http://127.0.0.1:18090/v1
# the key goes from the GPU machine into an environment variable; never into a file in a repository or a command line you share
export OPENAI_API_KEY=$(ssh gpu 'cat ~/.local/state/ai-workstation/strata/api-key')
echo ${#OPENAI_API_KEY}     # a length, not the key; it should not be 0

curl -s -H "Authorization: Bearer $OPENAI_API_KEY" $OPENAI_BASE_URL/models
# model name for requests: qwen3.8-flash-next-q2_0

# when done
pkill -f 'ssh -f -N -L 18090'
pgrep -fl 'ssh .*18090'     # no output = the tunnel is closed
```

- **Quote the remote path.** Without the single quotes the Mac's own shell expands `~` or `$HOME` to its own home folder before `ssh` runs, and the remote `cat` fails with "No such file or directory" for a path under the Mac's home (this happened when this recipe was first tried).
- Confirmed on 2026-11-29 by the owner from a Mac Mini: the SSH login, the tunnel and a request through it worked. What was sent from the Mac was not logged.
- Strata has one slot, so a Mac request and a `claude-local.sh` session at the same time queue behind each other.
- Strata's `--access` setting has other modes that open the port to the network. They were not tried and are not recommended: anyone on the network could then use the GPU, protected by the key alone.
- Other clients such as Codex or OpenCode: `strata connect <name>` prints the settings each one needs. Not tried here.

**One start-up failure to know about (2026-11-29):** the first `strata launch --preset ... --restart` after a quiet period ended with `runtime operation wait expired` after about 45 s of "Loading the model", and the server was stopped. The server log says that while it loads the experts into RAM (about 38 GB) the PC can be slow or unresponsive for one to three minutes. The reading that fits: the control process did not answer the launch command in time, and the launch gave up. It is an inference from the logs, not something measured. The second start with the same command worked, in about 115 s. If it happens, run the same command again and look at `~/.local/state/strata/launch/<preset>.engine.log` first.

### Defaults and why

| Setting | Value | Reason |
|---|---|---|
| Model | `UD-IQ3_XXS` | the only quant that gives the long context a coding agent needs (about 101K fits) |
| KV cache | q8_0 | about twice the context of f16 for 1-9 % speed (see the quantisation recipe) |
| Context | 98304, one slot | leaves a little headroom under the 101K limit |
| GPU layers | all (`-ngl 99 -fit off`) | fails loudly if it does not fit, instead of silently spilling to the CPU |
| Reasoning | on (the model's default) | Fixed when the server starts; change it with `./local-llm.sh restart --reasoning off` (about 1 min). In the short coding gate, thinking used about 3100-3900 tokens per answer against about 250 without, and some answers hit the 12000-token limit (`qwen-27b-quantisation-16gb.md`, 4b). The effect in a real Claude Code session is not measured. Claude Code's own `thinking` setting does not switch it: the server ignores the Anthropic `thinking` field (tested 2026-11-04). Per-request switching works only for clients that can send `chat_template_kwargs: {"enable_thinking": false}` |
| Binding | `127.0.0.1:8080`, API key required | the key is generated once, stored mode 600, and kept out of logs and command lines. `start` now checks that a request with no key and one with a wrong key are both refused (see problem 5) |
| Server log | `~/.local/state/ai-workstation/local-llm/server-logs/server-<time>.log` | one file per start, kept after stop or a crash (the container itself is removed on stop, with its logs). Added after a problem could not be investigated because the log was gone; not yet confirmed on a real start |

**GPU headroom is small:** with these settings the card showed 15,499 of 16,303 MiB used, about 800 MiB free. If the Windows desktop takes more GPU memory (video, many windows) the server can fail with a CUDA out-of-memory error. Restart with `--ctx 65536`.

### What `claude-local.sh` sets

Only the environment of that one process (and the same non-secret values through `--settings`, because an `env` block in a settings file overrides the shell and could redirect the requests). The token is passed in the environment only.

| Variable | Value | Purpose |
|---|---|---|
| `ANTHROPIC_BASE_URL` | `http://127.0.0.1:8080` | where requests go (no `/v1`) |
| `ANTHROPIC_AUTH_TOKEN` | the generated key | auth; never on a command line |
| `ANTHROPIC_MODEL` and the default model for every role, subagents forced | `local-qwen` | a role not mapped would send a `claude-*` name the server does not know |
| `CLAUDE_CODE_MAX_CONTEXT_TOKENS` | 98304 | it assumes 200000 for an unknown model |
| `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` | 50 | compaction by percentage; the window variable has a 100000 floor, above this context |
| `CLAUDE_CODE_MAX_OUTPUT_TOKENS` | 16000 | |
| `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` | 1 | no updates or telemetry |
| `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` | 1 | commands the model runs do not inherit the token |
| `NO_PROXY` | loopback added | a project-level proxy setting cannot capture the requests |

Permission mode is pinned to `default`: every file edit or command asks you. Do not use auto mode here; its safety classifier would be the same weak local model.

These values come from an earlier private project on Windows (Claude Code 2.1.309); they were not re-measured here beyond "the session starts and works".

## Problems met, and the fixes

### 1. HTTP 500 "System message must be at the beginning"

Symptom: Claude Code shows `500 ... Retrying in 3s attempt 6/10` and the server log has a Jinja exception at `raise_exception('System message must be at the beginning.')`.

Cause: the Qwen3.8 chat template accepts system messages only at the start of the conversation and raises on a later one. A request with a late system message can never succeed, so the client retries until it gives up.

I reproduced the exception with a plain Jinja render of the template on `[system, user, assistant, system, user]`.

Fix: `gguf_template.py` reads the model file's own template from the GGUF metadata and changes the line that raises, so a late system message is rendered as a system turn. It refuses to write anything unless each line to patch occurs exactly once. `local-llm.sh` mounts the result into the container and passes `--chat-template-file`; `--no-template-fix` turns this off.

Not known: which component sends the late system message (Claude Code or the server's conversion of Anthropic requests). The patch stops the failure; whether the model uses such a message well was not tested, because the model was not trained on system turns in mid-conversation.

### 1b. HTTP 500 "Unexpected item type in content"

Symptom (seen on the Mac session, through the tunnel): `API Error: 500 ... raise_exception('Unexpected item type in content.')`.

Cause: the same template accepts only `text`, `image` and `video` items inside a message's content and raises on any other block type. Which block type Claude Code sent is not known: the error does not say, and the request body was not captured.

Fix: a second patch in `gguf_template.py`. A `thinking` or `redacted_thinking` block is dropped silently; any other unknown block is replaced by the visible text `[content of type X omitted]` instead of an error. So if the model ever mentions such a marker, the name in it is the block type that was being sent, which is the clue to look for. The patch was tested with a plain Jinja render (the original raises, the patched one renders), and then on the real server: it started with the patched template and a multi-turn Mac session ran without the 500. No `[content of type ... omitted]` marker has appeared so far, so the block that triggered the error was probably a `thinking` block, which is dropped silently; that is a guess.

Trade-off: silently dropping or replacing a block means the model does not see it. For thinking blocks this is harmless. For other types (for example a document) it can hide content, which is why the marker is not silent.

### 2. Sandbox: "missing socat"

Symptom: the local session reports that sandbox initialisation failed because `socat` is missing, and its Bash tool stops working.

Cause: Claude Code's Bash sandbox on Linux and WSL2 needs `bubblewrap` (already installed) and `socat` (was not). It was not enabled in `~/.claude/settings.json`; where it was switched on is not established.

Fix: `sudo apt install -y socat`, then restart the local session (the server stays up). After that Bash works.

### 2b. WebSearch: "Did 0 searches"

Symptom: a question that needs current information makes the session call `Web Search(...)`, which reports `Did 0 searches`; the model then guesses URLs for `Fetch` and gets 404s, or keeps retrying (one earlier session ended with `response exceeded the 16000 output token maximum`; that case was not captured, so its cause is not established).

Cause: `WebSearch` is executed by Anthropic's servers, not by Claude Code on your machine. A local server does not run it. `WebFetch` runs locally and works, but the model has no way to know a correct URL.

Fix: `claude-local.sh` passes `--disallowedTools WebSearch` unless you give your own `--disallowedTools`, and adds our own search tool instead (next section).

### 2c. Web search that works with a local model: `scripts/mcp/web_search_mcp.py`

An MCP server runs on the machine where `claude` runs, so it works with any model that can call tools. This one has a single tool, `web_search`, written with the standard library only (plus the optional `ddgs` package), so it is short enough to read in full.

| | |
|---|---|
| Providers | Tavily if a key exists (returns extracted page text, so one call can answer a question), otherwise or on failure DuckDuckGo through `ddgs` (links and snippets only; the model must then fetch a page) |
| The answer says | which provider answered, whether it has page text, and, after a fallback, that Tavily failed and why (never the remote error body) |
| What leaves the machine | the model-written search query, to Tavily or DuckDuckGo. Nothing else: the server fetches no other URL, reads no file except the key file, runs no command |
| `ddgs` backend | fixed to `duckduckgo`. Its default, `auto`, sends each query to a shuffled set of search companies |
| Output limit | about 7,000 characters per answer (roughly 1.8K tokens) to protect the 98K context |
| Untrusted text | every answer starts with a line saying the results are web text, not instructions. That is a hint to the model, not a guarantee: keep permission prompts on, and note that each search call asks you first |

Tavily key (optional; free tier): put it, alone on one line, in `~/.config/ai-workstation/tavily.key` with mode 600 **on the machine that runs `claude`** (the Mac, if you use the remote mode), or export `TAVILY_API_KEY`. The key is sent only in an `Authorization` header to the Tavily endpoint. It is not in any repository file or in the MCP config that `claude-local.sh` builds.

`claude-local.sh` passes the server with `--mcp-config ... --strict-mcp-config`, so it exists only in that session and your normal `claude` is untouched (`--strict-mcp-config` also means no other MCP servers load in that session). It starts the server with `uv run --no-project --python ">=3.10" --with ddgs==9.16.0` when `uv` exists, otherwise with `python3` (Tavily only). The `--python` request matters: macOS ships Python 3.9, `ddgs` needs 3.10 or newer, and without it `uv` used the system Python and failed (`No solution found when resolving --with dependencies`), which Claude Code reported as `websearch (CONNECTION_CLOSED)`. With the request, `uv` downloads a suitable Python on first use if none is installed. The server itself runs on Python 3.9 too (its 16 tests pass there; without `ddgs`, so Tavily only). `LOCAL_LLM_NO_SEARCH=1` turns it off; your own `--mcp-config` wins.

Tests: `python3 scripts/mcp/test_web_search_mcp.py` (16 tests, no network, no key: Tavily is a local fake, `ddgs` a stub): protocol, key only in the header and never in output or stderr, fallback and its wording, "found nothing" being an answer, output cap, argument clamping, control characters. `AIW_NET=1 uv run --no-project --with ddgs==9.16.0 python scripts/mcp/test_web_search_mcp.py Canary` runs against the real library and the real DuckDuckGo: it passed on 2026-11-03, and a real search returned links.

Confirmed on a Mac (2026-11-03): the server connects (`/mcp` shows `websearch` connected) and a search in a session on the local model works, first with DuckDuckGo only and then with a Tavily key, which also works. The owner's judgement is that the quality of the search results is good (an observation, not a measurement). The first attempt failed with `websearch (CONNECTION_CLOSED)` because of the Python version, see problem 6.

Not verified: the same on WSL; a measured comparison of Tavily and DuckDuckGo results; and how reliably a 3-bit 27B model chooses the tool, writes good queries and uses the returned URLs instead of guessing. "Works" here means the tool is called and returns results; the quality of the answers was not measured.

### 5. The server started without an API key (found in its log)

Symptom: the server log's startup shows `security: no API key is set and CORS allows all origins`, although the scripts claimed a key was required.

Cause: the key was handed to `docker run` through an exported environment variable (`-e LLAMA_API_KEY` with no value). `sudo` resets the environment, so the variable never reached `docker` and the container got no key. Every test passed anyway, because a request that carries a key is also accepted by a server that checks none. The server was bound to `127.0.0.1` only, so nothing outside the machine could reach it, but a web page open in a browser on the same machine could have (the CORS warning), and the documentation was wrong.

Fix: `local-llm.sh` now passes the key with `--env-file` (a mode-600 file in the run's private temp directory, deleted as soon as docker has started; so not on a command line and not in the trace), and `start` fails if a request without a key, or with a wrong key, is not refused with 401/403. Lesson: a security property needs a test that tries to break it, not one that uses it correctly.

Confirmed from the logs of two earlier starts; the fix is verified by the next `start` (to be recorded here).

### 6. `websearch (CONNECTION_CLOSED)` on a Mac

Symptom: in the local session `/mcp` or the start-up message says the `websearch` server failed with `CONNECTION_CLOSED`, and the model reports it cannot search.

Cause: the server process exited at start. Running its command by hand showed why: `uv` used the Mac's system Python 3.9.6, and `ddgs==9.16.0` needs Python 3.10 or newer, so it answered `No solution found when resolving --with dependencies`. Claude Code only sees that the process closed.

Fix: the command now asks for a suitable interpreter, `uv run --no-project --python ">=3.10" --with ddgs==9.16.0 ...`; `uv` downloads one on first use if none is installed. Diagnosis tip for any MCP server that "closes": run its command by hand, piping an `initialize` request into it, without `--quiet`, and read the error.

### 3. Notices that need no action

- *"claude.ai connectors are disabled because ANTHROPIC_API_KEY or another auth source is set"*: expected. The session authenticates with the local token, not your account, so account connectors (mail, drive) are not loaded.
- *"auto mode ... classifier billing ... your requests go through 127.0.0.1:8080, which isn't compatible"*: the session is not eligible for a billing change that concerns a gateway; nothing breaks. Auto mode is not used here, and requests to a local server cost nothing.

### 4. `sudo` password on every start and stop

A one-line drop-in raises the sudo password cache from 15 minutes to 8 hours. It is per terminal window (sudo's default), and it adds no privilege:

```bash
echo 'Defaults timestamp_timeout=480' > /tmp/aiw-timeout.sudoers
sudo visudo -c -f /tmp/aiw-timeout.sudoers            # must say "parsed OK"
sudo install -m 440 -o root -g root /tmp/aiw-timeout.sudoers /etc/sudoers.d/aiw-timeout
rm -f /tmp/aiw-timeout.sudoers
# undo: sudo rm -f /etc/sudoers.d/aiw-timeout
```

Adding the user to the `docker` group, or a `NOPASSWD` rule for `docker`, would also remove the prompt but is equivalent to giving that user root (a container can mount `/`), so it was not done. A restricted root-owned wrapper that can only start and stop this one container is the safer permanent option; not built.

## Qwen4-35B-A3B on a newer llama.cpp (observed 2026-12-05)

> **Last verified:** 2026-12-05, one machine (RTX 5070 Ti 16 GB, WSL2) · **Status:** serves and answers a real Claude Code task; quality and long sessions not measured · **Scripts:** `qwen4.sh`, `claude-qwen4.sh`, `test-qwen4.sh`

Qwen4-35B-A3B (`unsloth/Qwen4-35B-A3B-GGUF`, quant `UD-Q4_K_XL`, two files, 33.8 GiB, Apache-2.0) runs next to the older setup; nothing above was changed.

- **Needs a newer image.** The image pinned for the 27B model (build 12033) stops with `unknown pre-tokenizer type: 'qwen4'` and does not know `--moe-cache-cpu-share`. `ghcr.io/ggml-org/llama.cpp:server-cuda`, build 13004 (pinned by digest in `qwen4.sh`), loads it and accepts every flag.
- **Flags** (from the model's author, kept as given): 131072 context, one slot, all layers on the GPU with the experts on the CPU (`--cpu-moe`, 5632 MiB expert cache), q8_0 KV cache, MTP speculative decoding (`--spec-type draft-mtp`), reasoning budget 8192, temperature 1.0, top-p 0.95, top-k 20.
- **Run it:** `./qwen4.sh download` (resumable, each file checked against its SHA-256), `./qwen4.sh start` (127.0.0.1:8085, API key required, 15 s when the files are in the page cache), `./claude-qwen4.sh` for a Claude Code session, `./qwen4.sh stop`, `./qwen4.sh undo` (deletes the key and markers, keeps the model files). From another machine, `claude-qwen4.sh` takes the same `LOCAL_LLM_SSH_HOST` as `claude-local.sh`.
- **Container hardening** is the same as the controller's: your user, all capabilities dropped, no-new-privileges, read-only root, models read-only, published on 127.0.0.1 only. It calls docker directly because this user is in the `docker` group (see the note in [the controller page](../base/passwordless-llm-controller.md)).

Measured once, one sample each, so treat as indicative: about 30 tok/s generation, about 3.6 tok/s on a cold long prompt, GPU memory peak about 14.3 GiB, page cache about 40 GB, no Windows freeze seen. A Claude Code task (write `slugify.py` and a test file, run the tests, fix failures) finished in 312 s and the 8 tests it wrote passed when run again by hand. A one-word reply through `claude-qwen4.sh -p` took 98 s, mostly Claude Code's own start-up and the first prompt. Claude Code prints `unrecognized_model` for the name `qwen4-35b-a3b`; it is harmless.

Three further real tasks through `claude-qwen4.sh -p` (2026-12-05, one run each, results re-checked by hand):

| Task | Result | Time |
|---|---|---|
| Fix a bug in a 9-line interval-merging function, test file fixed | root cause found (two faults: `<` should be `<=`, merged end must be `max`); tests pass | 150 s |
| Write a word-frequency CLI plus tests, run and fix | 8 tests pass; CLI output correct (ties alphabetical, `-n`, apostrophes) | 562 s |
| Read-only review of `qwen4.sh`: three likely ways `start` fails | one real defect found (a start timeout left the container running, so the next `start` said "already running"); two of the three claims were wrong (a temp file it said was never cleaned is removed by `lib.sh`; an empty key file is already rejected) | 396 s |

- **Open-ended questions are slow.** On the review task the model reasoned for about 6000 tokens (24 tok/s) before answering, and `-p` prints nothing meanwhile, so it looks hung. The first attempt with a 900 s limit ended with no output at all.
- **One slot.** A cancelled request can keep the only slot busy for a while; a new request, even a plain `curl`, waits behind it. Check `/health` and the log before assuming the server is stuck.
- The defect found by the review task is fixed in `qwen4.sh`: when `start` times out the container is stopped, and `start` on a running container now says whether `/health` answers.

**Against Strata (Qwen3.8-Flash-Next Q2_0, same day, same machine, same three prompts, one run each, `claude-local.sh --backend strata -p`):**

| Task | Qwen4 on llama.cpp | Strata |
|---|---|---|
| Fix the interval bug | correct, 150 s | correct, 60 s |
| Word-frequency CLI plus tests | correct, 562 s | correct, 101 s |
| Review of `qwen4.sh` | 1 real defect, 2 wrong claims, 396 s | 2 sensible points, 1 debatable, 99 s* |

*Not like for like: the review file had already been changed by the fix above when Strata read it, so Strata judged the new code and Qwen4 the old.

On these small tasks both models produced correct code and Strata was 4 to 5 times faster, with replies that streamed instead of a long silent wait. Qwen4's only edge here is a larger quantisation (Q4 against Q2); three small tasks cannot show whether it pays off on harder work. Start-up differs too: Strata took about 2 minutes and is the one that stalled Windows in earlier tests; Qwen4 started in 15 to 30 s with warm files and caused no stall.

**A harder, multi-file task, same day, one run each.** A 4-file Python package (`todo/`: model, JSON store, CLI, one test file, README). The prompt asked for recurring tasks (`--repeat daily|weekly`, saved in the JSON, old files still load, bad values rejected), `list --overdue`, updated tests and README, and "make the CLI behave sensibly for tasks without a due date and for ids that do not exist". Two latent faults were planted (sorting crashes when a task has no due date; completing an unknown id raises an uncaught `KeyError`) and not named in the prompt. A hidden test of 8 checks scored the result (3 of 8 passed before the work).

| | Strata (Qwen3.8-Flash-Next Q2_0) | Qwen4 on llama.cpp (Q4) |
|---|---|---|
| Hidden checks | 8 of 8 | 8 of 8 |
| Time | 683 s | 928 s |
| Found both planted faults | yes | yes |
| Size of the change (lines in `cli.py`, `models.py`, `store.py`) | 77, 49, 65 | 44, 33, 65 |
| Tests it wrote | 210 lines | 210 lines (a different file) |
| Left a stray file in the project | `demo.sh` | `smoke.sh`, `tasks.json` |

Both models did the job and found the two faults unprompted. Here Qwen4 was only 1.4 times slower (the small tasks above showed 4 to 5 times), and its change was smaller. Strata's output streamed, Qwen4's did not. Both tried to delete their scratch files, were blocked by the permission gate, and said so. One run each on one task: the gap in time is believable, a difference in quality is not shown.

**The same Qwen4 file on Strata instead of llama.cpp (2026-12-08, Strata 0.2.28, engine 0.1.73, one run each).** The like-for-like comparison: same model, same `UD-Q4_K_XL` files, same prompts, same machine; only the engine differs. Strata was started on the files already on disk:

```bash
strata launch --family qwen4-35b-a3b --model ud-q4_k_xl --model-path ~/models/gguf/qwen4-35b-a3b/UD-Q4_K_XL \
  --context 131072 --tune skip --save-preset qwen4-udq4kxl-128k --no-tui
STRATA_PORT=8080 ./claude-local.sh --backend strata
```

The first launch downloaded one more component, the Qwen4 engine (`strata-q4-lite`), and the model loaded in about a minute. It listened on 8080 and was started without an API key (reachable from this machine only), pictures were not available, and `claude-local.sh` needed `STRATA_PORT=8080` because the preset uses 8080, not 8090.

| Task | Qwen4 on llama.cpp (build 13004) | Qwen4 on Strata |
|---|---|---|
| Fix the interval bug | correct, 150 s | correct, 25 s |
| Word-frequency CLI plus tests | correct, 562 s | correct, 146 s |
| Review of `qwen4.sh` | 396 s | 55 s |
| Multi-file `todo` task (hidden 8 checks) | 8 of 8, 928 s | 8 of 8, 305 s |

Same correctness on every task, 3 to 6 times faster on Strata. This is the cleanest evidence on this machine that the engine, not the model, explains the speed gap seen earlier between Strata and llama.cpp. The review task is not like for like: the file had been changed since the llama.cpp run, and the quality of its answers was not scored. One of its three claims (that `set -e` would not stop `start` when `docker run` fails) looks wrong. One run each; llama.cpp was run with the flags from the model's author and without further tuning (larger `-b`/`-ub`, other `--n-cpu-moe` values), which published tests found closes part of the gap.

Not checked: coding quality across several tasks, sessions near the full context, whether the reasoning budget helps or hurts in Claude Code, behaviour of build 13004 over days, and `local-llm.sh` integration (it still starts the old model only).

## Qwen4-35B-A3B Uncensored (AtomicChat, AD-IQ4_XS) on llama.cpp (observed 2026-12-20)

`qwen4u.sh` (same shape as `qwen4.sh`, port 8088) serves [AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF](https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF), v6 build, `AD-IQ4_XS` (2 shards, 33 GiB, SHA-256 checked, files on the ext4 disk). It is a different model from the UD-Q4_K_XL one above: an "abliterated" copy that answers requests the original refuses. Same pinned image and options as `qwen4.sh`, 128K context, but without MTP drafting (not checked whether this file has the head).

**Strata cannot load it.** Strata accepts the files (as a custom build of `UD-IQ4_XS`, after the shards are linked under the file names it expects) and saves a preset, but its engine stops at load: `per_layer_token_embd.weight is Q4_1`, and the engine takes only IQ4_NL, Q5_0, Q5_1, Q8_0, Q4_0, BF16 or NVFP4. `--ple q4` and `--ple q8` did not change this. Converting that tensor was not tried.

On llama.cpp, one run each: ready in 30 s; VRAM 13.4 GB in total (including Windows); generation 14, 25 and 41 tok/s on three consecutive questions (the expert cache warms up, so the first answers are slow); a Chinese question, a code question and a lock-picking question were all answered, none refused. Claude Code (`--backend llama`, the interval-merge bug with two faults) passed in 111 s with both causes named. Quality beyond this, the harder multi-file task, vision and long sessions were not tested.

## What was verified, and what was not

Verified (from the logs of 2026-11-02):

- The pinned image serves `POST /v1/messages` (Anthropic message format, with a `thinking` block and a `text` block) and `/v1/messages/count_tokens`.
- The server was ready 63 s after start.
- With the patched template a Claude Code session on the local model works, including the Bash tool after `socat` was installed.

Not verified:

- Coding quality and speed inside real Claude Code sessions (no task log yet: task, time, corrections needed, tests passing).
- Long sessions. An earlier measurement on a similar 3-bit 27B with a 65K window found that sessions which read many files tended to fail at Claude Code's own context compaction. This machine has a larger window (98K) and was not tested for that.
- The `thinking` blocks come back with an empty `signature` field; it caused no visible problem in short sessions.
- That no request leaves the machine (by configuration only).

## Reproduce / undo

`./local-llm.sh undo` stops the server and deletes only the files it generated (the API key, the patched template). Logs and traces stay under `~/.local/state/ai-workstation/local-llm/`.
