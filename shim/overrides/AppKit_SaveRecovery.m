// Mac FM27 asks Foundation to send a confirmed deletion to Trash.
// The iPad returns NSFeatureUnsupportedError for a sandboxed Library file.
// Keep the item recoverable and out of the Load list. No permanent delete.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const FMGameFolder =
    @"Library/Application Support/Sports Interactive/Football Manager 27/games";
static NSString *const FMRecoveryLeaf = @"FM27 Removed Saves";

static NSString *FMPathAlias(NSString *path) {
    return [path hasPrefix:@"/private/var/"] ? [path substringFromIndex:8] : path;
}

static BOOL FMRecoverSave(NSURL *url, NSString *home, NSURL **result, NSError **outError) {
    if (!url || !url.isFileURL || url.baseURL || url.host.length || url.query || url.fragment ||
        url.hasDirectoryPath || ![home hasPrefix:@"/"]) return NO;
    NSString *path = url.path;
    NSString *leaf = path.lastPathComponent;
    if (!leaf.length || leaf.length<=3 || ![leaf.pathExtension.lowercaseString isEqualToString:@"fm"] ||
        [leaf hasPrefix:@"."] || [path.pathComponents containsObject:@".."] ||
        [path.pathComponents containsObject:@"."]) return NO;
    NSString *wanted = [[home stringByAppendingPathComponent:FMGameFolder] stringByAppendingPathComponent:leaf];
    if (![FMPathAlias(path) isEqualToString:FMPathAlias(wanted)]) return NO;
    const char *name=leaf.fileSystemRepresentation;
    if (!name || !*name || strchr(name,'/') || ![[NSString stringWithUTF8String:name] isEqualToString:leaf]) return NO;
    NSString *token=NSUUID.UUID.UUIDString;
    NSString *dest=[[[[home stringByAppendingPathComponent:@"Library/Application Support"]
                        stringByAppendingPathComponent:FMRecoveryLeaf] stringByAppendingPathComponent:token]
                        stringByAppendingPathComponent:leaf];
    NSURL *recovered=[NSURL fileURLWithPath:dest isDirectory:NO];
    const int mode=O_RDONLY|O_NOFOLLOW|O_DIRECTORY|O_CLOEXEC;
    int fds[8]={-1,-1,-1,-1,-1,-1,-1,-1};
    int err=0;
    BOOL made=NO, moved=NO;
    struct stat source;
    // Start at the trusted home directory. Never follow user-controlled links.
    fds[0]=open(home.fileSystemRepresentation,mode);
    if(fds[0]<0) goto done;
    const char *chain[]={"Library","Application Support","Sports Interactive","Football Manager 27","games"};
    for(int i=0;i<5;++i) {
        fds[i+1]=openat(fds[i],chain[i],mode);
        if(fds[i+1]<0) goto done;
    }
    if(fstatat(fds[5],name,&source,AT_SYMLINK_NOFOLLOW)!=0) goto done;
    if(!S_ISREG(source.st_mode) || source.st_nlink!=1) { errno=EPERM; goto done; }
    if(mkdirat(fds[2],FMRecoveryLeaf.fileSystemRepresentation,0700)!=0 && errno!=EEXIST) goto done;
    fds[6]=openat(fds[2],FMRecoveryLeaf.fileSystemRepresentation,mode);
    if(fds[6]<0) goto done;
    if(mkdirat(fds[6],token.UTF8String,0700)!=0) goto done;
    made=YES;
    fds[7]=openat(fds[6],token.UTF8String,mode);
    if(fds[7]<0) goto done;
    if(renameatx_np(fds[5],name,fds[7],name,RENAME_EXCL)!=0) goto done;
    moved=YES;
done:
    err=errno;
    if(made && !moved) (void)unlinkat(fds[6],token.UTF8String,AT_REMOVEDIR);
    for(int i=7;i>=0;--i) if(fds[i]>=0) close(fds[i]);
    if(!moved) {
        if(outError) *outError=[NSError errorWithDomain:NSPOSIXErrorDomain code:err userInfo:nil];
        return NO;
    }
    if(result) *result=recovered;
    if(outError) *outError=nil;
    return YES;
}

typedef BOOL (*FMTrashMethod)(NSFileManager *, SEL, NSURL *, NSURL **, NSError **);
static FMTrashMethod FMOriginalTrash;
static BOOL FMTrash(NSFileManager *manager, SEL action, NSURL *url, NSURL **result, NSError **error) {
    NSError *problem=nil;
    // Preserve platform behavior everywhere it is available.
    if(FMOriginalTrash(manager,action,url,result,&problem)) return YES;
    if([problem.domain isEqualToString:NSCocoaErrorDomain] && problem.code==NSFeatureUnsupportedError) {
        if(FMRecoverSave(url,NSHomeDirectory(),result,&problem)) {
            fprintf(stderr,"FM27 confirmed save moved to recovery\n");
            if(error) *error=nil;
            return YES;
        }
    }
    if(error) *error=problem;
    return NO;
}

static void FMInstallSaveRecovery(void) {
    Method method=class_getInstanceMethod(NSFileManager.class,@selector(trashItemAtURL:resultingItemURL:error:));
    if (!method || FMOriginalTrash) return;
    FMOriginalTrash=(FMTrashMethod)method_getImplementation(method);
    if(FMOriginalTrash) method_setImplementation(method,(IMP)FMTrash);
}

#ifndef FM_SAVE_TEST
__attribute__((constructor)) static void FMInstallForThisGame(void) {
    @autoreleasepool {
        if ([NSBundle.mainBundle.bundleIdentifier hasSuffix:@".fm27dev"])
            FMInstallSaveRecovery();
    }
}
#endif
