import Foundation

/// The process that draws formulas and diagrams for the Markdown preview. See `DrawingService`.
final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // A build signed without its entitlements would draw with all of the user's access.
        guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil else { return false }
        connection.exportedInterface = NSXPCInterface(with: DrawingService.self)
        connection.exportedObject = Drawer()
        connection.resume()
        return true
    }
}

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
