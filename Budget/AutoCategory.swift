import Foundation

/// Suggests a category for a payment from well-known (mostly Dutch) shops and companies.
/// A rule only applies when one of your categories matches its names (e.g. "Groceries" or "Boodschappen").
enum AutoCategory {
    struct Rule {
        /// Words that a matching category name contains.
        let categoryNames: [String]
        /// Shop or company names, matched as whole words (multi-word names allowed).
        let keywords: [String]
        /// Matched anywhere in the raw text (for names with symbols, like "h&m").
        var rawKeywords: [String] = []
        /// Descriptive words ("cafe", "parkeren") rather than a shop's name: a match is only a guess.
        var genericKeywords: [String] = []
    }

    static let rules: [Rule] = [
        Rule(categoryNames: ["subscription", "abonnement", "streaming"],
             keywords: ["netflix", "spotify", "disney", "videoland", "hbo", "apple com bill", "youtube premium",
                        "amazon prime", "icloud", "audible", "storytel", "nlziet", "viaplay"]),
        Rule(categoryNames: ["insurance", "verzeker"],
             keywords: ["centraal beheer", "interpolis", "nationale nederlanden", "ohra", "fbto",
                       "zilveren kruis", "vgz", "menzis", "ditzo", "unive", "allianz", "aegon", "inshared",
                       "promovendum"],
             genericKeywords: ["verzekering", "verzekeringen", "insurance"]),
        Rule(categoryNames: ["utilit", "energy", "energie", "housing", "wonen", "home", "house"],
             keywords: ["eneco", "vattenfall", "essent", "greenchoice", "budget energie", "unitedconsumers",
                       "vandebron", "energiedirect", "oxxio", "engie", "vitens", "evides", "dunea", "pwn",
                       "brabant water", "waternet"],
             genericKeywords: ["hypotheek", "hypotheken", "huur", "woonstichting"]),
        Rule(categoryNames: ["phone", "telecom", "internet", "mobile", "utilit", "housing"],
             keywords: ["kpn", "odido", "vodafone", "ziggo", "delta fiber", "simyo", "lebara", "youfone",
                       "hollandsnieuwe", "lycamobile"],
             genericKeywords: ["tele"]),
        Rule(categoryNames: ["tax", "belasting"],
             keywords: ["belastingdienst", "bghu", "waterschap", "cjib"],
             genericKeywords: ["belastingen"]),
        Rule(categoryNames: ["groceries", "grocery", "boodschappen", "supermar", "food"],
             keywords: ["albert heijn", "ah", "jumbo", "lidl", "aldi", "plus", "dirk", "coop", "spar", "vomar",
                       "hoogvliet", "dekamarkt", "deka", "poiesz", "nettorama", "ekoplaza", "picnic", "crisp",
                       "flink", "marqt", "odin", "jan linders", "boni", "troef", "makro", "sligro",
                       "amazing oriental"],
             genericKeywords: ["slagerij", "bakkerij", "bakker", "groenteboer", "kaashandel"]),
        Rule(categoryNames: ["dining", "restaurant", "uit eten", "eating out", "food & drink", "horeca", "takeaway"],
             keywords: ["thuisbezorgd", "uber eats", "deliveroo", "mcdonalds", "mcdonald", "burger king",
                       "kfc", "subway", "dominos", "domino", "new york pizza", "starbucks", "febo", "bagels",
                       "smullers", "la place", "vapiano", "wagamama", "dunkin", "five guys", "loetje",
                       "happy italy", "vlaamsch broodhuys", "bakker bart", "kiosk", "doner", "shoarma"],
             genericKeywords: ["takeaway", "restaurant", "cafe", "eetcafe", "brasserie", "bistro", "pizzeria",
                       "sushi", "snackbar", "lunchroom", "coffee", "koffie", "wok"]),
        Rule(categoryNames: ["travel", "reizen", "vakantie", "holiday", "transport", "vervoer"],
             keywords: ["klm", "transavia", "easyjet", "ryanair", "vueling", "corendon", "tui", "sunweb",
                        "booking com", "airbnb", "expedia", "hotels com", "flixbus", "eurostar", "thalys",
                        "schiphol", "center parcs", "landal", "roompot"],
             genericKeywords: ["hotel", "camping", "hostel"]),
        // Fuel and charging: a "Fuel" category if you have one, else the car or transport.
        Rule(categoryNames: ["fuel", "brandstof", "benzine", "tanken", "charging", "laden", "car", "auto",
                             "transport", "vervoer"],
             keywords: ["shell", "bp", "esso", "totalenergies", "tango", "tinq", "texaco", "gulf", "argos", "avia",
                        "firezone", "gulf", "omv", "lukoil", "fastned", "ionity", "tesla supercharger", "allego",
                        "vattenfall incharge", "shell recharge", "eneco emobility", "newmotion"],
             rawKeywords: ["q8"],
             genericKeywords: ["total", "tankstation", "benzinestation", "laadpaal"]),
        Rule(categoryNames: ["transport", "vervoer", "travel", "reizen", "car", "auto"],
             keywords: ["ns", "ns groep", "gvb", "ret", "htm", "arriva", "connexxion", "qbuzz", "keolis",
                       "ebs", "ov chipkaart", "translink", "uber", "bolt", "swapfiets", "greenwheels",
                       "parkmobile", "yellowbrick", "anwb"],
             rawKeywords: ["q-park"],
             genericKeywords: ["park", "parkeren"]),
        Rule(categoryNames: ["clothing", "clothes", "kleding", "fashion"],
             keywords: ["zara", "primark", "uniqlo", "zalando", "about you", "nike", "adidas", "jd sports",
                        "foot locker", "we fashion", "jack jones", "scotch soda", "pull bear", "bershka",
                        "mango", "hunkemoller", "sting", "costes", "america today", "van haren",
                        "omoda", "shoeby", "esprit", "tommy hilfiger", "levi", "zeeman", "wibra", "only",
                        "vero moda", "the sting", "superdry", "vans", "timberland", "bristol", "scapino"],
             rawKeywords: ["h&m", "h & m", "c&a", "c & a"]),
        Rule(categoryNames: ["health", "zorg", "gezond", "personal care", "verzorging", "drogist", "pharmacy"],
             keywords: ["kruidvat", "etos", "trekpleister", "da drogist", "holland barrett", "boots",
                       "douglas", "ici paris"],
             genericKeywords: ["apotheek", "huisarts", "tandarts", "fysiotherapie"]),
        Rule(categoryNames: ["household", "huishoud", "home", "wonen", "housing"],
             keywords: ["action", "hema", "ikea", "gamma", "praxis", "karwei", "hornbach", "blokker", "kwantum",
                        "xenos", "leen bakker", "jysk", "intratuin", "coolblue", "mediamarkt", "bol com",
                        "flying tiger", "sostrene grene", "big bazar", "action nederland", "welkoop", "pets place",
                        "brico", "hubo", "kwantum", "amazon", "temu", "aliexpress", "shein"]),
        Rule(categoryNames: ["leisure", "vrije tijd", "entertainment", "fun", "hobby", "uitjes"],
             keywords: ["pathe", "vue", "kinepolis", "steam", "playstation", "nintendo", "xbox", "efteling",
                       "ticketmaster", "eventim", "paylogic"],
             genericKeywords: ["museum", "bioscoop", "bowling", "sauna", "thermen", "dierentuin", "escape"]),
        Rule(categoryNames: ["sport", "gym", "fitness"],
             keywords: ["basic fit", "basicfit", "sportcity", "fit for free", "anytime fitness", "trainmore",
                       "decathlon", "intersport"],
             genericKeywords: ["sportcentrum"]),
    ]

