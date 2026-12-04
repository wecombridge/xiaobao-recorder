# 绑定链路静态深追：用户自有原 App 凭据的合法复用

日期：2026-11-30（Asia/Shanghai）。分析对象仍为 Android `com.zhytek.translator` 1.2.7 / 42 的反编译源码。先读了[阶段说明](<README.md>)和[实物只读报告](<gatt-readonly.md>)。本轮**只读静态文件，仅新增本报告**：没有猜码、绕过、联网调用、执行 APK/原生库、蓝牙操作、adb 操作、读取真实用户数据或安装依赖。文中不包含任何绑定码、Token 或第三方密钥值。

## 1. 可执行结论（不是已验证的电脑录音方案）

- **最有证据支持的离线路径是保全用户自己原 App 已有的本地缓存**，而非重新 guest 登录：`DeviceBindCode` 在 LitePal 的键值表中以字符串字节存储，重启时恢复到 `LoginResult`，连接时直接取出并转换、发送。代码未要求每次连接重新向云端领取绑定码。
- **32 个合法十六进制字符对应协议所用的 16 字节**；严格说源码只硬取转换结果前 16 字节，**没有验证服务端响应恰好为 32 字符**。不能把“16 字节被使用”写成“已实测服务端总是返回 32 字符”。
- guest/type `10` 不是离线访客，也不是无需绑定码：仍走登录请求并持久化返回码，只把 `IsLogin` 改回 false。`IsLogin=false` 不能据此判断绑定码不存在。
- `0C` 通知第 2 字节为 `1` 才成为业务连接成功；`0` 为失败，其余为拒绝。GATT 写成功回调不等于认证成功。未发现 App 端可用于取回设备内原码的读取命令。
- **录音页面会改变同一个 `0D` 包的模式尾字节，但不会省去中间的 16 字节绑定码**。这是模式字段，不是可用的免认证路径。
- 找到了额外的 SN 区域/录音功能判定、绑定信息上传和云端语种额度逻辑；它们与设备本地绑定响应应分层处理。没有证据证明只复用绑定码就足以恢复全部云翻译功能。

## 2. 来源、长度及是否与设备身份相关

### 2.1 明确来源链

