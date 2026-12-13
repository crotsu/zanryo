#!/bin/sh
# Core の単体テストを実行する．
# Command Line Tools だけの環境では swift-testing のマクロプラグインが自動では
# 見つからないため，プラグインの場所を引数で渡す（システム設定は変更しない）．
set -eu
cd "$(dirname "$0")/.."

plugins="$(dirname "$(dirname "$(xcrun --find swift)")")/lib/swift/host/plugins/testing"
if [ -d "$plugins" ]; then
  exec swift test -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
fi
exec swift test "$@"
