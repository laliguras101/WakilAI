"""Patch a checked-out WakilAI Flutter app ephemerally for iOS CI builds.

Runs only on the macOS CI runner; never commits changes back to the repository.
"""

from __future__ import annotations

import os
import plistlib
import re
import sys
from pathlib import Path


def _escape_dart(value: str) -> str:
    return value.replace("\\", "\\\\").replace("'", "\\'")


def patch_pubspec_env(app_dir: Path, github_env: Path | None) -> tuple[str, str]:
    text = (app_dir / "pubspec.yaml").read_text(encoding="utf-8")
    m = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?\s*$", text, re.M)
    if not m:
        raise RuntimeError("Could not parse version from pubspec.yaml")
    version_name = m.group(1)
    build_number = m.group(2) or "1"
    if github_env:
        with github_env.open("a", encoding="utf-8") as fh:
            fh.write(f"VERSION_NAME={version_name}\n")
            fh.write(f"BUILD_NUMBER={build_number}\n")
    print(f"Detected version: {version_name}+{build_number}")
    return version_name, build_number


def patch_pbxproj(app_dir: Path, bundle_id: str, min_ios: str = "15.0") -> None:
    pbxproj = app_dir / "ios" / "Runner.xcodeproj" / "project.pbxproj"
    text = pbxproj.read_text(encoding="utf-8")

    if "com.example.ai39a.ai39a" in text:
        text = text.replace("com.example.ai39a.ai39a", bundle_id)
        print(f"Updated PRODUCT_BUNDLE_IDENTIFIER -> {bundle_id}")
    else:
        print("Placeholder bundle ID not found; leaving existing IDs untouched.")

    def _bump_target(match: re.Match[str]) -> str:
        current = match.group(1)
        try:
            major = int(current.split(".")[0])
        except ValueError:
            major = 0
        if major < int(min_ios.split(".")[0]):
            return f"IPHONEOS_DEPLOYMENT_TARGET = {min_ios};"
        return match.group(0)

    new_text, count = re.subn(
        r"IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);",
        _bump_target,
        text,
    )
    text = new_text
    print(f"Checked IPHONEOS_DEPLOYMENT_TARGET ({count} entries, min {min_ios})")

    text = text.replace(
        '"CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "iPhone Developer";',
        'CODE_SIGNING_ALLOWED = NO;\n\t\t\t\tCODE_SIGNING_REQUIRED = NO;\n\t\t\t\tCODE_SIGN_IDENTITY = "";\n\t\t\t\tEXPANDED_CODE_SIGN_IDENTITY = "";',
    )
    text = text.replace("CODE_SIGN_STYLE = Automatic;", "CODE_SIGN_STYLE = Manual;")
    pbxproj.write_text(text, encoding="utf-8")

    release_xcconfig = app_dir / "ios" / "Flutter" / "Release.xcconfig"
    if release_xcconfig.exists():
        cfg = release_xcconfig.read_text(encoding="utf-8")
        marker = "// WAKIL_UNSIGNED_BUILD"
        if marker not in cfg:
            cfg = (
                cfg.rstrip()
                + f"\n\n{marker}\n"
                + "CODE_SIGNING_ALLOWED = NO\n"
                + "CODE_SIGNING_REQUIRED = NO\n"
                + "CODE_SIGN_IDENTITY =\n"
                + "EXPANDED_CODE_SIGN_IDENTITY =\n"
                + "PROVISIONING_PROFILE_SPECIFIER =\n"
                + "DEVELOPMENT_TEAM =\n"
            )
            release_xcconfig.write_text(cfg, encoding="utf-8")
            print("Patched ios/Flutter/Release.xcconfig for unsigned build")


def patch_info_plist(app_dir: Path, firebase_plist: dict) -> None:
    info_path = app_dir / "ios" / "Runner" / "Info.plist"
    with info_path.open("rb") as fh:
        info = plistlib.load(fh)

    info["ITSAppUsesNonExemptEncryption"] = False

    bg_modes = list(info.get("UIBackgroundModes") or [])
    if "remote-notification" not in bg_modes:
        bg_modes.append("remote-notification")
    info["UIBackgroundModes"] = bg_modes

    client_id = firebase_plist.get("CLIENT_ID")
    reversed_client_id = firebase_plist.get("REVERSED_CLIENT_ID")
    if client_id:
        info["GIDClientID"] = str(client_id)

    if reversed_client_id:
        rev = str(reversed_client_id)
        url_types = list(info.get("CFBundleURLTypes") or [])
        already = any(
            rev in (entry.get("CFBundleURLSchemes") or [])
            for entry in url_types
            if isinstance(entry, dict)
        )
        if not already:
            url_types.append(
                {
                    "CFBundleTypeRole": "Editor",
                    "CFBundleURLSchemes": [rev],
                }
            )
        info["CFBundleURLTypes"] = url_types

    with info_path.open("wb") as fh:
        plistlib.dump(info, fh, sort_keys=True)
    print(
        f"Patched Info.plist (GIDClientID={bool(client_id)}, "
        f"REVERSED_CLIENT_ID={bool(reversed_client_id)}, remote-notification=True)"
    )


