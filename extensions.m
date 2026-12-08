// Raycast Store commands run in a short-lived Node child. Root search only reads manifests.
#import "rf.h"
#import <fcntl.h>
#import <signal.h>

static NSString *extDir(void) { return [cfgDir() stringByAppendingPathComponent:@"extensions"]; }
static NSString *runtimeDir(void) { return [rfDataDir() stringByAppendingPathComponent:@"extension-runtime"]; }
static NSString *resource(NSString *file) {
    return [[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"extensions"] stringByAppendingPathComponent:file];
}
static NSString *str(id obj) { return [obj isKindOfClass:NSString.class] ? obj : nil; }
static NSArray *array(id obj) { return [obj isKindOfClass:NSArray.class] ? obj : @[]; }
static NSDictionary *dict(id obj) { return [obj isKindOfClass:NSDictionary.class] ? obj : @{}; }
static BOOL validName(id s) {
    if (!str(s).length || [s hasPrefix:@"."]) return NO;
    static NSCharacterSet *bad;
    if (!bad) bad = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"].invertedSet;
    return [s rangeOfCharacterFromSet:bad].location == NSNotFound;
}
static BOOL onMac(NSDictionary *d) { return !d[@"platforms"] || [array(d[@"platforms"]) containsObject:@"macOS"]; }
static BOOL darkIcons(void) {
    return [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
}
static id iconSource(id spec, BOOL dark) {
    id source = dict(spec)[@"source"] ?: spec;
    NSDictionary *pair = dict(source);
    if (pair[@"light"] || pair[@"dark"])
        return str(pair[dark ? @"dark" : @"light"]) ?: str(pair[dark ? @"light" : @"dark"]);
    return source;
}
static NSCache *iconCache(void) {
    static NSCache *cache;
    if (!cache) { cache = [NSCache new]; cache.countLimit = 256; }
    return cache;
}
static NSString *darkAsset(NSString *path) {
    return [[path.stringByDeletingPathExtension stringByAppendingString:@"@dark"] stringByAppendingPathExtension:path.pathExtension];
}
static id assetIcon(NSString *path, BOOL dark) {
    if (!path.length) return nil;
    if (dark && path.pathExtension.length && ![path.stringByDeletingPathExtension hasSuffix:@"@dark"]) {
        NSString *other = darkAsset(path);
        if ([NSFileManager.defaultManager fileExistsAtPath:other]) path = other;
    }
    id key = @[path, @(mtimeOf(path))], image = [iconCache() objectForKey:key];
    if (!image) {
        image = rfIconImage(rfFileIconPixels(path)) ?: NSNull.null;
        [iconCache() setObject:image forKey:key];
    }
    return image == NSNull.null ? nil : image;
}
static NSColor *iconColor(NSString *value) {
    if ([value hasPrefix:@"#"] && value.length == 7) {
        unsigned rgb = 0;
        if ([[NSScanner scannerWithString:[value substringFromIndex:1]] scanHexInt:&rgb])
            return [NSColor colorWithSRGBRed:(rgb >> 16)/255.0 green:((rgb >> 8) & 255)/255.0 blue:(rgb & 255)/255.0 alpha:1];
    }
    return NSColor.labelColor;
}
static id symbolIcon(NSString *name, NSString *tint) {
    if (!name.length) return nil;
    id key = @[@"symbol", name, tint ?: @"", @(darkIcons())], cached = [iconCache() objectForKey:key];
    if (cached) return cached == NSNull.null ? nil : cached;
    static NSDictionary *names;
    if (!names) names = @{@"save-document":@"square.and.arrow.down", @"bubble":@"bubble.left", @"check-circle":@"checkmark.circle",
        @"clipboard":@"clipboard", @"document":@"doc", @"magnifying-glass":@"magnifyingglass", @"exclamation-mark":@"exclamationmark",
        @"question-mark":@"questionmark", @"info":@"info.circle", @"warning":@"exclamationmark.triangle", @"code":@"chevron.left.forwardslash.chevron.right",
        @"download":@"arrow.down.circle", @"upload":@"arrow.up.circle", @"image":@"photo", @"app-window-sidebar-right":@"sidebar.right",
        @"extension-store":@"puzzlepiece.extension", @"loading":@"arrow.triangle.2.circlepath"};
    NSString *symbol = names[name] ?: [name stringByReplacingOccurrencesOfString:@"-" withString:@"."];
    NSImage *im = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    if (im) im = [im imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[iconColor(tint)]]];
    BOOL glyph = !im && [name rangeOfComposedCharacterSequenceAtIndex:0].length == name.length;
    id result = nil;
    if (im || glyph) {
        NSImage *tile = [NSImage imageWithSize:NSMakeSize(48,48) flipped:NO drawingHandler:^BOOL(NSRect r) {
            if (glyph) {
                NSDictionary *a = @{NSFontAttributeName:[NSFont systemFontOfSize:35], NSForegroundColorAttributeName:iconColor(tint)};
                NSSize size = [name sizeWithAttributes:a];
                [name drawAtPoint:NSMakePoint((48-size.width)/2, (48-size.height)/2) withAttributes:a];
            } else {
                NSSize size = im.size;
                CGFloat fit = 40 / MAX(1, MAX(size.width, size.height));
                [im drawInRect:NSMakeRect((48-size.width*fit)/2, (48-size.height*fit)/2, size.width*fit, size.height*fit)];
            }
            return YES;
        }];
        result = (__bridge id)[tile CGImageForProposedRect:NULL context:nil hints:nil];
    }
    [iconCache() setObject:result ?: NSNull.null forKey:key];
    return result;
}

