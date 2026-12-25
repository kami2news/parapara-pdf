package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
)

type fakeGoogle struct{}

func (fakeGoogle) Verify(_ context.Context, t string) (Identity, error) {
	if s, ok := strings.CutPrefix(t, "ok-"); ok {
		return Identity{s, s + "@example.com"}, nil
	}
	return Identity{}, errors.New("だめ")
}

type fakeBlobs struct {
	mu sync.Mutex
	m  map[string]int64
}

func (f *fakeBlobs) PutURL(_ context.Context, k string, n int64) (string, error) {
	return fmt.Sprintf("put:%s:%d", k, n), nil
}
func (f *fakeBlobs) GetURL(_ context.Context, k string) (string, error) { return "get:" + k, nil }
func (f *fakeBlobs) Size(_ context.Context, k string) (int64, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if n, ok := f.m[k]; ok {
		return n, nil
	}
	return -1, nil
}
func (f *fakeBlobs) Delete(_ context.Context, k string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	delete(f.m, k)
	return nil
}

type env2 struct {
	t     *testing.T
	a     *App
	h     http.Handler
	blobs *fakeBlobs
	subs  []map[string]any // Stripe が返す契約
	calls []string
	forms []string
	down  bool
}

func setup(t *testing.T) *env2 {
	url := os.Getenv("TEST_DATABASE_URL")
	if url == "" {
		t.Skip("TEST_DATABASE_URL がないので飛ばします")
	}
	gin.SetMode(gin.TestMode)
	db, err := openDB(url)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	db.MustExec(`truncate users restart identity cascade`)
	e := &env2{t: t, blobs: &fakeBlobs{m: map[string]int64{}}}
	st := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = r.ParseForm()
		e.calls = append(e.calls, r.Method+" "+r.URL.Path)
		e.forms = append(e.forms, r.PostForm.Encode())
		if e.down {
			w.WriteHeader(500)
			return
		}
		switch {
		case r.URL.Path == "/v1/customers":
			fmt.Fprint(w, `{"id":"cus_1"}`)
		case r.URL.Path == "/v1/subscriptions":
			_ = json.NewEncoder(w).Encode(map[string]any{"data": e.subs})
		default:
			fmt.Fprint(w, `{"id":"x","url":"https://stripe.example`+r.URL.Path+`"}`)
		}
	}))
	t.Cleanup(st.Close)
	cfg := Config{Origins: []string{"https://app.example"}, AppURL: "https://app.example/", StripeKey: "sk", StripeWebhook: "wh", TrialDays: 90,
		Plans: []Plan{{ID: "free", Bytes: 1000}, {ID: "basic", Bytes: 5000, Price: "p_b"}, {ID: "premium", Bytes: 9000, Price: "p_p"}}}
	e.a = &App{cfg: cfg, db: db, google: fakeGoogle{}, blobs: e.blobs, stripe: Stripe{"sk", st.URL}, login: &limiter{max: 100}}
	e.h = e.a.router()
	return e
}

func (e *env2) do(tok, method, path string, body any) (int, map[string]any) {
	e.t.Helper()
	b, _ := json.Marshal(body)
	r := httptest.NewRequest(method, path, bytes.NewReader(b))
	r.Header.Set("Content-Type", "application/json")
	if tok != "" {
		r.Header.Set("Authorization", "Bearer "+tok)
	}
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, r)
	var j map[string]any
	_ = json.Unmarshal(w.Body.Bytes(), &j)
	return w.Code, j
}

func (e *env2) want(code int, tok, method, path string, body any) map[string]any {
	e.t.Helper()
	got, j := e.do(tok, method, path, body)
	if got != code {
		e.t.Fatalf("%s %s: %d（%d のはず） %v", method, path, got, code, j)
	}
	return j
}

func (e *env2) in(name string) string {
	return e.want(200, "", "POST", "/v1/login", gin.H{"idToken": "ok-" + name})["session"].(string)
}

func doc(base, mod int64, s string) gin.H {
	return gin.H{"base": base, "mod": mod, "doc": gin.H{"t": s}}
}

func (e *env2) pdf(tok string, u int, id string, size int64) {
	e.t.Helper()
	e.want(200, tok, "POST", "/v1/pdfs/"+id, gin.H{"size": size})
	e.blobs.m[fmt.Sprintf("u%d/%s.pdf", u, id)] = size
	e.want(200, tok, "POST", "/v1/pdfs/"+id+"/done", nil)
}

// 試験中は、決めた人だけが入れる
func TestOnlyEmails(t *testing.T) {
	e := setup(t)
	e.a.cfg.OnlyEmails = []string{"A@example.com"}
	e.in("a")
	if m := e.want(403, "", "POST", "/v1/login", gin.H{"idToken": "ok-b"}); m["error"] != "closed" {
		t.Fatal(m)
	}
}

