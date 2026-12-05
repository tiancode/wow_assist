# 拍卖行扫描

适用于《魔兽世界：无限》。与拍卖师交谈，点拍卖窗口标题栏上红色关闭键左边的 **扫描拍卖行**。保持窗口打开，等聊天框提示扫描完成，再输入 `/reload` 或正常退出角色，游戏就会写入账号目录下的 `WTF/Account/<账号>/SavedVariables/AuctionScanForever.lua`。

也可以用 `/ahscan` 开始，`/ahscan stop` 停止，`/ahscan status` 查看进度、最近一次完整记录和扫描冷却，`/ahscan tooltip [on|off]` 开关物品提示中的拍卖行参考价格（默认开启，持久化保存在 `AuctionScanForeverDB.tooltipEnabled`）。每次点击只发一次全量查询。本插件的两次请求至少间隔 15 分钟，服务器仍可能因其他拍卖插件的请求而限流。中途关闭窗口、停止扫描或等待超时，都会保留之前的完整记录。

按钮百分比表示本轮已检查的挂单比例。缺少物品资料时，插件会按不同物品 ID 分批请求加载，再回到同一批次的原挂单位置补读。其他插件在读取期间发起新的全量查询时，本次读取会停止，以免两份行情混在一起。

对已经保存的最近一次扫描，输入 `/ahscan links` 可以在任意地点补上基础物品名称和链接。该命令只查询游戏物品资料，不占拍卖行扫描冷却。输入 `/ahscan status` 可看进度，`/ahscan stop` 可中止，再次执行只补剩余的物品。完成后输入 `/reload` 或正常退出角色写入文件。

## 物品提示参考价与本地行情工具

悬停查看背包、装备、聊天链接等物品提示时，插件会按以下优先级显示参考价格：

1. **游戏内最近扫描**：按当前大区/区服或模式/阵营匹配 `AuctionScanForeverDB.snapshots` 中最近一份快照（非中立地区优先主城拍卖行，位置不可用时回退 `latestKey`），优先匹配归一化物品变体并合并普通物品未链挂单，显示 `拍卖行最新一口: <单价> (挂单 N / 件数 M)`。
2. **本地历史导出数据**：读取 `PriceData.lua`（`addon.PriceHistory[itemID]`），显示 `近7天参考价: 最新 <latestMin> / 中位 <medianMin>`。
3. **整组总价**：悬停堆叠数量大于 1 的物品时，额外显示 `整组 xN: <总价>`。

本地配套工具（在项目根目录执行）：

- 导入扫描记录并导出提示价格表：`python3 tools/import_auctions.py --export-prices`
- 单独导出近 7 天价格表到 `AuctionScanForever/PriceData.lua`：`python3 tools/auction_prices.py export --days 7`
- 按中文名关键字或物品 ID 查询本地历史价格走势：`python3 tools/auction_prices.py query <关键字或物品ID> --days 30 --limit 10`

## 本地数据

`AuctionScanForeverDB.snapshots` 按游戏大区、阵营和拍卖地点保存行情，每组保留最近一份完整快照。区服名可用时沿用原来的存档位置。无限版隐藏区服名时，插件用公开的游戏模式编号分组。如果模式编号也不可用，则按角色全名分组。仍缺少市场或地点信息的扫描会单独存入 `unassigned/`，每组已知标签各保留最近一次结果。`latestKey` 指向最近完成的快照，`scannedAt` 记录收到拍卖数据时的 Unix 时间戳。

每份快照的 `items` 按游戏返回的原挂单链接内容区分装备词缀。原链接仍缺失时，使用数字物品 ID 单独存放，游戏返回的基础名称和链接分别保存在 `baseName` 和 `baseLink`。`unlinkedListings` 统计缺少原挂单链接的笔数，`baseLinkedListings` 统计其中已有基础链接的笔数。基础链接可查看物品模板，历史挂单的词缀、附魔等细节需要原挂单链接才能确认。

每种物品记录挂单数 `listings`、总件数 `quantity` 和最低一口单价 `minUnitBuyoutCopper`。只有竞价的物品没有一口单价。

`offers` 保存每种挂单条件和对应的笔数。键的四列依次为每笔件数、整笔起拍价、当前出价、一口价，价格均以铜币计。例如 `["20,0,0,40000"] = 3` 表示有三笔价格相同的挂单，每笔 20 件，整笔一口价 4 金，每件 20 银。

扫描使用暴雪为全拍卖行查询提供的 `C_AuctionHouse.ReplicateItems()` 和配套结果读取接口，持久化使用 `SavedVariables`。[无限版客户端接口定义](https://github.com/Gethe/wow-ui-source/blob/forever/Interface/AddOns/Blizzard_APIDocumentationGenerated/AuctionHouseDocumentation.lua) · [暴雪插件开发政策](https://eu.forums.blizzard.com/en/wow/t/wow-user-interface-add-on-development-policy/1642/1)
