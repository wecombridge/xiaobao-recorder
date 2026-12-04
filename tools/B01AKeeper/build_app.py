"""Build a local macOS app using a stable certificate; ad-hoc signing requires explicit opt-in."""
from pathlib import Path
import json
import plistlib
import shutil
import subprocess
import argparse
import os
import re
import stat
from build_native_decoder import build_helper
from private_build_profile import load_profile

BUNDLE_ID = "org.xiaobao.recorder"


def bundle_info(bundle_identifier=BUNDLE_ID):
    return {
        "CFBundleName": "小豹录音",
        "CFBundleDisplayName": "小豹录音",
        "CFBundleExecutable": "B01AKeeper",
        "CFBundleIdentifier": bundle_identifier,
        "CFBundleIconFile": "AppIcon.icns",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "20",
        "CFBundleShortVersionString": "0.4.3",
        "LSMinimumSystemVersion": "14.0",
        "LSApplicationCategoryType": "public.app-category.utilities",
        "NSPrincipalClass": "NSApplication",
        "NSHighResolutionCapable": True,
        "NSBluetoothAlwaysUsageDescription": "连接你的小豹 B01A；仅你明确点击开始后接收设备音频。录音默认本地分段保存，结束后合并，不自动上传；云转写需另行确认。不升级固件，不登录厂商账号。",
        "NSBluetoothPeripheralUsageDescription": "连接你的小豹 B01A 并保持连接。",
    }


