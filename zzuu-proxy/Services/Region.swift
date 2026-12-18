import Foundation

/// 从节点名解析地区码（小写两字母，如 "hk"），解析不出返回 nil。
///
/// 顺序：① 已有旗帜 emoji（regional indicator 对）② 中文 / 英文地区名与城市名
/// ③ 独立的大写地区码 token（如 "HK"、"UK"→"gb"）。
/// 名称阶段取「出现位置最靠前」的匹配，同位置取更长的词
/// （如「印度尼西亚」胜「印度」、「Northern Ireland」胜「Ireland」）。
/// 英文名与码 token 都要求词边界，避免误伤普通单词（如 "Australia" 里的 AU、
/// "Indianapolis" 里的 India）；小写码（如英文单词 "us"、"in"）不认。
enum RegionParser {

    static func code(forNodeName name: String) -> String? {
        if let code = emojiCode(in: name) { return code }
        if let code = nameCode(in: name) { return code }
        return tokenCode(in: name)
    }

    /// 有旗图资源的地区码（与 Assets.xcassets/Flags 一一对应）。
    static let supportedCodes: Set<String> = [
        "hk", "tw", "jp", "sg", "us", "kr", "gb", "de", "fr", "ca",
        "au", "in", "ru", "tr", "nl", "ch", "es", "it", "br", "ar",
        "mx", "th", "vn", "my", "id", "ph", "ae", "za", "cn", "se",
        "no", "dk", "fi", "pl", "ua", "eg", "ng", "ke", "cl", "pe",
        "co", "nz", "ie", "pt", "be", "at", "cz", "gr", "hu", "ro",
        "il", "sa", "qa", "kw", "pk", "bd", "lk", "mm", "kh", "la",
        "np", "mn", "kz", "uz",
    ]

    // MARK: - ① 旗帜 emoji

    /// regional indicator 对（U+1F1E6…U+1F1FF）转小写两字母，取第一对。
    private static func emojiCode(in name: String) -> String? {
        let scalars = Array(name.unicodeScalars)
        guard scalars.count >= 2 else { return nil }
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        func letter(_ scalar: UnicodeScalar) -> Character? {
            let value = scalar.value
            guard (0x1F1E6...0x1F1FF).contains(value) else { return nil }
            return letters[Int(value - 0x1F1E6)]
        }
        for index in 0..<(scalars.count - 1) {
            if let first = letter(scalars[index]),
               let second = letter(scalars[index + 1]) {
                return String([first, second])
            }
        }
        return nil
    }

    // MARK: - ② 中文 / 英文名称

    private static func nameCode(in name: String) -> String? {
        var best: (location: Int, length: Int, code: String)?

        func consider(location: Int, length: Int, code: String) {
            guard let current = best else {
                best = (location, length, code)
                return
            }
            if location < current.location
                || (location == current.location && length > current.length) {
                best = (location, length, code)
            }
        }

        // 中文名：子串匹配（中文无词边界概念，靠最长词消歧）。
        for (keyword, code) in chineseNames {
            guard let range = name.range(of: keyword) else { continue }
            consider(location: name.distance(from: name.startIndex, to: range.lowerBound),
                     length: keyword.count, code: code)
        }

        // 英文名：小写化，并把 - _ . / 统一成空格（"Hong-Kong"、"U.S.A." 可命中），
        // 前后必须是 非字母 边界。
        let normalized = String(name.lowercased().map { character -> Character in
            (character == "-" || character == "_" || character == "." || character == "/")
                ? Character(" ") : character
        })
        let characters = Array(normalized)
        for (keyword, code) in englishNames {
            var searchStart = normalized.startIndex
            while let range = normalized.range(of: keyword,
                                               range: searchStart..<normalized.endIndex) {
                let location = normalized.distance(from: normalized.startIndex,
                                                   to: range.lowerBound)
                let end = location + keyword.count
                let beforeOK = location == 0 || !characters[location - 1].isLetter
                let afterOK = end >= characters.count || !characters[end].isLetter
                if beforeOK && afterOK {
                    consider(location: location, length: keyword.count, code: code)
                    break
                }
                searchStart = normalized.index(after: range.lowerBound)
            }
        }

        return best?.code
    }

    // MARK: - ③ 大写地区码 token

