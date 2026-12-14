#import "InterfaceFont.h"
#import <QuartzCore/QuartzCore.h>
#import "Language.h"
#import "Terminal.h"
#import "../common/pane_drop.h"
#import "xst_core.h"
#import <CoreText/CoreText.h>

static const CGFloat Pad = 12;
static void Text(CGContextRef c, NSString *s, NSFont *font, NSColor *color, CGPoint pt, CGRect cell,
                 NSCache<NSString *, id> *cache) {
    if (!s.length) return;
    __attribute__((objc_precise_lifetime)) id cached = [cache objectForKey:s];
    if (!cached) {
        NSDictionary *attrs = @{(__bridge id)kCTFontAttributeName : font,
                                (__bridge id)kCTForegroundColorFromContextAttributeName : @YES};
        NSAttributedString *a = [[NSAttributedString alloc] initWithString:s attributes:attrs];
        cached = CFBridgingRelease(CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)a));
        [cache setObject:cached forKey:s];
    }
    CTLineRef line = (__bridge CTLineRef)cached;
    // Nerd Font icons can have ink wider than their single terminal column.
    // Powerline separators intentionally bleed to the edge of their cell.
    unichar ch = [s characterAtIndex:0];
    BOOL icon = ch >= 0xe000 && ch <= 0xf8ff && !(ch >= 0xe0b0 && ch <= 0xe0d7);
    CGContextSaveGState(c);
    if (icon && !CGRectIsEmpty(cell)) {
        CGRect ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
        CGRect room = CGRectInset(cell, .5, .5);
        if (!CGRectIsEmpty(ink) && !CGRectIsEmpty(room) &&
            !CGRectContainsRect(room, CGRectOffset(ink, pt.x, pt.y))) {
            CGFloat factor = MIN(1, MIN(room.size.width / ink.size.width, room.size.height / ink.size.height));
            CGFloat x = CGRectGetMidX(room) - factor * CGRectGetMidX(ink);
            CGFloat y = MAX(CGRectGetMinY(room) - factor * CGRectGetMinY(ink),
                            MIN(pt.y, CGRectGetMaxY(room) - factor * CGRectGetMaxY(ink)));
            CGContextTranslateCTM(c, x, y);
            CGContextScaleCTM(c, factor, factor);
            pt = CGPointZero;
        }
    }
    CGContextSetFillColorWithColor(c, color.CGColor);
    CGContextSetTextPosition(c, pt.x, pt.y);
    CTLineDraw(line, c);
    CGContextRestoreGState(c);
}
typedef struct {
    CGContextRef c;
    __unsafe_unretained NSFont *font;
    __unsafe_unretained NSColor *ink;
    CGPoint point;
    CGRect cell;
} CursorPaint;
static void CursorGlyph(void *ctx, uint32_t x, const uint8_t *bytes, size_t length, uint8_t width,
                        XStyle style) {
    CursorPaint *p = ctx;
    Text(p->c, [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding], p->font,
         p->ink, p->point, p->cell, nil);
}
static void XDrawCursorGlyph(Grid *grid, uint32_t x, uint32_t y, CGContextRef c, NSFont *font,
                             NSColor *cursor, CGFloat left, CGFloat base, CGRect rect, CGRect cell) {
    CGFloat l = .2126 * cursor.redComponent + .7152 * cursor.greenComponent + .0722 * cursor.blueComponent;
    CursorPaint paint = {c, font, l > .5 ? NSColor.blackColor : NSColor.whiteColor, CGPointMake(left, base), cell};
    CGContextSaveGState(c);
    CGContextClipToRect(c, rect);
    xst_cell(grid, x, y, &paint, CursorGlyph);
    CGContextRestoreGState(c);
}
// A shell session can outlive its visible text layers by hours.
@interface Terminal (Rendering)
- (void)paintTerminal;
- (void)scrollWheelDidEndTracking;
- (void)drawCursorGlyph:(CGContextRef)c;
- (void)drawMarkedTextInContext:(CGContextRef)c;
@end
@interface TerminalSurface : NSView
@property(nonatomic, weak) Terminal *terminal;
@end
@implementation TerminalSurface
- (BOOL)isOpaque { return NO; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    [self.terminal paintTerminal];
}
- (NSView *)hitTest:(NSPoint)point {
    return nil;
}
- (BOOL)acceptsFirstResponder {
    return NO;
}
@end

// Keep inline composition independent of terminal texture updates.
@interface MarkedTextView : NSView
@property(nonatomic, weak) Terminal *terminal;
@end
@implementation MarkedTextView
- (BOOL)isOpaque { return NO; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty {
    [self.terminal drawMarkedTextInContext:NSGraphicsContext.currentContext.CGContext];
}
@end

// Only the cell-sized block needs text; bars and underlines are solid compositor layers.
@interface TerminalCaret : CALayer
@property(nonatomic, weak) Terminal *terminal;
@end
@implementation TerminalCaret
- (void)drawInContext:(CGContextRef)c { [self.terminal drawCursorGlyph:c]; }
@end

@interface HistoryScroller : NSControl
@property(nonatomic) BOOL trackingKnob;
@property(nonatomic) CGFloat knobProportion;
@property(nonatomic, strong) NSColor *ink;
- (NSRect)knobRect;
@end
@implementation HistoryScroller {
    CGFloat _grab;
    double _position;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (double)doubleValue { return _position; }
- (void)setDoubleValue:(double)value {
    _position = MAX(0, MIN(1, value));
    self.needsDisplay = YES;
}
- (NSRect)knobRect {
    CGFloat height = NSHeight(self.bounds);
    CGFloat thumb = MIN(height, MAX(28, round(height * self.knobProportion)));
    return NSMakeRect(floor((NSWidth(self.bounds) - 7) / 2), round((height - thumb) * _position), 7, thumb);
}
- (void)drawRect:(NSRect)dirty {
    NSRect knob = self.knobRect;
    NSRect rail = NSMakeRect(NSMinX(knob), 0, NSWidth(knob), NSHeight(self.bounds));
    [[self.ink colorWithAlphaComponent:.12] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rail xRadius:3.5 yRadius:3.5] fill];
    [[self.ink colorWithAlphaComponent:.76] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:knob xRadius:3.5 yRadius:3.5] fill];
}
- (void)mouseDown:(NSEvent *)event {
    self.trackingKnob = YES;
    [self.layer removeAnimationForKey:@"fade"];
    NSRect knob = self.knobRect;
    CGFloat y = [self convertPoint:event.locationInWindow fromView:nil].y;
    _grab = y >= NSMinY(knob) && y <= NSMaxY(knob) ? y - NSMinY(knob) : NSHeight(knob)/2;
    [self mouseDragged:event];
}
- (void)mouseDragged:(NSEvent *)event {
    CGFloat travel = NSHeight(self.bounds) - NSHeight(self.knobRect);
    if (travel <= 0) return;
    self.doubleValue = ([self convertPoint:event.locationInWindow fromView:nil].y - _grab) / travel;
    [self sendAction:self.action to:self.target];
}
- (void)mouseUp:(NSEvent *)event {
    self.trackingKnob = NO;
    [(Terminal *)self.superview scrollWheelDidEndTracking];
}
- (void)scrollWheel:(NSEvent *)event { [self.superview scrollWheel:event]; }
@end

enum { ASCIIRunCapacity = 128 };
typedef struct {
    CGGlyph glyphs[ASCIIRunCapacity];
    CGPoint positions[ASCIIRunCapacity];
    NSUInteger count;
    uint32_t first, foreground;
    BOOL bold;
} ASCIIRun;

