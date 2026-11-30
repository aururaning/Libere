import SwiftUI

enum Motion {
    static let snappy = Animation.snappy(duration: 0.24, extraBounce: 0.04)
    static let gentle = Animation.easeOut(duration: 0.16)

    static func animation(_ base: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : base
    }

    static func perform(_ base: Animation = snappy, reduceMotion: Bool, _ body: () -> Void) {
        if reduceMotion {
            body()
        } else {
            withAnimation(base, body)
        }
    }
}
