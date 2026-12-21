# Muse Glimmer 1.5 30B Uncensored on a 16 GB card (llama.cpp in Docker, WSL2)

> **Last verified:** 2026-12-20, one machine (RTX 5070 Ti 16 GB shared with the Windows desktop, i7-9700F, 64 GB RAM, WSL2 Ubuntu 26.04) · llama.cpp build 13537 (commit 3e09b6332), image pinned by digest · **Status:** serves and finishes small Claude Code tasks; quality not measured · **Scripts:** `glimmer.sh`, `test-glimmer.sh`

[AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF](https://huggingface.co/AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF) is an "abliterated" copy of Meta's Muse Glimmer 1.5 30B (Apache-2.0): a refusal direction was edited out, so it answers requests the original refuses. It is a **dense 28B model** (52 layers, 2 KV heads, sliding window 2048, trained context 1,048,576), not a mixture of experts, and a reasoning model (it thinks before it answers).

## Which file, and which tool

Dense means every token reads every weight, so a file that does not fit in VRAM is slow. About 13 GB of the 16 GB is usable (the Windows desktop holds about 3 GB).

| File | Size | KL vs original (author's data, lower is better) | Result here |
|---|---|---|---|
| IQ3_S | 11.7 GiB | 0.057 | fits entirely: **about 52 tok/s** generation, about 1800 tok/s prompt |
| IQ4_XS | 14.2 GiB | 0.024 | does not fit; with 44 of 52 layers on the GPU about 6 tok/s, with 47 about 5 to 8 tok/s (noisy), prompt 700 to 930 tok/s |

**Use IQ3_S.** IQ4_XS is about nine times slower for a smaller quality gap; keep it for jobs where waiting is fine. The author's default pick, Q4_K_M, is bigger than IQ4_XS and no more accurate, so it is not worth trying on this card.

**Tool: llama.cpp.** The model card was tested with it. The image used for Qwen4 (build 13004, 2026-12-05) predates Glimmer 1.5's vision and video support (2026-12-18); the image here (build 13537) contains the author's tested commit and the 2026-12-19 fix. Strata has no release for this model yet (its issues for Glimmer were open on 2026-12-20), and its strength, expert offload for mixture-of-experts models, does not apply to a dense one.

## Run it

```bash
cd scripts/setup/docker-gpu
GLIMMER_QUANT=IQ3_S ./glimmer.sh download     # 11.7 GiB, resumable, SHA-256 checked against the repository's SHA256SUMS
GLIMMER_CTX=49152 GLIMMER_EFFORT=low ./glimmer.sh start    # 127.0.0.1:8087, API key required
./glimmer.sh stop        # stop it;  ./glimmer.sh undo  deletes only the key and markers, never the model files
```

Model files go to `/mnt/wsl/llm-data/models/muse-glimmer-1.5-30b-uncensored` (an ext4 virtual disk; do not use `/mnt/c`..`/mnt/f`, which are slow 9p mounts). A start takes about 12 s with warm files. The download ran at about 14 MiB/s.

For Claude Code: `LOCAL_LLM_PORT=8087 LOCAL_LLM_KEY_FILE=~/.local/state/ai-workstation/glimmer/api-key LOCAL_LLM_MODEL=muse-glimmer-1.5-30b LOCAL_LLM_CTX=49152 LOCAL_LLM_MAX_OUTPUT=4096 ./claude-local.sh --backend llama`.

## Settings that mattered

- **Context.** The KV cache is small: 8K to 32K cost about 340 MiB, and 48K ran with 15.4 GB used in total (including Windows). 8192 is too small for Claude Code.
- **`LOCAL_LLM_MAX_OUTPUT`.** `claude-local.sh` reserves 16000 output tokens on the llama path. With a 32K or 48K window that leaves too little, and Claude Code ends the run with "Autocompact is thrashing" (exit 1) even though the files were right and the server was never near its limit. Setting it to 4096 fixed it.
- **Reasoning effort.** By default the model thinks for thousands of tokens (a 400-token cap was used up before any answer appeared). `GLIMMER_EFFORT=low` sets `reasoning_effort` for every request through the chat template; the same question went from 758 to 175 tokens.

## Image input (checked 2026-12-20)

`GLIMMER_VISION=cpu|gpu` (set on `download` and on `start`) also fetches and loads the vision projector (3.6 GiB, SHA-256 checked) and starts the server with `--mmproj ... --image-max-tokens 4096`. Test image: a 480x320 PNG with a red square (top left), a blue circle (top right) and a green bar with the white digits "73" (bottom).

| Mode | VRAM in total (incl. Windows) | First request with the image | Generation |
|---|---|---|---|
| `cpu` (F16 projector, `--no-mmproj-offload`), 16K context | 14.3 GB | 43 s, of which about 38 s is encoding the image on the CPU | 51.7 tok/s |
| `gpu` (BF16 projector), 8K context | 15.9 GB (card has 16.3 GB) | 20 s; the same image again 4 s | 36 to 38 tok/s |

Both modes described the picture correctly (all three shapes, colours, positions and the digits 7 and 3), also through Claude Code's Read tool (47 s). **`cpu` is the better default here:** the GPU projector squeezes VRAM to within 0.4 GB of the limit, and generation was slower (my guess is that Windows starts using shared memory when VRAM is full; not verified). `gpu` makes sense only if you send many images. With the file in `gpu` mode llama.cpp could not shrink anything to fit ("n_gpu_layers already set by user"), so it simply fit by a small margin.

## Measured (one run each)

| | IQ3_S |
|---|---|
| Generation | 52.7 tok/s (short chat and code), 50.2 at a 4K prompt |
| Prompt | 172 to 202 tok/s on short prompts, 1808 tok/s on a 3225-token prompt |
| VRAM, total including Windows | 15.0 GB at 8K, 15.3 GB at 32K, 15.4 GB at 48K (card has 16.3 GB) |

Claude Code tasks through `claude-local.sh` (results checked by hand):

| Task | Result | Time |
|---|---|---|
| Fix the interval-merge bug (32K context) | correct, both faults named | 148 s |
| Word-frequency CLI plus tests, 32K context, default effort | files correct, but the run ended with the autocompact error | 193 s |
| Same task, 48K, effort low, max output 4096 | tests pass, output correct | 77 s |
| Same task, 48K, effort low, max output left at 16000 | wrong output order and a failing test, autocompact error | 215 s |

For comparison, the same word-frequency task took 562 s on Qwen4 with llama.cpp and 101 s on Strata with Qwen3.8 (see [claude-code-local.md](claude-code-local.md)); the settings differ, so this is only a rough guide.

## Not checked

Quality beyond these small tasks, the multi-file task, long sessions, video, more than one test image, OCR or chart reading, the effect of `GLIMMER_EFFORT=low` on harder problems (it shortens thinking), and whether the abliteration changes how the model behaves as an agent with tools. Each result is one run.
