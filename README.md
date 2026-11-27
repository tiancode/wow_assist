# wow_assist

《魔兽世界：无限》（WoW Forever）的五个游戏插件和一个本地查询服务。游戏插件使用 Lua，面向 `_forever_` 客户端的接口版本 `16001`。

## 游戏插件

| 项目 | 用途 | 游戏内入口 |
| --- | --- | --- |
| [奶妈小助手 · NaiMaAssist](NaiMaAssist/) | 萨满点击队友血条即可施放治疗。小队按职责排列，团本按小队分栏，另有按键练习。 | `/naima help` 查看命令，`/naima test` 在脱战时练习 |
| [图腾推荐 · TotemAdvisorForever](TotemAdvisorForever/) | 根据敌人技能和队友减益，在 Simple Totems Forever 的图腾栏上用白框标出一个有明确用途的图腾。 | 同时启用 `SimpleTotemsForever`，点击白框中的图腾 |
| [拍卖行扫描 · AuctionScanForever](AuctionScanForever/) | 手动扫描挂单，按物品链接保存数量、竞价和一口价。可为缺少原链接的历史记录补基础物品资料。 | 打开拍卖行后点击「扫描拍卖行」或输入 `/ahscan`。[命令与存档格式](AuctionScanForever/README.md) |
| [大脚世界频道 · BigFootWorldJoin](BigFootWorldJoin/) | 角色进入世界时自动尝试加入「大脚世界频道」，并在默认聊天窗口显示该频道。 | 启用插件后自动运行 |
| [魔兽查询助手 · WoWMCP](WoWMCP/) | 在游戏窗口显示二维码，向配套的本地服务提供角色、队伍、任务、背包等数据。 | `/wowmcp on` 开始共享，`/wowmcp off` 暂停 |

## 本地查询服务

`wow_mcp` 是与游戏插件 `WoWMCP` 配套的 Python 服务。它从游戏窗口解码二维码，让支持 MCP 的助手可以回答「队友身上有哪些减益」「背包里有什么」等问题，也提供游戏截图、战斗日志和公开资料查询。支持本机 stdio 和局域网 HTTP 接入。[服务源码](wow_mcp/) · [接入与配置说明](docs/wow-ai-coach.md)

## 安装与维护

手动安装时，将所需游戏插件的整个同名目录复制到 `_forever_/Interface/AddOns/`，然后在游戏的插件列表中启用。Python 查询服务在游戏外运行。

本机也可以在仓库根目录运行 `python3 tools/install.py --auctions-only` 单独更新拍卖行扫描。更新奶妈小助手、图腾推荐或魔兽查询助手时，分别使用 `--custom-only`、`--totems-only` 或 `--mcp-only`。脚本按 `CLIENT` 指定的游戏路径安装，复制前备份现有设置与目标插件，复制后校验文件。[安装脚本](tools/install.py)

| 目录 | 内容 |
| --- | --- |
| [tools/](tools/) | 安装脚本、图腾推荐数据生成脚本和本机游戏窗口调试工具 |
| [patches/](patches/) | Simple Totems Forever 1.4.0 的冷却显示修正，处理整排图标误转和冷却速度 |
| [tests/](tests/) | 治疗血条、图腾推荐、冷却显示、拍卖行扫描及安装工具的回归测试 |
| [wow_mcp/tests/](wow_mcp/tests/) | MCP 查询、二维码采集、游戏窗口读取和局域网接入测试 |

本地下载的第三方插件包放在 `downloads/`，解包待安装的插件放在 `staging/`，安装前的备份保存在 `backups/`。这些目录和本机安装记录 `install-manifest.json` 由 Git 忽略。
