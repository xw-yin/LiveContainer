# SideStore 登录修复方案

本文记录修复前的审查和验收计划。SideStore 0de157b9 与 SideSign 040c590 已实现主要改动，保留现有 Keychain 存储格式。模拟测试已覆盖注册、状态复用和重同步，真机验证仍待完成。

审查基线为 LiveContainer fe129cd0、SideStore d90dbe49、SideSign f629566 和 AnisetteKit db8b410。参考 [iLoader 登录入口](https://github.com/nab138/iloader/blob/598905f1716c1944b43502328db1cf51610a8f3c/src-tauri/src/account.rs#L194-L215) 和 [Cargo.lock](https://github.com/nab138/iloader/blob/598905f1716c1944b43502328db1cf51610a8f3c/src-tauri/Cargo.lock#L2620-L2623) 锁定的 [isideload 1.0.0](https://docs.rs/crate/isideload/1.0.0/source/src/anisette/remote_v3/mod.rs)。已核对发布包校验值。以下为代码审查结果和拟实施步骤，设备最近一次失败的阶段待确认。

## 第一批改动，修复已有 ADI 的重新同步

1. 先在 CI 打完补丁的 SideSign 上复现。预置有效 ADI，模拟冷启动和首次获取 headers 成功，再让 GrandSlam init 返回 hsc 434 和测试 SIM。检查第二个请求的路径和测试状态是否一致。
2. [AnisetteKit](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/AnisetteClient.swift#L210-L219) 复用时返回的新增 blob 为空。[SideSign](https://github.com/raj-sh-git/SideSign/blob/f629566b2325a552d2be9dc9b5b047890b91d033/Sources/Anisette/AnisetteDataManager.swift#L527-L552) 只缓存新增值，认证入口又没有传入已有值。结果是重同步用空数据跳过 v3，退回根路径 GET，丢失 SIM。
3. 在 apple-auth-sidesign.patch 中区分本次有效值和需要回写的新增值。将有效值、服务器、设备标识和状态版本绑定到本次认证，避免从其他并发会话借用全局缓存。缓存失效后从同一状态重新加载，无法匹配时明确失败。v3 登录路径禁止回退 v1，保留原始错误分类。只允许一次重同步和一次 init 重试。
4. 验收覆盖冷启动、刚完成注册、缓存命中、切换服务器、并发刷新、缺失 SIM、二次 434。断言正常复用不发起注册，重同步携带同一份测试 ADI 和 SIM，不访问根路径。

## 第二批改动，避免首次注册重复调用 Apple

1. isideload 在 WebSocket 收到 GiveStartProvisioningData 后才请求 SPIM。[当前实现](https://github.com/mahee96/AnisetteKit/blob/db8b41022697b6c19be8a5f01a1ce834145a2a26/Sources/AnisetteClient.swift#L237-L287) 在打开远端会话前取得 SPIM。把首次注册改成由同一个已就绪的 v3 会话驱动。固定身份时跳过无效的 client_info 查询。每个出口都关闭会话，包括取消和 PTM 失败。
2. 在收到并验证 ProvisioningSuccess 后，先将设备标识和 ADI 作为一个有版本的记录安全保存，再请求 headers。写入失败明确返回。首次 headers 超时后仍可复用新状态。以设备为单位合并并发注册，保留已有 Keychain 数据，不增加全量清除迁移。
3. 当前 AnisetteKit 接口接收已生成的 SPIM，并在取得 headers 后才返回新增 ADI。需要调整依赖接口并锁定修订，或在 SideSign 内实现独立的远端协调逻辑。仅修改 SideStore 外层循环无法改变顺序。
4. 验收要求坏节点在握手前失败时对 Apple 的注册请求为零。模拟注册成功、headers 超时、进程重启后再次登录，累计成功注册一次。已有 ADI 的正常刷新不走注册。

## 第三批改动，统一错误处理和状态恢复

- 分开记录远端连接、Lookup、SPIM、PTM、headers、GrandSlam init、重同步、双重认证和刷新。只记录随机流程编号、阶段、候选序号、状态是否存在、HTTP 状态和白名单错误码。禁止记录原始响应、账号、设备标识、验证码、SIM、ADI、请求头和令牌。
- 用结构化阶段和状态替代 localizedDescription 匹配。远端连接失败允许有限切换。SPIM 503 和 PTM 401 都停止本次自动注册，分别报告服务不可用和注册完成请求被拒。尊重 Retry-After，不断言限流或固定等待时长。PTM 已使用远端 CPIM。
- 将明确的 v3 状态失效交给唯一的恢复入口，每次操作至多恢复一次。移除 SignInOperation 中按错误文本清空状态的逻辑。对 -80045 单独收集阶段证据。恢复失败保留旧记录，成功切换后检查旧会话是否需重新认证，不修改签名证书。
- 对比 v3 返回的 routing_info 与当前 AnisetteKit 的默认值和注册缓存。用不同的模拟值验证普通请求与重同步路径，确认优先级后再改。暂时保留现有客户端身份。

## 发布门槛

扩展 AppleLoginTests.swift 和 run_apple_login_tests.py，增加执行实际依赖调用链的模拟传输测试，覆盖上述请求顺序、次数、存储及取消。同步更新 verify_integration.sh 和 apple-auth.md 中的旧断言。分批提交，分别验证全新安装、保留数据升级、杀进程重登和后台刷新。真机记录先定位首个失败阶段，若停在 SPIM 或 PTM，优先发布第二批。未走到 434 的故障不能用第一批修复解释。
