#!/usr/bin/env python3
"""Regenerate the native iOS app project without third-party project tooling.

Run on macOS from any directory. The committed project needs no regeneration
for a normal build. The paths intentionally share Android's C++ and film data.
The existing local Xcode team and bundle identifier survive regeneration.
"""
from pathlib import Path
from xml.etree import ElementTree as XML
import hashlib
import json
import os
import plistlib
import subprocess

HERE = Path(__file__).resolve().parent
APP = HERE.parent / "app" / "src" / "main"
ASSETS = APP / "assets"
ART = APP / "res" / "drawable-nodpi"
NAME = "iCyanFilm"
PROJECT = HERE / (NAME + ".xcodeproj")
ICONS = HERE / "Assets.xcassets"
FONT_FILES = sorted((ASSETS / "fonts").glob("*.ttf"))
FILMS = sorted(ASSETS.glob("film*.lut"))
IMAGES = [ART / ("wanderer_" + key + ".png") for key in ["day", "night"]]
FILES = [file for folder in ("Engine", "ProjectKit", "UI")
         for file in sorted((HERE / folder).rglob("*.swift"))]
WIFI = [APP/"cpp/nikon_wifi", APP/"cpp/camera_wifi"]
FILES += [HERE/"Engine/FilmBridge.cpp", *(path.with_suffix(".cpp") for path in WIFI)]
RESOURCES = [ICONS, ASSETS/"demo.jpg", ASSETS/"releases.json", *IMAGES, *FILMS, *FONT_FILES, *sorted(ASSETS.glob("*.txt"))]
CAMERA = HERE.parent/"third_party/camera"
RESOURCES += [HERE.parent/"LICENSE.txt", CAMERA/"LICENSE-httplib.txt", CAMERA/"LICENSE-json.txt"]
HEADERS = [HERE / "Engine/FilmBridge.h", *(path.with_suffix(".h") for path in WIFI)]
assert len(FILMS) == 72 and all(f.stat().st_size == 48**3 * 6 for f in FILMS)
assert FONT_FILES and (APP/"cpp/process.cpp").is_file()
assert len({file.name for file in RESOURCES}) == len(RESOURCES)
assert all(file.is_file() for file in FILES+RESOURCES[1:]+HEADERS)

