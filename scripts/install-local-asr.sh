#!/bin/bash
# 安装 Durn「本地离线 ASR 兜底」：whisper.cpp CLI + ggml 中文/多语模型。
#
# 背景（K-030）：YueliLibrary 的本地 ASR 是 Android 专属 Moonshine Tiny ZH（ORT），
# macOS 侧没有对应运行时，模型也不随仓库分发。因此 Durn 采用**可插拔**方案：
# 优先 macOS 系统 SFSpeechRecognizer（设备端）；系统不可用时，才用本脚本安装的
# whisper.cpp 在本机离线推理。模型不进 Durn.app，不联网上传任何音频。
#
# 用法：在「语音输入」composer 里点「安装本地兜底」会把本脚本的绝对路径复制进剪贴板，
# 粘贴到终端执行即可；也可用环境变量选模型：
#   DURN_LOCAL_ASR_VARIANT=tiny|base|small|medium bash install-local-asr.sh
set -euo pipefail

DEST="$HOME/Library/Application Support/Durn"
BIN_DIR="$DEST/bin"
MODEL_DIR="$DEST/models"
VARIANT="${DURN_LOCAL_ASR_VARIANT:-base}"

case "$VARIANT" in
  tiny)   FILE="ggml-tiny.bin";   SIZE="约 75 MB" ;;
  base)   FILE="ggml-base.bin";   SIZE="约 142 MB" ;;
  small)  FILE="ggml-small.bin";  SIZE="约 466 MB" ;;
  medium) FILE="ggml-medium.bin"; SIZE="约 1.5 GB" ;;
  *) echo "DURN_LOCAL_ASR_VARIANT 只支持 tiny/base/small/medium，当前值：$VARIANT" >&2; exit 2 ;;
esac

echo "== Durn 本地 ASR 兜底安装 =="
echo "目标目录：$DEST"
echo "模型：$FILE（$SIZE）"
echo "提示：中文识别准确率 tiny < base < small < medium，体积与内存开销同步上升。"
mkdir -p "$BIN_DIR" "$MODEL_DIR"

# 1) 真实 CLI：优先复用本机已有的 whisper-cli / whisper-cpp。
CLI="$(command -v whisper-cli || command -v whisper-cpp || true)"
if [[ -z "$CLI" ]]; then
  if ! command -v brew >/dev/null 2>&1; then
    echo "未找到 whisper.cpp CLI，也没有 Homebrew。" >&2
    echo "请手动安装 whisper.cpp 后，把可执行文件放到 $BIN_DIR/whisper-cli" >&2
    exit 1
  fi
  echo "未检测到 whisper.cpp，执行 brew install whisper-cpp …"
  brew install whisper-cpp
  CLI="$(command -v whisper-cli || command -v whisper-cpp || true)"
fi
if [[ -z "$CLI" ]]; then
  echo "brew 安装后仍找不到 whisper-cli，请检查 brew 的 bin 目录。" >&2
  exit 1
fi
ln -sf "$CLI" "$BIN_DIR/whisper-cli"
echo "CLI：$BIN_DIR/whisper-cli → $CLI"

# 2) 真实模型文件：从 whisper.cpp 官方 HuggingFace 仓库下载，校验 HTTP 与非空文件。
MODEL_PATH="$MODEL_DIR/$FILE"
if [[ -s "$MODEL_PATH" ]]; then
  echo "模型已存在：$MODEL_PATH（跳过下载）"
else
  URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$FILE"
  echo "下载模型：$URL"
  if ! curl -fL --retry 2 --max-time 900 -o "$MODEL_PATH.part" "$URL"; then
    rm -f "$MODEL_PATH.part"
    echo "下载失败。可手动下载 $URL 放到 $MODEL_PATH" >&2
    exit 1
  fi
  if [[ ! -s "$MODEL_PATH.part" ]]; then
    rm -f "$MODEL_PATH.part"
    echo "下载文件为空，已清理。" >&2
    exit 1
  fi
  mv "$MODEL_PATH.part" "$MODEL_PATH"
fi

# 3) 安装后自检：CLI 能跑 + 模型可读。不执行识别，不申请权限。
if ! "$BIN_DIR/whisper-cli" --help >/dev/null 2>&1; then
  echo "CLI 自检失败：$BIN_DIR/whisper-cli --help" >&2
  exit 1
fi
echo "== 完成 =="
echo "CLI：$BIN_DIR/whisper-cli"
echo "模型：$MODEL_PATH"
echo "重新打开「启椟 Durn → 语音输入」，composer 会显示「本地离线模型」；"
echo "系统 ASR 恢复可用时会自动优先走系统识别，不消耗本地模型。"
