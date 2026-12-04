# 新版 Android 分支：B01A 固件 OTA 与免刷机自动连接的静态证据

日期：2026-11-30（Asia/Shanghai）。本文件独立记录新版 `com.cmcm.cmtranslator` 1.1.6 的静态实现，不是刷机操作说明。

## 结论

- **存在真正的 Version1 / FEF5 / SUOTA 写入实现**，并非只剩升级界面；广播尾字节 `04` 在此 SDK 中属于 Version1。但这只证明客户端支持这类协议，**不证明已经找到适配本支 B01A 的固件或安全恢复手段**。
- 新版同时保留国内 `ota_check` 返回直接下载地址，以及国际 `release/app → release/device → Azure Blob` 两条路径。**没有调用任何接口，未取得服务器响应，因此没有可核实的具体固件文件名、完整可用 URL、版本或 MD5**。
- 客户端的 `Firmware CRC` 实为**全文件逐字节 XOR 的一个校验字节**；接口模型虽有 MD5，但已读升级链没有调用它做应用层比对。没有找到客户端签名校验不能推导出设备 bootloader 不验签。
- 已读链路没有 flash 读回备份、可靠回滚、双镜像切换/恢复或强制 bootloader 进入方式。当前不具备安全试刷条件。
- 自动扫描/指定地址重连是**主机 App/SDK 策略**，修改这些规则原则上无需刷硬件；未发现可写的“上电自动广播/永久自动连接”设备配置。存在休眠时间设置，但不能当成自动连接开关。

## 1. 范围、样本与实机边界

