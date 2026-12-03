import Foundation

/// Real, local PCM inputs keep tests independent of production acceptance of missing paths.
enum SyntheticAudioFixture {
    static func make(in directory: URL? = nil, name: String = "fixture.wav") throws -> URL {
        let root = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("echo-audio-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(name)
        var data = Data("RIFF".utf8)
        func word(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func short(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        word(356); data.append(Data("WAVEfmt ".utf8)); word(16); short(1); short(1)
        word(16_000); word(32_000); short(2); short(16)
        data.append(Data("data".utf8)); word(320); data.append(Data(repeating: 0, count: 320))
        try data.write(to: url)
        return url
    }
}
