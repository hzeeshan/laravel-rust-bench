// Package chirps is laravel-rust's src/http/handlers/chirps.rs.
package chirps

import (
	"go.laravel.com/model"
	"go.laravel.com/web"

	"app/models"
)

// Index returns 50 chirps a page, newest first, each with its author:
// Chirp::query().with(Chirp::author).order_by(Chirp::id.desc()).paginate(50)
func Index(r *web.Request) *web.Response {
	chirps, err := model.Query[models.Chirp]().
		With("author").
		OrderByDesc("id").
		Paginate(r, r.Page(50))
	if err != nil {
		return web.Fail(err)
	}

	return web.JSON(chirps)
}

// Show returns the chirp in the route (404 when there is none) with its
// author, loaded by a second query as chirp.load(Chirp::author) does.
func Show(r *web.Request) *web.Response {
	chirp, err := model.Query[models.Chirp]().
		With("author").
		FromRoute(r, "chirp")
	if err != nil {
		return web.Fail(err)
	}

	return web.JSON(chirp)
}
