# 小豹 APK：有界纯静态 payload 恢复

## 结论

**可恢复 3 个业务 DEX 的结构、类表、字符串表；不可据此恢复实际登录请求构造。** 关键登录类的所有 code_item 指令区均被清零；不是 JADX 单纯没反编译出来。存在尚未解释的 1,819,005 字节尾部，可能与壳的分离字节码/索引有关，但本次未证明格式或恢复算法，按有界要求停止。不猜测接口拼接、参数、密码变换、header/signature，也没有得到用户绑定码。

本子任务只使用已有 Python 3.13 标准库读取指定 APK/既有 JADX 目录作为数据；不读取 auth.md/凭据，不联网，不调用登录/SMS/guest，不操作设备，不执行或加载 APK/.so，不安装依赖，不修改原样本。壳 .so 仅作为 ZIP 内字节做 ASCII 字符串匹配。

## 样本与压缩格式证据

- [原 APK](../apk/com.cmcm.cmtranslator-1.1.6.apk) MD5：`65dfdf0985de50cdd13221c4b562ffd4`。无法仅靠包名版本证明来源真实性；先前页面 MD5 不一致这一风险未消除。
- `assets/0OO00l111l1l`：3,971,256 字节，SHA256 `4037bf0554581fc66112799e17e1a8b2049100d04da0b7a8926870bf9a587d56`。
- APK 中 `lib/arm64-v8a/libshell-super.2019.so` 的静态可打印字符串包含 `[ucl_nrv2d_decompress_8]src=%x,src_len=%x,dst=%x,dst_len=%x`、`uncompress indexdata  failed`、`uncompress bytecode failed`、`UnpoisonDexDataToMemory:enter`。这些是算法线索，不是执行行为。
- 实现了纯 Python、有输入/输出上限的 NRV2D 解码；从 payload 偏移 24 解码成功。前 4 字节块数为 3；每块头依次为 u32 `555 / 原始长度 / 压缩长度 / 1111`；每个压缩流后另有 4 字节未解释 trailer。解压结果前 16 字节为封装信息，随后 `dex\n035\0`。
- [可复现恢复脚本](unpacked/static_nrv2d.py)、[精确偏移及哈希摘要](unpacked/recovery-summary.json)。所有解码流都到达 NRV2D 结束标记，并严格满足声明输出大小。

| 输出 | 容器块头偏移 | 压缩流偏移 | 压缩大小 | DEX 大小 | 类数 | 字符串数 |
|---|---:|---:|---:|---:|---:|---:|
| [payload-1.dex](unpacked/payload-1.dex) | 8 | 24 | 1,369,639 | 5,894,532 | 5,865 | 35,661 |
| [payload-2.dex](unpacked/payload-2.dex) | 1,369,667 | 1,369,683 | 384,407 | 1,753,164 | 1,198 | 10,377 |
| [payload-3.dex](unpacked/payload-3.dex) | 1,754,094 | 1,754,110 | 398,137 | 1,561,700 | 1,744 | 12,220 |

3 个 DEX 的 file_size、header_size=112、endian_tag=0x12345678 正常，**Adler32 均匹配，SHA1 均不匹配**。这不能当成完整原始 DEX 或样本真实性认证；没有“修复”校验字段。

## 登录相关的确切字符串证据（不等于调用链）

均在 [payload-2 字符串表](unpacked/payload-2-strings.json)，以下偏移相对恢复后的 DEX 起点：

| string_id | string_data 偏移 | 字符串 |
|---:|---:|---|
| 5235 | 0x149413 | `account/2/api/app/login` |
| 5236 | 0x14942c | `account/2/api/app/loginPwd` |
| 5237 | 0x149448 | `account/2/api/sms/code` |
| 5238 | 0x149460 | `account/2/api/user/logout` |
| 5201 | 0x148fea | `access_token` |
| 3430 | 0x13bbcf | `LoginBean.ResultBean(access_token=` |
| 3433 | 0x13bc17 | `LoginModel.java` |
| 3434 | 0x13bc28 | `LoginPresenter.java` |

同一 DEX 还含 `https://account.cmcmapp.com/`、`http://biz.cmcmapp.com/app/1/api/`、`https://xbtranslate.cmcm.com/cmt/2/api/`。**没有证明哪个 base URL 与哪个路径、HTTP method、参数编码或 header 关联；不应将这些直接拼成可用请求。** `phone` 等通用字符串也不足以认定登录参数。

[payload-1 字符串表](unpacked/payload-1-strings.json) 有 `BIND_CODE`、`setBindCode`、`bindCode is marked @NonNull but is null`，只能说明存在绑定码相关符号，不能证实响应绑定码字段或用户实际码值。

## 准确阻点：DEX 指令区清零

[元数据检查脚本](unpacked/inspect_business.py) 直接解析 class_defs/class_data/method_ids/code_item，结果见 [business-metadata.json](unpacked/business-metadata.json)。

- `Ld/y/l/c/d;`（source `LoginModel.java`）4/4 个有 code_item 方法的指令区全零。例如 method_id=4409，code_item 偏移 734908，insns_size=53；从 734924 开始的 106 字节全零。
- `Ld/y/l/c/c;`（source `LoginModel.java`）6/6 全零。
- `Ld/y/l/d/w;`（source `LoginPresenter.java`）21/21 全零。
- `Lcom/starot/model_login/activity/LogInAct;` 30/30 全零。
- `LoginBean` 及内部 `ResultBean` 的方法指令同样全零；元数据保留了 getAccess_token/getUser_id 等方法名，不包含密码变换或签名实现。

另外做了 [DEX 注解静态扫描](unpacked/inspect_annotations.py)，输出为 [注解列表](unpacked/retrofit-annotations.json)（文件名沿用最初寻找 Retrofit 的目标，不代表这些注解都是 Retrofit）。未找到包含 account 登录路径的 method/parameter 注解，因此也不能绕过清零代码靠接口注解证明参数。

压缩 DEX 三块及其 trailer 结束于容器偏移 2,152,251；余下 1,819,005 字节从 `25 63 04 00 99 68 ab 83 25 f3 b6 ed 3d 52 c8 21` 开始。此尾部格式/密钥/映射未确定；进一步需要研究壳本地实现如何恢复 indexdata/bytecode，超出本次“短时、有界纯静态尝试”，故不继续。
