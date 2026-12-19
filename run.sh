#!/usr/bin/env bash
# Serve NemoChonk-Nano-95B-A7B with TandemEngine v0.23.1 using the best-quality recipe:
#   nemochonk-exl3-h2-mxfp4
# (native MXFP4 base checkpoint + 3.27 GB EXL3 H2 / 5-bit head / 48k draft-head overlay).
#
# Environment:
#   BIND          address to listen on (default: 192.168.1.192)
#   PORT          port to listen on (default: 8000)
#   SERVED_MODEL  model name advertised by the API (default: nemochonk-nano-95b-a7b)
#   TANDEM_DIR    TandemEngine install directory (default: ~/TandemLLM)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

BIND="${BIND:-192.168.1.192}"
PORT="${PORT:-8000}"
SERVED_MODEL="${SERVED_MODEL:-nemochonk-nano-95b-a7b}"
TANDEM_DIR="${TANDEM_DIR:-$HOME/TandemLLM}"
TANDEM_TAG="${TANDEM_TAG:-v0.23.1}"
TANDEM_VERSION="0.23.1"

HF_CLI_VERSION="${HF_CLI_VERSION:-2.4.0}"

MODEL_DIR="$ROOT/models/nemochonk-nano-95b-a7b-preview"
OVERLAY_DIR="$ROOT/models/nemochonk-exl3-h2-overlay"

BASE_REPO="mistralai/NemoChonk-Nano-95B-A7B-Preview"
BASE_REVISION="734979ee6f2e51b194a223139ce58b00f7a6dde2"
BASE_FILES=(
  params.json
  tekken.json
  consolidated.safetensors.index.json
  consolidated-00001-of-00004.safetensors
  consolidated-00002-of-00004.safetensors
  consolidated-00003-of-00004.safetensors
  consolidated-00004-of-00004.safetensors
)

OVERLAY_REPO="0xBakeer/TandemLLM-NemoChonk-Nano-95B-A7B-EXL3-H2-MXFP4"
OVERLAY_REVISION="0669e4e60adbbade4e790cbfab5fbfe64d4f98db"
OVERLAY_FILES=(
  config.json
  exl3_h2_full.safetensors
  lm_head_5b.safetensors
  draft_head_48k.safetensors
)

die() { echo "run.sh: $*" >&2; exit 1; }
say() { echo "[run.sh] $*"; }

missing_files() {
  local dir="$1"; shift
  local f
  for f in "$@"; do
    [ -s "$dir/$f" ] || return 0
  done
  return 1
}

case "$PORT" in
  ''|*[!0-9]*) die "PORT must be an integer, got '$PORT'" ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  die "PORT out of range: $PORT"
fi
[ -n "$BIND" ] || die "BIND must not be empty"

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v uvx >/dev/null 2>&1 || die "uvx is required (install uv: https://docs.astral.sh/uv/getting-started/installation/)"

mkdir -p "$ROOT/models"
HF=(uvx --from "huggingface_hub==${HF_CLI_VERSION}" hf)

# 1 + 2. Check ./models and download only what is missing with uvx + hf.
if missing_files "$MODEL_DIR" "${BASE_FILES[@]}"; then
  say "Base checkpoint missing or incomplete in $MODEL_DIR"
  say "Downloading $BASE_REPO @ ${BASE_REVISION:0:12} (~63.3 GB; resumable)"
  "${HF[@]}" download "$BASE_REPO" "${BASE_FILES[@]}" \
    --revision "$BASE_REVISION" --local-dir "$MODEL_DIR"
fi
missing_files "$MODEL_DIR" "${BASE_FILES[@]}" \
  && die "base checkpoint is still incomplete in $MODEL_DIR after download"
say "Base checkpoint present: $MODEL_DIR"

if missing_files "$OVERLAY_DIR" "${OVERLAY_FILES[@]}"; then
  say "Overlay missing or incomplete in $OVERLAY_DIR"
  say "Downloading $OVERLAY_REPO @ ${OVERLAY_REVISION:0:12} (~3.27 GB; resumable)"
  "${HF[@]}" download "$OVERLAY_REPO" "${OVERLAY_FILES[@]}" \
    --revision "$OVERLAY_REVISION" --local-dir "$OVERLAY_DIR"
fi
missing_files "$OVERLAY_DIR" "${OVERLAY_FILES[@]}" \
  && die "overlay is still incomplete in $OVERLAY_DIR after download"
say "Overlay present: $OVERLAY_DIR"

