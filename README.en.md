<p align="right"><b>English</b> | <a href="README.md">中文</a></p>

# Celestia · scripts

Build scripts for the Celestia workspace.

## Contents

| Path | Role |
|------|------|
| `build.sh` | Layered build entry (`-s/-t/-h/-f/-a/-k/-p/-c`, `--product-name`, `--copy-build-src`) |
| `release_src.sh` | Export a reduced source tree from `project/<product>/config.mk`. Tier C prebuilts under `project/` stay. Closed-source libraries under `application/cloud` are omitted unless `--with-cloud`. The script fails if `enc:v1:` ciphertext remains |

Rootfs path logic lives in the layer Makefiles (`application/` and `hardware/input/evdev/`). There is no separate `.mk` for that.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

Do not put real Wi-Fi credentials, internal hosts, or keys in these scripts. Use placeholders or environment variables such as `WIFI_STA_PSK` and `WIFI_STA_SSID`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Commits use the DCO (`git commit -s`).
