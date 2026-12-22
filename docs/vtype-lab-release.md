# VType 研究室配布の更新手順

日常利用中の個人版 VType 0.1 (`build/VType.app`) は置き換えません。配布用は `com.looped.whisper.lab` です。

## 承認済みの配布方針

- Mac App Store には出さない
- ソースコードと配布用リポジトリを分ける
- 配布専用の公開リポジトリ名は `vtype-releases`
- GitHub Releases で DMG と更新用 ZIP を配る
- 研究室 Web サイトからダウンロードする
- 利用権限は既存の研究室アカウントで管理する
- Developer ID 署名と Apple 公証を行う
- 自動アップデートは、正式配布のあと Sparkle で実装する

アプリ本体を第三者が入手すること自体は許容します。研究室の共通 API は、認証済みメンバーだけが使えます。アプリに API キーや共通の秘密情報は入れません。

`vtype-releases` の作成と公開、GitHub Releases への配置は承認済みです。サイトの本番更新は、変更範囲を報告してから行います。

## 毎回の流れ

```text
ビルド → Developer ID署名 → DMG作成 → 公証 → 検証 → 保管
```

```bash
./scripts/release-lab.sh
```

成果物は `build/releases/<version>/` に残します。

- `VType-Lab-<version>.dmg` … 初回インストール用
- `VType-Lab-<version>.zip` … 将来の Sparkle 更新用
- `SHA256SUMS`

以前の安定版へ戻すときは次を使います。

```bash
./scripts/rollback-lab.sh stable
./scripts/rollback-lab.sh 0.1.0
```

## 署名

- 証明書: Developer ID Application
- Hardened Runtime
- Entitlements: audio-input, network.client, network.server
- 同じ Team ID の Developer ID で更新すると、権限の再許可は不要です
- 更新ファイルは、アプリ名と Bundle ID の一致だけでは信頼しません

## 公証の認証

次のいずれかが必要です。値はリポジトリに置きません。

1. App Store Connect APIキー  
   `NOTARY_KEY` `.p8` ファイルパス  
   `NOTARY_KEY_ID`  
   `NOTARY_ISSUER`
2. Apple ID の App用パスワード  
   `APPLE_ID`  
   `AC_PASSWORD`  
   `APPLE_TEAM_ID=7KNK3R7W98`
3. キーチェーンプロファイル  
   `xcrun notarytool store-credentials VTYPE_NOTARY --apple-id "Apple IDのメールアドレス" --team-id 7KNK3R7W98`  
   `VTYPE_NOTARY_PROFILE=VTYPE_NOTARY`

## 実施順

1. 公証済み DMG の完成
2. 別 Mac でのインストールと音声入力検証
3. 研究室 Web サイトからのダウンロード検証
4. 研究室マネージャーへの利用量反映
5. 正式配布
6. Sparkle による更新通知と自動アップデート

## 公開範囲

この手順は、公証済み DMG と更新用 ZIP をローカルへ残すところまでです。`vtype-releases` の作成、GitHub Releases への配置、研究室サイトの紹介ページ、ダウンロードボタン、git Push は別途確認します。
