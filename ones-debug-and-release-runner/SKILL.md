---
name: ONES Debug & Release Runner
description: 用于 ONES 平台开发调试、远程环境更新、Jenkins 发布验证与问题沉淀；覆盖 Jenkins MCP、ONES MCP、Chrome MCP。
license: MIT
---

# ONES Debug & Release Runner

## 1. 适用场景
- ONES 平台 API / 插件生命周期问题排查
- 迭代DEV环境构建与分支开发联调与回归验证

## 2. Preflight（硬门禁）
未满足以下条件，不进入构建/部署。

1. 迭代信息必填  
- 必须有迭代号（例：`P8210`）
- 基线默认枚举值：`master`
- 缺失时先向客户补充

2. 环境信息必填  
- 必须有目标环境（例：`p8210-k3s-1`）
- 缺失时先向客户补充
- 若客户未提供环境，则先创建新环境

3. 分支校准  
- 若本地无对应迭代分支，则从远程基线切出  
- 示例：`origin/master -> P8210`

4. `kubectl` 连通性与目标环境一致性
- 本地 `kubectl` 必须能连到目标远程环境，并能看到 `ones` 命名空间核心 Pod。
- 若 skill 内置脚本 `scripts/debug-dev.sh` 可用，优先可直接执行该脚本完成远程环境联通与本地 `~/.kube/config` 同步，再继续后续校验。
- 若走 `debug-dev.sh` 路径，先确认 `~/.ssh/config` 中存在可用的 `Host devjump`；脚本执行完成后，仍必须执行 `kubectl config get-contexts`、`kubectl get ns`、`kubectl -n ones get pods`、`kubectl -n ones get svc ones-platform-api-service` 与入口 `curl` 检查做二次验真。
- 若本地 `~/.kube/config` 中没有目标远程环境的连接信息，必须先提醒用户到目标环境的操作机上执行 `kubectl config view --raw`，获取对应环境的 `client-certificate-data` 与 `client-key-data`，补充到本地 `~/.kube/config`。
- 可参考如下最小配置结构补充到 `~/.kube/config`（其中 `server`、`client-certificate-data`、`client-key-data` 均以目标环境实际值为准）：
  ```yaml
  clusters:
  - cluster:
      insecure-skip-tls-verify: true
      server: https://<env-domain>:6443
    name: <target-cluster>
  users:
  - name: <target-user>
    user:
      client-certificate-data: <client-certificate-data>
      client-key-data: <client-key-data>
  contexts:
  - context:
      cluster: <target-cluster>
      user: <target-user>
    name: <target-context>
  current-context: <target-context>
  ```
- 补充完成后，必须先用 `kubectl config use-context <target-context>` 切换到目标环境配置，再继续后续检查。
- 切换后必须执行 `kubectl get pod` 验证基础连通性；若失败，不进入后续发布与调试。
- 至少执行并留痕以下命令：
  - `kubectl config get-contexts`
  - `kubectl get ns`
  - `kubectl -n ones get pods`
  - `kubectl -n ones get svc ones-platform-api-service`
- 必须确认“当前连接环境 = 目标环境”，至少满足其一：
  - 集群上下文/节点/命名特征与环境名一致（如 `p8210-k3s-2`）。
  - 通过入口域名与环境标识核对（如 `https://p8210-k3s-2.k3s-dev.myones.net`）。
- 若无法确认一致性，停止后续发布与调试，先与客户确认。

5. 远程环境可访问性检查
- 调试前必须先验证目标环境入口可访问。
- 标准检查命令：
  - `curl -i https://<env-domain>/project/api/project/version`
- 判断口径：
  - 返回 `200`：可继续后续调试。
  - 返回 `404`：视为远程环境当前不可访问，不直接进入调试，必须先走“开机”流水线。
  - 返回其他状态码或网络错误：先保留响应结果/报错，再结合入口域名、Pod 状态、服务状态继续排查。
- 若访问 `/project/api/project/version` 返回 `404`，视为远程环境当前不可访问，不直接进入调试。
- 此时必须优先执行“开机”流水线：`/job/ones-k3s-single-deploy/view/华为云-k3s/job/ones-k3s-single-deploy-start-huaweiyun/`
- 开机完成并确认接口恢复可访问后，才继续后续调试流程。

6. 环境类型确认（SaaS / 非 SaaS）
- 规则：仅当目标环境被确认为 **SaaS** 时，才执行“第 8 章 SaaS 生命周期管理”。
- 当前阶段（临时策略）：先直接向客户确认“该环境是否为 SaaS 环境”。
- 确认后必须“打标记”并写入本地迭代文档，避免同一次调试反复询问。
- 若未确认环境类型，禁止进入生命周期操作步骤。
- 若确认为“非 SaaS”：
  - 提示客户先按 wiki 指引将环境临时切换为 SaaS：`https://our.ones.pro/wiki/#/team/RDjYMhKq/space/DJn91vTZ/page/5B4CFsvb`
  - 在客户完成转换并再次确认前，停止 SaaS 生命周期相关操作。

7. 调试账号确认（SaaS 调试前必填）
- 进入 SaaS 调试前，必须先向客户确认可用账号。
- 默认账号可使用：`blue@ones.cn` / `Test1234@`（若客户未提供其他账号）。
- 若默认账号不可用，先向客户索要可用账号后再继续。

