package main

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/jmoiron/sqlx"
)

type App struct {
	cfg    Config
	db     *sqlx.DB
	google Verifier
	blobs  Blobs
	stripe Stripe
	login  *limiter
}

type User struct {
	ID        int64          `db:"id"`
	Email     string         `db:"email"`
	Plan      string         `db:"plan"`
	Customer  sql.NullString `db:"stripe_customer"`
	TrialUsed bool           `db:"trial_used"`
}

const (
	maxDoc = 32 << 20  // 書類 1 つの記録（書き込みを含む）
	maxPDF = 500 << 20 // PDF 1 つ
)

var idRe = regexp.MustCompile(`^[a-z0-9]{1,40}$`)

func fail(c *gin.Context, code int, name string) { c.AbortWithStatusJSON(code, gin.H{"error": name}) }

func oops(c *gin.Context, err error) {
	log.Printf("%s %s: %v", c.Request.Method, c.FullPath(), err)
	fail(c, 500, "server")
}

func (a *App) router() *gin.Engine {
	r := gin.New()
	r.Use(gin.Recovery(), a.cors)
	_ = r.SetTrustedProxies(nil)
	r.GET("/health", func(c *gin.Context) {
		if err := a.db.PingContext(c); err != nil {
			oops(c, err)
			return
		}
		c.JSON(200, gin.H{"ok": true})
	})
	r.GET("/v1/plans", func(c *gin.Context) {
		c.JSON(200, gin.H{"plans": a.cfg.Plans, "trialDays": a.cfg.TrialDays, "canPay": a.cfg.StripeKey != ""})
	})
	r.POST("/v1/login", a.postLogin)
	r.POST("/v1/stripe/webhook", a.webhook)

	g := r.Group("/v1", a.auth)
	g.POST("/logout", a.logout)
	g.GET("/me", a.me)
	g.DELETE("/me", a.deleteMe)
	g.DELETE("/data", a.deleteData)
	g.GET("/docs", a.listDocs)
	g.GET("/docs/:id", a.getDoc)
	g.PUT("/docs/:id", a.putDoc)
	g.GET("/pdfs", a.listPDFs)
	g.GET("/pdfs/:id", a.getPDF)
	g.POST("/pdfs/:id", a.startPDF)
	g.POST("/pdfs/:id/done", a.finishPDF)
	g.DELETE("/pdfs/:id", a.deletePDF)
	g.POST("/checkout", a.postCheckout)
	g.POST("/portal", a.postPortal)
	return r
}

func (a *App) cors(c *gin.Context) {
	o := c.GetHeader("Origin")
	if o != "" && slices.Contains(a.cfg.Origins, o) {
		h := c.Writer.Header()
		h.Set("Access-Control-Allow-Origin", o)
		h.Set("Vary", "Origin")
		h.Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
		h.Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE")
		h.Set("Access-Control-Max-Age", "86400")
	}
	if c.Request.Method == "OPTIONS" {
		c.AbortWithStatus(204)
	}
}

// ---- ログイン ----

func hash(t string) []byte { h := sha256.Sum256([]byte(t)); return h[:] }

func (a *App) postLogin(c *gin.Context) {
	if !a.login.allow(clientIP(c)) {
		fail(c, 429, "tooMany")
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 16<<10)
	var q struct{ IDToken string }
	if c.ShouldBindJSON(&q) != nil || q.IDToken == "" {
		fail(c, 400, "badRequest")
		return
	}
	who, err := a.google.Verify(c, q.IDToken)
	if err != nil {
		log.Printf("ログイン: %v", err)
		fail(c, 401, "login")
		return
	}
	if only := a.cfg.OnlyEmails; len(only) > 0 && !slices.ContainsFunc(only, func(m string) bool { return strings.EqualFold(m, who.Email) }) {
		fail(c, 403, "closed")
		return
	}
	var id int64
	err = a.db.GetContext(c, &id, `insert into users (google_sub,email) values ($1,$2)
		on conflict (google_sub) do update set email=excluded.email returning id`, who.Sub, who.Email)
	if err != nil {
		oops(c, err)
		return
	}
	b := make([]byte, 32)
	if _, err = rand.Read(b); err != nil {
		oops(c, err)
		return
	}
	t := base64.RawURLEncoding.EncodeToString(b)
	// 置いておくのは印（ハッシュ）だけ。DB が漏れても、そのままでは使えない
	if _, err = a.db.ExecContext(c, `insert into sessions values ($1,$2,$3)`, hash(t), id, time.Now().Add(sessionLife)); err != nil {
		oops(c, err)
		return
	}
	_, _ = a.db.ExecContext(c, `delete from sessions where expires_at < now()`)
	c.JSON(200, gin.H{"session": t, "email": who.Email})
}

