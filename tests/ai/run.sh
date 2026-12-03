#!/bin/zsh
# Ask AI (ai.m) against stand-in harnesses: small scripts named codex, claude, gemini and opencode that log how they were
# called and print what the real ones print. No real harness, no network: RF_AI_PATH is the only PATH they are found on.
cd ${0:A:h:h:h}
source tests/mod.sh
bad=0; check() { if eval "$2"; then print "ok   $1"; else print "FAIL $1"; bad=1; [[ -n $AI_TEST_DEBUG ]] && { print -r -- "$s" | sed 's/^/     /'; for f in $T/*.log(N); do print "     -- $f:t (last call)"; last ${f:t:r} | sed 's/^/     /'; done; }; fi }   # AI_TEST_DEBUG=1: the screen and the last calls behind a failure
rf_dirs; T=${RF_T:A}; mkdir -p $T/bin   # :A, the real path: what a harness reports as its folder
export RF_AI_PATH=$T/bin:/usr/bin:/bin T CODEX_HOME=$T/codex-home RF_NOOPEN=1
nl=$'\n'
pb() { RF_PASTEBOARD=rayfast-test-$$ $RF_BIN --run snippets pb-get; }
pbfile() { osascript -l JavaScript -e "ObjC.import('AppKit'); ObjC.unwrap(\$.NSPasteboard.pasteboardWithName('rayfast-test-$$').stringForType('public.file-url'))"; }   # the file on the clipboard, as a URL
print 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==' | base64 -d > $T/dot.png
sips -z 60 120 $T/dot.png --out $T/pic.png >/dev/null 2>&1   # a 120 x 60 picture for the stand-in codex to "generate"
restart() { [[ -n $RF_PID ]] && { kill $RF_PID; wait $RF_PID 2>/dev/null; }; print -r -- "$1" > $T/cfg/config; rf_start; }   # same folders: what is on disk stays
settled() { for i in {1..${2:-80}}; do s=$(rf_snap "@same"); [[ $s == *"New Chat"* ]] && return 0; sleep 0.1; done; return 1; }   # no run in flight
ask() { rf_snap "@same|q=$1|enter" >/dev/null; settled; }
calls() { grep -c '^argv:' $T/$1.log 2>/dev/null || print 0; }
last() { awk -v RS='\n== \n' 'END { printf "%s", $0 }' $T/$1.log; }   # the last call's record: argv, cwd, stdin

# each stand-in appends "argv: …", "cwd: …", "stdin: …" and "== " to $T/<name>.log
fake() { print -r -- "#!/bin/zsh
{ print -r -- \"argv: \$*\"; print -r -- \"cwd: \$PWD\"; } >> \$T/$1.log
$2
print '== ' >> \$T/$1.log" > $T/bin/$1; chmod +x $T/bin/$1; }
fake codex '
in=$(cat); print -r -- "stdin: $in" >> $T/codex.log
print -r -- "{\"type\":\"thread.started\",\"thread_id\":\"thread-1\"}"
print -r -- "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_0\",\"type\":\"error\",\"message\":\"Codex is ignoring 1 unrecognized configuration setting.\"}}"
if [[ "$*" == *resume* && -e $T/break-resume ]]; then print -u2 "Error: thread/resume failed: no rollout found"; print "== " >> $T/codex.log; exit 1; fi
if [[ -e $T/fail ]]; then print -r -- "{\"type\":\"turn.failed\",\"error\":{\"message\":\"usage limit reached, try again at 9 pm\"}}"; print "== " >> $T/codex.log; exit 1; fi
n=$(grep -c "^argv:" $T/codex.log)
print -r -- "{\"type\":\"turn.started\"}"
if [[ -e $T/narrate ]]; then
    sleep 1.2; print -r -- "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_a\",\"type\":\"agent_message\",\"text\":\"Checking the **latest** figures.\\nThen I will answer.\"}}"
    sleep 1; print -r -- "{\"type\":\"item.started\",\"item\":{\"id\":\"item_b\",\"type\":\"web_search\"}}"; sleep 1
fi
if [[ -e $T/image ]]; then   # its image tool: a word, a file in its own folder, and an empty last message
    print -r -- "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_a\",\"type\":\"agent_message\",\"text\":\"Drawing it.\"}}"
    mkdir -p $CODEX_HOME/generated_images/thread-1; cp $T/pic.png $CODEX_HOME/generated_images/thread-1/pic.png
    print -r -- "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_1\",\"type\":\"agent_message\",\"text\":\"\"}}"
else
    print -r -- "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_1\",\"type\":\"agent_message\",\"text\":\"Answer **$n** from codex.\"}}"
fi
print -r -- "{\"type\":\"turn.completed\",\"usage\":{}}"'
fake claude '
in=$(cat); print -r -- "stdin: $in" >> $T/claude.log
ev() { print -r -- "{\"type\":\"stream_event\",\"event\":$1}"; }
ev "{\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}"
ev "{\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Half an \"}}"
sleep 1.5
ev "{\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"answer, then all of it.\"}}"
print -r -- "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Half an answer, then all of it.\"}]}}"
print -r -- "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"Half an answer, then all of it.\"}"
print $$ > $T/claude.pid
sleep 300   # a hook that never returns: the answer is in, the process is not going anywhere'
fake gemini '
in=$(cat); print -r -- "stdin: $in" >> $T/gemini.log
print "Hook registry initialized with 0 hook entries"
print -r -- "{\"type\":\"init\",\"session_id\":\"g-1\",\"model\":\"auto\"}"
print -r -- "{\"type\":\"message\",\"role\":\"user\",\"content\":\"echo of the prompt\"}"
print -r -- "{\"type\":\"message\",\"role\":\"assistant\",\"content\":\"From \",\"delta\":true}"
print -r -- "{\"type\":\"message\",\"role\":\"assistant\",\"content\":\"gemini.\",\"delta\":true}"
print -r -- "{\"type\":\"result\",\"status\":\"success\"}"'
fake opencode '
print "stdin: -" >> $T/opencode.log
print -r -- "{\"type\":\"step_start\",\"sessionID\":\"ses_abc\",\"part\":{\"type\":\"step-start\"}}"
print -r -- "{\"type\":\"text\",\"sessionID\":\"ses_abc\",\"part\":{\"type\":\"text\",\"text\":\"From opencode.\"}}"'
print -r -- '#!/bin/zsh
in=$(cat); { print -r -- "argv: $*"; print -r -- "images: $RF_AI_IMAGE|${RF_AI_IMAGES//$'"'"'\n'"'"'/,}"; print -r -- "stdin: $in"; print "== "; } >> $T/mine.log
q=${${in##*User: }##*$'"'"'\n'"'"'}; [[ $in == *"Reply to the user"* ]] && q=${${in##*User: }%%$'"'"'\n'"'"'*}   # the question being asked, not the ones before it
[[ $q == slow* ]] && { printf "First part"; print $$ > $T/mine.pid; sleep 30; }
[[ $q == silent* ]] && { print $$ > $T/mine.pid; sleep 30; }
[[ $q == broken* ]] && { print -u2 "mine: model not found"; exit 3; }
print "# Heading\n\nA *plain text* answer with \`code\`."' > $T/bin/mine; chmod +x $T/bin/mine

restart "ai.harness = codex"
s=$(rf_snap "ask ai")
check "“ask ai” finds the command, with the harness named" '[[ $s == *"> Ask AI | codex {ai.ask}"* ]]'
s=$(rf_snap "budget report")
check "any query can be asked: listed after Search Files, which stays selected" '[[ "$(print -r -- $s | tail -2 | tr "\n" "~")" == "> Search Files"*"~  Ask AI~" ]]'
s=$(rf_snap "ask ai|enter")
check "an empty chat says who answers" '[[ $s == *"Ask anything"* && $s == *"Answers come from codex, running on this Mac."* && $s == *"? "*"[Ask anything…]"* ]]'
check "…and has no second action yet" '[[ $s != *"⌘↩"* && $s == *"↩ Ask"* ]]'

rf_snap "why is 2*3 not _six_|enter" >/dev/null; settled   # a question: Ask AI is the first row
check "the typed query is asked, shown as typed, and answered" '[[ $s == *"| [bubble] why is 2*3 not _six_"* && $s == *"| [p] Answer 1 from codex."* ]]'
check "codex: non-interactive, JSON, read-only, prompt on stdin" '[[ "$(last codex)" == *"argv: exec --skip-git-repo-check --json -c sandbox_mode=\"read-only\" -"* ]]'
check "…and a config warning is not an error" '[[ $s != *"unrecognized"* ]]'
check "the first prompt says how to answer, then the question" '[[ "$(last codex)" == *"stdin: You are answering a question typed into a launcher"*"why is 2*3 not _six_"* ]]'
check "it runs in the chat's own empty folder" '[[ "$(last codex)" == *"cwd: $T/data/ai/work/"* && -z "$(find $T/data/ai/work -mindepth 2)" ]]'
check "footer: the harness, then ask, paste, copy and new chat with their keys" '[[ $s == *"↩ Ask"*"⌘↩ Paste Answer"*"⇧⌘C Copy"*"⌘N New Chat"*"= codex" && $s == *"[Ask a follow-up…]"* ]]'
check "no spinner once the answer is in" '[[ $s != *$'"'"'\n~ '"'"'* ]]'

ask "and why not seven"
check "a follow-up resumes the harness's session with just the question" '[[ "$(last codex)" == *"argv: exec resume --skip-git-repo-check --json -c sandbox_mode=\"read-only\" thread-1 -"*"stdin: and why not seven"* && "$(last codex)" != *"launcher"* ]]'
check "both turns are on screen, in order" '[[ $s == *"Answer 1 from codex."*"| [bubble] and why not seven"*"| [p] Answer 2 from codex."* ]]'

touch $T/break-resume; n=$(calls codex); ask "third question"
check "a session that cannot be resumed: asked again with the conversation so far" '[[ $(calls codex) == $((n + 2)) && "$(last codex)" == *"argv: exec --skip"*"User: why is 2*3 not _six_"*"Assistant: Answer **1** from codex."*"User: third question"* ]]'
check "…and the answer arrives as if nothing happened" '[[ $s == *"| [bubble] third question"*"| [p] Answer 4 from codex."* && $s != *"No answer"* ]]'
rm $T/break-resume

rf_snap "@same|key=cmd+shift+c" >/dev/null
check "⇧⌘C copies the last answer as Markdown" '[[ "$(pb)" == "Answer **4** from codex." ]]'
check "the launcher stays open on the chat" '[[ "$(rf_snap "@same")" == *"third question"* ]]'

touch $T/fail; ask "will this work"
check "a failed turn says so, with the harness's own words" '[[ $s == *"| [dim] No answer: codex exited with status 1."*"| [code] usage limit reached, try again at 9 pm"* ]]'
rm $T/fail; ask "and now"
check "the question after a failure starts a fresh session with the transcript, minus the failed turn" '[[ "$(last codex)" == *"argv: exec --skip"*"User: third question"*"User: and now"* && "$(last codex)" != *"will this work"* ]]'
touch $T/narrate; rf_snap "@same|q=look it up|enter" >/dev/null; sleep 0.6; s=$(rf_snap "@same")
check "waiting: a spinner under the question, nothing said yet, esc as the only key shown" '[[ $s == *"| [bubble] look it up"$'"'"'\n~ \n'"'"'* && $s == *"esc Stop"* && $s != *"↩ Ask"* && $s != *"New Chat"* ]]'
sleep 1; s=$(rf_snap "@same")
check "what the harness says before it looks something up shows at once, the spinner still turning under it" '[[ $s == *"| [bubble] look it up"$'"'"'\n'"'"'"| [p] Checking the latest figures.⏎Then I will answer."$'"'"'\n~ \n'"'"'* ]]'
sleep 1; s=$(rf_snap "@same")
check "a web search is named beside the spinner" '[[ $s == *$'"'"'\n~ Searching the web\n'"'"'* ]]'
settled
check "it stays above the answer, dimmed" '[[ $s == *"| [bubble] look it up"$'"'"'\n'"'"'"| [dim] Checking the latest figures.⏎Then I will answer."$'"'"'\n| [p] Answer '"'"'* ]]'
rf_snap "@same|key=cmd+shift+c" >/dev/null
check "…and is not part of what is copied" '[[ "$(pb)" == "Answer **"<->"** from codex." ]]'
ask "and after that"
check "…or of the conversation sent back" '[[ "$(last codex)" != *"Checking the latest"* ]]'
rm $T/narrate

# copy buttons (the snapshot lists them as "⧉ x,y", top to bottom) and pictures
pts=(${${(M)${(f)s}:#⧉ *}#⧉ })
check "the answer has a copy button under it, the question one beside it" '[[ $s == *"| [bubble] and after that${nl}"*"| [p] Answer "<->" from codex.${nl}| [copy] "<->"${nl}"* && $#pts -ge 2 ]]'
rf_snap "@same|click=$pts[-1]" >/dev/null
check "the one under an answer copies that answer, as Markdown" '[[ "$(pb)" == "Answer **"<->"** from codex." ]]'
rf_snap "@same|click=$pts[-2]" >/dev/null
check "the one beside a question copies the question" '[[ "$(pb)" == "and after that" ]]'
touch $T/image; ask "draw a cat"; rm $T/image
check "a picture codex made is shown under what it said about it" '[[ $s == *"| [bubble] draw a cat${nl}| [p] Drawing it.${nl}| [image] pic.png 120x60${nl}| [copy] "* ]]'
pts=(${${(M)${(f)s}:#⧉ *}#⧉ }); ix=${pts[-2]%,*}; iy=${pts[-2]#*,}
rf_snap "@same|click=$pts[-2]" >/dev/null
check "its copy button puts the file on the clipboard" '[[ "$(pbfile)" == file://*/codex-home/generated_images/thread-1/pic.png ]]'
check "a click on the picture opens it" '[[ "$(rf_snap "@same|click=$((ix - 70)),$((iy + 20))")" == *"${nl}@ "*/generated_images/thread-1/pic.png* ]]'
ask "and now in words"
check "the picture is not sent back with the conversation, and is not the next answer's" '[[ "$(last codex)" != *"pic.png"* && $s == *"| [bubble] and now in words${nl}| [p] Answer "<->" from codex.${nl}| [copy]"* ]]'

