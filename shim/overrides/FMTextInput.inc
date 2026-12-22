// AppKit's final handoff from keyDown: to the focused text client.
// Included by AppKit.m and the standalone responder test.
@protocol FMTextReceiver
- (void)insertText:(id)string replacementRange:(NSRange)range;
- (void)insertText:(id)string;
- (void)doCommandBySelector:(SEL)command;
@end

// A missing selector on a shim class can resolve to a no-op. In particular,
// responding to the modern selector is insufficient to exclude a legacy client.
static BOOL FMHasTextMethod(id client, SEL sel) {
    Method method = class_getInstanceMethod(object_getClass(client), sel);
    return method && method_getImplementation(method) != (IMP)ShimMissing;
}

static BOOL FMInterpretEvent(id<FMTextReceiver> client, NSEvent *event) {
    const NSUInteger controlOrCommand = (1u << 18) | (1u << 20);
    if (!client || event.type != NSEventTypeKeyDown ||
        (event.modifierFlags & controlOrCommand)) return NO;

    NSString *text = event.characters;
    if (!text.length) return NO;
    unichar initial = [text characterAtIndex:0];
    SEL command = NULL;
    switch (initial) {
        case '\b': case 0x7f: command = NSSelectorFromString(@"deleteBackward:"); break;
        case '\n': case '\r': command = NSSelectorFromString(@"insertNewline:"); break;
        case '\t': command = NSSelectorFromString(@"insertTab:"); break;
        case 0xf728: command = NSSelectorFromString(@"deleteForward:"); break;
    }
    if (command) {
        if (!FMHasTextMethod(client, @selector(doCommandBySelector:))) return NO;
        [client doCommandBySelector:command];
        return YES;
    }
    if (initial < 32 || (initial >= 0xf700 && initial <= 0xf8ff)) return NO;
    if (FMHasTextMethod(client, @selector(insertText:replacementRange:))) {
        [client insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
    } else if (FMHasTextMethod(client, @selector(insertText:))) {
        [client insertText:text];
    } else return NO;
    return YES;
}

@interface NSResponder (FMTextInput)
- (void)interpretKeyEvents:(NSArray<NSEvent *> *)events;
@end
@implementation NSResponder (FMTextInput)
- (void)interpretKeyEvents:(NSArray<NSEvent *> *)events {
    for (NSEvent *event in events)
        FMInterpretEvent((id<FMTextReceiver>)self, event);
}
@end
