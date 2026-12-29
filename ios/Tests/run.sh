#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
dir=../.tools/check-studio
mkdir -p "$dir"
python3 - <<'PY'
import json, pathlib, plistlib
info = plistlib.loads(pathlib.Path('Info.plist').read_bytes())
assert info.get("UIUserInterfaceStyle", "Automatic") == "Automatic"
name = info["UILaunchScreen"]["UIColorName"]
asset = pathlib.Path("Assets.xcassets", name + ".colorset", "Contents.json")
appearance = {}
for spec in json.loads(asset.read_text())["colors"]:
    mode = dict((a["appearance"], a["value"]) for a in spec.get("appearances", [])).get("luminosity", "any")
    color = spec["color"]
    assert color["color-space"] == "srgb"
    appearance[mode] = tuple(float(color["components"][k]) for k in ["red", "green", "blue", "alpha"])
assert appearance["any"] == (1, .987, .969, 1)
assert appearance["dark"] == (.043, .081, .089, 1)
assert info["UILaunchScreen"]["UIImageRespectsSafeAreaInsets"] is False
art = pathlib.Path("Assets.xcassets",info["UILaunchScreen"]["UIImageName"]+".imageset")
variants = set()
for spec in json.loads((art/"Contents.json").read_text())["images"]:
    appearance = {v["appearance"]:v["value"] for v in spec.get("appearances",[])}
    mode = appearance.get("luminosity","any")
    factor = int(spec["scale"][0])
    variants.add((mode,factor))
    expected = ("night" if mode == "dark" else "day") + "@" + spec["scale"] + ".png"
    assert spec["filename"] == expected
    data = (art/expected).read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    assert data[25] == 6, "LaunchWalker requires RGBA"
    assert int.from_bytes(data[16:20],"big") == int.from_bytes(data[20:24],"big") == 120 * factor
assert variants == {(key,factor) for key in ("any","dark") for factor in (1,2,3)}
print("System launch colors and both 120pt walker appearances at three scales passed")
PY
cp ../app/src/main/assets/demo.jpg "$dir/"
cp ../app/src/main/res/drawable-nodpi/wanderer_{day,night}.png "$dir/"
ln -sfn "$PWD"/../app/src/main/assets "$dir/assets"
clang++ -mmacosx-version-min=13.0 -std=c++17 -O3 -c Engine/FilmBridge.cpp -o "$dir/film.o"
clang++ -mmacosx-version-min=13.0 -std=c++17 -O3 -c ../app/src/main/cpp/nikon_wifi.cpp -o "$dir/nikon_wifi.o"
clang++ -mmacosx-version-min=13.0 -std=c++17 -O3 -c ../app/src/main/cpp/camera_wifi.cpp -o "$dir/camera_wifi.o"
swiftc -D STUDIO_TEST -target "$(uname -m)-apple-macosx13.0" -parse-as-library -import-objc-header Engine/FilmBridge.h Engine/*.swift ProjectKit/*.swift UI/*.swift Tests/StudioChecks.swift -Xlinker "$dir/film.o" -Xlinker "$dir/nikon_wifi.o" -Xlinker "$dir/camera_wifi.o" -Xlinker -lc++ -o "$dir/check"
"$dir/check" "$dir"
