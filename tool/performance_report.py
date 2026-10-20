"""Summarize Flutter integration frame timings without assuming a 60 Hz device.

Usage: python3 tool/performance_report.py build/integration_response_data.json
Durations are Flutter UI/raster CPU timings, not video frames or presentation FPS.
"""
import argparse
import json
from pathlib import Path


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
        print("scenario / thread | frames | mean ms | p90 ms | p99 ms | max ms | >8.33ms | >16.67ms")
        for name, result in data.items():
            if not isinstance(result, dict) or "frame_build_times" not in result:
                continue
            for label, key in [("UI", "frame_build_times"), ("raster", "frame_rasterizer_times")]:
                samples = result[key]
                if not samples:
                    continue
                slow120 = sum(x > 1e6 / 120 for x in samples) / len(samples) * 100
                slow60 = sum(x > 1e6 / 60 for x in samples) / len(samples) * 100
                print(f"{name} / {label} | {len(samples)} | {sum(samples) / len(samples) / 1000:.2f} | "
                      f"{percentile(samples, .90):.2f} | {percentile(samples, .99):.2f} | "
                      f"{max(samples) / 1000:.2f} | {slow120:.2f}% | {slow60:.2f}%")
        for name, result in data.items():
            if name == "environment" or name.startswith("decoder_") or name.endswith("_ms") or name.endswith("_resources") or name == "after_player_exit":
                print(f"{name}: {json.dumps(result, ensure_ascii=False)}")


if __name__ == "__main__":
    main()
