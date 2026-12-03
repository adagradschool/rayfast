// ai.m — Ask AI: a conversation with the coding agent already on this Mac, in the launcher's text pane.
//
//   ai.harness = codex | claude | gemini | opencode     which one answers (default codex)
//   ai.command = llm -m some-model                      or any command: the conversation on stdin, the answer on stdout
//   ai.model   = …                                      passed to the harness as its model, when set
//   ai.timeout = 120                                    seconds without any output before a run is stopped
//   ai.detect  = off                                    a query that reads as a question no longer leads the root results
//
// The harness runs out of process, once per question, and nothing is loaded or kept running between questions. A
// follow-up resumes the harness's own session where it has one (the id is all that is kept); when that fails, or for
// ai.command, the conversation so far is sent again as the prompt. The conversation itself is a plist in rfDataDir(),
// so it survives the respawn and is there the next time Ask AI opens.
//
// Pictures: ⌘V with a picture on the clipboard (a screenshot, a copied image, an image file copied in Finder) attaches it
// to the next question, in the chat or straight from the launcher's own search box. It is kept as a file in rfDataDir()
// and handed to the harness the way that harness takes pictures. A query that reads as a question leads the root results
// (Cmd->lead), so ↩ asks it.
#import "rf.h"
#include <spawn.h>
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/stat.h>
extern char **environ;

enum { H_CODEX, H_CLAUDE, H_GEMINI, H_OPENCODE, H_CUSTOM, H_NONE };
static const char *const NAMES[] = {"codex", "claude", "gemini", "opencode", "custom"};

@interface AIRun : NSObject { @public
    int kind, attempt; pid_t pid; BOOL resumed, retried, finished, stopped, done, local;
    NSString *question, *prompt, *session, *status; NSMutableArray<NSString *> *notes;
    NSArray<NSString *> *images;   // pictures sent with the question (files of ours)
    NSMutableString *text, *err, *stray; NSMutableData *line;
    double started, lastOut;
}
@end
@implementation AIRun
@end

static NSMutableArray<NSMutableDictionary *> *gTurns;   // {q, a, notes (what it said on the way, if anything)} or {q, a (what arrived), err (a sentence), detail (the harness's own words)}; sent = the pictures that went with q
static NSMutableArray<NSString *> *gPending;             // pictures pasted for the next question
static NSString *gSession, *gSessionOf, *gChat;          // the harness's session, which harness (and model) it belongs to, this chat's folder name
static AIRun *gRun;
static View *gView;                                      // set while our view is the one on screen
static NSString *gText; static BOOL gDirty = YES;
static NSTimer *gTick;
static NSString *gNote;                                  // a passing footer note ("Copied")

#pragma mark settings and state

static int harnessKind(NSString **name) {
    if (trim(rfSetting(@"ai.command", @"")).length) { if (name) *name = @"custom"; return H_CUSTOM; }
    NSString *h = trim(rfSetting(@"ai.harness", @"codex")).lowercaseString;
    if (name) *name = h;
    for (int i = 0; i < H_CUSTOM; i++) if ([h isEqual:@(NAMES[i])]) return i;
    return H_NONE;
}
static NSString *sessionKey(void) {   // a session is only good for the harness and model that made it
    NSString *n; harnessKind(&n);
    return [NSString stringWithFormat:@"%@/%@/%@", n, trim(rfSetting(@"ai.model", @"")), trim(rfSetting(@"ai.command", @""))];
}
static NSString *aiDir(void) {
    NSString *d = [rfDataDir() stringByAppendingPathComponent:@"ai"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static NSString *chatPath(void) { return [aiDir() stringByAppendingPathComponent:@"chat.plist"]; }
// Each chat runs its harness in a folder of its own, empty: an agent started there has no project to wander into, and
// "the latest session in this folder" (all gemini can resume) is this chat's.
static NSString *workDir(void) {
    NSString *d = [[aiDir() stringByAppendingPathComponent:@"work"] stringByAppendingPathComponent:gChat];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static void load(void) {
    if (gTurns) return;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:chatPath()];
    gTurns = [NSMutableArray array];
    for (NSDictionary *t in [d[@"turns"] isKindOfClass:NSArray.class] ? d[@"turns"] : @[])
        if ([t isKindOfClass:NSDictionary.class] && [t[@"q"] isKindOfClass:NSString.class]) [gTurns addObject:[t mutableCopy]];
    gSession = [d[@"session"] isKindOfClass:NSString.class] ? d[@"session"] : nil;
    gSessionOf = [d[@"sessionOf"] isKindOfClass:NSString.class] ? d[@"sessionOf"] : nil;
    gChat = [d[@"chat"] isKindOfClass:NSString.class] && [d[@"chat"] length] ? d[@"chat"] : NSUUID.UUID.UUIDString.lowercaseString;
    gPending = [NSMutableArray array];
    for (NSString *p in [d[@"pending"] isKindOfClass:NSArray.class] ? d[@"pending"] : @[])
        if ([p isKindOfClass:NSString.class] && [NSFileManager.defaultManager fileExistsAtPath:p]) [gPending addObject:p];
    gDirty = YES;
}
// Pasted pictures are files of this chat, apart from the harness's folder (which stays empty): gone with the chat.
static NSString *attachDir(void) {
    NSString *d = [[aiDir() stringByAppendingPathComponent:@"attach"] stringByAppendingPathComponent:gChat];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];
    return d;
}
static void dropSent(NSDictionary *turn) {   // a turn is leaving the conversation: its pictures go with it
    for (NSString *p in [turn[@"sent"] isKindOfClass:NSArray.class] ? turn[@"sent"] : @[])
        if ([p isKindOfClass:NSString.class] && [p hasPrefix:[aiDir() stringByAppendingPathComponent:@"attach"]]) [NSFileManager.defaultManager removeItemAtPath:p error:nil];
}
static void save(void) {
    while (gTurns.count > 60) { dropSent(gTurns[0]); [gTurns removeObjectAtIndex:0]; }
    NSMutableDictionary *d = [@{@"turns": gTurns, @"chat": gChat} mutableCopy];
    if (gPending.count) d[@"pending"] = gPending;
    if (gSession) { d[@"session"] = gSession; d[@"sessionOf"] = gSessionOf ?: @""; }
    [d writeToFile:chatPath() atomically:YES];
}

#pragma mark pictures

// A picture as every harness takes it: PNG or JPEG, at most 2000 px on its long side and about 3.5 MB (past that the
// models refuse it or scale it down themselves). One that already is goes in as it came; anything else (TIFF from a
// copy, HEIC, a 5K screenshot) is redrawn once. Returns the file, or nil when the data is not a picture.
static const NSUInteger PIC_BYTES = 3500000;
static NSString *storePicture(NSData *d) {
    if (!d.length || d.length > (64u << 20)) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!src || !CGImageSourceGetCount(src)) { if (src) CFRelease(src); return nil; }
    NSString *uti = (__bridge NSString *)CGImageSourceGetType(src);
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    double pw = [props[(id)kCGImagePropertyPixelWidth] doubleValue], ph = [props[(id)kCGImagePropertyPixelHeight] doubleValue];
    BOOL jpeg = [uti isEqual:@"public.jpeg"], png = [uti isEqual:@"public.png"];
    NSString *base = [attachDir() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString.lowercaseString substringToIndex:8]];
    NSString *out = nil;
    if (pw < 1 || ph < 1) {}
    else if ((jpeg || png) && MAX(pw, ph) <= 2000 && d.length <= PIC_BYTES && [props[(id)kCGImagePropertyOrientation] intValue] <= 1) {
        out = [base stringByAppendingPathExtension:jpeg ? @"jpg" : @"png"];
        if (![d writeToFile:out atomically:YES]) out = nil;
    } else {
        CGImageRef im = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @2000});
        // a photograph stays a JPEG; anything else is tried as PNG first (sharp text in a screenshot) and falls back to JPEG when that is too big
        for (int pass = jpeg ? 1 : 0; im && pass < 2 && !out; pass++) {
            NSString *f = [base stringByAppendingPathExtension:pass ? @"jpg" : @"png"];
            CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:f], pass ? CFSTR("public.jpeg") : CFSTR("public.png"), 1, NULL);
            if (!dst) continue;
            CGImageDestinationAddImage(dst, im, (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @0.85});
            BOOL ok = CGImageDestinationFinalize(dst); CFRelease(dst);
            NSUInteger size = [[NSFileManager.defaultManager attributesOfItemAtPath:f error:nil] fileSize];
            if (ok && size && (pass || size <= PIC_BYTES)) out = f;
            else [NSFileManager.defaultManager removeItemAtPath:f error:nil];
        }
        if (im) CGImageRelease(im);
    }
    CFRelease(src);
    if (out) chmod(out.fileSystemRepresentation, 0600);
    return out;
}
// Pictures pasted and never sent belong to the visit they were pasted in: on a later one (the chat opened again, or a
// new paste from the launcher) they would ride along with a question about something else. A few minutes' grace covers
// a launcher closed by accident.
static void dropStale(void) {
    BOOL any = NO; NSDate *now = NSDate.date;
    for (NSString *p in [gPending copy]) {
        NSDate *m = [[NSFileManager.defaultManager attributesOfItemAtPath:p error:nil] fileModificationDate];
        if (m && [now timeIntervalSinceDate:m] < 180) continue;
        [NSFileManager.defaultManager removeItemAtPath:p error:nil]; [gPending removeObject:p]; any = YES;
    }
    if (any) save();
}
static BOOL oneLink(NSString *s) {   // what a browser puts beside a copied image: its address, nothing to type
    s = trim(s);
    return ([s hasPrefix:@"http://"] || [s hasPrefix:@"https://"] || [s hasPrefix:@"file://"] || [s hasPrefix:@"data:"]) && [s rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound;
}
// The clipboard's pictures, added to gPending. Returns how many were added; 0 means "not a picture: paste it as text"
// (plain text, files that are not images, and text that merely comes with a rendering of itself, as a spreadsheet's
// cells do). *why is set, and -1 returned, when it was a picture that could not be taken.
static int takePictures(NSPasteboard *pb, NSString **why) {
    static NSArray *exts, *types;
    if (!exts) {
        exts = @[@"png", @"jpg", @"jpeg", @"gif", @"webp", @"heic", @"heif", @"tiff", @"tif", @"bmp"];
        types = @[@"public.png", @"public.jpeg", @"public.heic", @"com.compuserve.gif", @"org.webmproject.webp", @"public.tiff"];
    }
    NSMutableArray<NSData *> *found = [NSMutableArray array];
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count) {   // copied in Finder: the image files among them
        for (NSURL *u in urls) {
            if (![exts containsObject:u.pathExtension.lowercaseString]) continue;
            NSData *d = [NSData dataWithContentsOfURL:u options:NSDataReadingMappedIfSafe error:nil];
            if (d) [found addObject:d];
        }
        if (!found.count) return 0;
    } else {
        NSString *type = [pb availableTypeFromArray:types];
        NSString *s = [pb stringForType:NSPasteboardTypeString];
        if (!type || (trim(s ?: @"").length && !oneLink(s))) return 0;
        NSData *d = [pb dataForType:type];
        if (!d.length) return 0;
        [found addObject:d];
    }
    int n = 0;
    for (NSData *d in found) {
        if (gPending.count >= 4) { *why = @"Four pictures at most"; break; }
        NSString *f = storePicture(d);
        if (!f) { if (!*why) *why = @"That picture could not be read"; continue; }
        // ⌘V twice is one picture, not two: the same bytes are already waiting
        NSData *mine = [NSData dataWithContentsOfFile:f options:NSDataReadingMappedIfSafe error:nil]; BOOL dup = NO;
        for (NSString *p in gPending) if ([mine isEqual:[NSData dataWithContentsOfFile:p options:NSDataReadingMappedIfSafe error:nil]]) dup = YES;
        if (dup) { [NSFileManager.defaultManager removeItemAtPath:f error:nil]; if (!*why) *why = @"That picture is already attached"; continue; }
        [gPending addObject:f]; n++;
    }
    return n ? n : -1;
}