def info_and_icons():
    # Xcode's universal 1024 icon format is available starting with iOS 16.
    source = IMAGES[1]
    slot = ICONS/"AppIcon.appiconset"
    slot.mkdir(parents=True, exist_ok=True)
    icon = slot/"Icon.png"
    if not icon.exists() or source.stat().st_mtime > icon.stat().st_mtime:
        subprocess.run(["sips","-z","1024","1024",str(source),"--out",str(icon)],
                       stdout=subprocess.DEVNULL,check=True)
    ihdr = icon.read_bytes()[:26]
    assert ihdr[:8] == b"\x89PNG\r\n\x1a\n"
    assert int.from_bytes(ihdr[16:20],"big") == int.from_bytes(ihdr[20:24],"big") == 1024
    assert ihdr[25] in [0,2], "The app icon must not contain an alpha channel"
    metadata = {"info":{"author":"xcode","version":1}}
    (ICONS/"Contents.json").write_text(json.dumps(metadata,indent=2)+"\n")
    metadata["images"] = [{"filename":icon.name,"idiom":"universal","platform":"ios","size":"1024x1024"}]
    (slot/"Contents.json").write_text(json.dumps(metadata,indent=2)+"\n")
    # SpringBoard draws the launch background before SwiftUI can read preferences.
    paper = ICONS/"LaunchPaper.colorset"
    paper.mkdir(exist_ok=True)
    entries = []
    for mode, rgb in [("any", ("1.000","0.987","0.969")), ("dark", ("0.043","0.081","0.089"))]:
        components = dict(zip(("red","green","blue"), rgb), alpha="1.000")
        entry = {"idiom":"universal","color":{"color-space":"srgb","components":components}}
        if mode == "dark":
            entry["appearances"] = [{"appearance":"luminosity","value":"dark"}]
        entries.append(entry)
    (paper/"Contents.json").write_text(json.dumps({"info":metadata["info"],"colors":entries},indent=2)+"\n")
    walker = ICONS/"LaunchWalker.imageset"
    walker.mkdir(exist_ok=True)
    variants = []
    for index, mode in enumerate(["day","night"]):
        for factor in (1,2,3):
            image = {"idiom":"universal","filename":f"{mode}@{factor}x.png","scale":f"{factor}x"}
            if index:
                image["appearances"] = entries[index]["appearances"]
            variants.append(image)
    subprocess.run(["xcrun","swift",str(HERE/"LaunchAssets.swift"),str(ART),str(ICONS)],check=True)
    (walker/"Contents.json").write_text(json.dumps({"info":metadata["info"],"images":variants},indent=2)+"\n")
    rotations = ["UIInterfaceOrientation" + n for n in ["Portrait","LandscapeLeft","LandscapeRight"]]
    plist = {
        "CFBundleDevelopmentRegion":"$(DEVELOPMENT_LANGUAGE)",
        "CFBundleDisplayName":"青遇光影",
        "CFBundleExecutable":"$(EXECUTABLE_NAME)",
        "CFBundleIdentifier":"$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleInfoDictionaryVersion":"6.0",
        "CFBundleName":"$(PRODUCT_NAME)",
        "CFBundlePackageType":"APPL",
        "CFBundleShortVersionString":"$(MARKETING_VERSION)",
        "CFBundleVersion":"$(CURRENT_PROJECT_VERSION)",
        "LSRequiresIPhoneOS":True,
        "NSMotionUsageDescription":"仅在实时取景期间判断手机握持方向，让拍摄参数和按钮随手机转正。方向数据不会保存或上传。",
        "NSLocalNetworkUsageDescription":"在当前 Wi-Fi 下连接或重新连接你已选过的相机，用于实时取景、遥控拍照、浏览、下载和管理机身照片。",
        "NSAppTransportSecurity":{"NSAllowsLocalNetworking":True},
        "NSPhotoLibraryUsageDescription":"选取你要在青遇光影中编辑、拼接或拆分的照片。图像在本机处理。",
        "NSPhotoLibraryAddUsageDescription":"把你确认导出的成片保存到系统照片图库。",
        "UIAppFonts":[p.name for p in FONT_FILES],
        "UILaunchScreen":{"UIColorName":"LaunchPaper","UIImageName":"LaunchWalker","UIImageRespectsSafeAreaInsets":False},
        "UIApplicationSceneManifest":{"UIApplicationSupportsMultipleScenes":False},
        "UISupportedInterfaceOrientations":rotations,
        "UISupportedInterfaceOrientations~ipad":rotations + ["UIInterfaceOrientationPortraitUpsideDown"],
        "UIApplicationSupportsIndirectInputEvents":True,
        "UIRequiresPersistentWiFi":False
    }
    (HERE/"Info.plist").write_bytes(plistlib.dumps(plist))

# Xcode's OpenStep property list uses 24 hex-digit object references.
def key(value):
    return hashlib.sha256(value.encode()).hexdigest()[:24].upper()

def emit(value, depth=0):
    tabs = "\t"*depth
    if isinstance(value,dict):
        lines = ["\t"+tabs+emit(k)+" = "+emit(v,depth+1)+";" for k,v in value.items()]
        return "{\n"+"\n".join(lines)+"\n"+tabs+"}"
    if isinstance(value,list):
        return "("+", ".join(emit(item,depth) for item in value)+")"
    if isinstance(value,int):
        return str(value)
    if value.isalnum() or value.replace("_","").isalnum():
        return value
    return json.dumps(value,ensure_ascii=False)