@implementation Terminal {
    Config *_config;
    Session *_session;
    Grid *_grid;
    NSFont *_font, *_bold, *_symbols;
    NSCache<NSString *, id> *_glyphLines[2];
    BOOL _searchedSymbols;
    NSDictionary *_appliedFont, *_appliedTheme, *_appliedCursor;
    NSArray<NSColor *> *_palette;
    CGGlyph _ascii[2][95];
    CGFloat _asciiRight[2][95];
    ASCIIRun *_run; // Points to the current frame's stack storage only while visiting rows.
    NSColor *_fg, *_bg, *_cursor;
    CGFloat _cw, _ch, _baseline, _advance, _barMid;
    CGFloat _scrollRemainder;
    HistoryScroller *_scroller;
    uint32_t _firstSlot;
    BOOL _paintedSelection;
    BOOL _hasFocus, _force, _suspended, _liveResize;
    NSMutableArray<CALayer *> *_rowLayers;
    TerminalSurface *_renderer;
    TerminalCaret *_caret;
    MarkedTextView *_markedView;
    NSRect _inputAnchorOnScreen;
    uint64_t _anchor, _head, _paintOrigin;
    NSTimer *_selectionTimer;
    BOOL _selecting;
    enum { GripIdle, GripPressed, GripDragging } _gripState;
    CAShapeLayer *_paneGrip;
    CATextLayer *_paneCaption;
    NSPoint _gripOrigin, _dragPoint;
    int _paintingRow;
    dispatch_source_t _blink;
    pid_t _sshPID;
    NSString *_sshHost;
    NSString *_marked;
    NSRange _selection;
    CGContextRef _rowContext;
}
- (instancetype)initWithConfig:(Config *)cfg session:(Session *)session {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 800, 480)]))
        return nil;
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingActiveInKeyWindow |
        NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited | NSTrackingCursorUpdate | NSTrackingMouseMoved owner:self userInfo:nil]];
    _config = cfg;
    _session = session;
    _cols = 80;
    _rows = 24;
    _grid = xst_new(_cols, _rows);
    _marked = @"";
    [self applyConfig];
    return self;
}
- (void)attachRenderer {
    if (_renderer || !self.window || self.window.miniaturized || NSApp.hidden)
        return;
    _renderer = [[TerminalSurface alloc] initWithFrame:self.bounds];
    _renderer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _renderer.terminal = self;
    _renderer.wantsLayer = YES;
    _renderer.layer.masksToBounds = YES;
    _renderer.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    _rowLayers = [NSMutableArray array];
    [self addSubview:_renderer];
    _force = YES;
    [_renderer setNeedsDisplay:YES];
}
- (void)detachRenderer {
    _paneGrip = nil;
    _paneCaption = nil;
    [_markedView removeFromSuperview];
    _markedView = nil;
    [_caret removeFromSuperlayer];
    _caret = nil;
    _rowLayers = nil;
    _glyphLines[0] = nil;
    _glyphLines[1] = nil;
    _renderer.terminal = nil;
    [_renderer removeFromSuperview];
    _renderer = nil;
}
- (Session *)session {
    return _session;
}
- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder])
        return NO;
    _hasFocus = YES;
    if (_focused)
        _focused();
    [self resetBlink];
    return YES;
}
- (void)cancelPaneDrag {
    BOOL dragging = _gripState == GripDragging;
    _gripState = GripIdle;
    if (!dragging) return;
    if (_paneDrag) _paneDrag(nil);
    [NSCursor.arrowCursor set];
}
- (BOOL)resignFirstResponder {
    if (![super resignFirstResponder])
        return NO;
    _hasFocus = NO;
    [self cancelPaneDrag];
    [self endSelectionDrag];
    if (_marked.length) {
        [self.inputContext discardMarkedText];
        [self unmarkText];
    }
    [self resetBlink];
    return YES;
}
- (BOOL)mouseDownCanMoveWindow {
    return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}
