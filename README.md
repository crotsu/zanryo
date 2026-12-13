# zanryo

Claude Codeの利用枠（5時間枠と週枠）の残量を，macOSのデスクトップに常時表示する小さなウィンドウで示すアプリ．

```
5h 76% 週 59%
```

クリックすると，リセットまでの時間，週の消費ペース，最終更新時刻が出る．仕様は [docs/SPEC.md](docs/SPEC.md) にある．

## しくみ

Claude Codeは，ステータスライン用コマンドの標準入力に `rate_limits`（使用率とリセット時刻）を渡す．ステータスラインスクリプトに数行を足してこの値を `latest.json` に書き出し，アプリがそのファイルを監視して表示する．ネットワーク通信と認証情報の読み取りは行わない．

## 動作環境

- macOS 14 以降（macOS 27.2，Apple Silicon で開発）
- Swift 6 系（Command Line Tools または Xcode）
- jq（記録用の断片が使う．macOS 27 では `/usr/bin/jq` にある）
- Claude Code．Pro／Max などの契約で，ステータスラインに `rate_limits` が渡されること

外部ライブラリは使っていない．

## ビルド

```sh
scripts/build-app.sh
```

`build/zanryo.app` ができる（リリースビルド，Info.plist，ad-hoc署名）．

## 導入手順

1. リポジトリを取得し，`scripts/build-app.sh` を実行する．
2. できた `build/zanryo.app` を `~/Applications` に置いて起動する．画面の右上（メニューバーのすぐ下）に `5h -- 週 --` と書かれた小さなウィンドウが出る．
3. `~/.claude/statusline-command.sh` のバックアップを取り，`input=$(cat)` の行の直後に [scripts/record-snippet.sh](scripts/record-snippet.sh) の中身を貼り付ける．
4. Claude Codeで1回やり取りすると，表示が始まる．
5. ログイン時に起動したい場合は，ウィンドウをクリックして「ログイン時に起動」を選ぶ．

手順3の断片は，入力のJSONを `$input` という変数に読み込んでいるスクリプトを前提にしている．変数名が違う場合は合わせる．

## 表示

- ウィンドウ: 残量を `5h 76% 週 59%` の形で出す．残量20%以下は赤，50%以下は黄．常に手前にあり，すべての操作スペースに出る．
- ドラッグで移動でき，位置は次回の起動でも保たれる．保存した位置が画面の外になる場合は，右上の初期位置に戻る．
- クリック（または右クリック）で詳細と「ログイン時に起動」「終了」が出る．
- 値をまだ受け取っていない枠は `--`，リセット時刻を過ぎた枠は 100% と出す．
- 週の消費ペース: 残量 ÷ 残り日数（1日あたり使える量）が 12%以上なら ○，6〜12%なら △，6%未満なら ×．

## テスト

```sh
scripts/test.sh                  # Core の単体テスト
scripts/test-record-snippet.sh   # 記録用の断片の検証
```

- `scripts/test.sh` は `swift test` を呼ぶ．Command Line Tools だけの環境では，素の `swift test` がテスト用マクロのプラグインを見つけられないため，その場所を引数で渡している．
- `scripts/test-record-snippet.sh` は，ステータスラインスクリプト（既定は `~/.claude/statusline-command.sh`，引数で変更可）を `build/` の下にコピーし，断片を足したものと元のものとで出力と終了コードが変わらないこと，`latest.json` が期待どおり書かれることを確かめる．元のファイルと実際の書き出し先には触れない．

アプリを実際のデータと切り離して試すには，環境変数 `ZANRYO_DATA_DIR` で `latest.json` の置き場所を切り替える．

```sh
mkdir -p /tmp/zanryo-data
ZANRYO_DATA_DIR=/tmp/zanryo-data build/zanryo.app/Contents/MacOS/zanryo &
now=$(date +%s)
echo "{\"updated_at\": $now, \"rate_limits\": {\"five_hour\": {\"used_percentage\": 24, \"resets_at\": $((now + 6000))}}}" > /tmp/zanryo-data/tmp.json
mv /tmp/zanryo-data/tmp.json /tmp/zanryo-data/latest.json
```

ウィンドウの位置は UserDefaults（`com.github.crotsu.zanryo`）に保存される．導入済みのものと設定を分けて試すには，環境変数 `ZANRYO_DEFAULTS_SUITE` に別の名前（例: `com.github.crotsu.zanryo.dev`）を指定する．

## 構成

| 場所 | 内容 |
|---|---|
| `Sources/Core` | JSONの読み取り，値の採用規則，残量とペースの計算，表示文字列の整形，ウィンドウの位置の計算（UIに依存しない） |
| `Sources/App` | 常時表示ウィンドウ，ファイル監視，タイマー，ログイン時起動 |
| `Tests/CoreTests` | Core の単体テスト |
| `scripts/build-app.sh` | `.app` の組み立て |
| `scripts/record-snippet.sh` | ステータスラインスクリプトに足す記録用の断片 |
| `scripts/test-record-snippet.sh` | 断片の検証 |

## 既知の制約

- Claude Codeのセッションが動いていない間は値が更新されない．その間に他のマシンで使った分は，このMacで次にセッションが動くまで反映されない．
- 保持している値はアプリのメモリ上にだけある．アプリを起動し直すと，その時点の `latest.json` の値から始まる．
- `rate_limits` の仕様はClaude Code側の変更で変わりうる．項目が無い場合は `--` と表示する．
- 署名はad-hocで，配布は想定していない．ビルドし直すと署名が変わるため，「ログイン時に起動」は登録し直しが必要になることがある．
- 通知，履歴，枯渇予測は無い（後の版の候補）．
