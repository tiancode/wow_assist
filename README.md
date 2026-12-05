# wow_assist

《魔兽世界：无限》（WoW Forever）的四个游戏插件和一个本地查询服务。游戏插件使用 Lua，面向 `_forever_` 客户端的接口版本 `16001`。

## 游戏插件

| 项目 | 版本 | 用途 | 游戏内入口 |
| --- | --- | --- | --- |
| [奶妈小助手 · NaiMaAssist](NaiMaAssist/) | `1.5.1` | 萨满点击队友血条即可施放治疗；小队按职责排列、团本按小队分栏，支持脱战点击阵亡队友自动「先祖之魂」复活、Shift+右/中键低级法术控蓝、OT 仇恨与可驱散减益边框高亮及按键练习。 | `/naima help` 查看命令，`/naima rank` 调整低级法术控蓝，`/naima test` 在脱战时练习 |
| [拍卖行扫描 · AuctionScanForever](AuctionScanForever/) | `1.1.0` | 手动扫描挂单，按物品链接保存数量、竞价和一口价；支持鼠标提示显示最新一口价与近 7 天中位价，可为缺少原链接的历史记录补基础物品资料。 | 打开拍卖行后点击「扫描拍卖行」或输入 `/ahscan`，`/ahscan tooltip` 控制提示参考价显示。[命令与存档格式](AuctionScanForever/README.md) |
| [大脚世界频道 · BigFootWorldJoin](BigFootWorldJoin/) | `1.1.0` | 登录或重载界面时自动加入「大脚世界频道」，附带原生 16001 聊天快捷条（说/喊/队/团/会/综/交/世一键切换、`RandomRoll(1,100)` Roll 点与 52 个经典包子表情 + 8 个团队标记，零过滤、零挂钩 `SendChatMessage`）。 | 启用后自动运行，`/bfworld` 重连世界频道，`/bfworld status` 查看状态，`/bfworld bar` 显示/隐藏快捷条，`/bfworld reset` 重置位置 |
| [魔兽查询助手 · WoWMCP](WoWMCP/) | `2.4.0` | 在游戏窗口显示二维码，向配套的本地服务提供角色、队伍、任务、背包及大脚世界频道实时消息采集数据。 | `/wowmcp on` 开始共享，`/wowmcp off` 暂停 |

## 本地查询服务

`wow_mcp` 是与游戏插件 `WoWMCP` 配套的 Python 服务。它从游戏窗口解码二维码，让支持 MCP 的助手可以回答「队友身上有哪些减益」「背包里有什么」等问题；支持大脚世界频道实时采集、SQLite 自动去重存档、热门副本统计与世界频道报价检索，也提供游戏截图、战斗日志和公开资料查询。支持本机 stdio 和局域网 HTTP 接入。[服务源码](wow_mcp/) · [接入与配置说明](docs/wow-ai-coach.md)

## 安装与维护

手动安装时，将所需游戏插件的整个同名目录复制到 `_forever_/Interface/AddOns/`，然后在游戏的插件列表中启用。Python 查询服务在游戏外运行。

本机也可以在仓库根目录运行 `tools/install.py`，按 `CLIENT` 指定的游戏路径安装，复制前备份现有设置与目标插件，复制后做 SHA-256 校验：[安装脚本](tools/install.py)

- `python3 tools/install.py --all-custom`：一次性更新全部四个自研插件（`NaiMaAssist`、`WoWMCP`、`AuctionScanForever`、`BigFootWorldJoin`）
- `python3 tools/install.py --custom-only`：仅更新奶妈小助手（`NaiMaAssist`）
- `python3 tools/install.py --mcp-only`：仅更新魔兽查询助手（`WoWMCP`）
- `python3 tools/install.py --auctions-only`：仅更新拍卖行扫描（`AuctionScanForever`）
- `python3 tools/install.py --worldchat-only`：仅更新大脚世界频道（`BigFootWorldJoin`）

此外，拍卖行历史价格归档后可使用 `tools/auction_prices.py` 查询价格趋势或导出近 7 天最新/中位参考价，供 `AuctionScanForever` 鼠标提示读取。

| 目录 | 内容 |
| --- | --- |
| [tools/](tools/) | 安装脚本（`install.py`）、拍卖行价格趋势查询与导出（`auction_prices.py`）和本机游戏窗口调试工具 |
| [patches/](patches/) | Simple Totems Forever 的历史冷却补丁，仅作存档。安装使用官方原版，不应用补丁 |
| [tests/](tests/) | 治疗血条、冷却显示、拍卖行扫描及安装工具的回归测试 |
| [wow_mcp/tests/](wow_mcp/tests/) | MCP 查询、二维码采集、大脚世界频道存档检索、游戏窗口读取和局域网接入测试 |

本地下载的第三方插件包放在 `downloads/`，解包待安装的插件放在 `staging/`，安装前的备份保存在 `backups/`。这些目录和本机安装记录 `install-manifest.json` 由 Git 忽略。