static CFAbsoluteTime nextScan;
static NSArray<NSDictionary *> *catalog(void) {
    static NSArray *result;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (result && now < nextScan) return result;
    nextScan = now + 1;
    NSFileManager *fm = NSFileManager.defaultManager;
    static NSMutableDictionary *manifests;
    if (!manifests) manifests = [NSMutableDictionary dictionary];
    NSMutableArray *rows = [NSMutableArray array];
    NSArray *folders = [fm contentsOfDirectoryAtPath:extDir() error:nil] ?: @[];
    for (NSString *folder in folders) {
        if (!validName(folder)) continue;
        NSString *dir = [extDir() stringByAppendingPathComponent:folder];
        NSString *file = [dir stringByAppendingPathComponent:@"package.json"];
        NSDictionary *attrs = [fm attributesOfItemAtPath:file error:nil];
        if (!attrs) continue;
        NSArray *stamp = @[attrs.fileModificationDate, @(attrs.fileSize), attrs[NSFileSystemFileNumber]];
        NSDictionary *cached = manifests[folder];
        if (![cached[@"stamp"] isEqual:stamp]) {
            NSData *data = [NSData dataWithContentsOfFile:file];
            NSDictionary *manifest = data ? dict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]) : nil;
            NSMutableArray *entries = [NSMutableArray array];
            if (validName(manifest[@"name"]) && onMac(manifest)) {
                for (id obj in array(manifest[@"commands"])) {
                    NSDictionary *c = dict(obj);
                    NSString *name = str(c[@"name"]), *title = str(c[@"title"]), *mode = str(c[@"mode"]);
                    if (!validName(name) || !title.length || !onMac(c)) continue;
                    if (![@[@"view", @"no-view", @"menu-bar"] containsObject:mode]) continue;
                    NSString *package = str(manifest[@"title"]) ?: manifest[@"name"];
                    NSMutableArray *keywords = [NSMutableArray arrayWithObjects:package, manifest[@"name"], nil];
                    for (id k in array(c[@"keywords"])) if (str(k)) [keywords addObject:k];
                    [entries addObject:@{@"cid":[NSString stringWithFormat:@"extensions.%@/%@", folder, name],
                        @"dir":dir, @"folder":folder, @"name":name, @"title":title, @"package":package,
                        @"disabled":@([c[@"disabledByDefault"] isEqual:@YES]),
                        @"keywords":[keywords componentsJoinedByString:@" "], @"icon":str(c[@"icon"]) ?: @"",
                        @"extensionIcon":str(manifest[@"icon"]) ?: @"",
                        @"preferences":@(array(manifest[@"preferences"]).count || array(c[@"preferences"]).count)}];
                }
            }
            cached = manifests[folder] = @{@"stamp":stamp, @"rows":entries};
        }
        for (NSDictionary *entry in cached[@"rows"]) {
            if ([entry[@"disabled"] boolValue]) {
                NSString *cmd = [entry[@"cid"] substringFromIndex:@"extensions.".length];
                NSArray *enabled = [rfSetting(@"extensions.enable", @"") componentsSeparatedByString:@","];
                BOOL active = NO;
                for (NSString *item in enabled) if ([trim(item) isEqual:cmd]) { active = YES; break; }
                if (!active) continue;
            }
            [rows addObject:entry];
        }
    }
    for (NSString *old in manifests.allKeys) if (![folders containsObject:old]) [manifests removeObjectForKey:old];
    result = rows;
    return result;
}

