## Ask AI

A conversation with the coding agent you already have on this Mac, in the launcher: `codex` by default, or `claude`,
`gemini`, `opencode`, or any command of your own. rayfast has no model, no API key and no network code for this. It
starts the harness once per question and shows what it prints.

Type a question and press `↩`: when what you typed reads as a question, **Ask AI** is the first row (see
[Questions lead](#questions-lead)). For anything else it is the row after Search Files under "Use … with…" (`↓ ↩`).
Or search `ask ai` to open the chat first. `⌘K` on that row gives it a global hotkey (`cmd:ai.ask`), and `launcher.pin = Ask AI` puts it at
the top of the empty launcher.

| | |
|---|---|
| `↩` | ask what is typed. The next question continues the same conversation |
| `⌘↩` | paste the last answer into the app you were in (it is on the clipboard either way) |
| `⇧⌘C` | copy the last answer, as Markdown, and stay |
| `⌘V` | with a picture on the clipboard: attach it to the next question (see [Pictures you send](#pictures-you-send)) |
| `⌫` in an empty box | take the last attached picture away; with none, leave the chat |
| `⌘N` | new chat; the one you leave is kept as your last chat |
| `⌘L` | bring the last chat back (the one you were in takes its place, so `⌘L` again returns) |
| `esc` | stop the answer that is arriving; otherwise leave the chat |
| `↑` `↓`, page keys, `⌘↑` `⌘↓`, wheel | scroll |
| click | open a link (web and mail links only) or a picture; on a copy button, copy |

Copy buttons: one under each of your questions (to ask the same thing somewhere else), one in the corner of every
code block (the code alone), one under each answer (all of it, as Markdown) and one beside a picture (the file). The
button shows a tick when it has copied.

Your question sits at the top of the view as a bubble and the answer fills in under it, as Markdown: headings, lists,
tables, code. While it is on its way a spinner turns where it will appear, with what the harness is doing beside it
when it says ("Searching the web"); the footer counts the seconds. A long answer is not chased: it stays where its
first line is until you scroll. Hiding the launcher does not stop an answer in flight.

**New chat or the same one.** A question typed in the launcher's own search box, or a picture pasted there, is taken
to be about something new: it starts a new chat. The Ask AI command (`ask ai`, its hotkey, a pin) opens the chat as you
left it, and what you type there is a follow-up. The chat you leave, by asking from the launcher or with `⌘N`, is not
thrown away: it is kept as your last chat and `⌘L` brings it back, with a picture you had just pasted if there was
one. Two chats are kept, this one and the last, in `~/Library/Application Support/rayfast/ai/`; a third replaces the
older one.

### Choosing the harness

In the config (`⌘,`):

```
ai.harness = claude        # codex (the default), claude, gemini or opencode
ai.model = …               # passed to the harness as its model; without it, the harness's own default
ai.timeout = 120           # seconds without any output before a run is stopped
ai.detect = off            # a typed question no longer leads the results (see "Questions lead")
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

### Questions lead

A query that reads as a question goes to Ask AI with one `↩`: the "Use … with…" section moves to the top of the
results with Ask AI first and selected. It is decided from the words alone, as you type, with no model and nothing
loaded:

| What you typed | |
|---|---|
| ends in a question mark (`rain tomorrow?`) | a question |
| three words or more starting the way questions and requests do (`why`, `how`, `what`, `is`, `can`, `explain`, `write`, `translate`, `summarize`…) | a question |
| four words or more that match no app, command or file action | probably one |

The launcher's own answers win. A query that matches an app or command by name stays that app or command, and a
conversion (`what time is it in tokyo`, `5 km to mi`) stays a conversion; Ask AI is then where it always was, below.
`ai.detect = off` in the config turns this off: Ask AI is never first, only the row after Search Files.

### Pictures you send

Copy a picture (a screenshot to the clipboard with `⌃⇧⌘4`, Copy Image in a browser, an image file copied in Finder)
and press `⌘V`. In the chat it is attached to your next question: it shows full size at the end of the conversation,
on your side, with a line under it that says what `↩` will do (and small at the right of the search box, so it stays in
sight when you scroll), and after `↩` under the question it went with. In the launcher's own search box `⌘V` opens the
chat with the picture attached and what you had typed still there, since nothing else in the launcher takes pictures.
Up to four go with one question, and the same picture pasted twice is attached once. `↩` with a picture and no words
asks "What is this?". A picture you pasted and never sent is dropped when you come back
to the chat more than three minutes later, so it cannot ride along with a question about something else.

Text is still pasted as text. That includes text that comes with a picture of itself, as cells copied from a
spreadsheet do; a web image copied with its address is taken as the picture.

The picture is kept as a file in `~/Library/Application Support/rayfast/ai/attach/`, readable only by you, for as long
as its chat is this one or the last one. One that is not already a PNG or JPEG of at most 2000 px and about 3.5 MB is redrawn once to fit
(a TIFF, an HEIC, a 5K screenshot), because past that the models refuse a picture or shrink it themselves.

| Harness | How the picture reaches it | Checked against the real one |
|---|---|---|
| `codex` | `--image=<file>`, on follow-ups too | yes |
| `claude` | inside the question, as one message of `--input-format stream-json` | yes |
| `gemini` | linked into the chat's folder and named in the prompt as `@file` | no: it was not signed in on the machine this was written on |
| `opencode` | `-f <file>` | no: it gave no answer at all there, with or without a picture |
| `ai.command` | the paths in `RF_AI_IMAGE` (the first) and `RF_AI_IMAGES` (all, one per line): `llm -m gpt-5-mini ${RF_AI_IMAGE:+-a "$RF_AI_IMAGE"}` | with a stand-in |

A picture goes to the harness once, with its question. A follow-up in the same session can still refer to it. When
the conversation has to be sent again as text (another harness, a session that cannot be resumed, `ai.command`),
earlier pictures are not sent again: the transcript only says there was one.

### Pictures it makes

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
