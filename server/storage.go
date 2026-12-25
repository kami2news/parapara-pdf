package main

import (
	"context"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"
)

// Blobs は PDF 本体の置き場。中身はサーバーを通さず、期限つきのアドレスで端末と直接やり取りする。
type Blobs interface {
	PutURL(ctx context.Context, key string, size int64) (string, error)
	GetURL(ctx context.Context, key string) (string, error)
	Size(ctx context.Context, key string) (int64, error) // なければ -1
	Delete(ctx context.Context, key string) error
}

type s3Blobs struct {
	c      *minio.Client
	bucket string
}

func newS3(c Config) (*s3Blobs, error) {
	u, err := url.Parse(c.S3Endpoint)
	if err != nil {
		return nil, err
	}
	// Railway の置き場は、置き場の名前をアドレスの頭に付ける形だけを受け付ける
	lookup := minio.BucketLookupPath
	if c.S3Virtual {
		lookup = minio.BucketLookupDNS
	}
	m, err := minio.New(u.Host, &minio.Options{
		Creds: credentials.NewStaticV4(c.S3Key, c.S3Secret, ""), Secure: u.Scheme == "https", Region: "auto", BucketLookup: lookup,
	})
	return &s3Blobs{m, c.S3Bucket}, err
}

func (s *s3Blobs) PutURL(ctx context.Context, key string, size int64) (string, error) {
	// 大きさも署名に入れる。申告より大きい物は置けない
	h := http.Header{"Content-Length": {strconv.FormatInt(size, 10)}, "Content-Type": {"application/pdf"}}
	u, err := s.c.PresignHeader(ctx, "PUT", s.bucket, key, time.Hour, nil, h)
	if err != nil {
		return "", err
	}
	return u.String(), nil
}

func (s *s3Blobs) GetURL(ctx context.Context, key string) (string, error) {
	u, err := s.c.PresignedGetObject(ctx, s.bucket, key, 10*time.Minute, nil)
	if err != nil {
		return "", err
	}
	return u.String(), nil
}

func (s *s3Blobs) Size(ctx context.Context, key string) (int64, error) {
	i, err := s.c.StatObject(ctx, s.bucket, key, minio.StatObjectOptions{})
	if err != nil {
		if minio.ToErrorResponse(err).StatusCode == 404 {
			return -1, nil
		}
		return 0, err
	}
	return i.Size, nil
}

func (s *s3Blobs) Delete(ctx context.Context, key string) error {
	return s.c.RemoveObject(ctx, s.bucket, key, minio.RemoveObjectOptions{})
}