- (CGFloat)topInset { return self.paneTitle.length ? 28 : Pad; }
- (void)setPaneTitle:(NSString *)title {
    if ([_paneTitle isEqualToString:title]) return;
    _paneTitle = [title copy];
    _force = YES;
    [self updateSize];
}
- (NSRect)paneTitleRect {
    CGFloat width = MIN(220, MAX(1, NSWidth(self.bounds) - 2 * Pad));
    return NSMakeRect(floor((NSWidth(self.bounds)-width)/2), NSMaxY(self.bounds)-28, width, 28);
}
- (uint64_t)boundaryAtPoint:(NSPoint)p {
    NSInteger row = MAX(0, MIN(_rows - 1, floor((NSHeight(self.bounds) - self.topInset - p.y) / _ch)));
    NSInteger col = MAX(0, MIN(_cols, round((p.x - Pad) / _cw)));
    return xst_viewport_origin(_grid) + row * (_cols + 1) + col;
}
- (NSString *)directoryAtWindowPoint:(NSPoint)location {
    NSPoint point = [self convertPoint:location fromView:nil];
    NSInteger row = floor((NSHeight(self.bounds) - self.topInset - point.y) / _ch);
    NSInteger col = floor((point.x - Pad) / _cw);
    if (row < 0 || col < 0 || row >= _rows || col >= _cols || _session.remoteHost) return nil;
    const char *link = xst_directory_at(_grid, (uint32_t)row, (uint32_t)col);
    return link ? [NSString stringWithUTF8String:link] : nil;
}
- (NSRect)paneGripRect {
    if (_paneTitle.length) return self.paneTitleRect;
    NSView *parent = self.superview;
    if (!_paneDrag || ![parent isKindOfClass:NSSplitView.class] || parent.subviews.count < 2 ||
        NSWidth(self.bounds) < 4 * Pad || NSHeight(self.bounds) < 2 * Pad) return NSZeroRect;
    CGFloat half = MIN(32, NSMidX(self.bounds) - Pad);
    return NSMakeRect(NSMidX(self.bounds) - half, NSMaxY(self.bounds) - Pad, half * 2, Pad);
}
- (void)updatePaneGrip {
    NSRect grip = self.paneGripRect;
    if (_paneTitle.length) {
        _paneGrip.hidden = YES;
        if (!_paneCaption) {
            _paneCaption = [CATextLayer layer];
            _paneCaption.alignmentMode = kCAAlignmentCenter;
            _paneCaption.truncationMode = kCATruncationEnd;
            [_renderer.layer addSublayer:_paneCaption];
        }
        _paneCaption.hidden = NO;
        _paneCaption.contentsScale = self.window.backingScaleFactor;
        _paneCaption.frame = [_renderer convertRectToLayer:NSInsetRect(grip, 4, 6)];
        if (_force || ![[(NSAttributedString *)_paneCaption.string string] isEqual:_paneTitle]) {
            _paneCaption.string = [[NSAttributedString alloc] initWithString:_paneTitle attributes:@{
                NSFontAttributeName: XInterfaceFont(12, NSFontWeightMedium),
                NSForegroundColorAttributeName: _fg }];
        }
        return;
    }
    _paneCaption.hidden = YES;
    if (NSIsEmptyRect(grip)) {
        _paneGrip.hidden = YES;
        return;
    }
    if (!_paneGrip) {
        _paneGrip = [CAShapeLayer layer];
        _paneGrip.bounds = CGRectMake(0, 0, 16, 4);
        CGMutablePathRef path = CGPathCreateMutable();
        for (NSInteger i = -1; i <= 1; ++i)
            CGPathAddEllipseInRect(path, NULL, CGRectMake(i * 6 + 6.5, .5, 3, 3));
        _paneGrip.path = path;
        CGPathRelease(path);
        [_renderer.layer addSublayer:_paneGrip];
    }
    _paneGrip.hidden = NO;
    _paneGrip.contentsScale = self.window.backingScaleFactor;
    _paneGrip.position = [_renderer convertPointToLayer:NSMakePoint(NSMidX(grip), NSMidY(grip))];
    _paneGrip.fillColor = [_fg colorWithAlphaComponent:.62].CGColor;
}
- (void)updateDirectoryCursor:(NSEventModifierFlags)flags {
    NSPoint point = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    if (_gripState == GripDragging || NSPointInRect(point, self.paneGripRect)) {
        [(_gripState == GripDragging ? NSCursor.closedHandCursor : NSCursor.openHandCursor) set];
        return;
    }
    BOOL command = self.window.keyWindow && (flags & NSEventModifierFlagCommand);
    if (_cw > 0 && _ch > 0 && xst_directory_hover(_grid,
            command ? floor((NSHeight(self.bounds)-self.topInset-point.y)/_ch) : -1,
            command ? floor((point.x-Pad)/_cw) : -1)) {
        [_renderer setNeedsDisplay:YES];
    }
    BOOL hand = command && [self directoryAtWindowPoint:self.window.mouseLocationOutsideOfEventStream];
    [(hand ? NSCursor.pointingHandCursor : NSCursor.IBeamCursor) set];
}
- (void)mouseExited:(NSEvent *)event {
    if (xst_directory_hover(_grid, -1, -1)) [_renderer setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event { [self updateDirectoryCursor:event.modifierFlags]; }
- (void)cursorUpdate:(NSEvent *)event { [self updateDirectoryCursor:event.modifierFlags]; }
- (void)mouseMoved:(NSEvent *)event { [self updateDirectoryCursor:event.modifierFlags]; }
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    if (NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.paneGripRect)) {
        if (event.clickCount == 2) {
            if (_renamePane) _renamePane();
            return;
        }
        if (![self.superview isKindOfClass:NSSplitView.class] || self.superview.subviews.count < 2) return;
        _gripOrigin = event.locationInWindow;
        _gripState = GripPressed;
        return;
    }
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        NSString *path = [self directoryAtWindowPoint:event.locationInWindow];
        BOOL directory = NO;
        if (path && !_session.foregroundSSH && [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory] && directory) {
            NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
            NSURL *finder = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.finder"];
            if (!finder) { NSBeep(); return; }
            [workspace openURLs:@[[NSURL fileURLWithPath:path isDirectory:YES]] withApplicationAtURL:finder
                  configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:^(NSRunningApplication *app, NSError *error) {
                if (error) dispatch_async(dispatch_get_main_queue(), ^{ [self.window presentError:error]; });
            }];
            return;
        }
    }
    BOOL extend = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    if (extend && !_anchor && !_head) _anchor = xst_viewport_origin(_grid);
    _dragPoint = [self convertPoint:event.locationInWindow fromView:nil];
    _head = [self boundaryAtPoint:_dragPoint];
    _selecting = YES;
    if (!extend) {
        _anchor = _head;
        if (event.clickCount == 2) {
            NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
            NSInteger row = floor((NSHeight(self.bounds) - self.topInset - point.y) / _ch);
            NSInteger col = floor((point.x - Pad) / _cw);
            uint32_t start, end;
            if (row >= 0 && row < _rows && col >= 0 && col < _cols &&
                xst_word_range(_grid, (uint32_t)row, (uint32_t)col, &start, &end)) {
                _anchor = xst_viewport_origin(_grid) + start;
                _head = xst_viewport_origin(_grid) + end;
            }
        }
    }
    _force = YES;
    [_renderer setNeedsDisplay:YES];
}
- (void)hideScroller {
    if (_scroller.trackingKnob) return;
    [_scroller removeFromSuperview];
    _scroller = nil;
}
- (void)scrollWheelDidEndTracking {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideScroller) object:nil];
    if (_scroller.trackingKnob) return;
    BOOL animate = !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (animate) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @1;
        fade.toValue = @0;
        fade.beginTime = [_scroller.layer convertTime:CACurrentMediaTime() fromLayer:nil] + 1.0;
        fade.duration = .18;
        fade.fillMode = kCAFillModeForwards;
        fade.removedOnCompletion = NO;
        [_scroller.layer addAnimation:fade forKey:@"fade"];
    }
    [self performSelector:@selector(hideScroller) withObject:nil afterDelay:animate ? 1.18 : 1.0
                  inModes:@[ NSRunLoopCommonModes ]];
}
- (void)updateScroller {
    uint32_t offset;
    uint32_t history = xst_scroll_position(_grid, &offset);
    if (!history) { [self hideScroller]; return; }
    _scroller.knobProportion = (CGFloat)_rows / (_rows + history);
    _scroller.doubleValue = 1.0 - (double)offset / history;
    _scroller.ink = _fg;
    _scroller.needsDisplay = YES;
}
- (void)trackHistory:(HistoryScroller *)sender {
    uint32_t offset;
    uint32_t history = xst_scroll_position(_grid, &offset);
    NSInteger delta = lround((1 - sender.doubleValue) * history) - (NSInteger)offset;
    [self scrollLines:(int32_t)delta];
    [self updateScroller];
}
- (void)showScroller {
    uint32_t offset;
    if (!self.window || !xst_scroll_position(_grid, &offset)) return;
    if (!_scroller) {
        _scroller = [[HistoryScroller alloc] initWithFrame:NSMakeRect(NSWidth(self.bounds)-12, 3, 12,
                                                                     MAX(1, NSHeight(self.bounds)-6))];
        _scroller.wantsLayer = YES;
        _scroller.layer.zPosition = 1;
        [_scroller setAccessibilityRole:NSAccessibilityScrollBarRole];
        _scroller.autoresizingMask = NSViewMinXMargin | NSViewHeightSizable;
        _scroller.target = self;
        _scroller.action = @selector(trackHistory:);
        _scroller.enabled = YES;
        [_scroller setAccessibilityLabel:XText(@"滚动历史输出", @"Scroll terminal history")];
        [self addSubview:_scroller positioned:NSWindowAbove relativeTo:nil];
    }
    [self updateScroller];
    [self scrollWheelDidEndTracking];
}
- (uint32_t)search:(NSString *)text step:(int)step current:(uint32_t *)current {
    NSData *query = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t total = xst_search(_grid, query.bytes, query.length, step, current);
    _force = YES;
    [_renderer setNeedsDisplay:YES];
    if (_scroller) [self updateScroller];
    return total;
}
- (BOOL)findText:(NSString *)text backward:(BOOL)backward {
    NSData *query = [text dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t start, end;
    uint64_t origin = xst_viewport_origin(_grid);
    uint64_t boundary = backward ? MIN(_anchor, _head) : MAX(_anchor, _head);
    uint32_t from = boundary > origin ? (uint32_t)MIN(boundary - origin, UINT32_MAX) : 0;
    if (!xst_find(_grid, query.bytes, query.length, from,
                  backward, &start, &end)) return NO;
    _anchor = xst_viewport_origin(_grid) + start;
    _head = xst_viewport_origin(_grid) + end;
    _force = YES;
    [_renderer setNeedsDisplay:YES];
    if (_scroller) [self updateScroller];
    return YES;
}
- (void)scrollLines:(int32_t)lines {
    if (xst_scroll(_grid, lines)) {
        if (_selecting || _anchor != _head) _force = YES;
        if (_selecting) _head = [self boundaryAtPoint:_dragPoint];
        else _anchor = _head = 0;
        [_renderer setNeedsDisplay:YES];
        [self resetBlink];
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if (event.phase == NSEventPhaseBegan)
        _scrollRemainder = 0;
    CGFloat delta = event.scrollingDeltaY;
    if (!delta) return;
    CGFloat lines = event.hasPreciseScrollingDeltas ? delta / MAX(1, _ch) : delta * 3;
    _scrollRemainder += lines;
    int32_t whole = (int32_t)_scrollRemainder;
    _scrollRemainder -= whole;
    if (whole) [self scrollLines:whole];
    [self showScroller];
}
- (void)returnToPrompt {
    _scrollRemainder = 0;
    [self scrollLines:INT32_MIN];
    if (_scroller) [self hideScroller];
}
- (void)stopSelectionTimer {
    [_selectionTimer invalidate];
    _selectionTimer = nil;
}
- (void)endSelectionDrag {
    [self stopSelectionTimer];
    _selecting = NO;
}
- (int)selectionScrollStep {
    CGFloat edge = MIN(_ch, NSHeight(self.bounds) / 4);
    CGFloat up = _dragPoint.y - (NSMaxY(self.bounds) - edge);
    CGFloat down = NSMinY(self.bounds) + edge - _dragPoint.y;
    if (up <= 0 && down <= 0) return 0;
    int lines = MIN(8, 1 + floor(MAX(up, down) / MAX(1, _ch)));
    return up > 0 ? lines : -lines;
}
- (void)scrollSelection:(NSTimer *)timer {
    uint64_t before = xst_viewport_origin(_grid);
    [self scrollLines:self.selectionScrollStep];
    if (before == xst_viewport_origin(_grid)) [self stopSelectionTimer];
    else [self showScroller];
}
- (void)mouseDragged:(NSEvent *)event {
    if (_gripState == GripPressed) {
        NSPoint position = event.locationInWindow;
        if (!paneDragThresholdReached(position.x - _gripOrigin.x, position.y - _gripOrigin.y, 1)) return;
        _gripState = GripDragging;
        [NSCursor.closedHandCursor set];
    }
    if (_gripState == GripDragging) {
        if (_paneDrag) _paneDrag(event);
        return;
    }
    if (!_selecting) return;
    _dragPoint = [self convertPoint:event.locationInWindow fromView:nil];
    _head = [self boundaryAtPoint:_dragPoint];
    if (!self.selectionScrollStep) [self stopSelectionTimer];
    else if (!_selectionTimer) {
        _selectionTimer = [NSTimer timerWithTimeInterval:.05 target:self selector:@selector(scrollSelection:)
                                               userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_selectionTimer forMode:NSRunLoopCommonModes];
    }
    _force = YES;
    [_renderer setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    if (_gripState != GripIdle) {
        BOOL dragging = _gripState == GripDragging;
        _gripState = GripIdle;
        if (!dragging) return;
        [NSCursor.arrowCursor set];
        if (_paneDrag) _paneDrag(event);
        return;
    }
    [self endSelectionDrag];
}
static void CopyBytes(void *ctx, const uint8_t *p, size_t len) {
    [(NSMutableData *)(__bridge id)ctx appendBytes:p length:len];
}
- (NSString *)remoteTitle {
    pid_t pid = _session.foregroundSSH;
    if (pid != _sshPID) {
        _sshPID = pid;
        _sshHost = pid ? [_session sshDestinationForPID:pid] : nil;
    }
    if (!pid) return nil;
    // Nested SSH lives on the remote machine. Its interactive prompt can identify the next hop.
    static NSRegularExpression *prompt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        prompt = [NSRegularExpression regularExpressionWithPattern:
            @"^\\s*\\[?[A-Za-z0-9_.-]+@([A-Za-z0-9_.-]{1,255})(?:[ :][^#$%]*)?\\]?[#$%](?:\\s|$)"
                                                           options:0 error:nil];
    });
    NSMutableData *bytes = [NSMutableData data];
    xst_prompt_line(_grid, (__bridge void *)bytes, CopyBytes);
    NSString *line = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    NSTextCheckingResult *match = [prompt firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
    if (match) _sshHost = [line substringWithRange:[match rangeAtIndex:1]];
    return _sshHost ?: @"SSH";
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu = [NSMenu new];
    XStyleMenu(menu);
    [menu addItemWithTitle:XText(@"拷贝", @"Copy") action:@selector(copy:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:XText(@"粘贴", @"Paste") action:@selector(paste:) keyEquivalent:@""].target = self;
    if (self.addContextItems) self.addContextItems(menu);
    return menu;
}
- (void)copy:(id)sender {
    [self copyToBoard:NSPasteboard.generalPasteboard];
}
- (NSString *)selectionText {
    NSMutableData *bytes = [NSMutableData data];
    xst_history_selection(_grid, _anchor, _head, (__bridge void *)bytes, CopyBytes);
    return [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
}
- (void)copyToBoard:(NSPasteboard *)board {
    if (_anchor == _head)
        return;
    NSString *text = self.selectionText;
    if (text.length) {
        [board clearContents];
        [board setString:text forType:NSPasteboardTypeString];
    }
}
- (void)paste:(id)sender {
    [self pasteFromBoard:NSPasteboard.generalPasteboard];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [sender.draggingPasteboard canReadObjectForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    return [self insertFilePathsFromBoard:sender.draggingPasteboard];
}
- (BOOL)insertFilePathsFromBoard:(NSPasteboard *)board {
    NSArray<NSURL *> *urls = [board readObjectsForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSMutableArray *paths = [NSMutableArray arrayWithCapacity:urls.count];
    NSMutableCharacterSet *plain = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
    [plain addCharactersInString:@"/._-:"];
    for (NSURL *url in urls) {
        NSString *path = url.path;
        if (!url.isFileURL || !path.isAbsolutePath ||
            [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
        NSMutableString *escaped = [NSMutableString stringWithCapacity:path.length];
        [path enumerateSubstringsInRange:NSMakeRange(0, path.length) options:NSStringEnumerationByComposedCharacterSequences
                              usingBlock:^(NSString *part, NSRange range, NSRange enclosing, BOOL *stop) {
            if (![plain characterIsMember:[part characterAtIndex:0]]) [escaped appendString:@"\\"];
            [escaped appendString:part];
        }];
        [paths addObject:escaped];
    }
    if (!paths.count || ![self.window makeFirstResponder:self]) return NO;
    [self pasteText:[paths componentsJoinedByString:@" "]];
    return YES;
}
- (BOOL)bracketedPasteEnabled {
    uint32_t x, y;
    return (xst_cursor(_grid, &x, &y) & 4) != 0;
}
- (void)pasteFromBoard:(NSPasteboard *)board {
    NSString *text = [board stringForType:NSPasteboardTypeString];
    [self pasteText:text];
}
- (void)pasteText:(NSString *)text {
    if (!text.length)
        return;
    if (_marked.length) {
        [self.inputContext discardMarkedText];
        [self unmarkText];
    }
    text = [[text stringByReplacingOccurrencesOfString:@"\r\n"
                                            withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r"
                                                                                        withString:@"\n"];
    // Clipboard text is data. Never let pasted escape bytes terminate the bracketed payload.
    text = [text stringByReplacingOccurrencesOfString:@"\033" withString:@""];
    if (self.bracketedPasteEnabled)
        text = [NSString stringWithFormat:@"\033[200~%@\033[201~", text];
    else
        text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@"\r"];
    [self sendText:text];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(copy:))
        return _anchor != _head;
    if (item.action == @selector(paste:))
        return [NSPasteboard.generalPasteboard availableTypeFromArray:@[ NSPasteboardTypeString ]] != nil;
    return YES;
}
- (BOOL)isOpaque {
    return NO;
}
- (BOOL)acceptsFirstResponder {
    return YES;
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    if (_config)
        [self applyConfig];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    _suspended = NO;
    if (!self.window) {
        _liveResize = NO;
        [self cancelPaneDrag];
        [self endSelectionDrag];
        [self hideScroller];
        _hasFocus = NO;
        [self detachRenderer];
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (self.window) {
        if (_advance > 0) [self updateSize];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(inputWindowMoved:)
                                                   name:NSWindowDidMoveNotification object:self.window];
        for (NSString *name in @[
                 NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                 NSWindowDidChangeOcclusionStateNotification
             ])
            [NSNotificationCenter.defaultCenter addObserver:self
                                                   selector:@selector(focusChanged:)
                                                       name:name
                                                     object:self.window];
    }
    [self attachRenderer];
    [self resetBlink];
}
- (void)inputWindowMoved:(NSNotification *)note { [self updateInputAnchor]; }
- (void)releaseInactiveStorage {
    if (!self.window || self.window.miniaturized || NSApp.hidden ||
        !(self.window.occlusionState & NSWindowOcclusionStateVisible)) {
        _suspended = YES;
        [self detachRenderer];
    }
}
- (void)focusChanged:(NSNotification *)n {
    if (!self.window.keyWindow) {
        [self cancelPaneDrag];
        [self endSelectionDrag];
        if (xst_directory_hover(_grid, -1, -1)) [_renderer setNeedsDisplay:YES];
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(releaseInactiveStorage)
                                               object:nil];
    if (!NSApp.hidden && !self.window.miniaturized &&
        (self.window.occlusionState & NSWindowOcclusionStateVisible)) {
        _suspended = NO;
        [self attachRenderer];
        [_renderer setNeedsDisplay:YES];
    } else {
        [self performSelector:@selector(releaseInactiveStorage) withObject:nil afterDelay:0.4];
    }
    [self resetBlink];
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    _force = YES;
    if (_advance > 0)
        [self updateSize];
    [_renderer setNeedsDisplay:YES];
}
- (CGRect)cursorRectAtX:(CGFloat)left bottom:(CGFloat)bottom {
    NSString *shape = _appliedCursor[@"shape"];
    if ([shape isEqual:@"underline"]) return CGRectMake(left, bottom, _cw, 2);
    CGFloat scale = self.window.backingScaleFactor ?: 1;
    CGFloat height = MIN(_ch - 2, ceil((_font.pointSize + 1) * scale) / scale);
    CGFloat low = MIN(_ch - height - 1, MAX(1, round((_barMid - height / 2) * scale) / scale));
    CGFloat width = [shape isEqual:@"block"] ? MAX(1, round(_cw * .82 * scale) / scale) : 2;
    return CGRectMake(left, bottom + low, width, height);
}
- (void)drawCursorGlyph:(CGContextRef)c {
    if (![_appliedCursor[@"shape"] isEqual:@"block"] || !_grid) return;
    uint32_t x, y;
    xst_cursor(_grid, &x, &y);
    CGFloat bottom = -[self cursorRectAtX:0 bottom:0].origin.y;
    XDrawCursorGlyph(_grid, x, y, c, _font, _cursor, 0, bottom + _baseline, _caret.bounds,
                     CGRectMake(0, bottom, _cw, _ch));
}
- (NSRect)inputCell {
    uint32_t x, y;
    xst_cursor(_grid, &x, &y);
    return NSMakeRect(Pad + x * _cw, NSMaxY(self.bounds) - self.topInset - (y + 1) * _ch, _cw, _ch);
}
- (CGRect)caretFrameInRenderer {
    NSRect cell = [_renderer convertRect:self.inputCell fromView:self];
    return [_renderer convertRectToLayer:[self cursorRectAtX:NSMinX(cell) bottom:NSMinY(cell)]];
}
- (void)updateInputAnchor {
    if (!_grid || self.window.firstResponder != self) return;
    NSRect anchor = [self.window convertRectToScreen:[self convertRect:self.inputCell toView:nil]];
    if (!NSEqualRects(anchor, _inputAnchorOnScreen)) {
        _inputAnchorOnScreen = anchor;
        [self.inputContext invalidateCharacterCoordinates];
    }
}
- (void)drawMarkedTextInContext:(CGContextRef)c {
    CGContextClearRect(c, _markedView.bounds);
    CGFloat width = ceil([_marked sizeWithAttributes:@{NSFontAttributeName:_font}].width);
    CGContextSetFillColorWithColor(c, _bg.CGColor);
    CGContextFillRect(c, CGRectMake(0, 0, width, _ch));
    Text(c, _marked, _font, _fg, CGPointMake(0, _baseline), CGRectZero, nil);
    CGContextSetFillColorWithColor(c, _cursor.CGColor);
    CGContextFillRect(c, CGRectMake(0, 0, width, 1));
}
- (void)updateMarkedView {
    if (!_marked.length || !_renderer || !_hasFocus || !self.window.keyWindow) {
        [_markedView removeFromSuperview];
        _markedView = nil;
        return;
    }
    if (!_markedView) {
        _markedView = [MarkedTextView new];
        _markedView.terminal = self;
        _markedView.wantsLayer = YES;
        [self addSubview:_markedView positioned:NSWindowAbove relativeTo:_renderer];
    }
    NSRect frame = self.inputCell;
    frame.size.width = MAX(0, NSWidth(self.bounds) - Pad - NSMinX(frame));
    if (!NSEqualRects(_markedView.frame, frame)) _markedView.frame = frame;
    [_markedView setNeedsDisplay:YES];
}
- (void)resetBlink {
    uint32_t x = 0, y = 0;
    BOOL show = _renderer && _grid && _hasFocus && self.window.keyWindow &&
                (self.window.occlusionState & NSWindowOcclusionStateVisible) &&
                (xst_cursor(_grid, &x, &y) & 1) && !_marked.length;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (show) {
        if (!_caret) {
            _caret = [TerminalCaret layer];
            _caret.terminal = self;
            _caret.masksToBounds = YES;
            [_renderer.layer addSublayer:_caret];
        }
        _caret.frame = self.caretFrameInRenderer;
        _caret.contentsScale = self.window.backingScaleFactor;
        _caret.backgroundColor = _cursor.CGColor;
        _caret.hidden = NO;
        if ([_appliedCursor[@"shape"] isEqual:@"block"]) [_caret setNeedsDisplay];
        else _caret.contents = nil;
    } else {
        [_caret removeFromSuperlayer];
        _caret = nil;
    }
    [CATransaction commit];
    BOOL active = show && [_appliedCursor[@"blink"] boolValue];
    if (active) {
        if (!_blink) {
            _blink = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            __weak Terminal *weak = self;
            dispatch_source_set_event_handler(_blink, ^{
                Terminal *t = weak;
                if (t && t.window.firstResponder == t) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    t->_caret.hidden = !t->_caret.hidden;
                    [CATransaction commit];
                }
            });
            dispatch_resume(_blink);
        }
        dispatch_source_set_timer(_blink, dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC),
                                  600 * NSEC_PER_MSEC, 25 * NSEC_PER_MSEC);
    } else if (_blink) {
        dispatch_source_cancel(_blink);
        _blink = nil;
    }
    [self updateMarkedView];
    [self updateInputAnchor];
}
- (NSFont *)symbolFont {
    // Some shell prompts use private-use characters for powerline separators.
    if (_searchedSymbols)
        return _symbols;
    _searchedSymbols = YES;
    for (NSString *family in @[
             @"Symbols Nerd Font Mono", @"MesloLGM Nerd Font Mono", @"Menlo for Powerline",
             @"DejaVu Sans Mono for Powerline"
         ]) {
        _symbols = [NSFontManager.sharedFontManager fontWithFamily:family
                                                            traits:0
                                                            weight:5
                                                              size:_font.pointSize];
        if (_symbols)
            break;
    }
    return _symbols;
}
- (void)applyFont:(NSDictionary *)f {
    CGFloat size = [f[@"size"] doubleValue];
    _font = [f[@"family"] isEqual:@"System Mono"]
                ? nil
                : [NSFontManager.sharedFontManager fontWithFamily:f[@"family"]
                                                           traits:NSFixedPitchFontMask
                                                           weight:5
                                                             size:size];
    if (!_font)
        _font = [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
    _glyphLines[0] = nil;
    _glyphLines[1] = nil;
    _symbols = nil;
    _searchedSymbols = NO;
    _bold = [NSFontManager.sharedFontManager convertFont:_font toHaveTrait:NSBoldFontMask] ?: _font;
    UniChar latin[95];
    for (int i = 0; i < 95; i++)
        latin[i] = 32 + i;
    CTFontGetGlyphsForCharacters((__bridge CTFontRef)_font, latin, _ascii[0], 95);
    CTFontGetGlyphsForCharacters((__bridge CTFontRef)_bold, latin, _ascii[1], 95);
    for (int weight = 0; weight < 2; weight++) {
        CGRect bounds[95];
        CTFontGetBoundingRectsForGlyphs((__bridge CTFontRef)(weight ? _bold : _font),
                                         kCTFontOrientationHorizontal, _ascii[weight], bounds, 95);
        for (int i = 0; i < 95; i++)
            _asciiRight[weight][i] = CGRectGetMinX(bounds[i]) < 0 ? CGFLOAT_MAX : CGRectGetMaxX(bounds[i]);
    }
    CGSize advance;
    CTFontGetAdvancesForGlyphs((__bridge CTFontRef)_font, kCTFontOrientationHorizontal, &_ascii[0]['M' - 32],
                               &advance, 1);
    _advance = advance.width;
    _ch = ceil(_font.ascender - _font.descender + _font.leading + 2);
    _baseline = ceil(-_font.descender + 1);
    NSAttributedString *chevron = [[NSAttributedString alloc] initWithString:@"❯"
                                                                  attributes:@{NSFontAttributeName : _bold}];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)chevron);
    CGRect ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
    CFRelease(line);
    _barMid = _baseline + (CGRectIsEmpty(ink) ? _font.capHeight / 2 : CGRectGetMidY(ink));
}
- (void)applyConfig {
    NSDictionary *v = _config.values, *theme = _config.colors, *f = v[@"font"];
    if ([_appliedFont isEqual:f] && [_appliedTheme isEqual:theme] && [_appliedCursor isEqual:v[@"cursor"]])
        return;
    BOOL fontChanged = ![_appliedFont isEqual:f];
    if (fontChanged) {
        [self applyFont:f];
        _appliedFont = f;
    }
    if (![_appliedTheme isEqual:theme]) {
        _appliedTheme = theme;
        _fg = XColor(theme[@"foreground"]);
        _bg = XColor(theme[@"background"]);
        NSMutableArray *colors = [NSMutableArray arrayWithCapacity:16];
        for (NSString *hex in theme[@"ansi"]) [colors addObject:XColor(hex)];
        _palette = colors;
    }
    _appliedCursor = v[@"cursor"];
    NSString *cursor = _appliedCursor[@"color"];
    _cursor = XColor([cursor isEqual:@"accent"] ? theme[@"accent"] : cursor);
    _force = YES;
    [self updateSize];
    [self resetBlink];
}
- (void)viewWillStartLiveResize {
    [super viewWillStartLiveResize];
    _liveResize = YES;
}
- (void)viewDidEndLiveResize {
    [super viewDidEndLiveResize];
    _liveResize = NO;
    [self updateSize];
    [self prepareVisibleFrame];
}
- (void)setFrameSize:(NSSize)size {
    BOOL changed = !NSEqualSizes(self.frame.size, size);
    [super setFrameSize:size];
    if (!changed || !_grid || _cw <= 0 || !self.window) return;
    if (_liveResize) {
        // Keep the row images and shell grid stable while the window moves.
        // Output still updates normally. Only the viewport and input anchor move.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (_caret) _caret.frame = self.caretFrameInRenderer;
        [self updateMarkedView];
        [self updateInputAnchor];
        [_renderer setNeedsDisplay:YES];
        [_renderer displayIfNeeded];
        [CATransaction commit];
        return;
    }
    [self updateSize];
    if ([NSRunLoop.currentRunLoop.currentMode isEqual:NSEventTrackingRunLoopMode])
        [_renderer displayIfNeeded];
}
- (void)updateSize {
    // A detached tab has no backing scale. Resizing the live grid at a fallback
    // scale here would discard its last columns before it returns to the screen.
    if (!self.window || NSWidth(self.bounds) <= 2 * Pad || NSHeight(self.bounds) <= 2 * Pad) return;
    CGFloat scale = self.window.backingScaleFactor;
    _cw = MAX(1, ceil(_advance * scale) / scale);
    int cols = MAX(1, MIN(1024, floor((self.bounds.size.width - 2 * Pad) / _cw)));
    int rows = MAX(1, MIN(1024, floor((self.bounds.size.height - self.topInset - Pad) / _ch)));
    if (cols != _cols || rows != _rows) {
        [self endSelectionDrag];
        _anchor = _head = 0;
        _force = YES;
        _cols = cols;
        _rows = rows;
        xst_resize(_grid, cols, rows);
        if (_searchNeedsRefresh) _searchNeedsRefresh();
        [_session resizeCols:cols rows:rows];
        if (_scroller) [self updateScroller];
    }
    [self resetBlink];
    [_renderer setNeedsDisplay:YES];
}
static void Reply(void *ctx, const uint8_t *p, size_t n) {
    [(__bridge Session *)ctx send:[NSData dataWithBytes:p length:n]];
}
- (void)consume:(NSData *)data {
    NSString *selected = !_selecting && _anchor != _head ? self.selectionText : nil;
    NSString *cwd = _session.remoteHost || _session.foregroundSSH ? nil : (_session.workingDirectory ?: _session.initialDirectory);
    xst_output_directory(_grid, cwd.UTF8String);
    BOOL scrolled = xst_feed(_grid, data.bytes, data.length);
    NSTimeInterval duration = xst_take_command_duration(_grid);
    if (duration > 0 && _commandFinished) _commandFinished(duration);
    if (_searchNeedsRefresh) _searchNeedsRefresh();
    if (scrolled && _renderer && !_suspended) [self showScroller];
    else if (_scroller) [self updateScroller];
    if (selected && ![selected isEqual:self.selectionText]) {
        _anchor = _head = 0;
        _force = YES;
        [_renderer setNeedsDisplay:YES];
    }
    xst_reply(_grid, (__bridge void *)_session, Reply);
    [self resetBlink];
    [_renderer setNeedsDisplay:YES];
}
static NSArray<NSColor *> *ExtendedPalette(void) {
    static NSArray<NSColor *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *colors = [NSMutableArray arrayWithCapacity:240];
        int levels[] = {0, 95, 135, 175, 215, 255};
        for (int i = 16; i < 256; i++) {
            int j = i - 16, k = 8 + (i - 232) * 10;
            int r = i < 232 ? levels[j / 36] : k, g = i < 232 ? levels[j / 6 % 6] : k,
                b = i < 232 ? levels[j % 6] : k;
            [colors addObject:[NSColor colorWithSRGBRed:r / 255. green:g / 255. blue:b / 255. alpha:1]];
        }
        palette = [colors copy];
    });
    return palette;
}
- (NSColor *)color:(uint32_t)value fallback:(NSColor *)fallback {
    if (value == UINT32_MAX)
        return fallback;
    if (value < 16) return _palette[value];
    if (value < 256) return ExtendedPalette()[value - 16];
    return [NSColor colorWithSRGBRed:((value >> 16) & 255) / 255.
                               green:((value >> 8) & 255) / 255.
                                blue:(value & 255) / 255.
                               alpha:1];
}
- (void)flushASCII {
    if (!_run->count) return;
    CGContextRef c = _rowContext;
    CGRect rect = CGRectMake(_run->first * _cw, 0, _run->count * _cw, _ch);
    CGContextSaveGState(c);
    CGContextClipToRect(c, rect);
    CGContextSetFillColorWithColor(c, [self color:_run->foreground fallback:_fg].CGColor);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CTFontDrawGlyphs((__bridge CTFontRef)(_run->bold ? _bold : _font), _run->glyphs, _run->positions,
                     _run->count, c);
    CGContextRestoreGState(c);
    _run->count = 0;
}
- (void)cell:(uint32_t)x bytes:(const uint8_t *)p length:(size_t)n width:(uint8_t)width style:(XStyle)s {
    uint64_t pos = _paintOrigin + _paintingRow * (_cols + 1) + x;
    BOOL selected = _anchor != _head && pos < MAX(_anchor, _head) && pos + width > MIN(_anchor, _head);
    BOOL match = s.flags & (XST_SEARCH_CURRENT | XST_SEARCH_MATCH);
    if (!selected && !match && !n && s.bg == UINT32_MAX && !(s.flags & 6))
        return;
    BOOL bold = (s.flags & 1) != 0;
    if (!selected && !match && width == 1 && s.bg == UINT32_MAX && !(s.flags & (6 | XST_DIRECTORY_LINK)) &&
        n == 1 && *p >= 32 && *p <= 126 && _ascii[bold][*p - 32] && _asciiRight[bold][*p - 32] <= _cw) {
        if (_run->count && (_run->count == ASCIIRunCapacity || _run->foreground != s.fg ||
                            _run->bold != bold || x != _run->first + _run->count))
            [self flushASCII];
        if (!_run->count) {
            _run->first = x;
            _run->bold = bold;
            _run->foreground = s.fg;
        }
        _run->glyphs[_run->count] = _ascii[bold][*p - 32];
        _run->positions[_run->count++] = CGPointMake(x * _cw, _baseline);
        return;
    }
    [self flushASCII];
    CGContextRef c = _rowContext;
    NSColor *fg = [self color:s.fg fallback:_fg], *bg = [self color:s.bg fallback:_bg];
    BOOL inverse = s.flags & 4;
    CGRect rect = CGRectMake(x * _cw, 0, width * _cw, _ch);
    if (selected || match || inverse || s.bg != UINT32_MAX) {
        CGContextSetFillColorWithColor(
            c, (selected ? NSColor.selectedTextBackgroundColor : match ?
                ((s.flags & XST_SEARCH_CURRENT) ? NSColor.systemOrangeColor : NSColor.systemYellowColor) :
                (inverse ? fg : bg)).CGColor);
        CGContextFillRect(c, rect);
    }
    NSColor *ink = selected ? NSColor.selectedTextColor : match ? NSColor.blackColor : (inverse ? bg : fg);
    if (!selected && !match && (s.flags & XST_DIRECTORY_LINK)) ink = [self color:6 fallback:_fg];
    if (n == 1 && *p >= 32 && *p < 127 && _ascii[s.flags & 1][*p - 32]) {
        CGPoint position = CGPointMake(rect.origin.x, _baseline);
        CGContextSetFillColorWithColor(c, ink.CGColor);
        CGContextSaveGState(c);
        CGContextClipToRect(c, rect);
        CGContextSetTextMatrix(c, CGAffineTransformIdentity);
        CTFontDrawGlyphs((__bridge CTFontRef)(s.flags & 1 ? _bold : _font), &_ascii[s.flags & 1][*p - 32],
                         &position, 1, c);
        CGContextRestoreGState(c);
    } else if (n == 3 && p[0] == 0xEE && p[1] == 0x82 && (p[2] == 0xB6 || p[2] == 0xB4)) {
        // The flat edge of a Powerline round cap must meet the cell boundary.
        // Font side bearings can leave a one-pixel gap beside the next background.
        CGRect oval = CGRectMake(p[2] == 0xB6 ? CGRectGetMinX(rect) : CGRectGetMinX(rect) - rect.size.width,
                                 0, rect.size.width * 2, rect.size.height);
        CGContextSaveGState(c);
        CGContextClipToRect(c, rect);
        CGContextSetFillColorWithColor(c, ink.CGColor);
        CGContextFillEllipseInRect(c, oval);
        CGContextRestoreGState(c);
    } else if (n) {
        CGContextSaveGState(c);
        CGContextClipToRect(c, rect);
        NSString *str = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
        NSFont *face = s.flags & 1 ? _bold : _font;
        unichar first = [str characterAtIndex:0];
        CGGlyph glyph = 0;
        if (first >= 0xe000 && first <= 0xf8ff &&
            !CTFontGetGlyphsForCharacters((__bridge CTFontRef)face, &first, &glyph, 1))
            face = self.symbolFont ?: face;
        if (!_glyphLines[bold]) {
            _glyphLines[bold] = [NSCache new];
            _glyphLines[bold].countLimit = 128;
        }
        Text(c, str, face, ink, CGPointMake(rect.origin.x, _baseline), rect, _glyphLines[bold]);
        CGContextRestoreGState(c);
    }
    if (s.flags & 2) {
        CGContextSetFillColorWithColor(c, ink.CGColor);
        CGContextFillRect(c, CGRectMake(rect.origin.x, 1, rect.size.width, 1));
    }
}
static void Cell(void *ctx, uint32_t x, const uint8_t *p, size_t n, uint8_t w, XStyle s) {
    [(__bridge Terminal *)ctx cell:x bytes:p length:n width:w style:s];
}
// Limit the bitmap to visible ink, including backgrounds, matches and selections of blank cells.
typedef struct {
    uint32_t columns;
    uint64_t start, selectionStart, selectionEnd;
} RowExtent;
static void MeasureCell(void *ctx, uint32_t x, const uint8_t *p, size_t n, uint8_t width, XStyle style) {
    RowExtent *extent = ctx;
    uint64_t pos = extent->start + x;
    if ((n && !(n == 1 && *p == ' ')) || style.bg != UINT32_MAX ||
        (style.flags & (2 | 4 | XST_SEARCH_CURRENT | XST_SEARCH_MATCH)) ||
        (extent->selectionStart != extent->selectionEnd && pos < extent->selectionEnd &&
         pos + width > extent->selectionStart))
        extent->columns = x + width;
}
- (BOOL)paintRow:(uint32_t)row layer:(CALayer *)layer scale:(CGFloat)scale colorSpace:(CGColorSpaceRef)space {
    RowExtent extent = {0, _paintOrigin + row * (_cols + 1), MIN(_anchor, _head), MAX(_anchor, _head)};
    xst_row(_grid, row, true, &extent, MeasureCell);
    if (!extent.columns) {
        layer.contents = nil;
        layer.bounds = CGRectZero;
        return YES;
    }

    size_t width = (size_t)ceil(extent.columns * _cw * scale), height = (size_t)ceil(_ch * scale);
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space,
        (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    if (!c) return NO;
    CGContextClearRect(c, CGRectMake(0, 0, width, height));
    CGContextScaleCTM(c, scale, scale);
    _rowContext = c;
    _paintingRow = row;
    xst_row(_grid, row, true, (__bridge void *)self, Cell);
    [self flushASCII];
    _rowContext = NULL;
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    if (!image) return NO;
    layer.contents = CFBridgingRelease(image);
    layer.bounds = CGRectMake(0, 0, width / scale, height / scale);
    return YES;
}
- (void)prepareVisibleFrame {
    // AppKit can defer updateLayer until the next run-loop turn after reattachment.
    if (_force || !_rowLayers.count) [self paintTerminal];
}
- (void)paintTerminal {
    if (!_grid || !_renderer || _suspended || !self.window || self.window.miniaturized || NSApp.hidden) return;
    NSString *directory = _session.remoteHost || _session.foregroundSSH ? nil : (_session.workingDirectory ?: _session.initialDirectory);
    xst_directory_links(_grid, directory.UTF8String);
    CGFloat scale = self.window.backingScaleFactor ?: 1;
    BOOL reuse = !_force && !_paintedSelection && _anchor == _head && _rowLayers.count == (NSUInteger)_rows;
    XScrollCopy copy = xst_begin_frame(_grid, _rows, reuse);
    if (!reuse && _firstSlot) {
        _firstSlot = 0;
        _force = YES;
    }
    if (copy.count) _firstSlot = (_firstSlot + _rows + copy.source - copy.destination) % _rows;
    _paintedSelection = _anchor != _head;
    _paintOrigin = xst_viewport_origin(_grid);
    ASCIIRun run;
    run.count = 0;
    _run = &run;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self updatePaneGrip];
    while (_rowLayers.count > (NSUInteger)_rows) {
        [_rowLayers.lastObject removeFromSuperlayer];
        [_rowLayers removeLastObject];
    }
    while (_rowLayers.count < (NSUInteger)_rows) {
        CALayer *layer = [CALayer layer];
        layer.contentsFormat = kCAContentsFormatRGBA8Uint;
        [_renderer.layer insertSublayer:layer atIndex:0];
        [_rowLayers addObject:layer];
    }
    // Match the window's backing color space to avoid converting every row again at commit.
    NSColorSpace *space = self.window.colorSpace ?: self.window.screen.colorSpace;
    if (!space || space.colorSpaceModel != NSColorSpaceModelRGB) space = NSColorSpace.sRGBColorSpace;
    BOOL complete = YES;
    for (uint32_t row = 0; row < (uint32_t)_rows; row++) {
        CALayer *layer = _rowLayers[(_firstSlot + row) % _rows];
        if ((_force || xst_row_dirty(_grid, row)) && ![self paintRow:row layer:layer scale:scale colorSpace:space.CGColorSpace])
            complete = NO;
        if (!layer.contents) continue;
        NSRect rect = NSMakeRect(Pad, NSHeight(_renderer.bounds) - self.topInset - (row + 1) * _ch,
                                 CGRectGetWidth(layer.bounds), CGRectGetHeight(layer.bounds));
        CGRect frame = [_renderer convertRectToLayer:rect];
        if (!CGRectEqualToRect(layer.frame, frame)) layer.frame = frame;
    }
    [CATransaction commit];
    _run = NULL;
    _force = !complete;
}
- (void)keyDown:(NSEvent *)e {
    if (_gripState != GripIdle && e.keyCode == 53) {
        [self cancelPaneDrag];
        return;
    }
    [self returnToPrompt];
    if (_marked.length && e.keyCode == 53) {
        [self.inputContext discardMarkedText];
        [self unmarkText];
        return;
    }
    if (!_marked.length) {
        NSString *s = e.charactersIgnoringModifiers;
        if (!s.length)
            return;
        unichar k = [s characterAtIndex:0];
        if (e.modifierFlags & NSEventModifierFlagControl && k < 128) {
            if (k == '?')
                k = 127;
            else
                k = k == ' ' ? 0 : (k & 31);
            uint8_t byte = k;
            [_session send:[NSData dataWithBytes:&byte length:1]];
            return;
        }
        uint32_t x, y;
        BOOL app = xst_cursor(_grid, &x, &y) & 2;
        NSDictionary *keys = @{
            @(NSUpArrowFunctionKey) : @"A",
            @(NSDownArrowFunctionKey) : @"B",
            @(NSRightArrowFunctionKey) : @"C",
            @(NSLeftArrowFunctionKey) : @"D",
            @(NSHomeFunctionKey) : @"H",
            @(NSEndFunctionKey) : @"F"
        };
        if (keys[@(k)]) {
            [self sendText:[(app ? @"\033O" : @"\033[") stringByAppendingString:keys[@(k)]]];
            return;
        }
        if (k == NSDeleteFunctionKey) {
            [self sendText:@"\033[3~"];
            return;
        }
    }
    if (![self.inputContext handleEvent:e])
        [self interpretKeyEvents:@[ e ]];
}
- (void)sendText:(NSString *)text {
    [self returnToPrompt];
    [_session send:[text dataUsingEncoding:NSUTF8StringEncoding]];
}
- (void)doCommandBySelector:(SEL)s {
    if (s == @selector(insertNewline:) || s == @selector(insertLineBreak:))
        [self sendText:@"\r"];
    else if (s == @selector(deleteBackward:))
        [self sendText:@"\177"];
    else if (s == @selector(insertTab:))
        [self sendText:@"\t"];
    else if (s == @selector(cancelOperation:)) {
        if (_marked.length) {
            [self.inputContext discardMarkedText];
            [self unmarkText];
        } else
            [self sendText:@"\033"];
    }
}
- (BOOL)hasMarkedText {
    return _marked.length > 0;
}
- (NSRange)markedRange {
    return _marked.length ? NSMakeRange(0, _marked.length) : NSMakeRange(NSNotFound, 0);
}
- (NSRange)selectedRange {
    return _marked.length ? _selection : NSMakeRange(0, 0);
}
- (void)setMarkedText:(id)s selectedRange:(NSRange)r replacementRange:(NSRange)unused {
    BOOL wasMarked = self.hasMarkedText;
    _marked = [[s isKindOfClass:NSAttributedString.class] ? [s string] : s copy];
    NSUInteger start = MIN(r.location, _marked.length);
    _selection = NSMakeRange(start, MIN(r.length, _marked.length - start));
    if (wasMarked != self.hasMarkedText) [self resetBlink];
    else [self updateMarkedView];
}
- (void)unmarkText {
    if (!_marked.length) return;
    _marked = @"";
    _selection = NSMakeRange(0, 0);
    [self resetBlink];
}
- (void)insertText:(id)s replacementRange:(NSRange)unused {
    [self unmarkText];
    [self sendText:[s isKindOfClass:NSAttributedString.class] ? [s string] : s];
}
- (NSArray *)validAttributesForMarkedText {
    return @[];
}
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)r actualRange:(NSRangePointer)a {
    if (!_marked.length || r.location >= _marked.length)
        return nil;
    NSRange part = NSIntersectionRange(r, self.markedRange);
    if (a)
        *a = part;
    return [[NSAttributedString alloc] initWithString:[_marked substringWithRange:part]];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)p {
    return NSNotFound;
}
- (NSRect)firstRectForCharacterRange:(NSRange)r actualRange:(NSRangePointer)a {
    NSRect rect = self.inputCell;
    if (_marked.length) {
        // Report the entire inline composition as one line fragment. Its leading
        // edge stays at the shell cursor as the IME changes clauses or selection.
        CGFloat width = ceil([_marked sizeWithAttributes:@{NSFontAttributeName:_font}].width);
        rect.size.width = MIN(MAX(_cw, width), MAX(_cw, NSWidth(self.bounds) - Pad - NSMinX(rect)));
    }
    if (a) *a = NSMakeRange(0, _marked.length);
    return [self.window convertRectToScreen:[self convertRect:rect toView:nil]];
}
- (void)dealloc {
    if (_blink)
        dispatch_source_cancel(_blink);
    xst_free(_grid);
}
@end
