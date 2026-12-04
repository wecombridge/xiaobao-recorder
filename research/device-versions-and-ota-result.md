# 私有版本读取与真实参数升级检查（2026-12-01）

用户明确同意读取私有SN、固件及资源版本，用于查找匹配固件；随后要求优先制作Mac连接保持工具。

## 实机读取

[脱敏BLE日志](<evidence/versions-20261201-first.log>)显示固定设备重新接受默认绑定 `0C 01`。之后仅发送三条查询：`0F`私有SN、`11`固件版本、`12`资源版本；分别收到回复，正常断开、exit0。总计两条握手加三条查询，没有录音、保活循环、设置或OTA写入。

- 实际固件版本：`0.03.27`。
- 实际资源版本：`0.01.38`。
- 私有SN不回显，不抄入本报告；保存于被忽略的本地private目录，文件0600、当前用户所有，目录0700。它不是标准2A25的通用序列号。
- 按[源码路由](<cmcm/alternate-jadx/sources/d/y/h/k/k.java#L60-L84>)从真实SN派生 `manufacturer=STAROT`、`project=B01AJ`。没有用外壳B01A猜项目。

[受限读取工具](<../inspect_versions.swift>)默认不使用蓝牙，显式执行才连接；绑定确认与写入ACK都通过后，串行读取三项，每项仅一次。SN不进stdout日志；严格解析、写600私有文件，退出前正常断开。两项新离线测试与既有测试合计46项通过，Swift类型检查通过。

## 国际发布接口：一次请求超时

按实际派生项目与源码中的Android版本1.1.6，发起一次GET：

`http://137.116.130.235:6001/v1/api/release/app`

参数为STAROT/B01AJ/1.1.6/android，只发送产品项目，不发送完整SN、账号或密码；不跟随重定向、不自动重试。结果为 **ReadTimeout**，没有取得HTTP状态或兼容清单，未进入release/device第二阶段。不能据单次超时断言服务永久停运。

## 国内接口：未登录请求成功，但下载地址为空

根据[请求构造](<cmcm/alternate-jadx/sources/d/y/m/f/f.java#L45-L57>)向 `https://xbtranslate.cmcm.com/cmt/2/api/ota_check` 发送一次JSON POST，使用实机私有SN与实际firm/res，App标识/版本按源码。没有账号会话，`at/id`为null，不伪造有效token，不读取用户密码。完整SN仅通过这个原App域名的有效TLS连接用于升级检查，不出现在日志/聊天。

选择null的依据：源码[BaseActivity.s](<cmcm/alternate-jadx/sources/com/allens/lib_base/base/BaseActivity.java#L209-L211>)读Hawk，Hawk键缺失时返回null（[get路径](<cmcm/alternate-jadx/sources/d/t/a/g.java#L23-L25>)、[底层缺值返回](<cmcm/alternate-jadx/sources/d/t/a/d.java#L110-L129>)）。这是显式未登录查询，不冒充已登录用户；服务器如拒绝即停止。本次没有发生拒绝，也未据此尝试任何权限绕过。

返回[脱敏摘要](<evidence/firmware-domestic-safe-summary-20261201.json>)：

| 字段 | 实际值 |
|---|---|
| HTTP | 200 |
| ret | 0 |
| latest_version | true |
| mandatory | false |
| latest_firm | A.01.05 |
| latest_res | A.01.03 |
| firm | 空字符串 |
| res | 空字符串 |

**这证明该查询端点本次可响应，不证明已取得固件包或已确认有更新。**返回标记“latest_version=true”但版本文字与实物0.03.27/0.01.38不一致，不能武断写成“当前版本已最新”或“A.01.05确定适配且可升级”。两条下载地址确实为空，没有任何固件下载、验签、刷写。未伪造旧版本以诱导下载地址，也没有枚举对象存储或使用APK内嵌存储认证配置。

原始接口响应保存在本地0600 private文件，未作公开交付；摘要不含SN、token或私有URL。未进行用户账号登录、验证码、改密或会话更换。

## 后续

当前用户优先目标已改为Mac保持连接，工具见[小豹连接助手](<../tools/B01AKeeper/README.md>)。固件方面下一步仍需可追溯的匹配原包、正确版本解释及恢复证据；不能把空URL响应填成猜测的固件地址。
