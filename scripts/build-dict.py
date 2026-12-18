#!/usr/bin/env python3
"""Build a clean, frequency-ranked KFD1 binary English dictionary for zero-copy mmap in KeyForge.

Uses the MIT-licensed Google 20k modern English frequency corpus for swipe and typo ranking
(freq 500..10000), plus optional low-frequency (freq 50) valid-word entries from /usr/share/dict/words
so rare valid words are never falsely autocorrected while archaic words (like 'fustee' or 'dudder')
never hijack swipe decoding.
"""

from __future__ import annotations

import math
import struct
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = ROOT / "ios" / "KeyForgeKeyboard" / "Resources" / "en_core.kfd1"
CACHE_20K = ROOT / "data" / "dictionaries" / "google-20k-english.txt"
MIT_20K_URL = (
    "https://raw.githubusercontent.com/first20hours/google-10000-english/master/20k.txt"
)

# Everyday contractions and core words pinned to top frequency.
PINNED_WORDS: list[tuple[str, int]] = [
    ("the", 10000), ("is", 9700), ("are", 9300), ("was", 9200), ("were", 9000),
    ("josh", 6000), ("dude", 5500), ("cool", 5600), ("keyforge", 4500),
    ("don't", 6800), ("it's", 6750), ("i'm", 6700), ("can't", 6650), ("won't", 6600),
    ("you're", 6550), ("we're", 6500), ("they're", 6450), ("that's", 6400),
    ("there's", 6350), ("what's", 6300), ("isn't", 6250), ("aren't", 6200),
    ("wasn't", 6150), ("weren't", 6100), ("didn't", 6050), ("doesn't", 6000),
    ("haven't", 5950), ("hasn't", 5900), ("hadn't", 5850), ("wouldn't", 5800),
    ("couldn't", 5750), ("shouldn't", 5700), ("let's", 5650), ("i've", 5600),
    ("i'll", 5550), ("i'd", 5500), ("you'll", 5450), ("we'll", 5400), ("they'll", 5350),
]

VALID_SHORT_WORDS = {
    "a", "i", "ad", "ai", "am", "an", "as", "at", "aw", "be", "by", "db", "do",
    "dr", "eh", "ew", "ex", "gg", "go", "ha", "he", "hi", "hm", "hr", "id", "if",
    "in", "ip", "is", "it", "ma", "me", "mr", "my", "no", "np", "of", "oh", "ok",
    "on", "or", "os", "ox", "pa", "pc", "pi", "pr", "so", "to", "tv", "ty", "uh",
    "ui", "uk", "um", "up", "us", "vs", "we", "ya", "yo",
}


def load_20k_modern_words() -> list[str]:
    CACHE_20K.parent.mkdir(parents=True, exist_ok=True)
    if not CACHE_20K.exists():
        req = urllib.request.Request(MIT_20K_URL, headers={"User-Agent": "KeyForge-DictBuilder/1.0"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            CACHE_20K.write_bytes(resp.read())
    return [
        line.strip().lower()
        for line in CACHE_20K.read_text(encoding="utf-8", errors="ignore").splitlines()
        if line.strip()
    ]


def main() -> None:
    words: dict[str, int] = {}

    # 1. Load MIT 20,000 modern frequency-ranked English words (freq 500..9900, log-decayed).
    modern = load_20k_modern_words()
    total = max(1, len(modern))
    for rank, w in enumerate(modern):
        if not w.isascii() or not w.isalpha():
            continue
        if len(w) <= 2 and w not in VALID_SHORT_WORDS:
            continue
        if len(w) > 18:
            continue
        # Smooth logarithmic decay: rank 0 -> 9900, rank 1000 -> ~6800, rank 5000 -> ~4300, rank 19999 -> 500.
        frac = 1.0 - (math.log1p(rank) / math.log1p(total))
        freq = int(500 + frac * 9400)
        words[w] = max(words.get(w, 0), freq)

    # 2. Apply pinned contractions and core words.
    for w, freq in PINNED_WORDS:
        words[w.lower()] = max(words.get(w.lower(), 0), freq)

    # 3. Add secondary valid words from /usr/share/dict/words at freq = 50
    # (exact-match valid so typing them never gets wrongly autocorrected, but skipped during swipe).
    sys_dict = Path("/usr/share/dict/words")
    if sys_dict.exists():
        for line in sys_dict.read_text(encoding="utf-8", errors="ignore").splitlines():
            w = line.strip()
            if not w or not w.isascii() or not w.isalpha() or w[0].isupper():
                continue
            wl = w.lower()
            if len(wl) <= 2 and wl not in VALID_SHORT_WORDS:
                continue
            if len(wl) > 18:
                continue
            if wl not in words:
                words[wl] = 50

    # Keep all modern words (>= 500) + top 25,000 secondary valid words (max 45,000 total).
    if len(words) > 45_000:
        ranked = sorted(words.items(), key=lambda kv: (-kv[1], len(kv[0]), kv[0]))[:45_000]
        sorted_items = sorted(ranked, key=lambda kv: kv[0].encode("utf-8"))
    else:
        sorted_items = sorted(words.items(), key=lambda kv: kv[0].encode("utf-8"))

    offsets: list[int] = []
    pool = bytearray()
    for w, freq in sorted_items:
        wb = w.encode("utf-8")
        if len(wb) > 255:
            continue
        offsets.append(len(pool))
        pool.extend(struct.pack("<HB", min(freq, 65535), len(wb)))
        pool.extend(wb)

    entry_count = len(offsets)
    offset_table = struct.pack(f"<{entry_count}I", *offsets)
    payload_bytes = len(offset_table) + len(pool)
    header = struct.pack("<4sHHII", b"KFD1", 1, 0, entry_count, payload_bytes)

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_PATH.write_bytes(header + offset_table + pool)

    modern_count = sum(1 for _, f in sorted_items if f >= 200)
    print(
        f"Wrote {OUT_PATH} ({entry_count} total words, {modern_count} modern swipe-eligible, "
        f"{(len(header) + payload_bytes) / 1024:.1f} KiB)"
    )
    for sample in ["dude", "cool", "is", "us", "josh", "fustee", "dudder"]:
        print(f"  {sample}: freq={words.get(sample, 0)}")


if __name__ == "__main__":
    main()
