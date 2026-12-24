#!/usr/bin/env python3
"""Scan Sources/Vitro UI strings and compare against Resources/zh-Hans.lproj/Localizable.strings.

Used both locally and in GitHub Actions after syncing upstream commits from jhao941/Vitro
so newly added English UI strings are surfaced automatically.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCES_DIR = os.path.join(ROOT, "Sources", "Vitro")
STRINGS_FILE = os.path.join(ROOT, "Resources", "zh-Hans.lproj", "Localizable.strings")

UI_PATTERNS = [
    re.compile(r'\b(?:Text|Button|Toggle|Label|Picker|Menu|Section|LabeledContent|NavigationLink|PropertyRow|InspectorSection|DisclosureHeader|RadioButton|OptionsMenu|CommandMenu|Window|WindowGroup|Settings)\s*\(\s*"((?:[^"\\]|\\.)*)"'),
    re.compile(r'\b(?:Text|Button|Toggle|Label|Picker|Menu|Section|LabeledContent|PropertyRow|InspectorSection|DisclosureHeader|RadioButton|OptionsMenu|CommandMenu)\s*\(\s*(?:title|label|help|header|message|prompt):\s*"((?:[^"\\]|\\.)*)"'),
    re.compile(r'\.(?:help|navigationTitle|accessibilityLabel|accessibilityHint)\s*\(\s*"((?:[^"\\]|\\.)*)"'),
    re.compile(r'\bL\s*\(\s*"((?:[^"\\]|\\.)*)"'),
]

# Non-translatable technical tokens, SF Symbol names, numeric/punctuation literals
IGNORE_EXACT = {
    "--", "26", "27", "HEVC", "H.264", "Vitro", "iOS", "macOS", "watchOS", "iPhone", "iPad", "Mac",
    "Apple Watch", "Cover Flow", "Liquid Glass", "Vitro Effects", "Icon Composer", "10-bit HLG, BT.2020",
    "Apple ProRes 422", "rectangle", "oval", "hexagon", "star", "app", "doc", "calendar", "clock",
    "folder", "gearshape", "textformat", "sun.max", "moon", "photo",
}
SF_SYMBOL_RE = re.compile(r'^[a-z0-9]+(?:\.[a-z0-9]+)+$')


def parse_strings(path: str) -> dict[str, str]:
    entries: dict[str, str] = {}
    with open(path, encoding="utf-8") as f:
        text = f.read()
    # Strip /* ... */ comments
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    for m in re.finditer(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;', text):
        entries[m.group(1)] = m.group(2)
    return entries


def extract_ui_strings() -> dict[str, list[str]]:
    found: dict[str, list[str]] = {}
    for fn in sorted(os.listdir(SOURCES_DIR)):
        if not fn.endswith(".swift") or fn.startswith("CLI"):
            continue
        p = os.path.join(SOURCES_DIR, fn)
        with open(p, encoding="utf-8") as f:
            for idx, line in enumerate(f, 1):
                sline = line.strip()
                if sline.startswith("//"):
                    continue
                for pat in UI_PATTERNS:
                    for m in pat.finditer(line):
                        val = m.group(1)
                        if not val or len(val) <= 1:
                            continue
                        if "\\(" in val:
                            # Interpolated SwiftUI literals are checked separately via format keys
                            continue
                        if val in IGNORE_EXACT or SF_SYMBOL_RE.match(val):
                            continue
                        if val.startswith("http") or val.startswith("com."):
                            continue
                        found.setdefault(val, []).append(f"{fn}:{idx}")
    return found


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--markdown", action="store_true", help="Output a Markdown summary for GitHub Actions")
    parser.add_argument("--strict", action="store_true", help="Exit with code 1 if any untranslated strings exist")
    args = parser.parse_args()

    translated = parse_strings(STRINGS_FILE)
    ui_strings = extract_ui_strings()
    missing = {k: v for k, v in ui_strings.items() if k not in translated}

    if args.markdown:
        print(f"### 中文本地化覆盖检查 (`zh-Hans`)")
        print(f"- 已翻译条目数：{len(translated)}")
        print(f"- 静态界面文案扫描数：{len(ui_strings)}")
        print(f"- 潜在缺失条目数：{len(missing)}")
        if missing:
            print("\n#### 待翻译的新增文案")
            for k, locs in sorted(missing.items()):
                print(f"- `\"{k}\"` ({', '.join(locs[:3])})")
    else:
        print(f"Translated entries : {len(translated)}")
        print(f"Scanned UI strings : {len(ui_strings)}")
        print(f"Missing entries    : {len(missing)}")
        for k, locs in sorted(missing.items()):
            print(f"  MISSING: {k!r}  [{', '.join(locs[:2])}]")

    if args.strict and missing:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
