"""Exercise the real installer against a temporary filesystem and service manager."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


class InstallerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name)
        self.base = base = root / "opt/mysticks"
        self.unit = root / "etc/systemd/system/mysticks-agent.service"
        self.unit.parent.mkdir(parents=True)
        self.stage = base / "staging"
        self.stage.mkdir(parents=True)
        (base / "bin").mkdir()
        self.binary = base / "bin/stickd"
        self.manifest = base / "manifest.json"
        self.old = [self.binary, self.manifest, self.unit]
        for path in self.old:
            path.write_text("original")
        self.manifest.write_text(json.dumps({"agent_version": "0.8.0"}))
        self.oldContents = {path: path.read_bytes() for path in self.old}
        self.data = base / "config.json"
        self.data.write_text("kept")
        script = Path(__file__).with_name("install-update.sh").read_text()
        for path in ["/opt/mysticks", "/etc/systemd/system", "/sys/class/net"]:
            script = script.replace(path, str(root) + path)
        self.installer = root / "test.sh"
        self.installer.write_text(script)
        mocks = {
            "flock": "exit 0",
            "sleep": "exit 0",
            "sha256sum": 'shasum -a 256 "$@"',
            "systemctl": """
                case "$*" in *mysticks-wg-home*) exit 1;; esac
                if [ "$1" = restart ] && [ -f "$FIXTURE/fail" ]; then
                    mv "$FIXTURE/fail" "$FIXTURE/failed"
                    exit 1
                fi
                exit 0""",
            "python3": """
                case "$2" in *urllib*)
                    sha=$(sha256sum "$FIXTURE/opt/mysticks/bin/stickd" | awk '{print $1}')
                    printf '{"sha256":"%s"}' "$sha";;
                *) exec "$REAL_PYTHON" "$@";; esac"""
        }
        for name, body in mocks.items():
            path = root / name
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o700)
        blob = b"""#!/bin/sh
if [ "$1" = --version ]; then
    hash=$(sha256sum "$0" | awk '{print $1}')
    printf '{"sha256":"%s","agent_version":"1.0.0","protocol_version":1}' "$hash"
fi
exit 0
"""
        (self.stage / "stickd.new").write_bytes(blob)
        self.sha = sha(blob)
        (self.stage / "manifest.json.new").write_text(json.dumps({
            "sha256": self.sha, "arch": "linux/arm64", "agent_version": "1.0.0",
            "bundle_sha256": sha(blob + self.installer.read_bytes()), "protocol_version": 1
        }))

    def invoke(self, arg, code):
        import sys
        env = dict(os.environ, PATH=str(self.root) + ":" + os.environ["PATH"],
                   FIXTURE=str(self.root), REAL_PYTHON=sys.executable)
        r = subprocess.run(["sh", self.installer, arg], env=env, capture_output=True)
        self.assertEqual(r.returncode, code, (r.stdout, r.stderr))
        self.assertEqual(self.data.read_text(), "kept")

    def test_bad_package(self):
        self.invoke("bad", 10)
        for path in self.old:
            self.assertEqual(path.read_bytes(), self.oldContents[path])

    def test_restart_failure(self):
        (self.root / "fail").touch()
        self.invoke(self.sha, 12)
        self.assertTrue((self.root / "failed").exists())
        for path in self.old:
            self.assertEqual(path.read_bytes(), self.oldContents[path])

    def test_reject_mixed_installer(self):
        with self.installer.open("a") as f:
            f.write("# different release")
        self.invoke(self.sha, 1)
        for path in self.old:
            self.assertEqual(path.read_bytes(), self.oldContents[path])

    def test_reject_downgrade(self):
        self.manifest.write_text(json.dumps({"agent_version":"1.10.0"}))
        self.invoke(self.sha, 1)
        self.assertEqual(self.binary.read_text(), "original")

    def test_reject_version_mismatch(self):
        path = self.stage / "manifest.json.new"
        m = json.loads(path.read_text())
        m["agent_version"] = "1.0.1"
        path.write_text(json.dumps(m))
        self.invoke(self.sha, 1)
        self.assertEqual(self.binary.read_text(), "original")

    def test_uninstall(self):
        self.invoke(self.sha, 0)
        self.assertEqual(sha(self.binary.read_bytes()), self.sha)
        self.invoke("--uninstall", 0)
        self.assertTrue((self.base / ".agent-disabled").exists())
        self.assertFalse(any(p.exists() for p in self.old))


if __name__ == "__main__":
    unittest.main()