#pragma mark the text

static NSString *escaped(NSString *s) {   // a question is shown as typed, not read as Markdown
    NSMutableString *o = [NSMutableString string];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\n') { [o appendString:@" "]; continue; }
        if (c < 128 && strchr("\\`*_~[]<>#|", c)) [o appendString:@"\\"];
        [o appendFormat:@"%C", c];
    }
    return o;
}
static NSString *tidy(NSString *s) {   // an error to show: no colour codes, not a screenful
    NSMutableString *o = [NSMutableString string];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == 27 && i + 1 < s.length && [s characterAtIndex:i + 1] == '[') {
            for (i += 2; i < s.length && !isalpha([s characterAtIndex:i]); i++) {}
            continue;
        }
        [o appendFormat:@"%C", c];
    }
    NSString *t = [o stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return t.length > 600 ? [[t substringToIndex:600] stringByAppendingString:@"…"] : t;
}
static void appendNotes(NSMutableString *o, NSArray *notes) {   // each as an aside: its words, without a line that would end the aside early
    for (NSString *n in [notes isKindOfClass:NSArray.class] ? notes : @[]) {
        if (![n isKindOfClass:NSString.class]) continue;
        NSMutableArray *ls = [NSMutableArray array];
        for (NSString *l in [n componentsSeparatedByString:@"\n"]) if (trim(l).length && ![trim(l) hasPrefix:@":::"]) [ls addObject:trim(l)];
        if (ls.count) [o appendFormat:@"::: dim\n%@\n:::\n\n", [ls componentsJoinedByString:@"\n"]];
    }
}
static void appendPictures(NSMutableString *o, NSArray *paths) {   // the pictures that went with a question, under its bubble
    for (NSString *p in [paths isKindOfClass:NSArray.class] ? paths : @[])
        if ([p isKindOfClass:NSString.class] && ![p containsString:@"\n"] && ![p containsString:@")"]) [o appendFormat:@"![mine](%@)\n\n", p];
}
static BOOL hasPrev(void);
static NSString *buildText(void) {
    NSString *name; int kind = harnessKind(&name);
    NSMutableString *o = [NSMutableString string];
    if (kind == H_NONE)
        [o appendFormat:@"**No harness called “%@”.** Set `ai.harness` to `codex`, `claude`, `gemini` or `opencode` in the config (⌘,), or set `ai.command` to a command of your own.\n\n", escaped(name)];
    if (!gTurns.count && !gRun && !gPending.count && kind != H_NONE) {
        NSString *who = kind == H_CUSTOM ? @"your `ai.command`" : [NSString stringWithFormat:@"`%@`, running on this Mac", name];
        [o appendFormat:@"::: center\n**Ask anything**, then ask what follows from it.\nAnswers come from %@.\n`ai.harness` in the config (⌘,) picks another.%@\n:::\n", who, hasPrev() ? @"\n⌘L brings back your last chat." : @""];
    }
    int n = 0;
    for (NSDictionary *t in gTurns) {
        [o appendFormat:@"::: bubble\n%@\n:::\n\n", escaped(t[@"q"])];
        appendPictures(o, t[@"sent"]);
        appendNotes(o, t[@"notes"]);
        if ([t[@"a"] length]) [o appendFormat:@"%@\n\n", t[@"a"]];
        for (NSString *p in [t[@"images"] isKindOfClass:NSArray.class] ? t[@"images"] : @[])   // pictures the harness made for this answer
            if ([p isKindOfClass:NSString.class] && ![p containsString:@"\n"]) [o appendFormat:@"![](%@)\n\n", p];
        if ([t[@"a"] length]) [o appendFormat:@"::: copy\n%d\n:::\n\n", n];   // a button under the answer that copies all of it
        n++;
        if (t[@"err"]) [o appendFormat:@"::: dim\n%@\n:::\n\n", escaped(t[@"err"])];
        if ([t[@"detail"] length])   // verbatim, as code: an error message is not Markdown
            [o appendFormat:@"```\n%@\n```\n\n", [t[@"detail"] stringByReplacingOccurrencesOfString:@"```" withString:@"'''"]];
    }
    if (gRun) {
        [o appendFormat:@"::: bubble\n%@\n:::\n\n", escaped(gRun->question)];
        appendPictures(o, gRun->images);
        appendNotes(o, gRun->notes);
        if (gRun->text.length) [o appendString:gRun->text];
    }
    if (gPending.count && kind != H_NONE) {   // what is waiting to be sent, full size where the question will appear: seen, not guessed from a thumbnail
        if (o.length && ![o hasSuffix:@"\n\n"]) [o appendString:@"\n\n"];
        appendPictures(o, gPending);
        BOOL many = gPending.count > 1;
        [o appendFormat:@"::: draft\n%@. Type a question, or press ↩ to ask what %@.\n:::\n", many ? [NSString stringWithFormat:@"%d pictures attached", (int)gPending.count] : @"Picture attached", many ? @"they are" : @"it is"];
    }
    return o;
}
static NSString *lastAnswer(void) {
    for (NSDictionary *t in gTurns.reverseObjectEnumerator) if ([t[@"a"] length]) return t[@"a"];
    return nil;
}
static void stopRun(void);
static void newChat(void);
static void lastChat(void);
static void copyAnswer(void);
// What the footer says and which keys the view has both follow the state, so they are set together whenever it changes.
static void restyle(void) {
    View *v = gView; if (!v) return;
    NSString *name; harnessKind(&name);
    // The spinner in the text says an answer is on its way, with what the harness is doing beside it when it has said;
    // the footer only counts the seconds, and names the keys that do something right now.
    int secs = gRun ? (int)(CFAbsoluteTimeGetCurrent() - gRun->started) : 0;
    v->hint = gRun ? (secs >= 3 ? [NSString stringWithFormat:@"%@  ·  %d s", name, secs] : name) : gNote ?: name;
    v->busy = gRun != nil; v->busyNote = gRun ? gRun->status : nil;
    v->attachments = gPending.count ? [gPending copy] : nil;
    v->placeholder = gPending.count ? (gPending.count > 1 ? @"Ask about these pictures…" : @"Ask about this picture…") : gTurns.count || gRun ? @"Ask a follow-up…" : @"Ask anything…";
    v->verb = gRun ? nil : @"Ask";
    v->altVerb = lastAnswer() && !gRun && !gPending.count ? @"Paste Answer" : nil;
    // with a picture waiting the footer is about the picture: ask, take it back, or start over
    NSArray *more = gRun ? @[@[@"esc", @"Stop"]] : lastAnswer() && !gPending.count ? @[@[@"⇧⌘C", @"Copy"], @[@"⌘N", @"New Chat"]] : gTurns.count ? @[@[@"⌘N", @"New Chat"]] : @[];
    if (gPending.count) more = [@[@[@"⌫", @"Remove Picture"]] arrayByAddingObjectsFromArray:more];
    if (!gRun && !gTurns.count && hasPrev()) more = [more arrayByAddingObject:@[@"⌘L", @"Last Chat"]];   // a new chat: the way back to the one before
    v->more = more.count ? more : nil;
    NSMutableDictionary *k = [@{@"cmd+n": ^{ newChat(); }, @"cmd+l": ^{ lastChat(); }, @"cmd+shift+c": ^{ copyAnswer(); }} mutableCopy];
    if (gRun) k[@"escape"] = ^{ stopRun(); };   // only while something runs: otherwise esc leaves the view, as everywhere
    v->keys = k;
}
static void changed(void) { gDirty = YES; restyle(); if (gView) uiRefresh(); }