func TestLogin(t *testing.T) {
	e := setup(t)
	e.want(401, "", "POST", "/v1/login", gin.H{"idToken": "bad"})
	e.want(401, "", "GET", "/v1/me", nil)
	e.want(401, "nope", "GET", "/v1/docs", nil)
	s := e.in("a")
	if m := e.want(200, s, "GET", "/v1/me", nil); m["email"] != "a@example.com" || m["plan"] != "free" || m["trial"] != true {
		t.Fatal(m)
	}
	e.want(204, s, "POST", "/v1/logout", nil)
	e.want(401, s, "GET", "/v1/me", nil)
	s = e.in("a")
	e.a.db.MustExec(`update sessions set expires_at=now()-interval '1 second'`)
	e.want(401, s, "GET", "/v1/me", nil)
}

func TestOthersDataIsInvisible(t *testing.T) {
	e := setup(t)
	a, b := e.in("a"), e.in("b")
	e.want(200, a, "PUT", "/v1/docs/d1", doc(0, 5, "秘密"))
	e.pdf(a, 1, "p1", 100)
	if j := e.want(200, b, "GET", "/v1/docs", nil); len(j["docs"].([]any)) != 0 {
		t.Fatal(j)
	}
	e.want(404, b, "GET", "/v1/docs/d1", nil)
	e.want(404, b, "GET", "/v1/pdfs/p1", nil)
	e.want(204, b, "DELETE", "/v1/pdfs/p1", nil)
	e.want(204, b, "DELETE", "/v1/data", nil)
	e.want(200, a, "GET", "/v1/docs/d1", nil)
	if j := e.want(200, a, "GET", "/v1/pdfs/p1", nil); j["url"] != "get:u1/p1.pdf" {
		t.Fatal(j)
	}
	// 他人の場所を指す名前は受け付けない
	e.want(404, b, "POST", "/v1/pdfs/..%2Fu1%2Fp1", gin.H{"size": 1})
}

func TestDocConflict(t *testing.T) {
	e := setup(t)
	s := e.in("a")
	e.want(200, s, "PUT", "/v1/docs/d", doc(0, 5, "1"))
	e.want(409, s, "PUT", "/v1/docs/d", doc(0, 6, "2"))
	e.want(200, s, "PUT", "/v1/docs/d", doc(5, 7, "3"))
	e.want(200, s, "PUT", "/v1/docs/d", gin.H{"base": 7, "mod": 9, "deleted": true})
	e.want(404, s, "GET", "/v1/docs/d", nil)
	j := e.want(200, s, "GET", "/v1/docs", nil)["docs"].([]any)[0].(map[string]any)
	if j["deleted"] != true || j["mod"] != 9.0 {
		t.Fatal(j)
	}
	// 同時に来ても、通るのは 1 つだけ
	var wg sync.WaitGroup
	var mu sync.Mutex
	ok := 0
	for i := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if c, _ := e.do(s, "PUT", "/v1/docs/d", doc(9, int64(20+i), "x")); c == 200 {
				mu.Lock()
				ok++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if ok != 1 {
		t.Fatalf("%d 件通った", ok)
	}
}

func TestQuota(t *testing.T) {
	e := setup(t)
	s := e.in("a")
	e.pdf(s, 1, "p1", 600)
	e.want(402, s, "POST", "/v1/pdfs/p2", gin.H{"size": 500})
	e.want(200, s, "POST", "/v1/pdfs/p2", gin.H{"size": 400}) // 上げている途中も数える
	e.want(402, s, "POST", "/v1/pdfs/p3", gin.H{"size": 10})
	e.want(402, s, "PUT", "/v1/docs/d", doc(0, 1, "あふれる"))
	e.want(413, s, "POST", "/v1/pdfs/p4", gin.H{"size": maxPDF + 1})
	e.want(409, s, "POST", "/v1/pdfs/p2/done", nil) // まだ届いていない
	e.blobs.m["u1/p2.pdf"] = 9999                   // 申告と違う大きさ
	e.want(409, s, "POST", "/v1/pdfs/p2/done", nil)
	e.want(204, s, "DELETE", "/v1/pdfs/p1", nil)
	e.want(200, s, "PUT", "/v1/docs/d", doc(0, 1, "入る"))
}

func (e *env2) hook(typ string) int {
	b := []byte(`{"type":"` + typ + `","data":{"object":{"customer":"cus_1"}}}`)
	return e.hookRaw(b, "wh", time.Now())
}

func (e *env2) hookRaw(b []byte, secret string, at time.Time) int {
	m := hmac.New(sha256.New, []byte(secret))
	fmt.Fprintf(m, "%d.%s", at.Unix(), b)
	r := httptest.NewRequest("POST", "/v1/stripe/webhook", bytes.NewReader(b))
	r.Header.Set("Stripe-Signature", fmt.Sprintf("t=%d,v1=%s", at.Unix(), hex.EncodeToString(m.Sum(nil))))
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, r)
	return w.Code
}

