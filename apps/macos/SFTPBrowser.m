#import "InterfaceFont.h"
#import "CapsuleField.h"
#import "SFTPBrowser.h"
#import "Language.h"
#import "XSTWindow.h"
#import "xst_core.h"

typedef NS_ENUM(uint8_t, SFTPKind) { SFTPOther, SFTPFile, SFTPDirectory, SFTPLink };
@interface RemoteItem : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) SFTPKind kind;
@property(nonatomic) uint64_t size;
@end
@implementation RemoteItem
@end

static BOOL ValidItemName(NSString *name) {
    return name.length && ![name isEqual:@"."] && ![name isEqual:@".."] &&
           ![name containsString:@"/"] && ![name containsString:@"\0"];
}
static void CollectItem(void *context, const char *name, uint8_t kind, uint64_t size) {
    NSString *filename = [NSString stringWithUTF8String:name];
    if (!ValidItemName(filename)) return;
    RemoteItem *item = [RemoteItem new];
    item.name = filename;
    item.kind = kind;
    item.size = size;
    [(__bridge NSMutableArray *)context addObject:item];
}
static NSString *TakeError(char *error) {
    if (!error) return nil;
    NSString *text = [NSString stringWithUTF8String:error] ?: @"SFTP error";
    xst_sftp_free_string(error);
    return text;
}
typedef char *(^SFTPAction)(XSftp *);

@interface SFTPBrowser () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSFilePromiseProviderDelegate>
@end
@implementation SFTPBrowser {
    NSString *_host, *_identityFile, *_controlPath, *_directory;
    NSUInteger _port, _generation;
    dispatch_queue_t _worker;
    XSftp *_session; // Accessed only on _worker until deallocation.
    XSftpCancel *_cancel;
    BOOL _busy;
    NSArray<RemoteItem *> *_items;
    NSTableView *_table;
    NSTextField *_path, *_status;
    NSProgressIndicator *_progress;
    NSString *_dragSource, *_transferLabel;
    NSTimeInterval _lastReport; // Worker queue only.
    NSUInteger _transferGeneration;
    NSButton *_up, *_reload, *_upload, *_download, *_rename, *_remove;
}

