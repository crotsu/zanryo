#!/bin/sh
# 記録用の断片（record-snippet.sh）を検証する．
#
# 使い方: scripts/test-record-snippet.sh [ステータスラインスクリプトのパス]
#   既定は ~/.claude/statusline-command.sh．元のファイルは読むだけで変更しない．
#   ワークスペース内（build/）にコピーし，断片を足したものと出力を比べる．
#   latest.json は一時ディレクトリに書かせ，実際の書き出し先には触れない．
set -u
cd "$(dirname "$0")/.."

src="${1:-$HOME/.claude/statusline-command.sh}"
[ -r "$src" ] || { echo "読めません: $src" >&2; exit 2; }

mkdir -p build
work=$(mktemp -d "$PWD/build/snippet-test.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT

# 元のスクリプトのコピーと，断片を足したもの
cp "$src" "$work/original.sh"
awk -v snippet="scripts/record-snippet.sh" '
  { print }
  !done && /^input=\$\(cat\)/ {
    while ((getline line < snippet) > 0) print line
    done = 1
  }
  END { if (!done) exit 3 }
' "$src" > "$work/patched.sh" || { echo "「input=\$(cat)」の行が見つかりません: $src" >&2; exit 2; }

# 時刻で出力が変わらないよう，date を固定値を返すものに差し替える
mkdir "$work/bin"
cat > "$work/bin/date" <<'DATE'
#!/bin/sh
case "${1:-}" in
  +%s) echo 1797150000 ;;
  +%H:%M:%S) echo 12:00:00 ;;
  *) exec /bin/date "$@" ;;
esac
DATE
chmod +x "$work/bin/date"

fail=0
ok() { echo "ok   - $1"; }
ng() { echo "FAIL - $1"; fail=1; }

# 引数: 名前，入力JSON，書き出し先ディレクトリ
# 元のスクリプトと断片を足したものの，標準出力・標準エラー・終了コードを比べる
compare() {
  printf '%s' "$2" | PATH="$work/bin:$PATH" ZANRYO_DATA_DIR="$3" sh "$work/original.sh" > "$work/o.out" 2> "$work/o.err"
  o=$?
  printf '%s' "$2" | PATH="$work/bin:$PATH" ZANRYO_DATA_DIR="$3" sh "$work/patched.sh" > "$work/p.out" 2> "$work/p.err"
  p=$?
  if [ "$o" -eq "$p" ] && cmp -s "$work/o.out" "$work/p.out" && cmp -s "$work/o.err" "$work/p.err"; then
    ok "$1: 出力と終了コードが変わらない"
  else
    ng "$1: 出力または終了コードが変わった"
  fi
}

both='{"model":{"display_name":"Fable"},"context_window":{"used_percentage":12},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1797160000},"seven_day":{"used_percentage":41.2,"resets_at":1797600000}}}'
five_only='{"model":{"display_name":"Fable"},"rate_limits":{"five_hour":{"used_percentage":85,"resets_at":1797160000}}}'
none='{"model":{"display_name":"Fable"},"context_window":{"used_percentage":12}}'

# 1. rate_limits がある入力: latest.json が期待どおり書かれる
d="$work/data1"
before=$(/bin/date +%s)
compare "両方の枠がある入力" "$both" "$d"
after=$(/bin/date +%s)
if jq -e --argjson b "$before" --argjson a "$after" '
     (.updated_at | type == "number") and .updated_at >= $b and .updated_at <= $a
     and .rate_limits == {"five_hour":{"used_percentage":23.5,"resets_at":1797160000},
                          "seven_day":{"used_percentage":41.2,"resets_at":1797600000}}
     and (keys == ["rate_limits","updated_at"])' "$d/latest.json" > /dev/null 2>&1; then
  ok "両方の枠がある入力: latest.json が期待どおり"
else
  ng "両方の枠がある入力: latest.json が期待と違う"
fi
if [ "$(ls -A "$d" 2>/dev/null)" = "latest.json" ]; then
  ok "両方の枠がある入力: 一時ファイルが残らない"
else
  ng "両方の枠がある入力: 一時ファイルが残っている"
fi

# 2. 片方の枠だけの入力: 受け取った値をそのまま書く
d="$work/data2"
compare "5時間枠だけの入力" "$five_only" "$d"
if jq -e '.rate_limits == {"five_hour":{"used_percentage":85,"resets_at":1797160000}}' "$d/latest.json" > /dev/null 2>&1; then
  ok "5時間枠だけの入力: latest.json が期待どおり"
else
  ng "5時間枠だけの入力: latest.json が期待と違う"
fi

# 3. rate_limits が無い入力: 書かれない（既存のファイルも変わらない）
d="$work/data3"
compare "rate_limits が無い入力" "$none" "$d"
if [ ! -e "$d" ]; then
  ok "rate_limits が無い入力: 何も書かれない"
else
  ng "rate_limits が無い入力: 何かが書かれた"
fi
d="$work/data1"
sum=$(cksum < "$d/latest.json")
compare "rate_limits が無い入力（既存のファイルあり）" "$none" "$d"
if [ "$(cksum < "$d/latest.json")" = "$sum" ]; then
  ok "rate_limits が無い入力: 既存の latest.json が変わらない"
else
  ng "rate_limits が無い入力: 既存の latest.json が変わった"
fi

# 4. 壊れた入力と空の入力: 書かれない
d="$work/data4"
compare "壊れた入力" '{"rate_limits": {"five_hour"' "$d"
compare "空の入力" '' "$d"
if [ ! -e "$d" ]; then
  ok "壊れた入力と空の入力: 何も書かれない"
else
  ng "壊れた入力と空の入力: 何かが書かれた"
fi

# 5. 書き出し先が使えない場合: 黙って続行する
: > "$work/notdir"
compare "書き出し先が使えない場合" "$both" "$work/notdir/sub"

if [ "$fail" -eq 0 ]; then
  echo "すべて成功"
else
  echo "失敗あり"
fi
exit "$fail"
