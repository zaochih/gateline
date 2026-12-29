# 第三方内容

| 内容 | 来源 | 许可 | 在本仓库 |
| --- | --- | --- | --- |
| 站点、终端与卡名数据 | [domosekai/tripreader-data](https://github.com/domosekai/tripreader-data) 与贡献者，经 [HaoTian22/tripreader-data](https://github.com/HaoTian22/tripreader-data) 维护 | CC BY 4.0 | `Data/stations/`、`Data/card-names.csv` |
| 线路规则、城市代码 | [HaoTian22/TU-Reader](https://github.com/HaoTian22/TU-Reader) `fa2696e` | MIT | `Data/line-rules.json`、`Data/cities.csv` |
| 站点匹配次序、规则求值、记录字段含义 | 同上，用 Swift 重写 | MIT | `Packages/TransitKit` |
| 八达通与日本 IC 的服务代码、字段位置与分类 | [Lakr233/CoreExtendedNFC](https://github.com/Lakr233/CoreExtendedNFC) | MIT | `Packages/TransitKit` 的 `FeliCaReader.swift`，重写 |
| 卡内当月累计的位置 | [HaoTian22/TU-Reader](https://github.com/HaoTian22/TU-Reader) | MIT | `Packages/TransitKit` 的 `MonthlyDiscount.swift`，重写 |

武汉通、深圳通、岭南通的文件位置对照过 [iebb/TransitICReader](https://github.com/iebb/TransitICReader) 的公开说明，未复制代码。

对站点数据的修改以本仓库的 Git 历史为准；CC BY 4.0 要求保留署名、许可链接并注明有修改，App 的「致谢」页已包含。
许可全文在 `App/Licenses.txt`，App 内可查看。