- (instancetype)initWithHost:(NSString *)host port:(NSUInteger)port
                identityFile:(NSString *)identityFile controlPath:(NSString *)controlPath {
    NSWindow *window = [[XSTWindow alloc] initWithContentRect:NSMakeRect(0, 0, 680, 440)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    _host = [host copy];
    _port = port;
    _identityFile = [identityFile copy];
    _controlPath = [controlPath copy];
    _worker = dispatch_queue_create("xst.sftp", DISPATCH_QUEUE_SERIAL);
    NSString *address = port ? [NSString stringWithFormat:@"%@ · %lu", host, (unsigned long)port] : host;
    window.title = [NSString stringWithFormat:@"%@ · %@", XText(@"远程文件", @"Remote Files"), address];
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(540, 260);
    window.delegate = self;
    [window center];
    [self buildContent];
    return self;
}
- (void)showWindow:(id)sender {
    BOOL opening = !self.window.visible;
    if (!_cancel) _cancel = xst_sftp_cancel_new();
    [super showWindow:sender];
    if (opening) [self reload:nil];
}
- (void)windowWillClose:(NSNotification *)note {
    _generation++;
    _busy = NO;
    XSftpCancel *token = _cancel;
    _cancel = NULL;
    xst_sftp_cancel(token);
    dispatch_async(_worker, ^{
        if (self->_session) xst_sftp_close(self->_session);
        self->_session = NULL;
        xst_sftp_cancel_free(token);
    });
}
- (void)dealloc {
    XSftp *session = _session;
    xst_sftp_cancel(_cancel);
    xst_sftp_cancel_free(_cancel);
    if (session) dispatch_async(_worker, ^{ xst_sftp_close(session); });
}
- (NSButton *)button:(NSString *)label symbol:(NSString *)symbol text:(BOOL)text action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:text ? label : @"" target:self action:action];
    button.bezelStyle = NSBezelStyleAccessoryBarAction;
    button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
    button.imagePosition = text ? NSImageLeading : NSImageOnly;
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    [button.heightAnchor constraintEqualToConstant:28].active = YES;
    if (!text) [button.widthAnchor constraintEqualToConstant:28].active = YES;
    [button setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    return button;
}
- (void)buildContent {
    _up = [self button:XText(@"上一级目录", @"Parent Directory") symbol:@"arrow.up" text:NO action:@selector(parent:)];
    _reload = [self button:XText(@"刷新", @"Refresh") symbol:@"arrow.clockwise" text:NO action:@selector(reload:)];
    _upload = [self button:XText(@"上传", @"Upload") symbol:@"square.and.arrow.up" text:YES action:@selector(upload:)];
    _download = [self button:XText(@"下载", @"Download") symbol:@"square.and.arrow.down" text:YES action:@selector(download:)];
    _rename = [self button:XText(@"重命名", @"Rename") symbol:@"pencil" text:NO action:@selector(rename:)];
    _remove = [self button:XText(@"删除", @"Delete") symbol:@"trash" text:NO action:@selector(remove:)];
    _path = [NSTextField labelWithString:@""];
    _path.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    _path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _path.selectable = YES;
    [_path setAccessibilityLabel:XText(@"远程目录", @"Remote directory")];
    [_path setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_path setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *bar = [NSStackView stackViewWithViews:@[_up, _path, _reload, _upload, _download, _rename, _remove]];
    bar.spacing = 6;
    _table = [NSTableView new];
    _table.delegate = self;
    _table.dataSource = self;
    [_table registerForDraggedTypes:[NSFilePromiseReceiver.readableDraggedTypes arrayByAddingObject:NSPasteboardTypeFileURL]];
    [_table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
    [_table setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    _table.target = self;
    _table.doubleAction = @selector(openItem:);
    _table.rowHeight = 26;
    _table.style = NSTableViewStyleFullWidth;
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    [_table setAccessibilityLabel:XText(@"远程文件列表", @"Remote files")];
    NSTableColumn *name = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    name.title = XText(@"名称", @"Name");
    name.minWidth = 100;
    [_table addTableColumn:name];
    NSTableColumn *size = [[NSTableColumn alloc] initWithIdentifier:@"size"];
    size.title = XText(@"大小", @"Size");
    size.width = 100;
    size.minWidth = 72;
    [_table addTableColumn:size];
    NSScrollView *scroller = [NSScrollView new];
    scroller.hasVerticalScroller = YES;
    scroller.documentView = _table;
    _status = [NSTextField wrappingLabelWithString:@""];
    _status.font = XInterfaceFont(12, NSFontWeightRegular);
    _status.selectable = YES;
    _status.maximumNumberOfLines = 3;
    _progress = [NSProgressIndicator new];
    _progress.style = NSProgressIndicatorStyleBar;
    [_progress.widthAnchor constraintEqualToConstant:104].active = YES;
    _progress.hidden = YES;
    _progress.controlSize = NSControlSizeSmall;
    _progress.displayedWhenStopped = YES;
    NSStackView *footer = [NSStackView stackViewWithViews:@[_progress, _status]];
    footer.spacing = 6;
    NSView *root = self.window.contentView;
    for (NSView *part in @[bar, scroller, footer]) {
        part.translatesAutoresizingMaskIntoConstraints = NO;
        [root addSubview:part];
    }
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:root.topAnchor constant:9],
        [bar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:10],
        [bar.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-10],
        [scroller.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:8],
        [scroller.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [scroller.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [scroller.bottomAnchor constraintEqualToAnchor:footer.topAnchor constant:-8],
        [footer.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:12],
        [footer.trailingAnchor constraintLessThanOrEqualToAnchor:root.trailingAnchor constant:-12],
        [footer.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-8],
        [footer.heightAnchor constraintGreaterThanOrEqualToConstant:16]
    ]];
    [self updateButtons];
}

- (RemoteItem *)selection {
    NSInteger row = _table.selectedRow;
    return row >= 0 && row < (NSInteger)_items.count ? _items[row] : nil;
}
- (void)updateButtons {
    RemoteItem *item = self.selection;
    _reload.enabled = !_busy;
    _up.enabled = !_busy && _directory.length && ![_directory isEqual:@"/"];
    _upload.enabled = !_busy && _directory.length;
    _download.enabled = !_busy && item && (item.kind == SFTPFile || item.kind == SFTPDirectory);
    _rename.enabled = _remove.enabled = !_busy && item;
}
- (void)message:(NSString *)message error:(BOOL)error {
    _status.stringValue = message ?: @"";
    _status.toolTip = _status.stringValue;
    _status.textColor = error ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return _items.count; }
- (void)tableViewSelectionDidChange:(NSNotification *)notification { [self updateButtons]; }
- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    RemoteItem *item = _items[row];
    BOOL name = [column.identifier isEqual:@"name"];
    NSTableCellView *cell = [tableView makeViewWithIdentifier:column.identifier owner:self];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = column.identifier;
        NSTextField *label = [NSTextField labelWithString:@""];
        label.lineBreakMode = NSLineBreakByTruncatingMiddle;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:label];
        cell.textField = label;
        NSLayoutXAxisAnchor *leading = cell.leadingAnchor;
        if (name) {
            NSImageView *icon = [NSImageView new];
            icon.translatesAutoresizingMaskIntoConstraints = NO;
            [cell addSubview:icon];
            cell.imageView = icon;
            [NSLayoutConstraint activateConstraints:@[
                [icon.leadingAnchor constraintEqualToAnchor:leading constant:4],
                [icon.widthAnchor constraintEqualToConstant:16], [icon.heightAnchor constraintEqualToConstant:16],
                [icon.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
            ]];
            leading = icon.trailingAnchor;
        }
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:leading constant:6],
            [label.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-4],
            [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
        ]];
    }
    if (name) {
        NSString *symbol = item.kind == SFTPDirectory ? @"folder" : item.kind == SFTPLink ? @"link" : @"doc";
        cell.imageView.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
        cell.textField.stringValue = item.name;
        cell.toolTip = item.name;
    } else {
        cell.textField.stringValue = item.kind == SFTPFile
            ? [NSByteCountFormatter stringFromByteCount:(int64_t)MIN(item.size, (uint64_t)INT64_MAX)
                                             countStyle:NSByteCountFormatterCountStyleFile] : @"—";
    }
    return cell;
}

