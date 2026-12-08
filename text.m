// text.m — the text pane (View->text in rf.h): Markdown → blocks → wrapped text, painted by ui.m into the same grayscale
// surface as the rows. No NSTextView, no TextKit: each block is an attributed string measured and drawn with string
// drawing, and only the blocks in view are drawn. Nothing here runs until a view asks for text.
#import "rf.h"
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>

enum { B_PARA, B_HEAD, B_CODE, B_ITEM, B_QUOTE, B_RULE, B_TABLE, B_DIV, B_IMAGE };
// "::: name" … ":::" (a fenced div, as in pandoc) is how a view says more than Markdown can: bubble = something the
// reader said (right-aligned, on a tinted pill), center = a note in the middle of an empty view, dim = an aside,
// draft = a small right-aligned line about what the reader is about to send.
// "::: copy" with an id inside is a copy button for something only the view can name (a whole answer): a click hands
// the id to View->action. Code blocks, bubbles and images carry a copy button of their own.
static BOOL isBubble(NSString *cls) { return [cls isEqual:@"bubble"]; }
static BOOL isCopy(NSString *cls) { return [cls isEqual:@"copy"]; }
enum { S_BOLD = 1, S_ITAL = 2, S_CODE = 4, S_LINK = 8, S_STRIKE = 16 };
static NSString *const RFLink = @"rfLink";   // the URL under a link's text (NSLinkAttributeName would restyle it)
static const CGFloat PADX = 24, PADY = 14, BODY = 14;

@interface TBlock : NSObject { @public
    int kind, level; NSString *src, *marker;   // what it was parsed from: two blocks equal in these lay out the same
    NSAttributedString *str, *mark;
    NSArray<NSArray<NSAttributedString *> *> *cells; NSArray<NSNumber *> *colW, *rowH;
    CGFloat x, w, h, gap;                       // text origin and width inside the pane, laid-out height, space above
    id img;                                     // B_IMAGE: the picture, already at the size it is shown (a CGImageRef)
    double flash;                               // its copy button shows a tick until then (CFAbsoluteTime)
}
@end
@implementation TBlock
@end

#pragma mark inline

