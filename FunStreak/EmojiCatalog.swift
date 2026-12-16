import Foundation

/// One pickable emoji, with its spoken name and search keywords in English and Simplified Chinese.
struct EmojiEntry: Hashable, Identifiable {
    let emoji: String
    let en: String          // spoken name (VoiceOver) and first search term
    let zh: String
    let enKeywords: [String]
    let zhKeywords: [String]
    var id: String { emoji }

    /// The spoken name in the app's language.
    var name: String { L10n.isChinese ? zh : en }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return ([en] + enKeywords + [zh] + zhKeywords).contains { $0.lowercased().contains(q) }
    }
}

/// A labelled group of emojis in the picker. `title` is a localization key.
struct EmojiSection: Identifiable {
    let id: String
    let title: String.LocalizationValue
    let entries: [EmojiEntry]
}

/// The emojis offered in the picker: chosen to fit habits, all supported on iOS 17 (Unicode 15.0 or older), so none
/// renders as an empty box. Multi-person emojis are real ZWJ sequences.
enum EmojiCatalog {
    private static func e(_ emoji: String, _ en: String, _ zh: String, _ enK: String = "", _ zhK: String = "") -> EmojiEntry {
        EmojiEntry(emoji: emoji, en: en, zh: zh,
                   enKeywords: enK.split(separator: " ").map(String.init),
                   zhKeywords: zhK.split(separator: " ").map(String.init))
    }

