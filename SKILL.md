---
name: desktop-pet-macos
description: "Use when the user wants a desktop pet / 桌宠 on macOS — an animated character (their own pet's likeness) living at the wallpaper layer, tracking the mouse, sleeping when idle."
---

# macOS 桌面宠物（照片级真实感桌宠）

从用户宠物的真实照片出发，生成一只住在桌面壁纸层的宠物：头跟着鼠标连贯转动，闲置入睡。全流程已在 2026-08 用真实项目验证（糕糕桌宠）。

核心原则：**照片拼图会有切片感——连贯感来自"图生视频→抽帧"，不是来自多张静态图**。

## 流水线总览

```
宠物照片(2-5张) → ①锁定正视基准头像 → ②图生视频5段动作(或②B实拍) → ③抽帧+抠图 → ④Swift壁纸层播放器
```

模板齐备：`templates/DesktopPet.swift`（播放器）、`templates/cutout.swift`（抠图）、`templates/gen_anim.py`（视频生成）。

## ① 基准头像（Gate 1：用户审核）

1. 收集用户宠物照片，用 vision 观察**神态特征**（眯眼程度、嘴形、颊型、标志性表情）——外观相似只是及格线，"像本尊"靠神态。
2. 用 image_generate（image_url=最有神态的一张，reference_image_urls=其余照片）生成 6 张**肩部以上 bust portrait**：正视/看左/看右/看上/看下/闭眼。要求：`Plain solid pure white background, no collar unless the pet wears one, photorealistic`。
3. 拼 2×3 审核板给用户过目。**完成标准：用户明确批准正视头像**（其余5张只作方向感确认，最终只有正视图进入下一步）。

## ② 图生视频（Gate 2：QC 板）

1. 把批准的正视图合成为 1024×1024 白底方图（主体占 ~80%，贴底居中）作为**唯一首帧**。
2. 用图生视频模型（Seedance 2.0 mini 实测可用；其他 i2v 模型同理）生成 5 段各 4 秒、1:1、固定机位：
   - turn_left / turn_right / look_up / look_down / fall_asleep
   - Prompt 骨架见 `templates/gen_anim.py` 的 `ACTIONS`+`COMMON`：动作描述 + "reaching a clear X pose by the end, then holds still" + "Fixed camera... background stays pure white... only the head and eyes move"。
   - 所有段共用同一首帧 → 段间天然衔接于同一中立姿态。
3. 每段抽首/中/末帧拼 QC 板，vision 检查：首帧=正视、末帧动作到位、背景纯白稳定、外观无漂移。**完成标准：5 段全过**；不合格的段单独重提交。

## ②B 替代路线：拍摄真实视频（无 i2v API 时）

没有图生视频模型 API 时，**直接拍宠物本尊**替代第②步，从第③步无缝接回原流程：

1. **拍摄**：手机固定机位（三脚架/靠墙架稳），宠物在白墙或纯色背景前，取肩部以上构图。逐段引导拍出 5 个动作素材：
   - turn_left / turn_right / look_up / look_down：用零食或逗猫棒把视线从**正视镜头**引到目标方向，再引回正视（一段素材里包含"去程"即可，回程由播放器倒放实现）。
   - fall_asleep：抓拍宠物从睁眼到眯眼打盹的自然过程（可等困倦时段拍摄）。
2. **挑段裁剪**：每个动作从素材里剪出 ~3-5 秒"起于正视中立姿态 → 到达目标姿态并停住"的片段。**关键要求：5 段的起始帧姿态尽量一致**（正视、头位居中）——这是段间衔接不跳变的前提，达不到时选最接近的帧作为各段首帧。
3. 从第③步接入原流程：ffmpeg 抽帧（同参数）→ `cutout.swift` 抠图 → 播放器不变。Vision 对真实照片的抠图质量优于 AI 生成图，杂色背景通常也能抠，但纯色背景边缘更干净。

优点：零模型零费用、100% 像本尊、跳过 Gate 1/Gate 2 两道审核。
限制与对策：
- 宠物不会精确"回到同一中立姿态"→ 靠挑帧对齐首帧；实在对不齐时，转头段之间的切换会有轻微跳变，可在播放器中把经 center 中转的停留延长 2-3 帧掩盖。
- 光线要一致：5 段尽量同一时段同一光源拍完，否则抽帧后亮度跳变明显。
- 素材帧率通常 30/60fps，抽帧间隔按 `not(mod(n\,N))` 调整 N，使每段落在 ~33 帧。

## ③ 抽帧 + 抠图

1. `ffmpeg -vf "select=not(mod(n\,3)),scale=640:640" -vsync vfr` 每段抽 ~33 帧。
2. 编译 `templates/cutout.swift`（macOS 14+ Vision `VNGenerateForegroundInstanceMaskRequest`，零依赖零费用）批量抠白底 → 透明 PNG，输出到 `frames/<action>/f%03d.png`。
3. **完成标准：帧数=5×抽帧数，零 FAIL**；抽查一张拼棋盘格验证边缘无白边。

## ④ Swift 壁纸层播放器

编译运行 `templates/DesktopPet.swift`（`swiftc -O` 单文件，无签名要求）。已内置：

- **壁纸层窗口**：`window.level = desktopWindow+1`、透明无影、`ignoresMouseEvents=true` 全程穿透、`canJoinAllSpaces`。
- **可中断播放引擎**（延迟的关键解法）：目标姿态一变，正在播的动画**从当前帧就地反转**，不等播完；任何方向切换经 center 中转，全程无跳变。完成姿态按实际结束端结算。
- 状态机：center ⇄ at(anim) ⇄ asleep；鼠标 idle 30s → fall_asleep 正放入睡，动一下 → 倒放醒来。
- 交互：⌘ 按住可拖动（松开自动保存位置到 UserDefaults）、菜单栏尺寸/复位/拖动模式/退出。
- 验证方法：`CGWindowListCopyWindowInfo` 查 layer 应为 `-2147483622`（desktop+1）、onscreen=true。

## 关键参数（实测手感）

| 参数 | 值 | 说明 |
|---|---|---|
| 追踪播放 fps | 34 | 33帧≈1s 完成转头；22fps 会显得迟钝 |
| 入睡/苏醒 fps | 14 | 慢节奏更像真猫 |
| 鼠标轮询 | 0.12s | 更快可到 0.05s |
| 视线死区 | 120pt | 距窗口中心此半径内视为"正视" |

## Pitfalls

- **拼图路线是死胡同**：6 张独立生成的静态图 crossfade 必有切片感，用户会退回。直接走图生视频。
- i2v 首帧模式与 reference_image 在 Ark API **互斥**，只传 first_frame。
- 后台 shell 不继承会话 env；API key 若在 Keychain：`security find-generic-password -s <service> -w`。
- 全屏 `screencapture` 可能无权限，验证窗口层级用 `CGWindowListCopyWindowInfo` 代替截图。
- 60fps 逐帧 PNG 内存可观：640×640 抽帧足够 420pt 显示；帧全量预载入内存（165帧约几百MB 峰值以下）。
- ⌘ 拖动的全局 flagsChanged 监听在无辅助功能权限时可能失效——菜单栏"拖动模式"开关是无权限兜底，两者都要有。
- 抠图用 Vision 而非付费 API：批量 165 帧零成本、全成功。
