# B01A 刷写可行性：旧版 Android App 升级实现静态分析

日期：2026-11-30（Asia/Shanghai）。对象仅为现存 `com.zhytek.translator` 旧版反编译 Java；**没有本轮实机测试，没有连接蓝牙、订阅/写入特征、调用 App 服务、下载或执行固件、刷写、拆机、读取用户凭据或安装依赖。**先读了[只读枚举](<gatt-readonly.md>)与[根交接](<../README.md>)。不研究新版分支，不套用 LBFY01XK 芯片资料。

## 1. 结论先行：协议可重建，不等于可安全刷入自定义固件

| 判断 | 证据与边界 |
|---|---|
| 旧 App 包含 SUOTA 风格上传状态机 | FEF5 UUID、MEM_DEV/GPIO/LENGTH/DATA/STATUS 和结束/重启命令均在代码中，见[UUID表](<jadx/sources/com/zhytek/ble/b/a/b/b.java#L8-L15>)、[基础管理器](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L87-L242>)、[状态机](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L15-L83>)。足以研究客户端，但不是硬件可刷验证。 |
| B01A 实物曾枚举到 FEF5，而升级能力未测试 | [既往只读记录](<gatt-readonly.md#L12-L36>)明确未读/写 FEF5 值；标准信息 STAROT / Rev.D / 1.0 / 0.03.27 不给出芯片或 bootloader。服务存在不证明当前镜像能接受任何特定文件。 |
| App 会追加一个全文件 XOR 字节 | [文件类34–45、137–143行](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L34-L45>)及[算法](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L137-L143>)；不是密码学签名，也不是常见 CRC32。**不能由此确认设备端没有签名/安全启动。** |
| 未具备可靠备份、回滚和救砖路径 | 只有写上传、结束、重启；出错只关闭输入流并发失败事件，见[上传与控制](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L191-L242>)、[失败处理](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L253-L305>)。未见 Flash 读回/分区导出流程；MEM_INFO 常量不等于内存读取接口。 |
| 暂不能据此建议刷机或自定义固件 | 缺 B01A 合法目标镜像、镜像头/设备端验证规则、实际分区与 bootloader 证据；上述代码没有提供这些保证。 |
| 自动连接相关“能配置”只到有限范围 | App 有持续扫描开关及重连策略；协议有休眠时间/名称/数据包模式，**未见广播间隔、断连后可连接窗口、无限不休眠、休眠后远程唤醒的固件配置接口**。详见第6节，均未验证 B01A 接受/持久保存。 |

## 2. SUOTA / FEF5 通道与状态机

### 2.1 UUID 映射

下表角色来自调用点及代码日志，并非向实物读取的值；UUID 定义见[Statics](<jadx/sources/com/zhytek/ble/b/a/b/b.java#L8-L15>)。

| 代码字段 / 角色 | UUID | 旧 App 用法 |
|---|---|---|
| a / 服务 | `0000fef5-0000-1000-8000-00805f9b34fb` | 全部升级操作的服务 |
| b / SPOTA_MEM_DEV | `8082caa8-41a6-4021-91c6-56f9b954cc34` | 内存类型/选择值，END / REBOOT 亦经此写入 |
| c / SPOTA_GPIO_MAP | `724249f0-5ec3-4b5f-8804-42345af08651` | 写 GPIO 打包值 |
| d / 通常称 MEM_INFO 的特征 | `6c53db25-47a1-45fe-a022-7c92fb334fd4` | 仅在常量表出现；已检查升级类未使用，不是“Flash dump”实现 |
| e / SPOTA_PATCH_LENGTH | `9d84b9a3-000c-49d8-9183-855b673fda31` | 写本块长度（2字节小端），**不是一次写整份镜像总长** |
| f / PATCH_DATA | `457871e8-d516-4ca1-9116-57d0b17b9cb2` | 分包无响应写入 |
| g / SERV_STATUS | `5f78df94-798c-46f5-990a-b3eb6a065c88` | 通知，驱动上传/错误状态 |

实际写接口 `true` 为 PROPERTY_WRITE、`false` 为 PROPERTY_WRITE_NO_RESPONSE，见[BLE核心84–90行](<jadx/sources/com/starot/lib_ble/baseble/core/a.java#L84-L90>)；据此判断控制写与数据无响应写，而不是凭布尔名猜测。

### 2.2 旧 App 选择的默认值及流程（仅解释，不是操作步骤）

1. [上传入口24–35行](<jadx/sources/com/zhytek/ble/b/a/a.java#L24-L35>)打开本地文件，设块长240，进入 ENABLE_NOTIFICATION。[SuotaManager构造器](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L9-L13>)设模式 `q=1`，因此文件类会追加 XOR。
2. [基础管理器87–128行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L87-L128>)启用 STATUS 通知。通知首字节 `0x10` 转 SET_GPIO、`0x02` 转 SEND_DATA；`0x01/0x03` 另作值传入，其他首字节作错误。不要将“某次BLE写回调成功”视为镜像验证通过。
3. 默认字段 `a=3, b=5, c=6, d=3, e=0, f` 默认0，见[字段30–44行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L30-L44>)。子类把 `a=3` 映射高字节 `19=0x13`、`a=4` 映射 `18=0x12`，结果 `(i<<24)|f`，见[69–83行](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L69-L83>)。所以本代码默认 MEM_DEV 数值 `0x13000000`（小端编码）。其低24位选择值0不能解释为 Flash 物理地址0，也不能据此确认双分区。
4. GPIO 数值为 `(b<<24)|(c<<16)|(d<<8)|e`，默认 `0x05060300`，见[153–169行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L153-L169>)。**没有 B01A 原理图或 SDK 配置证据，不将这些字节认作已验证的真实引脚/Flash 型号。** SET_GPIO 需要计数到2再继续，见[35–41行](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L35-L41>)。
5. [块长写入172–188行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L172-L188>)与[文件切块55–112行](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L55-L112>)使用240字节块、每包至多20字节；最后一块改为余数。上传回调连续发送包，块结束后等待状态推进，见[191–229行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L191-L229>)及[43–64行](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L43-L64>)。没有发现此旧实现协商大 MTU / L2CAP 升级通道。
6. END 是 MEM_DEV 数值 `0xFE000000`，REBOOT 是 `0xFD000000`，均小端，见[232–242行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L232-L242>)。END 之后收到推进事件会报告上传完成；最终界面成功分支才调用 REBOOT，见[状态机57–62行](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L57-L62>)、[DevUpdateAct148–157行](<jadx/sources/com/zhytek/translator/activity/DevUpdateAct.java#L148-L157>)。因此 App“上传完成”与重启后新镜像可运行不是同一证据。

**静态实现边界：**文件切块函数将末块长度直接取 `总长度 % 块长`，见[文件类75–83行](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L75-L83>)；长度恰为240倍数时可形成零长度末块。单次 `InputStream.read` 也未检查实际读入长度，见[34–45行](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L34-L45>)。这是反编译代码可见的潜在边界缺陷，未执行测试，不能当可靠参考刷写器直接照搬。

## 3. 镜像 header、CRC、MD5 与签名

### 3.1 已证明的 App 处理

- 文件按原始字节整体读入，模式1分配 `文件长+1` 并追加校验；未在此处剥离、生成或解析 image/product header、入口地址、CPU类型、分区布局。[文件类28–45行](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L28-L45>)。
- 所谓日志 `Fimware CRC` 算法是 `v=0; v ^= 每一个原始文件字节`，最终1字节追加；原始文件内如果已有 header/校验/签名，也一并参与 XOR。**该传输校验不能证明镜像内部只存在此校验。**[137–143行](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L137-L143>)。
- 服务端元数据模型分别有 firmware/resource 的 `file, md5, release`，见[DevVersionBean127–184行](<jadx/sources/com/zhytek/bean/DevVersionBean.java#L127-L184>)；但所审阅下载成功回调直接回传 File，随后进入上传，未见使用此 `getMd5()` 来比较文件摘要，见[固件下载207–228行](<jadx/sources/com/zhytek/translator/c/k.java#L207-L228>)、[双下载231–272行](<jadx/sources/com/zhytek/translator/c/k.java#L231-L272>)、[上传调度35–60行](<jadx/sources/com/zhytek/translator/d/f.java#L35-L60>)。源码范围内检索 `getMd5()` 仅命中该 Bean 定义及无关 AWS 类型；不把 AWS 传输完整性机制冒充 B01A 镜像身份验证。
- 所审阅的[文件处理](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L28-L45>)、[XOR算法](<jadx/sources/com/zhytek/ble/b/a/b/a.java#L137-L143>)、[上传发送](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L191-L242>)未见 App 侧公钥、签名验证调用或签名字段解析；这只是**审阅的 Java 上传链未实现显式验签**，不能推出“bootloader 不验签”“无 secure boot”或“任意代码可运行”。镜像可带有 App 不解析的内容，验证也可能在设备端进行。

### 3.2 header / 设备端验证目前只能知道哪些

[错误表288–304行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L288-L304>)列出：`0x04 CRC mismatch`、`0x05 length mismatch`、`0x06 external-memory write error`、`0x07 internal-memory space`、`0x08 invalid memory device`、`0x11 invalid image bank`、`0x12 invalid image header`、`0x13 invalid image size`、`0x14 invalid product header`、`0x15 same image`、`0x16 external-memory read failed`。

这些字符串说明 App **准备解释**此类 SUOTA 错误，不能证明 B01A 已实际返回它们。它们亦不给出 header magic、结构偏移、CRC多项式、签名算法、密钥、反回滚机制。**本轮没有取得目标固件样本或 bootloader，不能确认签名不存在，不能给出可安全修改的 header/CRC 规则。**

## 4. 分区、备份与失败恢复

| 主题 | 代码能说明什么 | 不能说明什么 |
|---|---|---|
| bank / 内存选择 | MEM_DEV 低位来自字段f（默认0），有 invalid bank 错误表；见[选择值](<jadx/sources/com/zhytek/ble/b/a/a/b.java#L69-L83>)、[默认字段](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L20-L44>)、[错误表](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L297-L302>) | bank0语义、真实分区表、活动/备用槽、Flash容量、bootloader地址、OTP保护均未知；不能把标准SDK示例布局复制过来。 |
| firmware 与 resource | 两个不同文件可分别下载；两者都更新时先firmware成功再resource，最后重启，见[调度35–60行](<jadx/sources/com/zhytek/translator/d/f.java#L35-L60>)、[结果91–137行](<jadx/sources/com/zhytek/translator/d/f.java#L91-L137>)、[最终重启](<jadx/sources/com/zhytek/translator/activity/DevUpdateAct.java#L148-L157>) | 两个文件使用同一个上传入口，不见显式不同地址/分区参数。resource可能通过镜像内header区分，但未有样本证明；两文件也不等于A/B冗余。 |
| 读回 / 备份 | 升级管理器读取本地文件并向DATA写入，STATUS只解析首字节，见[上传](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L191-L229>)、[接收](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L97-L112>) | 没有设备Flash读回/范围读取/导出路径。UUID d未用于备份；“Failed to read from external memory”是设备错误描述，不是主机读回能力。既往180A信息也不是固件备份。 |
| 失败处理 | `a(error)`关输入流，标记失败、发失败事件；许多单次写失败回调为空，见[136–188行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L136-L188>)、[206–217行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L206-L217>)、[253–285行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L253-L285>) | 未见分块断点持久化、擦写事务、镜像回滚确认、掉电一致性保证；不能因错误提示存在就认定可恢复。 |
| UI重试 / 断连 | 未成功时断连触发失败UI，按钮可重新走上传初始化，见[DevUpdateAct103–119行](<jadx/sources/com/zhytek/translator/activity/DevUpdateAct.java#L103-L119>)、[173–185行](<jadx/sources/com/zhytek/translator/activity/DevUpdateAct.java#L173-L185>)、[上传初始化65–79行](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L65-L79>) | 重试从App流程重来，不证明坏镜像后仍广播，不证明bootloader可无线进入，更没有UART/SWD/USB救砖实证。 |

**当前风险等级：不满足安全刷写前提。**在确认只读备份和恢复路径之前，不能把“试传一个改过的镜像看是否接受”作为无风险识别手段。

## 5. 芯片与 bootloader 证据分层

1. **实物证据：**历史只读枚举有 STAROT / AI Translator / Rev.D、FEF5；没有芯片ID、Flash料号、bootloader版本，见[只读记录14–36行](<gatt-readonly.md#L14-L36>)。标准 Firmware 1.0 和 Software 0.03.27 不能自动当作 bootloader / 主程序版本分工。
2. **App协议证据：**FEF5、SUOTA/SPOTA日志和上述UUID、image/product header错误，支持“Dialog/Renesas SUOTA 协议家族兼容”的判断，见[UUID](<jadx/sources/com/zhytek/ble/b/a/b/b.java#L8-L15>)、[SUOTA控制日志](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L232-L240>)、[错误表](<jadx/sources/com/zhytek/ble/b/a/a/a.java#L288-L304>)。**协议指纹不能唯一识别DA14681、DA14580、DA1468x或任何具体SoC，更不能证明原厂bootloader未经修改。**
3. **型号路由证据：**旧 App 按私有SN前缀选择manufacturer/project，其中 `B0`→`STAROT`，project拼SN的前4字符及第6字符；见[版本检查30–50行](<jadx/sources/com/zhytek/translator/c/k.java#L30-L50>)。这证明 App 意图区分产品系列，而不是证明实物已返回B01A SN。旧接收器读取的是私有 `0x0F` 的19字节SN及 `0x11/0x12` 的7字节版本，见[接收450–465行](<jadx/sources/com/zhytek/ble/b/a.java#L450-L465>)；既往180A序列号不能替代它们。
4. **不使用的证据：**LBFY01XK拆机与B01A不是同一型号，根交接已明确撤回套用，见[根说明71–76行](<../README.md#L71-L76>)。所以本报告不宣称B01A有DA14681、特定音频DSP或1MB Flash。

公开资料只作背景检索：[Renesas UM-B-056 文档入口](https://www.renesas.com/en/document/mas/um-b-056-da1468x-software-developers-guide?r=1600761)、[DA14580 SUOTA 文档入口](https://www.renesas.com/en/document/apn/b-010-da14580-using-suota-software-update-over-air)。本轮前者全文工具返回PDF类型不支持，随后公开HTML入口HTTP403；未绕过或下载，未用搜索摘要的header/secure-boot/分区表作已验证事实。这也不妨碍上文独立的旧Java代码分析。

## 6. 后台自动连接：哪些参数能配置，哪些没有证据

### 6.1 App策略，不是刷固件参数

- 扫描筛选 `0xFF10`、RSSI `-70` 是 App 常量，见[ScanModel22行](<jadx/sources/com/zhytek/ble/b/f.java#L22>)。名称转hex后的尾字节必须等于 `04` 才走100ms后自动连接分支，见[77–105行](<jadx/sources/com/zhytek/ble/b/f.java#L77-L105>)；日志虽写04/05/06，但实际条件仅04。反编译行有临时变量残缺，不扩写为未经核对的完整源码。
- `bleScanContinuous` 默认false，见[配置27–34行](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L27-L34>)；DTO字段/访问器对应关系见[UserConfigInfo8–15行](<jadx/sources/com/zhytek/dto/UserConfigInfo.java#L8-L15>)、[85–87行](<jadx/sources/com/zhytek/dto/UserConfigInfo.java#L85-L87>)。重连时前台或持续扫描开关为真会选无限扫描，否则指定时间，超时后可转到底层带 `true` 参数的连接方式，见[ConnectModel297–364行](<jadx/sources/com/zhytek/ble/b/c.java#L297-L364>)。这是手机端策略，不能由此断言设备被设置为永久广播；也未证明开关有面向用户的UI。
- Android后台维持依赖Service、前台通知和WakeLock，见[BluetoothLeService73–108行](<jadx/sources/com/zhytek/server/BluetoothLeService.java#L73-L108>)、[115–150行](<jadx/sources/com/zhytek/server/BluetoothLeService.java#L115-L150>)。不是iOS或电脑后台行为证据，更不是改变设备bootloader的必要理由。

### 6.2 已连接后可见的设备命令（全部未实测）

| 功能 | 旧App静态能力 | 限制 |
|---|---|---|
| 休眠时间 | `04`单字节查询；设置 `04 + uint32LE秒数`，明确提供180/300/600/900秒，即3/5/10/15分钟；见[命令188–230行](<jadx/sources/com/zhytek/ble/b/b.java#L188-L230>)、[枚举173–178行](<jadx/sources/com/zhytek/dto/UserConfigInfo.java#L173-L178>) | 没有“永不休眠”分支：EMPTY/未知值落到180。接收器却在`0x02`分支按低字节b4/2c/58/84映射时间，见[317–335行](<jadx/sources/com/zhytek/ble/b/a.java#L317-L335>)；不将其当作已核对实机应答协议。是否持久保存、计时起点、断开时生效均未知。 |
| 即将休眠通知 / 保活尝试 | `0x24 01`被解释为休眠前5秒，见[245–257行](<jadx/sources/com/zhytek/ble/b/a.java#L245-L257>)；旧MainAct仅前台时调用命令h()，日志写“唤醒”，见[1205–1212行](<jadx/sources/com/zhytek/translator/activity/MainAct.java#L1205-L1212>) | h()实际是发送`0x16`查询呼吸灯，见[233–238行](<jadx/sources/com/zhytek/ble/b/b.java#L233-L238>)。不能仅凭日志认定专用唤醒协议；最多是已连状态通过一次业务通信延后休眠的意图，不能唤醒已断连/无广播设备。 |
| 设备名称 | `0x15 + 名称字节`，分20/28字节缓冲，见[291–305行](<jadx/sources/com/zhytek/ble/b/b.java#L291-L305>) | 没有公开控制尾状态字节04的参数，也没有广播间隔、广播持续时间的设置；修改名称可能反而破坏自动筛选，不能建议尝试。 |
| 数据包模式 | `0x20`选择0/1/2，见[276–287行](<jadx/sources/com/zhytek/ble/b/b.java#L276-L287>)；应答映射20/40/80字节本地数据处理，见[468–478行](<jadx/sources/com/zhytek/ble/b/a.java#L468-L478>) | 是数据通路配置证据，不是广播间隔、BLE连接间隔或后台重连开关；不应据“speed”日志推断无线链路参数。 |

**回答“为了后台自动连接是否必须改固件”：目前没有这个依据。**旧App已有手机端重连和有限设备休眠配置；但无证据它能让B01A休眠后仍广播或无需按键唤醒。后台扫描权限/系统调度、设备是否仍广播与App绑定是不同层的问题。改变固件是否可解决，须先获得B01A真实固件和硬件资料，本次静态分析不能承诺。

## 7. 可行性门槛与后续安全研究顺序

仅建议继续**静态/公开资料**：先取得可追溯、明确对应B01A硬件/私有SN项目的合法固件样本及说明，再离线解析header、内嵌CRC/签名/资源标识；随后找目标bootloader源码/可信文档、实际分区与已验证恢复方式。当前旧App下载路由依赖型号/项目及服务端返回，见[检查逻辑30–50行](<jadx/sources/com/zhytek/translator/c/k.java#L30-L50>)、[设备版本请求115–129行](<jadx/sources/com/zhytek/translator/c/k.java#L115-L129>)，本轮没有调用它。

在读回备份和失败恢复仍未知时，不进入试刷、改header、绕校验、降级、随机bank/GPIO探测或所谓“通用Dialog固件”测试。**本报告的终点是可重建App协议与列明硬件未知项，而非形成刷写操作方案。**

## 8. 可复核证据

[独立旧版源码摘录与SHA256](<evidence/firmware-old-source-excerpts.txt>)保存已审阅源文件的完整文件哈希及相关编号片段；不包含用户凭据、缓存或auth文件。其行号对应本报告链接的现存反编译源码，哈希用于检查后续源码是否变化，不能证明APK官方签名或B01A兼容性。
