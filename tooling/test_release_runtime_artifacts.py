import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from tooling.write_java_properties import escape_property


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github" / "workflows" / "release-apk.yml"


class ReleaseRuntimeArtifactTest(unittest.TestCase):
    def test_release_workflows_use_github_hosted_runners(self):
        for name in ("release-apk.yml", "attach-release-apk.yml"):
            with self.subTest(workflow=name):
                workflow = (WORKFLOW.parent / name).read_text(encoding="utf-8")
                self.assertNotIn("self-hosted", workflow)
                self.assertNotIn("dsh-go-release-windows", workflow)
                self.assertNotIn("cygpath", workflow)
                self.assertNotIn("/mnt/d/", workflow)

    def test_apk_job_installs_its_toolchain_and_restores_the_companion_from_github(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        apk = workflow.split("  apk:\n", 1)[1].split("\n  publish:\n", 1)[0]
        for required in (
            "runs-on: ubuntu-24.04",
            "uses: actions/setup-java@",
            "uses: subosito/flutter-action@",
            "uses: gradle/actions/setup-gradle@",
            "DSH_MAVEN_MIRRORS: 0",
            "flutter pub get --enforce-lockfile",
            '"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --install \"ndk;$ANDROID_NDK_VERSION\"',
            'ndk="$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION"',
            'echo "ANDROID_NDK_HOME=$ndk" >> "$GITHUB_ENV"',
            "gh release download",
            '--repo \"$GITHUB_REPOSITORY\"',
            "sha256sum -c SHA256SUMS",
            "assets/flutter_assets/assets/companion/whale-girl.zip",
            "tooling/companion_pack.py place",
        ):
            with self.subTest(required=required):
                self.assertIn(required, apk)
        self.assertLess(apk.index("tooling/companion_pack.py place"), apk.index("tooling/build-apk.sh"))
        self.assertNotIn("--no-companion", apk)

    def test_checkout_keeps_the_hosted_network_configuration(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        apk = workflow.split("  apk:\n", 1)[1].split("\n  publish:\n", 1)[0]
        self.assertNotIn("http.https://github.com.proxy", apk)

    def test_java_property_escapes_control_characters_and_unicode(self):
        self.assertEqual(
            escape_property(" \\=:#!!\t\n\r\f\x01中文🌱"),
            r"\ \\\=\:\#\!\!\t\n\r\f\u0001\u4e2d\u6587\ud83c\udf31",
        )

    def test_uploads_base_runtime_and_four_ordered_rootfs_parts(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("name: release-runtime-arm64-base", workflow)
        self.assertIn("!runtime/out/arm64-v8a/assets/runtime/rootfs-arm64-v8a.tar.xz", workflow)
        self.assertIn("split -n 4 -d -a 2", workflow)
        self.assertIn("[ \"${#rootfs_parts[@]}\" -eq 4 ]", workflow)
        self.assertIn("[ \"$actual_size\" -eq \"$size\" ]", workflow)
        for index in range(4):
            self.assertIn(f"name: release-runtime-arm64-rootfs-{index:02}", workflow)
            self.assertIn(f"rootfs-arm64-v8a.tar.xz.part{index:02}", workflow)

    def test_apk_downloads_and_reassembles_all_rootfs_parts_in_order(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("name: release-runtime-arm64-base", workflow)
        self.assertIn("pattern: release-runtime-arm64-rootfs-*", workflow)
        self.assertIn("merge-multiple: true", workflow)
        self.assertIn("cat \"$parts\"/rootfs-arm64-v8a.tar.xz.part[0-3][0-9] > \"$rootfs\"", workflow)
        self.assertIn("$ROOT/tooling/check_runtime_bundle.py", (ROOT / "tooling" / "build-apk.sh").read_text(encoding="utf-8"))

    def test_release_is_published_on_github_hosted_runner_from_verified_artifact(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        build, publish = workflow.split("\n  publish:\n", 1)
        for job in (build, publish):
            self.assertIn('name="${FROM_INPUT#v}"', job)
            self.assertIn("name: apk-${{ steps.version.outputs.name }}", job)
        for entered in ("2.4.0", "v2.4.0"):
            with self.subTest(entered=entered):
                version_name = entered.removeprefix("v")
                self.assertRegex(version_name, r"^[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?(?:-[0-9A-Za-z.-]+)?$")
                self.assertEqual(f"apk-{version_name}", "apk-2.4.0")
                self.assertEqual(f"v{version_name}", "v2.4.0")
        self.assertIn("VERSION_NAME: ${{ steps.version.outputs.name }}", publish)
        self.assertIn("name: Publish the GitHub-built APK artifact", publish)
        self.assertIn("artifact_run_id:", workflow)
        self.assertIn("needs: [runtime, apk]", publish)
        self.assertIn("runs-on: ubuntu-24.04", publish)
        self.assertIn("sha256sum -c SHA256SUMS", publish)
        self.assertIn("actions: read", publish)
        self.assertIn("inputs.artifact_run_id", publish)
        self.assertIn("always() && !cancelled()", publish)
        self.assertIn("!cancelled()", publish)
        self.assertIn('gh release create "v$VERSION_NAME"', publish)
        self.assertIn("if gh release view \"v$VERSION_NAME\"", publish)
        self.assertIn("--notes-file \"$APK_DIR/release-notes.md\"", publish)
        self.assertIn("--draft", publish)
        self.assertIn("gh release upload", publish)
        self.assertNotIn("dsh-go-release-windows", publish)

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
        self.assertIn("keytool -list", key_check)
        self.assertIn("trap 'rm -f \"$RUNNER_TEMP/release-key-check.csr\"' EXIT", key_check)
        self.assertIn("python3 -I tooling/write_java_properties.py app/android/key.properties", workflow)
        self.assertIn("tooling/VerifyAndroidSigning.java app/android/key.properties", key_check)

    @unittest.skipUnless(shutil.which("java") and shutil.which("keytool"), "JDK is required")
    def test_signing_preflight_checks_the_configured_private_key_password(self):
        verifier = ROOT / "tooling" / "VerifyAndroidSigning.java"
        writer = ROOT / "tooling" / "write_java_properties.py"
        with tempfile.TemporaryDirectory() as temp_dir:
            temp_path = Path(temp_dir)
            properties_path = temp_path / "key.properties"
            for store_type in ("JKS", "PKCS12"):
                with self.subTest(store_type=store_type):
                    key_store = temp_path / f"release-{store_type}.jks"
                    env = os.environ.copy()
                    key_password = (
                        " Store\\:Password=#! "
                        if store_type == "PKCS12"
                        else " Distinct\\:KeyPassword=#! "
                    )
                    env.update({
                        "DSH_RELEASE_STORE_FILE": str(key_store),
                        "DSH_RELEASE_STORE_PASSWORD": " Store\\:Password=#! ",
                        "DSH_RELEASE_KEY_ALIAS": "release:key=alias",
                        "DSH_RELEASE_KEY_PASSWORD": key_password,
                    })
                    subprocess.run(
                        [shutil.which("keytool"), "-genkeypair", "-noprompt",
                         "-alias", env["DSH_RELEASE_KEY_ALIAS"], "-keyalg", "RSA",
                         "-storetype", store_type, "-keystore", str(key_store),
                         "-storepass:env", "DSH_RELEASE_STORE_PASSWORD",
                         "-keypass:env", "DSH_RELEASE_KEY_PASSWORD",
                         "-dname", "CN=Release Preflight Test", "-validity", "1"],
                        env=env, check=True, capture_output=True, timeout=30,
                    )
                    for valid_password in (True, False):
                        with self.subTest(valid_password=valid_password):
                            if not valid_password:
                                env["DSH_RELEASE_KEY_PASSWORD"] = "Wrong private key password"
                            subprocess.run(
                                [sys.executable, "-I", str(writer), str(properties_path)],
                                env=env, check=True, capture_output=True, timeout=10,
                            )
                            result = subprocess.run(
                                [shutil.which("java"), str(verifier), str(properties_path)],
                                capture_output=True, text=True, timeout=30,
                            )
                            expected_success = valid_password or store_type == "PKCS12"
                            self.assertEqual(result.returncode == 0, expected_success, result.stderr)
                            if not valid_password:
                                if store_type == "JKS":
                                    self.assertIn("private key password", result.stderr)
                                    self.assertIn("UnrecoverableKeyException", result.stderr)
                                elif store_type == "PKCS12":
                                    updated = properties_path.read_text(encoding="ascii")
                                    self.assertIn("keyPassword=\\ ", updated)
                                    self.assertIn("\\ Store", updated)
                            if valid_password and store_type == "JKS":
                                with_key_password = subprocess.run(
                                    [shutil.which("keytool"), "-keypasswd", "-alias",
                                     env["DSH_RELEASE_KEY_ALIAS"], "-keystore", str(key_store),
                                     "-storepass:env", "DSH_RELEASE_STORE_PASSWORD",
                                     "-keypass:env", "DSH_RELEASE_KEY_PASSWORD",
                                     "-new", "NewSyntheticKeyPassword"],
                                    env=env, capture_output=True, timeout=30,
                                )
                                self.assertEqual(with_key_password.returncode, 0)
                            if store_type == "PKCS12" and valid_password:
                                csr = temp_path / "ignored-key-password.csr"
                                keytool_result = subprocess.run(
                                    [shutil.which("keytool"), "-certreq", "-alias",
                                     env["DSH_RELEASE_KEY_ALIAS"], "-keystore", str(key_store),
                                     "-storepass:env", "DSH_RELEASE_STORE_PASSWORD",
                                     "-keypass:env", "DSH_RELEASE_KEY_PASSWORD",
                                     "-file", str(csr)],
                                    env=env, capture_output=True, timeout=30,
                                )
                                self.assertEqual(keytool_result.returncode, 0)
                            for name in ("DSH_RELEASE_STORE_PASSWORD", "DSH_RELEASE_KEY_PASSWORD"):
                                self.assertNotIn(env[name], result.stdout + result.stderr)

    @unittest.skipUnless(shutil.which("javac") and shutil.which("java"), "JDK is required")
    def test_release_properties_preserve_signing_values_with_java_load(self):
        keytool = Path(shutil.which("javac")).with_name("keytool.exe")
        if not keytool.exists():
            keytool = Path(shutil.which("javac")).with_name("keytool")
        script = ROOT / "tooling" / "write_java_properties.py"
        java_source = """import java.io.FileInputStream;
import java.security.KeyStore;
import java.util.Properties;

public class KeyPropertiesProbe {
    public static void main(String[] args) throws Exception {
        Properties properties = new Properties();
        try (FileInputStream input = new FileInputStream(args[1])) {
            properties.load(input);
        }
        if (!System.getenv("DSH_RELEASE_STORE_PASSWORD").equals(properties.getProperty("storePassword"))) {
            throw new AssertionError("store password changed during Properties.load");
        }
        if (!System.getenv("DSH_RELEASE_KEY_PASSWORD").equals(properties.getProperty("keyPassword"))) {
            throw new AssertionError("key password changed during Properties.load");
        }
        if (!System.getenv("DSH_RELEASE_KEY_ALIAS").equals(properties.getProperty("keyAlias"))) {
            throw new AssertionError("key alias changed during Properties.load");
        }
        KeyStore keyStore = KeyStore.getInstance("JKS");
        try (FileInputStream input = new FileInputStream(properties.getProperty("storeFile"))) {
            keyStore.load(input, properties.getProperty("storePassword").toCharArray());
        }
        if (keyStore.getKey(properties.getProperty("keyAlias"), properties.getProperty("keyPassword").toCharArray()) == null) {
            throw new AssertionError("private key could not be decrypted");
        }
    }
}
"""
        with tempfile.TemporaryDirectory() as temp_dir:
            temp_path = Path(temp_dir)
            key_store = temp_path / "release.jks"
            properties_path = temp_path / "key.properties"
            java_file = temp_path / "KeyPropertiesProbe.java"
            env = os.environ.copy()
            env.update({
                "DSH_RELEASE_STORE_FILE": str(key_store),
                "DSH_RELEASE_STORE_PASSWORD": " Store\\:Password=#! ",
                "DSH_RELEASE_KEY_ALIAS": "release:key=alias",
                "DSH_RELEASE_KEY_PASSWORD": " Key\\:Password=#! ",
            })
            subprocess.run(
                [str(keytool), "-genkeypair", "-noprompt", "-alias", env["DSH_RELEASE_KEY_ALIAS"],
                 "-keyalg", "RSA", "-storetype", "JKS", "-keystore", str(key_store),
                 "-storepass:env", "DSH_RELEASE_STORE_PASSWORD",
                 "-keypass:env", "DSH_RELEASE_KEY_PASSWORD", "-dname", "CN=Release Properties Test", "-validity", "1"],
                env=env,
                check=True,
                capture_output=True,
                timeout=30,
            )
            java_file.write_text(java_source, encoding="utf-8")
            subprocess.run(
                [shutil.which("javac"), str(java_file)],
                check=True,
                capture_output=True,
                timeout=30,
            )
            subprocess.run(
                [sys.executable, "-I", str(script), str(properties_path)],
                env=env,
                check=True,
                capture_output=True,
                timeout=10,
            )
            subprocess.run(
                [shutil.which("java"), "-cp", str(temp_path), "KeyPropertiesProbe", str(key_store), str(properties_path)],
                env=env,
                check=True,
                capture_output=True,
                timeout=20,
            )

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
