import Foundation
// Sends commands to a debug build started with DOTO_DRIVE=1. See DebugDriver.swift for the commands.
// Usage: drive "pointer 4071.5 -8500; sleep 0.3; status open"
for step in CommandLine.arguments.dropFirst().joined(separator: " ").split(separator: ";") {
  let t = step.trimmingCharacters(in: .whitespaces)
  if t.hasPrefix("sleep ") { Thread.sleep(forTimeInterval: Double(t.dropFirst(6))!); continue }
  DistributedNotificationCenter.default().postNotificationName(.init("doto.drive"), object: t, userInfo: nil, deliverImmediately: true)
}
Thread.sleep(forTimeInterval: 0.05)
