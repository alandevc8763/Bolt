import Foundation
import JavaScriptCore

extension ScriptRunner {
    /// Returns the error message, if the script failed.
    func runJavaScript(_ source: String) -> String? {
        guard let js = JSContext() else { return L("Could not start JavaScript", "無法啟動 JavaScript") }
        var failure: String?
        js.exceptionHandler = { _, error in
            let line = error?.objectForKeyedSubscript("line")?.toInt32() ?? 0
            failure = (line > 0 ? L("Line \(line): ", "第 \(line) 行:") : "") + (error?.toString() ?? L("unknown error", "未知錯誤"))
        }

        /// Turns a Swift error into a JavaScript exception.
        func attempt<T>(_ work: () throws -> T?) -> T? {
            do { return try work() } catch {
                let c = JSContext.current()!
                c.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: c)
                return nil
            }
        }
        func text(_ v: JSValue) -> String? { v.isNull || v.isUndefined ? nil : v.toString() }
        func seconds(_ v: JSValue) -> TimeInterval { Self.clamp(v.isNumber ? v.toDouble() : nil) }
        /// Regular expressions run in JavaScript, so its own syntax and flags apply.
        func pattern(_ p: JSValue) throws -> ScriptPattern {
            if p.isString { return try Self.literal(p.toString()) }
            guard let r = p.context.objectForKeyedSubscript("RegExp"), p.isInstance(of: r) else { throw LaunchError(L("Pass text or a regular expression", "請傳入文字或正規表示式")) }
            return { output in
                p.setObject(0, forKeyedSubscript: "lastIndex" as NSString)
                guard let m = p.invokeMethod("exec", withArguments: [output]), m.isArray else { return nil }
                let groups = (0..<Int(m.objectForKeyedSubscript("length").toInt32())).map { text(m.atIndex($0)) }
                return (NSRange(location: Int(m.objectForKeyedSubscript("index").toInt32()), length: ((groups[0] ?? "") as NSString).length), groups)
            }
        }
        func waitOne(_ p: JSValue, _ timeout: JSValue) throws -> ScriptMatch {
            guard let hit = try wait([try pattern(p)], seconds(timeout)) else { throw LaunchError(L("Timed out waiting for: \(p.toString() ?? "")", "等待逾時:\(p.toString() ?? "")")) }
            return hit
        }

        let send: @convention(block) (JSValue) -> Void = { v in attempt { try self.send(text(v)) } }
        let sendLine: @convention(block) (JSValue) -> Void = { v in
            attempt { try self.send(v.isUndefined ? "\r" : text(v).map { $0 + "\r" }) }
        }
        let sendBreak: @convention(block) () -> Void = { attempt { try self.sendBreak() } }
        let sleep: @convention(block) (JSValue) -> Void = { v in attempt { try self.sleep(seconds(v)) } }
        let waitFor: @convention(block) (JSValue, JSValue) -> Any? = { p, t in
            attempt { let hit = try waitOne(p, t); return p.isString ? hit.groups[0]! as Any : hit.groups.map { $0 ?? NSNull() as Any } }
        }
        let readUntil: @convention(block) (JSValue, JSValue) -> Any? = { p, t in attempt { try waitOne(p, t).before } }
        let expect: @convention(block) (JSValue, JSValue) -> Int = { list, t in
            attempt {
                guard list.isArray else { throw LaunchError(L("expect needs an array", "expect 需要一個陣列")) }
                let n = Int(list.objectForKeyedSubscript("length").toInt32())
                return try self.wait((0..<n).map { try pattern(list.atIndex($0)) }, seconds(t))?.index ?? -1
            } ?? -1
        }
        let screen: @convention(block) () -> Any? = { attempt { try self.screen() } }
        let ask: @convention(block) (JSValue, JSValue) -> Any? = { m, d in
            attempt { try self.ask(m.toString(), secret: false, initial: text(d) ?? "") ?? NSNull() as Any }
        }
        let askPassword: @convention(block) (JSValue) -> Any? = { m in
            attempt { try self.ask(m.toString(), secret: true) ?? NSNull() as Any }
        }
        let log: @convention(block) (JSValue) -> Void = { v in self.log(v.toString() ?? "") }
        for (key, value) in ["send": send, "sendLine": sendLine, "sendBreak": sendBreak, "sleep": sleep, "waitFor": waitFor,
                             "readUntil": readUntil, "expect": expect, "screen": screen, "ask": ask, "askPassword": askPassword,
                             "log": log, "host": info] as [String: Any] {
            js.setObject(value, forKeyedSubscript: key as NSString)
        }
        js.evaluateScript(source, withSourceURL: URL(string: "script.js"))
        return failure
    }
}
