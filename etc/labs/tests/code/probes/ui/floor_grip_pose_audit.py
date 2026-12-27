#!/usr/bin/env python3
"""CPU-only joint audit for the scripted Museum floor-hold pose matrix.

Usage: python3 floor_grip_pose_audit.py 04-fp-guns.jsonl 04-fp-guns.marks
Reads the actual rig's pose dumps and matches posecheck's torso and wrist
geometry, reporting both event counts and unsaturated wrist bend severity.
"""
import json
import math
import statistics
import sys
from pathlib import Path


def sub(a, b):
    return [x - y for x, y in zip(a, b)]


def dot(a, b):
    return sum(x * y for x, y in zip(a, b))


def norm(v):
    length = math.sqrt(dot(v, v))
    return [x / length for x in v] if length > 1e-10 else [0.0, 0.0, 0.0]


def cross(a, b):
    return [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]


def torso(hips, up, lat, forward, p, limb):
    rel = sub(p, hips)
    height = dot(rel, up)
    if height < -0.10 or height > 0.62:
        return 0.0
    width, depth = 0.135, 0.082
    if 0.15 < height <= 0.34:
        width, depth = 0.092, 0.072
    if height > 0.34:
        factor = min(1.0, (height - 0.34) / 0.26)
        width, depth = 0.118 + 0.047 * factor, 0.100
    x = dot(rel, lat) / (width + limb)
    z = dot(rel, forward) / (depth + limb)
    r2 = x * x + z * z
    return (1.0 - math.sqrt(r2)) * (depth + limb) if r2 < 1.0 else 0.0


def measure(frame, names):
    pts = [[float(v) / 1000.0 for v in p] for p in frame["j"]]
    idx = {name: i for i, name in enumerate(names)}
    hips = pts[idx["Hips"]]
    up = norm(sub(pts[idx["Neck"]], hips))
    across = sub(pts[idx["UpperArm.R"]], pts[idx["UpperArm.L"]])
    lat = norm([x - dot(across, up) * y for x, y in zip(across, up)])
    forward = cross(up, lat)
    row = {}
    for side in ("L", "R"):
        elbow = pts[idx[f"Forearm.{side}"]]
        wrist = pts[idx[f"Hand.{side}"]]
        knuckle = pts[idx[f"Middle1.{side}"]]
        midpoint = [(x + y) * 0.5 for x, y in zip(elbow, wrist)]
        depth = max(
            torso(hips, up, lat, forward, elbow, 0.045),
            torso(hips, up, lat, forward, midpoint, 0.042),
        )
        wrist_depth = torso(hips, up, lat, forward, wrist, 0.040)
        cos_angle = max(-1.0, min(1.0, dot(norm(sub(wrist, elbow)), norm(sub(knuckle, wrist)))))
        row[side] = {
            "forearm_depth": depth,
            "hand_depth": wrist_depth,
            "wrist_deg": math.degrees(math.acos(cos_angle)),
        }
    return row


def percentile(data, fraction):
    vals = sorted(data)
    return vals[min(len(vals) - 1, math.ceil(len(vals) * fraction) - 1)] if vals else 0.0


def main(path, marks_file):
    with path.open(encoding="utf-8") as file:
        header = json.loads(file.readline())
        frames = [json.loads(line) for line in file if line.strip()]
    stamps = []
    for line in marks_file.read_text(encoding="utf-8").splitlines():
        stamp, name = line.strip().split(maxsplit=1)
        stamps.append((int(stamp), name))
    for i, (start, name) in enumerate(stamps):
        if name == "end" or i == len(stamps) - 1:
            continue
        end = stamps[i + 1][0]
        measurements = [measure(f, header["names"]) for f in frames if start <= int(f["m"]) < end]
        if not measurements:
            print(f"{name}: 0 frames")
            continue
        torso_right = sum(
            v["R"]["forearm_depth"] > 0.01 for v in measurements
        )
        wrist_right = sum(
            v["R"]["wrist_deg"] > 50.0 for v in measurements
        )
        wrist_left = sum(
            v["L"]["wrist_deg"] > 50.0 for v in measurements
        )
        wrist_any = sum(
            v["R"]["wrist_deg"] > 50.0 or v["L"]["wrist_deg"] > 50.0
            for v in measurements
        )
        vals = [v["R"]["wrist_deg"] for v in measurements]
        depth_mm = 1000.0 * max(v["R"]["forearm_depth"] for v in measurements)
        print(
            f"{name}: frames={len(measurements)} torsoR={torso_right} "
            f"wrist={wrist_any} wristR={wrist_right} wristL={wrist_left} "
            f"right_wrist_median={statistics.median(vals):.1f} "
            f"p90={percentile(vals, 0.90):.1f} max={max(vals):.1f} "
            f"max_forearm_depth_mm={depth_mm:.1f}"
        )


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: floor_grip_pose_audit.py POSE.jsonl POSE.marks")
    main(Path(sys.argv[1]), Path(sys.argv[2]))
