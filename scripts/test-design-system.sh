#!/bin/bash
# 设计系统门禁：产品基准色 / 语义 token 单一真源 / 双主题 WCAG 对比度
# / 三态文案 / 图标纪律 / 菜单三态真实存在。
#
# 对比度由独立 Python WCAG 实现复算 Swift 源码里的 Palette + Theme + contrastPairs：
# 不另立色值真源，同时交叉验证 DS.contrastRatio 的实现是否有误。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DS_FILE="$ROOT_DIR/Sources/DurnInputService/DurnDesignSystem.swift"
UI_FILE="$ROOT_DIR/Sources/DurnInputService/DurnSettingsWindowController.swift"
SETTINGS_FILE="$ROOT_DIR/Sources/DurnProtocol/DurnSettings.swift"
BIN="$ROOT_DIR/.build/manual/bin/durn-imk"

[[ -f "$DS_FILE" ]] || { echo "FAIL: 缺少 $DS_FILE" >&2; exit 1; }
[[ -x "$BIN" ]] || { echo "FAIL: 缺少 $BIN，请先运行 scripts/build-dev.sh" >&2; exit 1; }

python3 - "$DS_FILE" "$UI_FILE" "$SETTINGS_FILE" "$ROOT_DIR" <<'PY'
import re, sys, pathlib
ds_path, ui_path, settings_path, root = sys.argv[1:5]
root = pathlib.Path(root)
ds = pathlib.Path(ds_path).read_text()
ui = pathlib.Path(ui_path).read_text()
settings = pathlib.Path(settings_path).read_text()
errors = []
def check(cond, msg):
    if not cond: errors.append(msg)

# 1) 产品规范基准色：一个都不能被改走
spec = {
    'brand': '165DFF', 'teal': '0ABAB5', 'tealLight': '81D8D0', 'neutral': 'F3F3F3',
    'ink': '10141C', 'inkElevated': '1A1F2B', 'white': 'FFFFFF', 'paper': 'F7F8FA',
}
palette = dict(re.findall(r'public static let (\w+) = color\(0x([0-9A-Fa-f]{6})\)', ds))
for key, value in spec.items():
    check(palette.get(key, '').upper() == value,
          f'基准色 {key} 应为 #{value}，实为 #{palette.get(key, "缺失")}')

# 2) 语义 token 单一真源：DS.Palette 不得出现在 DS 文件之外
leaks = []
for path in root.glob('Sources/**/*.swift'):
    if path.name == 'DurnDesignSystem.swift':
        continue
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if 'DS.Palette.' in line:
            leaks.append(f'{path.relative_to(root)}:{number}')
check(not leaks, 'DS.Palette 外泄: ' + ', '.join(leaks[:5]))
check('public enum ExportInk' in ds, '缺少导出墨色语义组 DS.ExportInk')

# 3) 双主题 token 映射直接从 Swift 源码解析，不另立色值真源
def theme(name):
    match = re.search(r'public static let ' + name + r' = Theme\((.*?)\n    \)', ds, re.S)
    check(match is not None, f'找不到 {name} 定义')
    return dict(re.findall(r'(\w+): Palette\.(\w+),?\s*', match.group(1))) if match else {}

light, dark = theme('lightTheme'), theme('darkTheme')
check(light.get('window') != dark.get('window'), '明暗主题窗口底色相同')
check(light.get('teal') != dark.get('teal'), '明暗主题青色图形色没有区分')

# 4) 独立 WCAG 2.1 复算所有 contrastPairs（双主题）
pairs = re.findall(r'\("([^"]+)",\s*(\w+),\s*(\w+),\s*([\d.]+)\)', ds)
check(len(pairs) >= 27, f'contrastPairs 只有 {len(pairs)} 对，低于 27 对全矩阵')
def luminance(hex_value):
    channels = [int(hex_value[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    channels = [c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
    return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
def contrast(a, b):
    x, y = luminance(a), luminance(b)
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
def color_of(tokens, token):
    return palette.get(tokens.get(token, ''))
minimum = {}
for label, tokens in [('light', light), ('dark', dark)]:
    for name, fg, bg, required in pairs:
        a, b = color_of(tokens, fg), color_of(tokens, bg)
        if not a or not b:
            errors.append(f'{label}/{name}: 无法解析 {fg} 或 {bg} 的色值')
            continue
        ratio = contrast(a, b)
        minimum[label] = min(minimum.get(label, 99), ratio)
        check(ratio >= float(required), f'{label}/{name}: {ratio:.2f}:1 < {required}:1')

# 5) 面向用户文案：不倾倒 hex、不带「模式」冗余、不写多头目标长提示
check('配色模式' not in ui, '设置项 label 仍带冗余「模式」')
hex_dump = [line.strip() for line in ui.splitlines()
            if 'page.paragraph(' in line and re.search(r'#[0-9A-Fa-f]{6}', line)]
check(not hex_dump, '设置页仍在向用户倾倒 hex 色值: ' + '; '.join(hex_dump[:2]))
check('浅色 / 深色 / 跟随系统三态即时生效' not in ui, '外观提示仍是多头目标长文案')
for word in ['跟随系统', '浅色', '深色']:
    check(f'"{word}"' in settings, f'三态文案缺少 {word}')

# 6) 图标纪律：UI 不得用 emoji 当结构图标（CLI 纯文本输出不受此限）
emoji = re.compile('[\U0001F300-\U0001FAFF\u26A0\u26A1]')
hits = []
for path in root.glob('Sources/**/*.swift'):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if '"' in line and emoji.search(line):
            hits.append(f'{path.relative_to(root)}:{number}')
check(not hits, 'UI 仍有 emoji 结构图标: ' + ', '.join(hits[:5]))

# 7) 单测必须遍历全矩阵，不能写死几条
tests = (root / 'tests/Unit/DesignSystemTests.swift').read_text()
check('for pair in theme.contrastPairs' in tests, '单测没有遍历 theme.contrastPairs')

if errors:
    print(f'FAIL: 设计系统门禁发现 {len(errors)} 个问题')
    for error in errors:
        print('  -', error)
    sys.exit(1)
print('OK: 基准色 8/8；Palette 外泄 0；contrastPairs %d 对；light min %.2f:1 / dark min %.2f:1；文案与图标纪律通过'
      % (len(pairs), minimum['light'], minimum['dark']))
PY

# 三态必须真的出现在偏好设置里（菜单不再重复暴露这些配置）。
# 诊断命令在未要求截图时 healthy 为 false 并返回非零；这里只读取界面文案。
SETTINGS_JSON="$(perl -e 'alarm 60; exec @ARGV' "$BIN" --diagnose-settings 2>/dev/null || true)"
for label in 跟随系统 浅色 深色; do
    printf '%s' "$SETTINGS_JSON" | grep -Fq "\"$label\"" \
        || { echo "FAIL: 偏好设置缺少外观三态「$label」" >&2; exit 1; }
done

echo "PASS: 设计系统色板 / 双主题对比度 / 三态菜单 / 文案与图标纪律门禁"
