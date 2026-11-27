# 拍卖行扫描

适用于《魔兽世界：无限》。与拍卖师交谈，点拍卖窗口标题栏上红色关闭键左边的 **扫描拍卖行**。保持窗口打开，等聊天框提示扫描完成，再输入 `/reload` 或正常退出角色，游戏就会写入账号目录下的 `WTF/Account/<账号>/SavedVariables/AuctionScanForever.lua`。

也可以用 `/ahscan` 开始，`/ahscan stop` 停止，`/ahscan status` 查看进度、最近一次完整记录和扫描冷却。每次点击只发一次全量查询。本插件的两次请求至少间隔 15 分钟，服务器仍可能因其他拍卖插件的请求而限流。中途关闭窗口、停止扫描或等待超时，都会保留之前的完整记录。

按钮百分比表示本轮已检查的挂单比例。缺少物品资料时，插件会按不同物品 ID 分批请求加载，再回到同一批次的原挂单位置补读。其他插件在读取期间发起新的全量查询时，本次读取会停止，以免两份行情混在一起。

对已经保存的最近一次扫描，输入 `/ahscan links` 可以在任意地点补上基础物品名称和链接。该命令只查询游戏物品资料，不占拍卖行扫描冷却。输入 `/ahscan status` 可看进度，`/ahscan stop` 可中止，再次执行只补剩余的物品。完成后输入 `/reload` 或正常退出角色写入文件。

## 本地数据

`AuctionScanForeverDB.snapshots` 按游戏大区、阵营和拍卖地点保存行情，每组保留最近一份完整快照。区服名可用时沿用原来的存档位置。无限版隐藏区服名时，插件用公开的游戏模式编号分组。如果模式编号也不可用，则按角色全名分组。仍缺少市场或地点信息的扫描会单独存入 `unassigned/`，每组已知标签各保留最近一次结果。`latestKey` 指向最近完成的快照，`scannedAt` 记录收到拍卖数据时的 Unix 时间戳。

每份快照的 `items` 按游戏返回的原挂单链接内容区分装备词缀。原链接仍缺失时，使用数字物品 ID 单独存放，游戏返回的基础名称和链接分别保存在 `baseName` 和 `baseLink`。`unlinkedListings` 统计缺少原挂单链接的笔数，`baseLinkedListings` 统计其中已有基础链接的笔数。基础链接可查看物品模板，历史挂单的词缀、附魔等细节需要原挂单链接才能确认。

每种物品记录挂单数 `listings`、总件数 `quantity` 和最低一口单价 `minUnitBuyoutCopper`。只有竞价的物品没有一口单价。

`offers` 保存每种挂单条件和对应的笔数。键的四列依次为每笔件数、整笔起拍价、当前出价、一口价，价格均以铜币计。例如 `["20,0,0,40000"] = 3` 表示有三笔价格相同的挂单，每笔 20 件，整笔一口价 4 金，每件 20 银。

扫描使用暴雪为全拍卖行查询提供的 `C_AuctionHouse.ReplicateItems()` 和配套结果读取接口，持久化使用 `SavedVariables`。[无限版客户端接口定义](https://github.com/Gethe/wow-ui-source/blob/forever/Interface/AddOns/Blizzard_APIDocumentationGenerated/AuctionHouseDocumentation.lua) · [暴雪插件开发政策](https://eu.forums.blizzard.com/en/wow/t/wow-user-interface-add-on-development-policy/1642/1)