1. 登录响应模型有 `deviceBindCode` 字符串，setter/getter 无校验、派生或解密：[LoginResult:46–66](<jadx/sources/com/zhytek/bean/LoginResult.java#L46-L66>)、[100–102](<jadx/sources/com/zhytek/bean/LoginResult.java#L100-L102>)。
2. 请求成功且业务 `status==200` 后保存整个登录结果：[LogInPresenter:313–336](<jadx/sources/com/zhytek/translator/d/g.java#L313-L336>)。
3. 保存入口将该字符串写入 key `DeviceBindCode`；初始化/每次配置更新后的恢复则从数据库读回：[UserConfigComponent:94–128](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L94-L128>)、[160–170](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L160-L170>)。
4. 连接初始化直接读取内存中该字段，并非由 SN、MAC、手机标识或固件信息现场计算：[BleConnectModel:208–231](<jadx/sources/com/zhytek/ble/b/c.java#L208-L231>)。

对 `com/zhytek` 下所有 `DeviceBindCode` / `deviceBindCode` 引用的检索，命中模型、保存/恢复和上述发送端。**在这些可见引用中没有本地随机生成、哈希生成、刷新或设备读取原码逻辑**。这不证明服务端生成方式、固件存储方式或账号/设备之间的约束。

### 2.2 十六进制转换的真实边界

[HexUtil:53–69](<jadx/sources/com/starot/lib_ble/baseble/b/b.java#L53-L69>)：空/null 返回 null；转大写；按 `length/2` 分配字节；每两个字符拼一字节；字符查表不验证非法字符。

[BleConnectModel:220–231](<jadx/sources/com/zhytek/ble/b/c.java#L220-L231>)：分配 18 字节，首字节 `0D`；索引 1..16 从转换结果索引 0..15 复制；最后一字节由模式决定。

因此：

- 预期规范输入是 32 个十六进制字符（大小写皆可）；传输用其中 16 字节。
- null/空值会导致此处访问空数组引用；转换后不足 16 字节会越界。代码没有“没有码也正常发送”的兜底。
- 更长输入只使用前 16 字节；奇数尾字符被转换器忽略；非法字符也不被明确拒绝。**这些是脆弱输入处理，不是建议尝试的认证路径，不能用来猜码或构造替代码。**
- 未见本地校验和、挑战随机数、时间戳或码的再次加密；不能由此断言固件没有额外检查、绑定次数或持久化副作用。

## 3. guest / type 10 的精确语义

[跳过登录确认:350–355](<jadx/sources/com/zhytek/translator/activity/login/LogInAct.java#L350-L355>)传 `id=null, code=null, type=10`；[Presenter:299–314](<jadx/sources/com/zhytek/translator/d/g.java#L299-L314>)保留 null 并附地区小写值。

[LogInModel:48–79](<jadx/sources/com/zhytek/translator/c/g.java#L48-L79>)向 `/v1/api/user/login` 发起请求；非 null 字段才加入参数，所以该路径显式含 `type=10`、`region`，不显式含 `id`、`code`。**这里没有设备 SN/MAC 参数**；没有充分依据判断返回码是账号级、guest 会话级、全局还是服务端按其它上下文分配。

业务成功时：[Presenter:325–336](<jadx/sources/com/zhytek/translator/d/g.java#L325-L336>)先设置内存 guest 标志，调用统一保存入口（会保存 `DeviceBindCode`、Token、UserId 等并先标记 IsLogin=true），再仅把持久化的 `IsLogin` 设 false。恢复逻辑仍无条件加载码：[UserConfigComponent:110–117](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L110-L117>)。

**不要为了找码点“跳过登录”、退出登录、切换账号或重装。**这些操作可能请求新凭据或清掉旧缓存，且本轮不允许调用云端。

## 4. 本地数据库：内容、路径、备份与泄漏风险

### 4.1 配置与字段

- [litepal.xml:2–22](<jadx/resources/assets/litepal.xml#L2-L22>)指定库名 `spark`、版本 `15`，映射 `StoreKeyValueModel`，没有 storage/cases 配置。
- [LitePalAttr:109–127](<jadx/sources/org/litepal/parser/LitePalAttr.java#L109-L127>)补 `.db` 后缀，默认大小写策略为 lower。
- [StoreKeyValueModel:9–13](<jadx/sources/com/zhytek/db/StoreKeyValueModel.java#L9-L13>)字段 `key` 唯一、`value` 为 `byte[]`；[42–52](<jadx/sources/com/zhytek/db/StoreKeyValueModel.java#L42-L52>)直接 `String.getBytes()` / `new String(bytes)`，未见此层加密。绑定码字符串在 BLOB 中是文本字节，**不是已经解成 16 字节的 BLE 码**。
- [DBUtility:29–33](<jadx/sources/org/litepal/util/DBUtility.java#L29-L33>)从类简单名得到表名；结合默认 lower，预期表为 `storekeyvaluemodel`，关注 key=`DeviceBindCode`。这是 ORM 静态推导，尚未检查真实数据库 schema/row。
- [配置 key:18–36](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L18-L36>)同时有 `Token`、`UserId`、`IsLogin` 和 `BindDeviceInfo`。后者用于记忆连接设备，**不等于绑定码**。

### 4.2 路径推导，非实机确认

[Connector:25–44](<jadx/sources/org/litepal/tablemanager/Connector.java#L25-L44>)只有 external 或自定义非空 storage 才改写路径；本样本配置不满足这些分支。[LitePalOpenHelper:16–22](<jadx/sources/org/litepal/tablemanager/LitePalOpenHelper.java#L16-L22>)把裸库名交给应用 Context 的 `SQLiteOpenHelper`。应用初始化见[MyApplication:74](<jadx/sources/com/zhytek/translator/MyApplication.java#L74>)。对业务包检索未见 `LitePal.use`、`LitePalDB`、`setStorage` 或 `setDbName` 覆盖。

因而默认 Android 用户 0 下，**推导路径**为 `/data/user/0/com.zhytek.translator/databases/spark.db`（常见兼容别名 `/data/data/com.zhytek.translator/databases/spark.db`）；其它 Android 用户号/工作资料空间会不同。不是共享存储的录音目录，也不意味着普通文件管理器能访问。数据库一致性副本还可能涉及 `-wal` / `-shm` / journal；是否存在取决于实际运行状态，本轮未读设备。

### 4.3 备份属性与风险

[Manifest:7–12](<jadx/resources/AndroidManifest.xml#L7-L12>)确认包名、min 19、target 26；[application:36–45](<jadx/resources/AndroidManifest.xml#L36-L45>)为 `allowBackup=true`，未声明 `debuggable=true`、`backupAgent`、`fullBackupContent`、`dataExtractionRules`。**这只表明样本未在 Manifest 总开关禁用备份，不保证任意手机/系统/OEM支持导出或能取得数据库**；不能因此承诺 adb backup、云备份、run-as 可用。本报告不提供 adb 提取操作。

- 清除配置会 `deleteAll(StoreKeyValueModel)` 并重置单例：[UserConfigComponent:132–135](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L132-L135>)；设置退出路径调用它：[SettingAct:251–256](<jadx/sources/com/zhytek/translator/activity/SettingAct.java#L251-L256>)。guest 转登录入口的一条分支也会清表：[MainDrawPresenter:330–338](<jadx/sources/com/zhytek/translator/d/h.java#L330-L338>)。
- 代码会打印存储模型的字节内容：[UserConfigComponent:152–156](<jadx/sources/com/zhytek/component/UserConfigComponent.java#L152-L156>)；模型 `toString` 输出整个 byte[]：[StoreKeyValueModel:23–24](<jadx/sources/com/zhytek/db/StoreKeyValueModel.java#L23-L24>)。登录成功处也打印结果对象：[Presenter:317](<jadx/sources/com/zhytek/translator/d/g.java#L317>)，而结果 `toString` 包含 Token 和码：[LoginResult:88–89](<jadx/sources/com/zhytek/bean/LoginResult.java#L88-L89>)。这是敏感日志风险，**不代表现存日志一定有值**；不应上传整份日志/数据库来找码。

## 5. 认证成功、失败、拒绝与“解绑”

### 5.1 两层成功必须区分

[BleConnectModel:128–161](<jadx/sources/com/zhytek/ble/b/c.java#L128-L161>)在底层连接后注册命令/数据/电量通道，再发送初始化命令（先 `18` 后 `0D`，必要时还有传输尺寸设置）。绑定写回调的“success/failed”只在[208–218](<jadx/sources/com/zhytek/ble/b/c.java#L208-L218>)处理 GATT 写结果。

命令分发 `0C` 到验证结果：[BLETranslator:100–105](<jadx/sources/com/zhytek/ble/b/a.java#L100-L105>)、[481–494](<jadx/sources/com/zhytek/ble/b/a.java#L481-L494>)：

| `0C` 后一字节 | App 状态 | 行为 |
|---|---|---|
| `1` | CONNECT_SUCCESS | 设置组件已连接为 true |
| `0` | CONNECT_FAILED | 清理运行时设备状态 |
| 其它 | CONNECT_REFUSED | 清理运行时设备状态 |

[BluetoothLeService:73–86](<jadx/sources/com/zhytek/server/BluetoothLeService.java#L73-L86>)对失败/拒绝均断开，对连接丢失才尝试重连。[扫描页面:103–119](<jadx/sources/com/zhytek/translator/activity/BluetoothScanActivity.java#L103-L119>)在拒绝时清空 `BindDeviceInfo`、停止服务；**这里没有清除 DeviceBindCode，也没有发送设备解绑命令**。拒绝具体原因（他人已绑、码不匹配、固件状态等）没有在这里解码，不能把所有非 0/1 值都定性为“别人已绑定”。

### 5.2 未发现的能力与范围

检索 `com/zhytek` 下 `unbind/unBind/解绑/解除绑定`、绑定码引用和可见发送端，没有发现业务层显式解绑 API、设备原码读回或修改/重置绑定码的调用链。大量 `unbind()` 是 ButterKnife 视图解绑，不是硬件解绑。

这是**本版本可见 Java 层的负面检索结论**，不覆盖固件、未反编译成功逻辑、JNI 或其它版本；不可写成“设备绝无解绑”。清本地 MAC、退出登录、断开 GATT 也不等于清除固件所有权。不要尝试这些操作来“恢复绑定”。

## 6. 额外检查：有，但不是已证明的第二重 BLE 挑战

1. 业务连接成功后 Main 界面请求设备信息：[MainAct:805–814](<jadx/sources/com/zhytek/translator/activity/MainAct.java#L805-L814>) → [Presenter:150–155](<jadx/sources/com/zhytek/translator/d/i.java#L150-L155>) → [BleCmdModel:162–169](<jadx/sources/com/zhytek/ble/b/b.java#L162-L169>)发送读取私有 SN、固件、资源信息。私有 SN 解析取 19 字节：[BLETranslator:450–465](<jadx/sources/com/zhytek/ble/b/a.java#L450-L465>)。不能以已读标准 2A25 代替。
2. SN 到达触发设备信息回调：[DeviceComponent:150–189](<jadx/sources/com/zhytek/component/b.java#L150-L189>) → [MainAct:1140–1145](<jadx/sources/com/zhytek/translator/activity/MainAct.java#L1140-L1145>)。区域/录音版能力调用 `/v1/api/device/region/ex`，传 SN 且使用 Authorization：[MainModel:196–212](<jadx/sources/com/zhytek/translator/c/j.java#L196-L212>)、[HttpHeader:9–12](<jadx/sources/com/zhytek/base/b.java#L9-L12>)。成功缓存 `SNArea`；失败时有本地缓存回退：[Presenter:513–585](<jadx/sources/com/zhytek/translator/d/i.java#L513-L585>)。影响地区 UI 和录音功能入口，不是该处再发绑定码。
3. SN/固件/资源齐备后会上传绑定信息：[DeviceComponent:114–147](<jadx/sources/com/zhytek/component/b.java#L114-L147>)、[MainAct:1153–1156](<jadx/sources/com/zhytek/translator/activity/MainAct.java#L1153-L1156>)、[Presenter:829–840](<jadx/sources/com/zhytek/translator/d/i.java#L829-L840>)。`v1/api/device/use/bind` 参数为 App/设备版本、SN、时间、system，返回类型是 BaseHttpResponse，不返回新 DeviceBindCode：[MainModel:344–365](<jadx/sources/com/zhytek/translator/c/j.java#L344-L365>)。可见回调仅记录成败；**未见它决定已收到的 0C 认证结果**，但不推断其服务器副作用。
4. 云语音/付费语种另有网络、语言可用性及额度错误处理：[BLETranslator:268–288](<jadx/sources/com/zhytek/ble/b/a.java#L268-L288>)、[Presenter:843–875](<jadx/sources/com/zhytek/translator/d/i.java#L843-L875>)。BLE 本地认证与云功能授权不是同一概念。

## 7. 语音/录音模式是否改变认证

[AppConfigComponent:104–106、176–178](<jadx/sources/com/zhytek/component/a.java#L104-L178>)的模式 setter/getter对应同一个运行时整数字段；[RecordAct:139–145](<jadx/sources/com/zhytek/translator/activity/record/RecordAct.java#L139-L145>)进入录音页置 `1`，[销毁:233–237](<jadx/sources/com/zhytek/translator/activity/record/RecordAct.java#L233-L237>)恢复 `0`。

[绑定发送:220–231](<jadx/sources/com/zhytek/ble/b/c.java#L220-L231>)无论模式都先复制 16 字节码，仅尾字节模式 1 为 `03`，其它为 `00`。guest 标志使用的是另一个字段：[AppConfigComponent:120–122、180–182](<jadx/sources/com/zhytek/component/a.java#L120-L182>)，不能与录音模式混同。录音命令本身也以业务已连接为前提：[BleCmdModel:115–140](<jadx/sources/com/zhytek/ble/b/b.java#L115-L140>)；UI 录音还有存储/低电量检查：[RecordPresenter:82–112](<jadx/sources/com/zhytek/translator/d/l.java#L82-L112>)。

因此静态证据支持“连接时选择设备工作模式，仍认证”，**不支持“进入录音模式可以免码”**。已经连接时切页与重连时取该标志的区别、不同尾字节的固件行为和失败原因仍未知；本轮不通过发送命令验证。

## 8. 合法复用的下一步：最小用户配合与停止条件

先只请用户回答三项（无需给任何码或数据）：

1. 原 App 在 **Android 还是 iPhone**、手机系统版本、App 版本/包名是否与样本一致？本报告只覆盖这一 Android 样本，不推导 iOS 容器路径。
2. 原 App 是否曾成功连接这支自有设备、目前是登录还是 guest、是否仍保留原安装/原数据？只回忆或给不含账号的现有页面截图，不要求启动 App、联网或重新连接。
3. 是否已有**用户自己合法取得的离线备份/导出**可供后续独立授权分析？先只说明备份类型和是否有 App 私有数据库，不上传整个备份。

若已有合法离线副本，下一轮须先明确“仅分析该用户自有备份”的授权与范围，**在本地副本上先检查 schema、只确认目标 key 是否存在、字符数及是否全为十六进制，报告不打印 value**；不必接触 Token、手机号、翻译内容或录音。需要一致性副本，不能假设单独拷出的主库一定含最新值。真正复用所需值应只保存在用户本机受限文件/内存，不写本研究报告、不上云。

若没有已有导出，不把 `allowBackup=true` 当作读取权限，也不安装旧 APK、root、重签名、hook、run-as/adb读取或修改原 App；先由用户确认平台与可用的官方/系统备份方式，再决定是否有合规且可行的后续途径。**取不到原码时就停在未知，不用 guest 请求或猜码替代。**

即使确认存在规范码，也只能证明“缓存可取、客户端使用方式明确”。是否仍被这支固件接受、是否会改写绑定、是否需要其它状态、能否跨手机/电脑复用，必须在后续**单独明确授权**协议写入和通知订阅后验证；本次静态报告和既有 GATT 只读授权均不授予这些操作权限。
