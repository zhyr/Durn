#!/bin/bash
# K-034 回归：截图 / 标注 / OCR / 三通道翻译 / 录屏参数 / LLM 配置 / 菜单入口都必须真实。
# 两页窗口截图不能是白图；API Key 绝不能出现在诊断输出；验证脚本自身不能「报错但 PASS」。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

if [[ "${DURN_SKIP_PANEL_PROBE:-0}" == "1" ]]; then
  echo "SKIP: DURN_SKIP_PANEL_PROBE=1（无窗口服务器环境显式跳过）"
  exit 0
fi

SHOT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/durn-capture-shot.XXXXXX")"
# EXIT trap 必须把真实退出码带出去：`|| true` 只用于清理，绝不能覆盖 exit code。
trap 'code=$?; rm -f "$SHOT_DIR/capture.png" "$SHOT_DIR/translate.png"; rmdir "$SHOT_DIR" 2>/dev/null || true; exit "$code"' EXIT
CAPTURE_SHOT="$SHOT_DIR/capture.png"
TRANSLATE_SHOT="$SHOT_DIR/translate.png"

# 240s 硬超时：系统 screencapture 收尾曾被管道读挂住 8~17 分钟（K-035 记录）。
# alarm 跨越 exec 保留，超时直接失败并如实报错，绝不让门禁无限期挂着。
if ! OUTPUT="$(DURN_PROJECT_ROOT="$ROOT_DIR" \
  DURN_DIAG_CAPTURE_SCREENSHOT="$CAPTURE_SHOT" \
  DURN_DIAG_CAPTURE_TRANSLATE_SCREENSHOT="$TRANSLATE_SHOT" \
  perl -e 'alarm 240; exec @ARGV' "$BIN" --diagnose-capture 2>/dev/null)"; then
  printf '%s\n' "$OUTPUT"
  echo "FAIL: 截图 / 翻译 / 录屏自检未通过（窗口 / OCR / 标注 / 三通道 / 配置 / 菜单 / 截图其一失效）" >&2
  exit 1
fi
printf '%s\n' "$OUTPUT"

check() {
  local pattern="$1" message="$2"
  if ! printf '%s\n' "$OUTPUT" | grep -Eq "$pattern"; then
    echo "FAIL: $message" >&2
    exit 1
  fi
}

check '"healthy"[[:space:]]*:[[:space:]]*true' "截图 / 翻译 / 录屏整体自检未通过"
check '"windowMapped"[[:space:]]*:[[:space:]]*true' "窗口没有真正映射到屏幕"
check '"captureScreenshotUsable"[[:space:]]*:[[:space:]]*true' "截图页截图是全透明白图"
check '"translateScreenshotUsable"[[:space:]]*:[[:space:]]*true' "翻译页截图是全透明白图"
check '"savedPNGExists"[[:space:]]*:[[:space:]]*true' "截图没有真实写入 PNG"
check '"ocrRecognized"[[:space:]]*:[[:space:]]*true' "Vision OCR 没有识别出真实绘制的文字"
check '"annotatedPNGExists"[[:space:]]*:[[:space:]]*true' "标注没有导出真实 PNG"
check '"annotatedPixelsChanged"[[:space:]]*:[[:space:]]*true' "标注只改了界面文字，没有烧进像素"
check '"annotationCount"[[:space:]]*:[[:space:]]*3' "三条标注没有全部进入真实状态"
check '"undoRedoOK"[[:space:]]*:[[:space:]]*true' "标注撤销 / 重做没有真正生效"
check '"pixelRectConversion"[[:space:]]*:[[:space:]]*"200,0,400,200"' "AppKit 到图像像素坐标换算不对"
check '"recordingArgsValid"[[:space:]]*:[[:space:]]*true' "系统 screencapture 参数不对"
RECORDING_NOTE=""
if printf '%s\n' "$OUTPUT" | grep -Eq '"canRecord"[[:space:]]*:[[:space:]]*true'; then
  if printf '%s\n' "$OUTPUT" | grep -Eq '"recordingEnvironmentBlocked"[[:space:]]*:[[:space:]]*true'; then
    # K-039：显示器休眠 / 无 GUI 录制会话时，系统 screencapture -v 会停在
    # CFRunLoop → mach_msg，连 -V2 限时录制都不产出 MOV。此时只允许「诚实降级」：
    # 独立系统对照必须也失败，且录屏绝不能被写成已验收 / 已落盘。
    check '"recordingVerified"[[:space:]]*:[[:space:]]*false' \
      "环境阻塞时把录屏写成了已验收（假通过）"
    check '"recordingLiveOK"[[:space:]]*:[[:space:]]*false' \
      "环境阻塞时伪造了录屏成功"
    check '"recordingFinalSaved"[[:space:]]*:[[:space:]]*false' \
      "环境阻塞时声称最终路径已落盘"
    check '"recordingControlProbeOK"[[:space:]]*:[[:space:]]*false' \
      "缺少「系统自己也录不出 MOV」的独立对照证据"
    check '"recordingLiveStatus"[[:space:]]*:[[:space:]]*"environment-recorder-unavailable"' \
      "没有如实标注录屏为环境不可用"
    check '"recordingEnvironmentReason"[[:space:]]*:[[:space:]]*"[^"]+' \
      "缺少环境阻塞的书面原因与实机验收说明"
    check '"recordingLiveDiagnostic"[[:space:]]*:[[:space:]]*"[^"]+(强制终止|进程已退出)' \
      "缺少录屏会话的真实收尾事实"
    RECORDING_NOTE="；系统录屏因环境不可用未验收（recordingVerified=false，非通过）"
    echo "WARN: 当前 macOS 录屏会话不可用（独立对照 screencapture -v -V2 同样未产出 MOV）；录屏链路未记为通过，需唤醒屏幕后在装机环境实机验收。"
  else
    check '"recordingLiveOK"[[:space:]]*:[[:space:]]*true' "系统报告可录屏，但录屏链路没有产出任何 MOV 字节"
    check '"recordingVerified"[[:space:]]*:[[:space:]]*true' "录屏产出 MOV 却没有标记为已验收"
    # 沙箱 / TCC 可能拦住「系统临时 MOV → 最终路径」的移动。此时报告必须同时给出
    # 真实 stderr 与系统临时 MOV 字节数，不能悄悄把失败算成成功。
    if printf '%s\n' "$OUTPUT" | grep -Eq '"recordingFinalSaved"[[:space:]]*:[[:space:]]*false'; then
      check '"recordingLiveStatus"[[:space:]]*:[[:space:]]*"sandbox-blocked-final-move"' \
        "最终路径未落盘，但报告没有标成环境拦截"
      check '"recordingLiveDiagnostic"[[:space:]]*:[[:space:]]*"[^"]+Failed to save to final location' \
        "缺少 screencapture 的真实错误输出"
      check '"recordingSystemTempBytes"[[:space:]]*:[[:space:]]*[1-9]' \
        "缺少系统临时目录里真实录出的 MOV 字节数证据"
      echo "WARN: 本机沙箱阻止 screencapture 把 MOV 移到最终路径；系统已真实录出视频，需在非沙箱装机环境验收落盘。"
    fi
  fi
