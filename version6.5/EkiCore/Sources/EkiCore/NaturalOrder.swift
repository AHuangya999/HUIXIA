// 漫画文件名排序。按数字的大小排，不按字符：第2话在第10话前面，第十话和第10话挨在一起。
// 比较用的是排序键，界面上仍显示原来的文件名。
import Foundation

public enum NaturalOrder {
    public static func comesBefore(_ lhs: String, _ rhs: String) -> Bool {
        let order = compare(lhs, rhs)
        if order == .orderedSame { return lhs < rhs }
        return order == .orderedAscending
    }

    public static func sorted(_ names: [String]) -> [String] {
        names.sorted { comesBefore($0, $1) }
    }

    private static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = chunks(sortKey(lhs))
        let right = chunks(sortKey(rhs))
        let count = min(left.count, right.count)
        for index in 0..<count {
            let order = compareChunk(left[index], right[index])
            if order != .orderedSame { return order }
        }
        if left.count == right.count { return .orderedSame }
        return left.count < right.count ? .orderedAscending : .orderedDescending
    }

    private static func compareChunk(_ lhs: Chunk, _ rhs: Chunk) -> ComparisonResult {
        switch (lhs, rhs) {
        case (.text(let a), .text(let b)):
            if a == b { return .orderedSame }
            return a < b ? .orderedAscending : .orderedDescending
        case (.number(let a), .number(let b)):
            return compareDigits(a, b)
        case (.number, .text):
            return .orderedAscending // 数字段排在文字段前面，2.jpg 在 a.jpg 前
        case (.text, .number):
            return .orderedDescending
        }
    }

    // 按数值比，不按位数。前导零去掉后再比长度，避免 Int 装不下超长页码。
    private static func compareDigits(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.drop { $0 == "0" }
        let b = rhs.drop { $0 == "0" }
        let left = a.isEmpty ? "0" : String(a)
        let right = b.isEmpty ? "0" : String(b)
        if left.count != right.count {
            return left.count < right.count ? .orderedAscending : .orderedDescending
        }
        if left == right { return .orderedSame }
        return left < right ? .orderedAscending : .orderedDescending
    }

    private enum Chunk {
        case text(String)
        case number(String)
    }

    private static func chunks(_ key: String) -> [Chunk] {
        var result: [Chunk] = []
        var text = ""
        var digits = ""
        func flushText() {
            if !text.isEmpty { result.append(.text(text)); text = "" }
        }
        func flushDigits() {
            if !digits.isEmpty { result.append(.number(digits)); digits = "" }
        }
        for character in key {
            if character.isASCII && character.isNumber {
                flushText()
                digits.append(character)
            } else {
                flushDigits()
                text.append(character)
            }
        }
        flushText()
        flushDigits()
        return result
    }

    private static func sortKey(_ raw: String) -> String {
        var text = ""
        text.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if scalar.value >= 0xFF10 && scalar.value <= 0xFF19 {
                text.append(Character(UnicodeScalar(scalar.value - 0xFF10 + 48)!))
            } else {
                text.append(Character(scalar))
            }
        }
        return replaceChineseNumbers(text.lowercased())
    }

    // 把「第十二话」收成「第12话」，只替换第…话/卷/集，以及带十、百、千、万的数字串。
    private static func replaceChineseNumbers(_ source: String) -> String {
        let chars = Array(source)
        let numbers: Set<Character> = ["零", "〇", "一", "二", "两", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千", "万"]
        let tails: Set<Character> = ["话", "話", "卷", "集", "回", "章"]
        var output = ""
        var index = 0
        while index < chars.count {
            if numbers.contains(chars[index]) {
                var end = index
                while end < chars.count && numbers.contains(chars[end]) { end += 1 }
                let run = String(chars[index..<end])
                let afterChapter = index > 0 && chars[index - 1] == "第"
                let beforeTail = end < chars.count && tails.contains(chars[end])
                let hasUnit = run.contains { "十百千万".contains($0) }
                if (afterChapter || beforeTail || hasUnit), let value = parseChinese(run) {
                    output.append(String(value))
                    index = end
                    continue
                }
            }
            output.append(chars[index])
            index += 1
        }
        return output
    }

    private static func parseChinese(_ run: String) -> Int? {
        let digits: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        var total = 0
        var section = 0
        var current = 0
        var saw = false
        for character in run {
            if let digit = digits[character] {
                current = digit
                saw = true
                continue
            }
            let unit: Int
            switch character {
            case "十": unit = 10
            case "百": unit = 100
            case "千": unit = 1000
            case "万": unit = 10_000
            default: return nil
            }
            saw = true
            if unit == 10_000 {
                total += (section + max(current, 1)) * unit
                section = 0
                current = 0
            } else {
                section += max(current, 1) * unit
                current = 0
            }
        }
        guard saw else { return nil }
        return total + section + current
    }
}
