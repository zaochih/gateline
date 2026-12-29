# 过闸 Gateline

iPhone 交通卡读卡应用，用 UIKit 开发，支持 iOS 18+。

## 支持的卡片

交通联合、城市一卡通（住建部）、深圳通、武汉通、天府通、岭南通，以及八达通（仅余额）和日本交通系 IC（余额与记录，无站名）。一卡多钱包会分开显示。

## 导入与导出

都在「设置」里。

- **`.gateline`**：本质是 JSON，包含卡片原始数据、卡名和备注，旧版导出的 `.json` 也能导入。其他 App 里的 `.gateline` 可直接打开或分享给过闸。`tools/CardProbe` 是只读 Android 读卡工具，存的也是这种文件。
- **`.sqlite`**：支持导入读卡识途 Android 版导出的备份，保留卡名和备注，按卡内原始数据合并去重。目前支持交通联合和城市一卡通钱包。

## 构建与测试

先生成工程，再打开 `Gateline.xcodeproj`：

```bash
xcodegen
```

NFC 需要真机和付费开发者账号；模拟器可加启动参数 `-DemoCards` 加载测试卡。

核心逻辑在 `Packages/TransitKit`，不依赖 iOS，Mac 上直接跑测试：

```bash
swift test --package-path Packages/TransitKit
```

## 维护站点数据

源文件都在 `Data/` 下，编译成一个 SQLite 内置进 App，两者一起提交。内容有变动，版本号（日期 + 序号）会自动加一。

- `Data/stations/<省>/<市>/*.csv`：格式为 `前缀,代码,类型,线路,站点[,英文站名]`。文件名后缀决定卡系：`tu` 交通联合、`cu` 城市一卡通、`yct` 岭南通、`mpass` 澳门通。
- `Data/card-names.csv`：卡号前缀对应的卡名。
- `Data/line-rules.json`：公交线路号解析规则，以及写错城市码的例外处理。

补站方法：在 App 里点开对应记录，选「拷贝站点数据行」，填好线路和站名后贴进对应 CSV，再重新编译：

```bash
python3 tools/build_db.py
```

**累计优惠**在 `Data/monthly-discounts.json` 里维护（只算本地普通卡），每个城市一条：

- `city` 城市代码，`kinds` 计入累计的类型，`excludes` 排除的线路。
- `tiers` 各档位，`from` 为当月累计金额（分），`percent` 为达到后的折扣。
- `starts` / `ends` 有效期；规则变动时给旧记录补上 `ends`，另加一条新的。
- `checked` 核对日期，`sources` 来源；`sources` 和 `note` 只供维护参考，不编进 App。

缺来源、档位有误或同城有效期重叠都会编译报错；超过 180 天未核对会给警告。

同步上游数据（保留本地修改，冲突处留标记）：

```bash
python3 tools/sync_upstream.py
```

## 在线更新与发布（默认关闭）

默认不联网，数据随 App 更新。在 `project.yml` 里打开 `ONLINE_DATA` 再跑 `xcodegen` 即可启用。

启用后，App 每天最多检查一次 <https://data.gateline.zaochih.com/v1/manifest.json>，有更新时提醒，或按「静默更新」直接替换。内置数据始终保留，离线可用。卡里读出的原始数据都存在本机，更新站点库后旧记录会重新解析。

登录 `wrangler` 后可发布到 R2 的 `gateline-data` 存储桶（可先加 `--dry-run` 预览）：

```bash
python3 tools/publish_data.py
```

如果表结构或规则改到旧版 App 读不了，把 `tools/build_db.py` 的 `FORMAT` 和 `StationDatabase.format` 一起加一，同时改掉 `DataUpdater` 里的 `v1`，旧版会继续读旧目录。

数据与代码来源见 [THIRD_PARTY.md](THIRD_PARTY.md)。