fi
check '"appleHonest"[[:space:]]*:[[:space:]]*true' "系统翻译通道伪造了成功状态"
check '"llmHonest"[[:space:]]*:[[:space:]]*true' "LLM API 通道伪造了成功状态"
check '"foundationHonest"[[:space:]]*:[[:space:]]*true' "Apple 端侧模型通道伪造了成功状态"
check '"llmConfigSaved"[[:space:]]*:[[:space:]]*true' "LLM 配置没有真写盘"
check '"llmConfigLoaded"[[:space:]]*:[[:space:]]*true' "LLM 配置没有真读回"
check '"llmFileMode"[[:space:]]*:[[:space:]]*"600"' "LLM 配置文件不是 0600"
check '"llmKeyNotInReport"[[:space:]]*:[[:space:]]*true' "API Key 泄漏进诊断报告"
check '"menuCount"[[:space:]]*:[[:space:]]*3' "截图 / 截图翻译 / 录屏三个独立菜单入口缺失"
check '"menuActionIsReal"[[:space:]]*:[[:space:]]*true' "菜单入口没有指向真实窗口动作"
check '"commitNotificationText"[[:space:]]*:[[:space:]]*"截图翻译诊断' "上屏通知没有发出真实文本"

# 三通道结果必须真实出现在报告里，且通道顺序固定。
check '"channels"[[:space:]]*:[[:space:]]*\[' "没有跑三通道"
check '"apple"' "缺少系统翻译通道结果"
check '"llm"' "缺少 LLM API 通道结果"
check '"foundation"' "缺少 Apple 端侧模型通道结果"

for title in "全屏截图" "区域截图…" "申请权限…" "开始录屏" "区域录屏…" "停止录屏" "取消录屏" \
             "保存标注 PNG" "撤销" "重做" "矩形" "椭圆" "直线" "箭头" "文字" "高亮" "画笔" "编号" "打码" \
             "识别图中文字" "三通道翻译" "保存配置" "复制译文" "上屏译文" \
             "保存截图为…" "保存录屏为…" "在 Finder 显示" "选择保存目录…"; do
  check "\"$title\"" "缺少真实动作按钮：$title"
done

# 密钥明文绝不能出现在整个诊断输出里（不只检查报告字段）。
if printf '%s\n' "$OUTPUT" | grep -Fq 'k034-diag-secret-9F2C'; then
  echo "FAIL: API Key 明文出现在诊断输出" >&2
  exit 1
fi

CAPTURE_BYTES="$(stat -f%z "$CAPTURE_SHOT" 2>/dev/null || echo 0)"
TRANSLATE_BYTES="$(stat -f%z "$TRANSLATE_SHOT" 2>/dev/null || echo 0)"
if [[ ! -s "$CAPTURE_SHOT" ]] || (( CAPTURE_BYTES < 2048 )); then
  echo "FAIL: 截图页截图未写出真实可见内容（bytes=$CAPTURE_BYTES）" >&2
  exit 1
fi
if [[ ! -s "$TRANSLATE_SHOT" ]] || (( TRANSLATE_BYTES < 2048 )); then
  echo "FAIL: 翻译页截图未写出真实可见内容（bytes=$TRANSLATE_BYTES）" >&2
  exit 1
fi

echo "PASS: 截图 / 标注烧像素 / Vision OCR / 三通道真实状态 / 录屏参数 / LLM 0600 / 菜单去重 / 两页截图均真实 (截图页 ${CAPTURE_BYTES}B, 翻译页 ${TRANSLATE_BYTES}B)${RECORDING_NOTE}"