#pragma mark harness output

static void addText(AIRun *r, NSString *s, BOOL newBlock) {
    if (![s isKindOfClass:NSString.class] || !s.length) return;
    if (newBlock && r->text.length) [r->text appendString:@"\n\n"];
    [r->text appendString:s];
}
static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
// What an agent says before it goes off to look something up ("I'll check the current figures.") shows that it is at
// work, so it is kept on screen, but it is not the answer: when more text follows, it moves to the turn's notes, which
// are shown dimmed above the answer and are no part of what is copied, pasted or sent back as the conversation.
static void demote(AIRun *r) {
    NSString *t = [r->text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (t.length) [r->notes addObject:t];
    [r->text setString:@""];
}
static NSDictionary *dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
// One line of a harness's JSON stream (its events as they are today; anything unknown is skipped, so a new event type
// costs nothing). Returns YES when the line says the answer is complete.
static BOOL feedLine(AIRun *r, NSString *l) {
    NSDictionary *d = [l hasPrefix:@"{"] ? dict([NSJSONSerialization JSONObjectWithData:[l dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]) : nil;
    if (!d) { if (trim(l).length && r->stray.length < 4000) [r->stray appendFormat:@"%@\n", l]; return NO; }   // not an event: kept in case it is the reason for a failure
    NSString *type = str(d[@"type"]);
    switch (r->kind) {
    case H_CODEX: {
        NSDictionary *item = dict(d[@"item"]); NSString *it = str(item[@"type"]);
        if ([type isEqual:@"thread.started"]) r->session = str(d[@"thread_id"]) ?: r->session;
        else if ([type isEqual:@"item.started"] && [it isEqual:@"web_search"]) r->status = @"Searching the web";
        else if ([type isEqual:@"item.started"] && it && ![it isEqual:@"agent_message"]) r->status = @"Working on it";   // reading a file, using a tool
        else if ([type isEqual:@"item.completed"] && [it isEqual:@"agent_message"]) {
            // its messages come whole, and only the last is the answer: each is shown as it comes, and steps aside for the next
            if (str(item[@"text"]).length) { demote(r); addText(r, str(item[@"text"]), NO); r->status = nil; }
        }
        else if ([type isEqual:@"error"]) [r->err setString:str(d[@"message"]) ?: @"error"];   // (items of type "error" are config warnings, not failures)
        else if ([type isEqual:@"turn.failed"]) [r->err setString:str(dict(d[@"error"])[@"message"]) ?: @"the turn failed"];
        else if ([type isEqual:@"turn.completed"]) { [r->err setString:@""]; return YES; }   // whatever it reported on the way, it got there
        break;
    }
    case H_CLAUDE: {
        NSDictionary *ev = dict(d[@"event"]); NSString *et = str(ev[@"type"]);
        if ([type isEqual:@"stream_event"] && [et isEqual:@"content_block_start"]) {
            NSString *bt = str(dict(ev[@"content_block"])[@"type"]);
            if ([bt isEqual:@"text"]) { if (r->text.length) [r->text appendString:@"\n\n"]; }
            else if ([bt hasSuffix:@"tool_use"]) { demote(r); r->status = @"Searching the web"; }
        } else if ([type isEqual:@"stream_event"] && [et isEqual:@"content_block_delta"]) addText(r, str(dict(ev[@"delta"])[@"text"]), NO);
        else if ([type isEqual:@"result"]) {
            if ([d[@"is_error"] isKindOfClass:NSNumber.class] && [d[@"is_error"] boolValue]) [r->err setString:str(d[@"result"]) ?: str(d[@"subtype"]) ?: @"error"];
            else if (!r->text.length) addText(r, str(d[@"result"]), NO);   // a version that sends no partial messages
            return YES;
        }
        break;
    }
    case H_GEMINI:
        if ([type isEqual:@"message"] && [str(d[@"role"]) isEqual:@"assistant"]) addText(r, str(d[@"content"]), NO);
        else if ([type isEqual:@"tool_use"]) { demote(r); r->status = @"Looking things up"; }
        else if ([type isEqual:@"error"]) [r->err setString:str(d[@"message"]) ?: str(dict(d[@"error"])[@"message"]) ?: @"error"];
        else if ([type isEqual:@"result"]) {
            if (str(d[@"status"]) && ![str(d[@"status"]) isEqual:@"success"] && !r->err.length) [r->err setString:str(dict(d[@"error"])[@"message"]) ?: str(d[@"status"])];
            return YES;
        }
        break;
    case H_OPENCODE: {
        NSDictionary *part = dict(d[@"part"]);
        if (str(d[@"sessionID"])) r->session = str(d[@"sessionID"]);
        if ([type isEqual:@"text"]) addText(r, str(part[@"text"]), YES);
        else if ([type isEqual:@"tool_use"]) { demote(r); r->status = @"Looking things up"; }
        else if ([type isEqual:@"error"]) { NSDictionary *e = dict(d[@"error"]); [r->err setString:str(dict(e[@"data"])[@"message"]) ?: str(e[@"message"]) ?: str(e[@"name"]) ?: @"error"]; }
        break;
    }
    }
    return NO;
}
static BOOL feed(AIRun *r, NSData *chunk) {   // stdout as it arrives; YES once the harness has said it is done
    BOOL done = NO;
    if (r->kind == H_CUSTOM) {   // plain text: shown as it comes (bytes of a split UTF-8 character wait for their rest)
        [r->line appendData:chunk];
        NSUInteger n = r->line.length; NSString *s = nil;
        for (NSUInteger cut = 0; cut < 4 && cut <= n && !s; cut++) {
            s = [[NSString alloc] initWithBytes:r->line.bytes length:n - cut encoding:NSUTF8StringEncoding];
            if (s) [r->line replaceBytesInRange:NSMakeRange(0, n - cut) withBytes:NULL length:0];
        }
        if (!s) { s = [[NSString alloc] initWithData:r->line encoding:NSISOLatin1StringEncoding]; r->line.length = 0; }
        if (r->text.length < (2u << 20)) [r->text appendString:s ?: @""];
        return NO;
    }
    [r->line appendData:chunk];
    for (;;) {
        const char *b = r->line.bytes; const char *nl = memchr(b, '\n', r->line.length);
        if (!nl) break;
        NSString *l = [[NSString alloc] initWithBytes:b length:nl - b encoding:NSUTF8StringEncoding];
        [r->line replaceBytesInRange:NSMakeRange(0, nl - b + 1) withBytes:NULL length:0];
        if (l && feedLine(r, l)) done = YES;
    }
    if (r->line.length > (8u << 20)) r->line.length = 0;   // one endless line: not ours
    return done;
}

#pragma mark running

// The PATH a Terminal window has: the login shell's plus what ~/.zshrc adds, which is where nvm, pyenv & co. put the
// tools people install for themselves (a plain login shell on this Mac found a two-year-old codex, the Terminal the
// current one). Asked of an interactive login shell once a day, off the main thread, and kept in aiDir().
static NSString *gPath;
static NSString *resolvePath(void) {
    NSString *file = [aiDir() stringByAppendingPathComponent:@"terminal-path.txt"];
    NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:file error:nil];
    NSString *cached = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
    if (cached.length && a && -a.fileModificationDate.timeIntervalSinceNow < 86400) return cached;
    NSString *fallback = cached.length ? cached : @(getenv("PATH") ?: "/usr/bin:/bin:/usr/sbin:/sbin");
    const char *sh = getenv("SHELL"); if (!sh || access(sh, X_OK)) sh = "/bin/zsh";
    NSMutableArray *env = [NSMutableArray array];   // a fresh login, as a new Terminal window gets it
    for (NSString *k in @[@"HOME", @"USER", @"LOGNAME", @"SHELL", @"TMPDIR", @"LANG"])
        if (getenv(k.UTF8String)) [env addObject:[NSString stringWithFormat:@"%@=%s", k, getenv(k.UTF8String)]];
    const char *envp[8]; int n = 0; for (NSString *e in env) envp[n++] = e.UTF8String; envp[n] = NULL;
    int po[2]; if (pipe(po)) return fallback;
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&fa, po[1], 1);
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
    posix_spawnattr_t at; posix_spawnattr_init(&at);
    posix_spawnattr_setflags(&at, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawnattr_setpgroup(&at, 0);
    const char *argv[] = {sh, "-l", "-ic", "/usr/bin/env", NULL};   // env's output parses the same whatever the shell
    pid_t pid; int rc = posix_spawn(&pid, sh, &fa, &at, (char **)argv, (char **)envp);
    posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at); close(po[1]);
    NSMutableData *d = [NSMutableData data];
    if (!rc) {   // a shell setup that hangs (or leaves something holding the pipe) gets 5 s, then its group is killed
        double end = CFAbsoluteTimeGetCurrent() + 5; char b[4096]; ssize_t r;
        for (;;) {
            struct pollfd pf = {po[0], POLLIN, 0}; int left = (int)((end - CFAbsoluteTimeGetCurrent()) * 1000);
            if (left <= 0 || poll(&pf, 1, left) == 0) { kill(-pid, SIGKILL); d.length = 0; break; }
            if ((r = read(po[0], b, sizeof b)) > 0) { if (d.length < (1 << 20)) [d appendBytes:b length:r]; }
            else if (r == 0 || errno != EINTR) break;
        }
        int st; while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    }
    close(po[0]);
    NSString *path = nil;
    for (NSString *l in [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"])
        if ([l hasPrefix:@"PATH="]) path = [l substringFromIndex:5];
    if (!path.length) return fallback;
    [path writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return path;
}
static void withPath(void (^f)(NSString *path)) {   // f on the main thread, at once when the PATH is known
    if (getenv("RF_AI_PATH")) { f(@(getenv("RF_AI_PATH"))); return; }   // tests: stand-in harnesses only, never the real ones
    if (gPath) { f(gPath); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *p = resolvePath();
        dispatch_async(dispatch_get_main_queue(), ^{ gPath = gPath ?: p; f(gPath); });
    });
}
// A harness must not outlive rayfast: quitting (or `make run`'s pkill) takes the one in flight with it.
static pid_t gGroup;
static void killGroup(void) { if (gGroup) kill(-gGroup, SIGKILL); }
static void guard(pid_t pg) {
    static dispatch_source_t term;
    if (!term) {
        atexit(killGroup);
        term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(term, ^{ killGroup(); signal(SIGTERM, SIG_DFL); raise(SIGTERM); });
        dispatch_resume(term);
    }
    gGroup = pg;
    signal(SIGTERM, pg ? SIG_IGN : SIG_DFL);   // caught only while something runs: an ignored signal would survive the respawn's execv()
}

static NSString *const PREAMBLE = @"You are answering a question typed into a launcher on the user's Mac. Answer it directly and "
    "briefly, in Markdown. Do not edit files or run commands that change anything, and do not ask to.";
static NSString *transcript(NSString *question) {   // everything so far as one prompt, for a harness with no session to resume
    NSMutableString *p = [NSMutableString stringWithFormat:@"%@\n\n", PREAMBLE];
    BOOL any = NO;
    for (NSDictionary *t in gTurns) if ([t[@"a"] length]) {
        if (!any) [p appendString:@"The conversation so far:\n\n"];
        any = YES;
        NSUInteger pics = [t[@"sent"] isKindOfClass:NSArray.class] ? [t[@"sent"] count] : 0;   // earlier pictures are not sent again: said, so an answer about one makes sense
        [p appendFormat:@"User: %@%@\n\nAssistant: %@\n\n", pics ? (pics > 1 ? @"[with pictures, not shown again] " : @"[with a picture, not shown again] ") : @"", t[@"q"], t[@"a"]];
    }
    [p appendFormat:any ? @"User: %@\n\nReply to the user's last message." : @"%@", question];
    return p;
}
// argv for one question. session: the harness's session to continue, or nil for a first question (r->session is then set
// where the id is ours to choose).
static NSArray<NSString *> *argvFor(AIRun *r, NSString *session) {
    NSString *model = trim(rfSetting(@"ai.model", @""));
    NSMutableArray *a = [NSMutableArray array];
    switch (r->kind) {
    case H_CODEX:   // read-only sandbox: it can look things up, not change them
        [a addObjectsFromArray:session ? @[@"codex", @"exec", @"resume"] : @[@"codex", @"exec"]];
        for (NSString *p in r->images) [a addObject:[@"--image=" stringByAppendingString:p]];   // "=": the flag takes several values, and would take the session id for one
        [a addObjectsFromArray:@[@"--skip-git-repo-check", @"--json", @"-c", @"sandbox_mode=\"read-only\""]];
        if (model.length) [a addObjectsFromArray:@[@"-m", model]];
        if (session) [a addObject:session];
        [a addObject:@"-"];   // the prompt comes on stdin
        break;
    case H_CLAUDE:   // web search and fetch are its only tools; no MCP servers, and none of the user's own settings (their
                     // hooks and plugins are for coding sessions: a Stop hook there can keep a one-shot run from ever exiting)
        [a addObjectsFromArray:@[@"claude", @"-p", @"--tools", @"WebSearch,WebFetch", @"--allowedTools", @"WebSearch,WebFetch", @"--strict-mcp-config",
                                 @"--setting-sources", @"", @"--output-format", @"stream-json", @"--verbose", @"--include-partial-messages"]];
        if (model.length) [a addObjectsFromArray:@[@"--model", model]];
        if (r->images.count) [a addObjectsFromArray:@[@"--input-format", @"stream-json"]];   // the prompt is then one JSON message, pictures inside
        if (!session) r->session = NSUUID.UUID.UUIDString.lowercaseString;
        [a addObjectsFromArray:@[session ? @"--resume" : @"--session-id", session ?: r->session]];
        break;
    case H_GEMINI:   // resumes by position only: the latest session of this chat's own folder
        [a addObjectsFromArray:@[@"gemini", @"-o", @"stream-json"]];
        if (model.length) [a addObjectsFromArray:@[@"-m", model]];
        if (session) [a addObjectsFromArray:@[@"--resume", @"latest"]];
        else r->session = @"latest";
        break;
    case H_OPENCODE:   // its plan agent: reads, never writes. The prompt is an argument (it does not read stdin)
        [a addObjectsFromArray:@[@"opencode", @"run", @"--agent", @"plan", @"--format", @"json"]];
        if (model.length) [a addObjectsFromArray:@[@"-m", model]];
        if (session) [a addObjectsFromArray:@[@"-s", session]];
        for (NSString *p in r->images) [a addObjectsFromArray:@[@"-f", p]];
        [a addObjectsFromArray:@[@"--", r->prompt]];
        break;
    default:
        [a addObjectsFromArray:@[@"/bin/sh", @"-c", trim(rfSetting(@"ai.command", @""))]];
    }
    return a;
}
// The prompt when pictures go with it, for the harnesses that take them in the prompt itself (codex and opencode take
// them as arguments, ai.command from RF_AI_IMAGES).
static NSString *withPictures(AIRun *r, NSString *text) {
    if (r->kind == H_CLAUDE) {   // one message of its streamed input: the pictures, then the words
        NSMutableArray *content = [NSMutableArray array];
        for (NSString *p in r->images) {
            NSData *d = [NSData dataWithContentsOfFile:p];
            if (!d) continue;
            NSString *mt = [p.pathExtension isEqual:@"jpg"] ? @"image/jpeg" : @"image/png";
            [content addObject:@{@"type": @"image", @"source": @{@"type": @"base64", @"media_type": mt, @"data": [d base64EncodedStringWithOptions:0]}}];
        }
        [content addObject:@{@"type": @"text", @"text": text}];
        NSData *j = [NSJSONSerialization dataWithJSONObject:@{@"type": @"user", @"message": @{@"role": @"user", @"content": content}} options:NSJSONWritingWithoutEscapingSlashes error:nil];
        return [[[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding] stringByAppendingString:@"\n"];
    }
    if (r->kind == H_GEMINI) {   // it reads "@file" in a prompt, for files in its own folder: the pictures are linked into it
        NSMutableString *o = [text mutableCopy];
        for (NSString *p in r->images) {
            NSString *to = [workDir() stringByAppendingPathComponent:p.lastPathComponent];
            if (![NSFileManager.defaultManager fileExistsAtPath:to] && ![NSFileManager.defaultManager linkItemAtPath:p toPath:to error:nil])
                [NSFileManager.defaultManager copyItemAtPath:p toPath:to error:nil];
            [o appendFormat:@"\n\n@%@", p.lastPathComponent];
        }
        return o;
    }
    return text;
}
static NSString *findBin(NSString *name, NSString *path) {
    NSFileManager *fm = NSFileManager.defaultManager; BOOL dir;
    if ([name hasPrefix:@"/"]) return [fm isExecutableFileAtPath:name] ? name : nil;
    for (NSString *d in [path componentsSeparatedByString:@":"]) {
        NSString *p = [d stringByAppendingPathComponent:name];
        if (d.length && [fm fileExistsAtPath:p isDirectory:&dir] && !dir && [fm isExecutableFileAtPath:p]) return p;
    }
    return nil;
}
static void finish(AIRun *r, int code);
static void start(AIRun *r, NSString *session);

// Start the harness: its own process group (stopping it stops whatever it started), the PATH a Terminal has, an empty
// folder, the prompt on stdin. Output is fed to the parser on the main thread as it arrives.
static BOOL spawn(AIRun *r, NSArray<NSString *> *argv, NSString *path) {
    BOOL (^fail)(NSString *) = ^BOOL(NSString *why) { [r->err setString:why]; r->retried = r->local = YES; return NO; };   // nothing a second attempt would change
    int my = r->attempt;
    NSString *bin = findBin(argv[0], path);
    if (!bin) { return fail([NSString stringWithFormat:@"%@ is not installed: it is not on the PATH your Terminal has. Install it, or set ai.harness to one you have.", argv[0]]); }
    NSMutableArray *env = [NSMutableArray arrayWithObject:[@"PATH=" stringByAppendingString:path]];
    for (char **e = environ; *e; e++) if (strncmp(*e, "PATH=", 5) && strncmp(*e, "RF_AI_IMAGE", 11)) [env addObject:@(*e)];
    if (r->images.count) {   // for ai.command: the pictures that came with the question, as paths
        [env addObject:[@"RF_AI_IMAGE=" stringByAppendingString:r->images[0]]];
        [env addObject:[@"RF_AI_IMAGES=" stringByAppendingString:[r->images componentsJoinedByString:@"\n"]]];
    }
    const char **envp = calloc(env.count + 1, sizeof *envp);
    for (NSUInteger i = 0; i < env.count; i++) envp[i] = [env[i] UTF8String];
    const char **av = calloc(argv.count + 1, sizeof *av);
    for (NSUInteger i = 0; i < argv.count; i++) av[i] = [argv[i] UTF8String];
    int pi[2] = {-1, -1}, po[2] = {-1, -1}, pe[2] = {-1, -1};
    if (pipe(pi) || pipe(po) || pipe(pe)) {
        for (int i = 0; i < 2; i++) { if (pi[i] >= 0) close(pi[i]); if (po[i] >= 0) close(po[i]); if (pe[i] >= 0) close(pe[i]); }
        free(envp); free(av); return fail(@"can't create a pipe");
    }
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, pi[0], 0);
    posix_spawn_file_actions_adddup2(&fa, po[1], 1);
    posix_spawn_file_actions_adddup2(&fa, pe[1], 2);
    posix_spawn_file_actions_addchdir_np(&fa, workDir().fileSystemRepresentation);
    posix_spawnattr_t at; posix_spawnattr_init(&at);
    posix_spawnattr_setflags(&at, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    posix_spawnattr_setpgroup(&at, 0);
    sigset_t none, all; sigemptyset(&none); sigfillset(&all);
    posix_spawnattr_setsigmask(&at, &none);
    posix_spawnattr_setsigdefault(&at, &all);
    pid_t pid;
    int rc = posix_spawn(&pid, bin.fileSystemRepresentation, &fa, &at, (char **)av, (char **)envp);
    posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at); free(envp); free(av);
    close(pi[0]); close(po[1]); close(pe[1]);
    if (rc) { close(pi[1]); close(po[0]); close(pe[0]); return fail(@(strerror(rc))); }
    r->pid = pid;
    guard(pid);
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    int in = pi[1]; NSData *prompt = [r->kind == H_OPENCODE ? @"" : r->prompt dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_async(q, ^{   // a harness that never reads stdin must not block anything: this write is on its own
        const char *b = prompt.bytes; size_t left = prompt.length;
        while (left) { ssize_t w = write(in, b, left); if (w > 0) { b += w; left -= w; } else if (errno != EINTR) break; }
        close(in);
    });
    dispatch_group_t g = dispatch_group_create();
    // The run is over when the harness exits, not at EOF: something it started may hold the pipe open for good.
    __block int st = 0; _Atomic double *exitedAt = calloc(1, sizeof *exitedAt);
    dispatch_group_async(g, q, ^{
        while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
        kill(-pid, SIGKILL);
        *exitedAt = CFAbsoluteTimeGetCurrent();
    });
    NSMutableData *errOut = [NSMutableData data];
    int fds[2] = {po[0], pe[0]};
    for (int i = 0; i < 2; i++) {
        int fd = fds[i];
        dispatch_group_async(g, q, ^{
            char chunk[16384]; ssize_t n;
            for (;;) {
                struct pollfd pf = {fd, POLLIN, 0};
                if (poll(&pf, 1, 100) == 0) { double t = *exitedAt; if (t && CFAbsoluteTimeGetCurrent() - t > 0.5) break; continue; }
                if ((n = read(fd, chunk, sizeof chunk)) > 0) {
                    NSData *d = [NSData dataWithBytes:chunk length:n];
                    if (i) { @synchronized (errOut) { if (errOut.length < 65536) [errOut appendData:d]; } continue; }
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (r->attempt != my || r->finished) return;   // an earlier attempt's output, or after the answer
                        r->lastOut = CFAbsoluteTimeGetCurrent();
                        if (feed(r, d)) {   // it has said it is done: show the answer now, and give the process 3 s to save its session and go
                            r->done = YES;
                            finish(r, 0);
                            dispatch_async(q, ^{ if (dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC))) kill(-pid, SIGKILL); });
                        } else if (gRun == r) changed();
                    });
                } else if (n == 0 || errno != EINTR) break;
            }
            close(fd);
        });
    }
    dispatch_group_notify(g, dispatch_get_main_queue(), ^{
        int code = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
        NSString *e; @synchronized (errOut) { e = [[NSString alloc] initWithData:errOut encoding:NSUTF8StringEncoding] ?: @""; }
        if (gGroup == pid) guard(0);
        free(exitedAt);
        uiBusy(-1);   // taken in start(): the process is gone, a respawn can go ahead
        if (r->attempt != my) return;
        if (e.length && r->stray.length < 4000) [r->stray appendString:e];
        finish(r, code);
    });
    return YES;
}
static void start(AIRun *r, NSString *session) {
    r->resumed = session != nil;
    r->attempt++; r->finished = r->done = r->local = NO; r->pid = 0;
    [r->text setString:@""]; [r->err setString:@""]; [r->stray setString:@""]; r->line.length = 0; r->status = nil; r->notes = [NSMutableArray array];
    r->lastOut = CFAbsoluteTimeGetCurrent();
    // a resumed session already holds the conversation and how to answer; anything else gets both in the prompt
    r->prompt = session ? r->question : transcript(r->question);
    if (r->images.count) r->prompt = withPictures(r, r->prompt);
    NSArray *argv = argvFor(r, session);
    uiBusy(1);   // the run outlives the window: no respawn until the process is gone
    withPath(^(NSString *path) {
        if (r->stopped || spawn(r, argv, path)) { if (r->stopped) uiBusy(-1); return; }
        uiBusy(-1);
        finish(r, -1);
    });
}
// codex has an image tool of its own. What it makes is not in its event stream (the turn just ends, often without
// another word): the files land in $CODEX_HOME/generated_images/<thread id>/, so the ones written during this run are
// this answer's pictures. They are shown from there, not copied.
static NSArray *madeImages(AIRun *r) {
    if (r->kind != H_CODEX || !r->session.length || [r->session containsString:@"/"] || [r->session hasPrefix:@"."]) return @[];
    const char *ch = getenv("CODEX_HOME");
    NSString *dir = [[(ch && *ch ? @(ch) : [NSHomeDirectory() stringByAppendingPathComponent:@".codex"]) stringByAppendingPathComponent:@"generated_images"] stringByAppendingPathComponent:r->session];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *f in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *p = [dir stringByAppendingPathComponent:f];
        if (![@[@"png", @"jpg", @"jpeg", @"webp"] containsObject:f.pathExtension.lowercaseString]) continue;
        NSDate *m = [NSFileManager.defaultManager attributesOfItemAtPath:p error:nil].fileModificationDate;
        if (!m || m.timeIntervalSinceReferenceDate < r->started) continue;
        BOOL seen = NO;   // a follow-up shares the thread's folder: an earlier answer's picture is not this one's
        for (NSDictionary *t in gTurns) if ([t[@"images"] isKindOfClass:NSArray.class] && [t[@"images"] containsObject:p]) seen = YES;
        if (!seen) [out addObject:p];
    }
    [out sortUsingComparator:^(NSString *a, NSString *b) { return [@(mtimeOf(a)) compare:@(mtimeOf(b))]; }];
    return out.count > 4 ? [out subarrayWithRange:NSMakeRange(out.count - 4, 4)] : out;
}
// The answer is in (code 0 and text), or the run failed, was stopped, or said nothing. Called once per attempt: at the
// harness's own "done" event or at its exit, whichever is first.
static void finish(AIRun *r, int code) {
    if (r->finished) return;
    r->finished = YES;
    if (gRun != r) return;
    if (r->kind == H_CUSTOM && r->line.length) feed(r, [NSData data]);
    NSString *answer = [r->text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray *images = r->stopped ? @[] : madeImages(r);
    if (images.count && !answer.length) answer = images.count > 1 ? @"Here are the images." : @"Here is the image.";
    BOOL ok = answer.length && !r->stopped && !r->err.length && (r->done || code == 0);
    if (!ok && r->resumed && !r->retried && !r->stopped) {   // the session could not be continued (gone, or refused): once more, the long way
        r->retried = YES; r->session = nil;
        start(r, nil);
        changed();
        return;
    }
    NSMutableDictionary *t = [@{@"q": r->question} mutableCopy];
    if (r->images.count) t[@"sent"] = r->images;
    if (answer.length) t[@"a"] = answer;
    if (r->notes.count) t[@"notes"] = [r->notes copy];
    if (images.count) t[@"images"] = images;
    if (!ok) {
        NSString *who = r->kind == H_CUSTOM ? @"ai.command" : @(NAMES[r->kind]);
        NSString *said = tidy(r->err).length ? tidy(r->err) : tidy(r->stray);
        if (r->stopped) t[@"err"] = @"Stopped.";
        else if (r->local) t[@"err"] = [r->err copy];   // our own sentence (not installed, timed out): nothing of the harness's to quote
        else {
            t[@"err"] = answer.length ? [NSString stringWithFormat:@"%@ stopped with an error.", who]
                      : code > 0 ? [NSString stringWithFormat:@"No answer: %@ exited with status %d.", who, code]
                      : [NSString stringWithFormat:@"No answer from %@.", who];
            if (said.length) t[@"detail"] = said;
        }
    }
    [gTurns addObject:t];
    // the session carries on only from an answer: after a failure the next question starts a fresh one, with the transcript
    gSession = ok ? r->session : nil; gSessionOf = ok && r->session ? sessionKey() : nil;
    gRun = nil;
    [gTick invalidate]; gTick = nil;
    save();
    changed();
}
static void stopRun(void) {
    AIRun *r = gRun; if (!r) return;
    r->stopped = YES;
    if (r->pid) kill(-r->pid, SIGKILL);
    finish(r, -1);
}
static BOOL ask(NSString *q) {
    load();
    if (!q.length && gPending.count) q = @"What is this?";   // a picture alone is a question too: this is the one asked, and shown
    if (!q.length || gRun || harnessKind(NULL) == H_NONE) return NO;
    AIRun *r = [AIRun new];
    r->kind = harnessKind(NULL); r->question = q;
    r->images = [gPending copy]; [gPending removeAllObjects];
    r->text = [NSMutableString string]; r->err = [NSMutableString string]; r->stray = [NSMutableString string]; r->line = [NSMutableData data];
    r->started = CFAbsoluteTimeGetCurrent();
    gRun = r; gNote = nil;
    BOOL resumable = gSession && [gSessionOf isEqual:sessionKey()] && r->kind != H_CUSTOM;
    if (resumable) r->session = gSession;
    start(r, resumable ? gSession : nil);
    // once a second: the elapsed time in the footer, and the silence limit
    gTick = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *tm) {
        AIRun *cur = gRun; if (!cur) { [tm invalidate]; return; }
        int limit = MAX(5, rfSetting(@"ai.timeout", @"120").intValue);
        if (CFAbsoluteTimeGetCurrent() - cur->lastOut > limit && !cur->finished) {
            [cur->err setString:[NSString stringWithFormat:@"No answer: %@ said nothing for %d s and was stopped. ai.timeout in the config sets how long to wait.", cur->kind == H_CUSTOM ? @"ai.command" : @(NAMES[cur->kind]), limit]];
            cur->retried = cur->local = YES;   // not something a second attempt fixes
            if (cur->pid) kill(-cur->pid, SIGKILL);
            finish(cur, -1);
            return;
        }
        if (gView) { restyle(); uiRefresh(); }   // only the footer changed: the text is the same string
    }];
    changed();
    return YES;
}
// A new chat does not throw the one before it away: that one steps aside into prev.plist, with its folders, and ⌘L
// brings it back (lastChat). One is kept; the one it replaces is deleted.
static NSString *prevPath(void) { return [aiDir() stringByAppendingPathComponent:@"prev.plist"]; }
static BOOL hasPrev(void) { return [NSFileManager.defaultManager fileExistsAtPath:prevPath()]; }
static void dropChat(NSString *chat) {   // a chat's own folders, nothing else
    if (![chat isKindOfClass:NSString.class] || chat.length != 36) return;
    [NSFileManager.defaultManager removeItemAtPath:[[aiDir() stringByAppendingPathComponent:@"work"] stringByAppendingPathComponent:chat] error:nil];
    [NSFileManager.defaultManager removeItemAtPath:[[aiDir() stringByAppendingPathComponent:@"attach"] stringByAppendingPathComponent:chat] error:nil];
}
static void adopt(NSArray<NSString *> *pics) {   // pictures waiting in another chat come along into this one
    for (NSString *p in pics) {
        NSString *to = [attachDir() stringByAppendingPathComponent:p.lastPathComponent];
        if ([NSFileManager.defaultManager moveItemAtPath:p toPath:to error:nil]) [gPending addObject:to];
    }
}
static void startNew(BOOL carry) {
    load();
    stopRun();
    NSArray *pics = carry ? [gPending copy] : @[];
    if (!carry) for (NSString *p in gPending) [NSFileManager.defaultManager removeItemAtPath:p error:nil];
    [gPending removeAllObjects];
    NSString *was = gChat;
    if (gTurns.count) {
        NSDictionary *old = [NSDictionary dictionaryWithContentsOfFile:prevPath()];
        if (![old[@"chat"] isEqual:gChat]) dropChat(old[@"chat"]);
        save();
        [NSFileManager.defaultManager removeItemAtPath:prevPath() error:nil];
        [NSFileManager.defaultManager moveItemAtPath:chatPath() toPath:prevPath() error:nil];
    }
    [gTurns removeAllObjects]; gSession = gSessionOf = nil; gNote = nil;
    gChat = NSUUID.UUID.UUIDString.lowercaseString;
    adopt(pics);
    if (![[NSDictionary dictionaryWithContentsOfFile:prevPath()][@"chat"] isEqual:was]) dropChat(was);   // it was empty: nothing to keep
    save();
    changed();
}
static void newChat(void) { startNew(NO); }
static void note(NSString *s);
static void lastChat(void) {   // ⌘L: the chat before this one comes back, and this one (if anything was said in it) takes its place
    load();
    if (gRun) return;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:prevPath()];
    if (![d[@"turns"] isKindOfClass:NSArray.class] || ![d[@"turns"] count]) { note(@"No earlier chat"); return; }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray *pics = [gPending copy]; [gPending removeAllObjects];
    NSString *was = gChat, *tmp = [prevPath() stringByAppendingString:@".swap"]; BOOL keep = gTurns.count > 0;
    [fm removeItemAtPath:tmp error:nil];
    if (keep) { save(); [fm moveItemAtPath:chatPath() toPath:tmp error:nil]; }
    [fm removeItemAtPath:chatPath() error:nil];
    [fm moveItemAtPath:prevPath() toPath:chatPath() error:nil];
    if (keep) [fm moveItemAtPath:tmp toPath:prevPath() error:nil];
    gTurns = nil; gSession = gSessionOf = nil; gNote = nil;
    load();
    adopt(pics);
    if (!keep) dropChat(was);
    save();
    changed();
    if (gPending.count) uiTextEnd(); else uiTextAnchor();
}
static void note(NSString *s) {
    gNote = s; changed();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (gNote == s) { gNote = nil; changed(); } });
}
static void copyAnswer(void) {
    NSString *a = lastAnswer(); if (!a) return;
    [rfPasteboard() clearContents]; [rfPasteboard() setString:a forType:NSPasteboardTypeString];
    note(@"Copied the last answer");
}

