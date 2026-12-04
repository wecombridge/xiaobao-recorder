# 小豹翻译棒录音版 B01A：刷固件可行性调研

日期：2026-11-30（Asia/Shanghai）。目标是判断能否通过升级/修改固件改善反复按按钮连接的问题，**不是执行刷机**。本轮没有连接设备、发送任何BLE命令、使用用户凭据、调用固件业务API、刷写、拆机或安装依赖。

## 结论先行

**存在值得研究的真实无线升级通道；但目前还不具备安全刷原厂包或修改固件的条件。**关键缺口不是“怎么往蓝牙发字节”，而是**与这支B01A精确匹配的镜像、设备端验证规则，以及失败后的恢复路径**。

| 路线 | 已有证据 | 当前结论 |
|---|---|---|
| 刷匹配的原厂固件 | 实物有FEF5；新旧App都有完整SUOTA上传实现 | 技术路线存在，未取得匹配包、未试刷，不能保证服务仍可用或升级能改善按键连接 |
| 修改原固件，实现自动广播/减少按键 | 可重建传输协议，但没有原镜像、镜像头、芯片与启动验证证据 | 可继续逆向，**尚不能安全实施，也不能认定任意改包可运行** |
| 重写开源固件 | 尚无B01A芯片、音频外设、分区、调试接口和恢复资料 | 远高于修改广播逻辑的工作量，目前不适合直接开工 |
| 不刷固件，主机自动重连＋连接保活 | 新旧App均有相关实际方法，新版还有休眠通知后读取SN的保活路径 | **最值得先验证**；仅已连接状态的证据，不保证唤醒无广播的休眠设备 |

截至本次，业务绑定、默认绑定值、休眠/保活、OTA读值/写入均未实机验证；此前只有[标准GATT只读枚举](<gatt-readonly.md>)。

## 1. 升级通道：不只是一个未实现的按钮

