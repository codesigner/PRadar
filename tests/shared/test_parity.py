"""Check shared desktop contracts without requiring either native UI toolkit."""
from pathlib import Path
import plistlib
import re
import unittest
import xml.etree.ElementTree as ET


class DesktopParity(unittest.TestCase):
    def test_desktop_versions_match(self):
        root = Path(__file__).resolve().parents[2]
        version = plistlib.loads((root / "macos/Info.plist").read_bytes())["CFBundleShortVersionString"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        windows = root / "windows"
        self.assertEqual(ET.parse(windows / "PRadar.csproj").findtext("PropertyGroup/Version"), version)
        identity = ET.parse(windows / "app.manifest").find("{*}assemblyIdentity")
        self.assertEqual(identity.get("version"), version + ".0")
        self.assertIn(f'#define AppVersion "{version}"', (windows / "Setup.iss").read_text().splitlines())

    def test_sync_stages_and_translations(self):
        root = Path(__file__).resolve().parents[2]

        def read(name):
            return (root / name).read_text(encoding="utf-8")

        worker = read("shared/worker/feed.py") + read("shared/worker/github_feed.py")
        stages = set(re.findall(r'(?:step|report)\((?:progress|self.emit), "(\w+)"', worker)) | {"account"}
        mac = dict(re.findall(r'case "(\w+)": label = tr\("([^"]+)"\)', read("macos/main.swift")))
        win = dict(re.findall(r'"(\w+)"\s*=>\s*T\("([^"]+)"\)', read("windows/Accounts/AccountProgress.cs")))
        self.assertEqual(stages, set(mac))
        self.assertEqual(mac, win)
        for language in ("en", "zh-Hans", "zh-Hant"):
            table = read(f"shared/Resources/{language}.lproj/Localizable.strings")
            for key in [*mac.values(), "Syncing…", "Review list"]:
                with self.subTest(language=language, key=key):
                    self.assertEqual(table.count(f'"{key}" = '), 1)
                    self.assertNotIn(f'"{key}" = "";', table)