static NSParagraphStyle *para(NSLineBreakMode mode) {
    static NSMutableParagraphStyle *word, *chr;
    if (!word) {
        word = [NSMutableParagraphStyle new]; word.lineSpacing = 3; word.lineBreakMode = NSLineBreakByWordWrapping;
        chr = [NSMutableParagraphStyle new]; chr.lineSpacing = 2; chr.lineBreakMode = NSLineBreakByCharWrapping;
    }
    return mode == NSLineBreakByCharWrapping ? chr : word;
}
static NSDictionary *style(CGFloat size, NSFontWeight w, NSColor *c, int f) {
    BOOL bold = f & S_BOLD;
    NSFont *font = f & S_CODE ? [NSFont monospacedSystemFontOfSize:size - 1 weight:bold ? NSFontWeightSemibold : NSFontWeightRegular]
                              : [NSFont systemFontOfSize:size weight:bold ? MAX(w, NSFontWeightSemibold) : w];
    if (f & S_ITAL) font = [NSFontManager.sharedFontManager convertFont:font toHaveTrait:NSItalicFontMask];
    NSMutableDictionary *a = [@{NSFontAttributeName: font, NSForegroundColorAttributeName: c, NSParagraphStyleAttributeName: para(NSLineBreakByWordWrapping)} mutableCopy];
    if (f & S_CODE) a[NSBackgroundColorAttributeName] = [NSColor.labelColor colorWithAlphaComponent:0.08];
    if (f & S_LINK) a[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (f & S_STRIKE) a[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    return a;
}
static BOOL isWord(unichar c) { return c > 127 || isalnum(c); }
static BOOL isSpace(unichar c) { return c == ' ' || c == '\t' || c == '\n'; }

// **bold**, *italic*, `code`, ~~strike~~, [text](url), bare http(s) links and \escapes; anything unmatched stays literal,
// which is also what a half-arrived answer needs: "**bol" is shown as typed until its end comes in.
static void inl(NSMutableAttributedString *out, NSString *s, CGFloat size, NSFontWeight w, NSColor *c, int f, NSString *url) {
    NSUInteger n = s.length, i = 0, from = 0;
    #define EMIT(str, flags, link) do { NSString *e_ = (str); if (e_.length) { \
        NSMutableDictionary *a_ = (NSMutableDictionary *)style(size, w, c, (flags)); if (link) a_[RFLink] = (link); \
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:e_ attributes:a_]]; } } while (0)
    #define FLUSH(to) EMIT([s substringWithRange:NSMakeRange(from, (to) - from)], f, url)
    while (i < n) {
        unichar ch = [s characterAtIndex:i];
        if (ch == '\\' && i + 1 < n && [s characterAtIndex:i + 1] < 128 && ispunct([s characterAtIndex:i + 1])) {
            FLUSH(i); from = i + 1; i += 2; continue;
        }
        if (ch == '`') {
            NSUInteger k = 0; while (i + k < n && [s characterAtIndex:i + k] == '`') k++;
            NSString *ticks = [@"" stringByPaddingToLength:k withString:@"`" startingAtIndex:0];
            NSRange end = [s rangeOfString:ticks options:0 range:NSMakeRange(i + k, n - i - k)];
            while (end.location != NSNotFound && NSMaxRange(end) < n && [s characterAtIndex:NSMaxRange(end)] == '`')   // a longer run: not ours
                end = NSMaxRange(end) + k <= n ? [s rangeOfString:ticks options:0 range:NSMakeRange(NSMaxRange(end) + 1, n - NSMaxRange(end) - 1)] : NSMakeRange(NSNotFound, 0);
            if (end.location == NSNotFound) { i += k; continue; }
            FLUSH(i);
            NSString *code = [s substringWithRange:NSMakeRange(i + k, end.location - i - k)];
            if (code.length > 2 && [code hasPrefix:@" "] && [code hasSuffix:@" "]) code = [code substringWithRange:NSMakeRange(1, code.length - 2)];
            EMIT(code, f | S_CODE, url);
            i = from = NSMaxRange(end); continue;
        }
        if (ch == '*' || ch == '_' || ch == '~') {
            NSUInteger k = 0; while (i + k < n && [s characterAtIndex:i + k] == ch) k++;
            NSUInteger d = ch == '~' ? 2 : MIN(k, 3u);
            unichar before = i ? [s characterAtIndex:i - 1] : ' ', after = i + k < n ? [s characterAtIndex:i + k] : ' ';
            // "2*3*4" and snake_case are not emphasis: a lone * or any _ run inside a word stays as typed
            BOOL opens = k >= d && !isSpace(after) && !(isWord(before) && (ch == '_' || d == 1));
            NSUInteger j = NSNotFound;
            for (NSUInteger p = i + k; opens && p + d <= n; p++) {
                if ([s characterAtIndex:p] != ch) continue;
                NSUInteger r = 0; while (p + r < n && [s characterAtIndex:p + r] == ch) r++;
                unichar pb = [s characterAtIndex:p - 1], pa = p + r < n ? [s characterAtIndex:p + r] : ' ';
                if (r >= d && !isSpace(pb) && !(ch == '_' && isWord(pa)) && (d > 1 || r == 1)) { j = p + r - d; break; }
                p += r - 1;
            }
            if (j == NSNotFound) { i += k; continue; }
            FLUSH(i);
            int add = ch == '~' ? S_STRIKE : d == 3 ? S_BOLD | S_ITAL : d == 2 ? S_BOLD : S_ITAL;
            inl(out, [s substringWithRange:NSMakeRange(i + d, j - i - d)], size, w, c, f | add, url);
            i = from = j + d; continue;
        }
        if (ch == '[' && !url) {
            NSRange mid = [s rangeOfString:@"](" options:0 range:NSMakeRange(i + 1, n - i - 1)];
            NSRange end = mid.location == NSNotFound ? mid : [s rangeOfString:@")" options:0 range:NSMakeRange(NSMaxRange(mid), n - NSMaxRange(mid))];
            NSString *label = end.location == NSNotFound ? nil : [s substringWithRange:NSMakeRange(i + 1, mid.location - i - 1)];
            if (label.length && [label rangeOfString:@"\n"].location == NSNotFound && [label rangeOfString:@"["].location == NSNotFound) {
                NSString *u = trim([s substringWithRange:NSMakeRange(NSMaxRange(mid), end.location - NSMaxRange(mid))]);
                NSRange sp = [u rangeOfString:@" "]; if (sp.location != NSNotFound) u = [u substringToIndex:sp.location];   // (url "title")
                FLUSH(i);
                inl(out, label, size, w, c, f | S_LINK, u);
                i = from = NSMaxRange(end); continue;
            }
        }
        if (ch == 'h' && !url && (i == 0 || !isWord([s characterAtIndex:i - 1])) && n - i > 8 &&
            ([[s substringWithRange:NSMakeRange(i, 7)] isEqual:@"http://"] || [[s substringWithRange:NSMakeRange(i, 8)] isEqual:@"https://"])) {
            NSUInteger e = i;
            while (e < n && !isSpace([s characterAtIndex:e]) && ![@"<>\"`" containsString:[s substringWithRange:NSMakeRange(e, 1)]]) e++;
            while (e > i + 8 && [@".,;:!?)]*_'" containsString:[s substringWithRange:NSMakeRange(e - 1, 1)]]) e--;   // the sentence's, not the link's
            FLUSH(i);
            NSString *u = [s substringWithRange:NSMakeRange(i, e - i)];
            EMIT(u, f | S_LINK, u);
            i = from = e; continue;
        }
        i++;
    }
    FLUSH(n);
    #undef EMIT
    #undef FLUSH
}
static NSAttributedString *rich(NSString *s, CGFloat size, NSFontWeight w, NSColor *c, int f) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    inl(out, s, size, w, c, f, nil);
    return out;
}

#pragma mark blocks

