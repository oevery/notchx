"""构建受控的 Hammerspoon 2 副本，只保留 NotchX 用到的嵌套程序。"""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
UPSTREAM = ROOT / "Vendor/Hammerspoon2"
MANIFEST = ROOT / "Config/Hammerspoon2.json"
PIN = json.loads(MANIFEST.read_text())
ENTRY = ROOT / "Automation/Entry/AutomationEntry.swift"
CHANNEL = ROOT / "App/Automation/AutomationChannel.swift"
SCRIPT = ROOT / "Automation/Builtins/NotchX.js"
PROJECT = Path("Hammerspoon 2.xcodeproj")
HELPER = Path("Contents/Helpers/NotchXAutomation.app")
SPARKLE = Path("Contents/Frameworks/Sparkle.framework")
SPARKLE_ID = "org.sparkle-project.Sparkle"
SPARKLE_BINARY = SPARKLE / "Versions/B/Sparkle"
BINARY = Path("Contents/MacOS/Hammerspoon 2")
BUILD = ROOT / "build/Automation"
LOCKFILE = PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
BLUETOOTH_USAGE = "NSBluetoothAlwaysUsageDescription"
DEPENDENCY_RESOURCES = Path("javascript-core-extras_JavaScriptCoreExtras.bundle/Contents/Resources")


