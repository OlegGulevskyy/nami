import Foundation
import Testing
@testable import NamiStudio

struct StageWaveformTests {
    @Test func dotsShrinkWithTheStageAndStayInside() {
        #expect(StageWaveField.grid(width: 1080, height: 230).gap == 9.5)
        #expect(StageWaveField.grid(width: 360, height: 42).gap == 5)
        #expect(StageWaveField.grid(width: 600, height: 133).gap == 7)
        let rows = StageWaveField.grid(width: 1080, height: 230).rows
        #expect(rows % 2 == 1)

        var field = StageWaveField(random: { 0.5 })
        let size = CGSize(width: 1080, height: 230)
        var dots: [StageWaveField.Dot] = []
        for _ in 0..<120 { dots = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0, pointer: nil, pointerIdle: .infinity) }
        #expect(!dots.isEmpty)
        #expect(dots.allSatisfy { $0.x >= 0 && $0.x <= 1080 && $0.y >= 0 && $0.y <= 230 })
        #expect(dots.allSatisfy { abs($0.radius - 9.5 * 0.25) < 0.001 || $0.radius > 0 })
        // Dots fade toward the left and right edges.
        let edge = dots.filter { $0.x < 30 }.map(\.alpha).max() ?? 0
        let middle = dots.filter { abs($0.x - 540) < 30 }.map(\.alpha).max() ?? 0
        #expect(edge < middle)
    }

    @Test func statesCrossfadeInsteadOfSwitching() {
        var field = StageWaveField(random: { 0.5 })
        let size = CGSize(width: 800, height: 200)
        _ = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0, pointer: nil, pointerIdle: .infinity)
        field.set(.listening)
        _ = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0.5, pointer: nil, pointerIdle: .infinity)
        #expect(field.listening > 0 && field.listening < 0.2)
        #expect(field.idle > 0.8)
        for _ in 0..<180 { _ = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0.5, pointer: nil, pointerIdle: .infinity) }
        #expect(field.listening > 0.99 && field.idle < 0.01)
        field.set(.thinking)
        for _ in 0..<180 { _ = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0, pointer: nil, pointerIdle: .infinity) }
        #expect(field.thinking > 0.99)
        field.settle()
        #expect(field.thinking == 1 && field.listening == 0 && field.idle == 0)
    }

    @Test func pointerCreatureWakesOnlyWhileIdleAndRestsAfterThePointerStops() {
        var field = StageWaveField(random: { 0.5 })
        let size = CGSize(width: 800, height: 200)
        let near = CGPoint(x: 400, y: 100)
        for _ in 0..<30 { _ = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0, pointer: near, pointerIdle: 0.1) }
        #expect(field.attention > 0.8)
        #expect(!field.isQuiet)
        for _ in 0..<120 { _ = field.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0, pointer: near, pointerIdle: 2) }
        #expect(field.attention < 0.5)
        var far = StageWaveField(random: { 0.5 })
        for _ in 0..<30 { _ = far.frame(dt: 1.0 / 60, size: size, progress: 0, level: 0, pointer: CGPoint(x: 400, y: 600), pointerIdle: 0) }
        #expect(far.attention == 0)
    }
}