def patch_firebase_options(app_dir: Path, firebase_plist: dict, bundle_id: str) -> None:
    opts_path = app_dir / "lib" / "firebase_options.dart"
    text = opts_path.read_text(encoding="utf-8")

    required = ["API_KEY", "GOOGLE_APP_ID", "GCM_SENDER_ID", "PROJECT_ID"]
    missing = [k for k in required if not firebase_plist.get(k)]
    if missing:
        raise RuntimeError(f"GoogleService-Info.plist missing required keys: {missing}")

    if "static const FirebaseOptions ios =" in text:
        print("lib/firebase_options.dart already defines ios; leaving untouched.")
        return

    ios_case_pattern = re.compile(
        r"(case TargetPlatform\.iOS:\s*)throw UnsupportedError\([^;]*\);",
        re.S,
    )
    text, replaced = ios_case_pattern.subn(r"\1return ios;", text, count=1)
    if replaced != 1:
        raise RuntimeError("Could not patch TargetPlatform.iOS switch case in firebase_options.dart")

    fields = [
        f"    apiKey: '{_escape_dart(str(firebase_plist['API_KEY']))}',",
        f"    appId: '{_escape_dart(str(firebase_plist['GOOGLE_APP_ID']))}',",
        f"    messagingSenderId: '{_escape_dart(str(firebase_plist['GCM_SENDER_ID']))}',",
        f"    projectId: '{_escape_dart(str(firebase_plist['PROJECT_ID']))}',",
    ]
    if firebase_plist.get("STORAGE_BUCKET"):
        fields.append(
            f"    storageBucket: '{_escape_dart(str(firebase_plist['STORAGE_BUCKET']))}',"
        )
    if firebase_plist.get("CLIENT_ID"):
        fields.append(
            f"    iosClientId: '{_escape_dart(str(firebase_plist['CLIENT_ID']))}',"
        )
    ios_bundle = firebase_plist.get("BUNDLE_ID") or bundle_id
    fields.append(f"    iosBundleId: '{_escape_dart(str(ios_bundle))}',")

    ios_block = (
        "\n  static const FirebaseOptions ios = FirebaseOptions(\n"
        + "\n".join(fields)
        + "\n  );\n}\n"
    )

    last_brace = text.rfind("}")
    if last_brace == -1:
        raise RuntimeError("Unexpected end of lib/firebase_options.dart")
    text = text[:last_brace] + ios_block

    opts_path.write_text(text, encoding="utf-8")
    print(f"Patched lib/firebase_options.dart with iOS config for bundle {ios_bundle}")


def patch_podfile_if_present(app_dir: Path, min_ios: str = "15.0") -> bool:
    podfile = app_dir / "ios" / "Podfile"
    if not podfile.exists():
        return False
    text = podfile.read_text(encoding="utf-8")
    if re.search(r"^\s*#?\s*platform :ios,", text, re.M):
        text = re.sub(
            r"^\s*#?\s*platform :ios,\s*['\"][^'\"]+['\"]",
            f"platform :ios, '{min_ios}'",
            text,
            flags=re.M,
        )
    else:
        text = f"platform :ios, '{min_ios}'\n" + text

    hook_marker = "# WAKIL_IOS_TARGET_PATCH"
    if hook_marker not in text and "post_install do |installer|" in text:
        snippet = (
            "post_install do |installer|\n"
            f"  {hook_marker}\n"
            "  installer.pods_project.targets.each do |target|\n"
            "    target.build_configurations.each do |config|\n"
            f"      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '{min_ios}'\n"
            "    end\n"
            "  end\n"
        )
        text = text.replace("post_install do |installer|", snippet, 1)

    podfile.write_text(text, encoding="utf-8")
    print(f"Patched ios/Podfile -> platform :ios, '{min_ios}'")
    return True


def main() -> int:
    app_dir = Path(sys.argv[1]).resolve()
    bundle_id = sys.argv[2]
    mode = sys.argv[3] if len(sys.argv) > 3 else "all"

    if mode == "podfile":
        patch_podfile_if_present(app_dir, "15.0")
        return 0

    plist_path = app_dir / "ios" / "Runner" / "GoogleService-Info.plist"
    if not plist_path.exists():
        raise RuntimeError(f"Missing {plist_path}")
    with plist_path.open("rb") as fh:
        firebase_plist = plistlib.load(fh)

    github_env_raw = os.environ.get("GITHUB_ENV")
    patch_pubspec_env(app_dir, Path(github_env_raw) if github_env_raw else None)
    patch_pbxproj(app_dir, bundle_id, "15.0")
    patch_info_plist(app_dir, firebase_plist)
    patch_firebase_options(app_dir, firebase_plist, bundle_id)
    patch_podfile_if_present(app_dir, "15.0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
