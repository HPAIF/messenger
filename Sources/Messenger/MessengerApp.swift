import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") {
            exit(SelfTest.runBlocking())
        }
        // Developer check: `--render-markdown <file.md> <out.png>` draws a message to an image.
        if let i = CommandLine.arguments.firstIndex(of: "--render-markdown"), CommandLine.arguments.count > i + 2 {
            MainActor.assumeIsolated {
                let source = (try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8)) ?? ""
                // Laid out like a chat bubble with a message below it, so overlaps show.
                let content = VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        MarkdownView(text: source)
                            .padding(10)
                            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        Spacer(minLength: 40)
                    }
                    Text("Next message").padding(10).background(Color.red.opacity(0.5))
                }
                .padding(16).frame(width: 900).background(Color.white).environment(\.colorScheme, .light)
                // The window's minimum width comes from the content's minimum: it must stay small.
                for (label, width) in [("minimum", CGFloat(0)), ("ideal", nil as CGFloat?)] {
                    let probe = ImageRenderer(content: MarkdownView(text: source))
                    probe.proposedSize = ProposedViewSize(width: width, height: nil)
                    print("\(label) width: \(Int(probe.nsImage?.size.width ?? -1))")
                }
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
                }
            }
            exit(0)
        }
        MessengerApp.main()
    }
}

struct MessengerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("HPAIF Messenger") {
            ContentView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Group Chat…") { model.showingNewGroup = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // When started with `swift run` there is no app bundle: make it a regular app
        // with a Dock icon and bring its window to the front.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
