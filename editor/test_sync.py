"""Smoke-test the linked editor against a disposable loopback QRepo server."""

import json
from pathlib import Path
import socket
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
from remote import QR, cmd, head, ready


def main(smoke, scratch):
    root = Path(scratch).resolve()
    server, client, peer, dirty, offline = (
        root / name for name in ("server", "client", "peer", "dirty", "offline")
    )
    for workspace in (server, client, peer, dirty, offline):
        workspace.mkdir()

    def editor(workspace, phase):
        subprocess.run([smoke, QR, str(workspace), phase], check=True, timeout=155)

    cmd(offline, "init")
    (offline / "notes.md").write_text("# Unconfigured workspace\n", encoding="utf-8")
    editor(offline, "sync-unconfigured")
    assert not head(offline).strip(), "Sync must not auto-checkpoint without a remote"

    cmd(server, "init")
    (server / "notes.md").write_text("# Initial server note\n", encoding="utf-8")
    conflict_paths = ("both.md", "manual.md", "local-choice.md")
    for path in conflict_paths:
        (server / path).write_text("Original\n", encoding="utf-8")
    cmd(server, "commit", "seed")
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    service = subprocess.Popen([QR, "--root", str(server), "serve", str(port),
                                "--address", "127.0.0.1"], stdout=subprocess.DEVNULL)
    try:
        ready(port, service)
        url = f"http://127.0.0.1:{port}"
        cmd(client, "clone", url)
        cmd(dirty, "clone", url)
        seed = head(server)
        editor(dirty, "sync-dirty")
        assert head(server) == head(dirty) == seed
        assert (dirty / "notes.md").read_bytes() == (server / "notes.md").read_bytes()

        (client / "outgoing.md").write_text("Already checkpointed\n")
        cmd(client, "commit", "Outgoing local checkpoint")
        local_tip = head(client)
        external = client / "external.md"
        external.write_text("Before review\n")
        plan = json.loads(cmd(client, "sync-plan", "--json"))
        assert plan["remoteKnown"] and plan["remoteHead"] == seed.strip()
        assert [c["id"] for c in plan["outgoing"]] == [local_tip.strip()]
        assert plan["status"]["changes"][0]["path"] == "external.md"
        external.write_text("After review!\n")
        stale_review = cmd(client, "sync", "--json", "--require-remote", "--expect-plan",
                           plan["token"], ok=False)
        assert "workspace changed since the sync preview" in stale_review
        assert head(client) == local_tip and head(server) == seed

        editor(client, "sync-push")
        assert head(client) == head(server) != seed
        assert cmd(server, "show", "HEAD", "notes.md") == (client / "notes.md").read_text()
        assert cmd(server, "show", "HEAD", "external.md") == external.read_text()

        cmd(peer, "clone", url)
        (peer / "notes.md").write_text("# Incoming from a peer\n", encoding="utf-8")
        cmd(peer, "commit", "peer edit")
        cmd(peer, "push")
        editor(client, "sync-pull")
        assert head(client) == head(server) == head(peer)
        assert (client / "notes.md").read_bytes() == (peer / "notes.md").read_bytes()

        (client / "notes.md").write_text("# Local divergent edit\n", encoding="utf-8")
        for path in conflict_paths:
            (client / path).write_text("Local line\n", encoding="utf-8")
        cmd(client, "commit", "client diverges")
        (peer / "notes.md").write_text("# Remote divergent edit\n", encoding="utf-8")
        for path in conflict_paths:
            (peer / path).write_text("Incoming line\n", encoding="utf-8")
        (peer / "incoming-only.md").write_text("Independent peer change\n", encoding="utf-8")
        cmd(peer, "commit", "peer diverges")
        cmd(peer, "push")
        previous = head(client)
        editor(client, "sync-conflict")
        assert head(client) == previous and head(server) == head(peer)
        assert (client / ".qrepo/conflicts.json").exists()
        assert (client / "notes.md").read_text() == "# Local divergent edit\n"

        incoming = head(peer)
        refused = cmd(client, "resolve", "notes.md", "theirs", "--expect",
                      previous.strip(), seed.strip(), ok=False)
        assert "merge conflict changed" in refused
        assert head(client) == previous
        assert (client / "notes.md").read_text() == "# Local divergent edit\n"

        editor(client, "sync-resolve")
        assert not (client / ".qrepo/conflicts.json").exists()
        assert head(client) == head(server) != incoming
        merge = json.loads(cmd(client, "history", "--page", "", ""))["entries"][0]
        assert merge["parents"] == [previous.strip(), incoming.strip()]
        editor(peer, "sync-converge")
        assert head(client) == head(server) == head(peer)
        expected = {
            "notes.md": "# Remote divergent edit\n",
            "both.md": "Incoming line\nLocal line\n",
            "local-choice.md": "Local line\n",
            "manual.md": "# Hand-edited resolution\n",
            "incoming-only.md": "Independent peer change\n",
        }
        for path, content in expected.items():
            for workspace in (client, peer):
                assert (workspace / path).read_text() == content, (workspace.name, path)
            assert cmd(server, "show", "HEAD", path) == content, ("server HEAD", path)
        stale = cmd(client, "commit-merge", "stale retry", "--expect",
                    previous.strip(), incoming.strip(), ok=False)
        assert "recorded merge conflict is gone" in stale

    finally:
        service.terminate()
        service.wait(timeout=10)

    editor(peer, "sync-failed")
    print("Linked editor loopback sync: PASS")


if __name__ == "__main__":
    main(*sys.argv[1:])
