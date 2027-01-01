# AGENTS.md

写给参与「过闸」开发的人和编程助手：怎么跑起来、没有 NFC 时怎么调试、数据怎么维护、改东西要守哪些规矩。功能介绍见 [README.md](README.md)。

## 目录

- `App/`：iPhone、iPad 与 Mac 的界面，UIKit
- `Packages/TransitKit/`：读卡、解析、统计，不依赖界面，在 Mac 上就能测
- `Data/`：站点、线路、卡名等源数据，编译成内置的 SQLite
- `tools/`：数据编译、语言文件同步、Android 读卡工具

`Gateline.xcodeproj`、`App/Info.plist`、`App/Gateline.entitlements` 都由 `project.yml` 生成，不进 Git，不要手改了指望留下。增删源文件或改了 `project.yml` 后重跑 `xcodegen`。

## 构建与测试

需要 Xcode 与 XcodeGen（`brew install xcodegen`）。

```bash
xcodegen
```

```bash
swift test --package-path Packages/TransitKit
```

编译模拟器版：

```bash
xcodebuild -project Gateline.xcodeproj -scheme Gateline -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

装进已启动的模拟器，带示例卡打开：

```bash
xcrun simctl install booted build/DerivedData/Build/Products/Debug-iphonesimulator/Gateline.app
```

```bash
xcrun simctl launch --terminate-running-process booted com.zaochih.gateline.dev -DemoCards
```

编译 Mac 版（Mac Catalyst，与 iOS 同一个 App）：

```bash
xcodebuild -project Gateline.xcodeproj -scheme Gateline -configuration Debug -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= MAC_ENTITLEMENTS=App/MacLocal.entitlements CLOUD_CONTAINER= build
```

带示例卡打开：

```bash
open -n build/DerivedData/Build/Products/Debug-maccatalyst/Gateline.app --args -DemoCards
```

iPad 与 Mac 没有 NFC，要外接读卡器（`CardReaderWatcher`）：接上后底部提示放卡，放上去就读；没接时不显示。带 `-DemoReader` 可以看接上后的样子。

Debug 版叫「过闸 β」，标识是 `com.zaochih.gateline.dev`，与 TestFlight、App Store 的「过闸」（`com.zaochih.gateline`）是两个 App：可以同时装着，卡片各存各的，试东西、截图都不会动到真实的卡。要把真实的卡拿过来，用导出与导入。

`TransitKit` 的测试不依赖 iOS，在 Mac 上直接跑。

提交前：改了解析、统计或数据，跑一遍测试；改了界面，至少编译一次，并在模拟器里看过。

## 装到 iPhone

维护者直接用仓库里的工程就行。别人要把开发者团队和应用标识换成自己的：在 `build/install` 里的副本上改，不动仓库里的文件。

免费账号能装，但**不能读卡**：Apple 不向免费账号开放「NFC Tag Reading」（见[各类账号支持的功能](https://developer.apple.com/help/account/reference/supported-capabilities-ios)）。装上后用示例数据看界面，7 天后打不开，重装一遍即可，已存的卡还在。只改界面的话，用模拟器更省事。

1. 在 Xcode 的 Settings → Accounts 里登录苹果账号。编程助手不要代输密码。
2. 用数据线连上 iPhone，解锁并点「信任」，在「设置 → 隐私与安全性 → 开发者模式」里打开并重启。没有这一项时，先连着 Xcode 等一会儿。
3. 查手机的 UDID，选真机：

   ```bash
   xcrun devicectl list devices
   ```

4. 查团队编号 `teamID`。证书名字后面括号里的不是团队编号，不要用那个：

   ```bash
   defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier | grep -E 'teamID|teamName'
   ```

5. 复制一份，把 `com.zaochih` 换成 `com.u` 加小写的团队编号。每次换出来都一样，重装才能覆盖旧版，卡片也才还在：

   ```bash
   mkdir -p build/install
   rsync -a --delete --exclude .git --exclude /build --exclude /Backups --exclude /TestFlight --exclude .build ./ build/install/
   cd build/install
   TEAM=自己的团队编号
   ID=$(echo "$TEAM" | tr 'A-Z' 'a-z')
   sed -i '' -e "s/N6YG3CDLNX/$TEAM/g" -e "s/com\.zaochih/com.u$ID/g" project.yml
   xcodegen
   ```

6. 免费账号重装时，先把旧的描述文件移到废纸篓。没过期的 Xcode 会接着用，重装了到期时间也不变：

   ```bash
   find ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles -name '*.mobileprovision' -exec grep -qF "com.u$ID.gateline" {} \; -exec mv {} ~/.Trash/ \;
   ```

7. 构建。付费账号（会在自己的账号里新建一个 iCloud 容器，建了不能删）：

   ```bash
   xcodebuild -project Gateline.xcodeproj -scheme Gateline -configuration Debug -destination 'id=手机的UDID' -derivedDataPath ../install-dd -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
   ```

   免费账号在末尾多写两项，去掉 NFC、iCloud 与推送的权限，否则签名会失败：

   ```bash
   xcodebuild -project Gateline.xcodeproj -scheme Gateline -configuration Debug -destination 'id=手机的UDID' -derivedDataPath ../install-dd -allowProvisioningUpdates -allowProvisioningDeviceRegistration build CODE_SIGN_ENTITLEMENTS= CLOUD_CONTAINER=
   ```

8. 安装。第一次打开提示「不受信任的开发者」时，到「设置 → 通用 → VPN 与设备管理」里信任自己的账号：

   ```bash
   xcrun devicectl device install app --device 手机的UDID ../install-dd/Build/Products/Debug-iphoneos/Gateline.app
   ```

9. 带示例卡打开：

   ```bash
   xcrun devicectl device process launch --terminate-existing --device 手机的UDID com.u$ID.gateline.dev -- -DemoCards
   ```

没有付费账号又想要真卡的数据，可以请别人用过闸读卡后导出 `.gateline`，或用 `tools/CardProbe`（只读的 Android 工具）读，再到「设置 → 导入」。

## 示例数据

### 自带的示例卡

启动参数只在 Debug 版里有效。在 Xcode 里加到 Product → Scheme → Edit Scheme → Run → Arguments；命令行直接写在 `simctl launch` 后面。从主屏幕点开不带参数，看到的是真实数据。

| 参数 | 作用 |
| --- | --- |
| `-DemoCards` | 载入虚构的卡。存在临时目录，每次启动重新生成，不影响已存的卡 |
| `-DemoMany` | 再多加十几张，看卡多时的列表 |
| `-DemoHint` | 只显示贴卡提示 |
| `-DemoReader` | iPad 与 Mac：假装接了读卡器 |
| `-DemoRead` | 假装读到一张新卡 |
| `-DemoReread` | 假装读到存过的卡 |
| `-DemoNew` | 假装存过的卡多了三条新记录 |
| `-OldNFC` | 真机：当作 iOS 26.4 以前的系统，读卡时不能中途改换找哪种卡 |
| `-nameLanguage english` | 站名用英文，另有 `original`、`app`、`simplified`、`traditional` |

除 `-nameLanguage` 与 `-OldNFC` 外，其余都要与 `-DemoCards` 同用。**尤其是 `-DemoRead`：它会先删掉列表里的第一张卡，单独用删的就是真实的卡。**

### 自己造一张

App 只存卡内原文，不存解析结果，所以造数据就是写十六进制原文。两种办法：

**改 `App/Support/DemoCards.swift`。** 适合长期留着的例子。`journey(…)` 造交通联合的行程记录，`fare(…)` 造交易记录，写好后加进 `store()` 里的列表。

**写一个 `.gateline` 文件导入。** 适合临时试，不用重新编译。它就是 JSON：

```json
[
  {
    "id": "",
    "name": "示例卡",
    "snapshot": {
      "readAt": "2026-12-30T12:00:00Z",
      "wallets": [
        {
          "application": "tUnion",
          "balance": 8340,
          "files": {
            "15": "016500000000000001020310477009876543210120240101203412310000",
            "17": "000001562900290000010100"
          },
          "records": [
            { "sfi": 30, "hex": "040000413100000001010001002100000000000190000020942026122718351229000000290000000000000000000000" }
          ]
        }
      ]
    }
  }
]
```

先带 `-DemoCards` 启动，再导入，就不会混进已存的卡：

```bash
xcrun simctl openurl booted "file:///绝对路径/sample.gateline"
```

- `application`：`tUnion`、`cityUnion`、`shenzhen`、`wuhan`、`tianfu`、`lingnan`。日本卡与八达通写在 `snapshot.feliCa`，`wallets` 留空数组。
- `balance`：人民币与港币以分为单位，日元以元为单位。
- `files`：键是文件号的两位十六进制，`15` 里有卡号，`17` 里有城市与卡种。
- `records`：`sfi` 写**十进制**，24 是交易记录（卡内的 `18`），30 是行程记录（`1E`）。新的在前。
- 同一个卡号会并进已有的卡，要当新卡就换卡号。
- 行程记录共 48 字节：类型 1（`03` 进站、`04` 出站、`06` 单次刷卡、`08` 取消进站）、终端号 8、行业 1（`01` 轨道、`02` 公交）、线路与站点 7、金额 4、余额 4、时间 7（BCD）、城市 2、机构 8，其余补零。各地写法有出入，完整布局见 `RecordFields.swift`，线路与站点的代码在 `Data/stations/`。

最省事的是从现成的改：在示例卡的卡片页选「导出原始数据」，得到的 `.json` 也能导入。

### 真实的卡

真实的卡号和行程是隐私。`Backups/`、`TestFlight/` 已忽略，不要把真卡导出的文件、含真实卡号的截图或日志放进提交、issue 或测试里。要用真卡的记录做测试，只留有关的那一两条，并把卡号换成编的。

## 界面

- 用 UIKit，不用 SwiftUI。唯一的例外是统计页的柱状图（Swift Charts）。
- 列表要清爽：不加装饰图标，尤其是文字图标；想更清楚，先减少内容、调整排版。
- 文案从简，界面看得明白的不另写说明，不到处用「·」分隔。优先用 iOS 的说法，如「取消全选」。
- 卡片之间的间距用 `CardSpacing`，金额与日期用 `Format`，不要各写各的。
- 汉字的字形系统按界面语言选，不看文字本身。显示站名与线路用 `UILabel.show(_:names:)`，日文站名才是日文的字形。
- 日元与人民币不相加、不换算。两种同时出现时，日元写作「JP¥」。
- 标签在 iPhone 上放底部；iPad 横放时是侧边栏，竖放时由系统收到顶上；Mac 放在窗口顶上。
- 改布局后看一下深色模式、横屏两列、iPhone Duo 展开后的两栏，以及 iPad 横竖屏与 Mac。

## 界面文字

写成 `String(localized: "中文原文")`，一句话一个键，不要拿几段拼。

**提取是自动的。** iOS 的 Debug 编译后（Mac 版不跑），`tools/sync_strings.py` 会把新增的文字写进 `App/Localizable.xcstrings`，删掉不用的，并在注释最后一行写明用在哪里。编译之后语言文件有改动是正常的，与代码一起提交：

```text
日期格式，不是普通文字：d 是几号，如「27日」。按该语言的写法改，字母不能译
用在：卡片页、新卡、行程列表（Style.swift）
```

- 「用在：」那一行会被重写，不要手改。说明写在它前面。
- 有占位符的、单看不知道意思的，要写说明：占位符是什么、出现在什么场合。

另外两处不会自动补，要手动加：

- `App/Terms/`：`TransitKit` 与站点库里的固定用语，如「地铁」「交通联合」，在界面上用 `.term` 取译文。一个词只放一处。Xcode 保存时会把键重新排序，所以按类目分文件：
  - `TermsCards`：卡片标准与卡种
  - `TermsChongqing`：重庆专有的
  - `TermsTransport`：交通方式
  - `TermsPayments`：充值与消费
  - `TermsFields`：原始数据里的字段名
- `App/zh-Hans.lproj/InfoPlist.strings`：系统弹窗里的说明与文件类型名。

现有简体中文（原文）、繁体中文与英语。站名、线路名、城市名与卡名是数据，不在这些文件里。

- 改了中文原文，或新加了文字，繁中与英语也一起补上。
- 繁中以台湾 iOS 的用语为主，如「設定」「儲存」。系统里的名称照 Apple 官方译法，如「服務模式」与 Service Mode。
- 英语按英文 iOS App 自己的说法写，不逐词对译：短，用美国交通机构常见的叫法，如进站、出站作 Entry、Exit，上车、下车作 Board、Exit；「余额 2.30」作「2.30 left」。
- 日期格式、折扣、单复数各语言写法不同，照注释改，不要直译。折扣的占位符在中文里是折数（`8`），其他语言里是减去的百分比（`20%`）。

### 交给别人翻译

每种语言导出一个 `.xcloc`，所有要翻译的文字与说明都在里面，`ja` 换成要翻译的语言：

```bash
xcodebuild -exportLocalizations -project Gateline.xcodeproj -localizationPath build/translations -exportLanguage ja CODE_SIGNING_ALLOWED=NO
```

对方有 Mac 的，用 Xcode 打开 `.xcloc` 直接填；没有的，把里面 `Localized Contents` 下的 `.xliff` 发过去，用 Poedit 等能编辑 XLIFF 的软件填。改完放回原处再导入：

```bash
xcodebuild -importLocalizations -project Gateline.xcodeproj -localizationPath build/translations/ja.xcloc CODE_SIGNING_ALLOWED=NO
```

导出会把 `App/Localizable.xcstrings` 里个别文字标成过时，编译一次 Debug 就恢复。新语言还要写进 `project.yml` 的 `CFBundleLocalizations`，再跑 `xcodegen`。

### 出处对应表

源文件由脚本查出，页面靠 `tools/string-pages.csv` 对应，三列是 `Source,Symbol,Page`：

```csv
Source,Symbol,Page
EventViewController.swift,,记录详情
EventViewController.swift,RawEventViewController,原始数据
Style.swift,Format.month,卡片页
Style.swift,Format.month,统计
TermsCards.xcstrings,学生卡,卡片信息
```

- `Symbol` 留空指整个文件，也可以写到类型或「类型.成员」，以最具体的为准。固定用语的 `Symbol` 是那个词。
- 用在几个页面就写几行，不要写「多处共用」。
- 页面用界面上的叫法，与表里已有的一致。

什么时候要改：

- 新加了含界面文字的源文件：补一行。漏了编译时会警告。
- 新页面用到了已有的共用代码，如 `Format`、`EventCell`、`LimitedParsingHint`：给那几行加上新页面。**这种情况没有警告，要自己记得。**
- 源文件改名或删除：改掉或删掉对应的行。

## 站点数据

源文件都在 `Data/` 下，编译成一个 SQLite 内置进 App，两者一起提交。数据只随安装包更新，不从网上下载。内容有变动，版本号（日期 + 序号）会自动加一。

- `Data/stations/<省>/<市>/*.csv`：格式为 `前缀,代码,类型,线路,站点[,英文站名]`。文件名后缀决定卡系：`tu` 交通联合、`cu` 城市一卡通、`yct` 岭南通、`mpass` 澳门通。代码还不知道时可以留空，先登记线路与站点，不编进站点库。
- `Data/card-names.csv`：卡号前缀对应的卡名，`Issuer` 是发卡机构代码，显示机构名称时用。卡号里没有前缀的（岭南通、旧版畅通卡、八达通、日本各品牌等）在 `Data/card-names-other.csv`，以代号查；`City` 是发卡城市，卡里读不出时用。岭南通各地的卡，代号是 `lingnan-` 加发卡地代码（十进制）。卡名只在这两处维护，不写进代码或语言文件。
- `Data/names-en.csv`：车站与线路的英文名，按城市代码与中文名对应；卡名与累计优惠的名称不属于哪个城市，城市留空。「1号线」「898路」这类由代码转换，不用写。拼音相同的城市（福州与抚州）编译时自动加省份，如 Fuzhou (Fujian)；卡名撞了的（台州通与泰州通）在末尾写上省份，漏了编译时会警告。卡名从简：「某某通」作「Xx Tong」，「交通一卡通」作 Transit Card，「全国」「互联互通」「IC」不译。没有官方英文名的用通行写法，出处写在 `Note` 里。重庆的取自官网线网图，与官网英文站名表不同的写在 `Note` 里。
- `Data/line-colors.csv`：线路的标志色，六位十六进制，出处写在 `Note` 里。没有登记的线路不标颜色。重庆以外的取自 Wikidata 与英文维基百科，与 rmg-palette 三者中至少两者相近（CIEDE2000 色差不超过 6）才收；这三处定不下来的，再看运营方公布的颜色、中文维基百科、OpenStreetMap 与[地铁通](https://www.metroman.cn/lines)（它的配色普遍调亮过，只用来判断哪个来源的色相对，不照抄色值），查不到或对不上的留空。重庆的色号取自《轨道交通客运服务标志标准》DBJ50/T-274-2024 表 3.4.2，标准只给潘通色号，色值按 PANTONE Solid Coated 换算。
  线路标签默认写白字；底色太浅（白字的 APCA Lc 不到 37 左右）才写黑字，见 `BadgeView`。
- `Data/hant-characters.csv`：简繁逐字对照。`Traditional` 留空的字有几种写法，不能自动转。只收用到的字，新站名带来的字缺了，编译时会警告。
- `Data/names-hant.csv`：带有上述留空的字的站名、线路名、城市名与卡名（后两种城市留空），逐个写明繁体，依据或存疑写在 `Note` 里。新加的站名缺了这一条，编译时会警告，App 里照简体显示。
- `Data/japan-stations.csv`、`Data/japan-buses.csv`：日本交通系 IC 的车站与巴士公司。车站代码依次是地区、线区、站序，各两位十六进制。车站的代码还不知道时可以留空，先登记站名与译名，不编进站点库；有了记录再填上。
- `Data/japan-names.csv`：日本车站、线路与运营公司（铁路、巴士）的译名，每个名称一行。整理自 Wikidata，汉字的中文逐字转换。
  - 同名而读法不同的（东京与大阪的「日本橋」），`Context` 留空的那行不写英文，另按 `Context` 各写一行：车站写线路，线路写车站。
  - 汉字之间的「ヶ」「が」「ツ」中文不写，「ノ」「の」作「之」。假名站名用运营方官网的中文名，如「すずかけ台」作「铃悬台」；官网与逐字转换不同的也以官网为准，如 JR 北海道的「新千歳空港」作「新千岁机场」（各站五语对照在官网 `global/pdf/station01.pdf` 至 `station12.pdf`）。官网没有的，或中文版也只写罗马字的（「ニセコ」写 Niseko），用中文维基百科等处的通行写法，都没有才把简繁留空，App 里照日文显示。
  - 新加的车站、线路或公司缺了译名，编译时会警告。
- `Data/agencies.csv`：行程记录里的收单机构，即布放终端、上送交易的一方，多为卡公司，不一定是开车的地铁或公交公司，`机构,城市,名称,依据`，前两列各四位；个别机构字段不带城市的（福州地铁），机构写满十六位。
- `Data/provinces.csv`：交通联合 17 文件里的省级代码。
- `Data/manufacturers.csv`：芯片（`chip`）与制卡（`card`）机构的备案号，取自 TrafArch，另有用户确认后补的（制卡 `0090` 厦门易联众）。同一个号在两类里可能是不同的机构。
- `Data/line-rules.json`：公交线路号解析规则，以及写错城市码的例外处理。

补站方法：在 App 里点开认不出的记录，进「原始数据」，点右上角「拷贝」，拿到整条记录的原始信息，再附上实际的城市、线路、站点和进出站。报 issue 也贴这一整段，不要只贴其中一行。

拷贝出来的有：App 与数据版本、卡名、现在显示成什么、金额与余额、扣款渠道、时间、终端、站点数据行，以及这笔在卡内各个文件里的原文和逐字段拆解。不含卡号，但有乘车时间与地点，公开贴出前自己看一眼。

看着整条记录判断，不要只照抄一个字段：

1. **先找站点代码。** 依次看行程记录（`SFI 1E`）的「线路与站点」、`SFI 1A` 的「进站站点」「出站站点」，以及 `19`、`07` 等各地自定的文件。同一条线多取几站的记录对照，找出哪几位随站点变、哪几位是闸机号。
2. **再看金额、时间与机构**，核对是不是说的那趟车，区分地铁与公交、本地与异地。
3. **哪里都没有站点代码，才退到终端号。** 它只对应那一台机具，确认过是哪个站才能登记，公交不要登记。

定下来后写进该城市的 CSV，按扣款的钱包选文件：交通联合放 `*tu.csv`，城市一卡通与深圳通、武汉通、天府通放 `*cu.csv`，岭南通放 `*yct.csv`。代码的位数与同一文件里别的站一致。

「站点数据行」是 App 按这一格式拟的草稿，如 `2900,77770099,地铁,,`，可以拿来改，不能直接当结论：代码可能带着闸机号，或者只是拆开的终端号，类型也是猜的。充值与日本的卡没有这一行。

日本的卡按「进站站点」「出站站点」的四位代码补进 `Data/japan-stations.csv`，前面的地区从「地区」那个字节取：最高两位是进站的，接着两位是出站的，如 `A0` 都是 `02`。

如果现有的字段拆不出站点，就要改解析规则（`Data/line-rules.json` 或 `RecordFields.swift`、`Decoder.swift`），并用这条记录写一个测试。

然后重新编译：

```bash
python3 tools/build_db.py
```

**累计优惠**在 `Data/monthly-discounts.json` 里维护（只算本地普通卡，`cardCities` 里的除外），每个城市一条：

- `city` 城市代码，`kinds` 计入累计的类型，`excludes` 排除的线路。
- `cardCities` 同享优惠的外地卡的发卡城市，`partners` 在外地也计入累计的城市与类型。两项都可以不写。
- `tiers` 各档位，`from` 为当月累计金额（分），`percent` 为达到后的折扣。
- `starts` / `ends` 有效期；规则变动时给旧记录补上 `ends`，另加一条新的。
- `checked` 核对日期，`sources` 来源；`sources` 和 `note` 只供维护参考，不编进 App。

缺来源、档位有误或同城有效期重叠都会编译报错；超过 180 天未核对会给警告。

同步上游数据（保留本地修改，冲突处留标记）：

```bash
python3 tools/sync_upstream.py
```

### 规矩

- 每条都要有依据：实卡记录、官方资料，或用户确认。推算出来的，在提交说明里写明怎么推的，不要写进各城市的 `README.md`。编号相近不算依据。
- 认不出的留空，不猜。公交不要按终端号标线路，车会换线。
- 站名用开通后的正式名称，不用工程名。英文名以官方线网图为准。
- 繁体站名逐字转换，不换成当地说法。一个简体对应几个繁体的字，按地名起源逐个考证，不能自动转。
- 负余额不一定是错的，上海等地的卡可以透支。
- 用了新的数据或代码来源，在 `THIRD_PARTY.md` 与 App 的致谢里写明，附上许可。

## iCloud 同步

容器是 `iCloud.com.zaochih.gateline`，写在 `project.yml` 的 `CLOUD_CONTAINER`。留空的版本不碰 CloudKit，设置里也没有这个开关；模拟器版与本机编译的 Mac 版没有权限，一碰就闪退，所以留空。要试同步，用签了名的真机版，Mac 上这样编译（第一次会把这台 Mac 登记到开发者账号，占一个名额）：

```bash
xcodebuild -project Gateline.xcodeproj -scheme Gateline -configuration Debug -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath build/mac-signed -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

- 收发在 `CloudSync`，用系统的 `CKSyncEngine`，存在用户自己的私有库里。每张卡一条记录，内容在加密字段里，记录名是卡片标识的哈希，不写卡号。默认关闭，示例卡不同步。
- 两个 App 用同一个容器，但从 Xcode 装的连开发环境，TestFlight 与 App Store 的连正式环境，数据互不相通：「过闸 β」里的卡不会同步到正式版，反过来也一样。
- 合并规则在 `SavedCard.merging`：记录取并集，卡名、置顶与每条备注各取后改的。必须与先后次序无关，再并一次也不变，否则两台设备会来回改个没完。改了就跑 `CloudSyncTests`，里面有几台假设备乱序同步。
- 宁可多留一张卡，不能少一张：一边删一边改的留着，退出或换了 iCloud 账号只关掉同步，不动本机的卡。
- 记录的写法变了、旧版读不了时，`CloudSync.version` 加一。

发布前还要做：

1. 用两台登录同一账号的设备试过。
2. 到 CloudKit 后台把结构部署到正式环境，否则 TestFlight 与 App Store 的版本同步不了。部署后字段不能删、不能改类型，所以先试通再部署。
3. 发布网站上改好的隐私政策。

## 代码

- 只存卡内原文，解析结果随时可以重算。改存储格式要能读旧文件，并先备份手机里的卡片再装。
- 卡名、置顶、备注要通过 `SavedCard` 的 `rename`、`pin`、`setNote` 改，才会记下修改时间，合并时要用。
- 改了解析规则，在 `Packages/TransitKit/Tests` 里加上对应的测试。
- 用户写的备注是用户的内容，不要改，也不要拿来当解析的开关。
- 注释写原因和依据，不复述代码。

## 提交

提交信息用 Conventional Commits，描述写中文，如 `fix: 滑动返回时搜索框停在原处`。编程助手只在用户明确要求时才提交、推送或装到手机。