func sub(id, status, price string) map[string]any {
	return map[string]any{"id": id, "customer": "cus_1", "status": status, "items": gin.H{"data": []any{gin.H{"price": gin.H{"id": price}}}}}
}

func TestPlan(t *testing.T) {
	e := setup(t)
	s := e.in("a")
	e.want(400, s, "POST", "/v1/checkout", gin.H{"plan": "free"})
	e.want(400, s, "POST", "/v1/checkout", gin.H{"plan": "なし"})
	if j := e.want(200, s, "POST", "/v1/checkout", gin.H{"plan": "basic"}); !strings.Contains(j["url"].(string), "/v1/checkout/sessions") {
		t.Fatal(j)
	}
	if f := e.forms[len(e.forms)-1]; !strings.Contains(f, "trial_period_days%5D=90") || !strings.Contains(f, "p_b") {
		t.Fatal(f)
	}
	plan := func() any { return e.want(200, s, "GET", "/v1/me", nil)["plan"] }
	if plan() != "free" {
		t.Fatal("支払いの前に有料になった")
	}
	e.subs = []map[string]any{sub("s1", "trialing", "p_b")}
	if e.hook("customer.subscription.created") != 200 || plan() != "basic" {
		t.Fatal(plan())
	}
	// 続いている契約があれば、もう 1 つ契約させず、変更の画面へ
	if j := e.want(200, s, "POST", "/v1/checkout", gin.H{"plan": "premium"}); !strings.Contains(j["url"].(string), "billing_portal") {
		t.Fatal(j)
	}
	e.pdf(s, 1, "big", 4000)
	e.subs = []map[string]any{sub("s1", "canceled", "p_b")}
	if e.hook("customer.subscription.deleted") != 200 || plan() != "free" {
		t.Fatal(plan())
	}
	// 無料に戻っても、置いた物は消えず、取り出せる。新しくは置けない
	e.want(200, s, "GET", "/v1/pdfs/big", nil)
	e.want(402, s, "POST", "/v1/pdfs/more", gin.H{"size": 1})
	// 無料の期間は 1 回だけ
	e.want(200, s, "POST", "/v1/checkout", gin.H{"plan": "basic"})
	if f := e.forms[len(e.forms)-1]; strings.Contains(f, "trial_period_days") {
		t.Fatal(f)
	}
}

func TestWebhookIsVerified(t *testing.T) {
	e := setup(t)
	b := []byte(`{"type":"customer.subscription.created","data":{"object":{"customer":"cus_1"}}}`)
	if e.hookRaw(b, "うそ", time.Now()) != 400 || e.hookRaw(b, "wh", time.Now().Add(-time.Hour)) != 400 {
		t.Fatal("偽の知らせが通った")
	}
	e.down = true
	if e.hook("customer.subscription.updated") != 500 {
		t.Fatal("失敗したのに、済んだと答えた")
	}
}

func TestDeleteAccount(t *testing.T) {
	e := setup(t)
	s := e.in("a")
	e.pdf(s, 1, "p", 10)
	e.want(200, s, "POST", "/v1/checkout", gin.H{"plan": "basic"})
	e.subs = []map[string]any{sub("s1", "active", "p_b"), sub("s0", "canceled", "p_b")}
	e.down = true
	e.want(500, s, "DELETE", "/v1/me", nil)
	e.want(200, s, "GET", "/v1/me", nil) // 契約を止められないうちは消さない
	e.down = false
	e.want(204, s, "DELETE", "/v1/me", nil)
	if e.calls[len(e.calls)-1] != "DELETE /v1/subscriptions/s1" || len(e.blobs.m) != 0 {
		t.Fatal(e.calls, e.blobs.m)
	}
	e.want(401, s, "GET", "/v1/me", nil)
}

func TestCORS(t *testing.T) {
	e := setup(t)
	for o, want := range map[string]string{"https://app.example": "https://app.example", "https://evil.example": ""} {
		r := httptest.NewRequest("OPTIONS", "/v1/me", nil)
		r.Header.Set("Origin", o)
		w := httptest.NewRecorder()
		e.h.ServeHTTP(w, r)
		if g := w.Header().Get("Access-Control-Allow-Origin"); g != want {
			t.Fatal(o, g)
		}
	}
}

