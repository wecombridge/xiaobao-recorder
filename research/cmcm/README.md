# 新分支核对：账号登录与蓝牙绑定并非同一路凭据

日期：2026-11-30（Asia/Shanghai）。用户确认使用 iPhone，原 App 可以实际录音，并提供本机凭据文件供必要时登录。本轮最终**没有读取凭据内容、没有提交登录、没有取得用户账号 token，也没有对蓝牙设备进行任何操作**。理由是新找到的源码已经提供独立的 SDK 默认绑定值，不应为取得此静态线索无必要地使用用户密码。

## 核心结论与对旧结论的修正

- 之前分析的 `com.zhytek.translator` v1.2.7 确实使用登录响应中的 `deviceBindCode`。这个结论仍仅适用于那个旧样本。
- [苹果官方应用目录](https://itunes.apple.com/lookup?id=1475760151&country=cn)现存“小豹翻译”为 `com.cmcm.cmtranslator`，iOS版本1.1.7，开发者北京金山安全软件有限公司；[App Store页面](https://apps.apple.com/cn/app/id1475760151)。本地保存[官方元数据](<apple-lookup.json>)。**尚未从用户手机核实安装版本，也未分析 iOS 二进制**，所以不能直接声称这就是用户手机的全部实现。
- 同包名的 Android 1.1.6 样本确实有**手机号＋密码**登录，并且登录构造已恢复；之前“没有密码字段”的结论不能套用这个新分支。
- 新分支登录响应模型只有 `access_token/user_id`，其可见登录回调不设置 BLE 绑定值；BLE SDK 另有可覆盖的默认32位hex值，初始化时发送它并等待设备确认。因此**“要取得蓝牙握手值就必须先用账号登录”已不再有充分依据**。
- 这是源码中的默认值，不是从用户账号取得的专属码；**尚未证实 B01A 的当前固件接受它**。仍然没有完成业务绑定或电脑录音。

## 1. 样本和完整性限制

### 7230 下载样本

- [来源页面](https://www.7230.com/d672053)，下载URL `https://dy.7230.com/dynamic.php?s=Base/getDownUrlNews/id/1304130`。
- [APK分析样本](<../apk/com.cmcm.cmtranslator-1.1.6.apk>)：39,310,004 bytes，包名/版本匹配，MD5 `65dfdf0985de50cdd13221c4b562ffd4`，**与页面声称的 `4825e30518cd5c3ac65c92f17f82e4be` 不符**；不能称为已认证官方包。
- [元数据](<apk-metadata.json>)记录包名、版本、证书指纹。只解析未执行。
- 含腾讯保护壳。JADX只得到壳与元数据，后以纯Python NRV2D恢复3个DEX结构，但登录方法指令区全零，不能由此推断参数。见[有界恢复报告](<static-payload-notes.md>)及[恢复摘要](<unpacked/recovery-summary.json>)。保护样本恢复目录中的空方法不是原App真实实现。

### 当游另一来源的局部恢复

- [来源页面](https://www.3h3.com/az/270466.html)，明确提供URL `https://ay1.3h3.com:9444/apkrj/xiaobaofanyi.apk`，服务器总大小38,197,635 bytes。
- 全包下载过慢，在3,375,104 bytes时主动取消；[本地文件只是未完成前缀](<../apk/com.cmcm.cmtranslator-1.1.6-3h3.apk>)，**不是可用安装包**，也没有获得全包MD5/签名认证。
- 使用有界HTTP Range取得ZIP中央目录及完整主DEX；主DEX通过ZIP CRC。已下载前缀恰好完整包含第二DEX，随后仅从本地按ZIP记录提取并校验CRC。对第三DEX的小范围请求返回404，未继续下载。
- [ZIP成员目录与偏移](<alternate-zip-index.json>)；可读代码来自[主DEX](<alternate/classes.dex>)和[第二DEX](<alternate/classes2.dex>)，不是腾讯壳中指令清零的版本。
- DEX自带Adler32匹配，SHA1不匹配；保留原字节，未“修复”字段。ZIP CRC证明成员传输一致性，不证明官方来源或代码未修改。仍缺第三DEX真实代码与官方已知签名比对。
- [JADX日志](<alternate-jadx.log>)exit0，但部分不相关复杂方法仍有反编译限制。本报告仅使用已读到完整代码的链路。

## 2. 已核对的密码登录协议（未实际调用）

完整链路：

1. [MyApp:122–132](<alternate-jadx/sources/com/starot/spark_new_app/MyApp.java#L122-L132>)设置账号服务base URL；[BuildInfo:153–154](<alternate-jadx/sources/d/y/h/c/a.java#L153-L154>)返回它。
2. [LoginModel:10–14](<alternate-jadx/sources/d/y/l/c/d.java#L10-L14>)切换到该base并调用 `account/2/api/app/loginPwd`。
3. [请求参数:30–41](<alternate-jadx/sources/d/y/l/c/c.java#L30-L41>)设置header `appId`、随机UUID `ud`、版本 `av`；表单字段 `un` 为账号、`pw` 为密码两次MD5的小写hex结果。MD5辅助实现：[LoginModel:23–29](<alternate-jadx/sources/d/y/l/c/d.java#L23-L29>)、[HexUtil:96–102](<alternate-jadx/sources/d/y/f/a/g/e/a.java#L96-L102>)。
4. [ObservableProvider:41–46](<alternate-jadx/sources/d/c/a/l/f/a.java#L41-L46>)将两类参数传到API；[ApiService:25–27](<alternate-jadx/sources/d/c/a/l/d/a.java#L25-L27>)是 POST + FormUrlEncoded，不是JSON。注解原名：[POST](<unpacked-jadx/sources/n/c/n.java#L9-L15>)和[FormUrlEncoded](<unpacked-jadx/sources/n/c/e.java#L9-L15>)。
5. [登录成功处理:23–34](<alternate-jadx/sources/d/y/l/d/u.java#L23-L34>)判断ret=0，仅保存账号ID、token、手机号和登录标记；[LoginBean](<alternate-jadx/sources/com/starot/model_login/bean/LoginBean.java#L4-L11>)没有绑定码字段。

静态证据中的目标为 `https://account.cmcmapp.com/account/2/api/app/loginPwd`；没有调用它。仅对账号服务根路径进行无凭据HEAD，TLS正常完成、HTTP500；这不证明登录接口可用或账号有效。旧 `prod.translate.starot.com:5002` 的无凭据HEAD在TLS握手阶段发生Unexpected EOF，未关闭TLS校验，也不据此断言证书过期或全部服务停运。

**密码哈希同样属于登录凭据，不应写入日志或聊天。**本轮未计算用户密码哈希；也未进行重试、验证码、guest登录或重置密码。

## 3. SDK 默认绑定值的独立路径

详细证据见[新绑定链报告](<new-binding-notes.md>)。关键点：

- [BleHelper:65](<alternate-jadx/sources/d/y/f/a/h.java#L65>)初始化一个固定默认hex值；[170–180](<alternate-jadx/sources/d/y/f/a/h.java#L170-L180>)有getter与setter。
- [初始化:11–15](<alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/version/version2/Version2InitHelper.java#L11-L15>)直接读取该值构造绑定命令，而不是读取登录token。
- [Version1/2分支:124–138](<alternate-jadx/sources/d/y/f/a/b/j.java#L124-L138>)都调用同一个初始化helper。因此不能只凭helper名称就把这条路径排除于Version1，也不能据此证明B01A接受默认值。
- [绑定包:422–447](<alternate-jadx/sources/d/y/f/a/a/c/b.java#L422-L447>)为 `0D + 16字节hex解码值 + 模式标记`，发往FF01，设备另有成功/拒绝回复。
- SDK提供可覆盖默认值的 `setBindCode`；在已恢复的两块代码中没找到调用。但第三DEX、反射、不同版本与运行配置仍可能覆盖，**不能写成所有版本均固定或绝不需要账号状态**。

## 4. 凭据保护与实际操作范围

- 用户指定的[凭据文件](<../../auth.md>)只检查了存在性/权限并收紧为0600，**没有读取内容**；聊天、文档、子代理均未获得其账号密码。
- 新增[安全加载辅助模块](<../secure_credentials.py>)与[17项合成数据测试](<../test_secure_credentials.py>)，已通过。模块拒绝公共权限、symlink、错误owner、非正规文件、超长数据、缺失/重复字段；凭据对象repr不含值。**没有对真实凭据调用该模块**。
- [忽略配置](<../../.gitignore>)排除凭据、后续private目录及第三方解包代码。没有复制凭据或账号数据。
- 本轮网络只涉及公开网页/商店/样本下载及无凭据HEAD；没有账号登录POST，没有BLE连接、订阅、写入、录音或刷机。

## 5. 建议下一步

优先验证“SDK内置值能否完成这支B01A的业务握手”，而不是无必要使用账号密码。该操作**必须先取得新的明确授权**，因为它需要命令通知订阅、FF01写入初始化/绑定包，可能影响设备当前连接或绑定状态；现有GATT只读授权不涵盖它。默认值并非硬件实测结果，不应自动发送。

若用户仍要求单独验证账号登录，可按已核对协议进行一次受限尝试，但先说明可能影响iPhone现有登录会话；登录成功也不等同于获得专属绑定码，更不等同于蓝牙认证成功。

## 次日实机更新：默认值被设备接受（2026-12-01）

用户明确授权长按连接后，[单轮握手](<../pair-once-result.md>)收到 `0C 01`，证明SDK默认值被这支B01A当前固件接受，随后正常断开。没有使用账号凭据或登录；没有录音、保活、私有SN/版本读取或OTA。以上“尚未实测默认值”属于2026-11-30研究阶段的历史状态。此次仍不证明永久绑定、无按键自动重连或iOS全链路行为一致。