    static let sections: [EmojiSection] = [
        EmojiSection(id: "health", title: "Health & fitness", entries: [
            e("💪", "flexed biceps", "肌肉", "strong gym muscle workout exercise", "力量 健身 锻炼 运动"),
            e("🏃", "person running", "跑步的人", "run running jog cardio", "跑 跑步 慢跑"),
            e("🏃‍♀️", "woman running", "跑步的女人", "run running jog", "跑 跑步 慢跑"),
            e("🚶", "person walking", "走路的人", "walk steps", "走 散步 步数"),
            e("🧘", "person in lotus position", "打坐的人", "yoga meditate stretch", "瑜伽 冥想 打坐"),
            e("🚴", "person biking", "骑车的人", "bike cycle cycling", "骑车 自行车 骑行"),
            e("🏊", "person swimming", "游泳的人", "swim swimming pool", "游泳"),
            e("⛹️", "person bouncing ball", "打球的人", "basketball ball sport", "篮球 球 运动"),
            e("🤸", "person cartwheeling", "侧手翻", "gymnastics stretch flexible", "体操 拉伸"),
            e("🏋️", "person lifting weights", "举重的人", "weights lift gym", "举重 健身"),
            e("🧗", "person climbing", "攀岩的人", "climb climbing", "攀岩 爬"),
            e("🥊", "boxing glove", "拳击手套", "boxing fight", "拳击"),
            e("⚽", "soccer ball", "足球", "soccer football", "足球 球"),
            e("🏀", "basketball", "篮球", "basketball ball", "篮球 球"),
            e("🎾", "tennis", "网球", "tennis", "网球"),
            e("🏓", "ping pong", "乒乓球", "table tennis", "乒乓 乒乓球"),
            e("⛷️", "skier", "滑雪的人", "ski skiing", "滑雪"),
            e("🦷", "tooth", "牙齿", "teeth brush floss dentist", "牙 刷牙 牙线"),
            e("🩺", "stethoscope", "听诊器", "doctor health checkup", "医生 健康 体检"),
            e("💊", "pill", "药片", "medicine vitamin pill", "药 维生素 吃药"),
        ]),
        EmojiSection(id: "sleep", title: "Sleep & rest", entries: [
            e("😴", "sleeping face", "睡着的脸", "sleep tired", "睡 睡觉 困"),
            e("🛌", "person in bed", "躺在床上的人", "bed sleep rest", "床 睡觉 休息"),
            e("🌙", "crescent moon", "弯月", "moon night bedtime", "月亮 晚上 夜"),
            e("💤", "zzz", "睡觉符号", "sleep nap", "睡 午睡"),
            e("🛏️", "bed", "床", "bed bedtime", "床 就寝"),
            e("🧸", "teddy bear", "泰迪熊", "bear cozy", "熊 玩具"),
            e("🕯️", "candle", "蜡烛", "candle calm evening", "蜡烛 放松"),
            e("🌌", "milky way", "银河", "stars night", "星空 夜晚"),
            e("⏰", "alarm clock", "闹钟", "alarm wake early", "闹钟 起床 早起"),
            e("🫖", "teapot", "茶壶", "tea relax", "茶 放松"),
        ]),
        EmojiSection(id: "food", title: "Food & drink", entries: [
            e("💧", "droplet", "水滴", "water drink hydrate", "水 喝水 补水"),
            e("🥗", "green salad", "沙拉", "salad healthy vegetables", "沙拉 蔬菜 健康"),
            e("🍎", "red apple", "红苹果", "apple fruit", "苹果 水果"),
            e("🥦", "broccoli", "西兰花", "broccoli vegetable greens", "西兰花 蔬菜"),
            e("🥕", "carrot", "胡萝卜", "carrot vegetable", "胡萝卜 蔬菜"),
            e("🍌", "banana", "香蕉", "banana fruit", "香蕉 水果"),
            e("🥑", "avocado", "牛油果", "avocado", "牛油果"),
            e("🍳", "cooking", "煎蛋", "cook breakfast egg", "做饭 早餐 鸡蛋"),
            e("🥛", "glass of milk", "牛奶", "milk", "牛奶"),
            e("☕", "hot beverage", "热饮", "coffee", "咖啡"),
            e("🍵", "teacup without handle", "茶", "tea green", "茶 绿茶"),
            e("🚫", "prohibited", "禁止", "no stop quit avoid", "不 禁止 戒"),
            e("🍬", "candy", "糖果", "candy sugar sweets", "糖 糖果 甜食"),
            e("🍰", "shortcake", "蛋糕", "cake dessert", "蛋糕 甜点"),
            e("🥤", "cup with straw", "饮料", "soda drink", "饮料 汽水"),
            e("🍷", "wine glass", "葡萄酒", "wine alcohol", "酒 葡萄酒"),
            e("🍽️", "fork and knife with plate", "餐具", "meal dinner eat", "吃饭 晚餐"),
            e("🥜", "peanuts", "花生", "nuts snack", "坚果 零食"),
            e("🍞", "bread", "面包", "bread", "面包"),
        ]),
        EmojiSection(id: "mind", title: "Mind & learning", entries: [
            e("📚", "books", "书", "read reading books study", "书 读书 阅读 学习"),
            e("📖", "open book", "打开的书", "read book", "书 读书"),
            e("✍️", "writing hand", "写字的手", "write journal", "写 写字 日记"),
            e("🧠", "brain", "大脑", "brain think learn", "脑 思考 学习"),
            e("🌐", "globe with meridians", "地球", "language world", "语言 外语 世界"),
            e("🎹", "musical keyboard", "钢琴", "piano practice music", "钢琴 练琴 音乐"),
            e("🗣️", "speaking head", "说话", "speak language talk", "说话 口语"),
            e("🧩", "puzzle piece", "拼图", "puzzle", "拼图 谜题"),
            e("♟️", "chess pawn", "国际象棋", "chess game", "象棋 棋"),
            e("🔬", "microscope", "显微镜", "science", "科学"),
            e("🧮", "abacus", "算盘", "math", "数学 算术"),
            e("💡", "light bulb", "灯泡", "idea", "想法 灵感"),
            e("🎓", "graduation cap", "学位帽", "study school", "学习 毕业"),
            e("📰", "newspaper", "报纸", "news", "新闻 报纸"),
        ]),
        EmojiSection(id: "home", title: "Home & chores", entries: [
            e("🧹", "broom", "扫帚", "clean sweep tidy", "打扫 扫地 整理"),
            e("🧺", "basket", "篮子", "laundry", "洗衣 篮子"),
            e("🪴", "potted plant", "盆栽", "plant water plants", "植物 浇花 盆栽"),
            e("🐶", "dog face", "狗", "dog walk pet", "狗 遛狗 宠物"),
            e("🐱", "cat face", "猫", "cat pet", "猫 宠物"),
            e("🧽", "sponge", "海绵", "dishes wash", "洗碗 海绵"),
            e("🧼", "soap", "肥皂", "wash hands soap", "洗手 肥皂"),
            e("🛒", "shopping cart", "购物车", "shopping groceries", "购物 买菜"),
            e("🗑️", "wastebasket", "垃圾桶", "trash garbage", "垃圾 倒垃圾"),
            e("🪣", "bucket", "水桶", "mop clean", "拖地 水桶"),
            e("🛁", "bathtub", "浴缸", "bath", "洗澡 泡澡"),
            e("🚿", "shower", "淋浴", "shower", "洗澡 淋浴"),
            e("🔧", "wrench", "扳手", "fix repair", "修理 维修"),
        ]),
        EmojiSection(id: "hobbies", title: "Hobbies & creative", entries: [
            e("🎸", "guitar", "吉他", "guitar music practice", "吉他 音乐 练习"),
            e("🎨", "artist palette", "调色板", "paint draw art", "画画 绘画 艺术"),
            e("📷", "camera", "相机", "photo photography", "拍照 摄影 照片"),
            e("🧶", "yarn", "毛线", "knit crochet", "织毛衣 毛线"),
            e("🎮", "video game", "游戏手柄", "game gaming", "游戏"),
            e("🎤", "microphone", "麦克风", "sing singing", "唱歌 麦克风"),
            e("🎻", "violin", "小提琴", "violin music", "小提琴 音乐"),
            e("🥁", "drum", "鼓", "drums music", "鼓 打鼓"),
            e("🎬", "clapper board", "场记板", "film movie", "电影 视频"),
            e("🧵", "thread", "线", "sew sewing", "缝纫 针线"),
            e("🎲", "game die", "骰子", "board game", "桌游 骰子"),
            e("🪁", "kite", "风筝", "kite outdoor", "风筝"),
            e("🎧", "headphone", "耳机", "music podcast listen", "耳机 音乐 播客"),
        ]),
        EmojiSection(id: "work", title: "Money & work", entries: [
            e("💰", "money bag", "钱袋", "money save savings", "钱 存钱 储蓄"),
            e("💼", "briefcase", "公文包", "work job", "工作 上班"),
            e("📝", "memo", "备忘录", "note todo list write", "笔记 待办 清单"),
            e("💻", "laptop", "笔记本电脑", "computer code work", "电脑 编程 工作"),
            e("📈", "chart increasing", "上升图表", "growth invest", "增长 投资"),
            e("🏦", "bank", "银行", "bank budget", "银行 预算"),
            e("💳", "credit card", "信用卡", "spend budget", "消费 预算"),
            e("🗓️", "spiral calendar", "日历", "calendar plan", "日历 计划"),
            e("⏱️", "stopwatch", "秒表", "timer focus", "计时 专注"),
            e("📧", "e-mail", "电子邮件", "email inbox", "邮件 邮箱"),
            e("🧾", "receipt", "收据", "expenses budget", "账单 记账"),
        ]),
        EmojiSection(id: "family", title: "Family & friends", entries: [
            e("👨‍👩‍👧", "family: man, woman, girl", "家庭：男人、女人、女孩", "family", "家 家庭 家人"),
            e("👨‍👩‍👧‍👦", "family: man, woman, girl, boy", "家庭：男人、女人、女孩、男孩", "family kids", "家 家庭 孩子"),
            e("👫", "woman and man holding hands", "牵手的男女", "couple friends", "情侣 朋友"),
            e("👭", "women holding hands", "牵手的两个女人", "friends", "朋友 姐妹"),
            e("👬", "men holding hands", "牵手的两个男人", "friends", "朋友 兄弟"),
            e("📞", "telephone receiver", "电话", "call phone", "打电话 电话"),
            e("❤️", "red heart", "红心", "love heart", "爱 心 爱心"),
            e("🤗", "hugging face", "拥抱", "hug", "拥抱"),
            e("💌", "love letter", "情书", "letter message", "信 留言"),
            e("👶", "baby", "婴儿", "baby kid", "宝宝 婴儿"),
            e("👵", "old woman", "老奶奶", "grandma grandmother", "奶奶 外婆 老人"),
            e("👴", "old man", "老爷爷", "grandpa grandfather", "爷爷 外公 老人"),
            e("🫂", "people hugging", "拥抱的人", "hug support", "拥抱 陪伴"),
        ]),
        EmojiSection(id: "nature", title: "Nature & outdoors", entries: [
            e("🌳", "deciduous tree", "树", "tree nature park", "树 自然 公园"),
            e("🌅", "sunrise", "日出", "sunrise morning early", "日出 早上 早起"),
            e("🌱", "seedling", "幼苗", "grow plant habit", "成长 植物"),
            e("🌻", "sunflower", "向日葵", "flower garden", "花 向日葵"),
            e("🏔️", "snow-capped mountain", "雪山", "mountain hike", "山 爬山"),
            e("🏕️", "camping", "露营", "camp outdoors", "露营 户外"),
            e("🌊", "water wave", "海浪", "sea ocean surf", "海 冲浪"),
            e("☀️", "sun", "太阳", "sun sunshine outside", "太阳 阳光 户外"),
            e("🌧️", "cloud with rain", "下雨", "rain weather", "雨 下雨"),
            e("🦋", "butterfly", "蝴蝶", "butterfly", "蝴蝶"),
            e("🐦", "bird", "鸟", "bird watching", "鸟 观鸟"),
            e("🥾", "hiking boot", "登山靴", "hike hiking walk", "徒步 登山"),
            e("🌈", "rainbow", "彩虹", "rainbow", "彩虹"),
        ]),
        EmojiSection(id: "symbols", title: "Symbols", entries: [
            e("⭐", "star", "星星", "star", "星 星星"),
            e("🎯", "bullseye", "靶心", "goal target focus", "目标 专注"),
            e("✅", "check mark button", "勾选", "done check", "完成 打勾"),
            e("🔥", "fire", "火", "fire streak flame", "火 连续 火焰"),
            e("🏆", "trophy", "奖杯", "win trophy", "奖杯 赢"),
            e("💯", "hundred points", "一百分", "hundred perfect", "满分 一百"),
            e("⚡", "high voltage", "闪电", "energy power", "能量 闪电"),
            e("🌟", "glowing star", "闪亮的星星", "shine star", "闪亮 星星"),
            e("🎉", "party popper", "派对", "celebrate party", "庆祝 派对"),
            e("🚀", "rocket", "火箭", "rocket launch", "火箭 出发"),
            e("🔔", "bell", "铃铛", "reminder bell", "提醒 铃铛"),
            e("🧊", "ice", "冰块", "ice cold", "冰 冰块"),
        ]),
    ]

