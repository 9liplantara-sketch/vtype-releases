# VType 0.1.2 本番準備

この文書は準備用です。0.1.2 の配布、GitHub Releases への配置、Sparkle フィードの公開は、最終確認のあとで行います。OAuth は本番環境です。

## いま揃っているもの

- Google Auth Platform の公開ステータスは本番環境
- ブランディングは検証済みで、同意画面に表示されている
- 承認済みドメインに `ta-rabo.com` を追加済み
- データアクセスは `drive.file` のみ。機密・制限付きスコープの検証は不要
- 公証済み 0.1.2 DMG / ZIP
- EdDSA 署名付き `appcast.xml`
- `latest` は 0.1.1、`stable` は 0.1.0

## Google Sheets の確認結果

開発用 VType 0.1.2 で確認しました。配布中の 0.1.1 は終了していません。

- 同意画面にアプリ名 VType、プライバシーポリシー、利用規約が出る
- 許可範囲は `drive.file` のみ
- 本番公開後に更新トークンを取り直し、同期できた
- 未同期は 0 件
- スプレッドシートの識別子は重複していない
- 連携を切っても、この Mac の履歴は残る

日常利用中の個人版 VType 0.1 と、配布中の 0.1.1 は置き換えません。

## 配布中の版

- 現行配布: 0.1.1
- 履歴: 各 Mac に最大24時間
- ダウンロード: 研究室サイトのログイン後、`v0.1.1` の DMG
- 0.1.2 の履歴10件、任意の Google スプレッドシート保存、自動アップデートは次期機能です

## Sparkle

本番用の更新確認先は HTTPS です。

- フィード: `https://github.com/9liplantara-sketch/vtype-releases/releases/download/v0.1.2/appcast.xml`
- 更新ファイル: `https://github.com/9liplantara-sketch/vtype-releases/releases/download/v0.1.2/VType-Lab-0.1.2.zip`

更新ファイルは EdDSA で署名します。秘密鍵はログインキーチェーンに置き、リポジトリへ書きません。公開鍵はアプリの `SUPublicEDKey` に入れます。

0.1.1 には `SUFeedURL` がありません。0.1.1 の利用者は、サイトから 0.1.2 を入れ直すまで自動更新しません。

ローカル成果物:

- `build/sparkle/prod/appcast.xml`
- `build/sparkle/prod/VType-Lab-0.1.2.zip`
- `build/releases/0.1.2/`

`latest` は 0.1.1、`stable` は 0.1.0 のままにします。

## 最終配布の手順

最終確認のあとで、次の順に進めます。

1. GitHub Releases に `v0.1.2` を作り、DMG、ZIP、`appcast.xml`、リリースノートを置く
2. フィード URL と ZIP URL が HTTPS で開けることを確認する
3. ZIP の EdDSA 署名を確認する
4. サイトのダウンロード先を 0.1.2 にする場合は、紹介ページの現行版表記も合わせて更新する
5. 0.1.1 利用者向けに、0.1.2 は入れ直しが必要だと案内する

0.1.1 には Sparkle がないので、既存利用者はサイトから 0.1.2 を入れ直します。

## 0.1.2 の本番用設定

- Bundle ID: `com.looped.whisper.lab`
- 中継: `https://vtype-relay.9liplant-ara.workers.dev`
- Sparkle: 上記 HTTPS フィード
- Developer ID 署名と Apple 公証

再ビルド:

```bash
VTYPE_RELAY_BASE_URL=https://vtype-relay.9liplant-ara.workers.dev \
VTYPE_SPARKLE_FEED_URL=https://github.com/9liplantara-sketch/vtype-releases/releases/download/v0.1.2/appcast.xml \
./scripts/release-lab.sh
```

このコマンドは `latest` / `stable` を更新しません。GitHub Releases へは置きません。

## 互換性

- 0.1.1 は現行の本番 API と Worker で使い続けられます
- 0.1.2 を入れても、辞書、履歴、設定、ログイン情報は同じ保存場所を使います
- Google スプレッドシート連携は任意です。許可するまで Mac 内だけに残します
- 個人版 `com.looped.whisper` は Sparkle も研究室中継も使いません

## ロールバック

アプリ:

```bash
./scripts/rollback-lab.sh 0.1.1
```

サイトのダウンロード先は、確認まで 0.1.1 のままです。0.1.2 配布後に戻す場合は、`VTYPE_DMG_URL` を 0.1.1 の DMG へ戻します。

Sparkle フィードを公開したあとに止める場合は、appcast から 0.1.2 を外すか、フィード自体を外します。0.1.1 はフィードを見ないので、再ダウンロードで戻せます。

台帳と予算の戻し方は、研究室サイト側の `docs/vtype-do-migration.md` にあります。
