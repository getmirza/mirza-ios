import UIKit

/// Opens the Mirza app from the keyboard.
///
/// A keyboard has no supported call for this, so it uses what keyboards with a companion
/// app use: the application object found up the responder chain, asked to open the link.
/// The call is made by name because the method is not offered to extensions at build time.
enum OpenApp {
    static func open(_ url: URL, from responder: UIResponder) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var next: UIResponder? = responder
        while let current = next {
            if current is UIApplication, current.responds(to: selector), let method = current.method(for: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                unsafeBitCast(method, to: Open.self)(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            next = current.next
        }
        return false
    }
}
