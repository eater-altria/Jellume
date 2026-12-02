"""Summarize Flutter integration frame timings without assuming a 60 Hz device.

Usage: python3 tool/performance_report.py build/integration_response_data.json
Durations are Flutter UI/raster CPU timings, not video frames or presentation FPS.
"""
import argparse
import json
from pathlib import Path
from collections import defaultdict


def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[round((len(ordered) - 1) * fraction)] / 1000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", nargs="+", type=Path)
    args = parser.parse_args()
    for path in args.reports:
        data = json.loads(path.read_text())
        print(f"\n{path}")
        print("scenario / thread | frames | mean ms | p90 ms | p99 ms | max ms | >8.33ms | >11.11ms | >16.67ms")
        for name, result in data.items():
            if not isinstance(result, dict) or "frame_build_times" not in result:
                continue
            for label, key in [("UI", "frame_build_times"), ("raster", "frame_rasterizer_times")]:
                samples = result[key]
                if not samples:
                    continue
                slow120 = sum(x > 1e6 / 120 for x in samples) / len(samples) * 100
                slow60 = sum(x > 1e6 / 60 for x in samples) / len(samples) * 100
                slow90 = sum(x > 1e6 / 90 for x in samples) / len(samples) * 100
                print(f"{name} / {label} | {len(samples)} | {sum(samples) / len(samples) / 1000:.2f} | "
                      f"{percentile(samples, .90):.2f} | {percentile(samples, .99):.2f} | "
                      f"{max(samples) / 1000:.2f} | {slow120:.2f}% | {slow90:.2f}% | {slow60:.2f}%")
        gestures = defaultdict(list)
        for name, result in data.items():
            if isinstance(result, dict) and 'present_ns' in result:
                samples = result['present_ns']
                # The host starts sampling before a sheet tap and drains the
                # compositor after completion. Both bounds use the device clock.
                if 'route_window_ns' in result:
                    start, end = result['route_window_ns']
                    samples = [t for t in samples if start <= t <= end]
                native = result.get('native_input_ns', {})
                if result.get('native_input') and ('DOWN' not in native or
                        ('_scroll/' in name and 'UP' not in native)):
                    print(f'{name}: INVALID presentation sample (native touch boundaries unavailable)')
                    continue
                if 'DOWN' in native:
                    samples = [t for t in samples if t >= native['DOWN']]
                if '_scroll/' in name and 'DOWN' in native and 'UP' in native:
                    samples = [t for t in samples if t <= native['UP']]
                if result.get('error') or len(samples) < 2:
                    print(f'{name}: INVALID presentation sample ({result.get("error")})')
                    continue
                gestures[name.split('/')[0]].append([
                    (b - a) / 1000 for a, b in zip(samples, samples[1:])])
        if gestures:
            print('Actual SurfaceView presents: scenario | gestures | frames | FPS | min gesture FPS | p99 gap ms | max gap ms')
            for name, groups in gestures.items():
                gaps = [gap for group in groups for gap in group]
                fps = len(gaps) * 1e6 / sum(gaps)
                minimum = min(len(group) * 1e6 / sum(group) for group in groups)
                print(f'{name} | {len(groups)} | {len(gaps) + len(groups)} | {fps:.2f} | {minimum:.2f} | {percentile(gaps, .99):.2f} | {max(gaps) / 1000:.2f}')
        for name, result in data.items():
            if name == "environment" or name.startswith("decoder_") or name.endswith("_ms") or name.endswith("_resources") or name == "after_player_exit":
                print(f"{name}: {json.dumps(result, ensure_ascii=False)}")


if __name__ == "__main__":
    main()
