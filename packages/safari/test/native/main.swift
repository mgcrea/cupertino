// From packages/safari on macOS, compile with
// swiftc ../../apps/apple/CupertinoSafariExtension/SafariWebExtensionHandler.swift test/native/main.swift -o /tmp/safari-claims
import Foundation

let queue = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: queue) }

for name in [".claimed-old", ".old.tmp"] {
  let file = queue.appendingPathComponent(name)
  try Data("{}".utf8).write(to: file)
  try FileManager.default.setAttributes(
    [.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: file.path)
}
let count = 200
for id in 0..<count {
  let data = try JSONSerialization.data(withJSONObject: ["id": String(id)])
  try data.write(to: queue.appendingPathComponent("\(id).json"))
}

let lock = NSLock()
var claims: [String] = []
DispatchQueue.concurrentPerform(iterations: count * 4) { _ in
  let batch = SafariWebExtensionHandler.claimCommands(
    in: queue, for: "https://example.test", page: nil)
  precondition(batch.count <= 1)
  lock.lock()
  claims.append(contentsOf: batch.compactMap { $0["id"] as? String })
  lock.unlock()
}
precondition(claims.count == count && Set(claims).count == count, "Lost or duplicated commands")
let leftovers = try FileManager.default.contentsOfDirectory(atPath: queue.path)
precondition(leftovers.isEmpty)
print("Claimed all \(count) commands exactly once")