def validate_source():
    if not (UPSTREAM / ".git").exists():
        raise ValueError("缺少 Hammerspoon 2，请执行 git submodule update --init Vendor/Hammerspoon2")
    url = subprocess.check_output(["git", "config", "-f", ROOT / ".gitmodules", "--get",
                                   "submodule.Vendor/Hammerspoon2.url"], text=True).strip()
    if (PIN["repository"] != url or PIN["protocol"] != 1 or PIN["bundleID"] != "app.notchx.automation"
            or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", PIN["version"])):
        raise ValueError("自动化来源、应用标识或协议版本不一致")
    revision = subprocess.check_output(["git", "-C", UPSTREAM, "rev-parse", "HEAD"], text=True).strip()
    if revision != PIN["revision"]:
        raise ValueError("Hammerspoon 2 与 Config/Hammerspoon2.json 的固定修订不一致")
    gitlink = subprocess.check_output(["git", "-C", ROOT, "ls-files", "--stage", "Vendor/Hammerspoon2"],
                                      text=True).split()
    if gitlink[:2] != ["160000", revision]:
        raise ValueError("Hammerspoon 2 子模块引用与签出的源码不一致")
    if subprocess.check_output(["git", "-C", UPSTREAM, "status", "--porcelain"]):
        raise ValueError("Hammerspoon 2 子模块有未提交改动，请保持官方源干净")
    for source in (ENTRY, CHANNEL, SCRIPT, MANIFEST, UPSTREAM / LOCKFILE, UPSTREAM / "LICENSE"):
        if not source.is_file() or source.is_symlink():
            raise ValueError(f"缺失或异常的自动化构建输入 {source.name}")
    licenses = {"Licenses/" + pin["identity"] + ".txt" for pin in json.loads((UPSTREAM / LOCKFILE).read_text())["pins"]
                if pin["identity"] != "swiftlintplugins"}
    if licenses != {name for name in PIN["resources"] if name.startswith("Licenses/")}:
        raise ValueError("自动化许可证清单与上游锁文件不符")
    for name, digest in PIN["resources"].items():
        path = Path(name)
        if (path.parent not in (Path("Licenses"), DEPENDENCY_RESOURCES)
                or not re.fullmatch(r"[0-9a-f]{64}", digest)):
            raise ValueError("自动化资源清单异常")


def overlay(source):
    """Only the staged application entry, shared transport and build configuration differ."""
    lifecycle = source / "Hammerspoon 2/Lifecycle"
    shutil.copyfile(ENTRY, lifecycle / "Hammerspoon_2App.swift")
    shutil.copyfile(CHANNEL, lifecycle / CHANNEL.name)
    project = source / PROJECT / "project.pbxproj"
    config = project.read_text()

    def change(pattern, replacement, expected):
        nonlocal config
        config, count = re.subn(pattern, replacement, config, flags=re.MULTILINE)
        if count != expected:
            raise ValueError(f"上游工程结构已变化，请复核入口适配 {pattern}")

    change(r'PRODUCT_BUNDLE_IDENTIFIER = "net\.tenshu\.Hammerspoon-2";',
           f'PRODUCT_BUNDLE_IDENTIFIER = "{PIN["bundleID"]}";', 2)
    change(r'CODE_SIGN_ENTITLEMENTS = "Hammerspoon 2/Hammerspoon 2\.entitlements";',
           'CODE_SIGN_ENTITLEMENTS = "";', 2)
    # Keep the upstream module tree and synchronized resources. Strip standalone
    # app capabilities and build phases, including the CLI, agent and XPC target.
    change(r'^\t+INFOPLIST_KEY_NS\w+UsageDescription = .*;\n', '', 26)
    change(r'^\t+ENABLE_RESOURCE_ACCESS_\w+ = YES;\n', '', 12)
    change(r'^\t+\w+ /\* (?:Generate API Documentation|Highlight TODO/FIXME) \*/,\n', '', 2)
    change(r'^\t+\w+ /\* Embed (?:XPC Services|Tools|Launch Agents) \*/,\n', '', 3)
    change(r'^\t+(?:4F947D91|4FE4C00B|4FB20C12)\w+ /\* PBXTargetDependency \*/,\n', '', 3)
    change(r'^\t+\w+ /\* (?:api\.json|hammerspoon\.d\.ts|js|ts) in Resources \*/,\n', '', 4)
    change(r'^\t+4F5C1A7E2F000000000000[2345]2 /\* PBXTargetDependency \*/,\n', '', 4)
    change(r'^\t+\w+ /\* XCRemoteSwiftPackageReference "SwiftLintPlugins" \*/,\n', '', 1)
    project.write_text(config)
    info = {"CFBundleDisplayName": "NotchX Automation", "LSUIElement": True,
            BLUETOOTH_USAGE: "NotchX uses Bluetooth to display connected devices’ battery levels."}
    (source / "Hammerspoon-2-Info.plist").write_bytes(plistlib.dumps(info))


def compile_engine(directory, mode):
    source = directory / "source"
    source.mkdir()
    archive = directory / "source.tar"
    subprocess.run(["git", "-C", UPSTREAM, "archive", "--output", archive, PIN["revision"]], check=True)
    subprocess.run(["/usr/bin/tar", "-xf", archive, "-C", source], check=True)
    overlay(source)
    # Do not leak host target overrides or signing credentials into the upstream build.
    env = {k: os.environ[k] for k in ("PATH", "HOME", "USER", "TMPDIR", "DEVELOPER_DIR", "LANG")
           if k in os.environ}
    derived = BUILD / "DerivedData"
    packages = BUILD / "Packages"
    product = derived / "Build/Products" / mode / "Hammerspoon 2.app"
    if product.exists():
        shutil.rmtree(product)
    scheme = "Release" if mode == "Release" else "Development"
    subprocess.run(["xcodebuild", "-quiet", "-project", PROJECT, "-scheme", scheme, "-configuration", mode,
                    "CLANG_ENABLE_CODE_COVERAGE=NO", "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", derived,
                    "-clonedSourcePackagesDirPath", packages, "-onlyUsePackageVersionsFromResolvedFile",
                    "-disableAutomaticPackageResolution", "ARCHS=arm64", "CODE_SIGNING_ALLOWED=NO", "ENABLE_DEBUG_DYLIB=NO",
                    "DEVELOPMENT_TEAM=", f"MARKETING_VERSION={PIN['version']}", "build"],
                   cwd=source, env=env, check=True)
    target = directory / "NotchXAutomation.app"
    subprocess.run(["/usr/bin/ditto", product, target], check=True)
    contents = target / "Contents"
    shutil.rmtree(contents / "Resources/DefaultConfig")
    # Sparkle is linked by the upstream target. Ship only the library, no installers.
    framework = target / SPARKLE
    for name in ("Autoupdate", "Updater.app", "XPCServices"):
        (framework / name).unlink()
        item = framework / "Versions/B" / name
        if item.is_dir():
            shutil.rmtree(item)
        else:
            item.unlink()
    binary = target / SPARKLE_BINARY
    if subprocess.check_output(["lipo", "-archs", binary]).split() != [b"arm64"]:
        subprocess.run(["lipo", binary, "-thin", "arm64", "-output", binary], check=True)
    resources = contents / "Resources"
    shutil.copyfile(MANIFEST, resources / MANIFEST.name)
    shutil.copyfile(SCRIPT, resources / SCRIPT.name)
    licenses = resources / "Licenses"
    licenses.mkdir()
    shutil.copyfile(source / "LICENSE", licenses / "Hammerspoon2.txt")
    for pin in json.loads((UPSTREAM / LOCKFILE).read_text())["pins"]:
        name = pin["identity"]
        if name == "swiftlintplugins":
            continue
        checkout = next((p for p in (packages / "checkouts").iterdir() if p.name.lower() == name), None)
        if not checkout or subprocess.check_output(["git", "-C", checkout, "rev-parse", "HEAD"],
                                                   text=True).strip() != pin["state"]["revision"]:
            raise ValueError(f"Swift 包与上游锁文件不一致 {name}")
        shutil.copyfile(checkout / "LICENSE", licenses / (name + ".txt"))
    for path in (framework, target):
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", path], check=True)
    return target


def validate_payload(app):
    if app.is_symlink() or not (app / "Contents/Info.plist").is_file():
        raise ValueError("缺少内置自动化程序或路径异常")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier") != PIN["bundleID"] or info.get("LSMinimumSystemVersion") != "27.0"
            or info.get("CFBundleShortVersionString") != PIN["version"]
            or {key for key in info if key.endswith("UsageDescription")} != {BLUETOOTH_USAGE}
            or info.get("CFBundleExecutable") != BINARY.name or not info.get("LSUIElement")
            or any(k.startswith("SU") or k in ("CFBundleURLTypes", "CFBundleDocumentTypes") for k in info)):
        raise ValueError("自动化引擎元信息或更新入口异常")
    resources = app / "Contents/Resources"
    for source in (MANIFEST, SCRIPT):
        if (resources / source.name).read_bytes() != source.read_bytes():
            raise ValueError(f"自动化资源不一致 {source.name}")
    scripts = {path.name: path for path in (UPSTREAM / "Hammerspoon 2").rglob("*.js")}
    if {p.name for p in resources.glob("*.js")} != {*scripts, SCRIPT.name}:
        raise ValueError("自动化脚本清单变化")
    for name, source in scripts.items():
        if (resources / name).read_bytes() != source.read_bytes():
            raise ValueError(f"引擎资源不一致 {name}")
    if (resources / "Licenses/Hammerspoon2.txt").read_bytes() != (UPSTREAM / "LICENSE").read_bytes():
        raise ValueError("Hammerspoon 2 许可不一致")
    for relative, digest in PIN["resources"].items():
        path = resources / relative
        if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError(f"自动化依赖资源或许可缺失或变化 {relative}")
    dependency_scripts = {resources / name for name in PIN["resources"] if name.endswith(".js")}
    executables = set()
    for path in app.rglob("*"):
        if path.is_symlink():
            if not path.exists() or app.resolve() not in path.resolve().parents:
                raise ValueError("自动化组件存在失效或越界链接")
        elif path.name in {"Library", "DefaultConfig", "XPCServices", "node_modules", "BundledExtensions"}:
            raise ValueError(f"辅助程序包含多余组件 {path.name}")
        elif path.suffix in {".mjs", ".cjs"} or (path.suffix == ".js" and path.parent != resources
                                                 and path not in dependency_scripts):
            raise ValueError("自动化程序包含额外脚本")
        elif path.is_file() and os.access(path, os.X_OK):
            executables.add(path.relative_to(app))
    if executables != {BINARY, SPARKLE_BINARY}:
        raise ValueError("自动化可执行组件清单不一致")


