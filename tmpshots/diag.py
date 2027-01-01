p='Differentialis/DesignSystem/RowTable.swift'; s=open(p).read()
s=s.replace("""final class RowTableView: NSTableView {
""","""func tmpLog(_ text: String, stack: Bool = false) {
    let line = text + (stack ? "\\n    " + Thread.callStackSymbols.dropFirst(2).prefix(22).joined(separator: "\\n    ") : "") + "\\n"
    let url = URL(fileURLWithPath: "/tmp/focus.log")
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
}

final class RowTableView: NSTableView {
    private var variant: Int { UserDefaults.standard.integer(forKey: "tmpVariant") }
    private var responder: String { window?.firstResponder.map { "\\(type(of: $0))" } ?? "nil" }
    override func mouseDown(with event: NSEvent) {
        tmpLog("mouseDown start, responder \\(responder)")
        if variant == 1 { tmpLog("made before: \\(window?.makeFirstResponder(self) ?? false)") }
        super.mouseDown(with: event)
        tmpLog("mouseDown end, responder \\(responder)")
        if variant == 2 { tmpLog("made after: \\(window?.makeFirstResponder(self) ?? false)") }
        if variant == 3 { Task { tmpLog("made later: \\(window?.makeFirstResponder(self) ?? false)") } }
        Task { try? await Task.sleep(for: .milliseconds(700)); tmpLog("0.7 s later, responder \\(responder)") }
    }
    override func becomeFirstResponder() -> Bool { let r = super.becomeFirstResponder(); tmpLog("become \\(r)", stack: true); return r }
    override func resignFirstResponder() -> Bool { let r = super.resignFirstResponder(); tmpLog("resign \\(r)", stack: true); return r }
    override var acceptsFirstResponder: Bool { let r = super.acceptsFirstResponder; if !r { tmpLog("accepts false", stack: true) }; return r }
""",1)
s=s.replace("""        guard !isUpdating else { return }
        let row = table.selectedRow
""","""        tmpLog("selection changed, updating \\(isUpdating)")
        guard !isUpdating else { return }
        let row = table.selectedRow
""",1)
open(p,'w').write(s)
