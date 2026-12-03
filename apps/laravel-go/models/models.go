// Package models holds laravel-rust's src/models/author.rs and chirp.rs.
// The timestamps are nullable there (Option<Timestamp>), so they are
// pointers here.
package models

import "time"

type Author struct {
	ID        int64      `json:"id"`
	Username  string     `json:"username"`
	CreatedAt *time.Time `json:"created_at"`
	UpdatedAt *time.Time `json:"updated_at"`
}

type Chirp struct {
	ID        int64      `json:"id"`
	Text      string     `json:"text"`
	AuthorID  int64      `json:"author_id"`
	CreatedAt *time.Time `json:"created_at"`
	UpdatedAt *time.Time `json:"updated_at"`

	Author *Author `json:"author,omitzero" model:"belongs_to"`
}