    static var all: [EmojiEntry] { sections.flatMap(\.entries) }

    /// Entries whose names or keywords (English or Chinese) contain the query.
    static func search(_ query: String) -> [EmojiEntry] { all.filter { $0.matches(query) } }

    /// The catalog entry for an emoji, if it is one of ours (used for spoken names).
    static func entry(for emoji: String) -> EmojiEntry? { all.first { $0.emoji == emoji } }

    /// A spoken name for any emoji: the catalog name, else the Unicode name of its first scalar.
    static func spokenName(_ emoji: String) -> String {
        if let e = entry(for: emoji) { return e.name }
        return emoji.unicodeScalars.first?.properties.name?.lowercased() ?? emoji
    }
}

/// Validates "type your own" input: exactly one emoji grapheme.
enum EmojiValidator {
    /// Returns the single emoji (trimmed) if `text` is exactly one extended grapheme cluster made of emoji: an emoji-
    /// presentation scalar, or an emoji with VS16; ZWJ sequences, flags, keycaps and skin tones are allowed. Letters,
    /// digits and plain text symbols are rejected.
    static func single(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count == 1, let ch = t.first else { return nil }
        let scalars = Array(ch.unicodeScalars)
        guard scalars.count <= 16 else { return nil }   // absurdly long clusters are not real emojis
        let allowedJoiners: Set<UInt32> = [0x200D, 0xFE0F, 0x20E3]
        // Every scalar must be emoji, a joiner/variation/keycap mark, or a tag (subdivision flags).
        guard scalars.allSatisfy({ $0.properties.isEmoji || allowedJoiners.contains($0.value) || (0xE0020...0xE007F).contains($0.value) })
        else { return nil }
        let presented = scalars.contains { $0.properties.isEmojiPresentation } || scalars.contains { $0.value == 0xFE0F }
        return presented ? t : nil
    }
}

/// The user's last picks, most recent first, at most 8. Stored locally (not shared).
enum EmojiRecents {
    static let cap = 8
    static let storageKey = "emojiRecents"

    static func adding(_ emoji: String, to list: [String]) -> [String] {
        Array(([emoji] + list.filter { $0 != emoji }).prefix(cap))
    }

    static func load(_ defaults: UserDefaults = .standard) -> [String] { defaults.stringArray(forKey: storageKey) ?? [] }

    static func record(_ emoji: String, _ defaults: UserDefaults = .standard) {
        defaults.set(adding(emoji, to: load(defaults)), forKey: storageKey)
    }
}
