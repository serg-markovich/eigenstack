"""Example product for `tests/stack.sh product`. Fake data only.

api      POST /items stores a row in PostgreSQL, a file in /uploads and a job in Redis; GET /items counts; GET /healthz is the health check.
         With BROKEN=1 it ends right after the start, like a failed migration
worker   takes the jobs and marks the rows as done
"""
import http.server
import os
import socket
import sys
import urllib.parse

import pg8000.native


def database():
    url = urllib.parse.urlsplit(os.environ["DATABASE_URL"])
    return pg8000.native.Connection(url.username, host=url.hostname, database=url.path[1:], password=url.password, timeout=10)


def redis(*words, timeout=5):
    url = urllib.parse.urlsplit(os.environ["REDIS_URL"])
    with socket.create_connection((url.hostname, url.port), timeout=timeout) as s:
        s.sendall(b"*%d\r\n" % len(words) + b"".join(b"$%d\r\n%s\r\n" % (len(w), w) for w in (str(w).encode() for w in words)))
        return s.makefile("rb").readline() if words[0] != "BLPOP" else s.recv(4096)


def ping():
    database().close()
    if redis("PING") != b"+PONG\r\n":
        sys.exit("no answer from Redis")


class Api(http.server.BaseHTTPRequestHandler):
    def answer(self, text):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(text.encode())

    def do_GET(self):
        if self.path == "/healthz":
            ping()
            return self.answer("ok")
        if self.path != "/items":
            return self.send_error(404)
        db = database()
        rows, done = db.run("select count(*), count(*) filter (where done) from items")[0]
        db.close()
        self.answer("rows=%d done=%d files=%d" % (rows, done, len(os.listdir("/uploads"))))

    def do_POST(self):
        name = self.rfile.read(int(self.headers["Content-Length"])).decode()
        db = database()
        number = db.run("insert into items (name) values (:n) returning id", n=name)[0][0]
        db.close()
        with open("/uploads/%d" % number, "w") as f:
            f.write(name)
        redis("RPUSH", "jobs", number)
        self.answer(str(number))


def api():
    if os.environ.get("BROKEN"):
        sys.exit("migration failed")
    ping()      # like many products: no start without its database and Redis
    db = database()
    db.run("create table if not exists items (id serial primary key, name text, done boolean not null default false)")
    db.close()
    http.server.ThreadingHTTPServer(("", 8000), Api).serve_forever()


def worker():
    while True:
        job = redis("BLPOP", "jobs", 5, timeout=15)
        if job.startswith(b"*2"):
            db = database()
            db.run("update items set done = true where id = :i", i=int(job.split(b"\r\n")[4]))
            db.close()


{"api": api, "worker": worker}[sys.argv[1]]()
