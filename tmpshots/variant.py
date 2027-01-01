p='Differentialis/DesignSystem/RowTable.swift'; s=open(p).read()
a="""        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
"""
assert a in s
s=s.replace(a,"""        if variant == 1, event.modifierFlags.contains(.control) {
            let row = row(at: convert(event.locationInWindow, from: nil)), menu = NSMenu()
            fillMenu(menu, row)
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
""")
s=s.replace("""    private var menuPoint = NSPoint.zero
""","""    private var menuPoint = NSPoint.zero
    private var variant: Int { UserDefaults.standard.integer(forKey: "tmpVariant") }
    var fillMenu: (NSMenu, Int) -> Void = { _, _ in }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let view = super.hitTest(point) else { return nil }
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown, event.modifierFlags.contains(.control) else { return view }
        return self
    }
""",1)
s=s.replace("        table.menu = NSMenu()\n","        table.fillMenu = { [weak self] in self?.fill($0, for: $1) }\n        table.menu = NSMenu()\n",1)
open(p,'w').write(s)
