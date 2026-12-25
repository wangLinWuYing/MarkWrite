"""Read the bundle version, validate a release tag or prepare a local version bump."""
from pathlib import Path
import argparse
import plistlib
import re

info = Path(__file__).resolve().parents[1] / "源码/app/Packaging/Info.plist"
parser = argparse.ArgumentParser(description=__doc__)
operation = parser.add_mutually_exclusive_group()
operation.add_argument("--tag", help="Require vX.Y.Z matching the bundle")
operation.add_argument("--set", dest="new", help="Set a higher X.Y.Z and increment build number")
args = parser.parse_args()

def parse(value):
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value):
        raise SystemExit(f"无效版本号 {value!r}，请使用 X.Y.Z")
    return tuple(map(int, value.split(".")))

data = plistlib.loads(info.read_bytes())
version = data["CFBundleShortVersionString"]
build = data["CFBundleVersion"]
current = parse(version)
if not re.fullmatch("[1-9][0-9]*", build):
    raise SystemExit("构建号必须为正整数")
if args.tag is not None and args.tag != "v" + version:
    raise SystemExit(f"标签 {args.tag!r} 与应用版本 v{version} 不一致")
if args.new is not None:
    if parse(args.new) <= current:
        raise SystemExit(f"新版本号必须高于 {version}")
    build = str(int(build) + 1)
    raw = info.read_text()
    for key, value in [("CFBundleShortVersionString", args.new), ("CFBundleVersion", build)]:
        raw, count = re.subn(rf"(<key>{key}</key>\s*<string>)[^<]*(</string>)",
                             lambda m: m[1] + value + m[2], raw)
        if count != 1:
            raise SystemExit(f"无法唯一定位 {key}，未改动文件")
        data[key] = value
    if plistlib.loads(raw.encode()) != data:
        raise SystemExit("更新后校验失败，未改动文件")
    info.write_text(raw)
    version = args.new
print(f"v{version} (Build {build})")
