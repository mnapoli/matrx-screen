import Foundation

/// The voice state of the Discord app of this Mac, through its local socket (https://docs.discord.com/developers/topics/rpc).
/// Discord only allows it to an application of the developer portal whose owner, or a tester, is the signed-in user.
final class Discord {
    enum Voice: UInt8 { case unknown, off, open, muted, deaf }

    private struct Account: Codable {
        var clientId, clientSecret: String
        var accessToken, refreshToken: String?
        var expires: Date?
    }

    private(set) var voice = Voice.unknown
    private(set) var speaking = false
    var onChange: () -> Void = {}

    private var account: Account?
    private var socket: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var timer: Timer?
    private var user: String?
    private var channel: String?
    private var mute = false, deaf = false, ready = false
    private var refreshing = false
    private var lastProblem = ""
    private var settingUp = false

    private static let scopes = ["rpc", "rpc.voice.read"]
    private static let redirect = "http://localhost"
    private static var file: URL { supportFolder().appendingPathComponent("discord.json") }

    // MARK: Life

    func start() {
        guard timer == nil else { return }
        connect()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.connect() }
        timer?.tolerance = 2
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        disconnect()
    }

    /// Asks for the application, then lets Discord ask the user. Ends the program.
    static func setUp() -> Never {
        let id = ask("Identifiant du client", hidden: false)
        let secret = ask("Clé secrète du client", hidden: true)
        guard !id.isEmpty, id.allSatisfy(\.isNumber), !secret.isEmpty else {
            print("Il faut les deux.")
            exit(1)
        }
        let discord = Discord()
        discord.settingUp = true
        discord.save(Account(clientId: id, clientSecret: secret))
        discord.onChange = {
            guard discord.voice != .unknown else { return }
            print("Connecté à Discord. État : \(discord.voice)")
            exit(0)
        }
        print("Accepte la demande qui s'ouvre dans Discord.")
        discord.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            print("Pas de réponse de Discord. Est-ce que l'app est ouverte ?")
            exit(1)
        }
        RunLoop.main.run()
        exit(1)
    }

    /// In the terminal, or in a window when there is none: started by Claude Code, the secret then never goes through it.
    private static func ask(_ name: String, hidden: Bool) -> String {
        if isatty(0) == 1 {
            if hidden {
                return String(cString: getpass("\(name) (ne s'affiche pas) : ")).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            print("\(name) : ", terminator: "")
            fflush(stdout)
            return (readLine() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell current application to activate", "-e", """
            text returned of (display dialog "Colle ici : \(name)" with title "Clavier et Discord" default answer "" \
            buttons {"Annuler", "OK"} default button 2 cancel button 1\(hidden ? " with hidden answer" : ""))
            """]
        process.standardOutput = output
        guard (try? process.run()) != nil else { return "" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save(_ new: Account) {
        account = new
        guard let data = try? JSONEncoder().encode(new) else { return }
        // Readable by this user only, from its creation
        try? FileManager.default.removeItem(at: Self.file)
        FileManager.default.createFile(atPath: Self.file.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    private func problem(_ text: String) {
        if text != lastProblem {
            lastProblem = text
            log("discord: \(text)")
        }
    }

    // MARK: Socket. Each message: operation and length (4 bytes each, low byte first), then JSON.

    private func connect() {
        guard socket < 0, !refreshing else { return }
        if !settingUp {
            // Read each time: matrx-screen --discord can be run while this one is running
            account = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(Account.self, from: $0) }
        }
        guard let account, account.accessToken != nil || settingUp else {
            problem("not set up, run matrx-screen --discord")
            return
        }
        let folder = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        for i in 0..<10 {
            if open(path: (folder as NSString).appendingPathComponent("discord-ipc-\(i)")) {
                send(operation: 0, ["v": 1, "client_id": account.clientId])
                return
            }
        }
    }

    private func open(path: String) -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

        let file = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0 else { return false }
        var on: Int32 = 1
        setsockopt(file, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(file, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            close(file)
            return false
        }
        socket = file
        buffer = Data()
        let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: .main)
        source.setEventHandler { [weak self] in self?.receive() }
        source.setCancelHandler { close(file) }
        source.resume()
        self.source = source
        return true
    }

    private func disconnect() {
        source?.cancel()
        source = nil
        socket = -1
        (user, channel, ready) = (nil, nil, false)
        update(.unknown, speaking: false)
    }

    private func send(operation: UInt32 = 1, _ message: [String: Any]) {
        guard socket >= 0, let json = try? JSONSerialization.data(withJSONObject: message) else { return }
        var data = Data()
        for number in [operation, UInt32(json.count)] {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(json)
        let sent = data.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, data.count) }
        if sent != data.count {
            disconnect()
        }
    }

    private func command(_ name: String, _ arguments: [String: Any] = [:], event: String? = nil) {
        var message: [String: Any] = ["cmd": name, "args": arguments, "nonce": UUID().uuidString]
        message["evt"] = event
        send(message)
    }

    private func receive() {
        var bytes = [UInt8](repeating: 0, count: 65536)
        let count = read(socket, &bytes, bytes.count)
        guard count > 0 else {
            disconnect() // Discord was closed
            return
        }
        buffer.append(contentsOf: bytes[0..<count])
        while buffer.count >= 8 {
            let header = [UInt8](buffer.prefix(8))
            let number = { (i: Int) in (0..<4).reduce(0) { $0 | Int(header[i + $1]) << (8 * $1) } }
            let (operation, length) = (number(0), number(4))
            guard buffer.count >= 8 + length else { return }
            let json = Data(buffer.dropFirst(8).prefix(length))
            buffer = Data(buffer.dropFirst(8 + length))
            let message = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:]
            switch operation {
            case 1: handle(message)
            case 2:
                problem("refused: \(message["message"] ?? message)")
                disconnect()
                return
            case 3: send(operation: 4, message) // ping
            default: break
            }
        }
    }

    // MARK: Messages

    private func handle(_ message: [String: Any]) {
        let name = message["cmd"] as? String ?? "", event = message["evt"] as? String
        let data = message["data"] as? [String: Any]

        if event == "ERROR" {
            problem("\(name): \(data?["message"] ?? "error")")
            if name == "AUTHENTICATE" {
                refresh()
            } else if settingUp {
                print("Discord a refusé (\(name)) : \(data?["message"] ?? "")")
                exit(1)
            }
            return
        }
        switch (name, event) {
        case ("DISPATCH", "READY"):
            if let token = account?.accessToken, !settingUp {
                if let expires = account?.expires, expires.timeIntervalSinceNow < 86400 {
                    refresh()
                } else {
                    command("AUTHENTICATE", ["access_token": token])
                }
            } else {
                command("AUTHORIZE", ["client_id": account!.clientId, "scopes": Self.scopes])
            }
        case ("AUTHORIZE", _):
            if let code = data?["code"] as? String {
                requestToken(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect])
            }
        case ("AUTHENTICATE", _):
            lastProblem = ""
            log("discord: connected")
            user = (data?["user"] as? [String: Any])?["id"] as? String
            command("SUBSCRIBE", event: "VOICE_SETTINGS_UPDATE")
            command("SUBSCRIBE", event: "VOICE_CHANNEL_SELECT")
            command("GET_VOICE_SETTINGS")
            command("GET_SELECTED_VOICE_CHANNEL")
        case ("GET_VOICE_SETTINGS", _), ("DISPATCH", "VOICE_SETTINGS_UPDATE"):
            mute = data?["mute"] as? Bool ?? mute
            deaf = data?["deaf"] as? Bool ?? deaf
            refreshVoice()
        case ("GET_SELECTED_VOICE_CHANNEL", _):
            ready = true
            follow(data?["id"] as? String)
        case ("DISPATCH", "VOICE_CHANNEL_SELECT"):
            follow(data?["channel_id"] as? String)
        case ("DISPATCH", "SPEAKING_START"), ("DISPATCH", "SPEAKING_STOP"):
            if let user, data?["user_id"] as? String == user {
                update(voice, speaking: event == "SPEAKING_START")
            }
        default:
            break
        }
    }

    private func follow(_ new: String?) {
        if new != channel {
            for event in ["SPEAKING_START", "SPEAKING_STOP"] {
                if let channel {
                    command("UNSUBSCRIBE", ["channel_id": channel], event: event)
                }
                if let new {
                    command("SUBSCRIBE", ["channel_id": new], event: event)
                }
            }
            channel = new
        }
        refreshVoice()
    }

    private func refreshVoice() {
        guard ready else { return }
        let new: Voice = channel == nil ? .off : deaf ? .deaf : mute ? .muted : .open
        update(new, speaking: new == .open && speaking)
    }

    private func update(_ newVoice: Voice, speaking newSpeaking: Bool) {
        guard newVoice != voice || newSpeaking != speaking else { return }
        (voice, speaking) = (newVoice, newSpeaking)
        onChange()
    }

    // MARK: Token

    private func refresh() {
        guard let token = account?.refreshToken else {
            problem("not allowed any more, run matrx-screen --discord")
            return
        }
        requestToken(["grant_type": "refresh_token", "refresh_token": token])
    }

    private func requestToken(_ parameters: [String: String]) {
        guard let account, !refreshing else { return }
        refreshing = true
        var form = URLComponents()
        form.queryItems = (parameters.merging(["client_id": account.clientId, "client_secret": account.clientSecret]) { $1 })
            .map { URLQueryItem(name: $0, value: $1) }
        var request = URLRequest(url: URL(string: "https://discord.com/api/oauth2/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // A + would be read as a space
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)

        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                self.refreshing = false
                let answer = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                guard let token = answer?["access_token"] as? String else {
                    let reason = answer?["error_description"] ?? answer?["error"] ?? error?.localizedDescription ?? "no answer"
                    self.problem("no token: \(reason)")
                    if self.settingUp {
                        print("Discord n'a pas donné l'accès : \(reason)")
                        exit(1)
                    }
                    self.disconnect() // tries again in 10 seconds
                    return
                }
                var new = account
                new.accessToken = token
                new.refreshToken = answer?["refresh_token"] as? String ?? account.refreshToken
                new.expires = Date().addingTimeInterval(answer?["expires_in"] as? Double ?? 604800)
                self.save(new)
                self.command("AUTHENTICATE", ["access_token": token])
            }
        }.resume()
    }
}
