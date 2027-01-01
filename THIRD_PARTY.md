# 第三方内容

| 内容 | 来源 | 许可 | 在本仓库 |
| --- | --- | --- | --- |
| 站点、终端与卡名数据 | [domosekai/tripreader-data](https://github.com/domosekai/tripreader-data) 与贡献者，经 [HaoTian22/tripreader-data](https://github.com/HaoTian22/tripreader-data) 维护 | CC BY 4.0 | `Data/stations/`、`Data/card-names.csv` |
| 线路规则、城市代码 | [HaoTian22/TU-Reader](https://github.com/HaoTian22/TU-Reader) `fa2696e` | MIT | `Data/line-rules.json`、`Data/cities.csv` |
| 站点匹配次序、规则求值、记录字段含义 | 同上，用 Swift 重写 | MIT | `Packages/TransitKit` |
| 八达通与日本 IC 的服务代码、字段位置与分类 | [Lakr233/CoreExtendedNFC](https://github.com/Lakr233/CoreExtendedNFC) | MIT | `Packages/TransitKit` 的 `FeliCaReader.swift`，重写 |
| 日本的车站与巴士公司 | [soltia48/suica-viewer](https://github.com/soltia48/suica-viewer) | MIT | `Data/japan-stations.csv`、`Data/japan-buses.csv` |
| 上一份缺的日本车站（`Source` 栏为 nfcpy-suica-sample 的） | [m2wasabi/nfcpy-suica-sample](https://github.com/m2wasabi/nfcpy-suica-sample) | MIT | `Data/japan-stations.csv`，去掉废止的车站与线路名里的附注。`Source` 栏为 jrhokkaido-pdf 的站名取自 JR 北海道官网 |
| 日本车站、线路与公司的英文、中文名 | [Wikidata](https://www.wikidata.org/wiki/Wikidata:Licensing) | CC0 | `Data/japan-names.csv`，与站点对应后整理，少数补写或改正；部分假名站名取自运营方官网的中文版或中文维基百科的通行写法 |
| 各城市地铁线路的标志色（重庆除外） | [Wikidata](https://www.wikidata.org/wiki/Wikidata:Licensing)、[英文](https://en.wikipedia.org/)与[中文维基百科](https://zh.wikipedia.org/) | CC0、CC BY-SA 4.0 | `Data/line-colors.csv`，只取色值，逐条来源写在 `Note` 里；另与 [rmg-palette](https://github.com/railmapgen/rmg-palette)、[OpenStreetMap](https://www.openstreetmap.org/copyright)、[地铁通](https://www.metroman.cn/lines) 核对，没有复制它们的数据 |
| 国内车站与线路的英文名 | 多数查自[英文维基百科](https://en.wikipedia.org/)，其余见各行 `Note` | CC BY-SA 4.0 | `Data/names-en.csv`，只取名称，少数改正 |
| 日本新字体与繁体的对照 | [BYVoid/OpenCC](https://github.com/BYVoid/OpenCC) 的 `JPShinjitaiCharacters.txt`、`TSCharacters.txt` | Apache-2.0 | 只用来生成 `Data/japan-names.csv` 里的汉字站名，部分字改为地名用字 |
| 日本各品牌独有的服务代码 | [iebb/TransitICReader](https://github.com/iebb/TransitICReader) | BSD-3-Clause | `Packages/TransitKit` 的 `FeliCaReader.swift` |
| 简繁逐字对照 | [BYVoid/OpenCC](https://github.com/BYVoid/OpenCC) 的 `STCharacters.txt`、`TWVariants.txt` | Apache-2.0 | `Data/hant-characters.csv`，部分字改为地名用字，一对多的留空，只留用到的字 |
| 卡内当月累计的位置 | [HaoTian22/TU-Reader](https://github.com/HaoTian22/TU-Reader) | MIT | `Packages/TransitKit` 的 `MonthlyDiscount.swift`，重写 |
| 芯片与制卡机构的备案号、1A 的读法、1A 公交与轨道记录及历史字节的布局、福州 K 字头公交的线路号 | [TrafArch/TrafArch](https://github.com/TrafArch/TrafArch) | MPL-2.0 | `Data/manufacturers.csv`，由 `card_provider_registry.json` 转成 CSV，仍按 MPL-2.0；布局用 Swift 重写，在 `Packages/TransitKit` 的 `CardReader.swift`、`ChipInfo.swift`、`RecordFields.swift`；线路号写成 `Data/line-rules.json` 的一条规则 |
| PaSoRi 与透明传输的报文格式 | [yufunagi/nfctap](https://github.com/yufunagi/nfctap) | MIT 或 Apache-2.0，取 MIT | `Packages/TransitKit` 的 `ExternalReader.swift`，用 Swift 重写 |
| 记录前的图标 | [microsoft/fluentui-emoji](https://github.com/microsoft/fluentui-emoji) `1ffb34c` 的 Color 版 | MIT | `App/Assets.xcassets/Transit/`，去掉 iOS 不支持的滤镜，裁去上下空边并改名，单轨与高速列车两张对调使用 |

武汉通、深圳通、岭南通的文件位置对照过 [iebb/TransitICReader](https://github.com/iebb/TransitICReader) 的公开说明，未复制代码。岭南通各地的发卡地代码、卡名与城市（`Data/card-names-other.csv`）也取自该说明，原出处是读卡识途 1.7.17。

对站点数据的修改以本仓库的 Git 历史为准；CC BY 4.0 要求保留署名、许可链接并注明有修改，App 的「致谢」页已包含。
许可全文在 `App/Licenses.txt`，App 内可查看。
