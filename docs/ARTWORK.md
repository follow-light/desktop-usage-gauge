# 皮肤插画与制作说明

十款静态插画通过内置 `image_gen` 生成。SwiftUI 和 WinForms 在留白区域绘制实时数字、进度与按钮，贴边球复用对应的插画。静夜光环由代码绘制。生成素材时没有使用服务商配置、账单、账号或会话数据。

| 皮肤 | 插画资源 | 取景与读数位置 |
| --- | --- | --- |
| 星轨夜航 | [orbit.jpg](../Sources/ReclaudeGauge/Artwork/orbit.jpg) | 人物集中在右上，左侧显示主读数，底部暗区叠加分段进度和周用量 |
| 海风车站 | [coast.jpg](../Sources/ReclaudeGauge/Artwork/coast.jpg) | 上半幅保留猫、海面与电车，下半幅使用浅底车票显示数值 |
| 丹鹤听松 | [crane.jpg](../Sources/ReclaudeGauge/Artwork/crane.jpg) | 右上朱日与鹤，纸面留白承载衬线大字和细线刻度 |
| 白色机甲 | [mecha.jpg](../Sources/ReclaudeGauge/Artwork/mecha.jpg) | 左侧机甲，右侧驾驶舱表盘，可看计划偏差、周份额和最近用量 |
| EVA 紫绿 | [eva.jpg](../Sources/ReclaudeGauge/Artwork/eva.jpg) | 橙色七段时钟显示重置时刻，紫绿斜格表示主窗口用量 |
| 漆黑武士 | [bujin.jpg](../Sources/ReclaudeGauge/Artwork/bujin.jpg) | 太狸武神之刃，左右对照两个窗口，刀身显示主窗口进度 |
| 火麟飞 赤金 | [huolin.jpg](../Sources/ReclaudeGauge/Artwork/huolin.jpg) | 幻麟武装，赤金双翼从中央向两侧填充 |
| 樱花粉 | [sakura.jpg](../Sources/ReclaudeGauge/Artwork/sakura.jpg) | 春日车窗边的人物，左侧大字和站点式进度线 |
| 雷电将军 | [lavender.jpg](../Sources/ReclaudeGauge/Artwork/lavender.jpg) | 右侧电光弧线显示用量，闪电标出当前位置 |
| 薄荷青 | [mint.jpg](../Sources/ReclaudeGauge/Artwork/mint.jpg) | 掌机屏幕显示像素数字、电量格和两个窗口的重置时间 |

项目内保存 528 × 528 像素的 JPEG，覆盖 176 pt 仪表的 3 倍尺寸。十张合计约 991 KiB，按需加载并缓存。macOS 应用从资源目录读取，Windows 脚本优先在脚本旁的 `Artwork` 目录查找，也可直接使用源码内的同一份文件。应用运行时无需生图服务。

[第一排四款](snapshots/collection.jpg) · [七款重绘和贴边球](snapshots/themes.jpg) · [樱花粉与雷电将军](snapshots/portraits.jpg) · [查看图库](snapshots/gallery.jpg)

## 七款边框

框线与插画分别保存。四款装甲使用切角外轮廓，另外三款使用圆角。每张透明 PNG 都是 528 × 528 像素，七张合计约 233 KiB。在项目根目录执行 `swift scripts/render-frames.swift` 即可用 [绘制脚本](../scripts/render-frames.swift) 重新生成。应用按需加载并缓存贴图，刷新读数时无需重建装饰路径。

| 皮肤 | 边框设计 |
| --- | --- |
| [白色机甲](../Sources/ReclaudeGauge/Artwork/mecha-frame.png) | 银白装甲板、蓝红侧甲与螺钉 |
| [EVA 紫绿](../Sources/ReclaudeGauge/Artwork/eva-frame.png) | 紫色切角、荧光绿侧甲与橙色警示纹 |
| [漆黑武士](../Sources/ReclaudeGauge/Artwork/bujin-frame.png) | 黑银细边、绿色护角与底部 V 形线 |
| [火麟飞 赤金](../Sources/ReclaudeGauge/Artwork/huolin-frame.png) | 赤金护角与下方冰蓝菱形核心 |
| [樱花粉](../Sources/ReclaudeGauge/Artwork/sakura-frame.png) | 浅粉描边与对角樱花 |
| [雷电将军](../Sources/ReclaudeGauge/Artwork/lavender-frame.png) | 紫色细框、金线与菱形高光 |
| [薄荷青](../Sources/ReclaudeGauge/Artwork/mint-frame.png) | 薄荷色立体机身与侧键 |

