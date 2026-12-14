import Foundation
import QuartzCore
import RoostKit

struct Options {
    var host = "127.0.0.1"
    var port: UInt16 = 5900
    var user = NSUserName()
    var path = "vnc"
    var clicks = 40
    var idle = 10.0
    var out: String?
    var note = ""
    var size = (width: 1180, height: 820)
    var scale = 2.0
    var testServer = false
    var pipelined = true

    init(_ arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let flag = it.next() {
            let value = it.next() ?? ""
            switch flag {
            case "--host": host = value
            case "--port": port = UInt16(value) ?? port
            case "--user": user = value
            case "--path": path = value
            case "--clicks": clicks = Int(value) ?? clicks
            case "--idle": idle = Double(value) ?? idle
            case "--out": out = value
            case "--note": note = value
            case "--scale": scale = Double(value) ?? scale
            case "--test-server": testServer = value == "1"
            case "--pipelined": pipelined = value == "1"
            case "--size":
                let parts = value.split(separator: "x").compactMap { Int($0) }
                if parts.count == 2 { size = (parts[0], parts[1]) }
            default: FileHandle.standardError.write(Data("unknown flag \(flag)\n".utf8))
            }
        }
    }
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("[\(String(format: "%.3f", CACurrentMediaTime()))] \(message)\n".utf8))
}

func password(_ options: Options) -> String {
    if options.testServer,
        let data = FileManager.default.contents(atPath: "tools/test-credentials.json"),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: String]
    {
        return json["password"] ?? ""
    }
    return readLine(strippingNewline: true) ?? ""
}

func username(_ options: Options) -> String {
    guard options.testServer, let data = FileManager.default.contents(atPath: "tools/test-credentials.json"),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: String]
    else { return options.user }
    return json["username"] ?? options.user
}

let options = Options(CommandLine.arguments)
let credentials = RFBCredentials(username: username(options), password: password(options))
let display = try RemoteDisplay()
let probe = PatternProbe()
display.attachProbe(probe)

let flusher = Task(priority: .high) {
    while !Task.isCancelled {
        display.flush()
        try? await Task.sleep(for: .milliseconds(8))
    }
}

let report: BenchReport?
switch options.path {
case "hp":
    let session = try HPSession(
        host: options.host, port: options.port, credentials: credentials, logicalWidth: options.size.width,
        logicalHeight: options.size.height, scale: options.scale, display: display)
    try await session.start()
    let drain = Task {
        for await event in session.events {
            if case .disconnected(let reason) = event { log("disconnected \(reason ?? "")") }
        }
    }
    let pictures = Task { for await _ in session.pictures {} }
    report = await BenchRunner.run(
        probe: probe, path: "hp", note: options.note, clicks: options.clicks, idleSeconds: options.idle,
        input: BenchInput(
            press: { await session.press(.left, at: $0) }, release: { await session.release(.left, at: $0) }),
        log: log)
    await session.stop()
    drain.cancel()
    pictures.cancel()
default:
    let session = RFBSession(
        host: options.host, port: options.port, credentials: credentials, display: display,
        pipelined: options.pipelined)
    try await session.start()
    let drain = Task {
        for await event in session.events {
            if case .disconnected(let reason) = event { log("disconnected \(reason ?? "")") }
        }
    }
    report = await BenchRunner.run(
        probe: probe, path: "vnc", note: options.note, clicks: options.clicks, idleSeconds: options.idle,
        input: BenchInput(
            press: { await session.press(.left, at: $0) }, release: { await session.release(.left, at: $0) }),
        log: log)
    await session.stop()
    drain.cancel()
}
flusher.cancel()

guard let report else {
    log("no report")
    exit(1)
}
print(report.summary)
if let out = options.out {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(report).write(to: URL(fileURLWithPath: out))
}
