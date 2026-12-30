import SwiftUI

enum KRWTheme {
    static let background = Color(red: 0.043, green: 0.051, blue: 0.071)
    static let card = Color(red: 0.10, green: 0.115, blue: 0.15)
    static let cardStroke = Color.white.opacity(0.08)
    static let inset = Color.black.opacity(0.30)
    static let accent = Color.cyan
    static let success = Color.green
    static let warning = Color.orange
    static let danger = Color.red
    static let muted = Color.secondary
    static let mono = Font.system(size: 11, design: .monospaced)
    static let monoSmall = Font.system(size: 10, design: .monospaced)
}

extension View {
    func krwCard() -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(KRWTheme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(KRWTheme.cardStroke, lineWidth: 1)
            )
    }

    func krwInsetBox() -> some View {
        self
            .padding(10)
            .background(KRWTheme.inset)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
