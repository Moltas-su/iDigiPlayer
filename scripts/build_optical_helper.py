#!/usr/bin/env python3
"""Extracts helperCSourceCode from OpticalHardwareControl.swift and compiles
a universal (arm64 + x86_64) iDigiOpticalHelper binary into the .app bundle."""

import os
import re
import subprocess
import tempfile


def main() -> None:
    src_root = os.environ["SRCROOT"]
    target_build_dir = os.environ["TARGET_BUILD_DIR"]
    contents_folder = os.environ["CONTENTS_FOLDER_PATH"]
    deployment_target = os.environ.get("MACOSX_DEPLOYMENT_TARGET", "14.0")

    swift_path = os.path.join(src_root, "Sources/iDigiPlayer/Hardware/OpticalHardwareControl.swift")
    with open(swift_path, "r", encoding="utf-8") as f:
        swift_src = f.read()

    match = re.search(
        r'private static let helperCSourceCode: String = """\n(.*?)\n\s*"""',
        swift_src,
        re.S,
    )
    if not match:
        raise SystemExit("error: helperCSourceCode not found in OpticalHardwareControl.swift")

    c_lines = [
        line[4:] if line.startswith("    ") else line
        for line in match.group(1).splitlines()
    ]
    c_code = "\n".join(c_lines).replace("\\\\", "\\") + "\n"

    helper_dir = os.path.join(target_build_dir, contents_folder, "Helpers")
    os.makedirs(helper_dir, exist_ok=True)
    output_bin = os.path.join(helper_dir, "iDigiOpticalHelper")

    with tempfile.NamedTemporaryFile("w", suffix=".c", delete=False, encoding="utf-8") as tmp:
        tmp.write(c_code)
        tmp_c_path = tmp.name

    try:
        subprocess.run(
            [
                "xcrun",
                "clang",
                "-O2",
                "-Wall",
                "-Werror",
                "-arch",
                "arm64",
                "-arch",
                "x86_64",
                f"-mmacosx-version-min={deployment_target}",
                "-framework",
                "IOKit",
                "-framework",
                "CoreFoundation",
                tmp_c_path,
                "-o",
                output_bin,
            ],
            check=True,
        )
    finally:
        if os.path.exists(tmp_c_path):
            os.remove(tmp_c_path)

    os.chmod(output_bin, 0o755)

    sign_identity = os.environ.get("EXPANDED_CODE_SIGN_IDENTITY", "")
    if sign_identity:
        subprocess.run(
            [
                "/usr/bin/codesign",
                "--force",
                "--sign",
                sign_identity,
                "--timestamp=none",
                output_bin,
            ],
            check=True,
        )


if __name__ == "__main__":
    main()