func TestGoogleToken(t *testing.T) {
	k, _ := rsa.GenerateKey(rand.Reader, 2048)
	other, _ := rsa.GenerateKey(rand.Reader, 2048)
	b := base64.RawURLEncoding
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprintf(w, `{"keys":[{"kid":"k","n":"%s","e":"%s"}]}`, b.EncodeToString(k.N.Bytes()), b.EncodeToString(big.NewInt(int64(k.E)).Bytes()))
	}))
	defer srv.Close()
	g := newGoogleVerifier([]string{"me"})
	g.url = srv.URL
	try := func(key *rsa.PrivateKey, change jwt.MapClaims) error {
		c := jwt.MapClaims{"iss": "https://accounts.google.com", "aud": "me", "sub": "1", "email": "a@b", "email_verified": true, "exp": time.Now().Add(time.Hour).Unix()}
		for n, v := range change {
			c[n] = v
		}
		tk := jwt.NewWithClaims(jwt.SigningMethodRS256, c)
		tk.Header["kid"] = "k"
		s, _ := tk.SignedString(key)
		_, err := g.Verify(context.Background(), s)
		return err
	}
	if err := try(k, nil); err != nil {
		t.Fatal(err)
	}
	for n, c := range map[string]jwt.MapClaims{"宛先": {"aud": "other"}, "発行元": {"iss": "x"}, "期限": {"exp": 1}, "未確認": {"email_verified": false}} {
		if try(k, c) == nil {
			t.Fatal(n, "が違うのに通った")
		}
	}
	if try(other, nil) == nil {
		t.Fatal("別の鍵で通った")
	}
}

func TestS3URL(t *testing.T) {
	s, err := newS3(Config{S3Endpoint: "https://acc.r2.cloudflarestorage.com", S3Bucket: "parapara", S3Key: "k", S3Secret: "s"})
	if err != nil {
		t.Fatal(err)
	}
	u, err := s.PutURL(context.Background(), "u1/p.pdf", 123)
	if err != nil || !strings.Contains(u, "content-length") || !strings.HasPrefix(u, "https://") {
		t.Fatal(u, err)
	}
	t.Log(strings.Split(u, "?")[0])
}

// Railway の置き場は、名前がアドレスの頭に付く
func TestS3Virtual(t *testing.T) {
	s, err := newS3(Config{S3Endpoint: "https://storage.railway.app", S3Bucket: "parapara", S3Key: "k", S3Secret: "s", S3Virtual: true})
	if err != nil {
		t.Fatal(err)
	}
	u, err := s.PutURL(context.Background(), "u1/p.pdf", 123)
	if err != nil || !strings.HasPrefix(u, "https://parapara.storage.railway.app/u1/p.pdf?") {
		t.Fatal(u, err)
	}
}

// TestServe は、アプリ側の通しテストの相手をする（E2E_ADDR があるときだけ）。Google と置き場だけを代わりの物にする
func TestServe(t *testing.T) {
	addr := os.Getenv("E2E_ADDR")
	if addr == "" {
		t.Skip("E2E_ADDR がないので飛ばします")
	}
	e := setup(t)
	for k, v := range map[string]string{"GOOGLE_CLIENT_IDS": "x", "S3_ENDPOINT": "x", "S3_BUCKET": "x", "S3_ACCESS_KEY_ID": "x", "S3_SECRET_ACCESS_KEY": "x", "DATABASE_URL": "x"} {
		t.Setenv(k, v)
	}
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	e.a.cfg = cfg
	b := &httpBlobs{base: "http://" + addr + "/blob/", m: map[string][]byte{}}
	e.a.blobs = b
	mux := http.NewServeMux()
	mux.Handle("/blob/", b)
	mux.Handle("/", e.a.router())
	s := &http.Server{Addr: addr, Handler: mux}
	time.AfterFunc(3*time.Minute, func() { _ = s.Close() })
	_ = s.ListenAndServe()
}

type httpBlobs struct {
	base string
	mu   sync.Mutex
	m    map[string][]byte
}

func (h *httpBlobs) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h.mu.Lock()
	defer h.mu.Unlock()
	k := strings.TrimPrefix(r.URL.Path, "/blob/")
	if r.Header.Get("Authorization") != "" {
		w.WriteHeader(400) // ログインの印を置き場に渡してはいけない
		return
	}
	if r.Method == "PUT" {
		var b bytes.Buffer
		_, _ = b.ReadFrom(r.Body)
		h.m[k] = b.Bytes()
		return
	}
	_, _ = w.Write(h.m[k])
}
func (h *httpBlobs) PutURL(_ context.Context, k string, _ int64) (string, error) {
	return h.base + k, nil
}
func (h *httpBlobs) GetURL(_ context.Context, k string) (string, error) { return h.base + k, nil }
func (h *httpBlobs) Size(_ context.Context, k string) (int64, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if b, ok := h.m[k]; ok {
		return int64(len(b)), nil
	}
	return -1, nil
}
func (h *httpBlobs) Delete(_ context.Context, k string) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.m, k)
	return nil
}
