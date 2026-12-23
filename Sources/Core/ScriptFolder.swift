import Foundation

enum ScriptLanguage: String, CaseIterable, Identifiable {
    case python = "py", shell = "sh", javaScript = "js"
    var id: String { rawValue }
    var label: String { self == .python ? "Python" : self == .shell ? "Shell" : "JavaScript" }

    init(name: String) { self = ScriptLanguage(rawValue: (name as NSString).pathExtension.lowercased()) ?? .javaScript }

    var template: String {
        switch self {
        case .javaScript: return L("""
            // Wait for text to appear, then send a command. If it never appears, the script
            // stops and shows an error.
            // waitFor("Password:");
            // sendLine(askPassword("Device password"));

            sendLine("uname -a");
            """, """
            // 等待畫面出現文字,再送出指令。等不到會停下來並顯示錯誤。
            // waitFor("Password:");
            // sendLine(askPassword("設備密碼"));

            sendLine("uname -a");
            """)
        case .python: return L("""
            #!/usr/bin/env python3
            # Wait for text to appear, then send a command. If it never appears, the script
            # stops and shows an error.
            # wait_for("Password:")
            # send_line(ask_password("Device password"))
            from bolt import *

            send_line("uname -a")
            """, """
            #!/usr/bin/env python3
            # 等待畫面出現文字,再送出指令。等不到會停下來並顯示錯誤。
            # wait_for("Password:")
            # send_line(ask_password("設備密碼"))
            from bolt import *

            send_line("uname -a")
            """)
        case .shell: return L("""
            #!/bin/bash
            # Wait for text to appear, then send a command. If it never appears, the script
            # stops and shows an error.
            # bolt wait-for "Password:"
            # bolt send-line "$(bolt ask-password "Device password")"

            bolt send-line "uname -a"
            """, """
            #!/bin/bash
            # 等待畫面出現文字,再送出指令。等不到會停下來並顯示錯誤。
            # bolt wait-for "Password:"
            # bolt send-line "$(bolt ask-password "設備密碼")"

            bolt send-line "uname -a"
            """)
        }
    }

    var help: String {
        switch self {
        case .javaScript: return L("""
            send(text)  sendLine(text)  sendBreak()  sleep(seconds)
            waitFor(text or /regex/, seconds)  stops the script if it never appears
            readUntil(text or /regex/, seconds)  returns the output before the match
            expect([…], seconds)  returns which came first, or -1 on timeout
            ask(question, default)  askPassword(question)  screen()  log(text)
            host.name  host.address  host.user (waits 30 seconds by default)
            """, """
            send(文字)　sendLine(文字)　sendBreak()　sleep(秒)
            waitFor(文字或 /正規/, 秒)　等不到就停止腳本
            readUntil(文字或 /正規/, 秒)　傳回比對位置之前的輸出
            expect([…], 秒)　傳回先出現的是第幾個,逾時為 -1
            ask(問題, 預設值)　askPassword(問題)　screen()　log(文字)
            host.name　host.address　host.user(等待時間預設 30 秒)
            """)
        case .python: return L("""
            send(text)  send_line(text)  send_break()  sleep(seconds)
            wait_for(text or re.compile(…), seconds)  stops the script if it never appears
            read_until(text or re.compile(…), seconds)  returns the output before the match
            expect([…], seconds)  returns which came first, or -1 on timeout
            ask(question, default)  ask_password(question)  screen()  log(text)
            host.name  host.address  host.user (waits 30 seconds by default)
            """, """
            send(文字)　send_line(文字)　send_break()　sleep(秒)
            wait_for(文字或 re.compile(…), 秒)　等不到就停止腳本
            read_until(文字或 re.compile(…), 秒)　傳回比對位置之前的輸出
            expect([…], 秒)　傳回先出現的是第幾個,逾時為 -1
            ask(問題, 預設值)　ask_password(問題)　screen()　log(文字)
            host.name　host.address　host.user(等待時間預設 30 秒)
            """)
        case .shell: return L("""
            bolt send TEXT  bolt send-line TEXT  bolt send-break  bolt sleep SECONDS
            bolt wait-for [-r] [-t SECONDS] PATTERN  stops the script if it never appears
            bolt read-until [-r] [-t SECONDS] PATTERN  prints the output before the match
            bolt expect [-r] [-t SECONDS] PATTERN…  prints which came first, or -1 on timeout
            bolt ask QUESTION [DEFAULT]  bolt ask-password QUESTION  bolt screen  bolt log TEXT
            $BOLT_HOST_NAME  $BOLT_HOST_ADDRESS  $BOLT_HOST_USER (-r means regular expression)
            """, """
            bolt send 文字　bolt send-line 文字　bolt send-break　bolt sleep 秒
            bolt wait-for [-r] [-t 秒] 樣式　等不到就停止腳本
            bolt read-until [-r] [-t 秒] 樣式　印出比對位置之前的輸出
            bolt expect [-r] [-t 秒] 樣式…　印出先出現的是第幾個,逾時為 -1
            bolt ask 問題 [預設值]　bolt ask-password 問題　bolt screen　bolt log 文字
            $BOLT_HOST_NAME　$BOLT_HOST_ADDRESS　$BOLT_HOST_USER(-r 為正規表示式)
            """)
        }
    }
}

/// Scripts are plain files named with their language's extension, so any editor works.
struct ScriptFolder {
    let url: URL

    static var standard: ScriptFolder { ScriptFolder(url: JSONFile<Host>.standard("Scripts").url) }

    /// Names always carry an extension; one without is JavaScript.
    static func normalized(_ name: String) -> String {
        name.isEmpty || ScriptLanguage(rawValue: (name as NSString).pathExtension.lowercased()) != nil ? name : name + ".js"
    }

    func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [])
            .filter { !$0.hasPrefix(".") && ScriptLanguage(rawValue: ($0 as NSString).pathExtension) != nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func file(_ name: String) throws -> URL {
        let name = Self.normalized(name)
        guard !(name as NSString).deletingPathExtension.trimmed.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0"), name.utf8.count < 200 else {
            throw LaunchError(L("Script names cannot be empty, start with “.” or contain “/”", "腳本名稱不能空白、以「.」開頭或包含「/」"))
        }
        // Python looks next to the script first, so this would hide our module.
        guard name.lowercased() != "bolt.py" else { throw LaunchError(L("“bolt.py” would hide Bolt's own Python module. Choose another name", "「bolt.py」會蓋掉 Bolt 的 Python 模組,請換一個名稱")) }
        return url.appendingPathComponent(name)
    }

    func read(_ name: String) throws -> String {
        let file = try file(name)
        do { return try String(contentsOf: file, encoding: .utf8) } catch { throw LaunchError(L("Could not read the script “\(file.lastPathComponent)”", "無法讀取腳本「\(file.lastPathComponent)」")) }
    }

    /// Saves, renaming when `old` differs. Refuses to replace another script.
    func save(_ name: String, _ text: String, replacing old: String?) throws {
        let target = try file(name), previous = try old.map(file)
        // Case-only renames are the same file on a case-insensitive disk.
        if previous?.path.lowercased() != target.path.lowercased(), FileManager.default.fileExists(atPath: target.path) {
            throw LaunchError(L("There is already a script named “\(target.lastPathComponent)”", "已經有名為「\(target.lastPathComponent)」的腳本"))
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let previous, previous != target { try FileManager.default.moveItem(at: previous, to: target) }
        try text.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    func trash(_ name: String) throws { try FileManager.default.trashItem(at: file(name), resultingItemURL: nil) }
}