def install(destination, mode):
    validate_source()
    if (destination.parts[-4:] != ("NotchX.app", "Contents", "Helpers", "NotchXAutomation.app")
            or any(p.is_symlink() for p in (destination, *tuple(destination.parents)[:3]))):
        raise ValueError("自动化安装目录异常")
    BUILD.mkdir(parents=True, exist_ok=True)
    with (BUILD / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        cache = BUILD / mode
        stamp = cache / "inputs"
        target = cache / "NotchXAutomation.app"
        fingerprint = hashlib.sha256(subprocess.check_output(["xcodebuild", "-version"]))
        for path in (Path(__file__), MANIFEST, SCRIPT, ENTRY, CHANNEL):
            fingerprint.update(path.read_bytes())
        key = fingerprint.hexdigest()
        if not target.is_dir() or not stamp.exists() or stamp.read_text() != key:
            with tempfile.TemporaryDirectory(dir=BUILD) as temp:
                fresh = compile_engine(Path(temp), mode)
                validate_payload(fresh)
                cache.mkdir(exist_ok=True)
                stamp.unlink(missing_ok=True)
                if target.exists():
                    shutil.rmtree(target)
                fresh.rename(target)
                stamp.write_text(key)
        validate_payload(target)
        subprocess.run(["codesign", "--verify", "--strict", "--deep", target], check=True)
        with tempfile.TemporaryDirectory(dir=destination.parent) as temporary:
            staged = Path(temporary) / destination.name
            previous = Path(temporary) / "previous.app"
            subprocess.run(["/usr/bin/ditto", target, staged], check=True)
            if destination.exists():
                destination.rename(previous)
            try:
                staged.rename(destination)
            except OSError:
                if previous.exists():
                    previous.rename(destination)
                raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["Debug", "Release"])
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    install(args.destination, args.mode)
