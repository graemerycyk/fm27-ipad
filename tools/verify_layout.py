"""Check the final signed FM27 bundle against the expected iPad layout."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import layout
import gap


def check_bindings(files, shims):
    """Resolve strong imports from embedded libraries, following public re-exports."""
    sdk = gap.IOSIndex()
    local = {p.name.split(".")[0]: p for p in files | shims}
    exports, forwards = {}, {}

    def provides(name, symbol, seen):
        if name in seen:
            return False
        p = local[name]
        if name not in exports:
            out = subprocess.check_output(["xcrun", "dyld_info", "-exports", str(p)], text=True)
            exports[name] = set(re.findall(r"^\s*0x[0-9A-Fa-f]+\s+(\S+)", out, re.M))
            deps = subprocess.check_output(["xcrun", "dyld_info", "-dependents", str(p)], text=True)
            forwards[name] = re.findall(r"^\s*re-export\s+(\S+)", deps, re.M)
        if symbol in exports[name]:
            return True
        for provider in forwards[name]:
            key = Path(provider).name.split(".")[0]
            if provider.startswith("@") and key in local:
                if provides(key, symbol, seen | {name}):
                    return True
            elif sdk.provides(provider, symbol):
                return True
        return False

    checked, missing = 0, []
    for p in sorted(files | shims):
        subprocess.run(["xcrun", "dyld_info", "-validate_only", str(p)], check=True, stdout=subprocess.DEVNULL)
        for name, symbol, weak in gap.imports(str(p)):
            if weak or name not in local:
                continue
            checked += 1
            if not provides(name, symbol, set()):
                missing.append(f"{p.name} -> {name} ({symbol[:90]})")
    ensure(not missing, f"{len(missing)} unresolved embedded imports: " + ", ".join(missing[:8]))
    print(f"Checked {checked} required imports against embedded libraries and their re-exports.")

def ensure(flag, why):
    if not flag:
        raise ValueError(why)

def optional_codec(provider, dep, headers):
    # These codecs are optional in the shipping Mac EOS SDK and absent on disk.
    if provider != "libEOSSDK-Mac-Shipping.dylib" or dep not in ("@rpath/libogg.dylib", "@rpath/libvorbis.dylib"):
        return False
    return bool(re.search(r"(?m)^\s*cmd LC_LOAD_WEAK_DYLIB\s+cmdsize \d+\s+name " +
                          re.escape(dep) + r" \(offset \d+\)", headers))

def verify(app, bid):
    app = app.resolve(strict=True)
    pl = plistlib.loads((app / 'Info.plist').read_bytes())
    ensure(pl['CFBundleIdentifier']==bid and pl['CFBundleExecutable']=='FM27', 'Wrong application identity')
    ensure(pl['UIDeviceFamily']==[2] and pl['CFBundleSupportedPlatforms']==['iPhoneOS'], 'Wrong target')
    ensure(pl['SHIMAppDelegate']=='PlayerAppDelegate' and pl['NSPrincipalClass']=='PlayerApplication', 'Missing Unity lifecycle metadata')
    ensure(pl.get('UIApplicationSceneManifest',{}).get('UIApplicationSupportsMultipleScenes')==False, 'Unexpected scene settings')
    ensure(pl['CFBundleShortVersionString']+'.'+pl['CFBundleVersion']==layout.VERSION,'Unexpected app version')
    ensure((app/'embedded.mobileprovision').is_file(),'Missing profile')
    for folder in ['Mac/Contents/Resources/Data/StreamingAssets', 'Mac/Contents/'+layout.PLUGIN+'/Resources/shared/data']:
        ensure((app/folder).is_dir(), 'Missing resources: '+folder)
    files={app/target for target in layout.COMPONENTS.values()}
    shims=set((app/'Frameworks').glob('libShim_*.dylib'))
    ensure(app/'Frameworks/libShim_AppKit.dylib' in shims,'Missing UIKit bridge')
    for p in sorted(files | shims):
        ensure(p.is_file() and not p.is_symlink() and app in p.resolve().parents, 'Missing component: '+p.name)
        ensure(subprocess.check_output(['lipo','-archs',str(p)]).strip()==b'arm64','Unexpected architecture: '+p.name)
        headers=subprocess.check_output(['otool','-l',str(p)],text=True)
        ensure(re.search(r'^\s*platform (?:IOS|2)$',headers,re.M) or 'LC_VERSION_MIN_IPHONEOS' in headers, 'Non-iOS platform: '+p.name)
        deps=subprocess.check_output(['otool','-L',str(p)],text=True).splitlines()[1:]
        for line in deps:
            dep=line.split(' (compatibility version')[0].strip()
            if dep.startswith('/System/Library/') or dep.startswith('/usr/lib/'):
                continue
            if optional_codec(p.name, dep, headers):
                continue
            path=dep.replace('@rpath/',str(app/'Frameworks')+'/').replace('@executable_path/',str(app)+'/').replace('@loader_path/',str(p.parent)+'/')
            ensure(Path(path).resolve() in files | shims, 'Unresolved dependency: '+p.name+' -> '+dep)
    ensure(set((app/'Frameworks').iterdir()) == {p for p in files if p.parent == app/'Frameworks'} | shims, 'Unexpected embedded library')
    check_bindings(files, shims)
    print(f"iPad-only package checked. {len(files)} original components, {len(shims)} compatibility libraries.")
if __name__=='__main__':
    try:
        verify(Path(sys.argv[1]),sys.argv[2])
    except (KeyError, OSError, ValueError) as exc:
        sys.exit(str(exc))
