package storage

import (
	"context"
	"database/sql"
	"fmt"
	"strings"

	_ "modernc.org/sqlite"
)

// SQLite is the self-hosted default storage.DB implementation: a local file,
// zero external dependency. See db.go for why this exists alongside a future
// D1 implementation.
//
// Writes go through one dedicated connection (SQLite allows only one writer at
// a time); reads have their own small pool. WAL makes reads concurrent with a
// write transaction, but that only helps if reads do not queue behind the
// writer for a Go connection: the materializer and pullsync can hold a
// multi-thousand-row transaction for seconds, and sharing one connection made
// plain GETs wait for it (measured as multi-second /stream-preferences/config
// latency and 10 s client timeouts).
type SQLite struct {
	db   *sql.DB
	read *sql.DB
}

// dsnWith appends driver query parameters to path, keeping any query it
// already carries.
func dsnWith(path, query string) string {
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	return path + sep + query
}

// Open opens (creating if needed) a SQLite database at path.
func Open(path string) (*SQLite, error) {
	db, err := sql.Open("sqlite", dsnWith(path,
		"_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)&_pragma=journal_mode(WAL)"))
	if err != nil {
		return nil, fmt.Errorf("storage: open sqlite: %w", err)
	}
	db.SetMaxOpenConns(1)

	for _, pragma := range []string{
		// A second process on the same file (`server reset-password` run
		// beside a live server) waits for the lock instead of failing at once.
		"PRAGMA busy_timeout = 5000",
		"PRAGMA foreign_keys = ON",
		"PRAGMA journal_mode = WAL",
	} {
		if _, err := db.Exec(pragma); err != nil {
			db.Close()
			return nil, fmt.Errorf("storage: %s: %w", pragma, err)
		}
	}

	read, err := sql.Open("sqlite", dsnWith(path, "_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)&_pragma=query_only(1)"))
	if err != nil {
		db.Close()
		return nil, fmt.Errorf("storage: open sqlite reader: %w", err)
	}
	read.SetMaxOpenConns(4)
	var one int
	if err := read.QueryRow("SELECT 1").Scan(&one); err != nil {
		read.Close()
		db.Close()
		return nil, fmt.Errorf("storage: open sqlite reader: %w", err)
	}

	return &SQLite{db: db, read: read}, nil
}

func (s *SQLite) Exec(ctx context.Context, query string, args ...any) error {
	_, err := s.db.ExecContext(ctx, query, args...)
	return err
}

func (s *SQLite) Query(ctx context.Context, dest any, query string, args ...any) error {
	rows, err := s.read.QueryContext(ctx, query, args...)
	if err != nil {
		return err
	}
	return scanRows(rows, dest)
}

// Transact implements DB.Transact with a real SQLite transaction.
func (s *SQLite) Transact(ctx context.Context, fn func(tx DB) error) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	if err := fn(sqlTx{tx}); err != nil {
		tx.Rollback()
		return err
	}
	return tx.Commit()
}

// sqlTx is the DB view of an open transaction.
type sqlTx struct{ tx *sql.Tx }

func (t sqlTx) Exec(ctx context.Context, query string, args ...any) error {
	_, err := t.tx.ExecContext(ctx, query, args...)
	return err
}

func (t sqlTx) Query(ctx context.Context, dest any, query string, args ...any) error {
	rows, err := t.tx.QueryContext(ctx, query, args...)
	if err != nil {
		return err
	}
	return scanRows(rows, dest)
}

// Transact on a transaction joins it (no nested transaction): fn runs in the
// enclosing one.
func (t sqlTx) Transact(ctx context.Context, fn func(tx DB) error) error { return fn(t) }

func (s *SQLite) Close() error {
	err := s.read.Close()
	if dbErr := s.db.Close(); err == nil {
		err = dbErr
	}
	return err
}