## 造型参考

- 漆黑武士采用《假面骑士极狐》太狸武神之刃的黑色复眼形态，参照[东映官方图鉴](https://www.kamen-rider-official.com/zukan/forms/1212)中的头盔和胸甲。
- 火麟飞采用《超兽武装》的幻麟武装，参考[赤金头盔与蓝色面罩](https://k.sina.cn/article_7063752551_p1a5084f6700100l5r9.html?from=news&subch=cnfootball)。
- 雷电将军参照[《原神》角色介绍图](https://www.hoyolab.com/article/587499)。以此前左侧人物、右侧留白的构图为基础重新绘制，保留紫发、花饰、泪痣、衣领与肩甲。
- EVA 紫绿使用初号机的紫绿配色和侧面轮廓。参考图片没有打入安装包。

## 最终生成提示词

以下保留插画生成时的原文，方便以后制作系列皮肤。

### 星轨夜航

```text
Use case: stylized-concept. A finished, original, exquisitely art-directed SQUARE Japanese science-fiction anime key visual for a tiny desktop widget. Full bleed illustration only. NO typography, numbers, graphic overlays, badges, wordmarks, borders or UI. Dark atmospheric indigo orbital night. The subject is a striking original adult woman courier in her late twenties with a windswept short silver-white bob, a few loose hair strands, expressive vivid glacial cyan eyes, a single oversized tangerine-orange communications headphone with fine avionics details, and a chunky high-collared midnight blue flight jacket with ivory panels and orange piping. Calm, self-assured, three-quarter view turning towards the left. Beautiful soulful face framed by hard graphic shapes. Refined crisp ink lines, cel shaded, radiant icy blue rim light, nuanced hand-painted shadows and cinematic color design, strong clean silhouette. Composition is deliberately VERY off center: the entire face is in the top RIGHT quadrant, her eyes at 76% of the picture width, 30% down from top, face large enough to read at tiny size. Crop her shoulder and hair at the right edge. Left HALF of the square is quiet, very dark midnight-navy negative space with only rare faint stars and the whisper of a curved planet rim low down, NO bright light there. Bottom third fades into shadowy jacket and deep navy. A few sparks of warm orange on right. Uncluttered and striking at 150px scale. No text anywhere, no franchise imagery, no logos, no extra people. Square 1:1.
```

### 海风车站

```text
Use case: illustration-story. A square full-bleed original hand-painted summery Japanese anime film landscape. The main character is an endearing silhouetted black cat with a small bright orange-red scarf and a single brass bell, perched on a weathered blue wooden station rail, gazing left out at the sea, with a gently curling tail. The cat is seen in three-quarter profile with one beautiful bright amber eye, ears perked, highlighted by warm sunlight. Cat big and clearly readable, on the FAR RIGHT, head at x=77%, y=32%, visible down to mid-height of picture. In the middle distance on the LEFT a little cream and vermilion vintage single-car electric tram follows tracks curving beside the teal ocean, a beautiful blue headland and puffy luminous white cumulus near horizon. Cinematic coastal perspective, bright warm midday sun, a few slender grasses, nostalgic painterly gouache textures, carefully placed cel-shaded shapes with sparkling highlights, rich turquoise and lapis blue, fresh and crisp miniature poster. The UPPER LEFT is clear, uninterrupted blue sky with negative space. The story including the tram, ocean and cat all fits in the TOP 60 percent of the square, leave the bottom 40 percent for quiet shadowy blue-green rail-side foliage and shadows. No signs or markings, absolutely no words, numbers, text or UI, no borders, no human figures, no logo, no existing characters. Square 1:1.
```

### 丹鹤听松

```text
Use case: illustration-story. Create a square, full-bleed, exquisitely composed modern Chinese ink painting for a miniature collectible print. NO text, no symbols, no seals, no frame, no UI. A single elegant flying red-crowned crane, white body, black wingtips painted with expressive rich blue-black brush strokes, long slender extended neck and beak pointing to the left, trailing legs, in front of ONE perfect solid vermilion sun disc. Restrained antique gold details along the feathers. Place the whole crane and the sun in the UPPER RIGHT quadrant. Sun centered at 75% across and 27% down, diameter roughly 38% of the square. Crane's raised wing breaking above the disc near top, a bold strong graphic silhouette. Left HALF and lower left are almost completely BLANK pale warm ivory rice paper with delicate natural grain. At the bottom edge, misty layers of pale desaturated blue-green watercolor mountain peaks with a few dark pine branches on the far right, gently dissolving into untouched paper. The mountains should be subtle, quiet and very low down near bottom, keep the sky spacious. Artful balance of negative space and vibrant cinnabar. Sophisticated, minimalist, graceful, iconic at 150px thumbnail size. No lettering, no calligraphy, no other birds, no stamps, no manmade objects, no borders. 1:1 aspect ratio.
```

### 白色机甲

```text
A finished square, full bleed, extremely polished 2D anime mecha illustration. One original WHITE INDUSTRIAL COMBAT ROBOT, close-up action portrait, cropped on the LEFT EDGE and facing the right in three-quarter view. Design for a tiny 176px desktop instrument. Composition requirement is essential: robot's entire head lives inside the LEFT 45 percent of the square, with its center at x=22%, y=30%; bright cyan-glass eyes in a dark navy visor, two short swept white antenna fins, blue cheek vents, brilliant porcelain-white armor, small red chin plate, intricate machined black joints, yellow collar accents. Its white navy blue shoulder and chest occupy the lower LEFT corner, cropped by the left edge. Keep the head very legible and striking. Hard-edged cel shading, tiny silver edge highlights, sharp fine graphite linework, warm light on top, icy blue rim light, carefully picked graphic shapes like a premium Japanese mechanical anime poster. A few tiny distant sparks. The ENTIRE RIGHT 55 percent is very dark smooth navy-blue empty sky with a faint atmospheric fade, no details or bright spots. Lower third darkens to midnight blue with your drawing mainly at the far left side. The top right must stay empty dark blue. No writing, logos, marks, cockpit indicators, charts, text, UI, numbers, framing, people, weapons or borders. Square 1:1, intentional off-center composition, original design.
```

### EVA 紫绿

```text
Full bleed 1:1 square high-end hand inked 1990s Japanese sci-fi mecha anime key art, collectible cel painting on a near-black void. EXTREMELY ASYMMETRIC composition for a tiny desktop widget. The angular head and shoulder of a single elongated PURPLE AND ACID LIME biomechanical armored giant on the RIGHT EDGE looking dramatically down and LEFT, radiating tension. A long narrow unicorn-like purple forehead horn rises at an angle to the top edge, severe slanted glowing white eye in a fierce near-black face, segmented orange jaw hinge and small pointed fangs, oversized upright purple shoulder pylon with screaming green stripes behind the head. Very recognizable bold purple planes, black shadows, luminous lime trim, dramatic sickly green rim light, small streaks and sparks. Huge menacing cropped closeup, face center around x=77%, y=32% of the frame; crop it at the right edge. Hard-edged cel shading, beautiful animated ink lines, deep violet midtones. The robot is confined to the right half of the canvas! All the LEFT HALF of the picture is extremely dark empty black purple space and the bottom third falls into shadow, reserved for future text by a designer. Keep that left half completely quiet. No text, lettering, logos, emblems, numbers, UI overlays, bars, charts, other people, borders. No red or pink glow. This is an illustration only.
```

### 漆黑武士

```text
Make a completely new, polished hand-inked anime illustration of KAMEN RIDER TYCOON BUJIN SWORD (仮面ライダータイクーン ブジンソード / 假面骑士太狸 漆黑将军) using the attached two photographs solely as the exact character costume design references. New composition, new camera, painterly cel shading, NOT a photo, NOT the street. Black-eye version (the early form from Geats): eyes are dark smoked black compound lenses with cold silver glints instead of red. Preserve extremely accurately his helmet's geometric tanuki ears, two short angular black ears with ribbed black inner details, the distinctive two parallel vivid fluorescent lime green stripes on the black center crown that converge at the little nose, lime brow lines, the deep V-shaped dark compound-eye visor, asymmetrical angular silver gunmetal side cheek plates, slim silver jaw and lime chin inlays, silver trim on layered black shoulders and broad V lime chest markings with silver rivets, heavy black cloak. Absolutely NO long horns, samurai crescent, traditional samurai kabuto or organic features. Stunning, dramatic graphic close-up facing front, looking down a little, intimidating and stoic. Black stylized rain slashing behind him and a smoky silver backlight halo, luminous acid lime accents on black lacquer armor, finely detailed metallic rim lighting. Moody Japanese tokusatsu poster art, dynamic sharp ends to ink strokes. COMPOSITION: Square 1:1, full bleed. Only a tight upper-bust portrait at TOP CENTER showing helmet and shoulder pauldrons. Helmet is large and legible, occupies about 43% of image width, top of the ears at 3% down, mask's eyes at y=26%, bottom of jaw at 43% down, lower chest fades into shadow at 60% down. Keep the lower 40% VERY DARK plain near-black negative space, only sparse faint rain at the far edges, reserved for text to be added later. No hands, no belt, no visible weapon, no other figures, absolutely no words, typography, numbers, badges, logos, UI, visor overlays or border. No red, no cyan, NO glowing green eyeballs.
```

### 火麟飞 赤金

```text
New square anime illustration of 火麟飞 Huo Linfei wearing his 幻麟武装 in 超兽武装 (Ultra Beast Force). IMAGE 1 IS THE DEFINITIVE COSTUME REFERENCE. Match exactly image 1's specific character, especially the recognizable shape and palette of the helmet, the lower face with VISIBLE HUMAN MOUTH, nose and youthful determined human chin, and all armor details. Accurately depict the two blunt rectangular angular golden qilin horns pointing upward and the black horizontally ridged center forehead vent, the glossy red helmet, swept red ear fins, one continuous ice blue wraparound VISOR over the eyes, red neck, black gloves, angular vermilion red and WHITE SILVER shoulder plates, the round blue glowing circular energy core in his chest. NO pointy flame crests, NO covered mouth, NO diamond chest gem. Use image 2 ONLY as a composition and lighting guide: match its dynamic reaching-forward pose, same upper half framing, typography-free, absolutely fierce luminous swirling golden flames against maroon and warm rim lighting. Replace the entire warrior in image 2, do not copy image 2's costume. Refined hand-drawn anime key art with powerful foreshortening and clean cel-shading, perfectly recognizable at tiny thumbnail size. A big confident heroic action shot. The top of the helmet at the top edge, eyes at y=23%, chest core at y=44%, head center around x=56%, the figure is confined to the UPPER 60% of the image. Darken the upper left corner. The bottom 40 percent should remain very dark deep maroon, quiet, with a few sparks and faint flame streaks only at the extreme outer corners. Absolutely no text, no graphics, no UI, no borders, no logos, no lettering or numerals. 1:1 aspect ratio.
```

### 樱花粉

```text
A full-bleed square Japanese anime film key visual commissioned for the cover of a contemporary spring city-pop album. Exceptional hand-drawn 2D animation-cel craftsmanship, stylish editorial framing. Close-up of ONE original Japanese woman in her mid twenties in a cherry-pink commuter train, daydreaming by the open window as cherry blossoms streak past outdoors. She is ON THE RIGHT EDGE in left-facing three-quarter profile, her near eye open, bright, gentle and vividly drawn, looking dreamily to the left with a subtle smile. A clean, expressive silhouette: short airy chestnut-rose bob hair with dark wine shadows, fine windswept individual strands, one small vermilion enamel double barrette across her temple, warm sunlight catching her lashes, white shirt collar, muted raspberry jacket, one white wired earbud. A few loose cherry petals cross her hair, flowering branches and a hint of a blurred train window frame at the extreme upper right, light reflected on train glass. The wind and light give the portrait a sense of a real fleeting moment. Warm sunlit blush, pale candy pink, deep cherry rouge, a few small accents of cool turquoise glass. Very detailed at the face, clear value shapes and sophisticated precise line quality, graphic cel-shaded shadows, light analog film grain. NO watercolour storybook, no doll, no 3D, no children. Strong asymmetrical art direction for future overprinting: her face is large but entirely in the RIGHT HALF, eye at 77 percent across and 36 percent down. Crown can crop at the top edge. Chin at about 59 percent down. Her shoulder and collar continue to the bottom right edge. Keep the entire LEFT 48 percent a luminous nearly white, light blush expanse of out-of-focus sunlit spring sky through the window, with VERY few pale pink hints at the edges. No visible object, dark line or face in that left half. Outside the window lower left can have a faint pale pink horizon. The picture itself contains absolutely NO text or writing of any kind, no icons, logos, watermark, labels, design elements, border, UI, mockup, panels or numbers. 1:1 square artwork to all edges.
```

### 雷电将军

```text
Paint a brand new square 1:1 static anime portrait of RAIDEN SHOGUN (Ei) from Genshin Impact. IMAGE 1 is the previous layout: preserve the direction and negative space, but REPLACE THE SUBJECT COMPLETELY with Raiden Shogun. IMAGE 2 is her official character appearance and color reference only. Repaint, do not paste. Absolutely no text. She must be immediately recognizable even at thumbnail size. Use a beautiful strong close-up 3/4 view of her face on the left turned toward the right, show both of her glowing lilac violet eyes, vivid red eyeliner and the tiny distinct beauty mark under her right eye. Calm, powerful expression, serene slight smile, gaze turned toward the viewer. Her hair is rich deep indigo-purple, long, with a hint of her signature thick purple braid against the LEFT EDGE, straight blunt HIME CUT FRINGE above her eyebrows, glossy curved cheek-length strands fluttering softly, her unmistakable ornate INDIGO BLUE GENTIAN FLOWERS and golden fan hair ornament prominently visible near her temple on the viewer's LEFT. High black collar with the tiny crimson ribbon knot, pale lavender-white kimono with the violet classical motifs, elegant dark violet shoulder guard with gold trim and violet Electro insignia. Tight close-up of her head and upper shoulders, beautiful precise high-detail anime game splash illustration, spectacular lilac and cool white rim lighting bathing her fair skin. A few vivid fine filaments of violet-white lightning curl through her hair along the extreme LEFT edge and along the BOTTOM frame. A majestic night in Inazuma with faint silhouettes of a pagoda and mountain ridge and tiny drifting sakura petals ONLY near the lower corners. Use luminous wisteria, imperial purple, lavender, bright electro-violet, muted gold, a tiny vermilion accent. This should feel intense and iconic, but elegant, uncluttered. Layout constraint for the square portrait: put the face center around 27 percent across, 36 percent down, chin at about 58 percent down. Head occupies MOST of the left half, crown very close to the top. The face, hair ornament and shoulders must not extend into the right half. The ENTIRE RIGHT HALF starting at x=50%, all the way down to y=82%, must be a very quiet dark clear deep indigo-purple gradient night sky with subtle depth only, left blank for future typography. No lightning or bold accents on the right side. Dark atmospheric bottom edge. No UI elements, borders, shapes, mockup, words, typography, watermarks, numbers, picture frame, rings, logos or text of any sort. No violinist, no violin or earbud, no black jacket. Single character. Do not reproduce the source composition of image 2.
```

### 薄荷青

```text
Square design asset. A beautifully crafted 3D product illustration of ONE mint-green miniature retro handheld gaming device. PERFECTLY FLAT STRAIGHT-ON front elevation, no perspective, no tilt, no side visible. The device IS the whole square image, not lying on a table, crop so that mint plastic reaches the edges on all four sides of the canvas. Entire outer casing is square with softly rounded corners. A single HUGE blank rectangular LCD screen with a slim raised very dark green bezel fills the top TWO THIRDS of the device: aim for exact display edges at x=7% to x=93%, y=6% to y=68% of image. Display is perfectly EMPTY uniform pale mint green, no characters, no reflections except a faint inset shadow. The BOTTOM 28% of the square has the charming physical controls in a single compact row: a dark teal chunky plus-shaped D-pad on the left, two tiny dark oblong buttons in the middle, two round candy coral-orange action buttons on the right, gorgeous tactile tiny specular edge highlights and soft occlusion shadows. Small speaker grille, tiny hardware screws, a little amber indicator light. Beautiful vintage teal and pastel spearmint ABS plastic, fine grained roughness, beveled mint outer rim, soft diffused studio light from upper left. Clean balanced collectible designer toy quality, soft ambient occlusion, clearly defined components. Essentially NO margin outside the device. No text, symbols on the keys, letters, numbers, printed markings, brands, logos, cartridges, graphics on screen or extra objects. Original hardware. A perfectly straight on, square, symmetrical 1:1 front view.
```