    /// 独立的大写两字母 token：前后不能是字母（数字、标点、空格、中文均可，
    /// 故 "HK01"、"[HK]"、"01HK" 可命中，"AUTO"、"aHK"、"HKabc" 不命中）。
    /// 从左到右取第一个命中的；"UK" 归一为 "gb"。
    private static func tokenCode(in name: String) -> String? {
        let characters = Array(name)
        func isUppercaseASCII(_ character: Character) -> Bool {
            guard let value = character.asciiValue else { return false }
            return (65...90).contains(value)
        }

        var index = 0
        while index < characters.count {
            guard isUppercaseASCII(characters[index]) else {
                index += 1
                continue
            }
            var end = index
            while end < characters.count && isUppercaseASCII(characters[end]) {
                end += 1
            }
            if end - index == 2 {
                let beforeOK = index == 0 || !characters[index - 1].isLetter
                let afterOK = end >= characters.count || !characters[end].isLetter
                if beforeOK && afterOK {
                    let token = String(characters[index..<end])
                    if token == "UK" { return "gb" }
                    let code = token.lowercased()
                    if supportedCodes.contains(code) { return code }
                }
            }
            index = end
        }
        return nil
    }

    // MARK: - 名称表

    /// 中文地区名 + 城市名（含常用繁体写法）。
    private static let chineseNames: [(String, String)] = [
        // 香港 / 台湾 / 日本 / 新加坡 / 美国 / 韩国 / 英国
        ("香港", "hk"), ("九龙", "hk"), ("九龍", "hk"),
        ("台湾", "tw"), ("台灣", "tw"), ("台北", "tw"), ("臺北", "tw"),
        ("高雄", "tw"), ("台中", "tw"), ("臺中", "tw"), ("台南", "tw"), ("新竹", "tw"),
        ("日本", "jp"), ("东京", "jp"), ("東京", "jp"), ("大阪", "jp"),
        ("京都", "jp"), ("名古屋", "jp"), ("福冈", "jp"), ("福岡", "jp"),
        ("札幌", "jp"), ("冲绳", "jp"), ("沖繩", "jp"), ("横滨", "jp"),
        ("新加坡", "sg"), ("狮城", "sg"), ("獅城", "sg"),
        ("美国", "us"), ("美國", "us"), ("美利坚", "us"),
        ("洛杉矶", "us"), ("洛杉磯", "us"), ("纽约", "us"), ("紐約", "us"),
        ("旧金山", "us"), ("舊金山", "us"), ("硅谷", "us"), ("矽谷", "us"),
        ("西雅图", "us"), ("西雅圖", "us"), ("芝加哥", "us"), ("达拉斯", "us"),
        ("休斯顿", "us"), ("休斯敦", "us"), ("华盛顿", "us"), ("華盛頓", "us"),
        ("波士顿", "us"), ("波士頓", "us"), ("迈阿密", "us"), ("邁阿密", "us"),
        ("凤凰城", "us"), ("鳳凰城", "us"), ("丹佛", "us"), ("亚特兰大", "us"),
        ("拉斯维加斯", "us"), ("夏威夷", "us"), ("檀香山", "us"),
        ("韩国", "kr"), ("韓國", "kr"), ("南韩", "kr"), ("南韓", "kr"),
        ("首尔", "kr"), ("首爾", "kr"), ("釜山", "kr"), ("仁川", "kr"),
        ("英国", "gb"), ("英國", "gb"), ("英格兰", "gb"), ("英格蘭", "gb"),
        ("苏格兰", "gb"), ("蘇格蘭", "gb"), ("威尔士", "gb"), ("威爾斯", "gb"),
        ("伦敦", "gb"), ("倫敦", "gb"), ("曼彻斯特", "gb"), ("爱丁堡", "gb"),
        // 德国 / 法国 / 加拿大 / 澳大利亚 / 印度 / 俄罗斯 / 土耳其
        ("德国", "de"), ("德國", "de"), ("法兰克福", "de"), ("法蘭克福", "de"),
        ("慕尼黑", "de"), ("柏林", "de"), ("汉堡", "de"), ("漢堡", "de"),
        ("法国", "fr"), ("法國", "fr"), ("巴黎", "fr"), ("马赛", "fr"), ("里昂", "fr"),
        ("加拿大", "ca"), ("多伦多", "ca"), ("多倫多", "ca"),
        ("温哥华", "ca"), ("溫哥華", "ca"), ("蒙特利尔", "ca"), ("蒙特婁", "ca"),
        ("澳大利亚", "au"), ("澳大利亞", "au"), ("澳洲", "au"),
        ("悉尼", "au"), ("雪梨", "au"), ("墨尔本", "au"), ("墨爾本", "au"),
        ("布里斯班", "au"), ("珀斯", "au"), ("阿德莱德", "au"), ("堪培拉", "au"),
        ("印度", "in"), ("孟买", "in"), ("孟買", "in"), ("新德里", "in"),
        ("德里", "in"), ("班加罗尔", "in"), ("班加羅爾", "in"), ("金奈", "in"),
        ("俄罗斯", "ru"), ("俄羅斯", "ru"), ("俄国", "ru"), ("俄國", "ru"),
        ("莫斯科", "ru"), ("圣彼得堡", "ru"), ("聖彼得堡", "ru"),
        ("土耳其", "tr"), ("伊斯坦布尔", "tr"), ("伊斯坦堡", "tr"), ("安卡拉", "tr"),
        // 荷兰 / 瑞士 / 西班牙 / 意大利 / 巴西 / 阿根廷 / 墨西哥
        ("荷兰", "nl"), ("荷蘭", "nl"), ("阿姆斯特丹", "nl"), ("鹿特丹", "nl"),
        ("瑞士", "ch"), ("苏黎世", "ch"), ("蘇黎世", "ch"),
        ("日内瓦", "ch"), ("日內瓦", "ch"), ("伯尔尼", "ch"), ("巴塞尔", "ch"),
        ("西班牙", "es"), ("马德里", "es"), ("馬德里", "es"),
        ("巴塞罗那", "es"), ("巴塞隆納", "es"), ("瓦伦西亚", "es"),
        ("意大利", "it"), ("義大利", "it"), ("米兰", "it"), ("米蘭", "it"),
        ("罗马", "it"), ("羅馬", "it"), ("都灵", "it"),
        ("巴西", "br"), ("圣保罗", "br"), ("聖保羅", "br"),
        ("里约热内卢", "br"), ("里約熱內盧", "br"), ("巴西利亚", "br"),
        ("阿根廷", "ar"), ("布宜诺斯艾利斯", "ar"), ("布宜諾斯艾利斯", "ar"),
        ("墨西哥", "mx"), ("墨西哥城", "mx"),
        // 泰国 / 越南 / 马来西亚 / 印尼 / 菲律宾 / 阿联酋 / 南非 / 中国
        ("泰国", "th"), ("泰國", "th"), ("曼谷", "th"), ("清迈", "th"), ("普吉", "th"),
        ("越南", "vn"), ("河内", "vn"), ("河內", "vn"),
        ("胡志明", "vn"), ("岘港", "vn"), ("峴港", "vn"),
        ("马来西亚", "my"), ("馬來西亞", "my"), ("大马", "my"), ("大馬", "my"),
        ("吉隆坡", "my"), ("槟城", "my"), ("檳城", "my"), ("新山", "my"),
        ("印度尼西亚", "id"), ("印度尼西亞", "id"), ("印尼", "id"),
        ("雅加达", "id"), ("雅加達", "id"), ("泗水", "id"), ("巴淡", "id"),
        ("菲律宾", "ph"), ("菲律賓", "ph"), ("马尼拉", "ph"), ("馬尼拉", "ph"),
        ("宿务", "ph"), ("宿霧", "ph"),
        ("阿联酋", "ae"), ("阿聯酋", "ae"), ("阿拉伯联合酋长国", "ae"),
        ("迪拜", "ae"), ("杜拜", "ae"), ("阿布扎比", "ae"),
        ("南非", "za"), ("约翰内斯堡", "za"), ("約翰內斯堡", "za"),
        ("开普敦", "za"), ("開普敦", "za"), ("德班", "za"),
        ("中国", "cn"), ("中國", "cn"), ("上海", "cn"), ("北京", "cn"),
        ("深圳", "cn"), ("广州", "cn"), ("廣州", "cn"), ("成都", "cn"),
        ("杭州", "cn"), ("南京", "cn"), ("武汉", "cn"), ("武漢", "cn"),
        ("西安", "cn"), ("重庆", "cn"), ("重慶", "cn"), ("天津", "cn"),
        ("苏州", "cn"), ("蘇州", "cn"), ("青岛", "cn"), ("青島", "cn"),
        ("大连", "cn"), ("大連", "cn"), ("厦门", "cn"), ("廈門", "cn"),
        // 北欧 / 东欧
        ("瑞典", "se"), ("斯德哥尔摩", "se"), ("斯德哥爾摩", "se"),
        ("挪威", "no"), ("奥斯陆", "no"), ("奧斯陸", "no"),
        ("丹麦", "dk"), ("丹麥", "dk"), ("哥本哈根", "dk"),
        ("芬兰", "fi"), ("芬蘭", "fi"), ("赫尔辛基", "fi"), ("赫爾辛基", "fi"),
        ("波兰", "pl"), ("波蘭", "pl"), ("华沙", "pl"), ("華沙", "pl"),
        ("乌克兰", "ua"), ("烏克蘭", "ua"), ("基辅", "ua"), ("基輔", "ua"),
        // 非洲 / 南美
        ("埃及", "eg"), ("开罗", "eg"), ("開羅", "eg"),
        ("尼日利亚", "ng"), ("尼日利亞", "ng"), ("奈及利亚", "ng"), ("奈及利亞", "ng"),
        ("拉各斯", "ng"), ("阿布贾", "ng"),
        ("肯尼亚", "ke"), ("肯亞", "ke"), ("内罗毕", "ke"), ("奈洛比", "ke"),
        ("智利", "cl"),
        ("秘鲁", "pe"), ("秘魯", "pe"), ("利马", "pe"), ("利馬", "pe"),
        ("哥伦比亚", "co"), ("哥倫比亞", "co"), ("波哥大", "co"), ("波哥達", "co"),
        // 大洋洲 / 西欧其余
        ("新西兰", "nz"), ("新西蘭", "nz"), ("纽西兰", "nz"), ("紐西蘭", "nz"),
        ("奥克兰", "nz"), ("奧克蘭", "nz"), ("惠灵顿", "nz"), ("威靈頓", "nz"),
        ("爱尔兰", "ie"), ("愛爾蘭", "ie"), ("都柏林", "ie"),
        ("葡萄牙", "pt"), ("里斯本", "pt"), ("波尔图", "pt"),
        ("比利时", "be"), ("比利時", "be"), ("布鲁塞尔", "be"), ("布魯塞爾", "be"),
        ("奥地利", "at"), ("奧地利", "at"), ("维也纳", "at"), ("維也納", "at"),
        ("捷克", "cz"), ("布拉格", "cz"),
        ("希腊", "gr"), ("希臘", "gr"), ("雅典", "gr"),
        ("匈牙利", "hu"), ("布达佩斯", "hu"), ("布達佩斯", "hu"),
        ("罗马尼亚", "ro"), ("羅馬尼亞", "ro"), ("布加勒斯特", "ro"),
        // 中东 / 南亚 / 中亚
        ("以色列", "il"), ("特拉维夫", "il"), ("特拉維夫", "il"), ("耶路撒冷", "il"),
        ("沙特阿拉伯", "sa"), ("沙乌地阿拉伯", "sa"), ("沙特", "sa"), ("沙烏地", "sa"),
        ("利雅得", "sa"), ("吉达", "sa"),
        ("卡塔尔", "qa"), ("卡達", "qa"), ("多哈", "qa"),
        ("科威特", "kw"),
        ("巴基斯坦", "pk"), ("卡拉奇", "pk"), ("伊斯兰堡", "pk"), ("拉合尔", "pk"),
        ("孟加拉国", "bd"), ("孟加拉", "bd"), ("达卡", "bd"), ("達卡", "bd"),
        ("斯里兰卡", "lk"), ("斯里蘭卡", "lk"), ("科伦坡", "lk"), ("可倫坡", "lk"),
        ("缅甸", "mm"), ("緬甸", "mm"), ("仰光", "mm"), ("曼德勒", "mm"),
        ("柬埔寨", "kh"), ("金边", "kh"), ("金邊", "kh"),
        ("老挝", "la"), ("寮国", "la"), ("寮國", "la"), ("万象", "la"), ("永珍", "la"),
        ("尼泊尔", "np"), ("尼泊爾", "np"), ("加德满都", "np"), ("加德滿都", "np"),
        ("蒙古", "mn"), ("乌兰巴托", "mn"), ("烏蘭巴托", "mn"),
        ("哈萨克斯坦", "kz"), ("哈薩克斯坦", "kz"), ("哈萨克", "kz"), ("哈薩克", "kz"),
        ("阿拉木图", "kz"), ("阿拉木圖", "kz"), ("阿斯塔纳", "kz"),
        ("乌兹别克斯坦", "uz"), ("烏茲別克斯坦", "uz"),
        ("乌兹别克", "uz"), ("烏茲別克", "uz"), ("塔什干", "uz"),
    ]

