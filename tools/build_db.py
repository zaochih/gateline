#!/usr/bin/env python3
"""校验 Data/ 并编译成 App 内置的 SQLite。

用法：python3 tools/build_db.py [--check]
"""
import argparse
import csv
import hashlib
import json
import os
import re
import sqlite3
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "Data"
RESOURCES = ROOT / "Packages/TransitKit/Sources/TransitKit/Resources"
TARGET = RESOURCES / "stations.sqlite"
# 与 StationDatabase.format 一致。表结构或规则写法不兼容时才加一
FORMAT = 1

# 上游目录名与 cities.csv 英文名不一致的城市
DIRECTORY_CITY = {"Hong Kong": "0344", "Macau": "0446"}
TYPES = {
    "地铁", "公交", "轮渡", "有轨电车", "轻轨", "城际", "便利店", "自行车", "BRT", "铁路", "磁浮", "单轨",
    "快轨", "充值", "自助充值", "网上充值", "BOM", "购物", "交通卡服务站", "地铁服务中心", "出租车",
    "高速公路", "停车场", "定制公交", "加油站",
}


def scheme_of(name: str) -> str:
    stem = name.removesuffix(".csv").lower()
    for scheme in ("mpass", "yct", "cu", "tu"):
        if scheme in stem.split("-"):
            return scheme
    raise ValueError(f"文件名看不出卡系：{name}")


def normalized(name: str) -> str:
    return re.sub(r"[^a-z]", "", name.lower())


