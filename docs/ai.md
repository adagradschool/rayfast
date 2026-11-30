## Ask AI

A conversation with the coding agent you already have on this Mac, in the launcher: `codex` by default, or `claude`,
`gemini`, `opencode`, or any command of your own. rayfast has no model, no API key and no network code for this. It
starts the harness once per question and shows what it prints.

Type a question and choose **Ask AI**, the row after Search Files under "Use … with…" (`↓ ↩`). Or search `ask ai` to
open the chat first. `⌘K` on that row gives it a global hotkey (`cmd:ai.ask`), and `launcher.pin = Ask AI` puts it at
the top of the empty launcher.

| | |
|---|---|
| `↩` | ask what is typed. The next question continues the same conversation |
| `⌘↩` | paste the last answer into the app you were in (it is on the clipboard either way) |
| `⇧⌘C` | copy the last answer, as Markdown, and stay |
| `⌘N` | new chat |
| `esc` | stop the answer that is arriving; otherwise leave the chat |
| `↑` `↓`, page keys, `⌘↑` `⌘↓`, wheel | scroll |
| click | open a link (web and mail links only) or a picture; on a copy button, copy |

Copy buttons: one beside each of your questions (to ask the same thing somewhere else), one in the corner of every
code block (the code alone), one under each answer (all of it, as Markdown) and one beside a picture (the file). The
button shows a tick when it has copied.

Your question sits at the top of the view as a bubble and the answer fills in under it, as Markdown: headings, lists,
tables, code. While it is on its way a spinner turns where it will appear, with what the harness is doing beside it
when it says ("Searching the web"); the footer counts the seconds. A long answer is not chased: it stays where its
first line is until you scroll. One conversation is kept, in `~/Library/Application Support/rayfast/ai/`: it is
there the next time you open Ask AI, until `⌘N`. Hiding the launcher does not stop an answer in flight.

### Choosing the harness

In the config (`⌘,`):

```
ai.harness = claude        # codex (the default), claude, gemini or opencode
ai.model = …               # passed to the harness as its model; without it, the harness's own default
ai.timeout = 120           # seconds without any output before a run is stopped
ai.command = llm -m mini   # or any command at all: this wins over ai.harness
```

The harness has to be installed and signed in the way it is in your Terminal: rayfast looks for it on the PATH an
interactive login shell has, so one installed through nvm or Homebrew is found. If it is missing, or not signed in,
the chat shows what the harness itself said.

Changing `ai.harness` in the middle of a conversation is fine: the new one is given the conversation so far.

| Harness | Runs as | What it may do |
|---|---|---|
| `codex` | `codex exec --json`, sandbox `read-only` | read files and search the web; nothing that writes |
| `claude` | `claude -p`, tools limited to WebSearch and WebFetch, no MCP servers, none of your Claude settings | search and read the web |
| `gemini` | `gemini -o stream-json` | whatever it does without being able to ask for approval |
| `opencode` | `opencode run --agent plan` | its read-only plan agent |

Each runs in an empty folder of its own, not in a project. These are agents, though, not chat models: read-only
still lets `codex` read files anywhere on the disk when a question asks for it.

`claude` runs without your settings on purpose. Hooks and plugins meant for coding sessions also run in a one-shot
`claude -p`, and a Stop hook that never returns keeps it from ever exiting.

### A command of your own

`ai.command` is run through `/bin/sh`. It gets the conversation on stdin (a line on how to answer, then the earlier
questions and answers, then the new question) and whatever it writes to stdout is the answer, shown as it comes. A
non-zero exit is a failure, and its stderr is shown.

```
ai.command = llm -m gpt-5-mini
ai.command = ollama run llama3
```

### Pictures

Ask `codex` for an image and it uses its own image tool. Nothing about that is in what it prints: the file lands in
`~/.codex/generated_images/<session>/`, so rayfast looks there when the turn ends and shows what was made during it
under the answer (about 40 s for one picture). The picture is shown from that folder, not copied; a click opens it,
and its copy button puts the file on the clipboard. An answer from any harness that has
`![…](/path/to/picture.png)` on a line of its own shows that file the same way. Pictures on the web are not
fetched: they stay links.

### Follow-ups

`codex` sends whole messages, not a stream, and often says what it is about to do before it does it ("I'll check the
current officeholder."). That line shows as soon as it comes, so you can see it working. Once the answer is in, it
stays above it in dimmer text: only the last message is the answer that is copied, pasted and carried into follow-ups.

A follow-up continues the harness's own session where it has one (`codex exec resume`, `claude --resume`,
`gemini --resume latest`, `opencode run -s`), so the harness sees only the new question. rayfast keeps the session's
id, nothing else. When a session cannot be continued, the question is asked once more in a fresh session with the
conversation so far in the prompt; `ai.command` always works this way. A turn that failed or was stopped is not part
of what is sent.

Sessions are the harness's: they show up in its own history (`codex resume`, `claude --resume`).

### What it costs

Nothing until you ask: no framework is loaded for it and nothing runs between questions. The harness is another
process, so its memory is not rayfast's, and the usual respawn waits until it has exited. How fast an answer comes is
the harness's doing. On the machine this was written on, a one-sentence answer took about 2.5 s from `claude`, 3.5 s
from `opencode`, 6 s from `gemini` and 8 s or more from `codex`, most of it the harness starting up.