- (void)reportPath:(const uint8_t *)path length:(size_t)length done:(uint64_t)done total:(uint64_t)total {
    NSUInteger generation = _transferGeneration;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - self->_lastReport < 0.064) return;
    self->_lastReport = now;
    NSString *source = [[NSString alloc] initWithBytes:path length:length encoding:NSUTF8StringEncoding];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_busy || generation != self->_generation) return;
        BOOL known = total != UINT64_MAX && total > 0;
        double percent = known ? 100.0 * done / total : 0;
        self->_progress.indeterminate = !known;
        if (known) self->_progress.doubleValue = percent;
        else [self->_progress startAnimation:nil];
        NSString *amount = known ? [NSString stringWithFormat:@" %d%%", (int)percent] : @"";
        [self message:[NSString stringWithFormat:@"%@%@ · %@", self->_transferLabel, amount,
                           source.lastPathComponent] error:NO];
        self->_status.toolTip = source;
    });
}
static void ReportTransfer(void *context, const uint8_t *path, size_t length, uint64_t done, uint64_t total) {
    [(__bridge SFTPBrowser *)context reportPath:path length:length done:done total:total];
}
- (void)beginProgress:(NSString *)label {
    _transferLabel = label;
    [self message:label error:NO];
    _progress.indeterminate = YES;
    _progress.hidden = NO;
    [_progress startAnimation:nil];
}
- (void)endProgress {
    [_progress stopAnimation:nil];
    _progress.hidden = YES;
}
// Only the serial worker touches the SFTP handle. Apply a listing to the table only when it is complete.
- (void)runAt:(NSString *)directory progress:(NSString *)progress success:(NSString *)success
       reload:(BOOL)reload action:(SFTPAction)action {
    if (_busy) return;
    _busy = YES;
    [self updateButtons];
    [self beginProgress:progress];
    NSUInteger generation = _generation;
    XSftpCancel *token = _cancel;
    NSString *portError = XText(@"SSH 端口无效", @"Invalid SSH port");
    NSString *connectError = XText(@"无法连接 SFTP", @"Could not connect to SFTP");
    NSString *pathError = XText(@"远程目录路径无效", @"Invalid remote directory");
    dispatch_async(_worker, ^{
        NSString *problem = nil, *listProblem = nil;
        NSString *target = directory;
        if (!self->_session) {
            if (self->_port > UINT16_MAX) problem = portError;
            else {
                char *error = NULL;
                self->_session = xst_sftp_open_cancellable(self->_host.UTF8String, (uint16_t)self->_port,
                    self->_identityFile.length ? self->_identityFile.fileSystemRepresentation : NULL,
                    self->_controlPath.length ? self->_controlPath.fileSystemRepresentation : NULL, token, &error);
                if (self->_session) xst_sftp_set_progress(self->_session, ReportTransfer, (__bridge void *)self);
                problem = TakeError(error);
                if (!self->_session && !problem) problem = connectError;
            }
        }
        if (!problem && !target) {
            char *resolved = NULL;
            problem = TakeError(xst_sftp_realpath(self->_session, ".", &resolved));
            target = resolved ? [NSString stringWithUTF8String:resolved] : nil;
            xst_sftp_free_string(resolved);
            if (!problem && ![target hasPrefix:@"/"]) problem = pathError;
        }
        self->_transferGeneration = generation;
        self->_lastReport = 0;
        BOOL ran = !problem && action != nil;
        if (ran) problem = TakeError(action(self->_session));
        NSMutableArray<RemoteItem *> *items = nil;
        if (self->_session && target && reload) {
            items = [NSMutableArray array];
            listProblem = TakeError(xst_sftp_list(self->_session, target.UTF8String, (__bridge void *)items, CollectItem));
            if (listProblem) items = nil;
            [items sortUsingComparator:^NSComparisonResult(RemoteItem *a, RemoteItem *b) {
                if ((a.kind == SFTPDirectory) != (b.kind == SFTPDirectory))
                    return a.kind == SFTPDirectory ? NSOrderedAscending : NSOrderedDescending;
                return [a.name localizedStandardCompare:b.name];
            }];
        }
        if (self->_session && (listProblem || !target || (problem && !reload))) {
            xst_sftp_close(self->_session);
            self->_session = NULL;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_generation) return;
            if (items) {
                NSString *selected = [target isEqual:self->_directory] ? self.selection.name : nil;
                self->_directory = target;
                self->_path.stringValue = target;
                self->_path.toolTip = target;
                self->_items = items;
                [self->_table reloadData];
                [self->_table deselectAll:nil];
                NSUInteger i = 0;
                for (RemoteItem *item in items) {
                    if ([item.name isEqual:selected]) {
                        [self->_table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
                        break;
                    }
                    i++;
                }
            }
            NSString *status = problem ?: (ran ? success : nil);
            if (listProblem) {
                status = status ? [NSString stringWithFormat:XText(@"%@\n刷新目录失败：%@", @"%@\nCould not refresh directory: %@"), status, listProblem] : listProblem;
            }
            if (!status) status = [NSString stringWithFormat:XText(@"%lu 项", @"%lu items"), (unsigned long)items.count];
            [self message:status error:problem != nil || listProblem != nil];
            self->_busy = NO;
            [self endProgress];
            [self updateButtons];
        });
    });
}
- (void)browse:(NSString *)directory {
    [self runAt:directory progress:XText(@"正在读取目录…", @"Loading directory…") success:nil reload:YES action:nil];
}
- (void)reload:(id)sender { [self browse:_directory]; }
- (void)parent:(id)sender {
    if (_up.enabled) [self browse:_directory.stringByDeletingLastPathComponent];
}
- (void)openItem:(id)sender {
    NSInteger row = _table.clickedRow;
    if (_busy || row < 0 || row >= (NSInteger)_items.count) return;
    RemoteItem *item = _items[row];
    if (item.kind == SFTPDirectory) [self browse:[_directory stringByAppendingPathComponent:item.name]];
}
- (void)upload:(id)sender {
    if (!_upload.enabled) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = YES;
    panel.prompt = XText(@"上传", @"Upload");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK) return;
        [self uploadURLs:panel.URLs toDirectory:self->_directory];
    }];
}
- (BOOL)uploadURLs:(NSArray<NSURL *> *)urls toDirectory:(NSString *)directory {
    if (_busy || !directory.length || !urls.count) return NO;
    for (NSURL *url in urls) {
        if (!url.isFileURL || !ValidItemName(url.lastPathComponent)) return NO;
    }
    [self runAt:_directory progress:XText(@"正在上传…", @"Uploading…") success:XText(@"上传完成", @"Upload complete")
         reload:YES action:^char *(XSftp *s) {
        for (NSURL *local in urls) {
            NSString *remote = [directory stringByAppendingPathComponent:local.lastPathComponent];
            char *error = xst_sftp_upload(s, local.fileSystemRepresentation, remote.UTF8String);
            if (error) return error;
        }
        return NULL;
    }];
    return YES;
}
- (void)tableView:(NSTableView *)table draggingSession:(NSDraggingSession *)session
  willBeginAtPoint:(NSPoint)point forRowIndexes:(NSIndexSet *)rows {
    _dragSource = rows.count == 1 && rows.firstIndex < _items.count ?
        [_directory stringByAppendingPathComponent:_items[rows.firstIndex].name] : nil;
}
- (void)tableView:(NSTableView *)table draggingSession:(NSDraggingSession *)session
     endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation {
    _dragSource = nil;
}
- (BOOL)canMoveToRow:(NSInteger)row operation:(NSTableViewDropOperation)operation {
    return !_busy && _dragSource && [_directory isEqual:_dragSource.stringByDeletingLastPathComponent] &&
        operation == NSTableViewDropOn && row >= 0 && row < (NSInteger)_items.count &&
        _items[row].kind == SFTPDirectory && ![_items[row].name isEqual:_dragSource.lastPathComponent];
}
- (NSDragOperation)tableView:(NSTableView *)table validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
    if (info.draggingSource == table)
        return [self canMoveToRow:row operation:operation] ? NSDragOperationMove : NSDragOperationNone;
    if (_busy || !_directory.length ||
        ![info.draggingPasteboard canReadObjectForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}])
        return NSDragOperationNone;
    if (operation != NSTableViewDropOn || row < 0 || row >= (NSInteger)_items.count || _items[row].kind != SFTPDirectory)
        [table setDropRow:-1 dropOperation:NSTableViewDropOn];
    return NSDragOperationCopy;
}
- (BOOL)tableView:(NSTableView *)table acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)operation {
    NSString *target = _directory;
    if (operation == NSTableViewDropOn && row >= 0 && row < (NSInteger)_items.count && _items[row].kind == SFTPDirectory)
        target = [target stringByAppendingPathComponent:_items[row].name];
    if (info.draggingSource == table) {
        if (![self canMoveToRow:row operation:operation]) return NO;
        NSString *from = _dragSource;
        NSString *to = [target stringByAppendingPathComponent:from.lastPathComponent];
        [self runAt:_directory progress:XText(@"正在移动…", @"Moving…")
             success:XText(@"已移动", @"Moved") reload:YES action:^char *(XSftp *s) {
            return xst_sftp_rename(s, from.UTF8String, to.UTF8String);
        }];
        return YES;
    }
    return [self uploadURLs:[info.draggingPasteboard readObjectsForClasses:@[NSURL.class]
                           options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}] toDirectory:target];
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    RemoteItem *item = _items[row];
    if (_busy || !_directory.length || (item.kind != SFTPFile && item.kind != SFTPDirectory)) return nil;
    NSFilePromiseProvider *promise = [[NSFilePromiseProvider alloc] initWithFileType:
        item.kind == SFTPDirectory ? @"public.folder" : @"public.data" delegate:self];
    promise.userInfo = @[[_directory stringByAppendingPathComponent:item.name], @(_generation), self];
    return promise;
}
- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)promise fileNameForType:(NSString *)type {
    return [promise.userInfo[0] lastPathComponent];
}
- (void)filePromiseProvider:(NSFilePromiseProvider *)promise writePromiseToURL:(NSURL *)url
          completionHandler:(void (^)(NSError *))finish {
    NSString *source = promise.userInfo[0];
    NSUInteger generation = [promise.userInfo[1] unsignedIntegerValue];
    if (_busy || generation != _generation || !url.isFileURL) {
        finish([NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);
        return;
    }
    _busy = YES;
    [self updateButtons];
    [self beginProgress:XText(@"正在下载…", @"Downloading…")];
    dispatch_async(_worker, ^{
        self->_transferGeneration = generation;
        self->_lastReport = 0;
        NSString *error = TakeError(xst_sftp_download(self->_session, source.UTF8String, url.fileSystemRepresentation));
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation == self->_generation) {
                self->_busy = NO;
                [self endProgress];
                [self updateButtons];
                [self message:error ?: [NSString stringWithFormat:XText(@"已下载至 %@", @"Downloaded to %@"),url.path] error:error != nil];
            }
            finish(error ? [NSError errorWithDomain:@"xst.sftp" code:1 userInfo:@{NSLocalizedDescriptionKey:error}] : nil);
        });
    });
}
- (void)download:(id)sender {
    if (!_download.enabled) return;
    RemoteItem *item = self.selection;
    NSString *remote = [_directory stringByAppendingPathComponent:item.name];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.canCreateDirectories = YES;
    panel.prompt = XText(@"下载到此目录", @"Download Here");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK) return;
        NSURL *local = [panel.URL URLByAppendingPathComponent:item.name];
        [self runAt:self->_directory progress:XText(@"正在下载…", @"Downloading…")
             success:[NSString stringWithFormat:XText(@"已下载至 %@", @"Downloaded to %@"), local.path]
              reload:NO action:^char *(XSftp *s) {
            return xst_sftp_download(s, remote.UTF8String, local.fileSystemRepresentation);
        }];
    }];
}
- (void)rename:(id)sender {
    if (!_rename.enabled) return;
    RemoteItem *item = self.selection;
    NSAlert *alert = [NSAlert new];
    alert.messageText = XText(@"重命名远程项目", @"Rename remote item");
    NSTextField *field = [XSTCapsuleField fieldWithText:item.name];
    field.frame = NSMakeRect(0, 0, 300, 24);
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [alert addButtonWithTitle:XText(@"重命名", @"Rename")];
    [alert addButtonWithTitle:XText(@"取消", @"Cancel")];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn || [field.stringValue isEqual:item.name]) return;
        if (!ValidItemName(field.stringValue)) {
            [self message:XText(@"请输入有效的单个文件名。", @"Enter a valid single filename.") error:YES];
            return;
        }
        NSString *from = [self->_directory stringByAppendingPathComponent:item.name];
        NSString *to = [self->_directory stringByAppendingPathComponent:field.stringValue];
        [self runAt:self->_directory progress:XText(@"正在重命名…", @"Renaming…")
             success:XText(@"已重命名", @"Renamed") reload:YES action:^char *(XSftp *s) {
            return xst_sftp_rename(s, from.UTF8String, to.UTF8String);
        }];
    }];
    [field selectText:nil];
}
- (void)remove:(id)sender {
    if (!_remove.enabled) return;
    RemoteItem *item = self.selection;
    NSString *remote = [_directory stringByAppendingPathComponent:item.name];
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:XText(@"删除“%@”？", @"Delete “%@”?"), item.name];
    alert.informativeText = item.kind == SFTPDirectory
        ? XText(@"此目录及其中所有文件将从远程服务器删除。", @"This directory and all of its contents will be deleted from the remote server.")
        : XText(@"此项目将从远程服务器删除。", @"This item will be deleted from the remote server.");
    [alert addButtonWithTitle:XText(@"取消", @"Cancel")];
    [alert addButtonWithTitle:XText(@"删除", @"Delete")].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        [self runAt:self->_directory progress:XText(@"正在删除…", @"Deleting…")
             success:XText(@"已删除", @"Deleted") reload:YES action:^char *(XSftp *s) {
            return xst_sftp_remove(s, remote.UTF8String);
        }];
    }];
}
@end