    /// How sure the app is about a payment's category.
    enum Confidence: Int, Codable, Comparable {
        /// A guess: a general word ("cafe"), a broad merchant code, or nothing found. Needs your OK.
        case unsure = 0
        /// A known shop name or a clear merchant code.
        case likely = 1
        /// Your own rule, or a shop you put in a category before.
        case certain = 2

        static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Classification {
        let category: BudgetCategory
        let confidence: Confidence
        /// Short explanation, e.g. "Known shop" or "Merchant code 5411 (supermarket)".
        let reason: String
    }

    /// Your rule for a payment: the most precise one (with an amount, then the longest text).
    static func rule(for text: String, amount: Decimal?, in rules: [CategoryRule]) -> CategoryRule? {
        let lowerText = text.lowercased()
        let words = " " + MerchantKey.tokens(text).joined(separator: " ") + " "
        return rules
            .filter { rule in
                guard !rule.pattern.isEmpty, rule.category != nil, rule.allows(amount) else { return false }
                // A short pattern ("ah") only as a whole word, or it would match inside other names.
                return (rule.pattern.count > 3 && lowerText.contains(rule.pattern))
                    || words.contains(" " + rule.pattern + " ")
            }
            .max { ($0.limit == .any ? 0 : 1, $0.pattern.count) < ($1.limit == .any ? 0 : 1, $1.pattern.count) }
    }

