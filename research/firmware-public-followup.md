# B01A / STAROT B01AJ：公开固件来源定向追踪

日期：2026-12-01（Asia/Shanghai）。本轮只做公开网页搜索、网页文本 fetch，以及两份既有非敏感研究记录的只读复核；只新增本报告。

## 1. 结论

**未找到可公开下载且能追溯到 STAROT / B01AJ 的固件或资源文件、发布清单、校验和、GitHub Release 或可信历史镜像。** 没有候选包达到下载门槛，因此没有下载 APK、固件或其他样本，更没有执行目标代码或固件。这个结论只覆盖下述有限检索，不等于证明互联网上不存在文件。

有价值的新线索是日本 CheetahTALK 销售方仍在线的公开资料：它确实提到设备固件升级，但产品页明确型号为 **B02J**，不能当作 B01A/B01AJ 的包源或兼容性证据。国内历史官网入口当前返回 404；第三方镜像页主要提供的是手机 App，并非设备固件。

目前不具备镜像身份、机型匹配或可恢复刷写的依据，不建议试刷，也不建议拿其他机型/通用 SUOTA 镜像代替。

## 2. 已知前提：来自本次任务交接，而非本轮重新访问设备/API

- 用户实机已确认：项目 `STAROT / B01AJ`，固件 `0.03.27`，资源 `0.01.38`。
- 国内 `ota_check` 已有响应：`latest_firm=A.01.05`、`latest_res=A.01.03`，同时 `latest_version=true`，`firm/res` 为空。
- 国际旧地址 `137.116.130.235:6001` 的 `release/app` 曾发生一次 ReadTimeout。

这些事实本轮未独立重测，也没有读取原始敏感响应、账号数据或 SN。尤其：

1. `latest_*` 两个标签不构成固件下载链接；空 `firm/res` 未给出可追溯文件名。
2. 数值看似不同的两套版本不能直接排大小，亦不能据此认定“确有可升级版本但被隐藏”。`latest_version=true` 只能记录为这次响应的判断，后端规则未知。
3. 一次 ReadTimeout 不证明接口永久停服，也不能据此迁移到猜测的新域名、端口或对象路径。

## 3. 已 fetch 核验的公开 URL 与可信度

以下状态及内容均为本轮 `web_fetch` 结果。网页可能随时变化；没有把搜索摘要冒充正文证据。

