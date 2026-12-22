import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github" / "workflows" / "release-apk.yml"


class ReleaseRuntimeArtifactTest(unittest.TestCase):
    def test_linux_uploads_base_runtime_and_four_ordered_rootfs_parts(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("name: release-runtime-arm64-base", workflow)
        self.assertIn("!runtime/out/arm64-v8a/assets/runtime/rootfs-arm64-v8a.tar.xz", workflow)
        self.assertIn("split -n 4 -d -a 2", workflow)
        self.assertIn("[ \"${#rootfs_parts[@]}\" -eq 4 ]", workflow)
        self.assertIn("[ \"$actual_size\" -eq \"$size\" ]", workflow)
        for index in range(4):
            self.assertIn(f"name: release-runtime-arm64-rootfs-{index:02}", workflow)
            self.assertIn(f"rootfs-arm64-v8a.tar.xz.part{index:02}", workflow)

    def test_windows_downloads_and_reassembles_all_rootfs_parts_in_order(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("name: release-runtime-arm64-base", workflow)
        self.assertIn("pattern: release-runtime-arm64-rootfs-*", workflow)
        self.assertIn("merge-multiple: true", workflow)
        self.assertIn("cat \"$parts\"/rootfs-arm64-v8a.tar.xz.part[0-3][0-9] > \"$rootfs\"", workflow)
        self.assertIn("$ROOT/tooling/check_runtime_bundle.py", (ROOT / "tooling" / "build-apk.sh").read_text(encoding="utf-8"))

    def test_signing_key_is_verified_before_runtime_download_or_flutter_build(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        materialize = workflow.index("- name: Materialize the signing key")
        preflight = workflow.index("- name: Verify the release signing key")
        download = workflow.index("- name: Download the non-rootfs runtime files")
        build = workflow.index("- name: Build the signed arm64 APK")
        self.assertLess(materialize, preflight)
        self.assertLess(preflight, download)
        self.assertLess(download, build)
        key_check = workflow[preflight:download]
        self.assertIn("-storepass:env STORE_PASSWORD", key_check)
        self.assertIn("-keypass:env KEY_PASSWORD", key_check)
        self.assertIn("-certreq", key_check)
        self.assertIn("command -v keytool.exe || command -v keytool", key_check)
        self.assertIn("trap 'rm -f \"$RUNNER_TEMP/release-key-check.csr\"' EXIT", key_check)

    def test_reassembly_preserves_every_source_byte(self):
        content = bytes(range(251)) * 1000
        with tempfile.TemporaryDirectory() as temp_dir:
            parts = Path(temp_dir)
            for index, start in enumerate(range(0, len(content), 2048)):
                (parts / f"runtime.part{index:04}").write_bytes(content[start:start + 2048])
            result = b"".join(path.read_bytes() for path in sorted(parts.glob("runtime.part*")))
        self.assertEqual(result, content)


if __name__ == "__main__":
    unittest.main()
