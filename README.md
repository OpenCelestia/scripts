# Celestia · scripts

Celestia 工程的构建脚本集。

## 内容

| 路径 | 说明 |
|------|------|
| `build.sh` | 分层编译入口（`-s/-t/-h/-f/-a/-k/-p/-c`、`--product-name`、`--copy-build-src` 等） |
| `release_src.sh` | 按 `project/<product>/config.mk` 导出最小源码到 `out/<product>/release-src/`：仅当前 `project/<product>`（含 `system/<SoC>/<SDK>/` overlay）、按开关的 `application` 包（含 `packages/vega` 等）、不含其它产品与预编译 `.ko`；`build.sh --copy-build-src` 调用 |

> rootfs 路径推导已内联进各层 Makefile（`application/` + `hardware/input/evdev/`），无独立 `.mk` 文件。

## 许可

以 **Apache License 2.0** 授权，详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。

> ⚠️ 脚本中**不得**包含真实 Wi-Fi 凭据、内部主机地址或任何密钥。请使用占位符或环境变量注入（如 `WIFI_STA_PSK`、`WIFI_STA_SSID`）。

## 贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)（采用 DCO，提交需 `-s` 签名）。
