package main

import (
	"context"
	"crypto/rsa"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"slices"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

type Identity struct{ Sub, Email string }

// Verifier は、Google の ID トークンが本物で、このアプリ宛てかを確かめる
type Verifier interface {
	Verify(ctx context.Context, token string) (Identity, error)
}

type googleVerifier struct {
	clients []string
	url     string
	mu      sync.Mutex
	keys    map[string]*rsa.PublicKey
	at      time.Time
}

func newGoogleVerifier(clients []string) *googleVerifier {
	return &googleVerifier{clients: clients, url: "https://www.googleapis.com/oauth2/v3/certs"}
}

func (g *googleVerifier) key(ctx context.Context, kid string) (*rsa.PublicKey, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	k := g.keys[kid]
	if k != nil && time.Since(g.at) < time.Hour {
		return k, nil
	}
	// 知らない鍵の番号を送り続けられても、Google に聞きに行くのは 1 分に 1 回まで
	if time.Since(g.at) < time.Minute {
		return nil, errors.New("鍵がありません")
	}
	q, _ := http.NewRequestWithContext(ctx, "GET", g.url, nil)
	r, err := httpClient.Do(q)
	if err != nil {
		return nil, err
	}
	defer r.Body.Close()
	var j struct{ Keys []struct{ Kid, N, E string } }
	if r.StatusCode != 200 {
		return nil, fmt.Errorf("Google の鍵: %d", r.StatusCode)
	}
	if err = json.NewDecoder(r.Body).Decode(&j); err != nil {
		return nil, err
	}
	g.keys, g.at = map[string]*rsa.PublicKey{}, time.Now()
	for _, k := range j.Keys {
		n, e1 := base64.RawURLEncoding.DecodeString(k.N)
		e, e2 := base64.RawURLEncoding.DecodeString(k.E)
		if e1 == nil && e2 == nil {
			g.keys[k.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: int(new(big.Int).SetBytes(e).Int64())}
		}
	}
	if k = g.keys[kid]; k == nil {
		return nil, errors.New("鍵がありません")
	}
	return k, nil
}

func (g *googleVerifier) Verify(ctx context.Context, token string) (Identity, error) {
	c := struct {
		jwt.RegisteredClaims
		Email    string `json:"email"`
		Verified bool   `json:"email_verified"`
	}{}
	_, err := jwt.ParseWithClaims(token, &c, func(t *jwt.Token) (any, error) {
		kid, _ := t.Header["kid"].(string)
		return g.key(ctx, kid)
	}, jwt.WithValidMethods([]string{"RS256"}), jwt.WithExpirationRequired(), jwt.WithLeeway(time.Minute))
	if err != nil {
		return Identity{}, err
	}
	if c.Issuer != "https://accounts.google.com" && c.Issuer != "accounts.google.com" {
		return Identity{}, errors.New("発行元が違います")
	}
	if !slices.ContainsFunc(c.Audience, func(a string) bool { return slices.Contains(g.clients, a) }) {
		return Identity{}, errors.New("このアプリ宛てではありません")
	}
	if c.Subject == "" || !c.Verified {
		return Identity{}, errors.New("メールアドレスが確認されていません")
	}
	return Identity{c.Subject, c.Email}, nil
}