# what is on disk is the conversation: another process (as after the respawn) shows it, and another harness can carry it on
restart "ai.harness = gemini"
s=$(rf_snap "|cmd=ai.ask")
check "the hotkey command opens the chat, with the conversation from before" '[[ $s == *"| [bubble] why is 2*3 not _six_"*"| [bubble] and now"* ]]'
check "it opens with the last question at the top" '[[ "${${(M)${(f)s}:#\^ *}% of *}" != "^ 0" && $s == *"^ "<->" of "<->* ]]'
ask "what about gemini"
check "a different harness gets the conversation as a prompt, not someone else's session" '[[ "$(last gemini)" == *"argv: -o stream-json"$'"'"'\n'"'"'* && "$(last gemini)" == *"User: and now"*"User: what about gemini"* ]]'
check "gemini: deltas joined, log noise ignored" '[[ $s == *"| [p] From gemini."* && $s != *"Hook registry"* && $s != *"echo of the prompt"* ]]'
ask "again"
check "gemini follow-up: the latest session of this chat's folder" '[[ "$(last gemini)" == *"argv: -o stream-json --resume latest"*"cwd: $T/data/ai/work/"*"stdin: again"* ]]'

s=$(rf_snap "@same|key=cmd+n")
check "⌘N starts over" '[[ $s == *"Ask anything"* && $s != *"[bubble]"* && -z "$(find $T/data/ai/work -mindepth 2 2>/dev/null)" ]]'
ask "fresh"
check "…with no session to resume" '[[ "$(last gemini)" == *"argv: -o stream-json"$'"'"'\n'"'"'* && "$(last gemini)" != *"User:"* ]]'