先读了[新样本说明](<cmcm/README.md#L13-L29>)及[只读 GATT 记录](<gatt-readonly.md#L14-L25>)。实现证据只取自[alternate-jadx](<cmcm/alternate-jadx>)中的两块真实方法 DEX；旧[DevUpdateAct](<jadx/sources/com/zhytek/translator/activity/DevUpdateAct.java#L70-L89>)和[DevUpdateModel](<jadx/sources/com/zhytek/translator/c/f.java#L7-L14>)仅作必要对照。**未用清零的恢复方法作为实现证据**。新版缺第三 DEX、完整 APK 官方签名认证，反编译也不是原始源代码；下文“未发现”均仅限已恢复并检查的代码。

B01A 来自用户实物标签；实际标准特征只证明 `AI Translator / Rev.D / Firmware 1.0 / Software 0.03.27`。**未读取私有 SN、私有 firmware/resource 版本；标准 Software Revision 不等价于升级 API 的 firm 参数**。[实机限制](<gatt-readonly.md#L19-L25>)。

本轮没有蓝牙操作、网络/API 请求、下载、刷写、依赖安装、APK/.so 执行，也未读取用户凭据文件。源码下载工具存在硬编码存储认证配置；没有使用、计算、复制或在本报告披露其秘密值；它不是固件签名证据。

## 2. 国内路径：业务检查直接返回 firm/res 地址

1. [MyApp:122–132](<cmcm/alternate-jadx/sources/com/starot/spark_new_app/MyApp.java#L122-L132>)配置业务 base 为 `https://xbtranslate.cmcm.com/cmt/2/api/`。
2. [MainModel:47–50](<cmcm/alternate-jadx/sources/d/y/m/f/g.java#L47-L50>)对 Version1 使用 `ota_check`，Version2 使用 `baiyang_check`。因此静态拼接的 Version1 检查地址是 `https://xbtranslate.cmcm.com/cmt/2/api/ota_check`，**没有访问**。
3. [请求参数:45–58](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L45-L58>)包括 `appId/app_version/sn/system`；Version1 另有 `firm/res/at/id`，Version2 则是 `kernel/rootfs`。这条链依赖 App 私有 SN 和业务版本，且含账号上下文；不能拿标准 GATT 信息编造有效请求。此处走 [XHttp.a:111–113](<cmcm/alternate-jadx/sources/d/c/a/l/c.java#L111-L113>) → [JSON 请求构造:53–58](<cmcm/alternate-jadx/sources/d/c/a/l/f/a.java#L53-L58>)，是 JSON POST 模型。
4. [CheckBean:10–20](<cmcm/alternate-jadx/sources/com/starot/model_main/bean/CheckBean.java#L10-L20>)返回 `firm/res/latest_firm/latest_res/latest_version/mandatory` 等；**不是静态写死的固件 URL**。
5. [页面路由:128–133](<cmcm/alternate-jadx/sources/d/y/m/g/I.java#L128-L133>)将 Version1 的 firm/res 交给 DevUpdate，Version2 走 Wi-Fi 页，不能把后者的 kernel/rootfs 当成本机 SUOTA 镜像。
6. [DevUpdateAct:84–99](<cmcm/alternate-jadx/sources/com/starot/model_update_dev/activity/DevUpdateAct.java#L84-L99>)普通分支先清理本地 `/dev` 缓存，再按返回字符串调用下载器；[完成回调:23–35](<cmcm/alternate-jadx/sources/d/y/t/a/b.java#L23-L35>)拿到两份路径后才进入升级 Fragment。缓存清理显然不是设备固件备份。

旧[DevUpdateModel:8–14](<jadx/sources/com/zhytek/translator/c/f.java#L8-L14>)也只从 Intent 取 firm/res；这不足以证明新旧 URL 或固件内容相同。

## 3. 国际路径：固件兼容列表及下载 API（仅源码）

### 3.1 第一次 GET：按私有 SN 派生机型，再查 App 支持版本

[DevDownLoadTools:60–85](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L60-L85>)：

- 要求 App 保存的私有 SN 非空，取 `SN.substring(0,2)` 作为 manufacturer 初值。
- `ZY`：project 为 `SN[2:7] + SN[11:13]`。
- `LX`：project 为 `SN[2:5] + SN[11:13]`。
- `B0`：manufacturer 改为 `STAROT`，project 为 `SN[0:4] + SN[5:6]`。
- 目标为 `http://137.116.130.235:6001/v1/api/release/app`。

[参数实现:40–45](<cmcm/alternate-jadx/sources/d/y/h/k/a.java#L40-L45>)传 `manufacturer/project/release/type`，其中 release 是 App 版本、type 是 `android`。此链使用 [XHttp.b:115–116](<cmcm/alternate-jadx/sources/d/c/a/l/c.java#L115-L116>) → [query 构造:25–38](<cmcm/alternate-jadx/sources/d/c/a/l/f/a.java#L25-L38>) → [ApiService:29–30](<cmcm/alternate-jadx/sources/d/c/a/l/d/a.java#L29-L30>)的 GET 路径。

**B01A 的外壳型号不够**：project 还需 SN 第6个字符；不得把 `B01A` 直接当完整 project，也不得使用标准 2A25 的通用值代替私有 SN。

[兼容版本处理:44–85](<cmcm/alternate-jadx/sources/d/y/h/k/b.java#L44-L85>)取 `appSupportRelease[0].latest` 与当前组合版本字符串比对。循环里又比较列表元素与首项 latest（不是明显地比较当前版本），因此不能把其“非强制/强制”日志当成正确完备的防降级或兼容性保证；后端筛选规则也未知。

### 3.2 第二次 GET：按首项兼容版本与区域取得设备清单

[DevDownLoadTools:159–167](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L159-L167>)直接取第一项 `appSupportRelease[0]`，目标：

`http://137.116.130.235:6001/v1/api/release/device`

[参数实现:41–45](<cmcm/alternate-jadx/sources/d/y/h/k/j.java#L41-L45>)：该首项的 `manufacturer/project/latest` 分别填入 `manufacturer/project/release`，加小写 `region`；[默认 region:121–123](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L121-L123>)由语言和国家构成，如 `zh-cn`。**这些不是“列出任意所有历史固件”的已证实接口**；没有实参响应，不能判断是否还在线、是否需要中间件认证、是否可返回旧版。

[DevVersionBean:11–26](<cmcm/alternate-jadx/sources/com/starot/model_base/bean/DevVersionBean.java#L11-L26>)和[资源结构:53–67](<cmcm/alternate-jadx/sources/com/starot/model_base/bean/DevVersionBean.java#L53-L67>)记录：`bucket/manufacturer/project/release/readme/androidVersion/iosVersion`，以及两个子对象 `firmware{file,md5,release}`、`resource{file,md5,release}`。这是**固件＋资源分离**的元数据结构，不是已经取得的包内容。

### 3.3 Azure 下载路径与可推导 URL 的上限

[下载决策:126–156](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L126-L156>)按 firmware/resource release 的**字符串相等**选择下载一份或两份；并非语义版本大小比较。已有缓存文件会删除；文件保存在 App 根目录 `/dev/<file>`。[资源下载:45–54](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L45-L54>)同理。

调用名虽然是 [S3Tools:5–17](<cmcm/alternate-jadx/sources/d/y/h/k/l.java#L5-L17>)，真实调用的是 AzureUtils，实例命名空间为 `dev`。[Azure 下载:119–121](<cmcm/alternate-jadx/sources/d/y/e/b.java#L119-L121>)只把第二个字符串作为对象 key；第一个 `bucket` 参数没有交给下载任务。[任务实现:160–174](<cmcm/alternate-jadx/sources/d/y/e/b.java#L160-L174>)固定容器 `translate-private`、对象名 `namespace + '/' + file`，直接下载到本地路径。

因此按源码中的 Azure 默认账号端点规则，只能推导 URL **模板**：

`https://translate1.blob.core.windows.net/translate-private/dev/<firmware.file 或 resource.file>`

它不是已取得、已验证可公开访问的固件 URL；账号命名和默认 HTTPS 配置只作端点推导，未使用认证配置。SDK 还调用容器访问属性设置，这可能产生远端副作用，尤其不能为“确认文件”而照抄执行。[实际下载段](<cmcm/alternate-jadx/sources/d/y/e/b.java#L163-L169>)。

国际下载完成后[路由:142–161](<cmcm/alternate-jadx/sources/d/y/m/g/I.java#L142-L161>)设置 `isInter=true`，于是[DevUpdateAct:90–95](<cmcm/alternate-jadx/sources/com/starot/model_update_dev/activity/DevUpdateAct.java#L90-L95>)直接使用已经下载的本地路径。

## 4. 包结构、MD5、CRC 与签名：能证明什么

- 未取得真实 firmware/resource 文件，未能确定扩展名、镜像头、CPU、分区布局、压缩/加密、镜像大小、签名区或 bootloader 格式；对 alternate-jadx 离线目录按常见 `bin/img/hex/fw/dfu/zip` 查找也没有固件候选。此负结果不覆盖未取得的 APK 成员或第三 DEX。
- 元数据有 MD5 getter，但[固件完成回调:35–38](<cmcm/alternate-jadx/sources/d/y/h/k/h.java#L35-L38>)及[资源完成回调:35–38](<cmcm/alternate-jadx/sources/d/y/h/k/i.java#L35-L38>)均只交回 File。已读下载、Fragment、File/SUOTA 链没有将期望 MD5 与本地摘要比较；全目录搜索 `getMd5(` 的其他命中主要是语言配置/语音资源，不是这两个元数据 MD5 的使用。Azure SDK 的传输级完整性措施也不等于厂商固件真实性验证；本轮未完整审计其内部默认选项。
- [File.c:49–59](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L49-L59>)在 SUOTA 模式 `1` 下读取原文件并追加一个字节；[File.a:117–123](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L117-L123>)从0开始异或所有原始字节。日志叫 CRC，但算法不是 CRC32 或密码学摘要，也不是签名。
- 未看到 APK 端对 firmware image 做证书/公钥/RSA/ECDSA 验证，**不代表可以任意改固件**。设备返回错误表包含 `CRC mismatch`、`Invalid image bank/header/size`、`Invalid product header`、`Same Image Error`、外部存储读写错误，[完整表:140–156](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L140-L156>)。这些仅是错误映射，不足以还原设备镜像头/验签规则。
- [文件分块:42–46](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L42-L46>)及[末块:85–105](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L85-L105>)还存在反编译表现出的整数除法/整除末块风险。未做 DEX 指令复核或边界执行测试，不能直接把 Java 展示代码搬成可靠刷写器。

## 5. FEF5 / SUOTA 写入链（证据，不执行）

[Version enum:7–26](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/scan/config/BleDeviceVersion.java#L7-L26>)定义 Version1=4、Version2=5，并把6也映射到 Version1；[扫描选择:39–45](<cmcm/alternate-jadx/sources/d/y/f/a/d/h.java#L39-L45>)按广播名最后字节转换。这与实机尾字节04、已枚举FEF5吻合，但并不替代机型/镜像确认。

[Fragment:54–78](<cmcm/alternate-jadx/sources/com/starot/model_update_dev/fragment/DevUpdateIngFragment.java#L54-L78>)注册升级监听，按非空路径决定固件、资源或两者；两份时先固件后资源，[完成流程:102–137](<cmcm/alternate-jadx/sources/com/starot/model_update_dev/fragment/DevUpdateIngFragment.java#L102-L137>)最后重启。

[SDK:367–372](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L367-L372>) → [BleUploadModel:29–48](<cmcm/alternate-jadx/sources/d/y/f/a/f/q.java#L29-L48>)：Version2 直接返回；Version1 打开本地路径、按240字节块组织、开始通知状态机。SUOTA manager 的 mode=1，[构造:9–12](<cmcm/alternate-jadx/sources/d/y/f/a/f/u.java#L9-L12>)，导致前述 XOR 附加。

UUID 定义在 [Statics:10–23](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/b.java#L10-L23>)：

| 角色（依据调用位置） | 特征 UUID |
|---|---|
| 服务 | `0000fef5-0000-1000-8000-00805f9b34fb` |
| MEM_DEV | `8082caa8-41a6-4021-91c6-56f9b954cc34` |
| GPIO_MAP | `724249f0-5ec3-4b5f-8804-42345af08651` |
| MEM_INFO（有定义，本链未见读回） | `6c53db25-47a1-45fe-a022-7c92fb334fd4` |
| PATCH_LEN | `9d84b9a3-000c-49d8-9183-855b673fda31` |
| PATCH_DATA | `457871e8-d516-4ca1-9116-57d0b17b9cb2` |
| SERV_STATUS | `5f78df94-798c-46f5-990a-b3eb6a065c88` |

状态顺序由[phase switch:12–30](<cmcm/alternate-jadx/sources/d/y/f/a/f/t.java#L12-L30>)及[SuotaManager:15–88](<cmcm/alternate-jadx/sources/d/y/f/a/f/u.java#L15-L88>)支持：订阅 status → 初始化内存设备 → GPIO → 块长度 → 数据 → END。关键值仅为源码记录，不能据此直接操作：

- [默认参数:32–41](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L32-L41>)及[编码:127–128](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L127-L128>)得 GPIO map `0x05060300`；[内存选择:84–88](<cmcm/alternate-jadx/sources/d/y/f/a/f/u.java#L84-L88>)默认 `0x13000000 | g`，字段 g 默认为0，未据此证明真实 bank/flash 型号。
- [数据发送:188–224](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L188-L224>)写 PATCH_DATA；[File:90–105](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L90-L105>)再把块拆成最多20字节片段。
- [PATCH_LEN:257–273](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L257-L273>)为小端短整数；[MEM/GPIO:276–303](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L276-L303>)为小端32位值。
- [END/REBOOT:227–255](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L227-L255>)分别把 `0xFE000000` / `0xFD000000` 编成小端4字节写 MEM_DEV（线上分别是 `00 00 00 FE` / `00 00 00 FD`）。这不是进入 bootloader 的按键序列。

## 6. 备份、回滚、bootloader：关键缺口

客户端路径从本地文件开始，写入 FEF5；没有在升级前遍历/读取设备 flash。File 的 `b()`只是[关闭输入流:126–140](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L126-L140>)。错误处理[359–375](<cmcm/alternate-jadx/sources/d/y/f/a/f/r.java#L359-L375>)只是停止本地流、状态置空并回调失败，不是恢复旧镜像。

错误里提到 image bank 不证明双 bank 回滚存在或可用；`Same Image Error`不等于反回滚保护，也不等于可以降级。未找到独立 flash dump、原镜像导出、bank切换命令、boot ROM恢复、UART/SWD脚位或救砖工具。`sendReboot`只是[SDK:240–241](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L240-L241>) → [q:55–57](<cmcm/alternate-jadx/sources/d/y/f/a/f/q.java#L55-L57>)的 SUOTA REBOOT。

可见升级链在现有连接上直接启用 FEF5，没有额外显式“跳到bootloader”步骤；这**不能证明**按键开机、掉电失败后设备仍保留此服务，也不能证明现场一定无需 bootloader 进入动作。

## 7. 自动连接：哪些可免刷机，哪些未证实

- 新版扫描[77–107](<cmcm/alternate-jadx/sources/d/y/f/a/d/i.java#L77-L107>)按协议版本和硬编码 `-70 dBm` 门槛过滤；[名称过滤:18–29](<cmcm/alternate-jadx/sources/d/y/f/a/d/c/b.java#L18-L29>)实际使用 `lastIndexOf(controlCode)>0`，并不严格要求末字节。单设备扫描100ms后[准备连接回调:23–49](<cmcm/alternate-jadx/sources/d/y/f/a/d/h.java#L23-L49>)保存协议版本和地址，再通知上层准备连接。它不是给硬件写自动连接配置。
- 指定地址扫描[63–70](<cmcm/alternate-jadx/sources/d/y/f/a/d/i.java#L63-L70>)命中地址便停扫描并进入连接；[重试:167–226](<cmcm/alternate-jadx/sources/d/y/f/a/d/i.java#L167-L226>)显示5秒扫描、5秒休息、前台持续/后台计数限制。重试次数[73–74](<cmcm/alternate-jadx/sources/d/y/f/a/d/i.java#L73-L74>)可由 SDK 内部设置。这是可在自有主机客户端实现或修改的行为，原则上无需刷设备。
- [BleConfig:21–52](<cmcm/alternate-jadx/sources/d/y/f/a/d/a/a.java#L21-L52>)只暴露支持协议版本、扫描/连接超时；[SparkSDK 扫描入口:295–311](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L295-L311>)提供 start/stop。已读 SDK 没有硬件 `autoConnect` 配置入口，也未证明原 iOS App 有可见开关。
- **有明确的免刷机保活线索**：[MainAct:81–93](<cmcm/alternate-jadx/sources/com/starot/model_main/activity/MainAct.java#L81-L93>)注册 `registerKeepOnline`；[通知解析:10–14](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/k.java#L10-L14>)在 `bArr[1]==1` 时回调；[回调:19–21](<cmcm/alternate-jadx/sources/d/y/m/a/k.java#L19-L21>)日志为“设备即将休眠 唤醒它”，随后读取私有 SN。注册本身[181–182](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L181-L182>)只是挂监听，不发送；SN调用在[209–215](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L209-L215>)需要已有连接且不能处于升级中。这是**已连接、即将休眠时发普通命令保活的设计意图**，不是设备睡死后远程唤醒、始终广播或免按键上电连接的证据；未在B01A上验证，也未实施。
- SDK确有[名称/休眠设置:262–284](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L262-L284>)；[休眠协议:291–336](<cmcm/alternate-jadx/sources/d/y/f/a/a/c/b.java#L291-L336>)是私有命令04，枚举映射180/300/600/900秒。只能说“存在相关设置协议”，未实测是否持久化、休眠是否停止广播、更长休眠能否满足用户目标；没有 never-sleep / 上电自动广播开关的已证实实现。不得自动发送试探。

因此应先区分目标：**主机发现后自行重连/放宽RSSI门槛**可走免刷机客户端方案；**设备无需长按就上电持续广播、唤醒或绑定行为改变**，目前没有足够证据可配置，更不能据此认定必须刷机或能刷改成功。

## 8. 继续纯离线研究的安全前提

适合下一步的输入是用户合法持有、已离线导出的固件/升级缓存或完整可信 APK，而不是尝试现网 API。先获得精确机型/私有版本的离线证据、原包与摘要，解析镜像头和兼容字段，再确认可恢复的原固件备份、签名/bootloader约束与救砖路径。在这些缺口补齐前，**不能给出可执行试刷结论**。