- [实际GATT日志](<evidence/gatt-readonly-first.log>)已枚举到服务 `FEF5` 及升级特征标识/属性；没有读取或写入它们的值。
- [旧版静态报告](<firmware-ota-old.md>)和[新版静态报告](<firmware-ota-new.md#L82-L107>)均定位到SUOTA状态机、通知驱动、内存/长度配置、数据分包、传输结束与重启实现。
- 新版[设备版本映射](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/scan/config/BleDeviceVersion.java#L7-L26>)配合[扫描解析](<cmcm/alternate-jadx/sources/d/y/f/a/d/h.java#L39-L45>)将实物名称尾字节04归入SDK的Version1分支；[上传入口](<cmcm/alternate-jadx/sources/d/y/f/a/f/q.java#L29-L48>)确实在该分支实现SUOTA。这里的“Version1”是SDK协议分类，**不是标准Firmware Revision 1.0，也不是B01A硬件版本号**。
- [公开BleuIO SUOTA实现](https://github.com/smart-sensor-devices-ab/BleuIO_SUOTA_Updater/blob/master/BleuIO_SUOTA_Updater.py)的[九个UUID](<firmware-reference/BleuIO_SUOTA_Updater.source.txt#L104-L112>)与本机FEF5九个特征相符，进一步支持Dialog/Renesas SUOTA协议族判断；本机还有一项L2CAP PSM标识。该参考面向其它产品，**其镜像、大小、bank、引脚或工具默认值不能直接套用B01A**。源码仅保存为文本，没有执行。

因此，可以把“客户端如何上传”作为已定位研究对象，不能把“FEF5存在”写成“自定义固件已可刷”。

## 2. 原厂固件从哪里来，为什么还不能拿一个包试

新版存在两条实际代码路径，详见[固件来源分析](<firmware-ota-new.md#L21-L72>)：

1. 国内：`ota_check`请求携带App/系统信息、私有SN、私有firm/res版本及账号上下文，服务器返回固件和资源地址。
2. 国际：按私有SN派生manufacturer/project，查App兼容版本，再查设备版本，最后下载固件与资源文件。下载实现是Azure对象存储，并非函数名暗示的S3。

本轮**没有调用这两条业务链，也没有使用源码内的存储认证配置**。只有URL模板/请求代码，没有已核实文件名、可用完整URL、真实版本/MD5或服务器响应，不能声称固件已下载或服务仍在线。下载SDK中的访问属性设置还可能修改远端容器配置，更不应照抄执行。

具体适配依赖[私有SN路由](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L60-L84>)：B0开头设备的project还拼入SN第6个字符。**外壳“B01A”不足以确定完整project**。标准180A中的通用序列号、Firmware 1.0、Software 0.03.27也不能代填私有参数。

升级元数据区分firmware与resource；语音提示音、资源包、已解码WAV都不是可替代的主程序固件。检索现有解包目录及公开资料，未找到可验证匹配的B01A镜像或开源固件；这是本次有界检索结果，不是“不存在”的证明。

## 3. 修改固件最关键的限制：传输校验不等于启动许可

已读新旧App上传链会整体读取文件，并在SUOTA模式末尾追加**1字节全文件XOR**；尽管日志叫Firmware CRC，它不是CRC32、MD5或密码学签名。主线程复核了新版[文件读取与追加](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L49-L59>)和[XOR算法](<cmcm/alternate-jadx/sources/d/y/f/a/f/a/a.java#L117-L123>)。

但这**绝不等于“改代码后重算XOR就能刷”**：

- 原文件内部可能另有镜像header、CRC、签名或加密，App只是按原样传给设备。
- 设备端/bootloader可能验证镜像，即使客户端没有显式验签也不矛盾。
- 错误映射包含image bank/header/size、product header、same image等，但这些是客户端准备显示的错误，不是本机实际返回；不能据此确定header结构、双bank回滚或可降级。
- 没有实际B01A镜像，所以CPU指令集、镜像头、入口、Flash布局、签名区、版本限制仍然未知。

两个App的分块展示代码还存在末块/整数除法等反编译疑点；不能不经DEX复核和离线边界测试就搬成可靠刷写器。本轮没有编写或运行刷写器。

## 4. 芯片、备份和救砖：目前都不能“靠猜补齐”

### 不沿用旧机型拆解

[2018拆解第一页](https://news.mydrivers.com/1/593/593283.htm)明确是 **LBFY01XK**；[第二页](https://news.mydrivers.com/1/593/593283_1.htm)虽给出DA14681等器件，**不能作为用户B01A的主板证据**。第三方[2018DP8586索引](https://cmiitid.cn/2018-8586)能对上B01A与申请单位，但没有芯片或烧录引脚资料。

本机当前只知道STAROT / AI Translator / Rev.D及标准版本；**SUOTA协议指纹不能唯一识别SoC、Flash容量或厂商bootloader改动**。

### 未找到可靠读回与恢复

- 已读App实现只有本地文件上传，没有设备Flash范围读取、全盘dump或升级前备份流程。
- `MEM_INFO`特征和“external memory read failed”错误不能当成主机读出Flash内容的接口。
- firmware/resource两文件不等于A/B冗余；bank字段或错误提示不证明自动回滚。
- 失败处理只是停止本地流、回调失败/重试UI，没有证明坏镜像或掉电后设备仍广播、还能进入OTA。
- 未确定B01A的硬件调试焊盘、SWD/UART可用性、调试锁、ROM恢复/bootloader进入方式或可用救砖工具。

即使后续拆机发现调试接口，也应先确认电气规格与读保护；**不要把“解锁/连接调试器”默认当成无损操作，有些流程会整片擦除**。没有证据时，不改bootloader/OTP，不试通用Dialog镜像，不以写入错误包试探签名和bank。

## 5. 与“总要按按钮连接”直接相关的新发现

### 已有连接时，App确实尝试防止休眠

新版证据链：

1. [MainAct:81–93](<cmcm/alternate-jadx/sources/com/starot/model_main/activity/MainAct.java#L81-L93>)注册`registerKeepOnline`。
2. [通知解析](<cmcm/alternate-jadx/sources/d/y/f/a/a/a/k.java#L10-L14>)识别即将休眠状态后回调。
3. [回调:19–21](<cmcm/alternate-jadx/sources/d/y/m/a/k.java#L19-L21>)日志“设备即将休眠 唤醒它”，调用MainAct.cb()。
4. cb()读取私有SN，是已有连接上的普通业务通信；注册监听本身不发送保活命令。

旧版也有[休眠前5秒通知](<jadx/sources/com/zhytek/ble/b/a.java#L245-L257>)，前台时[发命令](<jadx/sources/com/zhytek/translator/activity/MainAct.java#L1205-L1212>)，但实际是[0x16呼吸灯查询](<jadx/sources/com/zhytek/ble/b/b.java#L233-L238>)，不是独立的无线唤醒功能。

**这给出一个有源码依据的免刷机方案：在电脑端保持已绑定连接，收到休眠预告后仿照App进行有限保活。**尚未实测有效性/功耗；不能保证关机、已睡死或完全不广播后还能远程连接，也不消除第一次配对/唤醒所需按键。

### 休眠时间可以设置，但没有已证明的“永不休眠”

新版[SleepTime枚举](<cmcm/alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/cmd/eums/SleepTime.java#L4-L8>)提供3/5/10/15分钟；旧版亦同。没有找到“永久广播、永不休眠、上电自动连接”的明确设置。不能猜0、最大整数或未定义值来试。持久化、计时条件及断连状态行为未实测。

此外，RSSI过滤、扫描时长、指定地址重连是主机策略，可以在自有电脑客户端实现；它们**无法使完全不广播的设备凭空可连接**。

## 6. 建议后续顺序（尚未执行）

1. 明早若用户就绪，仍先做已讨论的单轮绑定握手；不附带OTA、修改休眠时间或保活测试。后两者需另行明确范围。
2. 若要继续固件研究，优先由用户提供原App“设备/固件版本”和“更新说明”截图，或合法导出的原厂升级缓存，**不要点升级、清缓存或安装不明包**。有了精确适配证据与文件，再离线解析镜像头、摘要、版本、分区/签名线索。
3. 可在另行授权后只读私有身份/版本、SUOTA版本和能力元数据；“读升级特征”与“进入升级/写MEM_DEV”必须分开，不自动进入OTA。
4. 只有确认合法匹配的原包/可恢复备份、芯片/Flash、设备验证约束、有效恢复路径，再讨论修改广播/休眠逻辑和受控刷写。取得一个OTA包不等于已经备份了当前设备固件与NV配置。

**最终判断：刷固件不是完全没路，但目前属于“上传协议已定位，目标镜像与可恢复性未解决”。为了少按按钮，先验证免刷机保活的收益与风险更合理。**

## 详细证据

- [旧版OTA协议、校验、恢复与连接策略](<firmware-ota-old.md>)；[旧版编号源码摘录与哈希](<evidence/firmware-old-source-excerpts.txt>)。
- [新版固件API、下载路径、SUOTA及保活链](<firmware-ota-new.md>)。
- [公开资料及未取得全文的边界](<firmware-reference/public-reference-notes.md>)：官方SUOTA/Secure Boot PDF全文未取得，下载403后未绕过，不把摘要或通用SDK布局当作B01A实证。
- [既往只读GATT结果](<gatt-readonly.md>)；[新样本来源与完整性限制](<cmcm/README.md#L13-L29>)。第三方样本尚无官方签名基准，新版仅恢复两块实际方法DEX；“未发现”不覆盖缺失代码、设备固件或iOS实现。
