import Foundation
import AppKit
import HoursKit

// Runs the checks in HoursKit/SelfCheck.swift and exits non-zero on failure,
// so it can be run by hand after a change.
//
//   swift run hours-check              the checks
//   swift run hours-check --rehearse STORE  first sync, on a copy of a real store
//   swift run hours-check --shots DIR  render the panel and a sample timesheet

let args = CommandLine.arguments

if args.contains("--shots") {
    // ImageRenderer needs AppKit up, but this must not become a visible app.
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)

    let index = args.firstIndex(of: "--shots")!
    let target = args.count > index + 1
        ? URL(fileURLWithPath: args[index + 1])
        : FileManager.default.temporaryDirectory.appendingPathComponent("hours-shots")

    do {
        let written = try await MainActor.run { try Shots.render(to: target) }
        for url in written { print(url.path) }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("render failed: \(error)\n".utf8))
        exit(1)
    }
}

if args.contains("--cloud") {
    let code = args.firstIndex(of: "--code").map { args[$0 + 1] } ?? "HR-REPLACE-ME"
    let keep = args.contains("--keep-account")
    let result = await MainActor.run { Task { await CloudCheck.run(inviteCode: code, keepAccount: keep) } }
    let a = await result.value
    let result2 = await MainActor.run { Task { await CloudCheck.passwordFlow(inviteCode: code) } }
    let b = await result2.value
    exit(Int32(a + b))
}

if let i = args.firstIndex(of: "--rehearse"), args.count > i + 1 {
    exit(Int32(await MainActor.run { SelfCheck.rehearse(copyOf: args[i + 1]) }))
}

// Same as pressing "Move it to …, Monday" in the app. Only with Hours closed.
if let i = args.firstIndex(of: "--bring-over"), args.count > i + 4 {
    exit(Int32(await MainActor.run { SelfCheck.bringOver(store: args[i + 1], day: args[i + 2], from: args[i + 3], to: args[i + 4]) }))
}

exit(Int32(SelfCheck.run()))
