<p align="right"><a href="README.en.md">English</a> | <b>中文</b></p>

# Celestia Studio

设计文档：`docs/design/nova/anypi_nova_pc_studio.md`。本目录是 PC 端实现（零依赖，Node ≥ 18）；设备端是 `application/services/studio/`（随固件编译进 rootfs）。新建和修改应用直到推送的步骤见 `docs/skills/celestia-studio.md`。

## 项目目录与 studio 的关系

`server.mjs` 通过相对路径把仓库根定位为 **本目录的上两级**（`scripts/studio` → `scripts` → 仓库根），与 WSL 里的 `build.sh` 源码树是同一棵树，**没有** `/workspace` 这种单独根：

```
<仓库根>/                          # 例如 …/celestia/develop 或 S:\develop
├── application/packages/tablet/   # 各 tablet 应用（calendar/、launcher/…）
├── application/services/          # studio 等
├── build.sh、project/ …
└── scripts/studio/             # 本工具（页面、server.mjs、llm.json）
```

生成与推送时，步骤 1 会把目标应用（如 `application/packages/tablet/calendar/`）的 **C/LVGL 源码全文** 附进请求；大模型应直接返回 `{"files":[…]}` 写回仓库，而不是输出 `find`/`ls` 等命令。

## 启动

Windows：

```bat
scripts\studio\start-windows.cmd
```

Linux：

```bash
sh scripts/studio/start-linux.sh
```

macOS：

```bash
sh scripts/studio/start-mac.command
```

脚本会先检查环境。Node 低于 18、Windows 上没有 WSL，或 WSL 里找不到源码树时，会打印怎么处理并退出，不会打开空白页。Windows 在当前用户目录下启动，避免 UNC 工作目录让 wsl.exe 失败。

通过后再打开 `http://localhost:8081`。设备 IP 在页面顶部填写并点「连接」，不写在脚本里。

可选的模型参数（不会在屏幕上打印 API Key）：

```bat
start-windows.cmd -Llm cursor -Model gpt-5
start-windows.cmd -Llm deepseek -Model deepseek-chat -ApiKey <key>
start-windows.cmd -Llm custom -Model <model> -ApiKey <key> -BaseUrl https://example.com/v1
```

`-Llm` 可以是 `cursor`、`openai`、`anthropic`、`gemini`、`deepseek`、`qwen`、`glm`、`kimi`、`doubao`、`minimax`、`yi`、`baichuan`、`mistral`、`groq`、`openrouter`、`siliconflow`、`azure`、`custom`。每个来源的密钥分开保存。Linux / macOS 用同样的参数。这些值写入本目录的 `llm.json`（已在 `.gitignore` 中，不提交）。示例见 `llm.example.json`。`device.json` 是页面保存的设备地址，同样不提交。

## 界面

- **中央大画面**：设备 framebuffer 的 MJPEG 镜像。关闭同步界面后设备停止推画面，再打开会恢复。
- **右侧**：指标（CPU/内存/负载/温度/网络/每进程 top）+ 日志流
- **底部**：设备命令、执行状态、生成与推送
- **顶栏**：设备 IP、截图、重启设备、关闭同步界面，以及大模型选择。Cursor 也要填写使用者自己的 API Key，不会沿用这台电脑上已经登录的账号。OpenAI、Claude、Gemini、DeepSeek、通义千问、智谱、Kimi、豆包等同样各自填写密钥并验证。自定义可填别的 OpenAI 格式接口。

生成与推送的模式：修改 APP、新增 APP、删除 APP。修改和新增都会自己编译并推送到设备，执行过程写在「执行状态」。单独的「编译」「编译并推送」没有别的入口。删除 APP 只处理后来加上的应用（例如贪吃蛇），系统自带的 camera、setting、calculator 等不从这里删。

## 编译并推送

1. 在源码树里编译：`./build.sh --product-name anypi_nova -a --build-module <MODULE>`。
2. 除 `setting` 外的 tablet 应用打成 tar，在设备上替换 `/mnt/install/apps/<id>`。旧目录备份到 `/mnt/install/.app_bak/<id>`，不会被桌面再登记成一个应用。
3. `setting` 和 `libstudio.so` 属于只读用户区。重打 `usr.sqsh4`，用设备上的 `mtd_debug erase` / `mtd_debug write` 写入 `/proc/mtd` 里名为 `APP` 的分区，然后重启。不使用 Burn Tool。

除 Cursor 外，凡在 `llm-providers` 里标了 `writes: true` 的来源（含 **自定义** OpenAI 格式接口）都会在步骤 1 解析回复中的 `{"files":[…]}` 并写进源码树；须用支持长输出的模型，且接口不要对读响应做 60s 硬切断。Cursor 走 agent 子进程改文件。

## 协议

单 TCP 7777，帧格式 `[4B type LE][4B len LE][payload]`，类型见 `studio_internal.h`。推送应用走 `FILE_PUT` + `EXEC`。

## 已知边界

- 串口日志依赖 Windows 上的 PowerShell 串口；Linux / macOS 的串口按钮不可用
- 画面软压在 ARM9 上偏重：设备忙时把 SUB 的 fps 降到 5 或 scale 调到 4
- 局域网访问需要放行 TCP 8081。非管理员运行时脚本会打印 `netsh` 命令
