# VType 0.1.3 本番準備

この文書は準備用です。0.1.3 の配布、GitHub Releases への配置、Sparkle フィードの公開、サイトのダウンロード先変更は、最終確認のあとで行います。

日常利用中の個人版 VType 0.1 (`build/VType.app`) は置き換えません。

## ローカル成果物

- 公証済み `build/releases/0.1.3/VType-Lab-0.1.3.dmg`
- 更新用 `build/releases/0.1.3/VType-Lab-0.1.3.zip`
- EdDSA 署名付き `build/sparkle/prod/appcast.xml`

`latest` は 0.1.1、`stable` は 0.1.0 のままです。0.1.2 の公開アーカイブは残しています。

## 配布前に必要なこと

1. 本番 API の `ledgerSnapshot` と `ledgerFlush` を `origin/main` に残す。残さないと、次の GitHub からの本番デプロイで同じ障害が再発します
2. `python3 scripts/check-vtype-compat.py --auth --wait-ttl` を通す
3. GitHub Releases に `v0.1.3` を作り、DMG、ZIP、`appcast.xml`、リリースノートを置く
4. サイトのダウンロード先を変える場合は、紹介ページの現行版表記も合わせて更新する

## ロールバック

- API: `./scripts/rollback-vtype-api.sh <deployment-id>`
- アプリ: `./scripts/rollback-lab.sh 0.1.2`
