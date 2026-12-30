#!/usr/bin/env python3
"""Host-side checks for the bundled Japanese H5GG HTML/JS UI assets."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
H5GG = ROOT / "third_party" / "H5GG"
failures = []
try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass


def check(name, condition, detail=""):
    if condition:
        print(f"PASS {name}")
    else:
        print(f"FAIL {name}" + (f": {detail}" if detail else ""))
        failures.append(name)


def read(rel):
    path = H5GG / rel
    if not path.is_file():
        check(f"{rel} exists", False, "missing")
        return ""
    return path.read_text(encoding="utf-8")


index_ja = read("Index-ja.html")
doc_ja = read("h5gg-js-doc-ja.js")
initial = read("initial.js")

# --- Index-ja.html structure / jQuery stub compatibility ---
check("Index-ja.html exists and is nonempty", len(index_ja) > 20000)
check("Index-ja.html keeps jQuery stub marker exactly once",
      index_ja.count("var h5gg_jquery_stub;") == 1,
      str(index_ja.count("var h5gg_jquery_stub;")))
check("Index-ja.html keeps head close tag", index_ja.count("</head>") == 1)
check("Index-ja.html keeps jQuery fallback URL",
      "https://apps.bdimg.com/libs/jquery/2.1.4/jquery.min.js" in index_ja)
check("Index-ja.html has balanced script tags",
      len(re.findall(r"<script\b", index_ja)) ==
      index_ja.count("</script>") + index_ja.count("<\\/script>"),
      f"{len(re.findall(r'<script\b', index_ja))} vs "
      f"{index_ja.count('</script>') + index_ja.count('<\\\\/script>')}")
check("Index-ja.html has balanced html/body tags",
      index_ja.lstrip().lower().startswith("<html>") and
      "</html>" in index_ja.lower() and
      index_ja.count("<body") == 1 and index_ja.count("</body>") == 1)

required_ui = [
    "検索", "近傍検索", "クリア", "一括変更", "更新", "スクリプト",
    "Tweak作成", "検索結果数", "キャンセル", "対象プロセスを選択",
    "実行中...", "ローカル", "ネットワーク", "符号あり", "符号なし",
    "メモリ開始", "メモリ終了", "数値検索", "近傍範囲", "許容誤差",
    "別の場所を選択", "参照", "読み込み", "JS を読み込む",
    "HTML を読み込む", "URL が無効です", "対象プロセスが終了しました",
]
for text in required_ui:
    check(f"Index-ja.html UI text: {text}", text in index_ja)

required_js = [
    "var h5gg_jquery_stub;", "h5gg.getProcList()", "h5gg.getResults(",
    "h5gg.getResultsCount()", "h5gg.searchNumber(", "h5gg.searchNearby(",
    "h5gg.setTargetProc(", "h5gg.setValue(", "h5gg.getValue(",
    "h5gg.clearResults()", "h5gg.setFloatTolerance(",
    "setLayoutAction(", "setWindowRect(", "function h5ggType(",
    "function onClickSearchNumber()", "function onClickEditAll()",
    "function onClickMakeTweak()", "function refreshProcList(procs)",
]
for token in required_js:
    check(f"Index-ja.html JS contract: {token}", token in index_ja)

leftover_ui = [
    "jquery load failed", "Target process terminated", "The modification failed",
    "Cannot Select Target", "invliad URL", "JS Run Complete", "Load Error!",
    "Results Count:", "Success to modify count", "Make your custom dylib",
    "Step 1: Select a picture", "Step 2: Select a html",
    "Searching App's Documents", "Browser on File App",
    "选择其他位置", "浏览", "加载", "测试脚本", "没有可修改的数据",
    "没有可继续搜索的数据", "CrossProc", "MemStart:", "MemEnd:",
]
for text in leftover_ui:
    check(f"Index-ja.html no leftover: {text}", text not in index_ja)

# Visible English button labels (tags with exact English text).
visible_english = re.findall(
    r">\s*(Search|NearbySearch|Clear|EditAll|Refresh|Scripts|MakeTweak|"
    r"Cancel|Running\.\.\.|Select Target|Signed|UnSigned|Load JS|Load HTML|"
    r"Local[^<]*|Network)\s*<",
    index_ja,
)
check("Index-ja.html no untranslated visible English labels",
      not visible_english, str(visible_english[:5]))
check("Index-ja.html no old English placeholder values",
      'placeholder="Number"' not in index_ja and
      'placeholder="URL start with http/https"' not in index_ja)

# --- Japanese JS API doc ---
check("h5gg-js-doc-ja.js exists and is nonempty", len(doc_ja) > 1000)
required_doc_apis = [
    "h5gg.require(", "h5gg.setFloatTolerance(", "h5gg.searchNumber(",
    "h5gg.searchNearby(", "h5gg.getValue(", "h5gg.setValue(",
    "h5gg.editAll(", "h5gg.getResultsCount()", "h5gg.getResults(",
    "h5gg.clearResults()", "h5gg.getRangesList(", "h5gg.loadPlugin(",
    "h5gg.setTargetProc(", "h5gg.getProcList(", "setButtonImage(",
    "setButtonAction(", "setWindowRect(", "setWindowDrag(",
    "setWindowTouch(", "setWindowVisible(", "setLayoutAction(",
]
for token in required_doc_apis:
    check(f"h5gg-js-doc-ja.js API: {token}", token in doc_ja)
for text in ["浮動小数点", "近傍", "対象プロセス", "注意", "メモリ"]:
    check(f"h5gg-js-doc-ja.js Japanese text: {text}", text in doc_ja)
check("h5gg-js-doc-ja.js not English header",
      "H5GG JavaScript Engine Document" not in doc_ja)
check("h5gg-js-doc-ja.js not Chinese doc", "JavaScript 引擎" not in doc_ja)

# --- JS error handler localization ---
check("initial.js has Japanese locale branch", "isJa" in initial and
      "JS エラー" in initial)
check("initial.js keeps Chinese and English branches",
      "JS错误" in initial and "JSError in:" in initial)

# --- Server / project wiring ---
server = (ROOT / "engine" / "mcp_server.m").read_text(encoding="utf-8")
check("mcp_server defaults overlay index to Index-ja.html",
      'NSString *resourceName = @"Index-ja.html";' in server)
check("mcp_server supports lang=en/zh fallback",
      'caseInsensitiveCompare:@"en"' in server and
      'caseInsensitiveCompare:@"zh"' in server)
check("mcp_server overlay calls language-aware index builder",
      "KREMCPOverlayIndexHTML(language)" in server)
generator = (ROOT / "_tools" / "gen_xcodeproj.py").read_text(encoding="utf-8")
check("generator bundles Index-ja.html",
      '"Index-ja.html"' in generator)
check("generator bundles h5gg-js-doc-ja.js",
      '"h5gg-js-doc-ja.js"' in generator)
workflow = (ROOT / ".github" / "workflows" / "build.yml").read_text(encoding="utf-8")
check("CI verifies Index-ja.html in app bundle",
      'test -f "$APP/Index-ja.html"' in workflow)
check("CI verifies h5gg-js-doc-ja.js in app bundle",
      'test -f "$APP/h5gg-js-doc-ja.js"' in workflow)
check("CI runs h5gg_ja_test.py",
      "python3 _tools/h5gg_ja_test.py" in workflow)

print(f"h5gg_ja_test: {len(failures)} failure(s)")
sys.exit(1 if failures else 0)