func (a *App) auth(c *gin.Context) {
	t, ok := strings.CutPrefix(c.GetHeader("Authorization"), "Bearer ")
	if !ok {
		fail(c, 401, "login")
		return
	}
	var u User
	// 使っている間は期限を延ばす
	err := a.db.GetContext(c, &u, `with s as (
		update sessions set expires_at=$2 where token_hash=$1 and expires_at>now() returning user_id)
		select id,email,plan,stripe_customer,trial_used from users where id=(select user_id from s)`, hash(t), time.Now().Add(sessionLife))
	if errors.Is(err, sql.ErrNoRows) {
		fail(c, 401, "login")
		return
	}
	if err != nil {
		oops(c, err)
		return
	}
	c.Set("u", u)
}

func user(c *gin.Context) User { return c.MustGet("u").(User) }

func (a *App) logout(c *gin.Context) {
	t := strings.TrimPrefix(c.GetHeader("Authorization"), "Bearer ")
	if _, err := a.db.ExecContext(c, `delete from sessions where token_hash=$1`, hash(t)); err != nil {
		oops(c, err)
		return
	}
	c.Status(204)
}

// 使っている量。上げている途中の PDF も、1 時間は場所を取っておく
const usedSQL = `select
	(select coalesce(sum(size),0) from pdfs where user_id=$1 and (ready or created_at > now()-interval '1 hour'))
	+ (select coalesce(sum(length(body)),0) from docs where user_id=$1)`

func (a *App) me(c *gin.Context) {
	u := user(c)
	var used int64
	if err := a.db.GetContext(c, &used, usedSQL, u.ID); err != nil {
		oops(c, err)
		return
	}
	p := a.cfg.plan(u.Plan)
	c.JSON(200, gin.H{"email": u.Email, "plan": p.ID, "used": used, "quota": p.Bytes, "trial": !u.TrialUsed && a.cfg.TrialDays > 0})
}

// ---- 書類の記録 ----

func (a *App) listDocs(c *gin.Context) {
	out := []struct {
		ID      string `db:"id" json:"id"`
		Mod     int64  `db:"mod" json:"mod"`
		Deleted bool   `db:"deleted" json:"deleted"`
	}{}
	if err := a.db.SelectContext(c, &out, `select id,mod,deleted from docs where user_id=$1`, user(c).ID); err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"docs": out})
}

func (a *App) getDoc(c *gin.Context) {
	var d struct {
		Mod  int64
		Body []byte
	}
	err := a.db.GetContext(c, &d, `select mod,body from docs where user_id=$1 and id=$2 and not deleted`, user(c).ID, c.Param("id"))
	if errors.Is(err, sql.ErrNoRows) {
		fail(c, 404, "notFound")
		return
	}
	if err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"mod": d.Mod, "doc": json.RawMessage(d.Body)})
}

// putDoc は、端末が知っている版（base）から変わっていないときだけ書く。変わっていたら 409
func (a *App) putDoc(c *gin.Context) {
	id := c.Param("id")
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxDoc)
	var q struct {
		Base    int64           `json:"base"`
		Mod     int64           `json:"mod"`
		Deleted bool            `json:"deleted"`
		Doc     json.RawMessage `json:"doc"`
	}
	if !idRe.MatchString(id) || c.ShouldBindJSON(&q) != nil || q.Mod <= 0 || (!q.Deleted && len(q.Doc) == 0) {
		fail(c, 400, "badRequest")
		return
	}
	if q.Deleted {
		q.Doc = json.RawMessage(`{}`)
	}
	a.locked(c, func(tx *sqlx.Tx, u User) (int, any, error) {
		var now struct{ Mod, Size int64 }
		err := tx.Get(&now, `select mod, length(body) as size from docs where user_id=$1 and id=$2`, u.ID, id)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return 0, nil, err
		}
		if now.Mod != q.Base {
			return 409, gin.H{"error": "changed", "mod": now.Mod}, nil
		}
		if grow := int64(len(q.Doc)) - now.Size; grow > 0 {
			if ok, err := a.fits(tx, u, grow); err != nil || !ok {
				return 402, gin.H{"error": "full"}, err
			}
		}
		_, err = tx.Exec(`insert into docs values ($1,$2,$3,$4,$5)
			on conflict (user_id,id) do update set mod=excluded.mod, deleted=excluded.deleted, body=excluded.body`, u.ID, id, q.Mod, q.Deleted, []byte(q.Doc))
		return 200, gin.H{"ok": true}, err
	})
}

func (a *App) fits(tx *sqlx.Tx, u User, add int64) (bool, error) {
	var used int64
	err := tx.Get(&used, usedSQL, u.ID)
	return used+add <= a.cfg.plan(u.Plan).Bytes, err
}

