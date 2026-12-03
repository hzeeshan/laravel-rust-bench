// Package routes is laravel-rust's src/routes/api.rs.
package routes

import (
	"go.laravel.com/config"
	"go.laravel.com/routing"

	"app/handlers/chirps"
)

func API(route *routing.Router, cfg *config.Config) {
	route.Get("/chirps", chirps.Index)
	route.Get("/chirps/{chirp}", chirps.Show)
}