    /// 英文地区名 + 城市名（全小写，空格分隔；匹配时要求词边界）。
    private static let englishNames: [(String, String)] = [
        ("hong kong", "hk"), ("hongkong", "hk"), ("kowloon", "hk"),
        ("taiwan", "tw"), ("taipei", "tw"), ("kaohsiung", "tw"),
        ("taichung", "tw"), ("tainan", "tw"), ("hsinchu", "tw"),
        ("japan", "jp"), ("tokyo", "jp"), ("osaka", "jp"), ("kyoto", "jp"),
        ("nagoya", "jp"), ("fukuoka", "jp"), ("sapporo", "jp"),
        ("okinawa", "jp"), ("yokohama", "jp"),
        ("singapore", "sg"),
        ("united states of america", "us"), ("united states", "us"),
        ("usa", "us"), ("u s a", "us"), ("u s", "us"), ("america", "us"),
        ("los angeles", "us"), ("new york", "us"), ("san francisco", "us"),
        ("silicon valley", "us"), ("seattle", "us"), ("chicago", "us"),
        ("dallas", "us"), ("houston", "us"), ("washington", "us"),
        ("boston", "us"), ("miami", "us"), ("phoenix", "us"),
        ("denver", "us"), ("atlanta", "us"), ("las vegas", "us"),
        ("portland", "us"), ("austin", "us"), ("philadelphia", "us"),
        ("detroit", "us"), ("minneapolis", "us"), ("salt lake city", "us"),
        ("kansas city", "us"), ("columbus", "us"), ("charlotte", "us"),
        ("nashville", "us"), ("indianapolis", "us"), ("honolulu", "us"),
        ("anchorage", "us"), ("hawaii", "us"),
        ("south korea", "kr"), ("republic of korea", "kr"), ("korea", "kr"),
        ("seoul", "kr"), ("busan", "kr"), ("incheon", "kr"), ("daegu", "kr"),
        ("united kingdom", "gb"), ("great britain", "gb"), ("britain", "gb"),
        ("northern ireland", "gb"), ("england", "gb"), ("scotland", "gb"),
        ("wales", "gb"), ("london", "gb"), ("manchester", "gb"),
        ("birmingham", "gb"), ("liverpool", "gb"), ("edinburgh", "gb"),
        ("glasgow", "gb"), ("cardiff", "gb"), ("belfast", "gb"),
        ("germany", "de"), ("frankfurt", "de"), ("berlin", "de"),
        ("munich", "de"), ("münchen", "de"), ("hamburg", "de"),
        ("cologne", "de"), ("stuttgart", "de"),
        ("dusseldorf", "de"), ("düsseldorf", "de"),
        ("france", "fr"), ("paris", "fr"), ("marseille", "fr"),
        ("lyon", "fr"), ("toulouse", "fr"),
        ("canada", "ca"), ("toronto", "ca"), ("vancouver", "ca"),
        ("montreal", "ca"), ("montréal", "ca"), ("calgary", "ca"),
        ("ottawa", "ca"), ("edmonton", "ca"), ("winnipeg", "ca"),
        ("australia", "au"), ("sydney", "au"), ("melbourne", "au"),
        ("brisbane", "au"), ("perth", "au"), ("adelaide", "au"),
        ("canberra", "au"), ("hobart", "au"),
        ("india", "in"), ("mumbai", "in"), ("new delhi", "in"),
        ("delhi", "in"), ("bangalore", "in"), ("bengaluru", "in"),
        ("chennai", "in"), ("hyderabad", "in"), ("kolkata", "in"),
        ("pune", "in"), ("ahmedabad", "in"),
        ("russia", "ru"), ("moscow", "ru"), ("saint petersburg", "ru"),
        ("st petersburg", "ru"), ("novosibirsk", "ru"),
        ("yekaterinburg", "ru"),
        ("turkey", "tr"), ("turkiye", "tr"), ("türkiye", "tr"),
        ("istanbul", "tr"), ("ankara", "tr"), ("izmir", "tr"),
        ("netherlands", "nl"), ("holland", "nl"), ("amsterdam", "nl"),
        ("rotterdam", "nl"), ("eindhoven", "nl"),
        ("switzerland", "ch"), ("zurich", "ch"), ("zürich", "ch"),
        ("geneva", "ch"), ("bern", "ch"), ("basel", "ch"), ("lausanne", "ch"),
        ("spain", "es"), ("madrid", "es"), ("barcelona", "es"),
        ("valencia", "es"), ("seville", "es"),
        ("italy", "it"), ("milan", "it"), ("rome", "it"), ("turin", "it"),
        ("brazil", "br"), ("sao paulo", "br"), ("são paulo", "br"),
        ("rio de janeiro", "br"), ("brasilia", "br"), ("brasília", "br"),
        ("argentina", "ar"), ("buenos aires", "ar"),
        ("mexico city", "mx"), ("mexico", "mx"),
        ("guadalajara", "mx"), ("monterrey", "mx"),
        ("thailand", "th"), ("bangkok", "th"), ("chiang mai", "th"),
        ("phuket", "th"),
        ("vietnam", "vn"), ("viet nam", "vn"), ("hanoi", "vn"),
        ("ho chi minh", "vn"), ("da nang", "vn"), ("danang", "vn"),
        ("malaysia", "my"), ("kuala lumpur", "my"), ("penang", "my"),
        ("johor bahru", "my"),
        ("indonesia", "id"), ("jakarta", "id"), ("surabaya", "id"),
        ("batam", "id"),
        ("philippines", "ph"), ("manila", "ph"), ("cebu", "ph"),
        ("united arab emirates", "ae"), ("uae", "ae"),
        ("dubai", "ae"), ("abu dhabi", "ae"),
        ("south africa", "za"), ("johannesburg", "za"),
        ("cape town", "za"), ("durban", "za"),
        ("china", "cn"), ("shanghai", "cn"), ("beijing", "cn"),
        ("shenzhen", "cn"), ("guangzhou", "cn"), ("chengdu", "cn"),
        ("hangzhou", "cn"), ("nanjing", "cn"), ("wuhan", "cn"),
        ("xi'an", "cn"), ("chongqing", "cn"), ("tianjin", "cn"),
        ("suzhou", "cn"), ("qingdao", "cn"), ("dalian", "cn"),
        ("xiamen", "cn"),
        ("sweden", "se"), ("stockholm", "se"), ("gothenburg", "se"),
        ("norway", "no"), ("oslo", "no"), ("bergen", "no"),
        ("denmark", "dk"), ("copenhagen", "dk"),
        ("finland", "fi"), ("helsinki", "fi"),
        ("poland", "pl"), ("warsaw", "pl"), ("krakow", "pl"),
        ("ukraine", "ua"), ("kyiv", "ua"), ("kiev", "ua"),
        ("odesa", "ua"), ("odessa", "ua"),
        ("egypt", "eg"), ("cairo", "eg"),
        ("nigeria", "ng"), ("lagos", "ng"), ("abuja", "ng"),
        ("kenya", "ke"), ("nairobi", "ke"),
        ("chile", "cl"),
        ("peru", "pe"), ("perú", "pe"), ("lima", "pe"),
        ("colombia", "co"), ("bogota", "co"), ("bogotá", "co"),
        ("medellin", "co"),
        ("new zealand", "nz"), ("auckland", "nz"), ("wellington", "nz"),
        ("ireland", "ie"), ("dublin", "ie"),
        ("portugal", "pt"), ("lisbon", "pt"), ("porto", "pt"),
        ("belgium", "be"), ("brussels", "be"),
        ("austria", "at"), ("vienna", "at"),
        ("czech republic", "cz"), ("czechia", "cz"), ("prague", "cz"),
        ("greece", "gr"), ("athens", "gr"),
        ("hungary", "hu"), ("budapest", "hu"),
        ("romania", "ro"), ("bucharest", "ro"),
        ("israel", "il"), ("tel aviv", "il"), ("jerusalem", "il"),
        ("saudi arabia", "sa"), ("saudi", "sa"),
        ("riyadh", "sa"), ("jeddah", "sa"),
        ("qatar", "qa"), ("doha", "qa"),
        ("kuwait", "kw"),
        ("pakistan", "pk"), ("karachi", "pk"), ("islamabad", "pk"),
        ("lahore", "pk"),
        ("bangladesh", "bd"), ("dhaka", "bd"),
        ("sri lanka", "lk"), ("colombo", "lk"),
        ("myanmar", "mm"), ("burma", "mm"), ("yangon", "mm"),
        ("mandalay", "mm"),
        ("cambodia", "kh"), ("phnom penh", "kh"),
        ("laos", "la"), ("vientiane", "la"),
        ("nepal", "np"), ("kathmandu", "np"),
        ("mongolia", "mn"), ("ulaanbaatar", "mn"),
        ("kazakhstan", "kz"), ("almaty", "kz"), ("astana", "kz"),
        ("uzbekistan", "uz"), ("tashkent", "uz"),
    ]
}