// locked は、同じ人の書き込みを 1 つずつにする（容量の数えまちがいと、上書きを防ぐ）
func (a *App) locked(c *gin.Context, f func(*sqlx.Tx, User) (int, any, error)) {
	tx, err := a.db.BeginTxx(c, nil)
	if err != nil {
		oops(c, err)
		return
	}
	defer tx.Rollback()
	var u User
	if err = tx.Get(&u, `select id,email,plan,stripe_customer,trial_used from users where id=$1 for update`, user(c).ID); err != nil {
		oops(c, err)
		return
	}
	code, body, err := f(tx, u)
	if err == nil && code < 300 {
		err = tx.Commit()
	}
	if err != nil {
		oops(c, err)
		return
	}
	c.JSON(code, body)
}

// ---- PDF 本体 ----

func key(u int64, id string) string { return fmt.Sprintf("u%d/%s.pdf", u, id) }

func (a *App) listPDFs(c *gin.Context) {
	out := []struct {
		ID      string    `db:"id" json:"id"`
		Created time.Time `db:"created_at" json:"created"`
	}{}
	if err := a.db.SelectContext(c, &out, `select id,created_at from pdfs where user_id=$1 and ready`, user(c).ID); err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"pdfs": out})
}

func (a *App) getPDF(c *gin.Context) {
	u, id := user(c), c.Param("id")
	var ok bool
	if err := a.db.GetContext(c, &ok, `select exists(select 1 from pdfs where user_id=$1 and id=$2 and ready)`, u.ID, id); err != nil {
		oops(c, err)
		return
	}
	if !ok {
		fail(c, 404, "notFound")
		return
	}
	link, err := a.blobs.GetURL(c, key(u.ID, id))
	if err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"url": link})
}

// startPDF は、容量を確かめて場所を取り、置くためのアドレスを渡す
func (a *App) startPDF(c *gin.Context) {
	id := c.Param("id")
	var q struct{ Size int64 }
	if !idRe.MatchString(id) || c.ShouldBindJSON(&q) != nil || q.Size <= 0 {
		fail(c, 400, "badRequest")
		return
	}
	if q.Size > maxPDF {
		fail(c, 413, "tooBig")
		return
	}
	a.locked(c, func(tx *sqlx.Tx, u User) (int, any, error) {
		var ready bool
		err := tx.Get(&ready, `select ready from pdfs where user_id=$1 and id=$2`, u.ID, id)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return 0, nil, err
		}
		// PDF 本体は一度置いたら変わらない
		if ready {
			return 200, gin.H{"ready": true}, nil
		}
		if _, err = tx.Exec(`delete from pdfs where user_id=$1 and id=$2`, u.ID, id); err != nil {
			return 0, nil, err
		}
		if ok, err := a.fits(tx, u, q.Size); err != nil || !ok {
			return 402, gin.H{"error": "full"}, err
		}
		link, err := a.blobs.PutURL(c, key(u.ID, id), q.Size)
		if err != nil {
			return 0, nil, err
		}
		_, err = tx.Exec(`insert into pdfs (user_id,id,size) values ($1,$2,$3)`, u.ID, id, q.Size)
		return 200, gin.H{"url": link}, err
	})
}

func (a *App) finishPDF(c *gin.Context) {
	u, id := user(c), c.Param("id")
	var want int64
	err := a.db.GetContext(c, &want, `select size from pdfs where user_id=$1 and id=$2`, u.ID, id)
	if errors.Is(err, sql.ErrNoRows) {
		fail(c, 404, "notFound")
		return
	}
	if err != nil {
		oops(c, err)
		return
	}
	got, err := a.blobs.Size(c, key(u.ID, id))
	if err != nil {
		oops(c, err)
		return
	}
	if got != want {
		fail(c, 409, "incomplete")
		return
	}
	if _, err = a.db.ExecContext(c, `update pdfs set ready=true where user_id=$1 and id=$2`, u.ID, id); err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"ok": true})
}

func (a *App) deletePDF(c *gin.Context) {
	u, id := user(c), c.Param("id")
	if !idRe.MatchString(id) {
		fail(c, 400, "badRequest")
		return
	}
	if err := a.blobs.Delete(c, key(u.ID, id)); err != nil {
		oops(c, err)
		return
	}
	if _, err := a.db.ExecContext(c, `delete from pdfs where user_id=$1 and id=$2`, u.ID, id); err != nil {
		oops(c, err)
		return
	}
	c.Status(204)
}

func (a *App) clearData(c *gin.Context, u User) error {
	var ids []string
	if err := a.db.SelectContext(c, &ids, `select id from pdfs where user_id=$1`, u.ID); err != nil {
		return err
	}
	for _, id := range ids {
		if err := a.blobs.Delete(c, key(u.ID, id)); err != nil {
			return err
		}
	}
	_, err := a.db.ExecContext(c, `with d as (delete from docs where user_id=$1) delete from pdfs where user_id=$1`, u.ID)
	return err
}