| 来源 / URL | fetch 结果与直接证据 | 可信度及用途边界 |
|---|---|---|
| [国内历史官网入口](https://xiaobao.cmcm.com/) | HTTP 404，正文为 nginx `404 Not Found`。此 URL 来自下列第三方 App 页的明确官网链接。 | 当前可达状态：高；曾为官方入口：仅由第三方标注支持；不能据根页404推断整个业务域/API/存储均停服。未猜子路径。 |
| [日本 CheetahTALK 首页/FAQ](http://www.cheetahtalk.jp/) | HTTP 200。页脚标明进口销售方 ROYAL CORPORATION、开发方 Cheetah Mobile，并链接开发方网站；FAQ 多处明确要求 App 和翻译机固件保持最新，提到固件升级。App 名称为 CM Translator。页面仍显示2019年发布信息。 | 对其销售产品的官方销售方资料：较高；对 B01AJ 适配性：无直接证据。HTTP 页面且可能陈旧，不能当签名发布清单。 |
| [日本 CheetahTALK 产品页](http://www.cheetahtalk.jp/product/) | HTTP 200。规格明确 `型番 B02J`、BLE4.0、录音功能；FAQ 同样提及固件升级。已返回正文未见公开固件包/校验和/版本历史链接。 | **高价值排除证据**：虽外形及功能类似，但明确是 B02J，不能混同 B01A 或 B01AJ。 |
| [7230 小豹翻译 App 页](https://www.7230.com/d672053) | HTTP 200。声明版本1.1.6、包名 `com.cmcm.cmtranslator`、MD5 `4825E30518CD5C3AC65C92F17F82E4BE`；提供“安卓版下载”跳转。 | 第三方 App 镜像元数据：低至中。未下载或核对 APK，所列 MD5 是网页宣称的 **App MD5**，不是固件摘要或官方签名认证。 |
| [962 旧分支 App 页](http://www.962.net/azsoft/602658.html) | HTTP 200，但中文存在解码乱码；可直接辨认版本1.2.7、包名 `com.zhytek.translator`、MD5 `eb88524578eeda1acd60e9db1b474161`，以及指向上述官网的链接和 APK 下载链接。 | 第三方 App 镜像线索：低至中。乱码限制正文解释；只使用清晰可辨字段和链接。未访问 APK 下载链接。 |
| [安兔兔2018年体验文章](https://antutu.com/doc/115464.htm)（fetch 最终 URL：[正文](https://antutu.com/doc/115464)） | HTTP 200。2018-08-21文章说明旧 App 可查看固件、资源版本和SN；所述设备为单圆按键、磁吸充电的早期产品。 | 历史媒体背景：中。正文没有 B01AJ 的发布清单/下载文件，不将早期外形或版本页面套用到录音版硬件。 |
| [Residential Tech Today：CheetahTALK Plus 评测](https://restechtoday.com/cheetahtalk-plus-translator-review/) | HTTP 200。正文区分2019原版 CM Translator 与后来的带LCD屏、Wi-Fi的 Plus；Plus样机曾下载固件更新。正文带原版商店及众筹链接。 | 媒体背景：中。只证明相关产品存在升级场景；**Plus 不等于 B01A**。没有取得包 URL，不继续把其更新当目标镜像。 |
| [什么值得买 B01A 参数条目](https://wiki.smzdm.com/p/yem8z7o/canshu/) | HTTP 200，但 fetch 无可用正文。搜索摘要提到 B01A（录音版），未作为正文核验事实采用。 | 仅搜索发现线索，证据不足；不使用摘要中疑似混杂的联网参数。 |

没有对表中页面的所有站外链接进行递归抓取；本轮没有已核验的公开 GitHub 固件仓库或 Archive 固件快照可引用。

## 4. 有界检索日志及未命中

执行了6批定向 Web 搜索（共42条查询），每批只审阅搜索工具返回的有限结果。工具会合并不同查询的结果且截断来源列表，故下表的“未命中”仅指**本轮可见结果中没有得到可核验目标包源**，不是搜索引擎零结果计数，也不是全站/全网审计。

| 批次 | 查询（按提交顺序） | 可见结果判读 |
|---|---|---|
| 1（4条） | `"B01AJ"`；`"STAROT" "firmware"`；`"小豹" "B01A" "固件"`；`"小豹" "0.03.27"` | B01AJ/STAROT 出现商品编码、其他MCU和其他无关词命中；找到旧媒体/App页，无目标包。 |
| 2（8条） | `"B01AJ" firmware OTA STAROT`；`"B01AJ" 小豹`；`"STAROT" "translator" firmware`；`"小豹" "A.01.05"`；`"小豹" "0.01.38"`；`"B01A" "固件" 翻译棒`；`site:github.com "STAROT" translator`；`"137.116.130.235"` | 找到B01A商品参数摘要及STAROT商标等背景；没有明确文件名、发布记录或可信镜像。 |
| 3（8条） | `"小豹翻译棒" "固件" 下载`；`"STAROT" "OTA"`；`"B01A" "firmware" translator`；`"小豹" "A.01.03"`；`"com.cmcm.cmtranslator" github`；`"com.zhytek.translator" firmware`；`"小豹翻译棒" 官网 升级`；`"CheetahTalk" "firmware" download` | 得到App第三方页、早期测评、Plus评测。早期媒体“无需升级固件”属于未经硬件区分的评测观点，不能覆盖录音版；不采用该断言。 |
| 4（6条） | `"小豹翻译棒" "官网" "cmcm"`；`"B01A" "Cheetah"`；`site:github.com "cmtranslator"`；`site:github.com "B01AJ"`；`"小豹翻译棒" 固件 镜像 升级包`；`"CheetahTalk" firmware update download` | 找到明确国内官网链接、日本销售方FAQ；GitHub可见结果为其他翻译工具/无关内容，无目标Release。 |
| 5（8条） | `"B01AJ" "0.03.27"`；`"STAROT" "B01A"`；`"xiaobao.cmcm.com" firmware`；`"小豹翻译棒" site:web.archive.org`；`"CheetahTalk" firmware github`；`"xbtranslate.cmcm.com" "ota_check"`；`"0.03.27" "translator"`；`"B01AJ" "A.01.05"` | 未取得目标版本组合、API公开文档或固件快照；Archive可见命中是无关页面，未fetch。日本产品搜索提示 B02J，随后正文核验。 |
| 6（8条） | `site:github.com "小豹" "固件"`；`site:github.com "starot" "translator"`；`"B01AJ" OTA 固件`；`"B01A" "小豹" "升级"`；`"小豹" "0.03.27" "0.01.38"`；`"小豹" "A.01.05" "A.01.03"`；`"xiaobao.cmcm.com" "archive.org"`；`"Cheetah" "B01A" firmware download` | GitHub可见命中包括机器人SDK和无关翻译软件，不是翻译棒固件；其他“cheetah”固件搜索命中缺少本项目标识，未采信/下载。 |

没有搜索命中可证明两个版本对属于同一发布系列。未直接查询 GitHub 登录后代码搜索、未做仓库克隆、未做 Archive CDX 批量索引/通配下载；因此不宣称这些集合中不存在历史对象。

## 5. 与本地既有静态证据对照

本轮只读了[新版 OTA 研究](<firmware-ota-new.md>)及[旧版 OTA 研究](<firmware-ota-old.md>)：

- [新版报告21–30行](<firmware-ota-new.md#L21-L30>)说明国内检查返回 `firm/res` 字符串后才下载；本次交接的空字符串没有补齐文件来源。
- [新版报告34–58行](<firmware-ota-new.md#L34-L58>)说明国际链先查App支持版本，再按返回元数据查询设备版本；`firmware/resource` 各有 `file/md5/release`。现有已确认的 B01AJ 减少了项目标识不确定性，但没有替代真实发布清单。
- [新版报告60–70行](<firmware-ota-new.md#L60-L70>)指出旧实现依赖私有存储下载流程，源码中的认证配置与对象URL模板不是公开文件来源。**本轮不读取相关源码、不复制任何秘密、不使用认证配置、不访问存储容器或对象，也不尝试权限探测。**
- [旧版报告72–79行](<firmware-ota-old.md#L72-L79>)已区分协议家族指纹与具体芯片；2018年 LBFY01XK 拆机材料不能证明 B01A 的 SoC、Flash 或 bootloader。本轮未使用该拆机资料推导芯片。
- 这些本地报告是既有二次分析，不是本轮重新完整审计 APK；其中先前未确认的SN/版本状态，以本次任务明确提供的新事实为准，但不改动原报告。

## 6. 下一步可接受的证据与停止边界

可继续收集：厂商/销售方明确标注 `STAROT/B01AJ` 的公开发布清单、确切下载链接与摘要；用户合法持有并自行离线导出的原始升级缓存；带可信签名来源的完整App样本。优先索取原包、发布时间、机型/硬件修订号、资源配套关系与恢复说明，再离线解析身份信息。

本轮终点：**公开包源仍未补齐**。没有重试旧IP、没有再调国内API、没有伪造SN/旧版本、没有猜固件名、没有批量枚举、没有访问任何私有存储对象或容器、没有使用APK内嵌存储keys；没有蓝牙/设备/GUI/进程管理操作，没有读取 `auth.md` 或 `research/private`。除用于确认工作目录的 `pwd` 外未运行shell研究命令；未执行App、固件或下载样本。
