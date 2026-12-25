# 同期サーバー

ぱらぱらPDF の書類を、端末どうしでそろえる。Go（Gin）・PostgreSQL・S3 互換の置き場（Railway の Bucket か Cloudflare R2）。

- ログインは Google の ID トークンで本人を確かめ、このサーバーのログインの印（60 日、使うと延びる）にかえる。Google のほかの情報は受け取らない。
- 書類の記録（書き込み・付箋を含む）は DB、PDF 本体は置き場。PDF は期限つきのアドレスで端末と置き場が直にやり取りする。
- 月額は Stripe の画面で支払う。カード番号はこのサーバーを通らない。

## プラン

| 段 | 容量 | 月額 | 変える所 |
|---|---|---|---|
| フリー | 1 GB | 無料 | `FREE_GB` |
| ベーシック | 15 GB | 480 円 | `BASIC_GB`・`BASIC_YEN`・`STRIPE_PRICE_BASIC` |
| プレミアム | 100 GB | 1,480 円 | `PREMIUM_GB`・`PREMIUM_YEN`・`STRIPE_PRICE_PREMIUM` |

有料は初めての人だけ 90 日無料（`TRIAL_DAYS`）。`*_YEN` は画面に出す数なので、Stripe の Price と必ず同じにする。
同期はどの段でも使え、違うのは容量だけ。解約して無料の容量を超えていても、書類は消さない（新しく置けなくなるだけ）。

## 環境変数（秘密の値はリポジトリに書かない）

| 名前 | 中身 |
|---|---|
| `DATABASE_URL` | PostgreSQL |
| `GOOGLE_CLIENT_IDS` | 受け付ける OAuth クライアント ID（`,` 区切り） |
| `ALLOWED_ORIGINS` | 呼んでよい Web のアドレス（既定は GitHub Pages） |
| `ONLY_EMAILS` | ログインできる人のメール（`,` 区切り）。空ならだれでも入れる。試験中に使う |
| `APP_URL` | 支払いの後に戻る所 |
| `S3_ENDPOINT`・`S3_BUCKET`・`S3_ACCESS_KEY_ID`・`S3_SECRET_ACCESS_KEY` | 置き場（秘密） |
| `S3_VIRTUAL_HOST` | `1` で、置き場の名前をアドレスの頭に付ける（Railway の Bucket） |
| `STRIPE_SECRET_KEY`・`STRIPE_WEBHOOK_SECRET` | 支払い（秘密）。空なら申し込みを出さない |

Stripe の知らせの宛先は `/v1/stripe/webhook`、種類は `customer.subscription.*`。
置き場の CORS は、Web のアドレスからの `GET`・`PUT` と、ヘッダー `content-type` を許す。
アプリがつなぐ先は `lib/src/cloud_config.dart`。自分のサーバーを使うときは、ビルドのときに `--dart-define` で `API_BASE` と `GOOGLE_WEB_CLIENT_ID` を差し替える。空にすると、設定に「アカウントと同期」は出ない。

## テスト

```bash
TEST_DATABASE_URL='postgres://…/test?sslmode=disable' go test ./...   # 中身を消すので、テスト用の DB で
```