@interface RFExtensionSession : NSObject {
    NSTask *task;
    NSFileHandle *input;
    dispatch_queue_t writer;
    __weak View *view;
    NSArray *items;
    NSString *title, *lastQuery;
    id page;
    BOOL filter, live, finished, detached, allowFinish;
    NSStatusItem *statusItem;
    NSString *menuKey, *assets;
    NSCache *remoteImages;
    NSMutableSet *pendingIcons;
    NSDictionary *menuFrame;
}
- (void)start:(NSDictionary *)launch title:(NSString *)heading;
- (void)showMenuControl;
@end

static NSMutableDictionary<NSString *, RFExtensionSession *> *menus;

@implementation RFExtensionSession
- (void)send:(NSDictionary *)message {
    NSData *json = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if (!json || !input) return;
    NSMutableData *line = json.mutableCopy; [line appendBytes:"\n" length:1];
    NSFileHandle *file = input;
    dispatch_async(writer, ^{ [file writeData:line error:nil]; });
}
- (void)stop {
    detached = YES;
    view = nil;
    if (!allowFinish && task.running) {
        NSTask *child = task;
        [child terminate];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (child.running) kill(child.processIdentifier, SIGKILL);
        });
    }
}
- (id)image:(id)spec {
    BOOL dark = darkIcons();
    NSString *source = str(iconSource(spec, dark));
    NSString *file = str(dict(spec)[@"fileIcon"]);
    if (file.length) {
        NSImage *im = [NSWorkspace.sharedWorkspace iconForFile:file];
        NSRect r = NSMakeRect(0, 0, 48, 48);
        return (__bridge id)[im CGImageForProposedRect:&r context:nil hints:nil];
    }
    if (!source.length) return nil;
    if ([source hasPrefix:@"https://"] || [source hasPrefix:@"http://"] || [source hasPrefix:@"data:image/"]) {
        id image = [remoteImages objectForKey:source];
        if (image) return image == NSNull.null ? nil : image;
        if (![pendingIcons containsObject:source] && !finished) {
            if (!pendingIcons) pendingIcons = [NSMutableSet set];
            [pendingIcons addObject:source];
            [self send:@{@"op":@"icon", @"url":source}];
        }
        return nil;
    }
    if ([source hasPrefix:@"file://"]) source = [NSURL URLWithString:source].path;
    if (source.isAbsolutePath) return assetIcon(source, dark);
    if (assets && (source.pathExtension.length || [source containsString:@"/"]))
        return assetIcon([assets stringByAppendingPathComponent:source], dark);
    return symbolIcon(source, str(dict(spec)[@"tintColor"]));
}
- (NSImage *)menuImage:(id)spec {
    id image = [self image:spec];
    return image ? [[NSImage alloc] initWithCGImage:(__bridge CGImageRef)image size:NSMakeSize(18,18)] : nil;
}
- (void)receivedIcon:(NSDictionary *)message {
    NSString *url = str(message[@"url"]);
    if (!url || ![pendingIcons containsObject:url]) return;
    [pendingIcons removeObject:url];
    if (detached && !statusItem) return;
    NSString *base64 = str(message[@"data"]);
    NSData *data = base64 ? [[NSData alloc] initWithBase64EncodedString:base64 options:0] : nil;
    CGImageSourceRef src = data ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
    NSString *file = str(message[@"file"]);
    id image = file ? assetIcon(file, NO) : rfIconImage(rfIconPixels(src));
    if (src) CFRelease(src);
    if (!remoteImages) { remoteImages = [NSCache new]; remoteImages.countLimit = 256; }
    [remoteImages setObject:image ?: NSNull.null forKey:url];
    if (statusItem && menuFrame) [self updateMenu:menuFrame];
    uiRedraw();
}
- (NSArray *)rows:(NSString *)query {
    if (live && ![lastQuery isEqual:query]) {
        lastQuery = query; [self send:@{@"op":@"search", @"query":query}];
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (id obj in items) {
        NSDictionary *row = dict(obj);
        NSString *name = str(row[@"title"]) ?: @"", *sub = str(row[@"sub"]);
        if (filter && query.length && !rfMatch(name, [NSString stringWithFormat:@"%@ %@", sub ?: @"", str(row[@"keywords"]) ?: @""], query.lowercaseString.UTF8String)) continue;
        Cmd *c = mkCmd(nil, name, sub, @"◇", ^(BOOL more) {
            if (self->finished) { uiPop(); return; }
            [self send:@{@"op":@"action", @"id":row[@"id"] ?: @"", @"query":query, @"more":@(more)}];
        });
        if (row[@"icon"]) c->visibleIcon = ^{ return [self image:row[@"icon"]]; };
        if ([row[@"busy"] isEqual:@YES]) {
            c->spinning = YES; c->icon = symbolIcon(@"loading", nil); c->run = ^(BOOL more){ uiPop(); };
        }
        c->type = @"Extension"; c->verb = str(row[@"verb"]) ?: @"Select";
        if ([row[@"more"] isEqual:@YES]) {
            c->altVerb = @"Actions";
            void (^activate)(BOOL) = c->run;
            c->keys = @{@"cmd+k":^{ activate(YES); }};
        }
        [rows addObject:c];
    }
    return rows;
}
- (void)display:(NSDictionary *)message {
    if (detached) return;
    items = array(message[@"rows"]);
    live = [message[@"live"] isEqual:@YES]; filter = [message[@"filter"] isEqual:@YES];
    BOOL replace = ![page isEqual:message[@"page"]];
    NSString *heading = str(message[@"title"]);
    if (replace) {
        View *old = view;
        NSString *hint = old ? old->hint : nil;
        if (old) old->closed = nil;
        page = message[@"page"]; lastQuery = str(message[@"initial"]) ?: @"";
        View *next = [View new];
        view = next; next->hint = hint;
        next->initialQuery = str(message[@"initial"]);
        next->rawQuery = YES; next->secure = [message[@"secure"] isEqual:@YES];
        next->placeholder = str(message[@"placeholder"]) ?: @"Search…";
        next->rows = ^NSArray *(NSString *q) { return [self rows:q]; };
        next->back = ^{ if (self->finished || [self->page isEqual:@"starting"]) uiPop(); else [self send:@{@"op":@"back"}]; };
        next->closed = ^{ [self stop]; };
        next->title = heading.length ? heading : title;
        uiPush(next);
    } else { View *current = view; current->title = heading.length ? heading : title; uiRefresh(); }
}
- (void)done:(NSString *)message error:(BOOL)error {
    if (finished) return;
    finished = YES; nextScan = 0; [self removeMenu];
    if (detached) return;
    if (!message.length && !error) { uiPop(); return; }
    [self display:@{@"page":@"done", @"rows":@[@{@"title":message ?: @"Extension stopped", @"verb":@"Back"}]}];
    View *current = view; current->hint = error ? @"Extension failed" : @"Finished"; uiRefresh();
}
- (void)removeMenu {
    if (!statusItem) return;
    [NSStatusBar.systemStatusBar removeStatusItem:statusItem]; statusItem = nil;
    [menus removeObjectForKey:menuKey];
}
- (void)stopMenu:(id)sender {
    [self removeMenu]; allowFinish = NO;
    if (view) uiPop();
    [self stop];
}
- (void)menuAction:(NSMenuItem *)item {
    [self send:@{@"op":@"menu", @"callback":item.representedObject}];
}
- (void)appendItems:(NSArray *)entries toMenu:(NSMenu *)menu {
    for (NSDictionary *entry in entries) {
        NSString *name = str(entry[@"title"]) ?: @"", *kind = str(entry[@"type"]);
        if ([kind isEqual:@"MenuBarExtra.Section"]) {
            if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
            if (name.length) [menu addItemWithTitle:name action:nil keyEquivalent:@""];
            [self appendItems:array(entry[@"children"]) toMenu:menu];
        } else if ([kind isEqual:@"MenuBarExtra.Submenu"]) {
            NSMenuItem *item = [menu addItemWithTitle:name action:nil keyEquivalent:@""];
            item.image = [self menuImage:entry[@"icon"]];
            item.submenu = [[NSMenu alloc] initWithTitle:name];
            [self appendItems:array(entry[@"children"]) toMenu:item.submenu];
        } else if ([kind isEqual:@"MenuBarExtra.Item"]) {
            NSString *cb = str(entry[@"callback"]);
            NSMenuItem *item = [menu addItemWithTitle:name action:cb ? @selector(menuAction:) : NULL keyEquivalent:@""];
            item.target = self; item.representedObject = cb; item.image = [self menuImage:entry[@"icon"]];
        }
    }
}
- (void)showMenuControl {
    detached = NO;
    uiShow();
    View *old = view; if (old) old->closed = nil;
    View *control = [View new]; view = control;
    control->title = title;
    control->rows = ^NSArray *(NSString *q) {
        return @[mkCmd(nil, @"Stop Menu Bar Command", self->title, @"◇", ^(BOOL alt){ [self stopMenu:nil]; })];
    };
    control->closed = ^{ [self stop]; };
    uiPush(control);
}
- (void)updateMenu:(NSDictionary *)m {
    if (!menuKey || (detached && !statusItem)) return;
    BOOL first = !statusItem;
    if (first) {
        statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        if (!menus) menus = [NSMutableDictionary dictionary];
        menus[menuKey] = self; allowFinish = YES;
    }
    menuFrame = m;
    statusItem.button.image = [self menuImage:m[@"icon"]];
    NSString *label = str(m[@"title"]);
    statusItem.button.title = label.length ? label : statusItem.button.image ? @"" : title;
    statusItem.button.imagePosition = statusItem.button.title.length ? NSImageLeft : NSImageOnly;
    statusItem.button.toolTip = str(m[@"tooltip"]);
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [self appendItems:array(m[@"items"]) toMenu:menu];
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *stop = [menu addItemWithTitle:@"Stop Menu Bar Command" action:@selector(stopMenu:) keyEquivalent:@""];
    stop.target = self; statusItem.menu = menu;
    if (first) [self showMenuControl];
}
- (void)request:(NSDictionary *)m {
    NSString *method = str(m[@"method"]), *failure = nil;
    NSDictionary *p = dict(m[@"params"]);
    id value = nil;
    BOOL hide = NO, paste = NO, pop = NO;
    if ([method hasPrefix:@"host.clipboard."]) {
        NSPasteboard *pb = rfPasteboard();
        if ([method isEqual:@"host.clipboard.read"] && [p[@"offset"] integerValue] == 0) {
            NSMutableDictionary *content = [NSMutableDictionary dictionary];
            content[@"text"] = [pb stringForType:NSPasteboardTypeString];
            content[@"html"] = [pb stringForType:NSPasteboardTypeHTML];
            NSString *url = [pb stringForType:NSPasteboardTypeFileURL];
            if (url) content[@"file"] = [NSURL URLWithString:url].path;
            value = content;
        } else if ([method isEqual:@"host.clipboard.clear"]) {
            [pb clearContents];
        } else if ([method isEqual:@"host.clipboard.copy"] || [method isEqual:@"host.clipboard.paste"]) {
            id content = p[@"content"];
            NSString *txt = str(content) ?: str(dict(content)[@"text"]);
            NSString *html = str(dict(content)[@"html"]), *file = str(dict(content)[@"file"]);
            if (txt || html || file.length) {
                [pb clearContents];
                if (txt) [pb setString:txt forType:NSPasteboardTypeString];
                if (html) [pb setString:html forType:NSPasteboardTypeHTML];
                if (file.length) [pb setString:[NSURL fileURLWithPath:file].absoluteString forType:NSPasteboardTypeFileURL];
                if ([dict(p[@"options"])[@"concealed"] isEqual:@YES]) [pb setData:NSData.data forType:@"org.nspasteboard.ConcealedType"];
                paste = [method isEqual:@"host.clipboard.paste"];
            } else failure = @"Unsupported clipboard content.";
        } else failure = @"Unsupported clipboard operation.";
    } else if ([method isEqual:@"host.system.closeMainWindow"]) hide = YES;
    else if ([method isEqual:@"host.system.popToRoot"]) pop = YES;
    else if ([method isEqual:@"host.system.showInFinder"] && str(p[@"path"]).length)
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:p[@"path"]]]];
    else if ([method isEqual:@"host.system.open"] && str(p[@"target"]).length) {
        NSString *target = p[@"target"];
        NSURL *url = [target hasPrefix:@"/"] ? [NSURL fileURLWithPath:target] : [NSURL URLWithString:target];
        if (p[@"application"] && p[@"application"] != NSNull.null) failure = @"Opening in a specified application is unavailable.";
        else if (!url || ![NSWorkspace.sharedWorkspace openURL:url]) failure = @"macOS could not open this target.";
    } else failure = [NSString stringWithFormat:@"%@ is unavailable in Rayfast.", method ?: @"This API"];
    NSMutableDictionary *reply = [@{@"reply":m[@"id"] ?: @0} mutableCopy];
    reply[@"value"] = value; reply[@"error"] = failure;
    [self send:reply];
    if (!detached && (hide || paste || pop)) {
        // Let code after 'await closeMainWindow()' finish in headless commands.
        if (paste) uiHideAndPaste(); else if (pop) uiPop(); else uiHide();
    }
}
- (void)receive:(NSDictionary *)m {
    NSString *event = str(m[@"event"]);
    if ([event isEqual:@"icon"]) [self receivedIcon:m];
    else if ([event isEqual:@"setup"]) {
        NSDictionary *labels = @{@"download":@"Downloading Node.js…", @"verify":@"Verifying the download…",
                                 @"unpack":@"Unpacking Node.js…", @"ready":@"Starting the extension host…"};
        NSString *label = labels[str(m[@"stage"]) ?: @""];
        NSNumber *bytes = [m[@"bytes"] isKindOfClass:NSNumber.class] ? m[@"bytes"] : nil;
        NSString *detail = bytes.longLongValue > 0 ? [NSString stringWithFormat:@"%@ downloaded",
            [NSByteCountFormatter stringFromByteCount:bytes.longLongValue countStyle:NSByteCountFormatterCountStyleFile]] : @"One-time setup";
        if (label) [self display:@{@"page":@"starting", @"rows":@[@{@"title":label, @"sub":detail, @"busy":@YES, @"verb":@"Cancel"}]}];
    }
    else if ([event isEqual:@"request"]) [self request:m];
    else if ([event isEqual:@"menu"]) [self updateMenu:m];
    else if ([event isEqual:@"done"]) [self done:str(m[@"message"]) error:[m[@"error"] isEqual:@YES]];
    else if ([event isEqual:@"running"]) allowFinish = [m[@"headless"] isEqual:@YES];
    else if ([event isEqual:@"view"]) [self display:m];
    else if ([event isEqual:@"close"] && !detached) uiPop();
    else if ([event isEqual:@"status"] && view) { View *current = view; current->hint = str(m[@"message"]); uiRefresh(); }
}
- (void)start:(NSDictionary *)launch title:(NSString *)heading {
    title = heading; menuKey = str(launch[@"cid"]); assets = [str(launch[@"dir"]) stringByAppendingPathComponent:@"assets"];
    uiShow(); [self display:@{@"page":@"starting", @"rows":@[@{@"title":@"Starting extension host…", @"busy":@YES, @"verb":@"Cancel"}]}];
    task = [NSTask new]; task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[resource(@"runtime.sh"), runtimeDir(), @"--progress", resource(@"host.cjs")];
    NSMutableDictionary *env = NSProcessInfo.processInfo.environment.mutableCopy;
    env[@"OPENRAY_SHIM_QUIET"] = @"1"; task.environment = env;
    NSPipe *in = [NSPipe pipe], *out = [NSPipe pipe]; task.standardInput = in; task.standardOutput = out;
    NSError *error;
    if (![task launchAndReturnError:&error]) { [self done:error.localizedDescription error:YES]; return; }
    input = in.fileHandleForWriting; fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1);
    writer = dispatch_queue_create("rayfast.extension.input", DISPATCH_QUEUE_SERIAL);
    uiBusy(1);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Drain stdout before reporting exit, including a final frame from a very short command.
        NSFileHandle *output = out.fileHandleForReading;
        NSMutableData *line = [NSMutableData data];
        while (YES) { @autoreleasepool {
            NSData *chunk = output.availableData;
            if (!chunk.length) break;
            const char *bytes = chunk.bytes, *end = bytes + chunk.length;
            while (bytes < end) {
                const char *lf = memchr(bytes, '\n', end - bytes), *stop = lf ?: end;
                [line appendBytes:bytes length:stop - bytes]; bytes = lf ? lf + 1 : end;
                if (!lf) break;
                id msg = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil]; line.length = 0;
                if ([msg isKindOfClass:NSDictionary.class]) dispatch_async(dispatch_get_main_queue(), ^{ [self receive:msg]; });
            }
        } }
        [self->task waitUntilExit];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self done:@"Extension host stopped. Check the connection on first launch, then try again." error:YES];
            self->input = nil; self->task = nil; uiBusy(-1);
        });
    });
    [self send:launch];
}
@end