# Ensure the TandemEngine v0.23.1 runtime exists (source + Python venv, no weights/config).
PY="$TANDEM_DIR/venv/bin/python"
SRC="$TANDEM_DIR/src"
installed_version() { cat "$SRC/VERSION" 2>/dev/null || echo unknown; }
if [ ! -x "$PY" ] || [ ! -f "$SRC/server/app.py" ] || [ "$(installed_version)" != "$TANDEM_VERSION" ]; then
  say "TandemEngine runtime missing or not $TANDEM_VERSION in $TANDEM_DIR; installing $TANDEM_TAG (runtime only)"
  INSTALLER="$(mktemp)"
  trap 'rm -f "$INSTALLER"' EXIT
  curl -fsSL "https://raw.githubusercontent.com/TandemLLM/TandemEngine/${TANDEM_TAG}/install.sh" -o "$INSTALLER"
  bash "$INSTALLER" --runtime-only --dir "$TANDEM_DIR" --ref "$TANDEM_TAG" --yes
  rm -f "$INSTALLER"
  trap - EXIT
fi
[ -x "$PY" ] || die "TandemEngine Python not found at $PY after install"
[ -f "$SRC/server/app.py" ] || die "TandemEngine source not found at $SRC after install"

INSTALLED_VERSION="$(installed_version)"
[ "$INSTALLED_VERSION" = "$TANDEM_VERSION" ] \
  || die "TandemEngine at $SRC is version $INSTALLED_VERSION; this recipe needs $TANDEM_VERSION. Set TANDEM_DIR to a $TANDEM_VERSION install or remove that directory."

# v0.23.1 pins mistral-common but omits opencv-python-headless (the merged main branch adds
# it); ensure mistral-common[image] so the NemoChonk tokenizer and Pixtral vision work.
if ! "$PY" -c 'import mistral_common, cv2' >/dev/null 2>&1; then
  command -v uv >/dev/null 2>&1 || die "uv is required to install mistral-common[image]"
  say "Installing missing NemoChonk dependency mistral-common[image]==1.13.1"
  uv pip install --python "$PY" 'mistral-common[image]==1.13.1'
fi

# 3 + 4. Serve the nemochonk-exl3-h2-mxfp4 recipe.
export PYTHONPATH="$SRC${PYTHONPATH:+:$PYTHONPATH}"
export QSE_OPS_DIR="$SRC/ops"
export PYTORCH_CUDA_ALLOC_CONF="${PYTORCH_CUDA_ALLOC_CONF:-expandable_segments:True}"

# Quality overlay (EXL3 H2 trunk + 5-bit lm_head + 48k NVFP4 draft head).
export QWEN38_NEMOCHONK_EXL3="$OVERLAY_DIR/exl3_h2_full.safetensors"
export QWEN38_NEMOCHONK_LM_HEAD="$OVERLAY_DIR/lm_head_5b.safetensors"
export QWEN38_NEMOCHONK_DRAFT_HEAD="$OVERLAY_DIR/draft_head_48k.safetensors"

# State/cache directories and shipped NemoChonk profile knobs.
export QWEN38_SUFFIX_STORE="${QWEN38_SUFFIX_STORE:-$HOME/.qwen38-spark-engine/suffix-nemochonk}"
export QSE_DISK_CACHE="${QSE_DISK_CACHE:-$HOME/.qwen38-spark-engine/cache/disk-nemochonk-exl3-h2-mxfp4}"
export QSE_PARALLEL="${QSE_PARALLEL:-8}"
export QSE_KV_POOL="${QSE_KV_POOL:-on}"
export QSE_PARALLEL_FLOOR_GB="${QSE_PARALLEL_FLOOR_GB:-15}"
export QSE_SIDE_GRAPHS="${QSE_SIDE_GRAPHS:-off}"
export QSE_SIDE_SLOT_CONST_GB="${QSE_SIDE_SLOT_CONST_GB:-1.5}"
export QSE_RUNNER_PIPE=1
export QSE_RUNNER_HOST_BLOCKS=1
export QSE_RUNNER_BUSY_WORK=1
export QSE_RUNNER_GC=1
export QSE_RUNNER_GC_FULL_ROUNDS=200
export QSE_HEALTH_TTL_MS=1000

say "Serving $SERVED_MODEL at http://$BIND:$PORT/v1"
say "Model:   $MODEL_DIR"
say "Overlay: $OVERLAY_DIR"
say "Engine:  TandemEngine $INSTALLED_VERSION ($SRC)"

cd "$SRC"
exec "$PY" -u server/app.py \
  --host "$BIND" --port "$PORT" \
  --served-model "$SERVED_MODEL" \
  --model "$MODEL_DIR" --drafter mtp \
  --max-len 1048576 \
  --parallel "$QSE_PARALLEL" --kv-pool "$QSE_KV_POOL" \
  --vision on \
  --default-max-tokens 32768 \
  --reasoning-format reasoning_content \
  --cache-budget-gb 2 \
  --mem-ceiling-gib 82 --mem-peak-gib 88 \
  --request-timeout 900 --max-queue 8 --queue-timeout 120 \
  --disk-cache "$QSE_DISK_CACHE" \
  --conductor raw --conductor-config off \
  --usage-ledger off --backends off \
  --verbose
