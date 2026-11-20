<p align="right"><a href="README.en.md">English</a> | <b>中文</b></p>

# Celestia · scripts

Celestia 工程的构建脚本集。

## 内容

| 路径 | 说明 |
|------|------|
| `build.sh` | 分层编译入口（`-s/-t/-h/-f/-a/-k/-p/-c`、`--product-name`、`--copy-build-src` 等） |
| `release_src.sh` | 按 `project/<product>/config.mk` 导出最小源码。`project/` 里的 C 级预编译件保留；`application/cloud` 的闭源库默认不导出。扫到 `enc:v1:` 密文时失败 |

> rootfs 路径推导已内联进各层 Makefile（`application/` + `hardware/input/evdev/`），无独立 `.mk` 文件。

## 许可

以 **Apache License 2.0** 授权，详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。

> ⚠️ 脚本中**不得**包含真实 Wi-Fi 凭据、内部主机地址或任何密钥。请使用占位符或环境变量注入（如 `WIFI_STA_PSK`、`WIFI_STA_SSID`）。

## 贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)（采用 DCO，提交需 `-s` 签名）。