static BOOL isRule(NSString *t) {
    unichar c = t.length ? [t characterAtIndex:0] : 0; int k = 0;
    if (c != '-' && c != '*' && c != '_') return NO;
    for (NSUInteger i = 0; i < t.length; i++) { unichar x = [t characterAtIndex:i]; if (x == c) k++; else if (x != ' ') return NO; }
    return k >= 3;
}
static BOOL isFence(NSString *t) { return [t hasPrefix:@"```"] || [t hasPrefix:@"~~~"]; }
static NSString *divClass(NSString *t) {   // "::: bubble" → "bubble"; nil for anything else (a lone ":::" ends one)
    NSString *c = [t hasPrefix:@":::"] ? trim([t substringFromIndex:3]) : nil;
    return [@[@"bubble", @"center", @"dim", @"copy", @"draft"] containsObject:c ?: @""] ? c : nil;
}
// "![alt](/path/to/picture.png)" alone on a line, the file on this Mac: shown as the picture. (Anything else written
// that way, a web address included, stays a link: nothing is fetched.)
static NSString *imagePath(NSString *t) {
    if (![t hasPrefix:@"!["] || ![t hasSuffix:@")"]) return nil;
    NSRange mid = [t rangeOfString:@"]("];
    if (mid.location == NSNotFound) return nil;
    NSString *p = trim([t substringWithRange:NSMakeRange(NSMaxRange(mid), t.length - NSMaxRange(mid) - 1)]);
    if ([p hasPrefix:@"file://"]) p = [NSURL URLWithString:p].path;
    p = p.stringByExpandingTildeInPath;
    if (![p hasPrefix:@"/"] || ![@[@"png", @"jpg", @"jpeg", @"gif", @"webp", @"heic", @"tiff", @"bmp"] containsObject:p.pathExtension.lowercaseString]) return nil;
    return p;
}
// A picture at the size it is shown (at most 420 x 280 pt, twice that in pixels), decoded once per file and kept until
// the respawn: ~1.5 MB each, where the file's own pixels would be several times that.
static id thumb(NSString *path, NSSize *size) {
    static NSMutableDictionary *cache; if (!cache) cache = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@:%ld", path, (long)mtimeOf(path)];
    NSArray *hit = cache[key];
    if (!hit) {
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
        NSDictionary *props = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
        CGFloat pw = [props[(id)kCGImagePropertyPixelWidth] doubleValue], ph = [props[(id)kCGImagePropertyPixelHeight] doubleValue];
        if ([props[(id)kCGImagePropertyOrientation] intValue] >= 5) { CGFloat t = pw; pw = ph; ph = t; }   // stored on its side
        if (pw > 0 && ph > 0) {
            CGFloat k = MIN(1, MIN(420 / pw, 280 / ph)); NSSize z = NSMakeSize(round(pw * k), round(ph * k));
            CGImageRef im = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
                (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                (id)kCGImageSourceThumbnailMaxPixelSize: @(MAX(z.width, z.height) * 2)});
            if (im) hit = cache[key] = @[CFBridgingRelease(im), [NSValue valueWithSize:z]];
        }
        if (src) CFRelease(src);
    }
    if (!hit) return nil;
    *size = [hit[1] sizeValue];
    return hit[0];
}
static int headLevel(NSString *t) {
    NSUInteger h = 0; while (h < t.length && h < 7 && [t characterAtIndex:h] == '#') h++;
    return h >= 1 && h <= 6 && (h == t.length || [t characterAtIndex:h] == ' ') ? (int)h : 0;
}
// "- x", "* x", "+ x", "1. x", "2) x" → the bullet to draw, the nesting depth and the rest of the line
static BOOL itemStart(NSString *l, int *depth, NSString **marker, NSString **rest) {
    NSUInteger i = 0, col = 0, n = l.length;
    for (; i < n; i++) { unichar c = [l characterAtIndex:i]; if (c == ' ') col++; else if (c == '\t') col += 4; else break; }
    if (i >= n) return NO;
    unichar c = [l characterAtIndex:i]; NSUInteger j = i; NSString *m = nil;
    if (c == '-' || c == '*' || c == '+') { j = i + 1; m = @"•"; }
    else if (isdigit(c) && c < 128) {
        while (j < n && j - i < 9 && [l characterAtIndex:j] < 128 && isdigit([l characterAtIndex:j])) j++;
        if (j >= n || ([l characterAtIndex:j] != '.' && [l characterAtIndex:j] != ')')) return NO;
        m = [[l substringWithRange:NSMakeRange(i, j - i)] stringByAppendingString:@"."]; j++;
    } else return NO;
    if (j < n && [l characterAtIndex:j] != ' ') return NO;
    if (depth) *depth = (int)MIN(col / 2, 4u);
    if (marker) *marker = m;
    if (rest) *rest = j < n ? trim([l substringFromIndex:j]) : @"";
    return YES;
}
static NSArray<NSString *> *tableCells(NSString *row) {
    NSMutableArray *out = [NSMutableArray array]; NSMutableString *cur = [NSMutableString string];
    NSString *t = trim(row);
    for (NSUInteger i = 0; i < t.length; i++) {
        unichar c = [t characterAtIndex:i];
        if (c == '\\' && i + 1 < t.length && [t characterAtIndex:i + 1] == '|') { [cur appendString:@"|"]; i++; }
        else if (c == '|') { if (i) [out addObject:trim(cur)]; cur = [NSMutableString string]; }
        else [cur appendFormat:@"%C", c];
    }
    if (trim(cur).length) [out addObject:trim(cur)];
    return out;
}
static BOOL isTableSep(NSString *t) {
    if ([t rangeOfString:@"-"].location == NSNotFound || [t rangeOfString:@"|"].location == NSNotFound) return NO;
    for (NSUInteger i = 0; i < t.length; i++) { unichar c = [t characterAtIndex:i]; if (c != '-' && c != '|' && c != ':' && c != ' ') return NO; }
    return YES;
}
static BOOL startsBlock(NSArray<NSString *> *L, NSUInteger i) {
    NSString *t = trim(L[i]);
    return isFence(t) || divClass(t) || imagePath(t) || headLevel(t) || isRule(t) || [t hasPrefix:@">"] || itemStart(L[i], NULL, NULL, NULL) ||
           ([t rangeOfString:@"|"].location != NSNotFound && i + 1 < L.count && isTableSep(trim(L[i + 1])));
}
static TBlock *mk(int kind, int level, NSString *src, NSString *marker) {
    TBlock *b = [TBlock new]; b->kind = kind; b->level = level; b->src = src; b->marker = marker; return b;
}
static NSArray<TBlock *> *parse(NSString *md) {
    NSMutableArray<TBlock *> *out = [NSMutableArray array];
    md = [[md stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\t" withString:@"    "];
    NSArray<NSString *> *L = [md componentsSeparatedByString:@"\n"];
    NSUInteger i = 0, n = L.count;
    while (i < n) {
        NSString *t = trim(L[i]);
        if (!t.length) { i++; continue; }
        if (isFence(t)) {   // to the closing fence, or to the end while the rest is still arriving
            NSString *f = [t substringToIndex:3]; NSMutableArray *body = [NSMutableArray array];
            NSUInteger ind = [L[i] rangeOfString:f].location;
            for (i++; i < n && ![trim(L[i]) hasPrefix:f]; i++) {
                NSString *l = L[i]; NSUInteger cut = 0;
                while (cut < ind && cut < l.length && [l characterAtIndex:cut] == ' ') cut++;   // a fence inside a list item is indented with it
                [body addObject:[l substringFromIndex:cut]];
            }
            i++;
            [out addObject:mk(B_CODE, 0, [body componentsJoinedByString:@"\n"], nil)];
            continue;
        }
        NSString *cls = divClass(t);
        if (cls) {
            NSMutableArray *body = [NSMutableArray array];
            for (i++; i < n && ![trim(L[i]) isEqual:@":::"]; i++) [body addObject:trim(L[i])];
            i++;
            [out addObject:mk(B_DIV, 0, [body componentsJoinedByString:@"\n"], cls)];
            continue;
        }
        if (imagePath(t)) { [out addObject:mk(B_IMAGE, 0, imagePath(t), [t hasPrefix:@"![mine]"] ? @"mine" : nil)]; i++; continue; }   // "![mine](…)": the reader's own picture, on their side
        int h = headLevel(t);
        if (h) {
            NSString *s = trim([t substringFromIndex:h]);
            while ([s hasSuffix:@"#"]) s = trim([s substringToIndex:s.length - 1]);
            [out addObject:mk(B_HEAD, h, s, nil)]; i++; continue;
        }
        if (isRule(t)) { [out addObject:mk(B_RULE, 0, @"", nil)]; i++; continue; }
        if ([t hasPrefix:@">"]) {
            NSMutableArray *body = [NSMutableArray array];
            for (; i < n && [trim(L[i]) hasPrefix:@">"]; i++) [body addObject:trim([trim(L[i]) substringFromIndex:1])];
            [out addObject:mk(B_QUOTE, 0, [body componentsJoinedByString:@"\n"], nil)];
            continue;
        }
        if ([t rangeOfString:@"|"].location != NSNotFound && i + 1 < n && isTableSep(trim(L[i + 1]))) {
            NSMutableArray *body = [NSMutableArray array];
            for (; i < n && trim(L[i]).length && [L[i] rangeOfString:@"|"].location != NSNotFound; i++) [body addObject:trim(L[i])];
            [out addObject:mk(B_TABLE, 0, [body componentsJoinedByString:@"\n"], nil)];
            continue;
        }
        int depth; NSString *marker, *rest;
        NSMutableArray *body = [NSMutableArray array];
        if (itemStart(L[i], &depth, &marker, &rest)) {
            [body addObject:rest];
            for (i++; i < n && trim(L[i]).length && !startsBlock(L, i); i++) [body addObject:trim(L[i])];
            [out addObject:mk(B_ITEM, depth, [body componentsJoinedByString:@"\n"], marker)];
            continue;
        }
        [body addObject:t];
        for (i++; i < n && trim(L[i]).length && !startsBlock(L, i); i++) [body addObject:trim(L[i])];
        [out addObject:mk(B_PARA, 0, [body componentsJoinedByString:@"\n"], nil)];
    }
    return out;
}

static CGFloat heightOf(NSAttributedString *s, CGFloat w) {
    return s.length ? ceil([s boundingRectWithSize:NSMakeSize(w, 1e6) options:NSStringDrawingUsesLineFragmentOrigin].size.height) : 0;
}
static void layout(TBlock *b, CGFloat width) {
    CGFloat avail = width - 2 * PADX;
    NSColor *ink = NSColor.labelColor, *dim = NSColor.secondaryLabelColor;
    b->x = PADX; b->w = avail;
    switch (b->kind) {
    case B_HEAD: {
        static const CGFloat sizes[] = {21, 18, 16, 14, 14, 14};
        b->str = rich(b->src, sizes[b->level - 1], NSFontWeightBold, ink, S_BOLD);
        b->h = heightOf(b->str, b->w); break;
    }
    case B_CODE: {
        b->str = [[NSAttributedString alloc] initWithString:b->src attributes:@{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:12.5 weight:NSFontWeightRegular], NSForegroundColorAttributeName: ink,
            NSParagraphStyleAttributeName: para(NSLineBreakByCharWrapping)}];
        b->x = PADX + 12; b->w = avail - 24 - 26;   // the copy button has the top right corner
        b->h = MAX(heightOf(b->str, b->w), 16) + 20; break;
    }
    case B_ITEM: {
        b->mark = [[NSAttributedString alloc] initWithString:b->marker attributes:style(BODY, NSFontWeightRegular, dim, 0)];
        CGFloat ind = 4 + b->level * 20, mw = b->marker.length <= 2 ? 20 : ceil(b->mark.size.width) + 6;   // "1." and "2." line up
        b->str = rich(b->src, BODY, NSFontWeightRegular, ink, 0);
        b->x = PADX + ind + mw; b->w = avail - ind - mw;
        b->h = MAX(heightOf(b->str, b->w), heightOf(b->mark, 100)); break;
    }
    case B_QUOTE:
        b->str = rich(b->src, BODY, NSFontWeightRegular, dim, 0);
        b->x = PADX + 14; b->w = avail - 14;
        b->h = heightOf(b->str, b->w); break;
    case B_RULE: b->h = 1; break;
    case B_IMAGE: {
        NSSize z;
        b->img = thumb(b->src, &z);
        if (b->img) { b->w = z.width; b->h = z.height; if (b->marker) b->x = PADX + avail - b->w; }
        else { b->str = rich([NSString stringWithFormat:@"The picture is no longer there: %@", b->src.lastPathComponent], BODY, NSFontWeightRegular, dim, 0); b->h = heightOf(b->str, b->w); }
        break;
    }
    case B_DIV:
        if (isCopy(b->marker)) { b->h = 18; break; }
        if (isBubble(b->marker)) {   // as wide as its text, up to three quarters of the pane, against the right edge
            b->str = rich(b->src, BODY, NSFontWeightRegular, ink, 0);
            CGFloat maxw = floor(avail * 0.76) - 28;
            b->w = MIN(maxw, ceil([b->str boundingRectWithSize:NSMakeSize(maxw, 1e6) options:NSStringDrawingUsesLineFragmentOrigin].size.width) + 1);
            b->x = PADX + avail - b->w - 14;
            b->h = heightOf(b->str, b->w) + 18 + 22;   // the pill, and under it a row for its copy button
        } else {
            NSMutableAttributedString *m = [rich(b->src, [b->marker isEqual:@"center"] ? 13.5 : BODY, NSFontWeightRegular, dim, 0) mutableCopy];
            if ([b->marker isEqual:@"center"]) {
                NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter; ps.lineSpacing = 7;
                [m addAttribute:NSParagraphStyleAttributeName value:ps range:NSMakeRange(0, m.length)];
                b->x = PADX + 70; b->w = avail - 140;
            } else if ([b->marker isEqual:@"draft"]) {   // a line about what is waiting to be sent: small, on the reader's side
                m = [rich(b->src, 12.5, NSFontWeightRegular, dim, 0) mutableCopy];
                NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentRight;
                [m addAttribute:NSParagraphStyleAttributeName value:ps range:NSMakeRange(0, m.length)];
            }
            b->str = m; b->h = heightOf(m, b->w);
        }
        break;
    case B_TABLE: {
        NSArray<NSString *> *lines = [b->src componentsSeparatedByString:@"\n"];
        NSMutableArray *rows = [NSMutableArray array]; NSUInteger cols = 0;
        for (NSUInteger r = 0; r < lines.count; r++) {
            if (r == 1) continue;   // |---|---|
            NSMutableArray *row = [NSMutableArray array];
            for (NSString *c in tableCells(lines[r])) [row addObject:rich(c, 13, r ? NSFontWeightRegular : NSFontWeightSemibold, ink, 0)];
            cols = MAX(cols, row.count); [rows addObject:row];
        }
        if (!cols) { b->h = 0; break; }
        // "| | |" as the header (a model's way to write a two-column list of facts): no header row at all
        BOOL blank = YES; for (NSAttributedString *c in rows[0]) if (c.length) blank = NO;
        b->level = blank && rows.count > 1;
        if (b->level) [rows removeObjectAtIndex:0];
        // each column gets what its widest cell wants; when that is more than the pane has, the wide ones share what is left
        CGFloat want[cols], pad = 16, room = avail - cols * pad, sum = 0, fair = room / cols, over = 0, spare = room;
        for (NSUInteger c = 0; c < cols; c++) want[c] = 20;
        for (NSArray *row in rows) for (NSUInteger c = 0; c < row.count; c++) want[c] = MAX(want[c], ceil([row[c] size].width) + 1);
        for (NSUInteger c = 0; c < cols; c++) { sum += want[c]; if (want[c] > fair) over += want[c]; else spare -= want[c]; }
        NSMutableArray *cw = [NSMutableArray array];
        for (NSUInteger c = 0; c < cols; c++) [cw addObject:@(sum <= room || want[c] <= fair ? want[c] : floor(spare * want[c] / over))];
        NSMutableArray *rh = [NSMutableArray array]; CGFloat total = 0;
        for (NSArray *row in rows) {
            CGFloat h = 16;
            for (NSUInteger c = 0; c < row.count; c++) h = MAX(h, heightOf(row[c], [cw[c] doubleValue]));
            [rh addObject:@(h + 12)]; total += h + 12;
        }
        b->cells = rows; b->colW = cw; b->rowH = rh; b->h = total; break;
    }
    default:
        b->str = rich(b->src, BODY, NSFontWeightRegular, ink, 0);
        b->h = heightOf(b->str, b->w);
    }
}

#pragma mark document

@implementation TextDoc { NSArray<TBlock *> *blocks; CGFloat width; }
+ (TextDoc *)docWithMarkdown:(NSString *)md width:(CGFloat)w reusing:(TextDoc *)old {
    TextDoc *d = [TextDoc new]; d->width = w; d->_anchor = -1;
    NSArray<TBlock *> *bs = parse(md ?: @"");
    NSMutableArray *out = [NSMutableArray array];
    // an answer grows at its end: every block but the last few is the one laid out last time, so keep it (and its height)
    BOOL same = old && old->width == w;
    CGFloat h = 2 * PADY;
    for (NSUInteger i = 0; i < bs.count; i++) {
        TBlock *b = bs[i], *o = same && i < old->blocks.count ? old->blocks[i] : nil, *prev = i ? out[i - 1] : nil;
        if (o && o->kind == b->kind && o->level == b->level && [o->src isEqual:b->src] && (o->marker == b->marker || [o->marker isEqual:b->marker])) b = o;
        else layout(b, w);
        BOOL bubble = b->kind == B_DIV && isBubble(b->marker);
        b->gap = !prev ? (b->kind == B_DIV && [b->marker isEqual:@"center"] ? 104 : 0) : bubble ? 26
               : b->kind == B_DIV && isCopy(b->marker) ? 9
               : prev->kind == B_DIV && isBubble(prev->marker) ? 10 : b->kind == B_HEAD ? 18 : (b->kind == B_ITEM && prev->kind == B_ITEM) ? 5 : 11;
        h += b->gap;
        if (bubble) d->_anchor = h - 2 * PADY;   // scrolled here, the bubble sits where the view's first block would (h runs PADY ahead of its top)
        h += b->h;
        [out addObject:b];
    }
    d->blocks = out;
    d->_height = h;
    return d;
}
// Where a block's copy button is (a 14 pt glyph; y is the block's top), or NSZeroRect when it has none.
static NSRect copyRect(TBlock *b, CGFloat y, CGFloat width) {
    if (b->kind == B_CODE) return NSMakeRect(width - PADX - 12 - 14, y + 10, 14, 14);
    if (b->kind == B_IMAGE && b->img) return NSMakeRect(b->marker ? b->x - 12 - 14 : b->x + b->w + 12, y + 4, 14, 14);
    if (b->kind == B_DIV && isBubble(b->marker)) return NSMakeRect(b->x + b->w + 14 - 14 - 8, y + b->h - 14, 14, 14);   // under the pill, at its right end
    if (b->kind == B_DIV && isCopy(b->marker)) return NSMakeRect(PADX + 1, y + 2, 14, 14);
    return NSZeroRect;
}
static void drawCopy(NSRect r, BOOL done) {   // two overlapping sheets, or a tick once it has been pressed
    NSBezierPath *p = [NSBezierPath bezierPath]; p.lineWidth = 1.3; p.lineCapStyle = NSLineCapStyleRound; p.lineJoinStyle = NSLineJoinStyleRound;
    CGFloat x = r.origin.x, y = r.origin.y;
    if (done) {
        [p moveToPoint:NSMakePoint(x + 2.5, y + 7.5)]; [p lineToPoint:NSMakePoint(x + 5.8, y + 10.8)]; [p lineToPoint:NSMakePoint(x + 11.8, y + 3.6)];
        p.lineWidth = 1.6; [NSColor.labelColor setStroke]; [p stroke];
        return;
    }
    [p appendBezierPathWithRoundedRect:NSMakeRect(x + 4.5, y + 4.5, 8.5, 8.5) xRadius:2 yRadius:2];
    [p moveToPoint:NSMakePoint(x + 2.5, y + 9.5)];   // the sheet behind: the part of it that shows
    [p appendBezierPathWithArcFromPoint:NSMakePoint(x + 1, y + 9.5) toPoint:NSMakePoint(x + 1, y + 8) radius:1.5];
    [p lineToPoint:NSMakePoint(x + 1, y + 2.5)];
    [p appendBezierPathWithArcFromPoint:NSMakePoint(x + 1, y + 1) toPoint:NSMakePoint(x + 2.5, y + 1) radius:1.5];
    [p lineToPoint:NSMakePoint(x + 8, y + 1)];
    [p appendBezierPathWithArcFromPoint:NSMakePoint(x + 9.5, y + 1) toPoint:NSMakePoint(x + 9.5, y + 2.5) radius:1.5];
    [[NSColor.labelColor colorWithAlphaComponent:0.42] setStroke]; [p stroke];
}
- (void)drawAt:(CGFloat)off height:(CGFloat)vh {
    CGFloat y = PADY - off;
    NSColor *ink = NSColor.labelColor;
    double now = CFAbsoluteTimeGetCurrent();
    for (TBlock *b in blocks) {
        y += b->gap;
        if (y > vh) break;
        if (y + b->h < 0) { y += b->h; continue; }
        NSStringDrawingOptions o = NSStringDrawingUsesLineFragmentOrigin;
        NSRect cr = copyRect(b, y, width);
        if (cr.size.width) drawCopy(cr, now < b->flash);
        switch (b->kind) {
        case B_IMAGE:   // the picture itself is a colour layer ui.m places over this spot (-imagesAt:height:)
            if (!b->img) [b->str drawWithRect:NSMakeRect(b->x, y, b->w, b->h) options:o];
            else { [[ink colorWithAlphaComponent:0.05] setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(b->x, y, b->w, b->h) xRadius:8 yRadius:8] fill]; }
            break;
        case B_CODE:
            [[ink colorWithAlphaComponent:0.06] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(PADX, y, width - 2 * PADX, b->h) xRadius:8 yRadius:8] fill];
            [b->str drawWithRect:NSMakeRect(b->x, y + 10, b->w, b->h - 20) options:o];
            break;
        case B_ITEM:
            [b->mark drawWithRect:NSMakeRect(b->x - (b->marker.length <= 2 ? 20 : ceil(b->mark.size.width) + 6), y, 100, b->h) options:o];
            [b->str drawWithRect:NSMakeRect(b->x, y, b->w, b->h) options:o];
            break;
        case B_QUOTE:
            [[ink colorWithAlphaComponent:0.25] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(PADX, y + 1, 3, b->h - 2) xRadius:1.5 yRadius:1.5] fill];
            [b->str drawWithRect:NSMakeRect(b->x, y, b->w, b->h) options:o];
            break;
        case B_DIV:
            if (isCopy(b->marker)) break;
            if (isBubble(b->marker)) {
                [[ink colorWithAlphaComponent:0.09] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(b->x - 14, y, b->w + 28, b->h - 22) xRadius:15 yRadius:15] fill];
                [b->str drawWithRect:NSMakeRect(b->x, y + 9, b->w, b->h - 18 - 22) options:o];
            } else [b->str drawWithRect:NSMakeRect(b->x, y, b->w, b->h) options:o];
            break;
        case B_RULE:
            [[ink colorWithAlphaComponent:0.14] setFill];
            NSRectFillUsingOperation(NSMakeRect(PADX, y, width - 2 * PADX, 1), NSCompositingOperationSourceOver);
            break;
        case B_TABLE: {
            CGFloat ry = y;
            for (NSUInteger r = 0; r < b->cells.count; r++) {
                CGFloat rh = [b->rowH[r] doubleValue], cx = PADX;
                if (r == 0 && !b->level) { [[ink colorWithAlphaComponent:0.05] setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(PADX, ry, width - 2 * PADX, rh) xRadius:6 yRadius:6] fill]; }
                else if (r > (b->level ? 0 : 1)) { [[ink colorWithAlphaComponent:0.09] setFill]; NSRectFillUsingOperation(NSMakeRect(PADX, ry, width - 2 * PADX, 1), NSCompositingOperationSourceOver); }
                for (NSUInteger c = 0; c < b->cells[r].count; c++) {
                    CGFloat cw = [b->colW[c] doubleValue];
                    [b->cells[r][c] drawWithRect:NSMakeRect(cx + 8, ry + 6, cw, rh - 12) options:o];
                    cx += cw + 16;
                }
                ry += rh;
            }
            break;
        }
        default: [b->str drawWithRect:NSMakeRect(b->x, y, b->w, b->h) options:o];
        }
        y += b->h;
    }
}
- (NSArray *)imagesAt:(CGFloat)off height:(CGFloat)vh {
    NSMutableArray *out = [NSMutableArray array];
    CGFloat y = PADY - off;
    for (TBlock *b in blocks) {
        y += b->gap;
        if (b->img && y < vh && y + b->h > 0) [out addObject:@[b->img, [NSValue valueWithRect:NSMakeRect(b->x, y, b->w, b->h)]]];
        y += b->h;
    }
    return out;
}
- (NSArray<NSValue *> *)copyPoints {   // the middle of every copy button, top to bottom (snapshots name them, tests click them)
    NSMutableArray *out = [NSMutableArray array];
    CGFloat y = PADY;
    for (TBlock *b in blocks) {
        y += b->gap;
        NSRect cr = copyRect(b, y, width);
        if (cr.size.width) [out addObject:[NSValue valueWithPoint:NSMakePoint(NSMidX(cr), NSMidY(cr))]];
        y += b->h;
    }
    return out;
}
- (NSDictionary *)hitAt:(NSPoint)p {
    CGFloat y = PADY;
    for (TBlock *b in blocks) {
        y += b->gap;
        NSRect cr = copyRect(b, y, width);
        if (cr.size.width && NSPointInRect(p, NSInsetRect(cr, -8, -8))) {   // a finger-sized target around the glyph
            b->flash = CFAbsoluteTimeGetCurrent() + 1.2;
            if (b->kind == B_IMAGE) return @{@"copyfile": b->src};
            if (b->kind == B_DIV && isCopy(b->marker)) return @{@"action": b->src};
            return @{@"copy": b->kind == B_CODE ? b->src : b->str.string};
        }
        if (b->img && NSPointInRect(p, NSMakeRect(b->x, y, b->w, b->h))) return @{@"open": b->src};
        y += b->h;
    }
    NSString *url = [self linkAt:p];
    return url ? @{@"url": url} : nil;
}
// The link under a point of the pane (same coordinates as drawAt: with off added back), or nil. The line breaks come from
// Core Text here and from string drawing on screen; both wrap the same attributed string at the same width.
- (NSString *)linkAt:(NSPoint)p {
    CGFloat y = PADY;
    for (TBlock *b in blocks) {
        y += b->gap;
        if (p.y < y) return nil;
        if (p.y >= y + b->h || !b->str || b->kind == B_CODE || b->kind == B_IMAGE || (b->kind == B_DIV && isBubble(b->marker))) { y += b->h; continue; }
        if (p.x < b->x || p.x > b->x + b->w) return nil;
        CTFramesetterRef fs = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)b->str);
        CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, b->w, 1e6), NULL);
        CTFrameRef fr = CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), path, NULL);
        NSArray *lines = (__bridge NSArray *)CTFrameGetLines(fr);
        CGPoint origins[lines.count ?: 1]; CTFrameGetLineOrigins(fr, CFRangeMake(0, 0), origins);
        NSString *url = nil;
        for (NSUInteger i = 0; i < lines.count; i++) {
            CTLineRef l = (__bridge CTLineRef)lines[i];
            CGFloat asc, desc, lead, lw = CTLineGetTypographicBounds(l, &asc, &desc, &lead);
            CGFloat top = y + (1e6 - origins[i].y) - asc, bottom = i + 1 < lines.count ? y + (1e6 - origins[i + 1].y) - asc : y + b->h;
            if (p.y < top || p.y >= bottom) continue;
            CGFloat lx = p.x - b->x - origins[i].x;
            if (lx < 0 || lx > lw) break;
            CFIndex idx = CTLineGetStringIndexForPosition(l, CGPointMake(lx, 0));
            CFRange lr = CTLineGetStringRange(l);
            // the index is the nearest caret position: the character under the point is the one before it when the point is in its right half
            for (CFIndex k = MAX(lr.location, idx - 1); k <= idx && k < lr.location + lr.length && !url; k++) {
                CGFloat x0 = CTLineGetOffsetForStringIndex(l, k, NULL), x1 = CTLineGetOffsetForStringIndex(l, k + 1, NULL);
                if (lx >= x0 && lx < x1) url = [b->str attribute:RFLink atIndex:k effectiveRange:NULL];
            }
            break;
        }
        CFRelease(fr); CGPathRelease(path); CFRelease(fs);
        return url;
    }
    return nil;
}
// For tests: one line per block, "[p] text", "[h2] text", "[code] a⏎b", "[li] • text", "[quote] …", "[hr]", "[table] a | b⏎1 | 2",
// "[bubble] …", "[center] …", "[dim] …", with the styling gone (so "**x**" must read "x") and links as "text <url>".
- (NSString *)plain {
    NSMutableString *out = [NSMutableString string];
    NSString *(^flat)(NSAttributedString *) = ^NSString *(NSAttributedString *a) {
        NSMutableString *s = [NSMutableString string];
        [a enumerateAttribute:RFLink inRange:NSMakeRange(0, a.length) options:0 usingBlock:^(id url, NSRange r, BOOL *stop) {
            [s appendString:[a.string substringWithRange:r]];
            if (url && ![url isEqual:[a.string substringWithRange:r]]) [s appendFormat:@" <%@>", url];
        }];
        return [s stringByReplacingOccurrencesOfString:@"\n" withString:@"⏎"];
    };
    for (TBlock *b in blocks) {
        switch (b->kind) {
        case B_HEAD: [out appendFormat:@"[h%d] %@\n", b->level, flat(b->str)]; break;
        case B_CODE: [out appendFormat:@"[code] %@\n", flat(b->str)]; break;
        case B_ITEM: [out appendFormat:@"[li%@] %@ %@\n", b->level ? [NSString stringWithFormat:@"%d", b->level] : @"", b->marker, flat(b->str)]; break;
        case B_QUOTE: [out appendFormat:@"[quote] %@\n", flat(b->str)]; break;
        case B_RULE: [out appendString:@"[hr]\n"]; break;
        case B_DIV: [out appendFormat:@"[%@] %@\n", b->marker, isCopy(b->marker) ? b->src : flat(b->str)]; break;
        case B_IMAGE: [out appendFormat:b->img ? @"[image] %@ %dx%d\n" : @"[image] %@ (missing)\n", b->src.lastPathComponent, (int)b->w, (int)b->h]; break;
        case B_TABLE: {
            NSMutableArray *rows = [NSMutableArray array];
            for (NSArray *row in b->cells) { NSMutableArray *cs = [NSMutableArray array]; for (NSAttributedString *c in row) [cs addObject:flat(c)]; [rows addObject:[cs componentsJoinedByString:@" | "]]; }
            [out appendFormat:@"[table] %@\n", [rows componentsJoinedByString:@"⏎"]]; break;
        }
        default: [out appendFormat:@"[p] %@\n", flat(b->str)];
        }
    }
    return out;
}
@end
