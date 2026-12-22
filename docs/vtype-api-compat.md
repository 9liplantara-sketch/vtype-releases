# VType 本番APIの互換性確認

Worker の `/health` が成功しても、研究室サイトの API が古いと音声入力は失敗します。権限キャッシュは 60 秒です。キャッシュが切れたあとに `ledgerSnapshot` が 404 になると、0.1.1 と 0.1.2 の音声入力が止まります。

## 本番反映の前後で必ず行うこと

```bash
python3 scripts/check-vtype-compat.py
python3 scripts/check-vtype-compat.py --auth
python3 scripts/check-vtype-compat.py --auth --wait-ttl
```

確認する内容:

- Worker の ledger が Durable Objects であること
- 本番 API の必須 action が 404 ではないこと  
  `me` `ledgerSnapshot` `ledgerFlush` `reserve` `reserveMany` `download-status`
- 認証済みの `ledgerSnapshot` と Worker `/v1/me` が成功すること
- 60 秒待ったあとも snapshot と認証済み dictate が 401/404 にならないこと
- 予算上限 700 / 100 / 800 が変わっていないこと

`origin/main` に `ledgerSnapshot` と `ledgerFlush` が無い状態で GitHub から本番が再デプロイされると、同じ障害が再発します。サイト更新の前に次も確認します。

```bash
git -C /Users/ta_rabo/Projects/ta-rabo-works grep ledgerSnapshot origin/main -- lib/vtype-handler.js
```

## ロールバック

壊れた Vercel デプロイへ戻すのではなく、直前の正常デプロイへ戻します。

```bash
./scripts/rollback-vtype-api.sh <deployment-id>
python3 scripts/check-vtype-compat.py --auth --wait-ttl
```

アプリ配布のロールバックは `./scripts/rollback-lab.sh 0.1.2` です。個人版 VType 0.1 は対象外です。
