// mac-tidy's notifier: posts a notification as "mac-tidy" and opens the report when one is clicked.
//   mac-tidy --notify <title> <body>   post one (asks for permission the first time)
//   mac-tidy --status                  print notification permission: allowed, denied or not asked
//   mac-tidy://claude?run=<ts>&item=<n|all>   from the report: open Claude in a terminal on a recommendation
import Cocoa
import UserNotifications

let support = NSString(string: "~/Library/Application Support/mac-tidy").expandingTildeInPath
let args = CommandLine.arguments

func record(_ s: String) { try? s.write(toFile: support + "/status", atomically: true, encoding: .utf8) }

final class Notifier: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let center = UNUserNotificationCenter.current()

    func applicationDidFinishLaunching(_ note: Notification) {
        center.delegate = self
        if let i = args.firstIndex(of: "--notify"), args.count > i + 1 {
            post(title: args[i + 1], body: args.count > i + 2 ? args[i + 2] : "")
        } else if args.contains("--status") {
            center.getNotificationSettings { s in
                let style: String
                switch s.alertStyle { case .banner: style = "banners"; case .alert: style = "alerts"; default: style = "no pop-ups (Notification Center only)" }
                let answer: String
                switch s.authorizationStatus {
                case .authorized, .provisional: answer = "allowed, \(style)"
                case .denied: answer = "denied"
                default: answer = "not asked"
                }
                print(answer)
                try? answer.write(toFile: support + "/permission", atomically: true, encoding: .utf8)
                exit(0)
            }
        } else {
            // Launched by a click on a notification: the response arrives through the delegate.
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(0) }
        }
    }

    // Only a run time, an item number and the report's token come through the link; the prompt is built from
    // mac-tidy's own records, so no web page can put words in Claude's mouth this way.
    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls where u.scheme == "mac-tidy" && u.host == "claude" {
            let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let item = q.first { $0.name == "item" }?.value ?? "all"
            let run = q.first { $0.name == "run" }?.value ?? ""
            let token = q.first { $0.name == "t" }?.value ?? ""
            guard item == "all" || Int(item) != nil, run.allSatisfy({ $0.isNumber || "-:T+".contains($0) }),
                  !token.isEmpty, token.allSatisfy({ $0.isHexDigit }) else { continue }
            runRepo(["claude-open", item, run, token])
        }
        exit(0)
    }

    func runRepo(_ a: [String]) {
        let repo = (try? String(contentsOfFile: support + "/repo", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [repo + "/mac-tidy.sh"] + a
        try? p.run()
        p.waitUntilExit()
    }

    func post(title: String, body: String) {
        // Never hang a run waiting on the permission prompt.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { record("timed out waiting for permission"); exit(4) }
        center.requestAuthorization(options: [.alert, .sound]) { ok, err in
            guard ok else { record("denied" + (err.map { ": \($0.localizedDescription)" } ?? "")); exit(2) }
            let c = UNMutableNotificationContent()
            c.title = title
            c.subtitle = "Click for details"
            c.body = body
            self.center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { e in
                record(e == nil ? "sent" : "error: \(e!.localizedDescription)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(e == nil ? 0 : 3) }
            }
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let repo = (try? String(contentsOfFile: support + "/repo", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [repo + "/mac-tidy.sh", "report"]
        try? p.run()
        done()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }
}

let app = NSApplication.shared
let delegate = Notifier()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
