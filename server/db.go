package main

import (
	"github.com/jmoiron/sqlx"
	_ "github.com/lib/pq"
)

// 足すときは末尾に書く（上から順に、まだの分だけ流す）
var migrations = []string{`
create table users (
  id bigserial primary key,
  google_sub text not null unique,
  email text not null,
  plan text not null default 'free',
  stripe_customer text unique,
  stripe_subscription text,
  trial_used boolean not null default false,
  created_at timestamptz not null default now()
);
create table sessions (
  token_hash bytea primary key,
  user_id bigint not null references users(id) on delete cascade,
  expires_at timestamptz not null
);
create index on sessions(user_id);
create table docs (
  user_id bigint not null references users(id) on delete cascade,
  id text not null,
  mod bigint not null,
  deleted boolean not null default false,
  body bytea not null,
  primary key (user_id, id)
);
create table pdfs (
  user_id bigint not null references users(id) on delete cascade,
  id text not null,
  size bigint not null,
  ready boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (user_id, id)
);`}

func openDB(url string) (*sqlx.DB, error) {
	db, err := sqlx.Connect("postgres", url)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(10)
	return db, migrate(db)
}

func migrate(db *sqlx.DB) error {
	tx, err := db.Beginx()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	// 2 台同時に起動しても 1 台だけが流す
	if _, err = tx.Exec(`select pg_advisory_xact_lock(727274)`); err != nil {
		return err
	}
	if _, err = tx.Exec(`create table if not exists schema_version (v int not null)`); err != nil {
		return err
	}
	var v int
	if err = tx.Get(&v, `select coalesce(max(v),0) from schema_version`); err != nil {
		return err
	}
	for ; v < len(migrations); v++ {
		if _, err = tx.Exec(migrations[v]); err != nil {
			return err
		}
		if _, err = tx.Exec(`insert into schema_version values ($1)`, v+1); err != nil {
			return err
		}
	}
	return tx.Commit()
}
