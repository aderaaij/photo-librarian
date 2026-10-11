import Foundation

/// A film stock: who made it, what it's called, and its box speed, e.g. `Kodak Gold 200`.
///
/// A roll keeps its stock as the name it's shown by. The known stocks are here so that a
/// lab's shorthand (`G200` in `Roll8264 G200 2343`) and a name typed in any case or spacing
/// come out the same. They also split a stock into brand and name for Lightroom's keywords
/// (`Film > Kodak > Gold 200`). Anything else is kept as typed, with a known brand split off.
public struct FilmStock: Sendable, Hashable {
    public let brand: String?
    public let name: String

    public init(brand: String?, name: String) {
        self.brand = brand
        self.name = name
    }

    /// `Kodak Gold 200`.
    public var title: String { brand.map { "\($0) \(name)" } ?? name }

    /// The box speed: the last number in its name. `Cinestill 800T` is 800, `Delta 3200` 3200.
    public var iso: Int? {
        let numbers = name.split { !$0.isASCIIDigit }.compactMap { Int($0) }
        return numbers.last { $0 >= 1 && $0 <= 25_600 }
    }

    /// A stock as typed or stored: a known one by its name, with or without its brand, or by
    /// a lab's code; otherwise as typed, its brand split off when it's one this knows.
    public init(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let known = Self.known(named: text) {
            self = known
            return
        }
        for (brand, spellings) in Self.brands {
            for spelling in spellings {
                let prefix = spelling + " "
                if text.count > prefix.count, text.lowercased().hasPrefix(prefix.lowercased()) {
                    self.init(brand: brand, name: String(text.dropFirst(prefix.count)))
                    return
                }
            }
        }
        self.init(brand: nil, name: text)
    }

    /// The known stock this name or code is, if any.
    public static func known(named text: String) -> FilmStock? {
        let key = normalized(text)
        guard !key.isEmpty else { return nil }
        if let stock = index[key] { return stock }
        // "Fuji Superia 400": a brand spelled another way, then a known name.
        for (_, spellings) in brands {
            for spelling in spellings where key.hasPrefix(normalized(spelling)) {
                if let stock = index[String(key.dropFirst(normalized(spelling).count))] { return stock }
            }
        }
        return nil
    }

    /// A known stock named in a lab's folder name: `Roll8264 G200 2343`, `Roll02 - Ultramax 400`.
    /// The longest run of words that names one wins, so `Gold 200` isn't read as just `200`.
    public static func known(inFolderName name: String) -> FilmStock? {
        let words = name.split { $0 == " " || $0 == "_" || $0 == "-" || $0 == "." }.map(String.init)
        for length in stride(from: min(4, words.count), through: 1, by: -1) {
            for start in 0...(words.count - length) {
                let phrase = words[start..<(start + length)].joined(separator: " ")
                // A bare number would be any 400-speed film: it needs a letter with it.
                guard phrase.contains(where: \.isLetter) else { continue }
                if let stock = known(named: phrase) { return stock }
            }
        }
        return nil
    }

    /// Every known stock, for suggestions: by brand, then by name.
    public static var catalog: [FilmStock] { stocks.map(\.stock) }

    // MARK: The stocks

    private struct Known {
        let stock: FilmStock
        /// Labs' and people's shorthand, matched ignoring case, spaces and punctuation.
        let codes: [String]

        init(_ brand: String, _ name: String, _ codes: [String] = []) {
            stock = FilmStock(brand: brand, name: name)
            self.codes = codes
        }
    }

