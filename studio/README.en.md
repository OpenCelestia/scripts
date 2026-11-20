<p align="right"><b>English</b> | <a href="README.md">中文</a></p>

# Celestia Studio

Design notes live in `docs/design/nova/anypi_nova_pc_studio.md`. This directory is the PC tool (no runtime dependencies beyond Node ≥ 18). The device side is `application/services/studio/` and is built into the rootfs. Steps for creating or editing an app and pushing it are in `docs/skills/celestia-studio.md`.

## Where Studio sits in the tree

`server.mjs` walks two levels up from this directory (`scripts/studio` → `scripts` → workspace root). That root is the same tree `build.sh` uses under WSL. There is no separate `/workspace` root.

```text
<workspace>/
├── application/packages/tablet/   # tablet apps
├── application/services/          # studio and others
├── build.sh, project/ …
└── scripts/studio/                # this tool
```

On generate-and-push, step 1 attaches the full C/LVGL sources of the target app (for example `application/packages/tablet/calendar/`). The model must return `{"files":[…]}` to write back into the tree, not shell commands such as `find` or `ls`.

## Start

Windows:

```bat
scripts\studio\start-windows.cmd
```

Linux:

```bash
sh scripts/studio/start-linux.sh
```

macOS:

```bash
sh scripts/studio/start-mac.command
```

The script checks the environment first. If Node is older than 18, Windows has no WSL, or WSL cannot see the source tree, it prints the reason and exits. On Windows it starts from the current user directory so `wsl.exe` is not launched with a UNC working directory.

After the check it opens `http://localhost:8081`. Type the device IP at the top of the page and connect. The IP is not stored in the script.

Optional model flags. The API key is not printed:

```bat
start-windows.cmd -Llm cursor -Model gpt-5
start-windows.cmd -Llm deepseek -Model deepseek-chat -ApiKey <key>
start-windows.cmd -Llm custom -Model <model> -ApiKey <key> -BaseUrl https://example.com/v1
```

`-Llm` is one of `cursor`, `openai`, `anthropic`, `gemini`, `deepseek`, `qwen`, `glm`, `kimi`, `doubao`, `minimax`, `yi`, `baichuan`, `mistral`, `groq`, `openrouter`, `siliconflow`, `azure`, `custom`. Keys are stored separately per provider. Linux and macOS take the same flags. Values go to `llm.json` in this directory (gitignored). See `llm.example.json`. `device.json` is the page's saved device address and is also gitignored.

## UI

- Center: MJPEG mirror of the device framebuffer. Closing the sync view stops the stream; opening it starts the stream again.
- Right: metrics (CPU, memory, load, temperature, network, per-process top) and the log stream.
- Bottom: device commands, run status, generate and push.
- Top bar: device IP, screenshot, reboot, close sync view, model picker. Cursor still needs the operator's own API key. It does not reuse a login already present on the PC. OpenAI, Claude, Gemini, DeepSeek, Qwen, Zhipu, Kimi, Doubao, and the others each have their own key and a verify step. Custom is any other OpenAI-compatible endpoint.

Modes: modify an app, add an app, delete an app. Modify and add compile and push on their own. Status is shown under run status. There is no separate compile-only action. Delete applies only to apps that were added later (for example snake). Built-in apps such as camera, setting, and calculator are not removed from here.

## Compile and push

1. Build in the source tree: `./build.sh --product-name anypi_nova -a --build-module <MODULE>`.
2. Tablet apps other than `setting` are packed as a tar and replace `/mnt/install/apps/<id>` on the device. The old directory is backed up to `/mnt/install/.app_bak/<id>` and is not registered as another desktop app.
3. `setting` and `libstudio.so` live in the read-only user area. Rebuild `usr.sqsh4`, write the MTD partition named `APP` in `/proc/mtd` with `mtd_debug erase` / `mtd_debug write`, then reboot. Burn Tool is not used.

Providers other than Cursor that are marked `writes: true` in `llm-providers` (including a custom OpenAI-compatible endpoint) parse `{"files":[…]}` from the reply in step 1 and write those files into the tree. Use a model that can emit a long reply, and do not cut the read at 60 seconds. Cursor edits files through an agent subprocess.

## Protocol

One TCP port, 7777. Frame layout: `[4B type LE][4B len LE][payload]`. Types are in `studio_internal.h`. App push uses `FILE_PUT` and `EXEC`.

## Limits

- Serial logs use the PowerShell serial port on Windows. The serial button does nothing on Linux and macOS.
- Software scaling is heavy on ARM9. When the device is busy, drop the SUB stream to 5 fps or set scale to 4.
- LAN access needs TCP 8081 allowed. If the process is not elevated, the script prints the `netsh` command to run.
