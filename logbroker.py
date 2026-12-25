import os
import json
import time
import signal
import socket
import threading
import urllib.request
import urllib.parse
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = socket.gethostname()
DB_URL = os.environ["CLICKHOUSE_URL"]
DB_USER = os.environ.get("CLICKHOUSE_USER", "default")
DB_PASSWORD = os.environ.get("CLICKHOUSE_PASSWORD", "")

BUFFER = Path(os.environ.get("BUFFER_DIR", "/var/lib/logbroker"))
BUFFER.mkdir(parents=True, exist_ok=True)

ACTIVE = BUFFER / "active.jsonl"
LOCK = threading.Lock()
STOP = threading.Event()
LAST_FLUSH = 0


def sync_directory():
    fd = os.open(BUFFER, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def clickhouse(query, data=b""):
    url = DB_URL + "?" + urllib.parse.urlencode({
        "query": query,
        "wait_end_of_query": "1",
        "async_insert": "0"
    })

    request = urllib.request.Request(
        url, data=data,
        headers={
            "X-ClickHouse-User": DB_USER,
            "X-ClickHouse-Key": DB_PASSWORD
        }
    )

    with urllib.request.urlopen(request, timeout=5) as response:
        return response.read().decode()


def save_log(row):
    with LOCK:
        with ACTIVE.open("ab") as file:
            file.write(
                (json.dumps(row, ensure_ascii=False) + "\n").encode()
            )
            file.flush()
            os.fsync(file.fileno())

        sync_directory()


def flush():
    global LAST_FLUSH

    time.sleep(max(0, 1 - (time.monotonic() - LAST_FLUSH)))
    LAST_FLUSH = time.monotonic()

    with LOCK:
        if ACTIVE.exists() and ACTIVE.stat().st_size:
            ACTIVE.rename(BUFFER / f"pending-{time.time_ns()}.jsonl")
            sync_directory()

    files = sorted(BUFFER.glob("pending-*.jsonl"))

    if not files:
        return

    try:
        data = b"".join(file.read_bytes() for file in files)

        clickhouse(
            "INSERT INTO default.kek (a, b, backend) FORMAT JSONEachRow",
            data
        )

        for file in files:
            file.unlink()

        sync_directory()
        print(f"Batch inserted: {data.count(bytes([10]))} rows", flush=True)

    except Exception as error:
        print(f"Batch retained for retry: {error}", flush=True)


def worker():
    while not STOP.wait(1):
        flush()


class Handler(BaseHTTPRequestHandler):

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def reply(self, status, data):
        body = json.dumps(data).encode()

        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/healthcheck":
            self.reply(200, {
                "status": "ok",
                "backend": HOST
            })

        elif self.path == "/show_create_table":
            try:
                result = clickhouse("SHOW CREATE TABLE default.kek")
                self.reply(200, {"table": result})
            except Exception:
                self.reply(503, {"error": "Database unavailable"})

        else:
            self.reply(404, {"error": "Not found"})

    def do_POST(self):
        if self.path != "/write_log":
            self.reply(404, {"error": "Not found"})
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 65536:
                raise ValueError()

            payload = json.loads(self.rfile.read(length))

            row = {
                "a": int(payload["a"]),
                "b": str(payload["b"]),
                "backend": HOST
            }

            if not -2147483648 <= row["a"] <= 2147483647:
                raise ValueError()

        except (ValueError, KeyError, TypeError):
            self.reply(400, {"error": "Expected a and b"})
            return

        try:
            save_log(row)
        except OSError:
            self.reply(503, {"error": "Buffer unavailable"})
            return

        print(f"Log saved: {row}", flush=True)
        self.reply(200, {"status": "accepted", "backend": HOST})


def main():
    server = ThreadingHTTPServer(("0.0.0.0", 8000), Handler)
    server.daemon_threads = False

    thread = threading.Thread(target=worker)
    thread.start()

    def shutdown(signum, frame):
        threading.Thread(target=server.shutdown).start()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)

    try:
        server.serve_forever()
    finally:
        server.server_close()
        STOP.set()
        thread.join()
        flush()


if __name__ == "__main__":
    main()
