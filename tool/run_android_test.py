"""Build and verify an isolated APK before driving tests on an Android device.

Flutter drive resolves a package before rebuilding and normally uninstalls it
afterward. Never use that cleanup on a personal phone with a stale build output.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--target", default="integration_test/performance_suite_test.dart")
    parser.add_argument("--mode", choices=["profile", "debug"], default="profile")
    parser.add_argument("--define", action="append", default=[])
    parser.add_argument("--output", type=Path, default=Path(".tmp/performance/latest.json"))
    args = parser.parse_args()
    if (args.target.endswith("performance_suite_test.dart")
            and "CAPTURE_RENDERING=true" in args.define):
        parser.error("Capture screenshots in a separate scroll test; Android surface conversion changes subsequent measurements.")
    root = Path(__file__).resolve().parents[1]
    os.chdir(root)
    properties = {}
    local = root / "android/local.properties"
    if local.exists():
        properties = dict(line.split("=", 1) for line in local.read_text().splitlines()
                          if "=" in line and not line.lstrip().startswith("#"))
    flutter = shutil.which("flutter")
    if not flutter and "flutter.sdk" in properties:
        flutter = str(Path(properties["flutter.sdk"]) / "bin/flutter")
    sdk = os.environ.get("ANDROID_HOME") or properties.get("sdk.dir")
    if not flutter or not sdk:
        parser.error("Configure Flutter and Android SDK before running tests.")
    adb = str(Path(sdk) / "platform-tools/adb")
    candidates = sorted((Path(sdk) / "build-tools").glob("*/aapt2"))
    if not candidates:
        parser.error("Android build-tools/aapt2 is required to verify the APK ID.")
    environment = {**os.environ, "ORG_GRADLE_PROJECT_performanceTest": "true"}
    defines = [f"--dart-define={value}" for value in args.define]
    subprocess.run([
        flutter, "build", "apk", "--flavor", "direct", f"--{args.mode}", "--target-platform", "android-arm64",
        "--target", args.target, *defines,
    ], env=environment, check=True)
    apk = root / f"build/app/outputs/flutter-apk/app-direct-{args.mode}.apk"
    metadata = subprocess.check_output([str(candidates[-1]), "dump", "badging", str(apk)], text=True)
    match = re.search(r"^package: name='([^']+)'", metadata, re.MULTILINE)
    package = "app.altriayu.jellume.performance"
    if not match or match[1] != package:
        raise RuntimeError("Refusing to install: APK is not the isolated performance package.")
    print(f"Verified isolated package: {package}", flush=True)
    # No implicit adb reverse here: the caller owns that mapping and its cleanup.
    report = root / "build/integration_response_data.json"
    previous_report_time = report.stat().st_mtime_ns if report.exists() else None
    try:
        subprocess.run([
            flutter, "drive", "--flavor", "direct", f"--{args.mode}", "--no-dds", "--keep-app-running",
            "--use-application-binary", str(apk),
            "--driver=test_driver/integration_test.dart", "--target", args.target,
            "-d", args.device,
        ], env=environment, check=True)
        if report.exists() and report.stat().st_mtime_ns != previous_report_time:
            # Only copy a report after successful test completion.
            data = json.loads(report.read_text())
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(data, indent=2))
            print(f"Report: {args.output}", flush=True)
        else:
            print("Tests passed without new report data; no old report was copied.", flush=True)
    finally:
        # Stop only the verified test package. Never uninstall either package.
        subprocess.run([adb, "-s", args.device, "shell", "am", "force-stop", package], check=False)


if __name__ == "__main__":
    main()