8. 插件包路径确认与复用（安装/升级必填）
- 当用户请求涉及“插件安装/升级”时，必须先向用户确认插件包路径（单文件）或插件包目录。
- 缺失路径时，不进入安装/升级操作。
- 确认后必须记录到本地迭代文档（建议记录：低版本包、高版本包、目录、最后确认时间）。
- 后续同迭代再次发起安装/升级时，先提示用户“将使用已记录路径”，并让用户确认是否沿用。

## 3. 流水线映射（固定）
- 创建新环境：`/job/ones-k3s-single-deploy/job/ones-k3s-single-deploy-deploy-from-image-and-update-huaweiyun`
- 更新环境：`/job/ones-k3s-single-deploy/view/华为云-k3s/job/ones-k3s-single-deploy-upgrade-huaweiyun/`
- 开发分支构建：`/job/ones-dev-build/`
- 开机：`/job/ones-k3s-single-deploy/view/华为云-k3s/job/ones-k3s-single-deploy-start-huaweiyun/`
- 开启多团队：`/job/ones-k3s-single-deploy/job/ones-k3s-single-deploy-open-multiple-team-huaweiyun`

## 4. 标准流程（必须按顺序）
1. 校验 Preflight 信息（迭代、基线、环境、分支）。
2. 先检查远程环境入口；若 `/project/api/project/version` 返回 `404`，先走“开机”流水线恢复环境。
3. 先把改动方案落盘到本地文档。
4. 提交方案给客户确认。
5. 客户确认后，才开始本地代码修改与最小测试。
6. Jenkins MCP 触发开发分支构建，产出镜像 tag。
7. 根据是否已有环境，选择“创建新环境”或“更新环境”流水线。
8. rollout 后执行健康检查与版本核对。
9. 执行测试用例并记录结果。
10. 用 ONES MCP 同步结论到文档/工单，附关键证据。

## 5. Jenkins MCP 执行规则
- 先构建后部署，禁止跳步。
- 每次发布必须记录三元组：`commit` / `image tag` / `pipeline build number`
- 失败先看 console output，再决定重试或回滚。

## 6. ONES MCP 执行规则
- 结论必须结构化：现象、复现步骤、根因、影响、建议。
- 文档必须附证据：日志时间点、trace_id、堆栈、SQL/请求样本。

## 7. Chrome MCP 执行规则
- 用于验证前端触发链路与接口参数。
- 必要时抓取：network request/response、console、性能信息。

## 8. SaaS 生命周期管理（仅 SaaS 环境可执行）
适用于 SaaS 环境插件调试与回归，默认在 `ones-tools` Pod 内通过 `ones-platform-api-service:9008` 调用。
详细调用示例可复用项目内文档：`P8210/saas-plugin-manager.md`。

1. 前置检查
- 确认插件包可用（低版本/高版本 `.opk` 路径明确）。
- 确认目标组织/团队范围与测试账号可用。
- 记录本次测试对象：`app_uuid`、`instance_uuid`、插件版本。
- 若是安装/升级场景，先读取已记录的插件包路径并向用户确认是否复用。
- 若当前环境默认只有一个团队，但测试场景需要多团队，必须先开启多团队能力，再创建测试团队。
- 开启多团队固定走 Jenkins 流水线：`/job/ones-k3s-single-deploy/job/ones-k3s-single-deploy-open-multiple-team-huaweiyun`
- 开启完成后，再通过目标环境接口创建团队。示例：
  ```bash
  curl 'https://<env-domain>/project/api/project/organization/<organization_uuid>/create_team' \
    -H 'Content-Type: application/json' \
    --data-raw '{"team_name":"<team_name>","team_owner":"<team_owner>"}'
  ```
- 已知示例：
  - 环境：`https://p8210-k3s-2.k3s-dev.myones.net`
  - 接口：`/project/api/project/organization/Afgzgn7H/create_team`
  - 请求体：`{"team_name":"xxx","team_owner":"xxx"}`
- `team_owner` 必须使用目标环境中的有效用户标识；创建后要立即校验团队是否可用于后续插件启用/停用、安装、升级测试。

2. 标准顺序
- 卸载前置：若插件已安装，先停用所有团队，再卸载。
- 安装低版本：`upload_opk -> install`。
- 若测试需要多团队且环境当前只有单团队，先执行“开启多团队”流水线并补齐测试团队。
- 批量启用团队：按测试要求（如 1000 团队）执行启用。
- 升级高版本：再次 `upload_opk` 后执行 `upgrade`。
- 升级后验证：新增路由可访问、旧路由不回归、生命周期事件无异常。

3. 核心接口（示例）
- 上传：`POST /plugin/upload_opk`
- 安装：`POST /plugin/install`
- 升级：`POST /plugin/upgrade`
- 卸载：`POST /plugin/uninstall`
- 团队启停：使用对应 enable/disable 接口（按 scope/team 维度调用）

4. 验证与证据
- 必查日志：`ones-platform-api` 生命周期冲突/错误日志。
- 必留证据：请求参数、响应体、关键时间点、trace_id、版本号。
- 至少输出结论四段：现象、复现步骤、根因、影响与建议。

## 9. 切换saas 环境
1. 进入 installer-api的pod里面
kubectl exec -n ones-installer -it installer-api-xxx -c installer-api -- bash -c "cd /data/ones/ones-ai-k8s && bash"
2. 确认是否是saas环境
在pod里执行 make get_value KEY=serveMode 看是否是saas，如果不是则是私有部署环境
3. 如何把环境切成saas环境
修改 config/private.yaml 
```
enablePlugin: true
serveMode: saas
cloudType: "saas"
```
然后执行 make setup-ones 以完成 切成saas 环境
