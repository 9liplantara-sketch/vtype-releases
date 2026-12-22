# VType 0.1.3 公開記録

研究室向け VType 0.1.3 β を 2026-12-22 に公開しました。
この文書を含むコミットが、公開済みバイナリに対応するソースです。
同じコミットにはタグ `v0.1.3` を付けています。

日常利用中の個人版 VType 0.1 (`build/VType.app`, `com.looped.whisper`) はこのリリースの対象外です。

## 公開物

- リリース: https://github.com/9liplantara-sketch/vtype-releases/releases/tag/v0.1.3
- DMG: https://github.com/9liplantara-sketch/vtype-releases/releases/download/v0.1.3/VType-Lab-0.1.3.dmg
- 更新用 ZIP: https://github.com/9liplantara-sketch/vtype-releases/releases/download/v0.1.3/VType-Lab-0.1.3.zip
- 0.1.3 の更新フィード: https://github.com/9liplantara-sketch/vtype-releases/releases/latest/download/appcast.xml
- 0.1.2 が参照する更新フィード: https://github.com/9liplantara-sketch/vtype-releases/releases/download/v0.1.2/appcast.xml
- 研究室サイト: https://works.ta-rabo.com/vtype.html

| ファイル | SHA-256 |
| --- | --- |
| `VType-Lab-0.1.3.dmg` | `44fad820b8dd2a35a3741111b247e843825e0353f8e7ba8b5028a31d12f5f620` |
| `VType-Lab-0.1.3.zip` | `64799d82f2a292ac1c7054b3b34029fa2800642050e1ef59ae4e0f7ca31e96f0` |
| `VType.app/Contents/MacOS/VType` | `99855b5b66ea63d2340e5ff982c0c6717d6b54a2e21ce494df2c0049852956e1` |
| `VType3-2.delta` | `9bb5e70521223999c89261cf9431ae78f0e3174518fd8ea147a9e9eaa89a660c` |
| `appcast.xml` | `49314eef095b3e9561522043cc644bd3084a4044897906e7ab9370ed615b163c` |

アプリの識別子は `com.looped.whisper.lab`、`CFBundleShortVersionString` は `0.1.3`、`CFBundleVersion` は `3` です。
署名は Developer ID Application: YOSHIFUMI TARA (7KNK3R7W98) です。DMG は公証済みで、公証チケットを添付しています。

## 構成

- 通常の音声認識: Groq Whisper Large v3 Turbo (`whisper-large-v3-turbo`)
- Groq の無料枠の制限、レート制限、API 障害時: Mac 内の音声認識。macOS 26 以降は `SpeechTranscriber` を使います。Apple のクラウド認識には切り替えません。
- 文章整形: Cloudflare Workers AI `@cf/openai/gpt-oss-120b`
- 本番中継: `https://vtype-relay.9liplant-ara.workers.dev`
- 予算: Groq の上限 700円、インフラ予備費 100円、総運用費の上限 800円、換算レート 1ドル150円
- Groq は Free、Cloudflare Workers は Free のままです。

## 再ビルド

ビルドに使った環境は Xcode 26.6、Swift 6.3.3 です。

配布時と同じ更新フィードを埋め込むため、次の URL を指定します。

```bash
VTYPE_SPARKLE_FEED_URL=https://github.com/9liplantara-sketch/vtype-releases/releases/latest/download/appcast.xml \
VTYPE_SPARKLE_PUBLIC_KEY=2Fecokx5LQNvshV7zzwK9EEPsfVCJIcSDRl0FyJhQIo= \
./scripts/release-lab.sh
```

Google 連携のクライアント情報は、Git に含めない `build/google-oauth-desktop.json`、または環境変数 `VTYPE_GOOGLE_CLIENT_ID` と `VTYPE_GOOGLE_CLIENT_SECRET` からビルド時に埋め込みます。
署名と公証には、この Mac の Developer ID 証明書と公証プロファイル `VTYPE_NOTARY` を使います。
中継サーバーの Groq API キーは `relay/.dev.vars` に置き、Git には含めません。

署名時刻と公証チケットはビルドごとに変わるため、再ビルドしたファイルの SHA-256 は上の公開物と一致しないことがあります。対応関係は、このソースのコミットと上の公開物のハッシュで確認します。

中継サーバーは `relay` ディレクトリから、本番環境向けにデプロイします。

```bash
cd relay
npx wrangler deploy --env production
```

## 次の改善課題

今回の 0.1.3 では修正せず、研究室で使いながら改善します。

1. Mac 内の音声認識で、180秒の確認音声の末尾が欠けました。認識結果は「資料には人名地名」で終わり、元の音声の末尾にある「金額、日付を含めています。」が残りませんでした。
2. Mac 内の音声認識で、辞書に登録した固有名詞 `VTypeSparkleKeep` が正しく認識されませんでした。認識結果は「タブEDパスポークラキープ」となり、文章整形でも辞書の表記には直りませんでした。