static void launch(NSDictionary *entry, BOOL configure) {
    RFExtensionSession *menu = menus[entry[@"cid"]];
    if (menu && !configure) { [menu showMenuControl]; return; }
    NSString *support = [[rfDataDir() stringByAppendingPathComponent:@"extensions"] stringByAppendingPathComponent:entry[@"folder"]];
    BOOL dark = [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    [[RFExtensionSession new] start:@{@"op":@"command", @"cid":entry[@"cid"], @"dir":entry[@"dir"], @"support":support, @"name":entry[@"name"],
        @"configure":@(configure), @"dark":@(dark)} title:entry[@"title"]];
}
static void openStore(void) {
    [[RFExtensionSession new] start:@{@"op":@"store", @"root":extDir()} title:@"Raycast Extension Store"];
}
static void search(NSString *q, const char *lq, NSMutableArray *out) {
    int score = rfMatch(@"Raycast Extension Store", @"discover plugins plugin store discover extensions browse extensions install plugins extensions", lq);
    if (score) {
        Cmd *c = mkCmd(@"extensions.store", @"Raycast Extension Store", @"Search and install extensions", @"◇", ^(BOOL alt){ openStore(); });
        c->visibleIcon = ^{ return symbolIcon(@"extension-store", nil); };
        c->score = score; [out addObject:c];
    }
    for (NSDictionary *e in catalog()) {
        score = rfMatch(e[@"title"], e[@"keywords"], lq);
        if (!score) continue;
        Cmd *c = mkCmd(e[@"cid"], e[@"title"], e[@"package"], @"◇", ^(BOOL alt){ launch(e, alt); });
        c->visibleIcon = ^{
            NSString *dir = [e[@"dir"] stringByAppendingPathComponent:@"assets"];
            BOOL dark = darkIcons();
            id image = [e[@"icon"] length] ? assetIcon([dir stringByAppendingPathComponent:e[@"icon"]], dark) : nil;
            if (!image && [e[@"extensionIcon"] length]) image = assetIcon([dir stringByAppendingPathComponent:e[@"extensionIcon"]], dark);
            return image;
        };
        c->type = @"Extension"; c->score = score;
        if ([e[@"preferences"] boolValue]) c->altVerb = @"Preferences";
        [out addObject:c];
    }
}
static BOOL run(NSString *cid) {
    if ([cid isEqual:@"extensions.store"]) { openStore(); return YES; }
    for (NSDictionary *e in catalog()) if ([e[@"cid"] isEqual:cid]) { launch(e, NO); return YES; }
    return NO;
}
static int cli(int argc, const char **argv) {
    if (argc == 1 && !strcmp(argv[0], "list")) {
        for (NSDictionary *e in catalog()) printf("%s\t%s\n", [e[@"cid"] UTF8String], [e[@"title"] UTF8String]);
        return 0;
    }
    if (argc == 2 && !strcmp(argv[0], "install")) {
        setenv("OPENRAY_SHIM_QUIET", "1", 1);
        execl("/bin/sh", "sh", resource(@"runtime.sh").fileSystemRepresentation, runtimeDir().fileSystemRepresentation, resource(@"host.cjs").fileSystemRepresentation,
            "install", argv[1], extDir().fileSystemRepresentation, NULL);
        perror("rayfast extension host"); return 1;
    }
    fprintf(stderr, "usage: rayfast --run extensions list | install <owner/name or Store URL>\n"); return 2;
}
static const RFModule module = {"extensions", NULL, search, run, cli};
RF_MODULE(module)
