#!/usr/bin/env python3
"""Exercise the shipped stdio server. No API calls, source edits or transcript logging."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import selectors
import shutil
import subprocess
import tempfile


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("executable", type=Path)
    parser.add_argument("--home", type=Path, help="Read-only verification against an existing library instead of fixtures")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="recordi-mcp-") as temporary:
        home = args.home or Path(temporary)
        transcripts = home / "Documents/Recordi/transcripts"
        if not args.home:
            shutil.copytree(Path(__file__).resolve().parent.parent / "tests/fixtures/mcp", transcripts)
        files = [*transcripts.glob("*.txt"), transcripts / "Metadata/library.json"]
        before = {str(p): (digest(p), p.stat().st_mtime_ns) for p in files}
        env = dict(os.environ, RECORDI_HOME=str(home))
        # stderr is kept private and discarded; stdout must contain only protocol JSON.
        with tempfile.TemporaryFile() as errors:
            process = subprocess.Popen([str(args.executable.resolve()), "--mcp-server"], env=env,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors)
            selector = selectors.DefaultSelector()
            selector.register(process.stdout, selectors.EVENT_READ)
            counter = 0

            def request(method, params=None):
                nonlocal counter
                counter += 1
                process.stdin.write((json.dumps({"jsonrpc": "2.0", "id": counter, "method": method, "params": params or {}}) + "\n").encode())
                process.stdin.flush()
                assert selector.select(timeout=15), "Connector did not respond within 15 seconds"
                response = json.loads(process.stdout.readline())
                assert response["id"] == counter
                assert "error" not in response, response.get("error")
                return response["result"]

            def call(name, **arguments):
                result = request("tools/call", {"name": name, "arguments": arguments})
                assert not result.get("isError"), "Connector returned a tool error (source may have changed)"
                return json.loads(result["content"][0]["text"])

            try:
                initialized = request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "recordi-integration-test", "version": "1"}})
                assert initialized["protocolVersion"] == "2025-11-25"
                process.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
                process.stdin.flush()
                assert len(request("tools/list")["tools"]) == 5
                projects = call("list_projects")
                snapshot = projects["snapshot"]
                meetings, offset = [], 0
                while True:
                    page = call("list_meetings", snapshot=snapshot, offset=offset, limit=7)
                    meetings.extend(page["meetings"])
                    if page["next_offset"] is None:
                        break
                    offset = page["next_offset"]
                assert len(meetings) == page["total"] == projects["total_meetings"]
                assert len({m["id"] for m in meetings}) == len(meetings)
                counts = call("retrieval_coverage", snapshot=snapshot)["counts"]
                assert counts["unread"] == len(meetings)
                if not args.home:
                    assert call("search_meetings", query="cafe istanbul", snapshot=snapshot)["total"] == 1
                    assert call("list_meetings", project_id="atlas", snapshot=snapshot)["total"] == 1
                characters = 0
                for meeting in meetings:
                    chunks, offset = [], 0
                    while True:
                        part = call("read_transcript", meeting_id=meeting["id"], snapshot=snapshot, offset=offset, limit=16000 if args.home else 73)
                        chunks.append(part["text"])
                        characters += part["end_offset"] - part["offset"]
                        if part["next_offset"] is None:
                            break
                        offset = part["next_offset"]
                    assert "".join(chunks).encode() == (transcripts / meeting["filename"]).read_bytes(), "Transcript did not round-trip exactly"
                counts = call("retrieval_coverage", snapshot=snapshot)["counts"]
                assert counts == {"complete": len(meetings), "partial": 0, "unread": 0, "unavailable": 0}, counts
                assert before == {str(p): (digest(p), p.stat().st_mtime_ns) for p in files}, "A source changed during verification"
                print(f"PASS MCP stdio: 5 tools, {len(meetings)} complete transcripts, {characters} characters; source contents and timestamps unchanged")
            finally:
                selector.close()
                process.stdin.close()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            assert process.returncode == 0
            if not args.home:
                assert not (home / "Library").exists(), "Connector created application state"


if __name__ == "__main__":
    main()