    /// The best category for a payment and how sure that is, or nil when nothing matches.
    /// Order: your rules, shops you categorised before, your choice for the shop type, known shop
    /// names, the merchant code, general words.
    static func classify(text: String, mcc: String = "", amount: Decimal? = nil, in categories: [BudgetCategory],
                         rules userRules: [CategoryRule] = [],
                         remembered: [String: BudgetCategory] = [:]) -> Classification? {
        let lowerText = text.lowercased()
        let words = " " + MerchantKey.tokens(text).joined(separator: " ") + " "

        if let category = rule(for: text, amount: amount, in: userRules)?.category {
            return Classification(category: category, confidence: .certain, reason: L("Your rule"))
        }

        if let category = remembered[MerchantKey.make(text)] {
            return Classification(category: category, confidence: .certain, reason: L("You chose this before"))
        }

        // Your choice for this shop type (Settings → Shop types) goes before the built-in lists.
        if let key = MerchantCodes.key(for: mcc) {
            switch MerchantCodes.choice(forKey: key) {
            case .category(let name):
                if let category = categories.first(where: { $0.name == name }) {
                    return Classification(category: category, confidence: .likely,
                                          reason: L("Shop type \(MerchantCodes.title(forKey: key)) (your choice)"))
                }
            case .ask:
                let guess = MerchantCodes.group(for: mcc).flatMap { category(for: $0.categoryNames, in: categories) }
                return guess.map {
                    Classification(category: $0, confidence: .unsure,
                                   reason: L("Shop type \(MerchantCodes.title(forKey: key)): you check these"))
                }
            case .automatic:
                break
            }
        }

        for rule in rules {
            let matchesWord = rule.keywords.contains { words.contains(" " + $0 + " ") }
            let matchesRaw = rule.rawKeywords.contains { lowerText.contains($0) }
            guard matchesWord || matchesRaw, let category = category(for: rule.categoryNames, in: categories) else { continue }
            return Classification(category: category, confidence: .likely, reason: L("Known shop"))
        }

        if let code = MerchantCodes.group(for: mcc),
           let category = category(for: code.categoryNames, in: categories) {
            return Classification(category: category, confidence: code.isClear ? .likely : .unsure,
                                  reason: L("Merchant code \(String(mcc)) (\(code.description))"))
        }

        for rule in rules {
            guard rule.genericKeywords.contains(where: { words.contains(" " + $0 + " ") }),
                  let category = category(for: rule.categoryNames, in: categories) else { continue }
            return Classification(category: category, confidence: .unsure, reason: L("General word in the name"))
        }
        return nil
    }

    /// The best matching category for a payment, or nil. Your own rules go first.
    static func suggest(for text: String, mcc: String = "", amount: Decimal? = nil, in categories: [BudgetCategory],
                        rules userRules: [CategoryRule] = []) -> BudgetCategory? {
        classify(text: text, mcc: mcc, amount: amount, in: categories, rules: userRules)?.category
    }

    /// Your category whose name matches, trying the names in order (so "Travel" wins over
    /// "Transport" for a flight, when you have both).
    static func category(for names: [String], in categories: [BudgetCategory]) -> BudgetCategory? {
        for name in names {
            if let match = categories.first(where: { $0.name.lowercased().contains(name) }) {
                return match
            }
        }
        return nil
    }
}

/// Merchant category codes (ISO 18245) that banks send with card payments, grouped by the kind of
/// category they belong to. "Clear" codes are specific (a supermarket); others are broad (a
/// department store sells everything), so a payment with only such a code needs your OK.
enum MerchantCodes {
    struct Group {
        let categoryNames: [String]
        let description: String
        let isClear: Bool
        let codes: [ClosedRange<Int>]
    }

