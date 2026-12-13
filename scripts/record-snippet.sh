# --- zanryo: 利用枠の残量を記録する（ここから） ---
# ~/.claude/statusline-command.sh の「input=$(cat)」の行の直後に貼り付ける．
# rate_limits が入力にあるときだけ latest.json を書く．
# サブシェルの中で行い，出力を捨てるので，失敗しても表示と終了コードには影響しない．
(
  dir="${ZANRYO_DATA_DIR:-$HOME/Library/Application Support/zanryo}"
  record=$(printf '%s' "$input" | jq -c 'select(.rate_limits | type == "object") | {updated_at: (now | floor), rate_limits: .rate_limits}') || exit 0
  [ -n "$record" ] || exit 0
  mkdir -p "$dir" || exit 0
  tmp=$(mktemp "$dir/latest.json.XXXXXX") || exit 0
  if printf '%s\n' "$record" > "$tmp"; then
    mv -f "$tmp" "$dir/latest.json"
  else
    rm -f "$tmp"
  fi
) >/dev/null 2>&1
# --- zanryo: 利用枠の残量を記録する（ここまで） ---
