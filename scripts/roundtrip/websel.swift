import AppKit
import ApplicationServices

// Test helper: works on the frontmost web page of a browser through the Accessibility API.
//   websel select  <bundle-id> <text>   select the paragraph containing <text>
//   websel visible <bundle-id> <text>   exit 0 if that paragraph is inside the visible page area
//   websel title   <bundle-id>          print the front window's title

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func find(_ element: AXUIElement, depth: Int = 0, where matches: (AXUIElement) -> Bool) -> AXUIElement? {
    if depth > 40 { return nil }
    if matches(element) { return element }
    for child in (attribute(element, "AXChildren") as? [AXUIElement]) ?? [] {
        if let found = find(child, depth: depth + 1, where: matches) { return found }
    }
    return nil
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    AXValueGetValue(value as! AXValue, .cgRect, &rect)
    return rect
}

let arguments = CommandLine.arguments
guard arguments.count >= 3,
    let app = NSRunningApplication.runningApplications(withBundleIdentifier: arguments[2]).first
else {
    print("browser not running")
    exit(2)
}
let appElement = AXUIElementCreateApplication(app.processIdentifier)
guard let windowValue = attribute(appElement, "AXFocusedWindow") ?? (attribute(appElement, "AXWindows") as? [AXUIElement])?.first
else {
    print("no window")
    exit(2)
}
let window = windowValue as! AXUIElement
if arguments[1] == "title" {
    print(attribute(window, "AXTitle") as? String ?? "")
    exit(0)
}
guard arguments.count >= 4,
    let webArea = find(window, where: { attribute($0, "AXRole") as? String == "AXWebArea" })
else {
    print("no web page found")
    exit(2)
}
let text = arguments[3]
// The paragraph is a group whose static-text children together hold the sentence.
func content(_ element: AXUIElement) -> String {
    if let value = attribute(element, "AXValue") as? String, attribute(element, "AXRole") as? String == "AXStaticText" {
        return value
    }
    return ((attribute(element, "AXChildren") as? [AXUIElement]) ?? []).map(content).joined()
}
var paragraph: AXUIElement?
_ = find(webArea, where: { element in
    let role = attribute(element, "AXRole") as? String
    guard role == "AXGroup" || role == "AXStaticText" else { return false }
    let children = (attribute(element, "AXChildren") as? [AXUIElement]) ?? []
    // The innermost element that still contains the whole text.
    if content(element).contains(text), !children.contains(where: { content($0).contains(text) }) {
        paragraph = element
        return true
    }
    return false
})
guard let paragraph else {
    print("text not found on page")
    exit(3)
}
switch arguments[1] {
case "select":
    var range: AnyObject?
    let made = AXUIElementCopyParameterizedAttributeValue(
        webArea, "AXTextMarkerRangeForUIElement" as CFString, paragraph, &range)
    guard made == .success, let range else {
        print("could not build a range (\(made.rawValue))")
        exit(4)
    }
    let set = AXUIElementSetAttributeValue(webArea, "AXSelectedTextMarkerRange" as CFString, range)
    usleep(300_000)
    var selected: AnyObject?
    if let now = attribute(webArea, "AXSelectedTextMarkerRange") {
        AXUIElementCopyParameterizedAttributeValue(webArea, "AXStringForTextMarkerRange" as CFString, now, &selected)
    }
    let selectedText = selected as? String ?? ""
    print("selected: \(selectedText)")
    exit(set == .success && selectedText.contains(text) ? 0 : 5)
case "visible":
    guard let target = frame(paragraph), let page = frame(webArea), let windowFrame = frame(window) else { exit(6) }
    let viewport = page.intersection(windowFrame)
    let inside = viewport.contains(target)
    print("paragraph \(target) viewport \(viewport) inside=\(inside)")
    exit(inside ? 0 : 1)
default:
    exit(2)
}
