# Ask Claude, Cursor or Codex about your meetings

Meetfacts has a built-in [MCP](https://modelcontextprotocol.io) server. Connect
an AI app and it can search what was said in every meeting, read summaries and
transcripts, list open action items and brief you before you talk to someone
again. Free, like transcripts and search.

## Connect

**Settings › Agents**, then switch on the app: Claude, Claude Code, Cursor,
Codex and ChatGPT, or LM Studio. Restart the app if it is open. Only apps found
on this Mac can be switched on.

From the terminal:

```sh
/Applications/Meetfacts.app/Contents/MacOS/meetfacts mcp connect claude-desktop
meetfacts mcp connect claude-code      # also: cursor, codex, lm-studio
meetfacts mcp status
meetfacts mcp disconnect all
```

For any other MCP client, **Copy Setup for Another App** (or `meetfacts mcp setup`)
gives the entry to paste:

```json
{
  "mcpServers": {
    "meetfacts": {
      "command": "/Applications/Meetfacts.app/Contents/MacOS/meetfacts",
      "args": ["mcp"]
    }
  }
}
```

The server speaks MCP over stdio: the AI app starts it, it reads the session
folders on this Mac, and it listens on no port. The Meetfacts app does not need
to be running. It serves MCP 2026-07-28 and the earlier `initialize` revisions
back to 2024-11-05.

## What to ask

- "What did we decide about pricing in the last month? Quote it."
- "Brief me before my call with Anna Berg."
- "What did I promise to do this week?"
- "Which meetings talked about the migration, and who raised it?"
- "Turn the open action items from Monday's standup into a checklist."

The same come ready-made as prompts, which Claude Code offers as slash
commands: `/mcp__meetfacts__prepare`, `/mcp__meetfacts__commitments`,
`/mcp__meetfacts__decisions`, `/mcp__meetfacts__digest`.

## Tools

| Tool | What it does |
|---|---|
| `list_meetings` | Meetings, newest first: title, date, length, people, a short overview, open action items. Filters: since, until, person, words in the title or summary. |
| `search_transcripts` | What was said, across every transcript: the matching paragraphs with meeting, time and speaker, and the paragraphs around them. All words, any word or an exact phrase; one speaker, or `me` for you. |
| `get_meeting` | One meeting without its transcript: attendees, each speaker's talk time and share, the summary with decisions and action items. |
| `get_transcript` | A transcript as `[12:03] Anna: …` paragraphs, by time range or speaker, in pages. |
| `list_action_items` | Action items across all meetings, open by default, by owner or words. |
| `list_people` | Everyone you meet, from the calendar and named speakers, most met first, with when you last met. |
| `set_action_item` | Tick an item off or reopen it. Only when edits are allowed. |
| `rename_meeting` | Name a meeting. Only when edits are allowed. |

Dates take `YYYY-MM-DD`, `today`, or a span back from now: `7d`, `2w`, `3m`.

Searches answer with passages rather than whole transcripts, and transcripts
come in time ranges and pages, so an agent can answer from a year of meetings
without filling its context with them.

## What agents may read

Settings › Agents, or `meetfacts mcp access`:

| Setting | Default | |
|---|---|---|
| Share transcripts word for word | On | Off: titles, people, summaries and action items only. The transcript tools disappear. |
| Meetings | All | Only the last 7, 30, 90 or 365 days. Older meetings are not listed, searched or readable by id. |
| Let agents tick off action items and rename meetings | Off | Nothing else is ever changed or deleted. |

To keep one recording away from every agent, right-click it in the library and
choose **Hide from AI Agents** (`meetfacts mcp hide <session folder>`). The
choice is a file in the session folder, `hidden-from-agents`, so it stays with
the recording when it is copied or restored.

## Privacy

What an agent reads is sent by that app to its AI provider, under that
provider's terms: Meetfacts itself sends nothing anywhere. For meetings that
must stay on this Mac, use LM Studio or another app that runs the model
locally, or hide them.
