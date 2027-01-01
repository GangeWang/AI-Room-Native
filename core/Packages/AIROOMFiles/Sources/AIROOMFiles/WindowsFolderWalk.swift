#if os(Windows)
import WinSDK

/// Folders nested deeper than this program goes. Trying again does not help.
public struct WindowsFolderTooDeep: Error {}

/// Goes through everything below a folder without using the call stack. What
/// runs in a copy can nest folders deeper than the stack of a thread allows,
/// and an overflow would end the whole program each time the copy is met again.
enum WindowsFolderWalk {
    /// An entry stays open until everything in it is done, so that no folder on
    /// the way can be replaced. This bounds the handles open at the same time.
    /// A deeper tree is refused before the caller has changed anything.
    static let limit = 2_048

    /// `enter` opens an entry and says whether to go into it, never for a link.
    /// `leave` follows after all that is in it. The caller holds `top` open.
    static func visit<Entry>(_ top: [WCHAR], enter: (_ path: [WCHAR], _ name: [WCHAR]) throws -> (entry: Entry, inside: Bool),
                             leave: (Entry) throws -> Void) throws {
        func names(_ folder: [WCHAR]) throws -> [[WCHAR]] { try WindowsTree.names(in: folder).reversed() }
        var open: [(path: [WCHAR], rest: [[WCHAR]], entry: Entry?)] = [(top, try names(top), nil)]
        while !open.isEmpty {
            let last = open.count - 1
            if let name = open[last].rest.popLast() {
                let path = open[last].path + [0x5C] + name
                let (entry, inside) = try enter(path, name)
                if inside {
                    guard open.count < limit else { throw WindowsFolderTooDeep() }
                    open.append((path, try names(path), entry))
                } else {
                    try leave(entry)
                }
            } else if let entry = open.removeLast().entry {
                try leave(entry)
            }
        }
    }
}
#endif
