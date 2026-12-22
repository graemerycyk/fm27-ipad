#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>

// Mirror only the event properties used by the production interpreter.
enum { NSEventTypeKeyDown = 10, NSEventTypeKeyUp = 11 };
@interface NSEvent : NSObject
@property NSUInteger type, modifierFlags;
@property(copy) NSString *characters;
@end
@implementation NSEvent
@end
static id ShimMissing(id self, SEL sel, ...) { (void)self; (void)sel; return nil; }
@interface NSResponder : NSObject
@end
@implementation NSResponder
+ (BOOL)resolveInstanceMethod:(SEL)sel {
    if (sel == @selector(insertText:replacementRange:))
        return class_addMethod(self, sel, (IMP)ShimMissing, "@@:");
    return [super resolveInstanceMethod:sel];
}
@end

#include "FMTextInput.inc"

@interface LegacyClient : NSResponder
@property(nonatomic,strong) NSMutableString *value;
@property NSInteger legacy, modern, commands;
@end
@implementation LegacyClient
- (instancetype)init {
    if ((self=[super init])) _value=[NSMutableString new];
    return self;
}
- (void)insertText:(NSString *)s { self.legacy++; [self.value appendString:s]; }
@end

@interface TestUnicodeInputView : LegacyClient
@end
@implementation TestUnicodeInputView
- (void)insertText:(NSString *)s replacementRange:(NSRange)r {
    assert(r.location==NSNotFound && r.length==0);
    self.modern++;
    [self.value appendString:s];
}
- (void)doCommandBySelector:(SEL)sel {
    self.commands++;
    if (sel == NSSelectorFromString(@"deleteBackward:") && self.value.length)
        [self.value deleteCharactersInRange:[self.value rangeOfComposedCharacterSequenceAtIndex:self.value.length-1]];
}
@end
@interface TestPlayerWindowView : TestUnicodeInputView
@end
@implementation TestPlayerWindowView
@end

static NSEvent *makeEvent(NSString *s, NSUInteger type, NSUInteger flags) {
    NSEvent *event=[NSEvent new];
    event.type=type; event.modifierFlags=flags; event.characters=s;
    return event;
}
static void typeString(NSResponder *view, NSString *s) {
    [s enumerateSubstringsInRange:NSMakeRange(0,s.length)
                         options:NSStringEnumerationByComposedCharacterSequences
                      usingBlock:^(NSString *part,NSRange r,NSRange enc,BOOL *stop){
        (void)r; (void)enc; (void)stop;
        [view interpretKeyEvents:@[makeEvent(part,10,0),makeEvent(part,11,0)]];
    }];
}

int main(void) {
    @autoreleasepool {
        TestPlayerWindowView *view=[TestPlayerWindowView new];
        NSString *label=@"FM27 - São 01_aa";
        typeString(view,label);
        assert([view.value isEqual:label] && view.modern==(NSInteger)label.length && !view.legacy);
        typeString(view,@"e\u0301⚽️");
        typeString(view,@"\x7f\b");
        assert(view.commands==2 && [view.value isEqual:label]);
        [view interpretKeyEvents:@[makeEvent(@"B",10,1u<<17),makeEvent(@"c",10,1u<<20),
                                   makeEvent(@"x",10,1u<<18),makeEvent(@"",10,0),
                                   makeEvent(@"\uf702",10,0),makeEvent(@"a",12,0)]];
        assert([view.value isEqual:[label stringByAppendingString:@"B"]]);
        typeString(view,@"\t\r");
        assert(view.commands==4);
        LegacyClient *legacy=[LegacyClient new];
        typeString(legacy,@"ABC");
        assert([legacy.value isEqual:@"ABC"] && legacy.legacy==3);
        assert(!FMInterpretEvent(nil,makeEvent(@"a",10,0)));
        assert(!FMInterpretEvent((id)[NSResponder new],makeEvent(@"a",10,0)));
        puts("Unity responder text, repeated letters, key-up, Unicode, deletion, shortcuts and fallback passed.");
    }
    return 0;
}
