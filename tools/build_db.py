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
                if not re.fullmatch(r"[0-9]{4}", prefix) or (code and not re.fullmatch(r"[0-9A-F]+", code)):
                    errors.append(f"{at}: 代码格式不对 {prefix},{code}")
                    continue
                if kind not in TYPES:
                    errors.append(f"{at}: 未知类型 {kind!r}")
                    continue
                if code:
                    key = (scheme, prefix, code, kind)
                    value = (city, line, station)
                    if key in seen:
                        if seen[key][0] != value:
                            warnings.append(f"{at}: 与 {seen[key][1]} 重码，沿用前者 {seen[key][0][1:]} / {value[1:]}")
                        continue
                    seen[key] = (value, at)
                rows.append((scheme, prefix, code, city, kind, line, station, station_en))
    return rows


def load_card_names(cities, errors):
    names, codes = {}, {c["code"] for c in cities}
    with open(DATA / "card-names.csv", encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            iin, name = row["IIN"].strip(), (row["Name"] or "").strip()
            if not re.fullmatch(r"[0-9]{8,16}", iin):
                errors.append(f"card-names.csv: IIN 格式不对 {iin!r}")
            elif name:
                names[iin] = (name, None)
    # 卡号里没有发卡行识别码的卡，以代号查
    with open(DATA / "card-names-other.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            key, name, city = row["Key"].strip(), row["Name"].strip(), row["City"].strip()
            if not re.fullmatch(r"[a-z][a-z-]*(-[0-9]+)?", key) or not name or key in names:
                errors.append(f"card-names-other.csv: 代号不对、重复或没有卡名 {key!r}")
            elif city and city not in codes:
                errors.append(f"card-names-other.csv: 城市代码不对 {key},{city}")
            else:
                names[key] = (name, city or None)
    return sorted((key, name, city) for key, (name, city) in names.items())


METRO = ("東京地下鉄", "交通局", "大阪市高速電気軌道")


def load_japan(errors):
    """日本的车站：代码是地区、线区、站序；巴士公司另一份。"""
    def read(file, width):
        seen, uncoded = {}, []
        with open(DATA / file, encoding="utf-8", newline="") as f:
            for row in csv.DictReader(f):
                if not row["Code"]:
                    uncoded.append(row)
                    continue
                if not re.fullmatch(rf"[0-9A-F]{{{width}}}", row["Code"]) or row["Code"] in seen:
                    errors.append(f"{file}: 代码不对或重复 {row['Code']!r}")
                seen[row["Code"]] = row
        return sorted(seen.items()), uncoded

    def kind(operator, line):
        if "モノレール" in operator:
            return "单轨"
        if operator == "阪堺電気軌道" or "荒川線" in line:
            return "有轨电车"
        return "地铁" if operator.endswith(METRO) else "铁路"

    coded, uncoded = read("japan-stations.csv", 6)
    # 代码还不知道的先登记站名，不编进库
    known = {(r["Operator"], r["Line"], r["Station"]) for _, r in coded}
    for r in uncoded:
        if (key := (r["Operator"], r["Line"], r["Station"])) in known:
            errors.append(f"japan-stations.csv: {r['Station']} 已有代码或重复登记，删掉代码留空的那行")
        known.add(key)
    rows = [(code, kind(r["Operator"], r["Line"]), r["Line"], r["Station"], r["Operator"]) for code, r in [*coded, *(("", r) for r in uncoded)]]
    buses, unknown = read("japan-buses.csv", 4)
    if unknown:
        errors.append("japan-buses.csv: 代码不能留空")
    return rows, [(code, r["Operator"]) for code, r in buses]


def load_japan_names(stations, buses, errors, warnings):
    """日本车站、线路与公司的译名。同名而读法不同的，按 Context 分：车站写线路，线路写车站。"""
    known = {(station, line) for _, _, line, station, _ in stations} | {(line, station) for _, _, line, station, _ in stations}
    known |= {(name, "") for name, _ in known}
    known |= {(operator, "") for *_, operator in stations} | {(operator, "") for _, operator in buses}
    names = {}
    with open(DATA / "japan-names.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            key = (row["Name"], row["Context"])
            values = (row["English"], row["Simplified"], row["Traditional"])
            if key in names or not key[0] or bool(values[1]) != bool(values[2]):
                errors.append(f"japan-names.csv: 重复，或简繁只写了一种 {key}")
            names[key] = values
    if stale := sorted(names.keys() - known):
        warnings.append(f"japan-names.csv: 站点库里没有 {'、'.join(name for name, _ in stale)}")
    if missing := sorted({name for name, _ in known if name and not name.startswith("*")} - {name for name, _ in names} - NOT_STATIONS):
        warnings.append(f"japan-names.csv: 缺 {'、'.join(missing)}")
    return sorted((*key, *values) for key, values in names.items())


# 站点库里占着车站代码、其实不是车站的
NOT_STATIONS = {"ATMJRE外", "売店販売用", "琴電車掌端末", "琴電本社", "瓦事務", "築港営業所"}


def rule_lines(rules):
    """线路规则直接写出的线路名，站点文件里没有。"""
    for rule in rules["rules"]:
        line = rule.get("then", {}).get("line")
        if isinstance(line, str):
            yield from ((when["target"], line) for when in rule["when"] if "target" in when)


def load_english(rows, cities, extra, errors, warnings):
    """英文名：站点文件与城市表里带的，加上 names-en.csv 里另外整理的；后者为准。"""
    names, known = {("", c["cityZh"]): c["cityEn"] for c in cities}, set(extra)
    # 福州与抚州、苏州与宿州这样拼音相同的，写明省份
    shared = {c["cityZh"]: c for c in cities if sum(other["cityEn"] == c["cityEn"] for other in cities) > 1}
    for name, c in shared.items():
        names[("", name)] = f"{c['cityEn']} ({c['province']})"
    for _, _, _, city, kind, line, station, english in rows:
        known |= {(city, line), (city, station)}
        # 自行车桩之类的译名不可靠
        if english and station and (kind in ("地铁", "单轨", "轻轨", "有轨电车", "铁路", "城际", "磁浮", "快轨")):
            names.setdefault((city, station), english)
    seen = set()
    with open(DATA / "names-en.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            key, english = (row["City"], row["Name"]), row["English"].strip()
            if key in seen or not english or not english.isascii():
                errors.append(f"names-en.csv: 重复，或英文名不对 {key}")
            seen.add(key)
            names[key] = english
    public = {}
    for (city, name), english in names.items():
        if city:
            continue
        public.setdefault(english.casefold(), []).append(name)
    warnings += [f"names-en.csv: {'、'.join(same)} 的英文名相同，要加省份区分" for same in public.values() if len(same) > 1]
    missing = [name for city, name in sorted(seen - known)]
    if missing:
        warnings.append(f"names-en.csv: 站点库里没有 {'、'.join(missing)}")
    return sorted((city, name, english) for (city, name), english in names.items())


# 对照表只收用到的字，新站名带来的字要能发现漏收。简体独有的字看编码就知道，
# 下面这些在繁体里也有，但繁体站名多半写另一个字
MAYBE_SIMPLIFIED = set(
    "丑了仆价仿伙佣修借僵党具凄准几凶划刮卜卷厘只吁吃吊呆咨咽哄唇喂噪困坐坯夸奸它尸帘席并弦恤愈愿扎扣折抵拐拿挂挨挽捆捍搜斤斫暗札朴杯极柜核棱檗欲沾泛注浚漓焰玩症矩确私筱糊累耇胄腌膻致芸苔荐蒙蔑虫蜡蝎表豆跖辟适酸采雇"
    "与么优吨听坏异忏怜惊扑扰昵构沄泞炖痒离秘羡肮肴苧茧蒏蔂虮虱蚕触赶霉"
)
# 看编码像简体，其实繁体也这样写
SAME = set("晗浜垡坂岙")


def encodes(character, encoding) -> bool:
    try:
        character.encode(encoding)
        return True
    except UnicodeEncodeError:
        return False


def load_traditional(rows, extra, errors, warnings):
    """繁体：逐字对照，加上带一对多的字、已逐个考证过的名称。对照表里没写繁体的字不能自动转。"""
    characters = {}
    with open(DATA / "hant-characters.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            simplified, traditional = row["Simplified"], row["Traditional"]
            if len(simplified) != 1 or len(traditional) > 1 or simplified in characters:
                errors.append(f"hant-characters.csv: 重复，或不是一个字 {simplified!r}")
            characters[simplified] = traditional
    known = {(city, name) for _, _, _, city, _, line, station, _ in rows for name in (line, station)} | set(extra)
    names = {}
    with open(DATA / "names-hant.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            key, traditional = (row["City"], row["Name"]), row["Traditional"]
            if key in names or len(traditional) != len(key[1]):
                errors.append(f"names-hant.csv: 重复，或字数与原名不同 {key}")
            # 其余的字要与对照表一致，免得手误
            elif any(characters.get(a, a) not in ("", b) for a, b in zip(key[1], traditional)):
                errors.append(f"names-hant.csv: 与 hant-characters.csv 不一致 {key[1]} {traditional}")
            names[key] = traditional
    if stale := sorted(name for _, name in names.keys() - known):
        warnings.append(f"names-hant.csv: 站点库里没有 {'、'.join(stale)}")
    pending = sorted(name for city, name in known - names.keys() if any(characters.get(c) == "" for c in name))
    if pending:
        warnings.append(f"names-hant.csv: 有一对多的字，要考证后补上 {'、'.join(pending)}")
    unlisted = {c for _, name in known for c in name} - characters.keys() - SAME
    unlisted = sorted(c for c in unlisted if c in MAYBE_SIMPLIFIED or (encodes(c, "gb2312") and not encodes(c, "big5") and "\u4e00" <= c <= "\u9fff"))
    if unlisted:
        warnings.append(f"hant-characters.csv: 缺 {'、'.join(unlisted)}")
    return sorted(characters.items()), sorted((city, name, hant) for (city, name), hant in names.items())


def load_line_colors(rows, errors):
    """线路的标志色，六位十六进制。"""
    known = {(city, line) for _, _, _, city, _, line, _, _ in rows}
    colors = {}
    with open(DATA / "line-colors.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            key, color = (row["City"], row["Line"]), row["Color"]
            if key in colors or key not in known or not re.fullmatch(r"[0-9A-F]{6}", color):
                errors.append(f"line-colors.csv: 重复、站点库里没有，或颜色不对 {key} {color}")
            colors[key] = color
    return sorted((city, line, color) for (city, line), color in colors.items())


def load_agencies(cities, errors):
    """收单机构：机构与城市各四位，合起来是行程记录里机构字段的前八位。个别不带城市的写满十六位。"""
    codes = {c["code"] for c in cities}
    names = {}
    with open(DATA / "agencies.csv", encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            code, city, name = row["Code"].strip(), row["City"].strip(), (row["Name"] or "").strip()
            if not re.fullmatch(r"[0-9]{4}|[0-9]{16}", code) or city not in codes or not name:
                errors.append(f"agencies.csv: 代码、城市或名称不对 {code},{city},{name}")
            elif (key := code if len(code) == 16 else code + city) in names:
                errors.append(f"agencies.csv: 重复 {code},{city}")
            else:
                names[key] = name
    return sorted(names.items())


def load_issuers():
    """发卡机构代码对应的卡名。同一机构的卡叫法不同的，取第一个。"""
    names = {}
    with open(DATA / "card-names.csv", encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            issuer, name = (row["Issuer"] or "").strip(), (row["Name"] or "").strip()
            if issuer and name:
                names.setdefault(issuer, name)
    return sorted(names.items())


def load_provinces():
    with open(DATA / "provinces.csv", encoding="utf-8", newline="") as f:
        return [(row["Code"], row["Name"], row["Traditional"], row["English"]) for row in csv.DictReader(f)]


def load_manufacturers(errors):
    """芯片与制卡机构的备案号。同一个号登记过两家的都写上。"""
    names = {}
    with open(DATA / "manufacturers.csv", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            if row["Kind"] not in ("chip", "card") or not re.fullmatch(r"[0-9A-F]{4}", row["Code"]) or not row["Name"]:
                errors.append(f"manufacturers.csv: 类别、备案号或名称不对 {row}")
            names.setdefault((row["Kind"], row["Code"]), []).append(row["Name"])
    return sorted((kind, code, "、".join(found)) for (kind, code), found in names.items())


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
        for other in item.get("cardCities", []):
            if other not in codes or other == city:
                errors.append(f"{at}: cardCities 里的城市不对 {other}")
        for partner in item.get("partners", []):
            for kind in partner["kinds"]:
                if (partner["city"], kind) not in lines:
                    errors.append(f"{at}: 站点库里没有 {partner['city']} 的{kind}")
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
        for home in (city, *item.get("cardCities", [])):
            for other_starts, other_ends in seen.get(home, []):
                if starts <= other_ends and other_starts <= ends:
                    errors.append(f"{at}: 与同城另一条的有效期重叠 {home}")
            seen.setdefault(home, []).append((starts, ends))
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
    names = load_card_names(cities, errors)
    agencies = load_agencies(cities, errors)
    manufacturers = load_manufacturers(errors)
    japan_stations, japan_buses = load_japan(errors)
    japan_names = load_japan_names(japan_stations, japan_buses, errors, warnings)
    uncoded = sum(not row[0] for row in japan_stations)
    japan_stations = [row for row in japan_stations if row[0]]
    rules = json.loads((DATA / "line-rules.json").read_text(encoding="utf-8"))
    discounts = load_discounts(cities, devices, errors, warnings)
    # 城市名、卡名与优惠名不属于哪个城市，城市一栏留空
    extra = [*rule_lines(rules), *(("", c["cityZh"]) for c in cities), *(("", name) for _, name, _ in names),
             *(("", item["name"]) for item in discounts["discounts"])]
    english = load_english(devices, cities, extra, errors, warnings)
    hant_characters, hant_names = load_traditional(devices, extra, errors, warnings)
    line_colors = load_line_colors(devices, errors)
    uncoded_devices = sum(not row[2] for row in devices)
    devices = [row for row in devices if row[2]]
    upstream = json.loads((DATA / "upstream.json").read_text(encoding="utf-8"))

    for message in warnings:
        print("警告", message, file=sys.stderr)
    for message in errors:
        print("错误", message, file=sys.stderr)
    print(f"{len(devices)} 条站点（另有 {uncoded_devices} 个缺代码），{len(names)} 个卡名，{len(agencies)} 个机构，{len(japan_stations)} 个日本车站（另有 {uncoded} 个缺代码），{len(rules['rules'])} 条线路规则，{len(discounts['discounts'])} 条累计优惠；"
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
        CREATE TABLE card_name (iin TEXT PRIMARY KEY, name TEXT NOT NULL, city TEXT) WITHOUT ROWID;
        CREATE TABLE agency (code TEXT PRIMARY KEY, name TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE issuer (code TEXT PRIMARY KEY, name TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE province (code TEXT PRIMARY KEY, name TEXT NOT NULL, traditional TEXT NOT NULL, english TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE manufacturer (kind TEXT NOT NULL, code TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY (kind, code)) WITHOUT ROWID;
        CREATE TABLE device (
            id INTEGER PRIMARY KEY, scheme TEXT NOT NULL, prefix TEXT NOT NULL, code TEXT NOT NULL,
            city TEXT NOT NULL, kind TEXT NOT NULL, line TEXT NOT NULL, station TEXT NOT NULL, station_en TEXT NOT NULL
        );
        CREATE TABLE english_name (city TEXT NOT NULL, name TEXT NOT NULL, english TEXT NOT NULL, PRIMARY KEY (city, name)) WITHOUT ROWID;
        CREATE TABLE hant_character (simplified TEXT PRIMARY KEY, traditional TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE hant_name (city TEXT NOT NULL, name TEXT NOT NULL, traditional TEXT NOT NULL, PRIMARY KEY (city, name)) WITHOUT ROWID;
        CREATE TABLE line_color (city TEXT NOT NULL, line TEXT NOT NULL, color TEXT NOT NULL, PRIMARY KEY (city, line)) WITHOUT ROWID;
        CREATE TABLE japan_station (code TEXT PRIMARY KEY, kind TEXT NOT NULL, line TEXT NOT NULL, station TEXT NOT NULL, operator TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE japan_name (name TEXT NOT NULL, context TEXT NOT NULL, english TEXT NOT NULL, simplified TEXT NOT NULL, traditional TEXT NOT NULL, PRIMARY KEY (name, context)) WITHOUT ROWID;
        CREATE TABLE japan_bus (code TEXT PRIMARY KEY, operator TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE document (name TEXT PRIMARY KEY, json TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
    """)
    db.executemany("INSERT INTO city VALUES (?,?,?)", sorted((c["code"], c["cityZh"], c["province"]) for c in cities))
    db.executemany("INSERT INTO card_name VALUES (?,?,?)", names)
    db.executemany("INSERT INTO agency VALUES (?,?)", agencies)
    db.executemany("INSERT INTO issuer VALUES (?,?)", load_issuers())
    db.executemany("INSERT INTO province VALUES (?,?,?,?)", load_provinces())
    db.executemany("INSERT INTO manufacturer VALUES (?,?,?)", manufacturers)
    db.executemany("INSERT INTO english_name VALUES (?,?,?)", english)
    db.executemany("INSERT INTO hant_character VALUES (?,?)", hant_characters)
    db.executemany("INSERT INTO hant_name VALUES (?,?,?)", hant_names)
    db.executemany("INSERT INTO line_color VALUES (?,?,?)", line_colors)
    db.executemany("INSERT INTO japan_station VALUES (?,?,?,?,?)", japan_stations)
    db.executemany("INSERT INTO japan_name VALUES (?,?,?,?,?)", japan_names)
    db.executemany("INSERT INTO japan_bus VALUES (?,?)", japan_buses)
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
