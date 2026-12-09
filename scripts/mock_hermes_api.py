#!/usr/bin/env python3
"""Mock of the Hermes API server's HTTP surface, for offline verification.

Implements the subset the watch app uses, with the same shapes Hermes uses:
  GET  /v1/models                    → model list (used for endpoint probing)
  POST /v1/chat/completions         → SSE stream of chat.completion.chunk
  POST /v1/runs                     → start a run ({ "input": "..." })
  GET  /v1/runs/{id}                → {run_id, status, last_event, output}
  POST /v1/runs/{id}/approval       → {choice: once|session|always|deny}

Every request is checked for the bearer key, and the mock prints what the
client actually sent so the harness can assert on it.
"""
import json
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EXPECTED_KEY = "test-key"
CHUNKS = ["Hello", ", sir", ". The watch", " is talking to Hermes", "."]

RUNS = {}
NORUNS = False


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    # -- helpers ---------------------------------------------------------
    def _json(self, payload, status=200):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorized(self):
        if self.headers.get("Authorization") != f"Bearer {EXPECTED_KEY}":
            self._json({"error": "unauthorized"}, 401)
            return False
        return True

    def _body(self):
        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length) if length else b"{}"
        try:
            return json.loads(raw)
        except json.JSONDecodeError:
            return {}

    # -- routes ----------------------------------------------------------
    def do_GET(self):
        if not self._authorized():
            return

        if self.path == "/v1/models":
            print("PROBE /v1/models", flush=True)
            self._json({"object": "list", "data": [{"id": "hermes-agent", "object": "model"}]})
            return

        if self.path.startswith("/v1/runs/"):
            run_id = self.path.split("/")[3]
            run = RUNS.get(run_id)
            if not run:
                self._json({"error": "unknown run"}, 404)
                return
            print(f"STATUS {run_id} -> {run['status']}", flush=True)
            self._json({"run_id": run_id, "status": run["status"],
                        "last_event": run["last_event"], "output": run.get("output")})
            return

        self._json({"error": "not found"}, 404)

    def do_POST(self):
        if not self._authorized():
            return

        if self.path == "/v1/chat/completions":
            return self._chat()

        if self.path == "/v1/runs":
            if NORUNS:
                # Simulates a server without the runs API, to exercise the
                # client's fallback to streaming chat.
                self._json({"error": "not found"}, 404)
                return
            body = self._body()
            prompt = body.get("input", "")
            run_id = "run-" + uuid.uuid4().hex[:8]
            RUNS[run_id] = {"status": "waiting_for_approval",
                            "last_event": "approval.request",
                            "prompt": prompt}
            print(f"RUN create {run_id} input={prompt!r}", flush=True)
            self._json({"id": run_id, "status": "waiting_for_approval"})
            return

        if self.path.startswith("/v1/runs/") and self.path.endswith("/approval"):
            run_id = self.path.split("/")[3]
            run = RUNS.get(run_id)
            if not run:
                self._json({"error": "unknown run"}, 404)
                return
            choice = str(self._body().get("choice", "")).strip().lower()
            if choice not in {"once", "session", "always", "deny"}:
                print(f"APPROVAL rejected choice={choice!r}", flush=True)
                self._json({"error": "invalid approval choice"}, 400)
                return
            run["status"] = "completed" if choice != "deny" else "cancelled"
            run["last_event"] = "approval.resolved"
            run["output"] = "Deployed the thing." if choice != "deny" else "Cancelled."
            print(f"APPROVAL {run_id} choice={choice}", flush=True)
            self._json({"ok": True, "status": run["status"]})
            return

        self._json({"error": "not found"}, 404)

    def _chat(self):
        payload = self._body()
        assert payload.get("stream") is True, "client must request a stream"
        assert payload.get("model"), "client must name a model"
        messages = payload.get("messages") or []
        assert messages and messages[-1]["role"] == "user", "client must send a user turn"

        print(f"CHAT model={payload['model']} prompt={messages[-1]['content']!r} "
              f"session={self.headers.get('X-Hermes-Session-Key')!r}", flush=True)

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()

        def emit(obj):
            self.wfile.write(b"data: " + json.dumps(obj).encode() + b"\n\n")
            self.wfile.flush()

        emit({"id": "chatcmpl-1", "object": "chat.completion.chunk",
              "choices": [{"index": 0, "delta": {"role": "assistant"}, "finish_reason": None}]})
        for text in CHUNKS:
            emit({"choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]})
            time.sleep(0.05)
        emit({"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]})
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8898
    NORUNS = "--no-runs" in sys.argv
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    print(f"mock hermes api on http://127.0.0.1:{port} (runs={'off' if NORUNS else 'on'})", flush=True)
    server.serve_forever()
