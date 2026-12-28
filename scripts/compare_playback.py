"""So video thẻ nhớ của hai bản trong cùng một khung giờ (100 SC-S04): số giây có hình, kích thước hình, file hỏng.

Mỗi file kèm vài giây dư ở hai đầu, nên bản nào bị ngắt luồng nhiều thì tổng thời lượng file dài hơn dù nội dung như nhau.
Vì vậy chỉ so số giây trong khung giờ có hình thật: không tính phần chồng, trừ các chỗ hình bị nhảy quá 1 giây.

    python3 scripts/compare_playback.py <data bản cũ> <data bản mới> <YYYY-MM-DD> <HH:MM> <HH:MM>

Chỉ đọc. Mã thoát 1 nếu bản mới ít hơn bản cũ quá 1% hoặc có file không đọc được."""
import json
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def seconds(text: str) -> int:
    parts = [int(x) for x in re.findall(r"\d\d", text)]
    return parts[0] * 3600 + parts[1] * 60 + (parts[2] if len(parts) > 2 else 0)


def probe(path: Path) -> dict:
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                          "stream=codec_name,width,height:format=duration:packet=pts_time", "-of", "json", str(path)],
                         capture_output=True, text=True)
    try:
        data = json.loads(out.stdout)
        video = data["streams"][0]
        times = sorted(float(p["pts_time"]) for p in data["packets"] if "pts_time" in p)
        return {"size": f"{video['codec_name']} {video['width']}x{video['height']}", "frames": len(times),
                "duration": float(data["format"]["duration"]), "errors": out.stderr.strip(),
                "holes": sum(b - a for a, b in zip(times, times[1:], strict=False) if b - a > 1)}
    except (ValueError, KeyError, IndexError):
        return {"size": "?", "frames": 0, "duration": 0.0, "holes": 0.0, "errors": out.stderr.strip() or "không đọc được"}


def window(folder: Path, start: int, end: int) -> dict:
    spans, files = [], []
    for path in sorted(folder.glob("*.mp4")):
        if m := re.search(r"_(\d{6})-(\d{6})", path.name):
            a, b = seconds(m[1]), seconds(m[2])
            if a < end and b > start:
                spans.append((max(a, start), min(b, end)))
                files.append(path)
    with ThreadPoolExecutor(4) as pool:
        info = list(pool.map(probe, files))
    covered, at = 0, start
    for (a, b), i in sorted(zip(spans, info, strict=True), key=lambda x: x[0]):
        b = min(b, a + round(i["duration"] - i["holes"]))  # tên file nói 5 phút nhưng hình ngắn hơn thì chỉ tính phần có hình
        covered += max(0, b - max(a, at))
        at = max(at, b)
    return {"files": len(files), "partial": sum("_partial" in f.name for f in files), "covered": covered,
            "duration": sum(i["duration"] for i in info), "frames": sum(i["frames"] for i in info),
            "size": "/".join(sorted({i["size"] for i in info})) or "-", "bad": sum(bool(i["errors"]) for i in info),
            "mb": sum(f.stat().st_size for f in files) / 1e6}


def main() -> int:
    old, new, day, start, end = sys.argv[1:]
    a, b, failed = seconds(start), seconds(end), False
    cameras = sorted({p.name for root in (old, new) for p in (Path(root) / "playback").glob("*") if p.is_dir()})
    for camera in cameras:
        x, y = (window(Path(root) / "playback" / camera / day, a, b) for root in (old, new))
        ok = y["covered"] >= x["covered"] * 0.99 and not y["bad"] and y["files"]
        failed |= not ok
        print(f"{camera} {start}–{end}: {'ĐẠT' if ok else 'CHƯA ĐẠT'}")
        for name, r in (("cũ", x), ("mới", y)):
            print(f"  {name:4}{r['files']:3} file ({r['partial']} đoạn lẻ), có hình {r['covered']}/{b - a}s, tổng file {r['duration']:.1f}s, "
                  f"{r['frames']} khung hình, {r['size']}, {r['mb']:.0f} MB, lỗi {r['bad']}")
    return int(failed or not cameras)


if __name__ == "__main__":
    sys.exit(main())
