package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

var httpClient = &http.Client{Timeout: 20 * time.Second}

type Subscription struct {
	ID       string `json:"id"`
	Customer string `json:"customer"`
	Status   string `json:"status"`
	Items    struct {
		Data []struct {
			Price struct {
				ID string `json:"id"`
			} `json:"price"`
		} `json:"data"`
	} `json:"items"`
}

// live は、有料の容量を使ってよい状態か。past_due は、Stripe が引き落としをやり直している間
func (s Subscription) live() bool {
	return s.Status == "active" || s.Status == "trialing" || s.Status == "past_due"
}

type Stripe struct{ key, base string }

func (s Stripe) call(ctx context.Context, method, path string, form url.Values, idem string, out any) error {
	q, err := http.NewRequestWithContext(ctx, method, s.base+path, strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	q.SetBasicAuth(s.key, "")
	q.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	if idem != "" {
		q.Header.Set("Idempotency-Key", idem)
	}
	r, err := httpClient.Do(q)
	if err != nil {
		return err
	}
	defer r.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	if r.StatusCode >= 300 {
		return fmt.Errorf("Stripe %s %s: %d %s", method, path, r.StatusCode, b)
	}
	return json.Unmarshal(b, out)
}

func (s Stripe) customer(ctx context.Context, userID int64, email string) (string, error) {
	var c struct{ ID string }
	id := strconv.FormatInt(userID, 10)
	err := s.call(ctx, "POST", "/v1/customers", url.Values{"email": {email}, "metadata[user_id]": {id}}, "customer-"+id, &c)
	return c.ID, err
}

func (s Stripe) checkout(ctx context.Context, customer string, p Plan, trialDays int, back string) (string, error) {
	f := url.Values{
		"mode": {"subscription"}, "customer": {customer},
		"line_items[0][price]": {p.Price}, "line_items[0][quantity]": {"1"},
		"success_url": {back + "?paid=1"}, "cancel_url": {back}, "locale": {"ja"},
	}
	if trialDays > 0 {
		f.Set("subscription_data[trial_period_days]", strconv.Itoa(trialDays))
	}
	var o struct{ URL string }
	err := s.call(ctx, "POST", "/v1/checkout/sessions", f, "", &o)
	return o.URL, err
}

func (s Stripe) portal(ctx context.Context, customer, back string) (string, error) {
	var o struct{ URL string }
	err := s.call(ctx, "POST", "/v1/billing_portal/sessions", url.Values{"customer": {customer}, "return_url": {back}}, "", &o)
	return o.URL, err
}

// subscriptions は、その人の続いている契約（新しい順）
func (s Stripe) subscriptions(ctx context.Context, customer string) ([]Subscription, error) {
	var o struct{ Data []Subscription }
	err := s.call(ctx, "GET", "/v1/subscriptions?status=all&limit=20&customer="+url.QueryEscape(customer), nil, "", &o)
	return o.Data, err
}

func (s Stripe) cancel(ctx context.Context, id string) error {
	var o struct{ ID string }
	return s.call(ctx, "DELETE", "/v1/subscriptions/"+url.PathEscape(id), nil, "", &o)
}

// checkSignature は、知らせが本当に Stripe から来たかを確かめる
func checkSignature(body []byte, header, secret string, now time.Time) error {
	var ts string
	var sigs []string
	for _, kv := range strings.Split(header, ",") {
		k, v, _ := strings.Cut(strings.TrimSpace(kv), "=")
		switch k {
		case "t":
			ts = v
		case "v1":
			sigs = append(sigs, v)
		}
	}
	t, err := strconv.ParseInt(ts, 10, 64)
	if err != nil {
		return errors.New("署名がありません")
	}
	if d := now.Sub(time.Unix(t, 0)); d > 5*time.Minute || d < -5*time.Minute {
		return errors.New("署名の時刻が古すぎます")
	}
	m := hmac.New(sha256.New, []byte(secret))
	m.Write([]byte(ts + "."))
	m.Write(body)
	want := m.Sum(nil)
	for _, s := range sigs {
		if got, err := hex.DecodeString(s); err == nil && hmac.Equal(got, want) {
			return nil
		}
	}
	return errors.New("署名が合いません")
}