def local_settings():
    pbx = PROJECT / "project.pbxproj"
    if not pbx.exists():
        return {}
    content = subprocess.check_output(["plutil","-convert","json","-o","-",str(pbx)])
    objects = json.loads(content)["objects"]
    for obj in objects.values():
        if obj.get("isa") == "PBXNativeTarget" and obj["name"] == NAME:
            ids = objects[obj["buildConfigurationList"]]["buildConfigurations"]
            settings = {}
            for uid in ids:
                item = objects[uid]
                options = item["buildSettings"]
                settings[item["name"]] = {key: options[key] for key in
                    ("DEVELOPMENT_TEAM","PRODUCT_BUNDLE_IDENTIFIER") if key in options}
            return settings
    return {}

def generate():
    local = local_settings()
    info_and_icons()
    objects = {}
    def add(label,kind,**attrs):
        uid = key(label)
        assert uid not in objects, label
        objects[uid] = dict(isa=kind,**attrs)
        return uid
    def configs(group,settings):
        variants = []
        for name in ("Debug","Release"):
            options = settings.copy()
            if group == "target":
                options.update(local.get(name, {}))
            if group == "project":
                options.update({
                    "DEBUG_INFORMATION_FORMAT":"dwarf" if name=="Debug" else "dwarf-with-dsym",
                    "SWIFT_OPTIMIZATION_LEVEL":"-Onone" if name=="Debug" else "-O",
                    "GCC_OPTIMIZATION_LEVEL":"0" if name=="Debug" else "3",
                })
                if name=="Debug":
                    options.update(ONLY_ACTIVE_ARCH="YES", ENABLE_TESTABILITY="YES",
                                   SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG $(inherited)")
                else:
                    options["SWIFT_COMPILATION_MODE"]="wholemodule"
            variants.append(add(group + name,"XCBuildConfiguration", name=name,buildSettings=options))
        return add(group+" configs","XCConfigurationList",buildConfigurations=variants,
                   defaultConfigurationIsVisible=0,defaultConfigurationName="Release")
    def ref(file):
        ext = {".swift":"sourcecode.swift",".cpp":"sourcecode.cpp.cpp",".h":"sourcecode.c.h",
               ".plist":"text.plist.xml",".xcassets":"folder.assetcatalog",".jpg":"image.jpeg",
               ".png":"image.png",".json":"text.json",".txt":"text",".ttf":"file",".lut":"file"}
        path = os.path.relpath(file,HERE)
        return add("ref:"+path,"PBXFileReference",name=file.name,path=path,
                   sourceTree="<group>",lastKnownFileType=ext[file.suffix])
    def group(name,items):
        return add("group:"+name,"PBXGroup",name=name,children=items,sourceTree="<group>")
    def phase(kind, refs):
        buildfiles = []
        for item in refs:
            opts = {"fileRef":item}
            if objects[item].get("name") == "FilmBridge.cpp":
                opts["settings"] = {"COMPILER_FLAGS":"-O3"}
            buildfiles.append(add("file:"+item,"PBXBuildFile",**opts))
        return add("phase:"+kind,"PBX"+kind+"BuildPhase",files=buildfiles,
                   buildActionMask=2147483647,runOnlyForDeploymentPostprocessing=0)

    mainsettings = configs("project",{
        "CLANG_CXX_LANGUAGE_STANDARD":"c++17","CLANG_CXX_LIBRARY":"libc++",
        "CLANG_ENABLE_MODULES":"YES","CLANG_ENABLE_OBJC_ARC":"YES",
        "GCC_ENABLE_CPP_EXCEPTIONS":"YES","IPHONEOS_DEPLOYMENT_TARGET":"16.0",
        "SDKROOT":"iphoneos","SWIFT_VERSION":"5.0","ALWAYS_SEARCH_USER_PATHS":"NO"
    })
    targetsettings = configs("target",{
        "ASSETCATALOG_COMPILER_APPICON_NAME":"AppIcon",
        "CODE_SIGN_STYLE":"Automatic","CURRENT_PROJECT_VERSION":"73",
        "GENERATE_INFOPLIST_FILE":"NO","INFOPLIST_FILE":"Info.plist",
        "LD_RUNPATH_SEARCH_PATHS":["$(inherited)","@executable_path/Frameworks"],
        "MARKETING_VERSION":"7.2","PRODUCT_BUNDLE_IDENTIFIER":"studio.luma.film.icyan",
        "PRODUCT_NAME":"$(TARGET_NAME)",
        "SUPPORTED_PLATFORMS":"iphoneos iphonesimulator","SUPPORTS_MACCATALYST":"NO",
        "HEADER_SEARCH_PATHS":["$(inherited)","$(SRCROOT)/../app/src/main/cpp"],
        "SWIFT_OBJC_BRIDGING_HEADER":"Engine/FilmBridge.h","TARGETED_DEVICE_FAMILY":"1,2"
    })
    sources = list(map(ref,FILES))
    resources = list(map(ref,RESOURCES))
    frameworks = []
    for name in ["CoreGraphics","CoreImage","CoreText","ImageIO","Vision","Accelerate",
                 "Photos","PhotosUI","SwiftUI","UIKit","UniformTypeIdentifiers","CoreVideo"]:
        frameworks.append(add("SDK:"+name,"PBXFileReference",
            name=name+".framework",lastKnownFileType="wrapper.framework",
            path="System/Library/Frameworks/"+name+".framework",sourceTree="SDKROOT"))
    product = add("app","PBXFileReference",explicitFileType="wrapper.application",includeInIndex=0,
                  path=NAME+".app",sourceTree="BUILT_PRODUCTS_DIR")
    productset = group("Products",[product])
    root = group(NAME,[group("Sources",sources+list(map(ref,HEADERS))),group("Resources",resources),
                       ref(HERE/"Info.plist"),group("Frameworks",frameworks),productset])
    target = add("target","PBXNativeTarget",buildConfigurationList=targetsettings,
                 buildPhases=[phase("Sources",sources),phase("Frameworks",frameworks),
                              phase("Resources",resources)],
                 buildRules=[],dependencies=[],name=NAME,productName=NAME,productReference=product,
                 productType="com.apple.product-type.application")
    project = add("project","PBXProject",attributes={
        "BuildIndependentTargetsInParallel":"YES","LastSwiftUpdateCheck":"1540","LastUpgradeCheck":"1540",
        "TargetAttributes":{target:{"CreatedOnToolsVersion":"15.4","ProvisioningStyle":"Automatic"}}},
        buildConfigurationList=mainsettings,compatibilityVersion="Xcode 14.0",developmentRegion="zh-Hans",
        hasScannedForEncodings=0,knownRegions=["zh-Hans","en","Base"],mainGroup=root,
        productRefGroup=productset,projectDirPath="",projectRoot="",targets=[target])
    PROJECT.mkdir(exist_ok=True)
    pbx = PROJECT/"project.pbxproj"
    doc = dict(archiveVersion=1, classes={}, objectVersion=56, objects=objects,rootObject=project)
    pbx.write_text("// !$*UTF8*$!\n"+emit(doc)+"\n")
    scheme(target)
    subprocess.run(["plutil","-lint",str(pbx),str(HERE/"Info.plist")],check=True)
    print(f"{NAME}: {len(FILES)} sources, {len(FILMS)} LUTs, {len(FONT_FILES)} fonts.")

def scheme(uid):
    directory = PROJECT/"xcshareddata/xcschemes"
    directory.mkdir(parents=True,exist_ok=True)
    reference = f'''<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid}"
            BuildableName="{NAME}.app" BlueprintName="{NAME}" ReferencedContainer="container:{PROJECT.name}"/>'''
    runnable = f'<BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable>'
    debug = 'selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB"'
    xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1540" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
        {reference}
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" {debug} shouldUseLaunchSchemeArgsEnv="YES"><Testables/></TestAction>
  <LaunchAction buildConfiguration="Debug" {debug} launchStyle="0" useCustomWorkingDirectory="NO"
      ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES">
    {runnable}
  </LaunchAction>
  <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO">
    {runnable}
  </ProfileAction>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
    XML.fromstring(xml)
    (directory/(NAME+".xcscheme")).write_text(xml)

if __name__=="__main__":
    generate()
