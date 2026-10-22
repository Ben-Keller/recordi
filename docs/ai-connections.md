# Ask your assistant about Recordi meetings

Recordi includes a local, read-only MCP connector for Codex and Claude Desktop. It reads the TXT transcripts and `transcripts/Metadata/library.json` that Recordi already saves. There is no hosted server, extra database, API key or runtime to install.

## Connect once on each Mac

1. Install the current Recordi app and open its meeting library once.
2. Open **Settings → AI connections**.
3. Choose **Connect Codex** or **Connect Claude** (or both).
4. Restart that assistant. Enable Recordi in its tools/connectors if prompted.

The app saves a local server named `recordi`, launching the installed Recordi binary with `--mcp-server`. This background mode does not launch a window, recorder or transcription worker. Recordi’s library window can be closed while you use it. Updates replace the app at the same path; restart your assistant after updating to load the new connector.

Codex setup uses its official `codex mcp add` command. If the CLI is unavailable, expand **Manual connection details**, then add a local STDIO server in Codex’s MCP settings with the displayed command and argument. It preserves other Codex settings. Claude setup merges only the `recordi` entry into `~/Library/Application Support/Claude/claude_desktop_config.json`, retaining other connections and preferences and saving a private backup before changing it. Reconnecting replaces the existing `recordi` entry.

This configures local Codex and Claude Desktop. It does not add a remote connector to ChatGPT web/mobile or Claude web. Desktop features can differ by client version and account policy.

## Ask a question

> Use Recordi to find every meeting for Atlas. Read all their complete transcripts, report your coverage, then summarize decisions, open questions and next steps with source references.

> Search Recordi for meetings about pricing. Try related terms, show which meetings you found, read their complete transcripts, and use that evidence to draft a pricing proposal.

Project review enumerates every saved meeting in that project. Topic search matches literal words in full transcripts and metadata; it is not semantic search and cannot guarantee finding every related discussion. Ask for alternative terms or a full project review when completeness matters. Summaries and attendee names may contain AI/transcription errors; check the source text.

The connector covers saved TXT transcripts in the metadata export. Audio-only recordings and unfinished transcriptions are not yet included.

## What the assistant can access

- Projects, meeting titles, descriptions, attendees, mentioned people, tags, pins, durations, summaries, decisions and actions.
- Full TXT transcripts in sections, with filenames and character-range references.
- Counts and per-meeting retrieval coverage in the current connector connection. This measures delivered text, not proof of comprehension. It resets when the assistant reconnects and may include earlier retrievals in the same connection.

There are no tools to edit/delete files, read audio, access API keys or run commands. The connector itself makes no network or OpenAI requests. Text retrieved into a conversation is sent to the assistant service under that service’s privacy settings and usage limits.

## Troubleshooting

- **Recordi tools missing:** restart the assistant, check its MCP settings and enable `recordi`. Reconnect from Recordi Settings if its app moved or was reinstalled. Do not configure the ZIP’s temporary app path.
- **No metadata:** open Recordi’s library, then **Settings → Backups → Save Now**. The connector intentionally does not open or repair the live database.
- **Library changed:** list meetings again and use the new snapshot. The connector rejects a mixed review across metadata versions.
- **Missing or changed transcript:** open Recordi to refresh the library and save metadata. Coverage reports unavailable files explicitly; it does not silently treat them as read. If Google Drive stores files online only, download them first.
- **Documents access denied:** allow the relevant app to read Documents in macOS privacy settings. No recording permissions are needed by the connector.
- **Remove access:** remove `recordi` from the assistant’s MCP settings (Codex CLI: `codex mcp remove recordi`; Claude: remove only that server entry from its config), then restart it. Meetings remain intact.

## Implementation and validation

The bundled binary implements newline-delimited JSON-RPC on stdio, with legacy MCP version negotiation through `2025-11-25` (also `2025-06-18`, `2025-03-26`, `2024-11-05`). Clients that probe `server/discover` receive Method Not Found and can fall back to initialize. It does not claim the newer stateless protocol.

Tools: `list_projects`, `list_meetings`, `search_meetings`, `read_transcript`, `retrieval_coverage`. Enumeration returns total and next-offset values. Reads require the metadata snapshot, verify the transcript hash, reject paths outside the transcript folder and return up to 16,000 Unicode characters. Read ranges are merged so repeated or overlapping chunks do not inflate coverage. Metadata and search results do not count as complete transcript reads.

Run `./scripts/test.sh` for core regression checks and `python3 scripts/test-mcp.py .build/Recordi.app/Contents/MacOS/Recordi` for a real stdio conversation against an isolated library. `./scripts/test-library.sh` checks the native library and captures the connection settings. These tests make no AI API calls.

References: [Codex MCP configuration](https://learn.chatgpt.com/docs/extend/mcp), [Claude local server setup](https://modelcontextprotocol.io/docs/develop/connect-local-servers), [MCP lifecycle](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle).
