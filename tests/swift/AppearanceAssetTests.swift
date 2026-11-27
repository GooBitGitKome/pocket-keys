import Foundation
import XCTest
@testable import VirtualKeyboardCore

final class AppearanceAssetTests: XCTestCase {
    private var assets: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("apps/ios/pocket-keys/Assets.xcassets")
    }

    private func object(_ name: String) throws -> [String: Any] {
        let url = assets.appendingPathComponent("\(name).colorset/Contents.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func color(_ name: String, dark: Bool) throws -> [Double] {
        let entries = try XCTUnwrap(object("PK\(name)")["colors"] as? [[String: Any]])
        let entry = try XCTUnwrap(entries.first { ($0["appearances"] != nil) == dark })
        let value = try XCTUnwrap(entry["color"] as? [String: Any])
        XCTAssertEqual(value["color-space"] as? String, "srgb")
        let components = try XCTUnwrap(value["components"] as? [String: String])
        XCTAssertEqual(Double(components["alpha"] ?? ""), 1)
        return try ["red", "green", "blue"].map { try XCTUnwrap(Double(components[$0] ?? "")) }
    }

    private func luminance(_ rgb: [Double]) -> Double {
        let channels = rgb.map { value in
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return zip(channels, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
    }

    private func contrast(_ a: [Double], _ b: [Double]) -> Double {
        let values = [luminance(a), luminance(b)].sorted()
        return (values[1] + 0.05) / (values[0] + 0.05)
    }

    func testReadableForegroundAndBoundaries() throws {
        var readable = [String]()
        for foreground in ["Text", "Secondary"] {
            for background in ["Canvas", "Surface", "Control"] {
                readable.append("\(foreground):\(background)")
            }
        }
        readable += ["OnAction:Action", "OnAction:Pressed", "OnSelection:Selection",
                     "OnDisabled:Disabled", "Secondary:Disabled", "Text:SecondaryAction",
                     "Secondary:SecondaryAction", "OnSuccess:Success", "OnWarning:Warning",
                     "OnError:Error", "OnError:Canvas", "OnError:Surface", "OnSuccess:Canvas",
                     "OnWarning:Canvas", "OnWarning:Surface"]
        let enhanced = ["Text:Canvas", "Text:Surface", "OnAction:Action", "OnAction:Pressed"]
        let boundaries = ["Border:Canvas", "Border:Control", "Border:Disabled",
                          "Border:SecondaryAction", "Marker:Selection", "Focus:Canvas",
                          "Focus:Surface", "Action:Canvas", "Action:Surface"]
        for dark in [false, true] {
            for pair in readable + boundaries {
                let parts = pair.split(separator: ":").map(String.init)
                let ratio = try contrast(color(parts[0], dark: dark), color(parts[1], dark: dark))
                let minimum = enhanced.contains(pair) ? 7.0 : (boundaries.contains(pair) ? 3.0 : 4.5)
                XCTAssertGreaterThanOrEqual(ratio, minimum, "\(pair), dark=\(dark)")
            }
        }
    }

    func testSystemTintUsesActionAsset() throws {
        let accent = try Data(contentsOf: assets.appendingPathComponent("AccentColor.colorset/Contents.json"))
        let action = try Data(contentsOf: assets.appendingPathComponent("PKAction.colorset/Contents.json"))
        XCTAssertEqual(accent, action)
    }
}