restart $'ai.harness = opencode\nai.model = some/model'
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; ask "--help me"
check "opencode: read-only agent, model passed, the prompt a plain argument" '[[ "$(last opencode)" == *"argv: run --agent plan --format json -m some/model -- You are answering"*"--help me"* ]]'
ask "more"
check "opencode follow-up: its session id" '[[ "$(last opencode)" == *"argv: run --agent plan --format json -m some/model -s ses_abc -- more"* && $s == *"From opencode."*"From opencode."* ]]'

restart "ai.harness = claude"
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null
rf_snap "@same|q=stream please|enter" >/dev/null; sleep 0.8; s=$(rf_snap "@same")
check "the answer shows while it is still arriving, the spinner under it" '[[ $s == *"| [p] Half an"$'"'"'\n~ '"'"'* && $s != *"all of it"* && $s == *"esc Stop"* ]]'
check "…with no ↩ action meanwhile" '[[ $s != *"↩ Ask"* ]]'
s=$(rf_snap "@same|q=typed early|enter")
check "a question typed meanwhile stays typed" '[[ $s == "? typed early "* && $(calls claude) == 1 ]]'
rf_snap "@same|q=" >/dev/null; settled
check "claude: the whole answer once, not doubled by its summary events" '[[ "$(print -r -- $s | grep -c "all of it")" == 1 && $s == *"| [p] Half an answer, then all of it."* ]]'
check "claude: web tools only, no MCP, none of the user's settings, its own session id" '[[ "$(last claude)" == *"argv: -p --tools WebSearch,WebFetch --allowedTools WebSearch,WebFetch --strict-mcp-config --setting-sources  --output-format stream-json --verbose --include-partial-messages --session-id "* ]]'
sleep 4.5
check "a harness that will not exit after answering is put down" '! kill -0 $(cat $T/claude.pid) 2>/dev/null'
sid=${${"$(last claude)"##*--session-id }%%$'\n'*}
rf_snap "@same|q=next|enter" >/dev/null; sleep 0.5
check "claude follow-up resumes that session" '[[ -n $sid && "$(grep "^argv:" $T/claude.log | tail -1)" == *"--resume $sid" ]]'
s=$(rf_snap "@same|esc")
check "esc stops a run in flight and stays in the chat" '[[ $s == *"| [bubble] next"*"| [dim] Stopped."* && $s == *"⌘N New Chat"*"= claude" ]]'
check "…keeping what had arrived" '[[ $s == *"| [bubble] next"*"| [p] Half an"* ]]'
check "esc again leaves" '[[ "$(rf_snap "@same|esc")" == *"# Suggestions"* ]]'

restart $'ai.harness = claude\nai.command = mine --flag\nai.timeout = 5'
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; ask "one"; ask "two"
check "ai.command wins over ai.harness, runs through the shell, and is named in the chat" '[[ "$(last mine)" == *"argv: --flag"* && $s == *"= custom" ]]'
check "its plain text is the answer, as Markdown" '[[ $s == *"| [h1] Heading"*"| [p] A plain text answer with code."* ]]'
check "every question carries the conversation" '[[ "$(last mine)" == *"User: one"*"Assistant: # Heading"*"User: two"* ]]'
rf_snap "@same|q=slow one|enter" >/dev/null; sleep 0.7; s=$(rf_snap "@same")
check "plain output streams too" '[[ $s == *"| [p] First part"* ]]'
rf_snap "@same|esc" >/dev/null; sleep 0.3
check "stopping kills the command" '! kill -0 $(cat $T/mine.pid) 2>/dev/null'
rf_snap "@same|q=slow again|enter" >/dev/null; sleep 0.7
s=$(rf_snap "root meanwhile|down|enter")   # not a question by its words: Ask AI is the row after Search Files
check "a question from the root while one is being answered waits in the box" '[[ $s == "? root meanwhile "* && $s == *"| [bubble] slow again"* ]]'
kill $RF_PID; wait $RF_PID 2>/dev/null; sleep 0.3
check "quitting rayfast takes the running harness with it" '! kill -0 $(cat $T/mine.pid) 2>/dev/null'
rf_start; rf_snap "|cmd=ai.ask" >/dev/null
rf_snap "@same|q=broken|enter" >/dev/null; settled
check "a failing command: its status and what it wrote to stderr" '[[ $s == *"No answer: ai.command exited with status 3."*"| [code] mine: model not found"* ]]'
rf_snap "@same|key=cmd+n|q=silent|enter" >/dev/null; sleep 7.5; s=$(rf_snap "@same")
check "nothing for ai.timeout seconds: stopped, and said so" '[[ $s == *"ai.command said nothing for 5 s and was stopped."* ]] && ! kill -0 $(cat $T/mine.pid) 2>/dev/null'
rf_snap "@same|q=one more|enter" >/dev/null; settled; rf_snap "@same|cmdenter" >/dev/null
check "⌘↩ puts the last answer on the clipboard for pasting, and closes" '[[ "$(pb)" == "# Heading"*"with \`code\`." && "$(rf_snap "@same")" == *"# Suggestions"* ]]'

# a query that reads as a question leads the root results: ↩ asks it
restart "ai.harness = codex"
mkdir -p $T/cfg/scripts; print -r -- $'#!/bin/sh\n# @raycast.title What Is My IP\n# @raycast.mode silent\ntrue' > $T/cfg/scripts/ip.sh; chmod +x $T/cfg/scripts/ip.sh
s=$(rf_snap "why is the sky blue")
check "a question leads: Ask AI first and selected, above Search Files" '[[ "$(print -r -- $s | sed -n 2,4p | tr "\n" "~")" == "# Use “why is the sky blue” with…~> Ask AI~  Search Files"* ]]'
check "…so does anything ending in a question mark, and a request" '[[ "$(rf_snap "rain tomorrow?" | sed -n 3p)" == "> Ask AI" && "$(rf_snap "translate good morning to french" | sed -n 3p)" == "> Ask AI" ]]'
check "four words that match nothing lead too; three do not" '[[ "$(rf_snap "zzqx yyqx wwqx vvqx" | sed -n 3p)" == "> Ask AI" && "$(rf_snap "zzqx yyqx wwqx" | sed -n 3p)" == "> Search Files"* ]]'
check "a question that is a command's name stays that command" '[[ "$(rf_snap "what is my ip" | sed -n 2,3p | tr "\n" "~")" == "# Results~> What Is My IP"* ]]'
check "a question the launcher answers itself stays a conversion" '[[ "$(rf_snap "what time is it in tokyo" | sed -n 2p)" == "# Calculator" ]]'
check "one word is never a question" '[[ "$(rf_snap "why" | grep "^>")" != "> Ask AI" ]]'
s=$(rf_snap "why is the sky blue|enter"); settled
check "↩ on it asks" '[[ $s == *"| [bubble] why is the sky blue"*"from codex."* ]]'
restart $'ai.harness = codex\nai.detect = off'
check "ai.detect = off: Search Files leads again" '[[ "$(rf_snap "why is the sky blue" | sed -n 2,4p | tr "\n" "~")" == "# Use “why is the sky blue” with…~> Search Files"*"~  Ask AI~" ]]'

# pictures: ⌘V with one on the clipboard attaches it to the next question
clip() { RF_PASTEBOARD=rayfast-test-$$ $RF_BIN --run clipboard "$@"; }
pbpic() { osascript -l JavaScript -e "ObjC.import('AppKit'); var pb = \$.NSPasteboard.pasteboardWithName('rayfast-test-$$'); pb.clearContents; pb.setDataForType(\$.NSData.dataWithContentsOfFile('$1'), 'public.png'); pb.setStringForType('$2', 'public.utf8-plain-text')" >/dev/null; }   # a picture and a string, as a browser's Copy Image leaves them
att() { print -l $T/data/ai/attach/*/*(N); }
sips -z 300 400 $T/dot.png --out $T/shot.png >/dev/null 2>&1
sips -s format tiff -z 2600 3000 $T/dot.png --out $T/big.tiff >/dev/null 2>&1
for i in 2 3 4 5; do sips -z $((300 + i)) 400 $T/dot.png --out $T/shot$i.png >/dev/null 2>&1; done
print "notes" > $T/notes.txt
restart "ai.harness = codex"
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null
clip pb-set-data public.png $T/shot.png
s=$(rf_snap "@same|paste")
check "⌘V with a picture: it waits in the search bar, with a way to take it back" '[[ $s == *"${nl}& "*".png${nl}"* && $s == *"[Ask about this picture…]"* && $s == *"⌫ Remove Picture"* && $s == "?  ["* ]]'
check "…and full size at the end of the conversation, with what ↩ will do" '[[ $s == *"| [image] "*".png "<->"x"<->"${nl}| [draft] Picture attached. Type a question, or press ↩ to ask what it is."* && $s != *"Ask anything"* ]]'
s2=$(rf_snap "@same|paste")
check "⌘V again with the same picture: still one, and it says so" '[[ $(print -r -- $s2 | grep -c "^& ") == 1 && $(att | wc -l) -eq 1 && $s2 == *"= That picture is already attached" ]]'
check "it is a file of this chat, readable by no one else" '[[ $(att | wc -l) -eq 1 && "$(stat -f %Lp $(att))" == 600 ]]'
rf_png $T/bar.png "@same"
check "it is drawn in the search bar, in colour or not: something is there" '[[ -s $T/bar.png ]]'
s=$(rf_snap "@same|delete")
check "⌫ in the empty box takes it away, file and all, and stays in the chat" '[[ $s != *"${nl}& "* && -z "$(att)" && $s == *"[Ask anything…]"* ]]'
check "⌫ again leaves the chat, as before" '[[ "$(rf_snap "@same|delete")" == *"# Suggestions"* ]]'
rf_snap "|cmd=ai.ask" >/dev/null; clip pb-set-data public.png $T/shot.png; rf_snap "@same|paste" >/dev/null
ask "what is in it"
check "codex gets it as an image argument that cannot swallow the next one" '[[ "$(last codex)" == *"argv: exec --image=/"*"/data/ai/attach/"*".png --skip-git-repo-check --json"* ]]'
check "the picture sits under its question, and the bar is empty again" '[[ $s == *"| [bubble] what is in it${nl}| [image] "*".png "<->"x"<->"${nl}"* && $s != *"${nl}& "* ]]'
clip pb-set-data public.tiff $T/big.tiff; rf_snap "@same|paste" >/dev/null; ask "and this one"
f=${${"$(last codex)"##*--image=}%% *}
check "a follow-up's picture goes with the resumed session" '[[ "$(last codex)" == *"argv: exec resume --image="*" --skip-git-repo-check"*" thread-1 -"* ]]'
check "a big TIFF is redrawn as PNG or JPEG, 2000 px at most" '[[ $f == *.(png|jpg) && $(sips -g pixelWidth $f | awk "/pixelWidth/ {print \$2}") == 2000 ]]'
clip pb-set-data public.png $T/shot.png; rf_snap "@same|paste" >/dev/null
s=$(rf_snap "@same|enter"); settled
check "a picture alone is asked about, and the question says so" '[[ $s == *"| [bubble] What is this?${nl}| [image]"* ]]'
clip pb-set "plain words"; s=$(rf_snap "@same|paste")
check "text is still pasted as text" '[[ $s == "? plain words "* && $s != *"${nl}& "* ]]'
clip pb-set "cells from a sheet" public.png=rendering; s=$(rf_snap "@same|q=|paste")
check "text that comes with a picture of itself is text" '[[ $s == "? cells from a sheet "* && $s != *"${nl}& "* ]]'
pbpic $T/shot.png "https://example.com/cat.png"; s=$(rf_snap "@same|q=|paste")
check "a copied web image comes with its address: the picture is taken, the address is not typed" '[[ $s == "?  ["* && $s == *"${nl}& "*".png${nl}"* ]]'
clip pb-set-files $T/shot2.png $T/notes.txt; s=$(rf_snap "@same|paste")
check "image files copied in Finder are attached, other files are not" '[[ $(print -r -- $s | grep -c "^& ") == 2 && $s == *"| [draft] 2 pictures attached."* ]]'
clip pb-set-files $T/notes.txt; s=$(rf_snap "@same|paste")
check "a copied file that is no picture is not ours" '[[ $(print -r -- $s | grep -c "^& ") == 2 ]]'
clip pb-set-files $T/shot3.png $T/shot4.png $T/shot5.png; s=$(rf_snap "@same|paste")
check "four at most, and it says so" '[[ $(print -r -- $s | grep -c "^& ") == 4 && $s == *"= Four pictures at most" ]]'
kill $RF_PID; wait $RF_PID 2>/dev/null; rf_start; s=$(rf_snap "|cmd=ai.ask")
check "pictures not sent yet are still there after a restart" '[[ $(print -r -- $s | grep -c "^& ") == 4 ]]'
pend=(${(f)"$(print -r -- $s | sed -n 's/^& //p')"}); for f in $pend[1,3]; do touch -t 202001010000 $T/data/ai/attach/*/$f; done; s=$(rf_snap "|cmd=ai.ask")
check "…but ones left from an earlier visit are dropped, files and all" '[[ $(print -r -- $s | grep -c "^& ") == 1 && $s == *"& $pend[4]"* && -z "$(print -l $T/data/ai/attach/*/$pend[1](N))" ]]'
touch -t 202001010000 $T/data/ai/attach/*/$pend[4]; clip pb-set-data public.png $T/shot.png; s=$(rf_snap "|paste")
check "…and a paste from the launcher brings only its own picture" '[[ $(print -r -- $s | grep -c "^& ") == 1 && $s == *"| [draft] Picture attached."* ]]'
rf_snap "@same|key=cmd+n" >/dev/null
check "⌘N: the pictures that were waiting go, and the chat steps aside" '[[ "$(rf_snap "@same")" != *"${nl}& "* && "$(rf_snap "@same")" == *"⌘L Last Chat"* && "$(rf_snap "@same")" != *"[bubble]"* ]]'
s=$(rf_snap "@same|key=cmd+l")
check "⌘L brings the last chat back, its pictures with it" '[[ $s == *"| [bubble] what is in it${nl}| [image] "*".png "<->"x"<->"${nl}"* && $s == *"[bubble] What is this?"* ]]'
n0=$(calls codex); rf_snap "why is the sky blue today|enter" >/dev/null; settled
check "a question from the launcher starts a new chat, not a resumed one" '[[ $(print -r -- $s | grep -c "\[bubble\]") == 1 && $s == *"[bubble] why is the sky blue today"* && $(calls codex) == $((n0 + 1)) && "$(last codex)" != *"exec resume"* ]]'
s=$(rf_snap "|cmd=ai.ask")
check "the Ask AI command opens the chat as it was left" '[[ $s == *"[bubble] why is the sky blue today"* ]]'
s=$(rf_snap "@same|key=cmd+l")
check "⌘L from there: the one before, and ⌘L again: back" '[[ $s == *"[bubble] what is in it"* && $s != *"sky blue"* && "$(rf_snap "@same|key=cmd+l")" == *"[bubble] why is the sky blue today"* ]]'
ask "and at night"
check "a follow-up in the chat resumes its own session" '[[ "$(last codex)" == *"exec resume"* ]]'
rf_snap "@same|key=cmd+n" >/dev/null; rf_snap "@same|key=cmd+n" >/dev/null
clip pb-set-data public.png $T/shot.png
s=$(rf_snap "what does this say|paste")
check "⌘V in the launcher itself opens the chat with the picture, the words still typed" '[[ $s == "? what does this say [Ask about this picture…]"* && $s == *"${nl}& "*".png${nl}"* && $s == *"| [draft] Picture attached."* ]]'
clip pb-set "typed"; check "…and text pasted there is text, as ever" '[[ "$(rf_snap "|paste")" == "? typed "*"# Results"* || "$(rf_snap "|paste")" == "? typed "*"# Use"* ]]'

restart "ai.harness = claude"
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; clip pb-set-data public.png $T/shot.png; rf_snap "@same|paste" >/dev/null
rf_snap "@same|q=read it|enter" >/dev/null; sleep 2.5; settled
lc() { grep "^$1: " $T/claude.log | tail -1; }   # the stand-in claude never returns, so its log has no record ends: the last line of a kind
check "claude: the question as one streamed message, the picture inside as base64" '[[ "$(lc argv)" == *"--input-format stream-json --session-id "* && "$(lc stdin)" == "stdin: {"*"\"type\":\"image\""* && "$(lc stdin)" == *"\"media_type\":\"image/png\""* && "$(lc stdin)" == *"\"data\":\"iVBOR"* && "$(lc stdin)" == *"\"type\":\"text\""* && "$(lc stdin)" == *"read it"* ]]'
rf_snap "@same|q=no picture now|enter" >/dev/null; sleep 2.5; settled
check "…and without one, plain text as before" '[[ "$(lc argv)" != *"--input-format"* && "$(lc stdin)" == "stdin: no picture now" ]]'

restart "ai.harness = gemini"
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; clip pb-set-data public.png $T/shot.png; rf_snap "@same|paste" >/dev/null; ask "look"
g=${${"$(last gemini)"##*@}%%$'\n'*}
check "gemini: the picture is linked into its folder and named in the prompt" '[[ $g == *.png && -s "$(print -l $T/data/ai/work/*/$g(N))" ]]'
restart $'ai.harness = opencode\nai.model = some/model'
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; clip pb-set-data public.png $T/shot.png; rf_snap "@same|paste" >/dev/null; ask "look"
check "opencode: the picture as an attached file" '[[ "$(last opencode)" == *"argv: run --agent plan --format json -m some/model -f /"*"/data/ai/attach/"*".png -- "*"look"* ]]'
restart $'ai.command = mine'
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; clip pb-set-data public.png $T/shot.png; rf_snap "@same|paste" >/dev/null; ask "look"
check "ai.command: the pictures' paths in RF_AI_IMAGE and RF_AI_IMAGES" '[[ "$(last mine)" == *"images: /"*"/data/ai/attach/"*".png|/"*"/data/ai/attach/"*".png"* ]]'
ask "again"
check "…and only with the question they came with; later the transcript says there was one" '[[ "$(last mine)" == *"images: |"* && "$(last mine)" == *"User: [with a picture, not shown again] look"* ]]'

rm $T/bin/codex; restart "ai.harness = codex"
rf_snap "|cmd=ai.ask|key=cmd+n" >/dev/null; ask "anyone there"
check "a harness that is not installed" '[[ $s == *"codex is not installed: it is not on the PATH your Terminal has."* ]]'
restart "ai.harness = chatgpt"
s=$(rf_snap "|cmd=ai.ask|q=hello|enter")
check "an unknown harness name: the choices, and the question stays typed" '[[ $s == *"No harness called “chatgpt”."* && $s == "? hello "* ]]'

check "nothing left running" '[[ -z "$(pgrep -f "$T/bin/")" ]]'
rf_stop
exit $bad