def load_cities():
    with open(DATA / "cities.csv", encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def load_devices(cities, errors, warnings):
    # 福州与抚州、苏州与宿州等拼音相同，要连省份一起认
    by_province = {(normalized(c["province"]), normalized(c["cityEn"])): c["code"] for c in cities}
    same_name = {}
    for c in cities:
        same_name.setdefault(normalized(c["cityEn"]), []).append(c["code"])
    rows, seen = [], {}
    for path in sorted((DATA / "stations").rglob("*.csv")):
        where = path.relative_to(DATA).as_posix()
        directory = path.parent.name
        city = DIRECTORY_CITY.get(directory) or by_province.get((normalized(path.parent.parent.name), normalized(directory)))
        if city is None and len(same_name.get(normalized(directory), [])) == 1:
            city = same_name[normalized(directory)][0]
        if city is None:
            errors.append(f"{where}: cities.csv 里没有或分不清 {directory}")
            continue
        try:
            scheme = scheme_of(path.name)
        except ValueError as error:
            errors.append(str(error))
            continue
        with open(path, encoding="utf-8-sig", newline="") as f:
            reader = csv.reader(f)
            next(reader, None)
            for row in reader:
                at = f"{where}:{reader.line_num}"
                if not any(cell.strip() for cell in row):
                    continue
                cells = [cell.strip() for cell in row]
                if len(cells) == 4:
                    cells.append("")
                    warnings.append(f"{at}: 少一列")
                if len(cells) < 5:
                    errors.append(f"{at}: 列数不足")
                    continue
                prefix, code, kind, line, station = cells[:5]
                station_en = cells[5] if len(cells) > 5 else ""
                if any(cells[6:]):
                    warnings.append(f"{at}: 多余的列 {cells[6:]}")
                code = code.upper()
                if not re.fullmatch(r"[0-9]{4}", prefix) or not re.fullmatch(r"[0-9A-F]+", code):
                    errors.append(f"{at}: 代码格式不对 {prefix},{code}")
                    continue
                if kind not in TYPES:
                    errors.append(f"{at}: 未知类型 {kind!r}")
                    continue
                key = (scheme, prefix, code, kind)
                value = (city, line, station)
                if key in seen:
                    if seen[key][0] != value:
                        warnings.append(f"{at}: 与 {seen[key][1]} 重码，沿用前者 {seen[key][0][1:]} / {value[1:]}")
                    continue
                seen[key] = (value, at)
                rows.append((scheme, prefix, code, city, kind, line, station, station_en))
    return rows


def load_card_names(errors):
    names = {}
    with open(DATA / "card-names.csv", encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            iin, name = row["IIN"].strip(), (row["Name"] or "").strip()
            if not re.fullmatch(r"[0-9]{8,16}", iin):
                errors.append(f"card-names.csv: IIN 格式不对 {iin!r}")
            elif name:
                names[iin] = name
    return sorted(names.items())


def read_meta(path: Path) -> dict:
    if not path.exists():
        return {}
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return dict(db.execute("SELECT key, value FROM meta"))
    finally:
        db.close()


def next_version(content: str) -> int:
    """yyyyMMddNN。内容没变就沿用，变了一定比上一版大。"""
    last = read_meta(TARGET)
    version = int(last.get("version", 0))
    if last.get("content") == content:
        return version
    return max(version + 1, int(date.today().strftime("%Y%m%d")) * 100 + 1)


def load_discounts(cities, devices, errors, warnings):
    """累计优惠：每条必须有来源与核对日期，半年没核对的提醒。"""
    document = json.loads((DATA / "monthly-discounts.json").read_text(encoding="utf-8"))
    codes = {c["code"] for c in cities}
    lines = {}
    for _, _, _, city, kind, line, _, _ in devices:
        lines.setdefault((city, kind), set()).add(line)
    seen = {}
    for item in document["discounts"]:
        at = f"monthly-discounts.json {item.get('id')}"
        try:
            city, kinds, tiers = item["city"], item["kinds"], item["tiers"]
            starts, checked = date.fromisoformat(item["starts"]), date.fromisoformat(item["checked"])
            ends = date.fromisoformat(item["ends"]) if "ends" in item else date.max
            item["id"], item["name"]
        except (KeyError, ValueError) as error:
            errors.append(f"{at}: 缺项或日期不对 {error}")
            continue
        if city not in codes:
            errors.append(f"{at}: 未知城市 {city}")
        for kind in kinds:
            if kind not in TYPES:
                errors.append(f"{at}: 未知类型 {kind}")
        for line in item.get("excludes", []):
            if not any(line in lines.get((city, kind), ()) for kind in kinds):
                errors.append(f"{at}: 站点库里没有线路 {line}")
        steps = [tier["from"] for tier in tiers]
        if not steps or steps[0] != 0 or steps != sorted(set(steps)) or not all(0 < tier["percent"] <= 100 for tier in tiers):
            errors.append(f"{at}: 档位须从 0 起升序，折扣在 1 到 100 之间")
        if not item.get("sources") or not all(s.get("title") and re.match(r"https?://", s.get("url", "")) for s in item["sources"]):
            errors.append(f"{at}: 缺来源")
        if ends < starts:
            errors.append(f"{at}: 截止早于开始")
        for other_starts, other_ends in seen.get(city, []):
            if starts <= other_ends and other_starts <= ends:
                errors.append(f"{at}: 与同城另一条的有效期重叠")
        seen.setdefault(city, []).append((starts, ends))
        if ends >= date.today() and (date.today() - checked).days > 180:
            warnings.append(f"{at}: 上次核对是 {checked}，请重新核对")
    return document


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="只校验")
    args = parser.parse_args()

    errors, warnings = [], []
    cities = load_cities()
    devices = load_devices(cities, errors, warnings)
    names = load_card_names(errors)
    rules = json.loads((DATA / "line-rules.json").read_text(encoding="utf-8"))
    discounts = load_discounts(cities, devices, errors, warnings)
    upstream = json.loads((DATA / "upstream.json").read_text(encoding="utf-8"))

    for message in warnings:
        print("警告", message, file=sys.stderr)
    for message in errors:
        print("错误", message, file=sys.stderr)
    print(f"{len(devices)} 条站点，{len(names)} 个卡名，{len(rules['rules'])} 条线路规则，{len(discounts['discounts'])} 条累计优惠；"
          f"{len(errors)} 个错误，{len(warnings)} 个警告")
    if errors:
        return 1
    if args.check:
        return 0

    RESOURCES.mkdir(parents=True, exist_ok=True)
    target = TARGET
    staging = target.with_suffix(".tmp")
    staging.unlink(missing_ok=True)
    db = sqlite3.connect(staging)
    db.executescript("""
        CREATE TABLE city (code TEXT PRIMARY KEY, name TEXT NOT NULL, province TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE card_name (iin TEXT PRIMARY KEY, name TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE device (
            id INTEGER PRIMARY KEY, scheme TEXT NOT NULL, prefix TEXT NOT NULL, code TEXT NOT NULL,
            city TEXT NOT NULL, kind TEXT NOT NULL, line TEXT NOT NULL, station TEXT NOT NULL, station_en TEXT NOT NULL
        );
        CREATE TABLE document (name TEXT PRIMARY KEY, json TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
    """)
    db.executemany("INSERT INTO city VALUES (?,?,?)", sorted((c["code"], c["cityZh"], c["province"]) for c in cities))
    db.executemany("INSERT INTO card_name VALUES (?,?)", names)
    db.executemany("INSERT INTO device (scheme,prefix,code,city,kind,line,station,station_en) VALUES (?,?,?,?,?,?,?,?)", devices)
    db.executescript("""
        CREATE INDEX device_lookup ON device (scheme, prefix);
        CREATE INDEX device_city ON device (city);
        CREATE INDEX device_code ON device (scheme, code);
    """)
    # 来源与备注只供维护，不编进 App
    for item in discounts["discounts"]:
        item.pop("sources", None)
        item.pop("note", None)
    for name, document in [("line-rules", rules), ("monthly-discounts", discounts)]:
        db.execute("INSERT INTO document VALUES (?,?)", (name, json.dumps(document, ensure_ascii=False, separators=(",", ":"))))
    db.execute("INSERT INTO meta VALUES ('format', ?)", (str(FORMAT),))
    db.execute("INSERT INTO meta VALUES ('upstream', ?)", (upstream["commit"],))
    content = hashlib.sha256("\n".join(db.iterdump()).encode()).hexdigest()
    version = next_version(content)
    db.executemany("INSERT INTO meta VALUES (?,?)", [("content", content), ("version", str(version))])
    db.commit()
    db.execute("VACUUM")
    db.close()
    os.replace(staging, target)
    print(f"已写入 {target.relative_to(ROOT)}，版本 {version}（{target.stat().st_size // 1024} KB）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
