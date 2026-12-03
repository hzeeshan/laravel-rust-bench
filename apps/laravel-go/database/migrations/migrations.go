// Package migrations is laravel-rust's database/migrations. The Rust app
// creates both tables in one migration. Laravel Go's docs ask for one table
// change per migration on MySQL (DDL commits implicitly), so there are two.
// The tables come out the same.
package migrations

import (
	"context"
	"fmt"

	"go.laravel.com/db"
	"go.laravel.com/schema"
)

var All = []db.Migration{
	{Name: "2026_11_17_000000_create_authors_table", Run: createAuthorsTable},
	{Name: "2026_11_17_000001_create_chirps_table", Run: createChirpsTable},
	{Name: "2026_11_17_000002_seed_chirper_data", Run: seedChirperData},
}

func createAuthorsTable(ctx context.Context) error {
	return schema.Create(ctx, "authors", func(table *schema.Blueprint) {
		table.ID()
		table.String("username")
		table.Timestamps()
	})
}

func createChirpsTable(ctx context.Context) error {
	return schema.Create(ctx, "chirps", func(table *schema.Blueprint) {
		table.ID()
		table.String("text")
		table.ForeignID("author_id").Constrained()
		table.Timestamps()
	})
}

// seedChirperData inserts the official dataset: 10 authors and 200 chirps,
// one row per insert as the Rust migration does.
func seedChirperData(ctx context.Context) error {
	const timestamp = "2026-01-01 00:00:00"

	for id := int64(1); id <= 10; id++ {
		err := db.Table("authors").Insert(ctx, db.Values{
			"id":         id,
			"username":   fmt.Sprintf("author%d", id),
			"created_at": timestamp,
			"updated_at": timestamp,
		})
		if err != nil {
			return err
		}
	}

	for id := int64(1); id <= 200; id++ {
		err := db.Table("chirps").Insert(ctx, db.Values{
			"id":         id,
			"text":       fmt.Sprintf("Chirp %d", id),
			"author_id":  (id-1)%10 + 1,
			"created_at": timestamp,
			"updated_at": timestamp,
		})
		if err != nil {
			return err
		}
	}

	return nil
}
