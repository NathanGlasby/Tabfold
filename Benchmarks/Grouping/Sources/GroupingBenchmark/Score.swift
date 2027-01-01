import Foundation

struct Score: Codable, Equatable {
    let correct: Int
    let wrong: Int
    let missed: Int
    let precision: Double?
    let recall: Double?
    var exact: Bool { wrong == 0 && missed == 0 }

    private static func pairs(_ groups: [[Int]], ignoring free: Set<Int>) -> Set<[Int]> {
        var result = Set<[Int]>()
        for group in groups {
            let sorted = group.filter { !free.contains($0) }.sorted()
            // An addition to an existing group scores only its link to that destination.
            if let target = sorted.first, target < 0 {
                for tab in sorted.dropFirst() { result.insert([target, tab]) }
                continue
            }
            for (index, first) in sorted.enumerated() {
                for second in sorted.dropFirst(index + 1) { result.insert([first, second]) }
            }
        }
        return result
    }

    init(expected: [[Int]], predicted: [[Int]], ignoring free: Set<Int> = []) {
        let truth = Self.pairs(expected, ignoring: free)
        let found = Self.pairs(predicted, ignoring: free)
        let matches = truth.intersection(found).count
        self.init(correct: matches, wrong: found.count - matches, missed: truth.count - matches)
    }

    init(summing scores: [Score]) {
        self.init(correct: scores.reduce(0) { $0 + $1.correct },
                  wrong: scores.reduce(0) { $0 + $1.wrong },
                  missed: scores.reduce(0) { $0 + $1.missed })
    }

    private init(correct: Int, wrong: Int, missed: Int) {
        self.correct = correct
        self.wrong = wrong
        self.missed = missed
        precision = correct + wrong > 0 ? Double(correct) / Double(correct + wrong) : nil
        recall = correct + missed > 0 ? Double(correct) / Double(correct + missed) : nil
    }
}