#pragma mark the view

static BOOL pastePictures(NSPasteboard *pb) {   // YES: the clipboard was a picture (attached, or said why not)
    NSString *why = nil;
    int n = takePictures(pb, &why);
    if (!n) return NO;
    if (n > 0) save();
    if (why) note(why); else changed();
    if (gPending.count) uiTextEnd();
    return YES;
}
// From the launcher's own search box a question, or a pasted picture, is about something new: it starts a new chat and
// the last one steps aside (⌘L). The Ask AI command itself opens the chat as it was left, to carry it on.
static void freshFromRoot(void) {
    load();
    dropStale();
    if (!gRun && gTurns.count && harnessKind(NULL) != H_NONE) startNew(YES);
}
static void openView(NSString *question) {
    load();
    dropStale();
    View *v = [View new];
    v->text = ^NSString *{ if (gDirty || !gText) { gText = buildText(); gDirty = NO; } return gText; };
    v->submit = ^(NSString *q, BOOL alt) {
        if (alt) {   // ⌘↩: the last answer into the app that was in front
            NSString *a = lastAnswer(); if (!a || gRun) return;
            [rfPasteboard() clearContents]; [rfPasteboard() setString:a forType:NSPasteboardTypeString];
            uiHideAndPaste();
            return;
        }
        if (ask(q)) { uiSetQuery(@""); uiTextAnchor(); }   // not while one is being answered: the next stays typed
    };
    v->action = ^(NSString *n) {   // the copy button under an answer: that answer, as Markdown
        NSUInteger i = (NSUInteger)n.integerValue;
        if (i >= gTurns.count || ![gTurns[i][@"a"] length]) return;
        [rfPasteboard() clearContents]; [rfPasteboard() setString:gTurns[i][@"a"] forType:NSPasteboardTypeString];
    };
    v->paste = ^BOOL(NSPasteboard *pb) { return pastePictures(pb); };
    v->unattach = ^{
        if (!gPending.count) return;
        [NSFileManager.defaultManager removeItemAtPath:gPending.lastObject error:nil];
        [gPending removeLastObject]; save(); changed();
        if (gPending.count) uiTextEnd();
    };
    v->closed = ^{ gView = nil; };   // a run carries on without the window: its answer is there on the next open
    gView = v; gDirty = YES;
    restyle();
    uiPush(v);
    if (gPending.count) uiTextEnd();   // pictures are waiting: they are what this visit is about
    if (!question.length) return;
    if (ask(question)) { uiRefresh(); uiTextAnchor(); }
    else uiSetQuery(question);   // one is still being answered (or there is no harness): it waits in the box
}
// Does what was typed read as a question for a model, rather than the name of something to open? Decided from the
// words alone, in no time: 2 = it does (it ends in a question mark, or opens the way questions and requests do), 1 = it
// may (four words or more, which is not how apps and commands are named), 0 = no. ui.m has the last word: a query that
// matches something by name, or converts, stays what it was (see Cmd->lead).
static int asksLike(NSString *q) {
    static NSSet *openers;
    if (!openers) openers = [NSSet setWithArray:[@"what what's whats why how how's who who's whom whose when where where's which is are was were am can could "
        "should would will shall do does did has have may might explain describe summarize summarise translate define compare write rewrite rephrase "
        "paraphrase draft compose proofread tell give suggest recommend generate draw brainstorm solve prove teach tldr eli5 please" componentsSeparatedByString:@" "]];
    NSMutableArray<NSString *> *w = [NSMutableArray array];
    for (NSString *x in [q.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) if (x.length) [w addObject:x];
    if (w.count >= 2 && ([q hasSuffix:@"?"] || [q hasSuffix:@"？"] || [q hasSuffix:@"؟"])) return 2;
    if (w.count >= 3 && [openers containsObject:[w[0] stringByReplacingOccurrencesOfString:@"’" withString:@"'"]]) return 2;
    return w.count >= 4 ? 1 : 0;
}
static void search(NSString *q, const char *lq, NSMutableArray<Cmd *> *out) {
    int s = rfMatch(@"Ask AI", @"ai chat gpt chatgpt assistant question codex claude gemini opencode llm", lq);
    if (s) {
        NSString *name; harnessKind(&name);
        Cmd *c = mkCmd(@"ai.ask", @"Ask AI", name, @"✦", ^(BOOL alt) { openView(nil); });
        c->verb = @"Open Chat"; c->score = s; [out addObject:c];
    }
    // whatever was typed can be the question: listed with Search Files under "Use … with…", never among the results
    Cmd *f = mkCmd(nil, @"Ask AI", nil, @"✦", ^(BOOL alt) { freshFromRoot(); openView(q); });
    f->verb = @"Ask AI"; f->fallback = YES;
    f->lead = harnessKind(NULL) == H_NONE || [trim(rfSetting(@"ai.detect", @"on")).lowercaseString isEqual:@"off"] ? 0 : asksLike(q);
    [out addObject:f];
}
// ⌘V in the launcher's own search box with a picture on the clipboard: only Ask AI takes pictures, so it opens with the
// picture attached and what was typed so far still in the box.
static BOOL pasteAtRoot(NSPasteboard *pb, NSString *typed) {
    if (harnessKind(NULL) == H_NONE) return NO;
    load();
    dropStale();
    NSString *why = nil;
    int n = takePictures(pb, &why);
    if (!n) return NO;
    if (n > 0) { freshFromRoot(); save(); }
    openView(nil);
    if (trim(typed ?: @"").length) uiSetQuery(typed);
    if (why) note(why);
    return YES;
}
static BOOL run(NSString *cid) {
    if (![cid isEqual:@"ai.ask"]) return NO;
    uiShow(); openView(nil);
    return YES;
}
// rayfast --run ai parse <codex|claude|gemini|opencode>: a harness's output on stdin → what Ask AI makes of it
static int cli(int argc, const char **argv) {
    if (argc < 2 || strcmp(argv[0], "parse")) { fprintf(stderr, "usage: rayfast --run ai parse <codex|claude|gemini|opencode|custom> < output\n"); return 2; }
    AIRun *r = [AIRun new]; r->kind = H_NONE;
    for (int i = 0; i <= H_CUSTOM; i++) if (!strcmp(argv[1], NAMES[i])) r->kind = i;
    if (r->kind == H_NONE) { fprintf(stderr, "rayfast: no harness '%s'\n", argv[1]); return 2; }
    r->text = [NSMutableString string]; r->err = [NSMutableString string]; r->stray = [NSMutableString string]; r->line = [NSMutableData data];
    r->notes = [NSMutableArray array];
    BOOL done = NO; char buf[7]; size_t n;   // small, odd-sized reads: events and characters split across chunks, as from a pipe
    while ((n = fread(buf, 1, sizeof buf, stdin)) > 0) if (feed(r, [NSData dataWithBytes:buf length:n])) done = YES;
    if (r->kind == H_CUSTOM && r->line.length) feed(r, [NSData data]);
    for (NSString *nt in r->notes) printf("note: %s\n", nt.UTF8String);
    printf("session: %s\ndone: %s\nstatus: %s\nerror: %s\nstray: %s\ntext: %s\n", (r->session ?: @"-").UTF8String, done ? "yes" : "no",
           (r->status ?: @"-").UTF8String, r->err.length ? tidy(r->err).UTF8String : "-", r->stray.length ? tidy(r->stray).UTF8String : "-", r->text.UTF8String);
    return 0;
}
static const RFModule M = {.name = "ai", .search = search, .run = run, .cli = cli, .paste = pasteAtRoot};
RF_MODULE(M)
