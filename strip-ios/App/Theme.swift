import SwiftUI
import UIKit

/// Strip's look: warm paper, black ink, one signal-orange accent, rounded type, soft cards.
extension UIColor {
    static let stripPaper = UIColor(red: 0.957, green: 0.945, blue: 0.918, alpha: 1)   // #F4F1EA
    static let stripInk = UIColor(red: 0.078, green: 0.078, blue: 0.078, alpha: 1)     // #141414
    static let stripSignal = UIColor(red: 1.0, green: 0.353, blue: 0.122, alpha: 1)    // #FF5A1F
    static let stripGo = UIColor(red: 0.18, green: 0.75, blue: 0.42, alpha: 1)
}

extension UIFont {
    static func rounded(_ size: CGFloat, _ weight: UIFont.Weight = .semibold) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}

enum Theme {
    static let paper = Color(UIColor.stripPaper)
    static let ink = Color(UIColor.stripInk)
    static let signal = Color(UIColor.stripSignal)
    static let go = Color(UIColor.stripGo)
    static let muted = Color(UIColor.stripInk).opacity(0.5)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white))
            .shadow(color: .black.opacity(0.05), radius: 12, y: 4)
    }
}

extension View {
    func card() -> some View { modifier(CardStyle()) }
}

/// A key that flashes orange while pressed.
struct KeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? Color.white : Theme.ink)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(configuration.isPressed ? Theme.signal : Color.white))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
