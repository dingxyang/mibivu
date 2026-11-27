# Mibivu 设计记录

## 命名

2026-11-27 面向中文用户及国际 macOS 软件场景做初筛。查询包括精确拼写、分词与相近写法、通用网页、GitHub 与 Apple App Store 的公开索引。

| 候选 | 读音和构成 | 初筛 |
| --- | --- | --- |
| **Mibivu** | 读作 mee-bee-vyoo。由二进制内存单位 MiB 和 view 造词，指向查看内存的能力。 | 所列公开索引范围未发现明显同领域冲突。App Store 有使用 Mibi 词干的 [MIBI Mobile](https://apps.apple.com/au/app/mibi-mobile/id6754459810)。选作工作名。 |
| Rivmio | 读作 riv-mee-oh。原创音感组合，取时间序列流动的联想。 | 所列公开索引范围未发现明显同领域冲突。 [GitHub 检索](https://github.com/search?q=Rivmio&type=repositories) |
| Pidlume | 读作 pid-loom。由进程标识 PID 与光的音感联想组成。 | 所列公开索引范围未发现明显同领域冲突，名称也适用于其他进程工具。 [GitHub 检索](https://github.com/search?q=Pidlume&type=repositories) |

[Mibivu GitHub 查询入口](https://github.com/search?q=Mibivu&type=repositories) · [App Store 查询入口](https://apps.apple.com/us/search?term=mibivu)。Web 工具未能读取上述站内搜索结果，筛选以公开网页索引为限。[WIPO](https://branddb.wipo.int/)、[USPTO](https://tmsearch.uspto.gov/) 和 [TIPO](https://cloud.tipo.gov.tw/S282/S282WV1/?lang=en) 结果未核验。域名、账号、图形商标与商用清权均未核验。

## 图标

杏色、深紫和珊瑚色的原创 Q 版穿山甲，薄荷色放大镜对应进程观察。内置 ImageGen 自文字生成，未使用第三方图作生成素材。原图为 [AppIcon.png](AppIcon.png)。构建脚本保留 alpha，生成多尺寸 ICNS，并通过 `CFBundleIconFile` 接入 macOS 应用包。侧栏使用同一原稿生成的透明 PNG。

生成前查到蓝色蜷曲穿山甲股票图和 [Laali](https://personifold.com/mascots/laali)，据此使用暖色直立轮廓与独立面部标记。生成后以文字和图搜比对，检出 [Pangoline](https://pangoline.net/)、[GLACIS Pango](https://www.glacis.io/guide-colorado-ai-act) 和 [TronRelic](https://tronrelic.com/) 的穿山甲角色，图像分别包含黄手机、灯泡或探险帽，与本案的珊瑚色额鳞、坐姿和薄荷色镜片组合不同。它们只用于查重，未引用其素材或授权。此检查覆盖公开图搜，图形商标与反向搜图待核验。

源 PNG 为 1254×1254 RGBA，alpha 范围 0–255。以 alpha ≥ 32 测得主体边界 847×988。检查了浅色与深色背景下的 16、32、64、128 像素预览。

### 完整生成提示词

> Use case: logo-brand. Asset type: original 1024×1024 macOS Dock icon with genuinely transparent background. Create one original anime chibi pangolin mascot, seated upright in a three-quarter view, holding a small mint-green circular inspection lens low beside its cheek with two paws. Large round face, short tapered snout, tiny dark nose, alert dark eyes with single white highlights, and an understated confident smile. The head and body are warm apricot, the silhouette has a single coral leaf-shaped forehead scale, three broad aubergine back scales and a short tapered tail pointing diagonally down to the left. Crisp deep-plum ink contours, simple limited-color cel shading, distinguishable eye and outline at 32 pixels. The compact silhouette including the lens occupies about 76% of the canvas, centered with even transparent margins. Lens is a single pale mint colored disc with a dark rim and a single small highlight, no writing or graph. Actual alpha outside the silhouette. No rounded-square tile, scenery, shadows outside the character, checkerboard, lettering, logos, cropping, textured noise, gradient halo, or existing character references.
