# Modules Updater

面向 KernelSU 的轻量级模块更新器：手动触发检查、并发多镜像测速、一键更新、热安装支持，空闲时零常驻、零占用。

- 作者：Analytical_CN
- 当前版本：`beta1001`（versionCode `1001`）
- 开源协议：[MIT](LICENSE)

## 特性

- **多链路并发抓取**：对已声明 `updateJson` 的模块同时探测多个镜像，一次网络往返直接取回 `update.json`；采用响应最快且内容有效的镜像，其余探测立即取消。
- **快速失败**：原始地址明确返回 `404/410` 时立即判定清单失效并结束该模块探测，不再等待代理镜像超时。
- **低开销解析**：`module.prop`、镜像表与更新清单全部用 shell 内建解析，避免在 Android 上频繁 `fork/exec` 外部命令。
- **热安装协议**：支持 KernelSU 热安装；安装阶段使用跨进程互斥锁，避免多个安装任务同时清理暂存目录引发竞态。
- **动态模块描述**：通过 KernelSU 官方 `override.description` 接口（回退为整行改写 `module.prop`）回写检测进度与待更新数量，不修改模块基础信息以外的内容。
- **MIUIX 风格 WebUI**：跟随系统明暗主题；提供状态总览、按状态排序的检测结果、原因说明、镜像模式切换与实时进度。
- **自动处理选项（可选）**：可在 WebUI 开启「弹窗询问是否更新」或「检测到更新自动安装」；默认均关闭，保持手动模式。
- **空闲零占用**：不包含常驻脚本或服务，所有流程在检测/更新结束后立即退出并清理临时文件。

## 触发方式与职责边界

| 入口 | 行为 |
| --- | --- |
| 管理器模块页「执行」（`action.sh`） | 默认只检测并回写待更新数量，**不安装**；若开启「检测到更新自动安装」，检测命中时直接下载安装（该入口无弹窗界面） |
| WebUI 打开页面 | 默认仅读取缓存/状态文件，**不自动检测**；若开启任一自动处理选项，会自动检测一次并在命中更新时弹窗询问或自动安装，没有更新则保持静默 |
| WebUI「检查更新」 | 手动检测；命中更新时按已开启的自动处理选项弹窗或自动更新，默认只读 |
| WebUI「更新全部」 | 手动下载并安装可更新模块 |

检测过程中，模块描述会动态显示 `检查中……——当前至少有 N 个模块需要更新`；检测或更新结束后回写最终摘要。

> 说明：KernelSU 管理器没有提供「进入模块页」回调，也没有模块侧弹窗接口；真正的自动处理在模块被触发的入口生效（WebUI 打开、WebUI 检查、管理器 Action）。模块不常驻、不注册守护进程。

## 自动处理选项

WebUI 底部「检测到可更新模块后」有两个开关（保存在模块目录 `options.conf`，默认均关闭）：

| 开关 | 效果 |
| --- | --- |
| 弹窗询问是否更新 | 检测到可更新时弹出确认框，选择「稍后」或「立即更新」；没有可更新则静默 |
| 检测到更新自动安装 | 检测到可更新后直接下载并逐个安装，不再询问；两项同时开启时以本项为准 |

- 仅开启「弹窗询问」时：WebUI 打开会自动检测，命中更新弹窗询问；管理器 Action 只检测并把描述写成「N 个模块可更新 · 打开 WebUI 确认是否更新」。
- 开启「自动安装」时：WebUI 打开或管理器 Action 都会直接走「扫描 → 并发下载 → 逐个交给 KernelSU 安装」链路；没有更新则静默结束。
- 两个开关都关闭时：保持原本的手动模式，打开 WebUI 不会自动检测。

状态文案说明：

- `可更新`：远端 `versionCode` 高于本地。
- `已是最新`：远端 `versionCode` 不高于本地。
- `已暂存 · 重启生效`：模块的新版本已安装并标记 `update`，等待重启。
- `无法确认`：所有镜像均不可达或返回非有效更新清单（列表会给出具体原因）。
- `清单失效`：原始清单地址返回明确的 HTTP 404/410。
- `清单异常`：返回了 HTTP 成功但不是有效更新清单（缺少必要字段或缺少 `zipUrl`）。

## 安装

1. 前往 [Releases](../../releases) 下载最新的 `Modules-Updater-betaXXXX.zip`。
2. 打开 KernelSU 管理器 → 模块 → 从本地安装，选择下载的 zip。
3. 按管理器提示重启生效。

要求：

- 设备已通过 KernelSU 获取 root，且管理器支持 WebUI 与热安装协议。
- 被更新的模块需在其 `module.prop` 中声明符合 KernelSU 规范的 `updateJson` 地址。

标准 `update.json` 格式示例：

```json
{
  "version": "1.2.0",
  "versionCode": 120,
  "zipUrl": "https://example.com/module-1.2.0.zip",
  "changelog": "https://example.com/changelog.md"
}
```

当远端 `versionCode` 大于本地 `versionCode` 时判定为可更新。

## WebUI 使用

- 顶部总览卡展示检测/更新进度与状态统计。
- 「检查更新」为只读操作；有可更新模块后「更新全部」可用。
- 镜像模式支持 `auto`（并发探测自动选最快）、`direct`（直连）以及 `mirrors.conf` 中内置的单个镜像；选择结果保存在模块目录的 `mirror.mode`。
- 镜像表位于 `mirrors.conf`，格式为 `名称|URL模板|超时秒`，`{URL}` 会替换成原始地址；仅 GitHub / GitHubusercontent 地址会走代理模板，其它地址固定直连。

## 项目结构

```text
.
├── module.prop           # 模块清单
├── action.sh             # 管理器模块页「执行」：默认只检测并回写描述；开启自动安装时会更新
├── customize.sh          # 安装器入口
├── hotinstall.sh         # 热安装声明
├── uninstall.sh          # 卸载清理
├── mirrors.conf          # 内置镜像表
├── scripts/
│   ├── core.sh           # 核心库：并发抓取、解析、锁、描述回写、状态
│   ├── check.sh          # 只检测
│   ├── update.sh         # 下载并逐个安装
│   ├── status.sh         # WebUI 初始状态读取
│   ├── mirrors.sh        # 镜像模式读写
│   └── options.sh        # 自动处理选项读写（options.conf）
├── webroot/
│   └── index.html        # MIUIX 风格 WebUI
├── build/
│   ├── pack.py           # 打包脚本（生成可刷入 zip）
│   └── META-INF/         # KernelSU 官方安装器
└── test/
    ├── sim.sh            # 本地仿真端到端测试（假 curl/ksud）
    ├── pack_test.py      # 生成 v1/v2 测试包
    └── ui-check.js       # WebUI 静态检查脚本
```

## 构建与测试

```sh
# 本地仿真测试（不依赖设备）
sh test/sim.sh

# 重新打包可刷入 zip
python3 build/pack.py
```

## 开源协议

[MIT License](LICENSE) © 2026 Analytical_CN
