# 替代样本：登录与 BLE 绑定凭据的静态追踪

仅只读分析主线程提供的 [alternate-jadx 源码](alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java)。本子任务无 HTTP/设备操作，不读取凭据、不运行 APK/.so。以下证明的是该样本的代码行为，**不是当前设备已经接受或用户账号持有的实际绑定码**；替代样本来源真实性仍由主线程评估。

## 核心发现

**BLE 绑定码不是 LoginBean 返回字段，也没有在已扫描代码中发现登录后为 SDK 注入账号专属绑定码。SDK 使用可被覆盖的固定默认值：**

```text
5686f5ea0aca4d76aa68108afd9696e9
```

证据链：

1. [BleHelper:65](alternate-jadx/sources/d/y/f/a/h.java#L65) 初始化 `g` 为上述 32 位十六进制字符串；[b():170–172](alternate-jadx/sources/d/y/f/a/h.java#L170-L172) 原样返回 `g`；[d(String):178–180](alternate-jadx/sources/d/y/f/a/h.java#L178-L180) 是其 setter。
2. [SparkSDK.setBindCode:252–260](alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L252-L260) 拒绝 null、忽略空串，非空时调用上述 setter。对整个替代源码目录搜索 `setBindCode`，**只找到此声明，未找到调用点**。这不排除反射/缺失 DEX/其他版本覆盖，不能提升为“绝不覆盖”。
3. [Version2InitHelper:11–15](alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/version/version2/Version2InitHelper.java#L11-L15) 初始化时先发送系统状态，然后调用 `a(false, h.k().b(), h.k().r())` 发送绑定码，再设置 `Speed_40`。
4. [BleModelConnectHelper:124–138](alternate-jadx/sources/d/y/f/a/b/j.java#L124-L138) 两个设备版本分支均实例化 Version2InitHelper，并调用 `init()`。这个绑定握手属于 BLE 初始化，而非 HTTP 登录响应处理。

## 绑定码如何进入 BLE 命令

[命令构造:422–447](alternate-jadx/sources/d/y/f/a/a/c/b.java#L422-L447)：上述正常分支 `z=false` 会把绑定码作 hex 解码，构造 18 字节：

```text
byte[0]    = 0x0d
byte[1:17] = hex_decode(bindCode)  // 16 bytes
byte[17]   = recordMode ? 0x03 : 0x00
```

- [HexUtil.d:49–61](alternate-jadx/sources/d/y/f/a/g/e/a.java#L49-L61) 明确按两位十六进制转换成一字节，不是再次 MD5，也不是 ASCII 32 字节。
- `h.r()` 返回 `h.e`：[BleHelper:135–137](alternate-jadx/sources/d/y/f/a/h.java#L135-L137)；[SparkSDK.setRecordModel:274–280](alternate-jadx/sources/com/starot/lib_spark_sdk/SparkSDK.java#L274-L280) 调用 `h.e(z)`，因此末尾标志确实由录音模式控制，不是账号登录状态。[RecordAct:232–237](alternate-jadx/sources/com/starot/model_record/activity/RecordAct.java#L232-L237) 进入录音页设置 true。
- [命令写入:104–115](alternate-jadx/sources/d/y/f/a/g/d/a/k.java#L104-L115) 直接将构造好的数组交给 `h.b(byte[])`；[BleHelper:293–295](alternate-jadx/sources/d/y/f/a/h.java#L293-L295) 写 `f5694a`；其 [UUID 定义:9–10,20](alternate-jadx/sources/d/y/f/a/g/b/a.java#L9-L20) 为 `0000ff01-0000-1000-8000-00805f9b34fb`。这里不是 FF11 数据通道。
- 源码另有 `z=true` 分支发送固定文本标识，但 Version2InitHelper 明确传 false；本报告不把备用分支当成常规绑定链。

## 握手响应与登录响应相互独立

- [ConnectStatusCmdParse:9–12](alternate-jadx/sources/d/y/f/a/a/a/c.java#L9-L12) 从设备回复 `bArr[1]` 解析状态并上报“绑定码回复”。[ConnectStatusType.convert:19–20](alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/connect/ConnectStatusType.java#L19-L20) 定义 `1=Success`、`2=Refuse`、`0/其他=ConnectFail`。这证明有独立设备确认步骤；单凭取到账号 token 不等于 BLE 已绑定。
- [LoginBean:4–11](alternate-jadx/sources/com/starot/model_login/bean/LoginBean.java#L4-L11) 外层字段 `msg/result/ret`，ResultBean 仅 `access_token/user_id`，无绑定码字段。
- [LoginPresenter 回调:23–34](alternate-jadx/sources/d/y/l/d/u.java#L23-L34) 登录成功只持久化 `User_Id/User_Token/User_Phone/isLogIn`，然后通知视图 `h()`。此回调未将 token/user_id 转成绑定码，也未调用 setBindCode。
- 用户 token/id 在 [LanguageConfigTools:31–34](alternate-jadx/sources/d/y/a/b/d.java#L31-L34) 被传入 OrionSDK.getLanguageInfo，属于语言配置/云服务链，不能当成 BLE 绑定码来源。

## Version1 与 B01A：不能直接套用默认码

- [BleDeviceVersion:7–26](alternate-jadx/sources/com/starot/lib_spark_sdk/model_ble/scan/config/BleDeviceVersion.java#L7-L26) 定义 Version1=4（convert(6)也映射 Version1），Version2=5。仅靠 B01A 名字未能证明其应选哪个版本，当前无设备操作验证。
- [BleHelper.readPower:140–154](alternate-jadx/sources/d/y/f/a/h.java#L140-L154) 确有 Version1 使用 180F/2A19 电池读取而 Version2 使用缓存的差异；[播放分支:372–380](alternate-jadx/sources/d/y/f/a/h.java#L372-L380) 也保留两个协议分支。不能因初始化 helper 的类名就说两版本所有协议一致。
- 不过，当前可见的 **启动写入链** 明确为：[BLE连接完成:171–183](alternate-jadx/sources/d/y/f/a/b/j.java#L171-L183) → [服务发现:238–253](alternate-jadx/sources/d/y/f/a/b/j.java#L238-L253) → [MTU成功回调:255–278](alternate-jadx/sources/d/y/f/a/b/j.java#L255-L278) → `h()`。在 [h():124–138](alternate-jadx/sources/d/y/f/a/b/j.java#L124-L138) 中 Version1 分支和 else 分支都选 Version2InitHelper，Version1 分支仅额外创建 `new u()`；随后均 `init()`。从已提供源码未发现另一条 Version1InitHelper，但这只能说明该样本可见启动实现，不证明 B01A 固件接受此码。
- **替代来源当前只恢复 classes.dex / classes2.dex，缺 classes3.dex 的完整代码**（按主线程提供的样本范围）。因此未搜索到 setBindCode 调用只能作为有限阴性证据，第三块代码或运行配置仍可能覆盖默认值。原腾讯壳样本第三块的 shape 不能替代这份来源的真实调用实现。

## 结论与边界

该样本支持“**账号登录取得云端 token/id；BLE 初始化另发 SDK 默认绑定码并等待设备回复**”这条解释。有确定的默认值及发送代码，但没有任何实际设备回复或账号绑定码查询响应，不能声称默认值已在用户设备验证可用。无需继续研究 Tencent 壳才能得到上述静态证据，也无需为验证这条 BLE 绑定链调用 HTTP 登录。
