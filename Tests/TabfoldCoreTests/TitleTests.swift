import Foundation
import Testing
@testable import TabfoldCore

/// Luna and the menu both get titles the way they come out of here. So what belongs to someone has to go,
/// and everything else has to stay readable.
@Suite("Titles")
struct TitleTests {
    @Test func shortTitlesGetExactlyTheSamePrivacyFilter() {
        let words = ["guide", "title", "a", "Go2", "AB12345", "a123456", "X4", "1234567890", "345", "2027", "a000",
                     "Code", "verification", "OTP", "PIN", "Bearer", "BEARER", "AbCdE456", "password", "secret",
                     "abc1234567", "A1AbCdEfGhIjKLMN", "ABABabcABCabcABCABCabcABabcABC", "order", "tab123?",
                     "x@example.test", "hello.example/path", "x:\u{200B}", "09", "１１", "café", "file:///a", "work", "42"]
        for (index, word) in words.enumerated() {
            for (other, tail) in words.enumerated() {
                let separator = [" ", " | ", "=", "-", ",", ":", "   ", ""][(index + other) % 8]
                let title = word + separator + tail
                let full = Privacy.redacted(title).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                #expect(Privacy.trim(title) == String(full.prefix(80)))
            }
        }
    }

    @Test func numbersThatBelongToSomeoneGo() {
        for number in ["+27 82 555 0134", "+27825550134", "082 555 0134", "(021) 555-0134", "+1 (415) 555-0132", "415.555.0132", "0049 30 90 18 20",
                       "+49 (0)30 901820", "030/901820-15", "030 – 90 18 20 15", "+33 6 12 34 56 78", "+45 12 34 56 78", "2026-12-25 082 555 0134",
                       "4111 1111 1111 1111", "4111-1111-1111-1111", "3782 822463 10005", "4111 2019 2020 1234", "2026 2025 2024 1999 1111",
                       "DE89 3704 0044 0532 0130 00", "DE89370400440532013000", "123-45-6789", "800101 5009 087", "A12345678",
                       "114-3941689-8772232", "1Z999AA10123456784", "RR123456785ZA", "2026-1004711", "2001:0db8:85a3:0000:0000:8a2e:0370:7334",
                       "00:1A:2B:3C:4D:5E", "ghp_" + String(repeating: "Ab3", count: 12), "AKIAIOSFODNN7EXAMPLE", "ABCD1-EFGH2-IJKL3-MNOP4-QRST5",
                       "550e8400-e29b-41d4-a716-446655440000", "jane.doe (at) example.com", "jane＠example.com"] {
            #expect(Privacy.trim("About \(number) today") == "About today", "\(number)")
            #expect(Privacy.trim(number).isEmpty, "\(number)")
        }
    }

    /// Four digits alone are a year or a price. Beside one of these words, they open a door.
    @Test func shortCodesGoTooIfTheTitleSaysWhatTheyAre() {
        for (title, rest) in [("Your code is 482 913", "Your code is"), ("Your code is 482-913", "Your code is"), ("4829 is your Uber code", "is your Uber code"),
                              ("G-482913 is your Google verification code", "is your Google verification code"), ("PIN 4711 for the parcel locker", "PIN for the parcel locker"),
                              ("PIN: 47 11", ""), ("Sign in with 7731", "Sign in with"), ("Use 77 31 to log in", "Use to log in"), ("OTP 553 201", "OTP"),
                              ("Verifizierung 553 201", "Verifizierung"), ("Your code is 2026 11", "Your code is"), ("Reset link (token=abc123)", "Reset link (")] {
            #expect(Privacy.trim(title) == rest, "\(title)")
        }
    }

    @Test func everythingElseStays() {
        for title in ["2026-12-25 14:30 meeting notes", "25.12.2026 18:00 Uhr – Weihnachten", "Trip 1.1.2026 – 15.1.2026", "1914-1918 and 1939-1945 compared",
                      "Sales 2023 2024 2025 2026 2027", "2026-12-25T10:15:32+02:00", "Code 2026 conference", "Sign in · 2026 edition", "The Da Vinci Code (2006)",
                      "HTTP status code 404 explained", "What is a PIN code?", "Password managers compared", "Secret Santa 2026 ideas", "Tokenizer: how it works",
                      "CVE-2026-123456 details", "Pull request #12345 · apple/swift", "Fix code signing by dev · Pull Request #4821 · org/repo",
                      "€1.299,00 – Fernseher 65 Zoll", "R 24 999.00 Samsung Fridge", "1,234,567 views on this video", "10 000 steps a day",
                      "RTX 5090 vs RTX 5080 benchmarks", "Samsung WW90T554DAN washing machine manual", "WH-1000XM6 review", "ISO/IEC 27001:2022 explained",
                      "Flight LH 1234 to Munich", "Matthew 5:3-12", "1:18:08 swim, 5:04:41 bike", "50.1109° N, 8.6821° E", "Sudoku 5 3 0 0 7 0 0 0 0",
                      "1. FC Köln – 1. FSV Mainz 05", "std::vector::iterator explained", "What Is My IP Address - IPv4 & IPv6", "and/or: grammar rules",
                      "Rindfleischetikettierungsüberwachungsaufgabenübertragungsgesetz", "self-hosted-continuous-integration-tips", "budget_2026_final_version.xlsx",
                      "applicationDidFinishLaunching(_:) | Apple Developer Documentation", "h264-to-h265-conversion-guide-for-beginners"] {
            #expect(Privacy.trim(title) == title, "\(title)")
        }
    }

    /// Any page can choose its title. Repeated dates once kept the filter busy for hours.
    @Test func noTitleHoldsTabfoldUp() {
        let pieces = ["2026-1.1.2026 ", "1.1.2026 2026-", "2026 ", "1 2 ", "1-", "12345 ", "a.", "ab:", "::", "A1-", "a_token", "\"key\"", "(at)", " at ",
                      "DE89 ", "+49 (0)", "CVE-1 ", "code 1", "é.", "bearer ", "()"]
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            for piece in pieces {
                for end in ["", "x", "é", "1x", "….é"] { _ = Privacy.trim(String(repeating: piece, count: 512).prefix(500) + end) }
            }
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 10) == .success)
    }
}
