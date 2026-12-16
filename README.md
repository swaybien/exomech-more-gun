![ExoMech More Guns 演示](assets/demo.png)

# ExoMech More Guns

面向 Teardown 创意工坊模组 [ExoMech](https://steamcommunity.com/sharedfiles/filedetails/?id=3012322292)（作者 Laz，工坊 ID `3012322292`）的独立附加模组。
通过 ExoMech 的手持工具机制，为机甲追加 6 种拥有原创外观与独立脚本的武器和推进器，并提供 9 种语言的模组名称与简介本地化。

## 内容一览

| 工具 | 生成菜单名称 | 行为与参数 |
| --- | --- | --- |
| 粒子枪 | Particle Gun | 原创针形枪管模型；无限弹药，射速 5 发/秒，弹速 80 m/s，射程 120 m，伤害强度 0.30，后坐冲量 3000，散射半角 1°，命中点燃表面 |
| 激光枪 | Laser Gun | 瞬时光束，射程 120 m，持续切割并推动命中物体，软/中/硬材质烧蚀半径分别为 0.16 / 0.12 / 0.07 m，偶发点火 |
| 手持推进器 | Hand Thruster | 沿枪口指向持续推动整台机甲，推力 160000 N；起飞前先跳跃更容易稳定升空 |
| 抬升推进器 | Lift Thruster | 前置推进舱，喷口朝下提供垂直升力；起飞前先跳跃更容易稳定升空 |
| 火箭发射器 | Rocket Launcher | 原创超大左轮模型，半自动单发，最小发射间隔 2 s，弹药 5 发；火箭速度 220 m/s，射程 200 m，爆炸范围 4.0，机甲后坐冲量 50000，打空播放空仓声 |
| 粒子炮 | Particle Cannon | 大型实验室风格原创模型，射速 1.5 发/秒，弹速 100 m/s，射程 150 m，伤害强度 0.90，后坐冲量 9000，命中产生范围 1.5 的爆炸并点火 |

所有武器与推进器都是 ExoMech 机甲可抓取的工具：左手工具使用鼠标左键，右手工具使用鼠标右键；同时按住左右键会锁定为持续触发；按住 `Ctrl` 或 `Shift` 可抑制开火或推进。火箭发射器与粒子炮等参数都集中在各自脚本顶部的 `CFG` 表中，便于按手感调整。

## 安装与使用

1. 确保 Teardown 已安装并启用前置模组 ExoMech。
2. 将 `ExoMech More Guns/` 整个文件夹放入 Teardown 的模组目录（例如 `Teardown/mods/`）或在创意工坊订阅本模组，并在模组管理器中启用。
3. 在沙盒模式的生成菜单中，从 `[Tool]` 分类生成对应工具，再让机甲抓取使用。

模组不会改动 ExoMech 本体文件，也不会影响原版机甲、武器与存档。所有武器与推进器体素模型均为原创，模组不包含或再分发 ExoMech 的模型与脚本资源；感谢 Laz 制作的 ExoMech 基础模组。修改体素模型后需要完全退出并重启 Teardown，以清除游戏内的体素缓存。

## 项目结构

```text
ExoMech More Guns/
├── info.txt                 # 模组信息（9 语言名称与描述）
├── spawn.txt                # 生成菜单条目（英文名称）
├── prefab/                  # 6 个生成预制体（武器与推进器）
├── script/                  # 5 个服务端/客户端脚本（两个推进器共用 ThrusterGun.lua）
└── vox/                     # 6 个原创单模型体素文件（不含 ExoMech 资源）
```

- `ParticleGun.lua`：粒子枪的弹道模拟、命中点火与旧枪回收。
- `LaserGun.lua`：激光枪的持续光束切割、推力与客户端光束绘制。
- `ParticleCannon.lua`：粒子炮的重型粒子弹、命中爆炸与放大特效。
- `RocketGun.lua`：火箭发射器的半自动五发弹仓、高速火箭、范围爆炸与整机后坐力。
- `ThrusterGun.lua`：手持推进器与抬升推进器共用，通过脚本参数切换 `mode=forward` 或 `mode=lift`；负责推力、尾焰、音效与状态回收。

各武器脚本都包含 ExoMech 旧枪回收逻辑：机甲持枪退出再进入后，若枪械放下会出现旧句柄残留，脚本会在原位置生成新枪体并把旧枪体移出场景，避免枪械无法再次拾取。

## 多国语言

模组名称与简介在 `info.txt` 中按 Teardown 官方模组机制支持 9 种语言：

`English`、`Русский`、`Deutsch`、`Español`、`Italiano`、`Français`、`日本語`、`Polski`、`简体中文`

字段使用 `en_`、`ru_`、`de_`、`es_`、`it_`、`fr_`、`jp_`、`pl_`、`sc_` 前缀的 `*_name` 与 `*_description`。

生成菜单条目与 prefab 物体描述目前使用英文硬编码文本。本模组不再携带 `data/texts/` 目录：Teardown 会把含顶层 `data/` 的非可游玩模组标记为覆盖型模组，导致它在模组管理器中默认需要手动启用；去掉该目录后，模组可以作为普通本地附加模组自动加载。

## 开发与校验

本仓库自带 `.githooks/` 提交钩子，启用方式：

```shellscript
git config core.hooksPath .githooks
```

`pre-commit` 会对暂存文件执行 `autocorrect --lint`，并检查全部 Lua 脚本语法、全部 prefab XML 结构以及 `scripts/check-grammar.mjs` 自测；`commit-msg` 会检查提交信息语法与中英文排版。提交信息采用 `【类型，范围】摘要` 格式。

常用校验命令：

```shellscript
# Lua 语法检查
for f in "ExoMech More Guns/script/"*.lua; do luac -p "$f"; done

# XML 结构检查
python3 -c "import glob, xml.etree.ElementTree as ET; [ET.parse(p) for p in glob.glob('ExoMech More Guns/prefab/*.xml')]"

# 排版检查
autocorrect --lint "ExoMech More Guns/"*.txt "ExoMech More Guns/prefab/"*.xml README.md
```

实体握持、后坐力、爆炸范围、旧枪回收和多人表现仍建议在实际游戏中验证；修改 `vox/` 或 `prefab/` 偏移后请同时检查枪口位置与握持点是否仍对齐。
