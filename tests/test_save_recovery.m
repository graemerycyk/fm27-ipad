#define FM_SAVE_TEST 1
#import "../shim/overrides/AppKit_SaveRecovery.m"
#include <assert.h>

static BOOL denied(NSFileManager *fm, SEL cmd, NSURL *url, NSURL **out, NSError **error) {
    (void)fm;(void)cmd;(void)url;(void)out;
    *error=[NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil];
    return NO;
}
static BOOL pass(NSFileManager *fm, SEL cmd, NSURL *url, NSURL **out, NSError **error) {
    (void)fm;(void)cmd;(void)error;
    if(out)*out=url;
    return YES;
}
int main(int argc, char **argv) {
 @autoreleasepool {
    assert(argc==2);
    NSString *home=[NSString stringWithUTF8String:argv[1]];
    NSFileManager *manager=NSFileManager.defaultManager;
    NSString *root=[home stringByAppendingPathComponent:FMGameFolder];
    assert([manager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSURL *source=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"Dummy - São 12.fm"]];
    NSURL *destination=nil;
    NSError *problem=nil;
    NSMutableArray *items=[NSMutableArray array];
    for(int i=0;i<2;i++) {
        NSData *value=[[NSString stringWithFormat:@"sample-%d",i] dataUsingEncoding:NSUTF8StringEncoding];
        assert([value writeToURL:source options:NSDataWritingWithoutOverwriting error:NULL]);
        assert(FMRecoverSave(source,home,&destination,&problem) && !problem && destination);
        assert(![manager fileExistsAtPath:source.path]);
        assert([destination.lastPathComponent isEqualToString:source.lastPathComponent]);
        assert([[NSData dataWithContentsOfURL:destination] isEqual:value]);
        assert(![items containsObject:destination]);
        [items addObject:destination];
    }
    assert(!FMRecoverSave(source,home,NULL,NULL));
    assert([manager moveItemAtURL:items[0] toURL:source error:NULL]);
    assert([[NSString stringWithContentsOfURL:source encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sample-0"]);
    assert([[NSString stringWithContentsOfURL:items[1] encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sample-1"]);
    for(NSString *invalid in @[@"extra.json", @"subdirectory/x.fm", @"../x.fm", @".config.fm"]) {
        NSURL *url=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:invalid]];
        assert(!FMRecoverSave(url,home,NULL,NULL));
    }
    assert(!FMRecoverSave([NSURL URLWithString:@"https://example.invalid/test.fm"],home,NULL,NULL));
    assert(!FMRecoverSave(source,[home stringByAppendingString:@"-other"],NULL,NULL));
    NSURL *link=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"link.fm"]];
    assert([manager createSymbolicLinkAtURL:link withDestinationURL:source error:NULL]);
    assert(!FMRecoverSave(link,home,NULL,NULL));
    NSURL *directory=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"dir.fm"] isDirectory:NO];
    assert([manager createDirectoryAtURL:directory withIntermediateDirectories:NO attributes:nil error:NULL]);
    assert(!FMRecoverSave(directory,home,NULL,NULL));
    NSURL *hard=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"hard.fm"]];
    assert([manager linkItemAtURL:source toURL:hard error:NULL]);
    assert(!FMRecoverSave(hard,home,NULL,NULL));
    assert([manager fileExistsAtPath:source.path] && [manager fileExistsAtPath:hard.path]);
    FMOriginalTrash=denied;
    assert(!FMTrash(manager,NULL,source,NULL,&problem) && problem.code==NSFileWriteNoPermissionError);
    FMOriginalTrash=pass;
    assert(FMTrash(manager,NULL,source,&destination,NULL) && [destination isEqual:source]);
    FMInstallSaveRecovery(); // Guard against double installation. FMOriginalTrash already set.
    assert(FMOriginalTrash==pass);
    puts("Private recovery, no overwrite, restoration, scope, links and native result checks passed.");
 }
 return 0;
}
