// Package mysqlpatch is Laravel Go v0.1.1's MySQL driver setup
// (go.laravel.com/db/mysql, driver.Open) with two fixes. Nothing else
// changes: same defaults, same pool settings, same error handling.
//
//  1. A Unix socket. The stock driver always dials TCP. On bench-vps, MySQL
//     runs on the same box and Laravel Rust and PHP reach it over its socket,
//     so Go must too. With a socket option in DATABASE_URL, such as
//     mysql://bench:secret@localhost/chirper_go?socket=/var/run/mysqld/mysqld.sock,
//     this driver dials the socket.
//
//  2. The TLS server name. The stock driver parses the URL's options before it
//     knows the host. go-sql-driver then fills in its default address,
//     127.0.0.1:3306, and with tls=true it takes the TLS server name from it.
//     Setting the real host afterwards does not change the name, so tls=true
//     checks a remote server's certificate against 127.0.0.1 and fails. This
//     driver sets the server name to the URL's host.
package mysqlpatch

import (
	"database/sql"
	"fmt"
	"net"
	"net/url"
	"strings"
	"time"

	driverpkg "github.com/go-sql-driver/mysql"

	"go.laravel.com/db"
	"go.laravel.com/db/mysql"
)

// Driver handles mysql:// and mariadb:// URLs.
var Driver db.Driver = driver{}

type driver struct{}

func (driver) Schemes() []string            { return mysql.Driver.Schemes() }
func (driver) Failure(err error) db.Failure { return mysql.Driver.Failure(err) }
func (driver) Code(err error) string        { return mysql.Driver.Code(err) }

// Open is go.laravel.com/db/mysql v0.1.1's Open; the two changes are marked.
func (driver) Open(cfg db.Config) (*sql.DB, db.Dialect, error) {
	u, err := url.Parse(cfg.URL)
	if err != nil {
		return mysql.Driver.Open(cfg) // reports the error as the stock driver does
	}
	query := u.Query()
	socket := query.Get("socket") // change 1
	query.Del("socket")

	params := url.Values{"parseTime": {"true"}, "loc": {"UTC"}, "time_zone": {"'+00:00'"}, "clientFoundRows": {"true"}}
	for key, values := range query {
		params[key] = values
	}
	config, err := driverpkg.ParseDSN("/?" + params.Encode())
	if err != nil {
		return nil, 0, fmt.Errorf("db: the MySQL URL's options aren't valid: %w", err)
	}
	if socket != "" { // change 1
		config.Net, config.Addr = "unix", socket
	} else {
		config.Net, config.Addr = "tcp", u.Host
		if u.Port() == "" {
			config.Addr = net.JoinHostPort(u.Hostname(), "3306")
		}
	}
	if config.TLS != nil && !config.TLS.InsecureSkipVerify { // change 2
		config.TLS.ServerName = u.Hostname()
	}
	config.DBName = strings.TrimPrefix(u.Path, "/")
	if u.User != nil {
		config.User = u.User.Username()
		config.Passwd, _ = u.User.Password()
	}
	if config.Timeout == 0 {
		config.Timeout = 10 * time.Second
	}
	connector, err := driverpkg.NewConnector(config)
	if err != nil {
		return nil, 0, err
	}
	pool := sql.OpenDB(cfg.WrapConnector(connector))
	cfg.Apply(pool)

	dialect := db.MySQL
	if strings.EqualFold(u.Scheme, "mariadb") {
		dialect = db.MariaDB
	}

	return pool, dialect, nil
}