func (a *App) deleteData(c *gin.Context) {
	if err := a.clearData(c, user(c)); err != nil {
		oops(c, err)
		return
	}
	c.Status(204)
}

// deleteMe は退会。先に契約を止める。止められなければ消さない（消えた後も引き落とされるのを防ぐ）
func (a *App) deleteMe(c *gin.Context) {
	u := user(c)
	if u.Customer.Valid && a.cfg.StripeKey != "" {
		subs, err := a.stripe.subscriptions(c, u.Customer.String)
		if err != nil {
			oops(c, err)
			return
		}
		for _, s := range subs {
			if s.Status == "canceled" || s.Status == "incomplete_expired" {
				continue
			}
			if err = a.stripe.cancel(c, s.ID); err != nil {
				oops(c, err)
				return
			}
		}
	}
	if err := a.clearData(c, u); err != nil {
		oops(c, err)
		return
	}
	if _, err := a.db.ExecContext(c, `delete from users where id=$1`, u.ID); err != nil {
		oops(c, err)
		return
	}
	c.Status(204)
}

// ---- 支払い ----

func (a *App) postCheckout(c *gin.Context) {
	var q struct{ Plan string }
	if a.cfg.StripeKey == "" || c.ShouldBindJSON(&q) != nil {
		fail(c, 400, "badRequest")
		return
	}
	p := a.cfg.plan(q.Plan)
	if p.Price == "" {
		fail(c, 400, "badRequest")
		return
	}
	u := user(c)
	cus := u.Customer.String
	if !u.Customer.Valid {
		var err error
		if cus, err = a.stripe.customer(c, u.ID, u.Email); err != nil {
			oops(c, err)
			return
		}
		if _, err = a.db.ExecContext(c, `update users set stripe_customer=$2 where id=$1`, u.ID, cus); err != nil {
			oops(c, err)
			return
		}
	}
	// 二重に契約させない。続いている契約があれば、変更の画面に回す
	subs, err := a.stripe.subscriptions(c, cus)
	if err != nil {
		oops(c, err)
		return
	}
	trial := a.cfg.TrialDays
	if u.TrialUsed || len(subs) > 0 {
		trial = 0
	}
	var link string
	if slices.ContainsFunc(subs, Subscription.live) {
		link, err = a.stripe.portal(c, cus, a.cfg.AppURL)
	} else {
		link, err = a.stripe.checkout(c, cus, p, trial, a.cfg.AppURL)
	}
	if err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"url": link})
}

func (a *App) postPortal(c *gin.Context) {
	u := user(c)
	if !u.Customer.Valid {
		fail(c, 400, "badRequest")
		return
	}
	link, err := a.stripe.portal(c, u.Customer.String, a.cfg.AppURL)
	if err != nil {
		oops(c, err)
		return
	}
	c.JSON(200, gin.H{"url": link})
}

// webhook は、契約が変わったという Stripe からの知らせ。
// 知らせは前後したり重なったりするので、中身は信じず、いまの契約を Stripe に聞き直して合わせる。
func (a *App) webhook(c *gin.Context) {
	b, err := io.ReadAll(http.MaxBytesReader(c.Writer, c.Request.Body, 1<<20))
	if err != nil || a.cfg.StripeWebhook == "" || checkSignature(b, c.GetHeader("Stripe-Signature"), a.cfg.StripeWebhook, time.Now()) != nil {
		fail(c, 400, "signature")
		return
	}
	var ev struct {
		Type string
		Data struct{ Object struct{ Customer string } }
	}
	if json.Unmarshal(b, &ev) != nil {
		fail(c, 400, "badRequest")
		return
	}
	if strings.HasPrefix(ev.Type, "customer.subscription.") && ev.Data.Object.Customer != "" {
		if err = a.refreshPlan(c, ev.Data.Object.Customer); err != nil {
			oops(c, err) // 500 を返すと、Stripe が後でもう一度知らせる
			return
		}
	}
	c.JSON(200, gin.H{"ok": true})
}

func (a *App) refreshPlan(c *gin.Context, customer string) error {
	subs, err := a.stripe.subscriptions(c, customer)
	if err != nil {
		return err
	}
	best := a.cfg.Plans[0]
	var sub sql.NullString
	for _, s := range subs {
		if !s.live() {
			continue
		}
		for _, it := range s.Items.Data {
			for _, p := range a.cfg.Plans {
				if p.Price != "" && p.Price == it.Price.ID && p.Bytes > best.Bytes {
					best, sub = p, sql.NullString{String: s.ID, Valid: true}
				}
			}
		}
	}
	_, err = a.db.ExecContext(c, `update users set plan=$2, stripe_subscription=$3, trial_used = trial_used or $4 where stripe_customer=$1`,
		customer, best.ID, sub, len(subs) > 0)
	return err
}
