# NemoChonk-Nano-95B-A7B on TandemEngine v0.23.1

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-blue.svg)](LICENSE)

`run.sh` downloads and serves Mistral's **NemoChonk-Nano-95B-A7B** with
[TandemEngine](https://github.com/TandemLLM/TandemEngine) `v0.23.1` using only the
best-quality recipe, **`nemochonk-exl3-h2-mxfp4`**:

| component | Hugging Face repository | revision | size |
|-|-|-|-|
| Base checkpoint (native MXFP4) | `mistralai/NemoChonk-Nano-95B-A7B-Preview` | `734979ee6f2e51b194a223139ce58b00f7a6dde2` | ~63.33 GB |
| Quality overlay (EXL3 H2 trunk, 5-bit head, 48k NVFP4 draft head) | `0xBakeer/TandemLLM-NemoChonk-Nano-95B-A7B-EXL3-H2-MXFP4` | `0669e4e60adbbade4e790cbfab5fbfe64d4f98db` | ~3.27 GB |

The overlay keeps all 28 routed MoE layers in the official checkpoint's untouched MXFP4
format and adds EXL3 4/6-bit trunk projections, a 5-bit output head, and the 48k NVFP4
draft head for sequential MTP speculation. Published measurements on one DGX Spark GB10:

- Mean 4-domain KL vs. the native checkpoint: **0.0182** (best of the three tiers)
- GPU load ~54.0 GB, ~59.2 GB peak at 64k context
- Cold prefill 3,376–3,447 tok/s from 8k to 64k tokens
- Decode 70.8 tok/s solo prose, 78.9 code, up to 180.6 tok/s wall / 226.1 steady across 8 streams
- 4/4 needle recall at 64k, 1,048,576-token (1M) context across 8 lanes with paged KV

Both repositories are public; **no Hugging Face token is needed**.

## Requirements

- NVIDIA DGX Spark (GB10, 128 GB unified memory) or a CUDA GPU with enough memory for
  the ~54 GB load; CUDA 13.0 toolkit (`nvcc`) and `g++`
- ~85 GB free disk (66.6 GB of weights + ~13 GB for the TandemEngine runtime and Python
  environment, plus headroom for caches)
- `curl`, `git`, and [`uv`](https://docs.astral.sh/uv/getting-started/installation/)
  (provides `uvx`)
- Linux; tested on aarch64 DGX Spark

## Quick start

```bash
chmod +x run.sh
./run.sh
```

On first start `run.sh`:

1. Checks `./models/` for the base checkpoint and overlay files.
2. Downloads anything missing with `uvx --from huggingface_hub==2.4.0 hf download`
   into `./models/` (downloads are resumable).
3. If TandemEngine `v0.23.1` is not already installed in `~/TandemLLM`, installs or updates
   its runtime (source + Python venv only, no other models) using the official installer
   with `--runtime-only`.
4. Loads the model and serves it in the foreground on `BIND:PORT`. Press `Ctrl+C` to stop.

Model loading takes a few minutes on first start. Watch the log until the server reports
it is listening or `/health` answers.

## Environment variables

| variable | default | description |
|-|-|-|
| `BIND` | `192.168.1.192` | Address the server binds to (`HOST` in TandemEngine). Must be an IP assigned to this machine, or `0.0.0.0` / `127.0.0.1`. |
| `PORT` | `8000` | Port the OpenAI-compatible API listens on. |
| `SERVED_MODEL` | `nemochonk-nano-95b-a7b` | Model name advertised by `/v1/models` and used in requests. |
| `TANDEM_DIR` | `$HOME/TandemLLM` | Existing TandemEngine `v0.23.1` install directory, or where the runtime is installed if missing. |

Examples:

```bash
# Listen on every interface
BIND=0.0.0.0 ./run.sh

# Local-only on another port
BIND=127.0.0.1 PORT=8080 ./run.sh
```

> **Security:** TandemEngine has no authentication on its OpenAI routes by default.
> Binding to a LAN address exposes the API to anyone who can reach the port; run it only
> on a trusted network (or firewall the port).

## API usage

Once serving, the OpenAI-compatible endpoint is `http://<BIND>:<PORT>/v1`:

```bash
curl -s http://192.168.1.192:8000/v1/models

curl -s http://192.168.1.192:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "nemochonk-nano-95b-a7b",
    "messages": [{"role": "user", "content": "Say hello."}],
    "max_tokens": 128
  }'
```

Point any OpenAI-compatible client at `http://192.168.1.192:8000/v1` (any API key) and
use the served model name, or read it from `/v1/models`.

## Model layout

```text
models/
  nemochonk-nano-95b-a7b-preview/   # base checkpoint (params.json, tekken.json, consolidated shards)
  nemochonk-exl3-h2-overlay/        # exl3_h2_full, lm_head_5b, draft_head_48k, config.json
```

`models/` is ignored by Git. Re-running `run.sh` verifies the required files are present
and skips completed downloads; if a download was interrupted, `hf download` resumes it.

## Serving details

The script starts TandemEngine's `server/app.py` directly with the shipped
`nemochonk-exl3-h2-mxfp4` profile settings:

- `--model <base> --drafter mtp`
- 1M context (`--max-len 1048576`), 8 parallel lanes, paged KV pool on
- vision tower on, default answer limit 32,768 tokens
- memory limits 82 GiB ceiling / 88 GiB peak, 2 GiB cache budget
- runner optimizations (`QSE_RUNNER_PIPE`, `QSE_RUNNER_HOST_BLOCKS`,
  `QSE_RUNNER_BUSY_WORK`, `QSE_RUNNER_GC`), `expandable_segments:True`
- disk cache and suffix store under `~/.qwen38-spark-engine/`
- thinking effort is client-driven: stock TandemEngine `v0.23.1` defaults NemoChonk to
  `high` (16,384-token cap); send `reasoning_effort: "xhigh"` per request (or set
  `settings.reasoningEffort: "xhigh"` on the OpenCode model) to get the uncapped budget.
- reasoning format: `--reasoning-format reasoning_content` returns thinking in
  `reasoning_content` and clean answer text in `content`. A request's own
  `reasoning_format` (`tags`, `reasoning_content`, `both`) always wins.

`run.sh` does not patch the TandemEngine source. It installs the
`mistral-common[image]==1.13.1` dependency if `opencv-python-headless` is missing,
because `v0.23.1`'s lock includes `mistral-common` but not OpenCV (the merged main
branch adds it).

## Troubleshooting

- **`uvx is required`** — install uv, then reopen the shell so `uvx` is on `PATH`.
- **`Cannot assign requested address` / bind failure** — `BIND=192.168.1.192` may not be
  an address on this machine. Run `ip -4 addr` and set `BIND` to a local address or
  `0.0.0.0`.
- **Port already in use** — stop the process using the port or choose another `PORT`.
- **Out of memory at load** — stop other GPU work; the recipe needs ~74 GiB available
  before loading. `TANDEM_SKIP_MEMCHECK=1` skips the installer's own check only.
- **Wrong TandemEngine version in `TANDEM_DIR`** — the recipe requires `v0.23.1`;
  `run.sh` attempts a runtime-only install/update when the runtime is missing or another
  version is present. If that fails due to local source changes, use a clean `TANDEM_DIR`.
- **`ModuleNotFoundError: mistral_common`** — `run.sh` installs
  `mistral-common[image]==1.13.1` automatically into `TANDEM_DIR/venv`; manually:
  `uv pip install --python ~/TandemLLM/venv/bin/python 'mistral-common[image]==1.13.1'`
  (use your `TANDEM_DIR` if you changed it).
- **`<think>` appears in `content`** — the request explicitly asked for
  `reasoning_format: tags`; send `reasoning_format: reasoning_content` (or omit it,
  since `run.sh` sets the server default to `reasoning_content`).

## Third-Party Licenses

- Model weights: Apache-2.0 (see the Hugging Face repositories above).
- TandemEngine: AGPL-3.0-only or a commercial license from the TandemLLM copyright holder.

## License

Released under the **MIT + NO CLAUDE License (`MITNC-1.0`, `LicenseRef-MITNC-1.0`)** — see [`LICENSE`](LICENSE). Permissive MIT-style rights (use, copy, modify, merge, publish, distribute, sublicense, and/or sell, including commercial and research use) are granted to everyone except Excluded Parties as defined in Section 2 of [`LICENSE`](LICENSE).
