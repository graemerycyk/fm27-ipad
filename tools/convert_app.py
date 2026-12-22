#!/usr/bin/env python3
"""Turn a macOS arm64 .app into a signed iOS .app that runs the same binaries.

Internal helper for build.sh. Output, profile and signing inputs are private.

1. Copies the Mac app into <out.app>/Mac/Contents (layout kept), puts the main executable
   at the bundle root and rewrites @executable_path/../ to @executable_path/Mac/Contents/.
2. Thins every Mach-O to arm64 and retags it as iOS.
3. For every system library the binaries link: keep the iOS library when it exports
   everything used; otherwise link a generated shim (Frameworks/libShim_<Name>.dylib)
   that re-exports the iOS library and adds logging stubs for what iOS lacks.
   Hand-written code in shim/overrides/<Name>.m and <Name>_*.m is compiled into that
   library's shim and replaces generated stubs (AppKit.m is the UIKit-backed AppKit).
4. Writes Info.plist (Mac keys + iOS keys), signs everything.
"""
import json, argparse, os, plistlib, re, shutil, subprocess, sys
from pathlib import Path
from collections import defaultdict

MAC_ROOT = "Mac"
# C globals (constants) by Apple naming convention; any other plain symbol is a function.
UNITY_STRINGS = r"NSAccessibility\w+(?:Role|Subrole)$|AVCaptureSessionPreset\w+$"
DATA_NAME = re.compile(r"^_(k[A-Z_]|NS\w*(Notification|ColorSpace|PboardType|PasteboardType\w*|Key|RunLoopMode)$|NS\w*Hint\w*|NSFontWeight|NSApp$|" + UNITY_STRINGS + ")")
# Data symbols that are NSString/CFStringRef constants; other data stubs are zero-filled.
STRING_CONSTANT = re.compile(r"Notification|Key|Property|Type|Name|ColorSpace|PboardType|Pasteboard|RunLoopMode|Hint|kSecOID|kCFNetwork|kCGDisplay|kTIS|" + UNITY_STRINGS)
HERE = os.path.dirname(os.path.abspath(__file__))
SHIM_DIR = os.path.join(HERE, "..", "shim")
sys.path.insert(0, HERE)
import gap, layout  # noqa: E402
from macho import align_string_pool, link_burst_system

SDK = gap.SDK
MACHO_MAGICS = {b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}
# Mac libraries with no iOS counterpart that should re-export a different iOS library.
REEXPORT_INSTEAD = {"AudioUnit": "/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox",
                    "Cocoa": "@rpath/libShim_AppKit.dylib"}


