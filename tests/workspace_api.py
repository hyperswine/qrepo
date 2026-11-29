#!/usr/bin/env python3
"""Direct HTTP workspace tests with a disposable server and replication peer."""

from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import select
import socket
import subprocess
import sys
import tempfile

from remote import QR, cmd, head, post, ready


def main():
    with tempfile.TemporaryDirectory(prefix="qrepo-workspace-api-") as scratch:
        root = Path(scratch).resolve()
        server, peer = root / "server", root / "peer"
        server.mkdir()
        peer.mkdir()
        original = "# Initial note\n"
        cmd(server, "init")
        (server / "notes.md").write_text(original, encoding="utf-8")
        (server / "binary").write_bytes(b"\x00\xff")
        cmd(server, "commit", "Seed direct workspace")
        initial = head(server).strip()

        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            port = listener.getsockname()[1]
        service = subprocess.Popen(
            [QR, "--root", str(server), "serve", str(port), "--address", "127.0.0.1"],
            stdout=subprocess.DEVNULL,
        )

        def request(op, **fields):
            payload = json.dumps(dict(version=1, op=op, **fields)).encode()
            status, body = post(port, payload, path="/qrepo/workspace/v1",
                                headers={"Content-Type": "application/json"})
            return status, json.loads(body)

        def submit(body, expected=initial, path="notes.md"):
            return request("write", expected=expected, path=path, text=body, message="Edit over HTTP")

        try:
            ready(port, service)
            cmd(peer, "clone", f"http://127.0.0.1:{port}")  # Existing replication protocol
            status, files = request("files")
            assert status == 200 and files["revision"] == initial and "notes.md" in files["paths"]
            assert request("file", path="notes.md", revision=initial)[1]["text"] == original
            assert request("history", revision=initial)[1]["entries"][0]["id"] == initial
            assert request("file", path="missing.md")[0] == 404
            assert request("file", path="binary")[0] == 422
            assert request("file", path="notes.md", revision="f" * 64)[0] == 404
            assert submit("Unsafe", path="../escape.md")[0] == 400
            assert submit("Unsafe", path=".QREPO/config.json")[0] == 400
            assert submit("Collides", path="notes.md/child")[0] == 409
            assert submit("x" * 262145)[0] == 413
            assert head(server).strip() == initial
            print("Direct workspace reads and validation: PASS")

            bodies = ["# First client\nCafé 🌱\n", "# Second client\nExact bytes\n"]
            with ThreadPoolExecutor(max_workers=2) as pool:
                results = list(pool.map(submit, bodies))
            assert sorted(code for code, _ in results) == [200, 412]
            winner = next(i for i, (code, _) in enumerate(results) if code == 200)
            revision = results[winner][1]["revision"]
            assert results[1 - winner][1]["revision"] == revision
            assert head(server).strip() == revision != initial
            assert request("file", path="notes.md")[1]["text"] == bodies[winner]
            assert request("file", path="notes.md", revision=initial)[1]["text"] == original
            assert request("history", revision=revision)[1]["entries"][0]["parents"] == [initial]
            assert submit(bodies[winner], expected=revision)[1]["revision"] == revision
            assert (server / "notes.md").read_text() == original

            cmd(peer, "pull")
            assert head(peer).strip() == revision
            assert (peer / "notes.md").read_text() == bodies[winner]
            print("Direct workspace conditional write and replication interoperability: PASS")

            # Hold a history revision across pages, even when a later write
            # advances the published head between the two requests.
            tip = revision
            for n in range(30):
                status, wrote = submit(f"Page fixture {n}\n", expected=tip)
                assert status == 200
                tip = wrote["revision"]
            page = request("history", revision=tip)[1]
            assert len(page["entries"]) == 30 and page["next"]
            assert submit("Newer than the history view\n", expected=tip)[0] == 200
            older = request("history", revision=tip, cursor=page["next"])[1]
            assert older["revision"] == tip and older["next"] is None
            assert [entry["id"] for entry in older["entries"]] == [revision, initial]
            print("Direct workspace pinned history pagination: PASS")

            if len(sys.argv) > 1:
                smoke = [sys.argv[1], QR, f"http://127.0.0.1:{port}", "remote", tip]
                # Pause the linked app after it opened a pinned file so the
                # Python client can publish a competing revision before Save.
                with subprocess.Popen(smoke + ["stale"], stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE, text=True) as editor:
                    try:
                        readable, _, _ = select.select([editor.stdout], [], [], 20)
                        assert readable and editor.stdout.readline().strip() == "opened"
                        latest = request("files")[1]["revision"]
                        status, latest = submit("Peer advanced after editor opened\n", expected=latest)
                        assert status == 200
                        output, _ = editor.communicate("proceed\n", timeout=20)
                        assert editor.returncode == 0, output
                        print(output.strip())
                    finally:
                        if editor.poll() is None:
                            editor.kill()
                assert head(server).strip() == latest["revision"]
                assert request("file", path="notes.md")[1]["text"] == "Peer advanced after editor opened\n"
                subprocess.run(smoke + ["save"], check=True, timeout=20)
                published = request("file", path="notes.md")[1]
                assert published["text"] == "# Saved by the linked editor\n\nCheckpoint text.\n"
                assert request("history")[1]["entries"][0]["parents"] == [latest["revision"]]
                cmd(peer, "pull")
                assert head(peer).strip() == published["revision"]
                assert (peer / "notes.md").read_text() == published["text"]
                assert (server / "notes.md").read_text() == original


        finally:
            service.terminate()
            service.wait(timeout=10)


if __name__ == "__main__":
    main()
