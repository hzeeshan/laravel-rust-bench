// Package bootstrap is laravel-rust's src/app.rs: the API routes under
// /api/v1, a health route at /up, and the migrations. No web routes, no
// sessions, no views: the Rust app has none either.
package bootstrap

import (
	laravel "go.laravel.com"
	"go.laravel.com/db"

	"app/database/migrations"
	"app/mysqlpatch"
	"app/routes"
)

func Options() laravel.Options {
	return laravel.Options{
		Routes: laravel.Routes{
			API:       routes.API,
			APIPrefix: "/api/v1",
			Health:    "/up",
		},

		// Laravel Go's MySQL driver with two fixes: Unix sockets, and the
		// TLS server name (see mysqlpatch)
		Drivers:    []db.Driver{mysqlpatch.Driver},
		Migrations: migrations.All,
	}
}
