#!/usr/bin/env python3
"""把代码里的界面文字同步进语言文件，并在每条的注释末尾写明用在哪个页面、哪个文件。

Debug 编译完自动运行（project.yml 的 postBuildScripts）。提取用 Xcode 自带的 xcstringstool，
规则与在 Xcode 里编译相同：新增的补上，不用的删掉，已有译文的只标为过时。
注释里「用在：」那一行由这里重写，前面手写的说明不动。文件对应哪个页面记在 string-pages.csv。
"""
import csv, json, re, subprocess, sys, tempfile
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "App/Localizable.xcstrings"
PAGES = ROOT / "tools/string-pages.csv"
MARK = "用在："
DECLARATION = re.compile(r"^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|public|internal|final|static|override|lazy|weak|nonisolated|mutating|convenience|required|indirect)(?:\(set\))?\s+)*"
                         r"(class|struct|enum|extension|actor|protocol|func|var|let|init)\b\s*([\w.]*)")
TYPES = {"class", "struct", "enum", "extension", "actor", "protocol"}


def warn(text):
    print(f"warning: {text}")


def symbol(lines, line):
    """这一行在哪个类型的哪个成员里，如 CardsViewController.reload"""
    chain, indent = [], None
    for text in reversed(lines[:line]):
        found = DECLARATION.match(text)
        if not found or (indent is not None and len(found[1]) >= indent):
            continue
        indent = len(found[1])
        chain.insert(0, (found[2] in TYPES, found[3] or found[2]))
        if indent == 0:
            break
    names = []
    for is_type, name in chain:
        names.append(name)
        if not is_type:
            break
    return ".".join(names)


class Pages:
    def __init__(self):
        self.rows, self.used = defaultdict(list), set()
        with PAGES.open(encoding="utf-8", newline="") as file:
            for row in csv.DictReader(file):
                self.rows[row["Source"], row["Symbol"]].append(row["Page"])

    def find(self, source, name=""):
        """最具体的一行为准：类型.成员，再到类型，再到整个文件。固定用语的 Symbol 是那个词"""
        parts = name.split(".") if name else []
        for count in range(len(parts), -1, -1):
            key = (source, ".".join(parts[:count]))
            if key in self.rows:
                self.used.add(key)
                return self.rows[key]
        warn(f"tools/string-pages.csv 里没有 {source}，不知道它的文字显示在哪个页面")
        self.rows[source, ""] = []
        return []


def save(path, catalog, original):
    text = json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : ")) + "\n"
    if text != original:
        path.write_text(text, encoding="utf-8")
        print(f"已更新 {path.relative_to(ROOT)}")


def annotate(entry, usage):
    note = re.split(rf"(?:^|\n){MARK}", entry.get("comment", ""))[0].rstrip()
    entry["comment"] = "\n".join(filter(None, [note, MARK + usage if usage else ""]))
    if not entry["comment"]:
        del entry["comment"]
    # 与 Xcode 写出的顺序一致
    for name in sorted(entry):
        entry[name] = entry.pop(name)


def describe(places):
    """places：文件名 → 页面。同一批页面的文件合在一起"""
    groups = defaultdict(list)
    for source, pages in places.items():
        groups[tuple(pages)].append(source)
    return "；".join(("、".join(pages) + "（" + "、".join(files) + "）") if pages else "、".join(files) for pages, files in groups.items())


def main(folder):
    pages = Pages()
    sources = {path: path.read_text(encoding="utf-8").split("\n") for path in sorted((ROOT / "App").rglob("*.swift"))}

    # 删掉或改名的源文件，旧的编译结果还留着
    extracted = []
    for path in sorted(Path(folder).glob("*.stringsdata")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if Path(data["source"]) in sources:
            extracted.append((path, data))
    if len(extracted) < len(sources):
        return warn(f"{folder} 里的提取结果不全，语言文件未更新")

    original = CATALOG.read_text(encoding="utf-8")
    with tempfile.TemporaryDirectory() as folder:
        # 在副本上改，没有变化就不碰原文件。工具按文件名认表名，所以不能改名
        copy = Path(folder) / CATALOG.name
        copy.write_text(original, encoding="utf-8")
        command = ["xcrun", "xcstringstool", "sync", str(copy)]
        for path, _ in extracted:
            command += ["--stringsdata", str(path)]
        subprocess.run(command, check=True)
        catalog = json.loads(copy.read_text(encoding="utf-8"))

    uses = defaultdict(lambda: defaultdict(list))

    def add(key, path, line):
        known = uses[key][path.name]
        known += [page for page in pages.find(path.name, symbol(sources[path], line)) if page not in known]

    for _, data in extracted:
        for item in data["tables"].get("Localizable", []):
            add(item["key"], Path(data["source"]), item["location"]["startingLine"])
    for key, entry in catalog["strings"].items():
        annotate(entry, describe(uses[key]))
    save(CATALOG, catalog, original)

    # 固定用语不是从代码里提取的，写明出自哪里
    kit = {path.name: path.read_text(encoding="utf-8") for path in sorted((ROOT / "Packages/TransitKit/Sources").rglob("*.swift"))}
    cells = defaultdict(set)
    for path in sorted((ROOT / "Data").rglob("*.csv")):
        with path.open(encoding="utf-8-sig", newline="") as file:
            for row in csv.reader(file):
                for cell in row:
                    cells[cell].add(path.relative_to(ROOT).as_posix())
    for path in sorted((ROOT / "App/Terms").glob("*.xcstrings")):
        original = path.read_text(encoding="utf-8")
        catalog = json.loads(original)
        for key, entry in catalog["strings"].items():
            files = [name for name, text in kit.items() if f'"{key}"' in text]
            tables = sorted(cells[key])
            files += tables if len(tables) <= 2 else [f"Data 里的 {len(tables)} 份表"]
            if not files:
                warn(f"{path.name} 里的「{key}」没有地方用到")
            annotate(entry, describe({name: pages.find(path.name, key) for name in files}))
        save(path, catalog, original)

    for source, name in pages.rows.keys() - pages.used:
        if source.endswith(".swift") and source not in {path.name for path in sources}:
            warn(f"tools/string-pages.csv 里的 {source} 已经不在了")


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except Exception as error:  # 语言文件没同步上，不该让编译失败
        warn(f"没能同步语言文件：{error}")
