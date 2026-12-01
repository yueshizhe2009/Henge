import SwiftUI
import UIKit

/// What a running Mac shares with this device: the Shared folder in Files, and the clipboard. The Mac mounts
/// the folder and follows the clipboard through a small helper (host/share.c, tools/henge-agent.m).
enum Sharing {
    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Shared", isDirectory: true)
    }

    static let setUpCommand = "curl -s http://10.0.2.4/.henge/install | sh"
    /// Less background work and drawing in macOS (host/share.c, lighten_script), and back.
    static let lightenCommand = "curl -s http://10.0.2.4/.henge/lighten | sh"
    static let unlightenCommand = "curl -s http://10.0.2.4/.henge/unlighten | sh"

    /// Before a Mac starts.
    static func prepare() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The app's log in the folder too, so the Mac (and whoever reads its share) sees it as it is written: a hard
        // link to the same file in Documents, nothing copied. henge-prev.log, the run before (a crash's log), likewise.
        // Linked again at every start, since each launch begins a new henge.log (HengeLog.start).
        let logs = HengeLog.logFileURL.deletingLastPathComponent()
        for name in ["henge.log", "henge-prev.log"] {
            let source = logs.appendingPathComponent(name), link = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: link)
            if FileManager.default.fileExists(atPath: source.path) {
                do { try FileManager.default.linkItem(at: source, to: link) }
                catch { HengeLog.log("share", "\(name) not linked into the shared folder: \(error.localizedDescription)") }
            }
        }
        // A Unix socket's path can't be long, so the short temporary folder.
        let socket = (NSTemporaryDirectory() as NSString).appendingPathComponent("s.sock")
        henge_vm_share(folder.path, socket, Bundle.main.path(forResource: "henge-agent", ofType: "gz"))
    }

    /// The helper asks the server for news at most 25 s apart.
    static var helperRunning: Bool {
        let seen = henge_share_agent_seen()
        return seen >= 0 && seen < 40
    }

    /// What is copied on the Mac is copied here too. The other way needs the system's paste button: iOS
    /// asks for permission whenever an app reads the clipboard on its own.
    static func followMacClipboard() async {
        while !Task.isCancelled {
            if let text = henge_share_take_clipboard() {
                UIPasteboard.general.string = String(cString: text)
                free(text)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Text from this device, pasted at the Mac's cursor. Without the helper it is typed, as far as the keyboard can.
    static func paste(_ text: String) {
        Task { @MainActor in
            if helperRunning {
                let seq = henge_share_set_clipboard(text)
                // Wait until the helper has actually taken it, not a fixed guess: after
                // a dropped connection (a resume, a network flap) the helper used to
                // sleep 5 s, and Cmd-V landed while the Mac still had the old clipboard.
                // Every 50 ms checks the server's delivery counter; past 3 s, paste anyway.
                var delivered = false
                for _ in 0..<60 {
                    if henge_share_clipboard_delivered(seq) != 0 { delivered = true; break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if !delivered { HengeLog.log("share", "clipboard \(seq) not fetched by the helper in 3 s; pasting anyway") }
                // The helper puts it on the Mac's pasteboard on its main queue, after the read.
                try? await Task.sleep(nanoseconds: 150_000_000)
                Keys.chord(Keys.command, "v")
            } else {
                await Keys.typeSlowly(text)
            }
        }
    }

    /// Types the set up command at the Mac's cursor, and stops there: the person using the Mac presses Return.
    /// Henge can't see what has the keyboard, so it must not submit anything by itself. Opening Terminal for them
    /// through Spotlight was tried: when Spotlight was slow the text went to a web search, and it could as easily
    /// have gone to a chat.
    static func typeSetUpCommand() async {
        await Keys.typeSlowly(setUpCommand)
    }
}
