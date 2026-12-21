"""Test self-signed DMG packaging with tool doubles, not real credentials."""

import os
import shutil
import stat
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/package-dmg.sh"
FINGERPRINT = "A" * 40


class PackagingToolTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="mouser-package-test-")
        self.sandbox = Path(self.temp.name)
        self.app = self.sandbox / "Mouser.app"
        self.image = self.sandbox / "Mouser-test.dmg"
        contents = self.app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        shutil.copyfile(ROOT / "Support/Info.plist", contents / "Info.plist")
        executable = contents / "MacOS/Mouser"
        executable.write_text("#!/bin/sh\nexit 0\n")
        executable.chmod(0o755)
        shutil.copyfile(
            ROOT / "Sources/MouserAppSupport/Resources/MouserMouseMask.png",
            contents / "Resources/MouserMouseMask.png",
        )
        self.stub_bin = self.sandbox / "bin"
        self.stub_bin.mkdir()
        self.stub_source = self.sandbox / "image-content"
        self.stub_source.mkdir()
        self.write_stub(
            "codesign",
            r'''#!/bin/bash
set -euo pipefail
case " $* " in
  *" --verify "*)
    test -f "${@: -1}/.fake-signature"
    ;;
  *"-r-"*)
    printf 'Executable=%s\n' "${@: -1}/Contents/MacOS/Mouser"
    printf 'designated => identifier "ca.glotov.mouser.app" and certificate leaf = H"%s"\n' "$(<"${@: -1}/.fake-identity")"
    ;;
  *"--display"*)
    printf 'Identifier=ca.glotov.mouser.app\nTeamIdentifier=not set\n' >&2
    ;;
  *" --sign "*)
    shift 2
    printf '%s\n' "$1" > "${@: -1}/.fake-identity"
    touch "${@: -1}/.fake-signature"
    ;;
esac
''',
        )
        self.write_stub(
            "hdiutil",
            r'''#!/bin/bash
set -euo pipefail
case "$1" in
  verify)
    test -s "$2"
    ;;
  detach)
    exit 0
    ;;
  create)
    while [ "$#" -gt 0 ]; do
      if [ "$1" = -srcfolder ]; then
        SOURCE="$2"
        shift 2
      else
        IMAGE="$1"
        shift
      fi
    done
    /bin/cp -R "$SOURCE/." "$MOUSER_TEST_STUB_CONTENT/"
    printf 'Test image placeholder\n' > "$IMAGE"
    ;;
  attach)
    while [ "$#" -gt 0 ]; do
      if [ "$1" = -mountpoint ]; then
        DESTINATION="$2"
        shift 2
      else
        shift
      fi
    done
    /bin/cp -R "$MOUSER_TEST_STUB_CONTENT/." "$DESTINATION/"
    ;;
esac
''',
        )

    def write_stub(self, name: str, body: str) -> None:
        path = self.stub_bin / name
        path.write_text(textwrap.dedent(body))
        path.chmod(0o755)

    def tearDown(self) -> None:
        self.temp.cleanup()

    def run_command(self, arguments, *, check: bool = True) -> subprocess.CompletedProcess:
        result = subprocess.run(
            [str(value) for value in arguments],
            env=self.environment(),
            capture_output=True,
            text=True,
            timeout=30,
        )
        if check and result.returncode != 0:
            self.fail(f"Command failed: {arguments}\nstdout: {result.stdout}\nstderr: {result.stderr}")
        return result

    def environment(self, *, identity: str = FINGERPRINT, include_identity: bool = True) -> dict:
        values = {
            "PATH": str(self.stub_bin) + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "MOUSER_TEST_FINGERPRINT": FINGERPRINT,
            "MOUSER_TEST_STUB_CONTENT": str(self.stub_source),
        }
        if include_identity:
            values["MOUSER_SIGNING_IDENTITY"] = identity
        return values

    def test_missing_identity_is_rejected(self) -> None:
        result = subprocess.run(
            [str(SCRIPT), str(self.app), str(self.image)],
            env=self.environment(include_identity=False),
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.image.exists())

    def test_short_identity_is_rejected(self) -> None:
        result = subprocess.run(
            [str(SCRIPT), str(self.app), str(self.image)],
            env=self.environment(identity="abc123"),
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.image.exists())

    def test_existing_image_is_not_overwritten(self) -> None:
        self.image.write_bytes(b"Do not replace this file")
        result = subprocess.run(
            [str(SCRIPT), str(self.app), str(self.image)],
            env=self.environment(),
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.image.read_bytes(), b"Do not replace this file")

    def test_image_uses_expected_identity_and_contents(self) -> None:
        self.run_command([SCRIPT, self.app, self.image])
        self.assertTrue(self.image.is_file())
        mount = self.sandbox / "mounted"
        mount.mkdir()
        self.run_command(["hdiutil", "attach", self.image, "-readonly", "-nobrowse", "-mountpoint", mount, "-quiet"])
        packaged = mount / "Mouser.app"
        self.assertEqual(
            self.run_command(["/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", packaged / "Contents/Info.plist"]).stdout.strip(),
            "ca.glotov.mouser.app",
        )
        self.assertEqual(
            self.run_command(["/usr/bin/plutil", "-extract", "LSMinimumSystemVersion", "raw", packaged / "Contents/Info.plist"]).stdout.strip(),
            "12.0",
        )
        self.assertEqual(stat.S_IMODE((packaged / "Contents/MacOS/Mouser").stat().st_mode), 0o755)
        self.assertEqual(
            (packaged / "Contents/Resources/MouserMouseMask.png").read_bytes(),
            (ROOT / "Sources/MouserAppSupport/Resources/MouserMouseMask.png").read_bytes(),
        )
        self.assertTrue((mount / "Applications").is_symlink())
        self.assertEqual(os.readlink(mount / "Applications"), "/Applications")


if __name__ == "__main__":
    unittest.main()