    static let groups: [Group] = [
        Group(categoryNames: ["groceries", "grocery", "boodschappen", "supermar", "food"], description: L("supermarket"),
              isClear: true, codes: [5411...5411, 5422...5422, 5441...5441, 5451...5451, 5462...5462]),
        Group(categoryNames: ["groceries", "grocery", "boodschappen", "supermar", "food"], description: L("food shop"),
              isClear: false, codes: [5499...5499]),
        Group(categoryNames: ["dining", "restaurant", "uit eten", "eating out", "horeca", "takeaway", "food & drink"],
              description: L("restaurant or bar"), isClear: true, codes: [5812...5814]),
        Group(categoryNames: ["fuel", "brandstof", "benzine", "tanken", "charging", "laden", "car", "auto",
                              "transport", "vervoer"],
              description: L("fuel or charging"), isClear: true, codes: [5541...5542, 5552...5552]),
        Group(categoryNames: ["transport", "vervoer", "car", "auto", "travel", "reizen"],
              description: L("parking or public transport"), isClear: true,
              codes: [4111...4131, 4784...4784, 7523...7523, 7512...7512]),
        Group(categoryNames: ["travel", "reizen", "vakantie", "holiday", "transport", "vervoer"],
              description: L("travel, flights or hotel"), isClear: true,
              codes: [3000...3999, 4411...4411, 4511...4511, 4722...4722, 7011...7011, 7032...7033]),
        Group(categoryNames: ["clothing", "clothes", "kleding", "fashion"], description: L("clothing or shoes"),
              isClear: true, codes: [5611...5699, 5931...5931]),
        Group(categoryNames: ["health", "zorg", "gezond", "personal care", "verzorging", "drogist", "pharmacy"],
              description: L("pharmacy, drugstore or care"), isClear: true,
              codes: [5122...5122, 5912...5912, 5975...5977, 7230...7230, 7297...7298, 8011...8099]),
        Group(categoryNames: ["household", "huishoud", "home", "wonen", "housing"],
              description: L("DIY, furniture or electronics"), isClear: true,
              codes: [5200...5261, 5712...5734, 5996...5996, 5998...5998]),
        Group(categoryNames: ["household", "huishoud", "home", "wonen", "housing"],
              description: L("department or variety store"), isClear: false,
              codes: [5300...5399, 5999...5999]),
        Group(categoryNames: ["leisure", "vrije tijd", "entertainment", "fun", "hobby", "uitjes"],
              description: L("entertainment"), isClear: true,
              codes: [5815...5818, 5942...5942, 5945...5945, 7832...7841, 7922...7929, 7991...7996, 7998...7999]),
        Group(categoryNames: ["sport", "gym", "fitness"], description: L("sports"), isClear: true,
              codes: [5940...5941, 7941...7941, 7997...7997]),
        Group(categoryNames: ["subscription", "abonnement", "streaming"], description: L("subscription or streaming"),
              isClear: true, codes: [4899...4899, 5968...5968]),
        Group(categoryNames: ["phone", "telecom", "internet", "mobile", "utilit"], description: L("telecom"),
              isClear: true, codes: [4812...4816]),
        Group(categoryNames: ["utilit", "energy", "energie", "housing", "wonen"], description: L("utilities"),
              isClear: true, codes: [4900...4900]),
        Group(categoryNames: ["insurance", "verzeker"], description: L("insurance"), isClear: true,
              codes: [5960...5960, 6300...6300]),
        Group(categoryNames: ["tax", "belasting"], description: L("government"), isClear: true,
              codes: [9211...9399]),
    ]

    static func group(for mcc: String) -> Group? {
        guard let code = Int(mcc) else { return nil }
        return groups.first { group in group.codes.contains { $0.contains(code) } }
    }

    // MARK: Your choices (Settings → Shop types)

    enum Choice: Equatable {
        /// Budget picks the category by its name (the default).
        case automatic
        /// These payments always wait for your OK.
        case ask
        /// Always this category (by name).
        case category(String)
    }

    static let choicesKey = "shopTypeChoices"

    /// Shop type or code → "ask" or "category:<name>". Missing = automatic.
    static var choices: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: choicesKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: choicesKey) }
    }

    /// The key a code's choice is stored under: its shop type, or "code 1234" for a code
    /// that's in no type.
    static func key(for mcc: String) -> String? {
        guard let code = Int(mcc) else { return nil }
        if let group = group(for: mcc) { return group.description }
        return L("code \(String(code))")
    }

    static func title(forKey key: String) -> String {
        key.capitalizedFirst
    }

    static func choice(forKey key: String) -> Choice {
        guard let value = choices[key] else { return .automatic }
        if value == "ask" { return .ask }
        if value.hasPrefix("category:") { return .category(String(value.dropFirst("category:".count))) }
        return .automatic
    }

    static func setChoice(_ choice: Choice, forKey key: String) {
        var all = choices
        switch choice {
        case .automatic: all[key] = nil
        case .ask: all[key] = "ask"
        case .category(let name): all[key] = "category:" + name
        }
        choices = all
    }

    /// After renaming a category: choices for the old name follow it.
    static func renameCategory(from oldName: String, to newName: String) {
        guard oldName != newName else { return }
        choices = choices.mapValues { $0 == "category:" + oldName ? "category:" + newName : $0 }
    }

    /// e.g. "5541–5542, 5552".
    static func codesText(_ group: Group) -> String {
        group.codes.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
            .joined(separator: ", ")
    }
}
