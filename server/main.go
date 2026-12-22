// ぱらぱらPDF の同期サーバー。
package main

import (
	"log"
	"net/http"
	"sync"
	"time"

	"github.com/gin-gonic/gin"
)

// limiter は、1 分あたりの回数の上限（ログインだけに使う）
type limiter struct {
	mu  sync.Mutex
	max int
	at  time.Time
	n   map[string]int
}

func (l *limiter) allow(k string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if time.Since(l.at) > time.Minute {
		l.at, l.n = time.Now(), map[string]int{}
	}
	l.n[k]++
	return l.n[k] <= l.max
}

func clientIP(c *gin.Context) string {
	// Railway の入口が付ける。直に付けられても、効くのはログインの回数の上限だけ
	if v := c.GetHeader("X-Real-IP"); v != "" {
		return v
	}
	return c.RemoteIP()
}

func main() {
	cfg, err := loadConfig()
	if err != nil {
		log.Fatal(err)
	}
	db, err := openDB(cfg.DatabaseURL)
	if err != nil {
		log.Fatal(err)
	}
	blobs, err := newS3(cfg)
	if err != nil {
		log.Fatal(err)
	}
	gin.SetMode(gin.ReleaseMode)
	a := &App{cfg: cfg, db: db, google: newGoogleVerifier(cfg.GoogleClients), blobs: blobs,
		stripe: Stripe{cfg.StripeKey, "https://api.stripe.com"}, login: &limiter{max: 20}}
	s := &http.Server{Addr: ":" + cfg.Port, Handler: a.router(), ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 2 * time.Minute, WriteTimeout: 2 * time.Minute}
	log.Printf("起動: %s", s.Addr)
	log.Fatal(s.ListenAndServe())
}
