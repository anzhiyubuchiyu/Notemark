# aoci（AOCI Code 认知引擎）

随桌面应用发布的官方认知引擎，Windows 构建把它安装到与 `notemark_desktop.exe`
同级的 `notemark_aoci/aoci.exe`；开发态直接按 `third_party/aoci/aoci.exe` 使用。

| 项 | 值 |
| --- | --- |
| 上游 | <https://github.com/aoci-spec/aoci-code> |
| 版本 | `v0.2.0-rc14`（commit `6160d1b1949f0eafc46c48ca88d2a90fcf05d253`） |
| 发行资产 | `aoci_0.2.0-rc14_windows_amd64.zip`，SHA-256 `f761157f97be8160695aa32d44174db8bb1ac8fa7765153366dcfbf4ee5e9694` |
| 文件 | `aoci.exe`、上游 `LICENSE`、`NOTICE`、`PATENTS` 与 `TRADEMARKS` |

更新时用同一发行版清单里的 SHA-256 校验整包，解压后只替换 `aoci.exe` 与四份许可文件；
`aoci.exe --version` 输出 `aoci version 0.2.0-rc14 ...` 才算可用的引擎。

桌面的记忆图谱与「AOCI 项目操作」都走这个程序：路径缺失时构建给出告警而不中断，
应用里退回「选择已安装的官方程序」的手动绑定。