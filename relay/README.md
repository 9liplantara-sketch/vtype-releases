# VType 共通中継（ローカル検証）

認証と利用者管理は研究室サイト側です。この Worker は音声と文章を Groq へ中継するだけです。D1 は使いません。

```bash
# 研究室サイト側のローカル API
cd ../  # 音声入力ではなく ta-rabo-works で実行
node scripts/vtype-local-api.mjs

# 中継
cd relay
npm install
npx wrangler dev --local --port 8787
```

`.dev.vars` に Groq の「VType Relay」キーを置きます。このファイルは Git に入れません。

本番移行の手順は、研究室サイト側の `docs/vtype-production-rollout.md` を見てください。

本番 Worker は確認後に作ります。

```bash
npx wrangler login
npx wrangler deploy --env production
npx wrangler secret put GROQ_API_KEY --env production
```

`GROQ_API_KEY` の値は、この操作のときに手元で入力します。Git やチャットには書きません。
