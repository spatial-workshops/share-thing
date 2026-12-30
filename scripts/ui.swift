// Finds and uses what is on the screen, for smoke-test.sh. Needs permission to control the computer (Accessibility).
//
//   ui find PID TEXT    waits until the app shows TEXT
//   ui click PID TEXT   clicks on it
//   ui hover PID TEXT   moves the pointer onto it, and prints the pointer's shape
//   ui dump PID         prints everything that the app shows
import AppKit
import ApplicationServices

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func texts(_ element: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue"].compactMap { attribute(element, $0) as? String }.filter { !$0.isEmpty }
}

func frame(_ element: AXUIElement) -> CGRect {
    var (origin, size) = (CGPoint.zero, CGSize.zero)
    if let value = attribute(element, "AXPosition") { AXValueGetValue(value as! AXValue, .cgPoint, &origin) }
    if let value = attribute(element, "AXSize") { AXValueGetValue(value as! AXValue, .cgSize, &size) }
    return CGRect(origin: origin, size: size)
}

func visit(_ element: AXUIElement, depth: Int = 0, _ body: (AXUIElement, Int) -> Bool) -> Bool {
    if body(element, depth) { return true }
    guard depth < 40 else { return false }
    let children = (attribute(element, "AXChildren") as? [AXUIElement] ?? [])
        + (depth == 0 ? attribute(element, "AXWindows") as? [AXUIElement] ?? [] : [])
    return children.contains { visit($0, depth: depth + 1, body) }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func move(to point: CGPoint) {
    // In steps, as a hand would.
    for step in 0...10 {
        let place = CGPoint(x: point.x - CGFloat(10 - step), y: point.y)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(20_000)
    }
    usleep(700_000)
}

/// The name of the shape that the pointer has now.
@MainActor func pointer() -> String {
    guard let current = NSCursor.currentSystem else { return "unknown" }
    let known: [(String, NSCursor)] = [("hand", .pointingHand), ("arrow", .arrow), ("text", .iBeam)]
    return known.first { $0.1.hotSpot == current.hotSpot && $0.1.image.size == current.image.size }?.0
        ?? "other \(current.hotSpot) \(current.image.size), not \(known.map { "\($0.0) \($0.1.hotSpot) \($0.1.image.size)" })"
}

let arguments = CommandLine.arguments
guard arguments.count >= 3, let pid = pid_t(arguments[2]) else { fail("usage: ui find|click|hover|dump PID [TEXT]") }
_ = NSApplication.shared
let app = AXUIElementCreateApplication(pid)

if arguments[1] == "dump" {
    _ = visit(app) { element, depth in
        let role = attribute(element, "AXRole") as? String ?? "?"
        print(String(repeating: " ", count: depth), role, texts(element), frame(element))
        return false
    }
    exit(0)
}

guard arguments.count == 4 else { fail("Which text?") }
var place: CGRect?
for _ in 0..<40 {
    _ = visit(app) { element, _ in
        guard texts(element).contains(where: { $0.contains(arguments[3]) }), !frame(element).isEmpty else { return false }
        place = frame(element)
        return true
    }
    if place != nil { break }
    usleep(500_000)
}
guard let place else { fail("Nothing says \"\(arguments[3])\".") }

switch arguments[1] {
case "find":
    print(place)
case "hover":
    move(to: CGPoint(x: place.midX, y: place.midY))
    print(pointer())
case "click":
    let point = CGPoint(x: place.midX, y: place.midY)
    move(to: point)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(100_000)
    }
default:
    fail("Unknown command.")
}
