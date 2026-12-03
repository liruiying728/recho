import Foundation

final class SecurityStubProtocol: URLProtocol {
    static var body = Data()
    static var status = 200
    static var calls = 0
    static var declaredLength: String?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.calls += 1
        var headers = ["Content-Type": "application/json"]
        if let length = Self.declaredLength { headers["Content-Length"] = length }
        let response = HTTPURLResponse(url: request.url!,statusCode:Self.status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
actor Counter { var value = 0; func increment() { value += 1 } }
@main struct Checks {
    static func check(_ condition: @autoclosure () -> Bool, _ name: String) throws {
        guard condition() else { throw NSError(domain:"SecurityHarness",code:1,userInfo:[NSLocalizedDescriptionKey:name]) }
        print("PASS",name)
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL",error); exit(1) }
    }
    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("echo-security-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        func script(_ name: String, _ body: String) throws -> URL {
            let path=root.appendingPathComponent(name);try Data(("#!/bin/sh\n"+body).utf8).write(to:path)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:path.path); return path
        }
        let normal=try script("normal","echo '{\"ok\":true}'\n/bin/sleep 2\n")
        let session=try CodexProcessSession(timeout:2,failure:.refreshFailed,executable:normal)
        var got=false
        for try await line in session.lines { got=line=="{\"ok\":true}";break }
        session.close();try check(got,"bounded_cli_read_success")

        let early=try CodexProcessSession(timeout:2,failure:.refreshFailed,executable:URL(fileURLWithPath:"/usr/bin/true"))
        try await Task.sleep(nanoseconds:50_000_000)
        do {try early.send(["hello":"world"])}catch {}
        early.close();print("PASS cli_early_exit_never_sigpipe")

        let stubborn=try script("stubborn","trap '' TERM\nwhile true; do /bin/sleep 1; done\n")
        let hanging=try CodexProcessSession(timeout:0.1,failure:.refreshFailed,executable:stubborn)
        let begin=Date();var threw=false
        do {for try await _ in hanging.lines {} } catch {threw=true}
        try check(threw && Date().timeIntervalSince(begin)<1,"cli_deadline_even_if_term_ignored")
        try await Task.sleep(nanoseconds:700_000_000)
        try check(!hanging.process.isRunning,"cli_escalates_to_kill")

        let cancellable=try CodexProcessSession(timeout:10,failure:.refreshFailed,executable:stubborn)
        let t=Task { try await withTaskCancellationHandler { for try await _ in cancellable.lines {} } onCancel: { cancellable.cancel() } }
        try await Task.sleep(nanoseconds:20_000_000); let cancelBegin=Date(); t.cancel()
        do {try await t.value}catch {}
        try check(Date().timeIntervalSince(cancelBegin)<1,"cli_cancel_unblocks_stdout_reader")

        let flood=try script("flood","/bin/dd if=/dev/zero bs=1048577 count=1 2>/dev/null | /usr/bin/tr '\\000' x\n/bin/sleep 5\n")
        let flooding=try CodexProcessSession(timeout:4,failure:.refreshFailed,executable:flood)
        let floodBegin=Date();var floodError=false
        do {for try await _ in flooding.lines {} }catch {floodError=true}
        try check(floodError && Date().timeIntervalSince(floodBegin)<3,"cli_rejects_oversized_unterminated_line")

        let coordinator=CodexRefreshCoordinator();let count=Counter()
        let work: @Sendable () async throws -> CodexCredentials = {
            await count.increment(); try await Task.sleep(nanoseconds:100_000_000)
            return CodexCredentials.from(token:"fake",accountID:"test")
        }
        let a=Task {try await coordinator.refresh(operation:work)}
        let b=Task {try await coordinator.refresh(operation:work)}
        try await Task.sleep(nanoseconds:20_000_000);a.cancel()
        var cancelled=false;do {_=try await a.value}catch is CancellationError {cancelled=true}
        let second=try await b.value;let invocations=await count.value
        try check(cancelled && second.accountID=="test" && invocations==1,"refresh_coalesces_with_independent_cancellation")

        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[SecurityStubProtocol.self]
        let client=TranscriptionClient(session:URLSession(configuration:config))
        let multipart=MultipartAudio(audio:Data([1]),filename:"test.wav",contentType:"audio/wav")
        let credentials=CodexCredentials.from(token:"fake",accountID:"test")
        SecurityStubProtocol.body=Data("{\"text\":\"原文 English 123。\\n完整保留。\"}".utf8)
        let value=try await client.request(multipart,credentials:credentials)
        try check(value=="原文 English 123。\n完整保留。","urlprotocol_stream_preserves_exact_text")
        SecurityStubProtocol.body=Data(repeating:0x61,count:TranscriptionClient.maximumResponseBytes+1)
        var oversized=false;do {_=try await client.request(multipart,credentials:credentials)}catch {oversized=true}
        try check(oversized,"http_stream_size_bound_without_content_length")
        SecurityStubProtocol.declaredLength=String(TranscriptionClient.maximumResponseBytes+1)
        SecurityStubProtocol.body=Data("{}".utf8)
        var declared=false;do {_=try await client.request(multipart,credentials:credentials)}catch {declared=true}
        try check(declared,"http_declared_size_bound")
        SecurityStubProtocol.status=403;SecurityStubProtocol.declaredLength=nil
        var denied=false;do {_=try await client.request(multipart,credentials:credentials)}catch {denied=error.localizedDescription==DictationError.service(403).localizedDescription}
        try check(denied,"http_error_body_not_exposed")

        let audio=root.appendingPathComponent("large.wav")
        FileManager.default.createFile(atPath:audio.path,contents:nil)
        let h=try FileHandle(forWritingTo:audio);try h.truncate(atOffset:UInt64(TranscriptionClient.maximumAudioBytes));try h.close()
        var audioBound=false;do {_=try TranscriptionClient.readAudio(audio)}catch {audioBound=true}
        try check(audioBound,"audio_read_hard_limit")
        try check(CodexAuthentication.trustedLoginURL("file:///etc/passwd")==nil && CodexAuthentication.trustedLoginURL("https://auth.openai.com.evil.test")==nil && CodexAuthentication.trustedLoginURL("https://auth.openai.com:9999/")==nil && CodexAuthentication.trustedLoginURL("https://auth.openai.com/") != nil,"login_url_trust_boundary")
        print("ALL SECURITY CHECKS PASSED")
    }
}
