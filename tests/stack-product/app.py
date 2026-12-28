"""Example product for `tests/stack.sh product`. Fake data only.

api      POST /items stores a row in PostgreSQL, a file in /uploads and a job in Redis; GET /items counts; GET / is the health check
worker   takes the jobs and marks the rows as done
ping     exit 0 if PostgreSQL and Redis answer
"""
import http.server
import os
import socket
import sys

import pg8000.native


def database():
    return pg8000.native.Connection("app", host="app-db", database="app", password=os.environ["DB_PASSWORD"], timeout=10)


def redis(*words, timeout=5):
    with socket.create_connection(("app-redis", 6379), timeout=timeout) as s:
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
        if self.path == "/":
            ping()
            return self.answer("ok")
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


{"api": api, "worker": worker, "ping": ping}[sys.argv[1]]()
