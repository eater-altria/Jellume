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
import tempfile
from verify_android_release import compiled_aot, verify
from surface_frame_sampler import SurfaceFrameSampler
from native_gesture_bridge import NativeGestureBridge


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("--target", default="integration_test/performance_suite_test.dart")
    parser.add_argument("--mode", choices=["profile", "debug"], default="profile")
    parser.add_argument("--define", action="append", default=[])
    parser.add_argument("--output", type=Path, default=Path(".tmp/performance/latest.json"))
    parser.add_argument("--surface-timings", type=Path, help="Save actual Flutter SurfaceView presentation times")
    parser.add_argument("--native-input", action='store_true', help="Drive browsing gestures through Android input")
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
    if args.native_input:
        defines.append('--dart-define=NATIVE_BROWSE_INPUT=true')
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
    if args.mode == 'profile':
        verify(apk, compiled_aot(root, 'directProfile'))
    print(f"Verified isolated package: {package}", flush=True)
    # No implicit adb reverse here: the caller owns that mapping and its cleanup.
    outputs = tempfile.TemporaryDirectory()
    environment["FLUTTER_TEST_OUTPUTS_DIR"] = outputs.name
    report = Path(outputs.name) / "integration_response_data.json"
    performance = Path(args.target).name.endswith(("_performance_test.dart", "performance_suite_test.dart"))
    bridge = None
    sampler = SurfaceFrameSampler(adb, args.device, args.surface_timings, args.native_input) if args.surface_timings else None
    try:
        if args.native_input:
            bridge = NativeGestureBridge(adb, args.device)
        command = [
            flutter, "drive", "--flavor", "direct", f"--{args.mode}", "--no-dds", "--keep-app-running",
            "--use-application-binary", str(apk),
            "--driver=test_driver/integration_test.dart", "--target", args.target,
            "-d", args.device,
        ]
        if sampler:
            process = subprocess.Popen(command, env=environment, stdout=subprocess.PIPE,
                                       stderr=subprocess.STDOUT, text=True, bufsize=1)
            try:
                for line in process.stdout:
                    print(line, end='', flush=True)
                    marker = re.search(r'BROWSE_BENCH_(BEGIN|END) (\S+)', line)
                    if marker:
                        sampler.marker(*marker.groups())
                    motion = re.search(r"MIUIInput.*windowName 'app\.altriayu\.jellume\.performance/.*action=ACTION_(DOWN|UP).*?eventTime=(\d+)", line)
                    if motion:
                        sampler.motion(*motion.groups())
                if process.wait() != 0:
                    raise RuntimeError('Flutter performance test failed')
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait()
        else:
            subprocess.run(command, env=environment, check=True)
        if report.exists():
            # Only copy a report after successful test completion.
            data = json.loads(report.read_text())
            if performance and (not isinstance(data, dict) or not data):
                raise RuntimeError("Empty or invalid performance report")
            if sampler:
                for name, segment in sampler.segments.items():
                    timing = data.get(name)
                    if isinstance(timing, dict) and 'tap_ns' in timing and 'route_end_ns' in timing:
                        segment['route_window_ns'] = [timing['tap_ns'], timing['route_end_ns']]
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(data, indent=2))
            print(f"Report: {args.output}", flush=True)
        elif performance:
            raise RuntimeError("Missing performance report for this run")
        else:
            print("Tests passed without new report data; no old report was copied.", flush=True)
    finally:
        if bridge:
            bridge.close()
        if sampler:
            sampler.close()
        # Stop only the verified test package. Never uninstall either package.
        subprocess.run([adb, "-s", args.device, "shell", "am", "force-stop", package], check=False)
        outputs.cleanup()


if __name__ == "__main__":
    main()