def run(*cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode:
        # Avoid echoing personal file paths, signing identities or command arguments.
        name = os.path.basename(cmd[0])
        if name == "xcrun":
            name = next((t for t in cmd if t in ("clang", "dyld_info")), name)
        sys.exit(f"{name} failed (exit {r.returncode}). Check Xcode and the dedicated device build.")
    return r.stdout


def is_macho(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) in MACHO_MAGICS
    except OSError:
        return False


def ios_path(mac_path, names=None):
    """iOS install name for a macOS library path (some, like IOKit, keep Versions/A on iOS)."""
    if names is not None and mac_path in names:
        return mac_path
    return re.sub(r"(\w+)\.framework/Versions/\w+/\1$", r"\1.framework/\1", mac_path)


def flatten_framework(fw):
    """Mac framework (Versions/A/{binary,Resources/Info.plist} + symlinks) -> iOS flat layout
    (binary and Info.plist at the root); codesign rejects the half-converted mix as ambiguous."""
    cur = os.path.join(fw, "Versions", "Current")
    if not os.path.isdir(cur):
        return
    real = os.path.realpath(cur)
    if Path(real).parent != Path(fw) / "Versions" or Path(fw).is_symlink():
        sys.exit("Unexpected framework layout. Use a stock installation.")
    for n in os.listdir(fw):
        if os.path.islink(os.path.join(fw, n)):
            os.remove(os.path.join(fw, n))
    for n in os.listdir(real):
        shutil.move(os.path.join(real, n), os.path.join(fw, n))
    shutil.rmtree(os.path.join(fw, "Versions"))
    plist = os.path.join(fw, "Resources", "Info.plist")
    if os.path.exists(plist):
        shutil.move(plist, os.path.join(fw, "Info.plist"))
    shutil.rmtree(os.path.join(fw, "_CodeSignature"), ignore_errors=True)


def lib_name(path):
    return os.path.basename(path).split(".")[0]


def dependents(binary):
    out = run("xcrun", "dyld_info", "-arch", "arm64", "-dependents", binary)
    out = out.split("-rpaths:",1)[0]
    paths = re.findall(r"^[ \t]+(?:\S+[ \t]+)?([/@]\S+)$", out, re.M)
    return [p for p in paths if p.startswith(("/System/", "/usr/lib/", "@"))]  # skip rpath lines


def classify(symbols_by_lib):
    """{(macpath, sym): kind} using the real macOS libraries."""
    tool = os.path.join(TMP, "macinfo")
    if not os.path.exists(tool):
        run("xcrun", "-sdk", "macosx", "clang", "-fobjc-arc", "-framework", "Foundation",
            os.path.join(HERE, "macinfo.m"), "-o", tool)
    lines = [f"{lib} {sym}" for lib, syms in symbols_by_lib.items() for sym in sorted(syms)]
    out = run(tool, input="\n".join(lines) + "\n")
    kinds, result = {}, out.splitlines()
    if len(result) != len(lines):
        sys.exit("Incomplete symbol list from macinfo.")
    i = 0
    for lib, syms in symbols_by_lib.items():
        for sym in sorted(syms):
            kind = result[i].split(" ", 1)[1]
            i += 1
            # macinfo's executable-page test can't see into the shared cache (reports
            # everything as data), so functions vs data comes from Apple's naming rules.
            if not kind.startswith("class"):
                kind = "data" if DATA_NAME.search(sym) else "func"
            kinds[(lib, sym)] = kind
    return kinds


def linkable_owner(idx, sym):
    """A public iOS library (framework or /usr/lib/*.dylib) that provides sym, or None."""
    cands = [n for n in idx.names if (".framework/" in n and "/PrivateFrameworks/" not in n and "/SubFrameworks/" not in n)
             or re.fullmatch(r"/usr/lib/[^/]+\.dylib", n)]
    hits = [n for n in cands if sym in idx.owners and idx.owners[sym] & idx.tree(n)]
    return min(hits, key=lambda n: (len(n), n)) if hits else None


def overrides(name):
    d = os.path.join(SHIM_DIR, "overrides")
    return sorted(os.path.join(d, f) for f in os.listdir(d)
                  if f == f"{name}.m" or (f.startswith(f"{name}_") and f.endswith(".m")))


def handwritten(name):
    """(classes, symbols) defined by the hand-written override sources for a library."""
    classes, syms = {}, set()
    for src in overrides(name):
        classes.update(re.findall(r"@interface (\w+) : (\w+)", open(src).read()))
        obj = os.path.join(TMP, os.path.basename(src) + ".o")
        run("xcrun", "-sdk", "iphoneos", "clang", "-fobjc-arc", "-target", "arm64-apple-ios17.0", "-mcpu=apple-a12", "-c", src, "-o", obj)
        syms |= set(run("nm", "-gUj", obj).split())
    return classes, syms


def gen_stub_source(name, items, kinds, skip_classes):
    """Objective-C source with one stub per missing symbol."""
    out = ['#import <Foundation/Foundation.h>', '#import <objc/runtime.h>',
           'static id ShimStubIMP(id self, SEL _cmd, ...) { return nil; }',
           'static id ShimStubInit(id self, SEL _cmd, ...) { return self; }',
           'static BOOL ShimStubResolve(Class c, SEL s, BOOL meta) {',
           '    NSLog(@"SHIM MISSING %c[%@ %@]", meta ? \'+\' : \'-\', NSStringFromClass(c), NSStringFromSelector(s));',
           '    BOOL init = !meta && [NSStringFromSelector(s) hasPrefix:@"init"];',
           '    class_addMethod(meta ? object_getClass(c) : c, s, (IMP)(init ? ShimStubInit : ShimStubIMP), "@@:"); return YES; }']
    classes = {}
    for i, sym in enumerate(sorted(items)):
        kind = kinds.get(sym, "func")
        if sym.startswith("_OBJC_METACLASS_$_") or sym.startswith("_OBJC_EHTYPE_$_"):
            continue  # emitted with the class
        if sym.startswith("_OBJC_CLASS_$_"):
            cls = sym[len("_OBJC_CLASS_$_"):]
            if cls not in skip_classes:
                classes[cls] = kind.split()[1] if kind.startswith("class ") else "NSObject"
            continue
        if kind == "data" and STRING_CONSTANT.search(sym):
            literal = "public.utf8-plain-text" if sym == "_NSPasteboardTypeString" else sym[1:]
            out.append(f'__attribute__((visibility("default"))) NSString *shim_d{i} __asm__("{sym}") = @"{literal}";')
        elif kind == "data":  # numbers/ports/structs: zero (e.g. kIOMasterPortDefault = MACH_PORT_NULL = default)
            out.append(f'__attribute__((visibility("default"))) char shim_d{i}[64] __asm__("{sym}") = {{0}};')
        else:
            out.append(f'__attribute__((visibility("default"))) void *shim_f{i}(void) __asm__("{sym}");')
            out.append(f'void *shim_f{i}(void) {{ static int n; if (!n++) NSLog(@"SHIM STUB {name} {sym[1:]}"); return 0; }}')
    # Classes, superclasses first (only when the superclass is also generated here).
    # Re-declare hand-written classes (superclasses first) so generated subclasses compile.
    declared = {"NSObject", "NSProxy"}
    def declare(cls):
        if cls in declared or cls not in skip_classes or not cls.startswith("NS"):  # AppKit classes only
            return
        declare(skip_classes[cls])
        declared.add(cls)
        out.append(f"@interface {cls} : {skip_classes[cls]} @end")
    for cls in skip_classes:
        declare(cls)
    done = set(skip_classes)
    def emit(cls):
        if cls in done:
            return
        sup = classes[cls]
        if sup in classes:
            emit(sup)
        elif sup not in done and not hasattr_foundation(sup):
            sup = "NSObject"
        done.add(cls)
        out.append(f'__attribute__((visibility("default"))) @interface {cls} : {sup} @end')
        out.append(f'@implementation {cls}\n+ (BOOL)resolveInstanceMethod:(SEL)s {{ return [super resolveInstanceMethod:s] || ShimStubResolve(self, s, NO); }}'
                   f'\n+ (BOOL)resolveClassMethod:(SEL)s {{ return [super resolveClassMethod:s] || ShimStubResolve(self, s, YES); }}\n@end')
    for cls in list(classes):
        emit(cls)
    return "\n".join(out) + "\n"


def hasattr_foundation(cls):
    return cls in ("NSObject", "NSProxy")


def validate_staging(contents):
    """Only stock, self-contained files and relative framework links are expected."""
    root = contents.resolve(strict=True)
    for path in root.rglob("*"):
        if path.is_symlink():
            try:
                resolved = path.resolve(strict=True)
                relative = not os.path.isabs(os.readlink(path))
            except (OSError, RuntimeError):
                sys.exit("Broken link in Mac app. Use a stock installation.")
            if not relative or root not in resolved.parents or path in resolved.parents:
                sys.exit("Unexpected link in Mac app. Use a stock installation.")


def main():
    global TMP
    ap = argparse.ArgumentParser()
    ap.add_argument("mac_app"); ap.add_argument("out_app"); ap.add_argument("bundle_id")
    ap.add_argument("--profile", required=True)
    ap.add_argument("--identity", default=os.environ.get("IDENTITY"), required="IDENTITY" not in os.environ,
                    help="signing identity from the local development build")
    ap.add_argument("--team", default=os.environ.get("TEAM"), required="TEAM" not in os.environ,
                    help="Apple developer Team ID (or env TEAM)")
    ap.add_argument("--inventory", required=True, help="Verified original ARM64 component hashes")
    a = ap.parse_args()
    out = os.path.abspath(a.out_app)
    TMP = os.path.dirname(out)
    exe = "FM27"
    check = json.loads(Path(a.inventory).read_text())
    if set(check) != set(layout.COMPONENTS):
        sys.exit("Incomplete FM27 component inventory.")
    mac_plist, machos = layout.stage(Path(a.mac_app)/"Contents", out, TMP, check)
    validate_staging(Path(out))
    if any(p.is_symlink() for p in Path(out).rglob("*")):
        sys.exit("Unexpected link in FM27 staging.")
    print(f"Staged {len(machos)} native components.")

    # 2. Thin + retag
    sdk_version = run("xcrun", "--sdk", "iphoneos", "--show-sdk-version").strip()
    for m in machos:
        if "arm64" not in run("lipo", "-archs", m).split():
            sys.exit("The app contains a component without arm64 support.")
        if len(run("lipo", "-archs", m).split()) > 1:
            run("lipo", "-thin", "arm64", m, "-output", m)
        run("vtool", "-set-build-version", "ios", "17.0", sdk_version, "-replace", "-output", m, m)
        if Path(m).name == "lib_burst_generated.bundle":
            link_burst_system(m)
        if align_string_pool(m):  # before dependency analysis, which can't read misaligned files
            print(f"aligned LINKEDIT string pool: {os.path.relpath(m, out)}")

    # 3. Gap analysis across all binaries
    idx = gap.IOSIndex()
    ios_names = idx.names
    missing = defaultdict(set)          # mac lib path -> symbols iOS lacks entirely (stubbed)
    foreign = defaultdict(set)          # mac lib path -> iOS libs to re-export for symbols that moved
    def target_of(p):
        t = REEXPORT_INSTEAD.get(lib_name(p)) or ios_path(p, ios_names)
        return t if t in ios_names or t.startswith("@rpath/") else None
    deps = {m: dependents(m) for m in machos}
    by_name = {}
    for m in machos:
        for dep in deps[m]:
            if dep.startswith("/"):
                by_name[lib_name(dep)] = dep
        for lib, sym, weak in gap.imports(m):
            if weak or lib.startswith("<") or lib not in by_name:
                continue
            p = by_name[lib]
            t = target_of(p)
            if t and not t.startswith("@rpath/") and idx.provides(t, sym):
                continue
            home = linkable_owner(idx, sym)
            if home:
                foreign[p].add(home)
            else:
                missing[p].add(sym)
    system_libs = {d for ds in deps.values() for d in ds if d.startswith("/")}
    needs_shim = {p for p in system_libs if missing[p] or foreign[p] or not target_of(p) or lib_name(p) in REEXPORT_INSTEAD
                  or lib_name(p) in ("AppKit", "Cocoa")}
    kinds = classify({p: missing[p] for p in needs_shim if missing[p]})

    # Build shims
    needs_shim |= {p for p in system_libs if overrides(lib_name(p))}
    hand = {p: handwritten(lib_name(p)) for p in needs_shim}
    for p in sorted(needs_shim):
        missing[p] -= hand[p][1]
    shim_dir = os.path.join(TMP, "shims"); os.makedirs(shim_dir, exist_ok=True)
    order = sorted(needs_shim, key=lambda p: (lib_name(p) == "Cocoa", p))  # AppKit before Cocoa
    for p in order:
        name = lib_name(p)
        dylib = os.path.join(out, "Frameworks", f"libShim_{name}.dylib")
        src = os.path.join(shim_dir, f"Shim_{name}.m")
        open(src, "w").write(gen_stub_source(name, missing[p], {s: kinds[(p, s)] for s in missing[p]},
                                             hand[p][0]))
        srcs = [src] + overrides(name)
        cmd = ["xcrun", "-sdk", "iphoneos", "clang", "-fobjc-arc", "-target", "arm64-apple-ios17.0", "-mcpu=apple-a12",
               "-dynamiclib", "-install_name", f"@rpath/libShim_{name}.dylib", "-Wno-incompatible-library-redeclaration",
               "-framework", "Foundation", "-framework", "UIKit", "-framework", "QuartzCore", "-framework", "CoreGraphics", "-framework", "Metal", "-framework", "GameController"]
        if name == "AppKit": cmd += ["-O1"]
        if name == "CoreAudio": cmd += ["-framework", "AVFAudio", "-framework", "AudioToolbox"]
        target = target_of(p)
        for t in [target] + sorted(foreign[p] - {target}):
            if not t:
                continue
            if t.startswith("@rpath/"):
                cmd += ["-Wl,-reexport_library," + os.path.join(out, "Frameworks", os.path.basename(t))]
            elif ".framework/" in t:
                cmd += ["-F" + SDK + os.path.dirname(t.split(".framework/")[0]), "-Wl,-reexport_framework," + lib_name(t)]
            else:
                cmd += ["-Wl,-reexport_library," + SDK + re.sub(r"\.dylib$", ".tbd", t)]
        run(*cmd, *srcs, "-o", dylib)
        print(f"shim {name}: {len(missing[p])} stubs, re-exports {[target] + sorted(foreign[p] - {target})}")

    # Rewrite load commands
    main_exe = os.path.join(out, exe)
    for m in machos:
        changes = []
        for dep in deps[m]:
            mapped = layout.local_dylib(dep)
            if mapped:
                if mapped != dep:
                    changes += ["-change", dep, mapped]
            elif dep in needs_shim:
                changes += ["-change", dep, f"@rpath/libShim_{lib_name(dep)}.dylib"]
            elif dep.startswith("/System/") and ios_path(dep, ios_names) != dep:
                changes += ["-change", dep, ios_path(dep, ios_names)]
            elif dep.startswith("@executable_path/../Frameworks/"):
                changes += ["-change", dep, ios_path(dep).replace("@executable_path/../Frameworks/", "@executable_path/Frameworks/")]
            elif not dep.startswith("/") and ios_path(dep) != dep:  # app frameworks, flattened above
                changes += ["-change", dep, ios_path(dep)]
            elif dep.startswith("@executable_path/../"):
                changes += ["-change", dep, dep.replace("@executable_path/../", f"@executable_path/{MAC_ROOT}/Contents/")]
            elif m == main_exe and dep.startswith("@loader_path/"):  # main exe moved out of Contents/MacOS
                changes += ["-change", dep, dep.replace("@loader_path/", f"@executable_path/{MAC_ROOT}/Contents/MacOS/")]
        rpaths = re.findall(r"cmd LC_RPATH\n\s+cmdsize \d+\n\s+path (\S+)", run("otool", "-l", m))
        for rp in rpaths:
            if rp == "/usr/local/lib":
                changes += ["-delete_rpath", rp]
                continue
            new = rp.replace("@executable_path/../Frameworks", "@executable_path/Frameworks")
            if m == main_exe:
                new = new.replace("@loader_path/", f"@executable_path/{MAC_ROOT}/Contents/MacOS/")
            if new != rp:
                changes += ["-rpath", rp, new]
        own = run("otool", "-D", m).splitlines()[1:]  # dylib id, if any
        if own:
            # Burst is a dylib with a .bundle extension. Its original install
            # name may refer to the build machine instead of the app.
            if Path(m).parent == Path(out) / "Frameworks":
                new_id = "@rpath/" + os.path.basename(m)
            else:
                new_id = "@executable_path/" + os.path.relpath(m, out)
            if own[0] != new_id:
                changes += ["-id", new_id]
        if (m == main_exe or deps[m]) and "@executable_path/Frameworks" not in rpaths and "@executable_path/../Frameworks" not in rpaths:
            changes += ["-add_rpath", "@executable_path/Frameworks"]
        if changes:
            run("install_name_tool", *changes, m)

    # 4. Info.plist, profile, signing
    ios = plistlib.load(open(os.path.join(SHIM_DIR, "Info-ios.plist"), "rb"))
    plist = {k: v for k, v in mac_plist.items()
             if (not k.startswith("LS") or k == "LSApplicationCategoryType") and k not in ("CFBundleIconFile", "NSMainNibFile")}
    if plist.get("LSApplicationCategoryType", "").startswith("public.app-category.") and "games" in plist["LSApplicationCategoryType"]:
        plist["GCSupportsGameMode"] = True  # iPadOS Game Mode
        # iPadOS only hands game controllers to apps that declare them (macOS doesn't care; Cyberpunk doesn't)
        plist.setdefault("GCSupportedGameControllers", [{"ProfileName": "ExtendedGamepad"}])
        plist.setdefault("GCSupportsControllerUserInteraction", True)
    plist.update(ios)
    plist.update(CFBundleDisplayName=mac_plist.get("CFBundleDisplayName") or mac_plist.get("CFBundleName") or exe)
    plist.update(CFBundleExecutable=exe, CFBundleIdentifier=a.bundle_id, SHIMMacRoot=MAC_ROOT,
                 SHIMBlockNetwork=True, MetalHudEnabled=False, SHIMControllerReplay=False,
                 SHIMAppDelegate="PlayerAppDelegate", SHIMPathRedirects={})
    plist = {k:v for k,v in plist.items() if not k.startswith(("DT","NSAppleScript","NSCamera","CFBundleDocumentTypes","BuildMachine"))}
    plist.update(CFBundleName="FM27",CFBundleDisplayName="FM27", UIDeviceFamily=[2],
        CFBundleVersion=mac_plist["CFBundleShortVersionString"].rsplit(".",1)[1],
        CFBundleShortVersionString=mac_plist["CFBundleShortVersionString"].rsplit(".",1)[0],
        UISupportedInterfaceOrientations=["UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"])
    plistlib.dump(plist, open(os.path.join(out, "Info.plist"), "wb"))
    shutil.copy(a.profile, os.path.join(out, "embedded.mobileprovision"))
    ent = os.path.join(TMP, "lab.plist")
    if not os.path.isfile(ent):
        sys.exit("No verified development entitlements.")
    libs = [p for p in (Path(out)/"Frameworks").iterdir() if p.is_file()]
    for lib in sorted(libs) + [Path(out)/"Mac/Contents/PlugIns/lib_burst_generated.bundle"]:
        run("codesign", "-f", "--timestamp=none", "-s", a.identity, str(lib))
        run("codesign", "--verify", "--strict", str(lib))
    print("Signed the embedded libraries and plug-ins. The main app will be signed after icon preparation.")


if __name__ == "__main__":
    main()
