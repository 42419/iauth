# SPDX-License-Identifier: GPL-3.0-or-later
import hashlib
import io
import json
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "build_sileo_repo.py"


def make_deb(directory, version, arch):
    """A package with a control file only, joined by the script build.sh uses."""
    control = (
        f"Package: dev.idroid.ext.appleauth\nVersion: {version}\nArchitecture: {arch}\n"
        "Depends: ellekit (>= 1.2)\nDescription: test\n"
    ).encode()
    archive = directory / "tar.gz"
    with tarfile.open(archive, "w:gz") as tar:
        info = tarfile.TarInfo("./control")
        info.size = len(control)
        tar.addfile(info, io.BytesIO(control))
    deb = directory / f"dev.idroid.ext.appleauth_{version}_{arch}.deb"
    subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "pack_deb.py"), archive, archive, deb],
        check=True, capture_output=True,
    )
    archive.unlink()
    return deb


class ArchitectureTests(unittest.TestCase):
    def build(self, *packages, external_urls=None):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        debs = Path(tmp.name) / "debs"
        debs.mkdir()
        made = [make_deb(debs, version, arch) for version, arch in packages]
        out = Path(tmp.name) / "out"
        cmd = [
            sys.executable, str(SCRIPT), "--debs-dir", str(debs), "--out-dir", str(out),
            "--static-dir", str(ROOT / "repo"), "--site-dir", str(ROOT / "site"),
            "--base-url", "https://example.test",
        ]
        if external_urls is not None:
            urls_file = Path(tmp.name) / "deb-urls.json"
            urls_file.write_text(json.dumps(external_urls), encoding="utf-8")
            cmd.extend(["--deb-urls", str(urls_file)])
        subprocess.run(cmd, check=True, capture_output=True, text=True)
        return out, made

    def test_both_bootstraps_get_the_newest_version(self):
        out, made = self.build(
            ("0.6.0", "iphoneos-arm64"),
            ("0.10.0", "iphoneos-arm64"),
            ("0.10.0", "iphoneos-arm64e"),
        )
        self.assertIn(
            "\nArchitectures: iphoneos-arm64 iphoneos-arm64e\n", (out / "Release").read_text()
        )
        stanzas = [
            dict(line.split(": ", 1) for line in stanza.splitlines())
            for stanza in (out / "Packages").read_text().split("\n\n")
        ]
        self.assertEqual(
            [(s["Version"], s["Architecture"]) for s in stanzas],
            [
                ("0.6.0", "iphoneos-arm64"),
                ("0.10.0", "iphoneos-arm64"),
                ("0.10.0", "iphoneos-arm64e"),
            ],
        )
        self.assertEqual({s["Depends"] for s in stanzas}, {"ellekit (>= 1.2)"})
        page = (out / "install" / "index.html").read_text(encoding="utf-8")
        for deb in made[1:]:
            self.assertIn(f"https://example.test/debs/{deb.name}", page)
            self.assertIn(hashlib.sha256(deb.read_bytes()).hexdigest(), page)
        self.assertNotIn(made[0].name, page)

    def test_page_does_not_offer_an_older_package_as_the_newest(self):
        out, made = self.build(("0.6.0", "iphoneos-arm64"), ("0.7.0", "iphoneos-arm64e"))
        page = (out / "install" / "index.html").read_text(encoding="utf-8")
        self.assertIn(made[1].name, page)
        self.assertNotIn(made[0].name, page)

    def test_external_deb_urls_bypass_pages_hosting(self):
        arm64 = "dev.idroid.ext.appleauth_0.7.0_iphoneos-arm64.deb"
        arm64e = "dev.idroid.ext.appleauth_0.7.0_iphoneos-arm64e.deb"
        urls = {
            arm64: f"https://github.com/tiann/iauth/releases/download/v0.7.0/{arm64}",
            arm64e: f"https://github.com/tiann/iauth/releases/download/v0.7.0/{arm64e}",
        }
        out, made = self.build(
            ("0.7.0", "iphoneos-arm64"),
            ("0.7.0", "iphoneos-arm64e"),
            external_urls=urls,
        )
        stanzas = [
            dict(line.split(": ", 1) for line in stanza.splitlines())
            for stanza in (out / "Packages").read_text().split("\n\n")
        ]
        self.assertEqual(
            [s["Filename"] for s in stanzas],
            [urls[arm64], urls[arm64e]],
        )
        self.assertFalse((out / "debs").exists())
        page = (out / "install" / "index.html").read_text(encoding="utf-8")
        for deb in made:
            self.assertIn(urls[deb.name], page)
            self.assertNotIn(f"https://example.test/{urls[deb.name]}", page)
            self.assertIn(hashlib.sha256(deb.read_bytes()).hexdigest(), page)

    def test_external_deb_urls_mixed_with_local_fallback(self):
        arm64e = "dev.idroid.ext.appleauth_0.7.0_iphoneos-arm64e.deb"
        urls = {
            arm64e: f"https://github.com/tiann/iauth/releases/download/v0.7.0/{arm64e}",
        }
        out, made = self.build(
            ("0.7.0", "iphoneos-arm64"),
            ("0.7.0", "iphoneos-arm64e"),
            external_urls=urls,
        )
        stanzas = [
            dict(line.split(": ", 1) for line in stanza.splitlines())
            for stanza in (out / "Packages").read_text().split("\n\n")
        ]
        self.assertEqual(
            [s["Filename"] for s in stanzas],
            [f"debs/{made[0].name}", urls[arm64e]],
        )
        self.assertTrue((out / "debs" / made[0].name).is_file())
        self.assertFalse((out / "debs" / arm64e).exists())

    def test_invalid_external_deb_urls_are_rejected(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        debs = Path(tmp.name) / "debs"
        debs.mkdir()
        make_deb(debs, "0.7.0", "iphoneos-arm64e")
        for bad in (
            {"a.deb": "ftp://example.test/a.deb"},
            {"a.deb": "https://example.test/a.deb\nInjected: yes"},
        ):
            urls_file = Path(tmp.name) / "urls.json"
            urls_file.write_text(json.dumps(bad), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable, str(SCRIPT), "--debs-dir", str(debs),
                    "--deb-urls", str(urls_file),
                    "--out-dir", str(Path(tmp.name) / "out"),
                    "--static-dir", str(ROOT / "repo"),
                ],
                capture_output=True, text=True,
            )
            self.assertNotEqual(result.returncode, 0)


class OutputDirectoryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.debs = self.root / "out"
        self.static = self.root / "repo"
        self.debs.mkdir()
        self.static.mkdir()
        (self.static / "index.html").write_bytes(b"landing page")

    def build(self, output, *, debs=None, static=None):
        return subprocess.run(
            [
                sys.executable, str(SCRIPT),
                "--debs-dir", str(debs or self.debs),
                "--static-dir", str(static or self.static),
                "--out-dir", str(output),
            ],
            cwd=self.root,
            capture_output=True,
            text=True,
        )

    def test_output_cannot_replace_package_input(self):
        package = self.debs / "original.deb"
        package.write_bytes(b"keep this input")
        result = self.build(self.debs)
        self.assertTrue(package.is_file(), "the input package was deleted")
        self.assertEqual(package.read_bytes(), b"keep this input")
        self.assertEqual(result.returncode, 2, result.stderr)

    def test_output_cannot_contain_inputs(self):
        site = self.root / "site"
        site.mkdir()
        alias = self.root / "alias"
        alias.symlink_to(site, target_is_directory=True)
        inputs = alias / "inputs"
        inputs.mkdir()
        for option in ("debs", "static"):
            with self.subTest(option=option):
                result = self.build(site, **{option: inputs})
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertTrue(inputs.is_dir())

    def test_case_alias_cannot_replace_package_input(self):
        alias = self.debs.with_name("OUT")
        if not alias.exists():
            self.skipTest("case-sensitive filesystem")
        result = self.build(alias)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse((self.debs / "Packages").exists())

    def test_output_cannot_overlap_static_assets(self):
        for output in (self.static, self.static / "site"):
            with self.subTest(output=output):
                result = self.build(output)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual((self.static / "index.html").read_bytes(), b"landing page")
                self.assertFalse((output / "debs").exists())

    def test_output_cannot_contain_deb_urls(self):
        urls_file = self.root / "out_dir" / "deb-urls.json"
        urls_file.parent.mkdir()
        urls_file.write_text("{}", encoding="utf-8")
        result = subprocess.run(
            [
                sys.executable, str(SCRIPT),
                "--debs-dir", str(self.debs),
                "--deb-urls", str(urls_file),
                "--static-dir", str(self.static),
                "--out-dir", str(urls_file.parent),
            ],
            cwd=self.root,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertTrue(urls_file.is_file())

    def test_output_under_package_input_can_be_rebuilt(self):
        site = self.debs / "sileo-repo"
        site.mkdir()
        stale = site / "stale"
        stale.touch()
        result = self.build(site)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(stale.exists())
        self.assertEqual((site / "index.html").read_bytes(), b"landing page")
        self.assertTrue((site / "Packages").is_file())
