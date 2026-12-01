#!/bin/zsh
# The text pane (View->text in rf.h, text.m): Markdown blocks, scrolling, following the end, ↩, shortcuts, link clicks.
# Driven through the snapshot hook's `text=<file>` step, which opens a text view on a Markdown file.
cd ${0:A:h:h}
source tests/mod.sh
bad=0; check() { if eval "$2"; then print "ok   $1"; else print "FAIL $1"; bad=1; fi }
export RF_NOOPEN=1
rf_dirs; md=$RF_T/doc.md
cat > $md <<'EOF'
> a question with `code`

# Title

Use **`du`** and *find*, ***both***, ~~neither~~; snake_case_name and 2*3*4 stay, \*escaped\* too.
A [link](https://example.com/docs) and a bare https://example.org/a_b.

1. one
2. two
   continued
- bullet
  - nested

```sh
du -sh ~/* | sort -rh
```

| Tool | Use |
|---|---|
| `du` | **folders** |

---

A closing paragraph.

And one more.

### Unfinished **bold
EOF
rf_start
s=$(rf_snap "|text=$md")
check "quote, with inline code unwrapped" '[[ $s == *"| [quote] a question with code"* ]]'
check "heading" '[[ $s == *"| [h1] Title"* ]]'
check "bold, italic, strike lose their marks" '[[ $s == *"| [p] Use du and find, both, neither; "* ]]'
check "snake_case, 2*3*4 and escapes are literal" '[[ $s == *"snake_case_name and 2*3*4 stay, *escaped* too."* ]]'
check "links keep their target; a bare URL is a link without its full stop" '[[ $s == *"A link <https://example.com/docs> and a bare https://example.org/a_b."* ]]'
check "numbered items, with a continuation line" '[[ $s == *"| [li] 1. one"* && $s == *"| [li] 2. two⏎continued"* ]]'
check "bullets nest" '[[ $s == *"| [li] • bullet"* && $s == *"| [li1] • nested"* ]]'
check "fenced code is verbatim" '[[ $s == *"| [code] du -sh ~/* | sort -rh"* ]]'
check "table: header and rows, separator dropped" '[[ $s == *"| [table] Tool | Use⏎du | folders"* ]]'
check "rule" '[[ $s == *"| [hr]"* ]]'
check "an unclosed ** is shown as typed" '[[ $s == *"| [h3] Unfinished **bold"* ]]'
check "footer: both actions, the shortcut it lists, and the hint" '[[ $s == *"↩ Send"*"⌘↩ Send Loudly"*"⌘N Clear"*"= text view"* ]]'
check "no rows" '[[ $s != *$'"'"'\n> '"'"'* ]]'

end=${${(M)${(f)s}:#\^ *}##* of }
check "opens at its end" '[[ $end -gt 0 && $s == *"^ $end of $end"* ]]'
check "↑ scrolls up one step" '[[ "$(rf_snap "@same|up")" == *"^ $((end - 40)) of $end"* ]]'
check "typing does not move the text" '[[ "$(rf_snap "@same|q=hello")" == *"^ $((end - 40)) of $end"* ]]'
check "page up stops at the top" '[[ "$(rf_snap "@same|pageup|pageup|pageup")" == *"^ 0 of $end"* ]]'

# links (pane coordinates): the labelled link sits on the paragraph's second line
hit() { rf_snap "@same|click=$1" | grep '^@ '; }
found=""; for yy in {90..160..4}; do for xx in {30..80..6}; do r=$(hit $xx,$yy); [[ -n $r ]] && { found=$r; break 2; }; done; done
check "a click on a link opens it" '[[ $found == "@ https://example.com/docs" ]]'
check "a click on plain text opens nothing" '[[ -z "$(hit 300,40)" ]]'
# the same spot, three targets: only the web one opens (the text may be a model's)
at() { print -r -- "[here]($1)" > $RF_T/link.md; rf_snap "|text=$RF_T/link.md|click=34,24" | grep '^@ '; }
check "a web link at that spot opens" '[[ "$(at https://example.com/x)" == "@ https://example.com/x" ]]'
check "a file: link there does not" '[[ -z "$(at file:///etc/passwd)" ]]'
check "an app's URL scheme there does not" '[[ -z "$(at slack://open)" ]]'
rf_snap "|text=$md" >/dev/null

# growth: a view at its end follows it, a view scrolled up stays put
rf_snap "@same|pagedown|pagedown|pagedown" >/dev/null
print "\nmore\n\nand more\n\nand more\n\nand more" >> $md
s=$(rf_snap "@same|refresh"); end2=${${(M)${(f)s}:#\^ *}##* of }
check "new text at the end is followed" '[[ $end2 -gt $end && $s == *"^ $end2 of $end2"* ]]'
rf_snap "@same|up|up" >/dev/null
print "\nlater\n\nlater still" >> $md
s=$(rf_snap "@same|refresh"); end3=${${(M)${(f)s}:#\^ *}##* of }
check "…but not while reading further up" '[[ $end3 -gt $end2 && $s == *"^ $((end2 - 80)) of $end3"* ]]'

s=$(rf_snap "@same|q=  next question |enter")
check "↩ hands the trimmed query to the view, which clears it" '[[ $s == "?  [Type…]"* && $s == *"| [quote] next question"* ]]'
check "⌘↩ is the second action" '[[ "$(rf_snap "@same|q=again|cmdenter")" == *"| [quote] AGAIN"* ]]'
s=$(rf_snap "@same|key=cmd+n")
check "the view's own shortcut runs" '[[ $s != *"| ["* && $s == *"^ 0 of 0"* ]]'
check "esc leaves the view" '[[ "$(rf_snap "@same|esc")" == *"# Suggestions"* ]]'

# what a view can say beyond Markdown: bubbles (what the reader said), a centred note, an aside; and that more is coming
print -r -- $'::: center\n**Nothing yet.**\nAsk something.\n:::' > $md
check "a centred note" '[[ "$(rf_snap "|text=$md")" == *"| [center] Nothing yet.⏎Ask something."* ]]'
{ print -r -- $'::: bubble\nfirst *question*\n:::\n'; for i in {1..30}; do print "Paragraph $i of the first answer.\n"; done; print -r -- $'::: bubble\nsecond question\n:::\n\nA short answer.\n\n::: dim\nStopped.\n:::'; } > $md
s=$(rf_snap "|text=$md"); at=${${${(M)${(f)s}:#\^ *}#\^ }% of *}; of=${${(M)${(f)s}:#\^ *}##* of }
check "bubbles and asides are blocks of their own" '[[ $s == *"| [bubble] first question"* && $s == *"| [bubble] second question"$'"'"'\n'"'"'"| [p] A short answer."$'"'"'\n'"'"'"| [dim] Stopped."* ]]'
check "the view opens with the last bubble at its top, with room below it to stay there" '[[ $at -gt 800 && $at == $of ]]'
print "\nmore of the answer\n\nand more" >> $md
check "text arriving under the bubble does not move it" '[[ "$(rf_snap "@same|refresh")" == *"^ $at of $at"* ]]'
for i in {1..30}; do print "\nline $i"; done >> $md
s=$(rf_snap "@same|refresh")
check "…nor does an answer that outgrows the view" '[[ $s == *"^ $at of "* && ${${(M)${(f)s}:#\^ *}##* of } -gt $at ]]'
check "scrolled down to the end, it is followed again" '[[ "$(rf_snap "@same|pagedown|pagedown|pagedown|pagedown"; print "\nlast" >> $md; rf_snap "@same|refresh")" == *"| [p] last"*"^ "(<->)" of "(<->)* ]] && s=$(rf_snap "@same") && [[ ${${${(M)${(f)s}:#\^ *}#\^ }% of *} == ${${(M)${(f)s}:#\^ *}##* of } ]]'
print -r -- $'::: bubble\nq\n:::' > $md; of0=${${(M)${(f)"$(rf_snap "|text=$md")"}:#\^ *}##* of }
print -n "" > $md.busy; s=$(rf_snap "|text=$md")
check "busy: a spinner under the last block, with nothing beside it" '[[ $s == *"| [bubble] q"$'"'"'\n~ \n'"'"'* ]]'
print "Searching the web" > $md.busy
check "…or with what is going on" '[[ "$(rf_snap "@same|refresh")" == *$'"'"'\n~ Searching the web\n'"'"'* ]]'
rm $md.busy
check "…gone when the text is complete" '[[ "$(rf_snap "@same|refresh")" != *$'"'"'\n~ '"'"'* ]]'
print -r -- $'| | |\n|---|---|\n| Took office | 2022 |\n| Term | 5 years |' > $md
check "a table whose header is blank has no header row" '[[ "$(rf_snap "|text=$md")" == *"| [table] Took office | 2022⏎Term | 5 years"* ]]'

# copy buttons ("⧉ x,y" in the snapshot, top to bottom) and pictures
nl=$'\n'; pb() { RF_PASTEBOARD=rayfast-test-$$ $RF_BIN --run snippets pb-get; }
print 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==' | base64 -d > $RF_T/dot.png
sips -z 900 1800 $RF_T/dot.png --out $RF_T/big.png >/dev/null 2>&1
print -r -- "::: bubble${nl}what I *asked*${nl}:::${nl}${nl}Run this:${nl}${nl}\`\`\`sh${nl}du -sh ~/*  |  sort -rh${nl}\`\`\`${nl}${nl}![a picture]($RF_T/big.png)${nl}${nl}![gone]($RF_T/none.png)${nl}${nl}![remote](https://example.com/a.png)${nl}${nl}::: copy${nl}whole-answer${nl}:::" > $md
s=$(rf_snap "|text=$md"); pts=(${${(M)${(f)s}:#⧉ *}#⧉ })
check "a picture on this Mac is shown, scaled to fit" '[[ $s == *"| [image] big.png 420x210"* ]]'
check "one that is not there says so; one on the web stays a link, not fetched" '[[ $s == *"| [image] none.png (missing)"* && $s == *"| [p] !remote <https://example.com/a.png>"* ]]'
check "a bubble, a code block, a picture and a copy block each have a button" '[[ $#pts == 4 && $s == *"| [copy] whole-answer"* ]]'
rf_snap "@same|click=$pts[1]" >/dev/null
check "the bubble's copies what was said" '[[ "$(pb)" == "what I asked" ]]'
rf_snap "@same|click=$pts[2]" >/dev/null
check "the code block's copies the code, verbatim" '[[ "$(pb)" == "du -sh ~/*  |  sort -rh" ]]'
rf_snap "@same|click=$pts[4]" >/dev/null
check "a copy block hands its id to the view" '[[ "$(pb)" == "action whole-answer" ]]'
check "a click on the picture opens the file" '[[ "$(rf_snap "@same|click=$((${pts[3]%,*} - 200)),$((${pts[3]#*,} + 60))")" == *"${nl}@ "*/big.png* ]]'

print '```\nstill arriving' > $md
check "a fence with no end yet is already code" '[[ "$(rf_snap "|text=$md")" == *"| [code] still arriving"* ]]'
rf_stop
exit $bad
