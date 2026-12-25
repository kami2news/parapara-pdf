package main

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

// Plan は料金の段。値段の正本は Stripe の Price で、Yen は画面に出すための写し。
type Plan struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Bytes int64  `json:"bytes"`
	Yen   int    `json:"yen"`
	Price string `json:"-"` // Stripe の Price ID
}

type Config struct {
	Port          string
	DatabaseURL   string
	GoogleClients []string // 受け付ける OAuth クライアント ID
	Origins       []string // 呼んでよい Web のアドレス
	OnlyEmails    []string // 空でなければ、この人たちだけがログインできる（試験中の公開）
	AppURL        string   // 支払いの後に戻る所
	StripeKey     string
	StripeWebhook string
	TrialDays     int
	Plans         []Plan // 先頭が無料
	S3Endpoint    string
	S3Virtual     bool
	S3Bucket      string
	S3Key         string
	S3Secret      string
}

const gb = int64(1) << 30

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func envInt(k string, def int) int {
	n, err := strconv.Atoi(env(k, strconv.Itoa(def)))
	if err != nil {
		return def
	}
	return n
}

func list(s string) []string {
	var out []string
	for _, v := range strings.Split(s, ",") {
		if v = strings.TrimSpace(v); v != "" {
			out = append(out, v)
		}
	}
	return out
}

func loadConfig() (Config, error) {
	c := Config{
		Port:          env("PORT", "8080"),
		DatabaseURL:   os.Getenv("DATABASE_URL"),
		GoogleClients: list(os.Getenv("GOOGLE_CLIENT_IDS")),
		Origins:       list(env("ALLOWED_ORIGINS", "https://kami2news.github.io")),
		AppURL:        env("APP_URL", "https://kami2news.github.io/parapara-pdf/"),
		OnlyEmails:    list(os.Getenv("ONLY_EMAILS")),
		StripeKey:     os.Getenv("STRIPE_SECRET_KEY"),
		StripeWebhook: os.Getenv("STRIPE_WEBHOOK_SECRET"),
		TrialDays:     envInt("TRIAL_DAYS", 90),
		S3Endpoint:    os.Getenv("S3_ENDPOINT"),
		S3Bucket:      os.Getenv("S3_BUCKET"),
		S3Key:         os.Getenv("S3_ACCESS_KEY_ID"),
		S3Secret:      os.Getenv("S3_SECRET_ACCESS_KEY"),
		S3Virtual:     os.Getenv("S3_VIRTUAL_HOST") == "1",
		Plans: []Plan{
			{ID: "free", Name: "フリー", Bytes: int64(envInt("FREE_GB", 1)) * gb},
			{ID: "basic", Name: "ベーシック", Bytes: int64(envInt("BASIC_GB", 15)) * gb, Yen: envInt("BASIC_YEN", 480), Price: os.Getenv("STRIPE_PRICE_BASIC")},
			{ID: "premium", Name: "プレミアム", Bytes: int64(envInt("PREMIUM_GB", 100)) * gb, Yen: envInt("PREMIUM_YEN", 1480), Price: os.Getenv("STRIPE_PRICE_PREMIUM")},
		},
	}
	// 足りないまま動かすと、だれでも入れる・消える、につながるので起動しない
	for k, v := range map[string]string{
		"DATABASE_URL": c.DatabaseURL, "GOOGLE_CLIENT_IDS": strings.Join(c.GoogleClients, ""),
		"S3_ENDPOINT": c.S3Endpoint, "S3_BUCKET": c.S3Bucket, "S3_ACCESS_KEY_ID": c.S3Key, "S3_SECRET_ACCESS_KEY": c.S3Secret,
	} {
		if v == "" {
			return c, fmt.Errorf("環境変数 %s がありません", k)
		}
	}
	if (c.StripeKey == "") != (c.StripeWebhook == "") {
		return c, fmt.Errorf("STRIPE_SECRET_KEY と STRIPE_WEBHOOK_SECRET は両方入れてください")
	}
	return c, nil
}

func (c Config) plan(id string) Plan {
	for _, p := range c.Plans {
		if p.ID == id {
			return p
		}
	}
	return c.Plans[0]
}

const sessionLife = 60 * 24 * time.Hour
