// CI only: switches the hosted Mac to a Retina mode before the README screenshots, if it has one.
import CoreGraphics
import Foundation

guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil else {
    fatalError("This changes display settings. It is only meant for CI.")
}
let display = CGMainDisplayID()
let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
let modes = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
print("modes:", Set(modes.map { "\($0.width)x\($0.height)@\($0.pixelWidth / max($0.width, 1))x" }).sorted().joined(separator: " "))

let retina = modes.filter { $0.pixelWidth == 2 * $0.width && $0.width >= 1100 && $0.height >= 760 }
guard let mode = retina.min(by: { $0.width < $1.width }) else {
    print("no Retina mode, keeping the current one")
    exit(0)
}
var config: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&config)
CGConfigureDisplayWithDisplayMode(config, display, mode, nil)
let result = CGCompleteDisplayConfiguration(config, .forSession)
print("switched to \(mode.width)x\(mode.height)@2x, result \(result.rawValue)")