def signing_identity(root, requested=None, ad_hoc=False, profile_identity=None):
    """Explicit certificate > selected profile > existing private fallback file."""
    if ad_hoc and (requested is not None or profile_identity is not None):
        raise ValueError("Choose a certificate (argument/profile) or explicit ad-hoc mode, not both.")
    if ad_hoc:
        return "-"
    value=requested if requested is not None else profile_identity
    if value is None:
        try:
            fd=os.open(Path(root)/".signing-identity",os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
            try:
                info=os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or stat.S_IMODE(info.st_mode)!=0o600 or info.st_nlink!=1 or info.st_size>128:
                    raise ValueError("Signing configuration must be an owned private regular file.")
                value=os.read(fd,129).decode("ascii").strip()
            finally:
                os.close(fd)
        except (OSError,UnicodeError) as error:
            raise ValueError("Configure a stable --signing-identity fingerprint; ad-hoc signing is never an automatic fallback.") from error
    if not isinstance(value,str) or re.fullmatch(r"[0-9a-fA-F]{40}",value) is None:
        raise ValueError("Signing identity must be an exact 40-character certificate fingerprint.")
    return value.upper()


def require_available_identity(identity):
    if identity=="-":
        return
    try:
        result=subprocess.check_output(["/usr/bin/security","find-identity","-v","-p","codesigning"],text=True,stderr=subprocess.DEVNULL,timeout=15)
    except (OSError,subprocess.SubprocessError) as error:
        raise ValueError("Cannot verify the selected signing identity; unlock/confirm the keychain yourself if required.") from error
    if not any(re.match(r'\s*\d+\)\s+'+re.escape(identity)+r'\s+"',line,re.IGNORECASE) for line in result.splitlines()):
        raise ValueError("The selected signing identity is unavailable; refusing to switch certificates or fall back to ad-hoc.")


def signing_command(app,identity):
    # Keep Apple's default certificate-anchored designated requirement. Never weaken it.
    return ["/usr/bin/codesign","--force","--sign",identity,"--timestamp=none",str(app)]


def sign_application(app, identity):
    """Never expose certificate fingerprints through subprocess output or argv errors."""
    try:
        subprocess.run(signing_command(app, identity), check=True, capture_output=True)
    except (OSError, subprocess.SubprocessError):
        raise SystemExit("Code signing failed; private signing diagnostics were withheld.") from None


def validate_release_directory(output, root):
    """Custom external output is allowed; source checkout output stays ignored."""
    output = Path(output).resolve()
    root = Path(root).resolve()
    checkout = root.parents[1]
    inside_checkout = output.is_relative_to(checkout) or any(
        parent.exists() and parent.samefile(checkout) for parent in (output, *output.parents)
    )
    if inside_checkout and not any(
        output.is_relative_to(root / name) for name in ("dist", ".build")
    ):
        raise ValueError("Release output inside the source checkout must be under dist or .build, never Sources/Core.")
    # Also prevent selecting an ancestor that could put build output in the checkout.
    if checkout.is_relative_to(output):
        raise ValueError("Release output cannot be the source checkout or an ancestor.")
    return output


def write_device_resource(resources, profile):
    if profile is None:
        return
    # Exclusive creation, restrictive from the first byte; the outer signature seals it.
    path = resources / "DeviceProfile.json"
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as file:
        os.fchmod(file.fileno(), 0o600)
        json.dump(profile.device_document(), file, sort_keys=True)
        file.write("\n")


def main(argv=None):
    root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    version=bundle_info()["CFBundleShortVersionString"]
    parser.add_argument("--release-dir", type=Path, default=root / "dist" / f"v{version}")
    parser.add_argument("--local-profile", type=Path, help="Explicit absolute path to a private build profile outside the source checkout.")
    signing=parser.add_mutually_exclusive_group()
    signing.add_argument("--signing-identity",help="Exact certificate SHA-1 fingerprint; otherwise use private .signing-identity configuration.")
    signing.add_argument("--ad-hoc",action="store_true",help="Explicit temporary test signing; does not preserve permissions across builds.")
    args = parser.parse_args(argv)
    try:
        output = validate_release_directory(args.release_dir, root)
        profile = load_profile(args.local_profile) if args.local_profile is not None else None
        identity = signing_identity(root, requested=args.signing_identity, ad_hoc=args.ad_hoc,
                                    profile_identity=profile.signing_identity if profile else None)
    except ValueError as error:
        parser.error(str(error))
    app = output / "小豹连接助手.app"
    archive = output / f"B01AKeeper-macOS-arm64-v{version}.zip"
    if app.exists() or archive.exists():
        raise SystemExit("Output already exists; preserve it and select a new release directory before rebuilding.")
    try:
        require_available_identity(identity)
    except ValueError as error:
        parser.error(str(error))
    subprocess.run(["swift", "build", "-c", "release", "--product", "B01AKeeper"], cwd=root, check=True)
    binary_dir = Path(subprocess.check_output(
        ["swift", "build", "-c", "release", "--show-bin-path"], cwd=root, text=True
    ).strip())
    binary = binary_dir / "B01AKeeper"
    if not binary.is_file():
        raise SystemExit("Build output missing.")
    macos = app / "Contents" / "MacOS"
    icon = root / "Assets" / "AppIcon.icns"
    if not icon.is_file() or icon.read_bytes()[:4] != b"icns":
        raise SystemExit("Application icon is missing or invalid; generate it with make_icon.py first.")
    macos.mkdir(parents=True)
    shutil.copy2(binary, macos / "B01AKeeper")
    resources = app / "Contents" / "Resources"
    resources.mkdir()
    write_device_resource(resources, profile)
    shutil.copy2(icon, resources / "AppIcon.icns")
    helper=build_helper(app / "Contents" / "Helpers" / "B01ASirenDecoder")
    source=resources / "SirenDecoderSource" / "NativeSiren"
    source.mkdir(parents=True)
    for name in ["B01ASirenDecoder.c","runtime.inc","FFmpeg-siren-n8.1.2.c","COPYING.LGPLv2.1","NOTICE.txt"]:
        shutil.copy2(root / "NativeSiren" / name,source / name)
    shutil.copy2(root / "build_native_decoder.py",source.parent / "build_native_decoder.py")
    # Sign the nested executable first; the outer signature seals its exact bytes.
    sign_application(helper, identity)
    subprocess.run(["/usr/bin/codesign","--verify","--strict",str(helper)],check=True)
    with (app / "Contents" / "Info.plist").open("xb") as file:
        plistlib.dump(bundle_info(profile.bundle_identifier if profile else BUNDLE_ID), file)
    subprocess.run(["/usr/bin/plutil", "-lint", str(app / "Contents" / "Info.plist")], check=True)
    sign_application(app, identity)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app), str(archive)], check=True)
    print("Application:", app)
    print("Archive:", archive)
    print("Signing:","ad-hoc (explicit test opt-in)" if identity=="-" else "stable selected certificate")
    print("Build only. No installation, launch, Bluetooth/microphone operation, account login, firmware operation or private-key export.")


if __name__ == "__main__":
    main()