    private static let stocks: [Known] = [
        Known("Kodak", "Gold 200", ["G200", "GB200"]),
        Known("Kodak", "UltraMax 400", ["UM400", "U400", "UMAX400", "UMAX", "Ultramax"]),
        Known("Kodak", "ColorPlus 200", ["CP200", "Colorplus"]),
        Known("Kodak", "Portra 160", ["P160"]),
        Known("Kodak", "Portra 400", ["P400"]),
        Known("Kodak", "Portra 800", ["P800"]),
        Known("Kodak", "Ektar 100", ["EK100", "Ektar"]),
        Known("Kodak", "Ektachrome E100", ["E100", "Ektachrome"]),
        Known("Kodak", "Pro Image 100", ["PI100"]),
        Known("Kodak", "Tri-X 400", ["TX400", "TriX", "400TX"]),
        Known("Kodak", "T-Max 100", ["TMX", "TMax100", "100TMX"]),
        Known("Kodak", "T-Max 400", ["TMY", "TMax400", "400TMY"]),
        Known("Kodak", "T-Max P3200", ["TMZ", "P3200"]),
        Known("Kodak", "Vision3 50D"),
        Known("Kodak", "Vision3 250D", ["250D"]),
        Known("Kodak", "Vision3 200T", ["200T"]),
        Known("Kodak", "Vision3 500T", ["500T"]),
        Known("Fujifilm", "Superia X-TRA 400", ["S400", "X400", "XTRA400", "Superia 400"]),
        Known("Fujifilm", "Fujicolor C200", ["C200"]),
        Known("Fujifilm", "Fujicolor 200", ["F200"]),
        Known("Fujifilm", "Fujicolor 400", ["F400"]),
        Known("Fujifilm", "Pro 400H", ["400H"]),
        Known("Fujifilm", "Velvia 50", ["RVP50"]),
        Known("Fujifilm", "Velvia 100", ["RVP100"]),
        Known("Fujifilm", "Provia 100F", ["RDP", "RDPIII", "Provia"]),
        Known("Fujifilm", "Acros 100 II", ["Acros", "Acros 100"]),
        Known("Ilford", "HP5 Plus 400", ["HP5", "HP5+", "HP5 Plus", "HP5 400"]),
        Known("Ilford", "FP4 Plus 125", ["FP4", "FP4+", "FP4 Plus", "FP4 125"]),
        Known("Ilford", "Delta 100", ["Delta100"]),
        Known("Ilford", "Delta 400", ["Delta400"]),
        Known("Ilford", "Delta 3200", ["Delta3200"]),
        Known("Ilford", "Pan F Plus 50", ["PanF", "Pan F", "PanF50"]),
        Known("Ilford", "XP2 Super 400", ["XP2", "XP2 400"]),
        Known("Ilford", "SFX 200", ["SFX"]),
        Known("Ilford", "Ortho Plus 80"),
        Known("Kentmere", "Pan 100", ["Kentmere 100"]),
        Known("Kentmere", "Pan 400", ["Kentmere 400"]),
        Known("Harman", "Phoenix 200"),
        Known("CineStill", "800T", ["CS800T", "CineStill 800"]),
        Known("CineStill", "400D", ["CS400D"]),
        Known("CineStill", "50D", ["CS50D"]),
        Known("Lomography", "Color Negative 100", ["Lomo 100", "Lomo100"]),
        Known("Lomography", "Color Negative 400", ["Lomo 400", "Lomo400"]),
        Known("Lomography", "Color Negative 800", ["Lomo 800", "Lomo800"]),
        Known("Lomography", "LomoChrome Purple"),
        Known("Lomography", "LomoChrome Metropolis"),
        Known("Lomography", "Lady Grey 400"),
        Known("Lomography", "Earl Grey 100"),
        Known("Foma", "Fomapan 100", ["Foma 100"]),
        Known("Foma", "Fomapan 200", ["Foma 200"]),
        Known("Foma", "Fomapan 400", ["Foma 400"]),
        Known("Agfa", "APX 100"),
        Known("Agfa", "APX 400"),
        Known("Agfa", "Vista Plus 200", ["Vista 200"]),
        Known("Rollei", "RPX 25"),
        Known("Rollei", "RPX 100"),
        Known("Rollei", "RPX 400"),
        Known("Rollei", "Retro 80S"),
    ]

    /// Each brand and how else it's spelled; the first spelling is the one shown.
    private static let brands: [(String, [String])] = [
        ("Kodak", ["Kodak"]),
        ("Fujifilm", ["Fujifilm", "Fuji"]),
        ("Ilford", ["Ilford"]),
        ("Kentmere", ["Kentmere"]),
        ("Harman", ["Harman"]),
        ("CineStill", ["CineStill", "Cine Still"]),
        ("Lomography", ["Lomography", "Lomo"]),
        ("Foma", ["Foma", "Fomapan"]),
        ("Agfa", ["AgfaPhoto", "Agfa"]),
        ("Rollei", ["Rollei"]),
    ]

    /// By every way a stock's written, normalised: `kodakgold200`, `gold200`, `g200`.
    private static let index: [String: FilmStock] = {
        var index: [String: FilmStock] = [:]
        for entry in stocks {
            let spellings = brands.first { $0.0 == entry.stock.brand }?.1 ?? []
            var keys = [entry.stock.name] + entry.codes
            keys += spellings.flatMap { brand in ([entry.stock.name] + entry.codes).map { "\(brand) \($0)" } }
            for key in keys.map(normalized) where index[key] == nil {
                index[key] = entry.stock
            }
        }
        return index
    }()

    /// Lower case, letters and digits only, and `+` (HP5+).
    private static func normalized(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isASCIIDigit || $0 == "+" })
    }
}
