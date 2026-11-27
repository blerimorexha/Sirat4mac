// Sirat4mac — shows the next prayer time and the time left in the macOS menu bar.
// Prayer tables are read straight from the installed Sirat app, so they stay in
// sync when Sirat updates.

import Cocoa
import ServiceManagement

let siratApp = "/Applications/Sirat.app"
let siratDataDir = siratApp + "/Wrapper/Runner.app/Frameworks/App.framework/flutter_assets/assets/data"

// MARK: - Prayer definitions

struct PrayerDef {
    let key: String
    let name: String
    let isPrayer: Bool          // sunrise ends a prayer time instead of starting one: no reminder
    let symbol: String          // SF Symbol; the ".fill" variant is used in the reminder popup
    let sky: (UInt32, UInt32)   // popup icon colours, top → bottom
}

let prayerDefs: [PrayerDef] = [
    .init(key: "imsak",   name: "Imsaku",           isPrayer: true,  symbol: "sun.horizon", sky: (0x1E2A5A, 0xF28C5B)),
    .init(key: "sunrise", name: "Lindja e diellit", isPrayer: false, symbol: "sunrise",     sky: (0xF39A5B, 0xFBD786)),
    .init(key: "dhuhr",   name: "Dreka",            isPrayer: true,  symbol: "sun.max",     sky: (0x2F86DA, 0x8CC8F5)),
    .init(key: "asr",     name: "Ikindia",          isPrayer: true,  symbol: "sun.min",     sky: (0x4F8FD0, 0xF2BE6A)),
    .init(key: "maghrib", name: "Akshami",          isPrayer: true,  symbol: "moon",        sky: (0x2E2A6B, 0xC0567A)),
    .init(key: "isha",    name: "Jacia",            isPrayer: true,  symbol: "moon.stars",  sky: (0x0B1330, 0x22336A)),
]

// MARK: - Icons

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Outline icon for the menu bar and the list; follows light and dark mode.
func menuIcon(_ prayer: PrayerDef, size: CGFloat) -> NSImage? {
    let image = NSImage(systemSymbolName: prayer.symbol, accessibilityDescription: prayer.name)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
    image?.isTemplate = true
    return image
}

/// The prayer's white icon on a rounded sky-coloured tile (shown in the reminder popup).
func tileImage(_ prayer: PrayerDef, size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        NSBezierPath(roundedRect: rect, xRadius: size * 0.225, yRadius: size * 0.225).addClip()
        NSGradient(starting: color(prayer.sky.0), ending: color(prayer.sky.1))?.draw(in: rect, angle: -90)
        let config = NSImage.SymbolConfiguration(pointSize: size * 0.45, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: prayer.symbol + ".fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let s = symbol.size
            symbol.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))
        }
        return true
    }
}

let notifyChoices = [5, 10, 15, 20, 30]

struct ProfileDef {
    let id: String
    let name: String
    let file: String
    let baseCity: String
    let prettyNames: [String: String]
    let hiddenCities: Set<String>
}

let profileDefs: [ProfileDef] = [
    .init(id: "bik", name: "Kosovë (BIK)", file: "bik_cyclic_366_cet.json",
          baseCity: "Prishtinë", prettyNames: [:], hiddenCities: []),
    .init(id: "kmsh", name: "Shqipëri (KMSH)", file: "kmsh_albania_cyclic_366_cet.json",
          baseCity: "Tiranë",
          prettyNames: ["tirane": "Tiranë", "durres": "Durrës", "shkoder": "Shkodër", "vlore": "Vlorë",
                        "lushnje": "Lushnjë", "berat": "Berat", "elbasan": "Elbasan", "kukes": "Kukës",
                        "peshkopi": "Peshkopi", "librazhd": "Librazhd", "korce": "Korçë"],
          hiddenCities: ["tirana"]),
    .init(id: "bfi", name: "Maqedoni e Veriut", file: "bfi_north_macedonia_cyclic_366_cet.json",
          baseCity: "Shkup", prettyNames: [:], hiddenCities: []),
    .init(id: "mne", name: "Mali i Zi", file: "montenegro_podgorica_cyclic_366_cet.json",
          baseCity: "Podgoricë", prettyNames: [:], hiddenCities: []),
]

struct City {
    let name: String
    let offset: Int
}

// MARK: - Takvim (one prayer table)

final class Takvim {
    let def: ProfileDef
    let rows: [String: [String: String]]
    let baseZone: TimeZone      // the table's clock: standard time, no DST
    let timeZone: TimeZone      // the country's real time zone (adds DST)
    let cities: [City]

    init?(def: ProfileDef) {
        guard let data = FileManager.default.contents(atPath: siratDataDir + "/" + def.file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["rows"] as? [String: [String: String]]
        else { return nil }

        self.def = def
        self.rows = rows
        let baseMinutes = json["baseStandardUtcOffsetMinutes"] as? Int ?? 60
        baseZone = TimeZone(secondsFromGMT: baseMinutes * 60)!
        timeZone = TimeZone(identifier: json["timeZoneId"] as? String ?? "Europe/Belgrade") ?? .current

        var cities: [City] = []
        if let offsets = json["cityOffsetsMinutes"] as? [String: Int] {
            for (key, offset) in offsets where !def.hiddenCities.contains(key) {
                let name = def.prettyNames[key] ?? key.prefix(1).uppercased() + key.dropFirst()
                if name != def.baseCity { cities.append(City(name: name, offset: offset)) }
            }
        }
        self.cities = [City(name: def.baseCity, offset: 0)]
            + cities.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    /// All prayer times for the civil day containing `day`, already shifted by `shiftMinutes`.
    func times(for day: Date, shiftMinutes: Int) -> [(PrayerDef, Date)] {
        let d = calendar.dateComponents([.year, .month, .day], from: day)
        guard let month = d.month, let dayOfMonth = d.day,
              let row = rows[String(format: "%02d-%02d", month, dayOfMonth)] else { return [] }

        var baseCal = Calendar(identifier: .gregorian)
        baseCal.timeZone = baseZone
        return prayerDefs.compactMap { prayer in
            let parts = (row[prayer.key] ?? "").split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            let comps = DateComponents(year: d.year, month: month, day: dayOfMonth,
                                       hour: parts[0], minute: parts[1])
            guard let date = baseCal.date(from: comps) else { return nil }
            return (prayer, date.addingTimeInterval(TimeInterval(shiftMinutes * 60)))
        }
    }
}

// MARK: - Reminder popup

/// A small banner in the top-right corner that looks like a notification. Sirat4mac uses it instead of
/// a macOS notification because macOS puts the app's own icon (blank for self-built apps) on the left
/// of every notification, and the prayer's icon belongs there.
@MainActor
final class ReminderPopup {
    private var panel: NSPanel?
    private var closeTimer: Timer?
    let visibleSeconds: TimeInterval = 15

    func show(_ prayer: PrayerDef, title: String, body: String, on screen: NSScreen?) {
        close(animated: false)
        guard let screen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }

        let size = NSSize(width: 344, height: 68)
        let area = screen.visibleFrame
        let frame = NSRect(x: area.maxX - size.width - 14, y: area.maxY - size.height - 10,
                           width: size.width, height: size.height)

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        let background = ClickView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 18)
        background.onClick = { [weak self] in self?.close(animated: true) }
        panel.contentView = background

        let icon = NSImageView(image: tileImage(prayer, size: 40))
        icon.frame = NSRect(x: 14, y: (size.height - 40) / 2, width: 40, height: 40)
        background.addSubview(icon)

        let textX: CGFloat = 66, textWidth = size.width - textX - 14
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: 13)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: textX, y: 35, width: textWidth, height: 18)
        background.addSubview(titleLabel)

        let bodyLabel = NSTextField(labelWithString: body)
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.textColor = .labelColor
        bodyLabel.lineBreakMode = .byTruncatingTail
        bodyLabel.frame = NSRect(x: textX, y: 15, width: textWidth, height: 18)
        background.addSubview(bodyLabel)

        // Slide in from the right, like a notification.
        panel.alphaValue = 0
        panel.setFrame(frame.offsetBy(dx: 40, dy: 0), display: false)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = 1
            panel.animator().setFrame(frame, display: true)
        }
        self.panel = panel
        NSSound(named: "Glass")?.play()

        let timer = Timer(timeInterval: visibleSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(animated: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    func close(animated: Bool) {
        closeTimer?.invalidate()
        closeTimer = nil
        guard let panel else { return }
        self.panel = nil
        guard animated else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// The popup's blurred background; a click anywhere closes the popup.
final class ClickView: NSVisualEffectView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let popup = ReminderPopup()
    var takvimCache: [String: Takvim] = [:]
    var timer: Timer?
    let defaults = UserDefaults.standard
    var shownIcon: String?

    // The day shown in the open menu (nil = today), and the parts that change with it.
    var viewDay: Date?
    var dayLabel: NSButton?
    var datePicker: NSDatePicker?
    var listItems: [NSMenuItem] = []
    var listStart = 0

    var profileId: String {
        get { defaults.string(forKey: "profile") ?? "bik" }
        set { defaults.set(newValue, forKey: "profile") }
    }
    var cityName: String? {
        get { defaults.string(forKey: "city") }
        set { defaults.set(newValue, forKey: "city") }
    }
    var adjustMinutes: Int {
        get { defaults.integer(forKey: "adjust") }
        set { defaults.set(newValue, forKey: "adjust") }
    }
    /// Minutes before a prayer to notify; 0 means off.
    var notifyMinutes: Int {
        get { defaults.integer(forKey: "notifyMinutes") }
        set { defaults.set(newValue, forKey: "notifyMinutes") }
    }
    /// The prayer instance already notified, so each one is announced once.
    var lastNotifiedId: String? {
        get { defaults.string(forKey: "lastNotified") }
        set { defaults.set(newValue, forKey: "lastNotified") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        // Start automatically at login the first time the app runs.
        if !defaults.bool(forKey: "didSetupLogin") {
            try? SMAppService.mainApp.register()
            defaults.set(true, forKey: "didSetupLogin")
        }

        refresh()
        let t = Timer(timeInterval: 5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(tick), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(tick), name: .NSSystemTimeZoneDidChange, object: nil)
    }

    @objc func tick() { refresh() }

    // MARK: Data

    func takvim() -> Takvim? {
        let def = profileDefs.first { $0.id == profileId } ?? profileDefs[0]
        if let cached = takvimCache[def.id] { return cached }
        let t = Takvim(def: def)
        takvimCache[def.id] = t
        return t
    }

    func currentCity(in t: Takvim) -> City {
        t.cities.first { $0.name == cityName } ?? t.cities[0]
    }

    func shift(for t: Takvim) -> Int { currentCity(in: t).offset + adjustMinutes }

    /// The next prayer (today, or tomorrow's Imsak) after `now`.
    func nextPrayer(_ t: Takvim, now: Date, prayersOnly: Bool = false) -> (PrayerDef, Date)? {
        let shift = shift(for: t)
        let upcoming: ((PrayerDef, Date)) -> Bool = { $0.1 > now && (!prayersOnly || $0.0.isPrayer) }
        if let next = t.times(for: now, shiftMinutes: shift).first(where: upcoming) {
            return next
        }
        guard let tomorrow = t.calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
        return t.times(for: tomorrow, shiftMinutes: shift).first(where: upcoming)
    }

    /// The prayer to announce now: the next one, when it is at most `lead` minutes away.
    func notificationDue(_ t: Takvim, now: Date, lead: Int) -> (PrayerDef, Date)? {
        guard lead > 0, let next = nextPrayer(t, now: now, prayersOnly: true),
              next.1.timeIntervalSince(now) <= TimeInterval(lead * 60) else { return nil }
        return next
    }

    // MARK: Reminders

    func checkNotification(_ t: Takvim, now: Date) {
        guard let (prayer, date) = notificationDue(t, now: now, lead: notifyMinutes) else { return }
        let id = "\(prayer.key)-\(Int(date.timeIntervalSince1970))"
        guard id != lastNotifiedId else { return }
        lastNotifiedId = id
        showReminder(prayer, title: "\(prayer.name) edhe \(remainingText(date.timeIntervalSince(now)))",
                     body: "Hyrja e kohës: \(clock(date, t))")
    }

    /// Shows the popup on the display whose menu bar holds Sirat4mac.
    func showReminder(_ prayer: PrayerDef, title: String, body: String) {
        popup.show(prayer, title: title, body: body, on: statusItem.button?.window?.screen)
    }

    // MARK: Formatting

    func remainingText(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int((seconds / 60).rounded(.up)))
        if mins < 60 { return "\(mins) min" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)min"
    }

    func clock(_ date: Date, _ t: Takvim) -> String {
        let f = DateFormatter()
        f.timeZone = t.timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    // MARK: Menu bar title

    func refresh() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize,
                                                    weight: .regular)
        let title: String
        var icon: PrayerDef?
        let now = Date()
        if let t = takvim(), let (prayer, date) = nextPrayer(t, now: now) {
            title = " \(prayer.name) \(remainingText(date.timeIntervalSince(now)))"
            icon = prayer
            checkNotification(t, now: now)
        } else {
            title = "Sirat4mac ⚠︎"
        }
        guard let button = statusItem.button else { return }
        if button.title != title {
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
        }
        if shownIcon != icon?.key {
            shownIcon = icon?.key
            button.image = icon.flatMap { menuIcon($0, size: 13) }
            button.imagePosition = .imageLeading
        }
    }

    // MARK: Dropdown menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        viewDay = nil   // the menu always opens on today
        let now = Date()

        guard let t = takvim() else {
            menu.addItem(info("Nuk u gjetën kohët e namazit."))
            menu.addItem(info("Kontrollo që Sirat është në /Applications."))
            addFooter(to: menu)
            return
        }

        // ‹ date ›
        menu.addItem(dayHeaderItem(t))

        if let (prayer, date) = nextPrayer(t, now: now) {
            let item = NSMenuItem()
            item.attributedTitle = NSAttributedString(
                string: "\(prayer.name): edhe \(remainingText(date.timeIntervalSince(now))) (\(clock(date, t)))",
                attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())

        // The day's times
        listStart = menu.numberOfItems
        listItems = prayerItems(t, day: now, now: now)
        listItems.forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(datePickerItem(t))

        // Location
        let city = currentCity(in: t)
        var place = "\(t.def.name) · \(city.name)"
        if adjustMinutes != 0 { place += " (\(adjustMinutes > 0 ? "+" : "")\(adjustMinutes) min)" }
        menu.addItem(info(place))
        menu.addItem(profileMenu())
        menu.addItem(adjustMenu())
        menu.addItem(notifyMenu())
        menu.addItem(.separator())
        addFooter(to: menu)
    }

    func info(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// One row per prayer time of `day`, aligned in two columns.
    func prayerItems(_ t: Takvim, day: Date, now: Date) -> [NSMenuItem] {
        let next = nextPrayer(t, now: now)
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: 190)]
        return t.times(for: day, shiftMinutes: shift(for: t)).map { prayer, date in
            let isNext = next.map { $0.0.key == prayer.key && $0.1 == date } ?? false
            let isPast = date <= now
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize,
                                                        weight: isNext ? .bold : .regular)
            let color: NSColor = isPast ? .secondaryLabelColor : .labelColor
            let item = NSMenuItem()
            item.attributedTitle = NSAttributedString(
                string: "\(prayer.name)\t\(clock(date, t))",
                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
            item.state = isNext ? .on : .off
            item.image = menuIcon(prayer, size: 14)
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }  // macOS 27 hides them by default
            item.isEnabled = true   // no action: just keeps normal (not greyed) text
            return item
        }
    }

    // MARK: Day navigation

    /// The top row: ‹ date ›. Its buttons work without closing the menu.
    func dayHeaderItem(_ t: Takvim) -> NSMenuItem {
        let width: CGFloat = 300, height: CGFloat = 26
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.autoresizingMask = [.width]

        func arrow(_ symbol: String, _ tip: String, _ action: Selector, x: CGFloat,
                   pin: NSView.AutoresizingMask) -> NSButton {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            let button = NSButton(image: image ?? NSImage(), target: self, action: action)
            button.isBordered = false
            button.toolTip = tip
            button.frame = NSRect(x: x, y: 1, width: 30, height: 24)
            button.autoresizingMask = pin
            return button
        }
        view.addSubview(arrow("chevron.left", "Dita e kaluar", #selector(previousDay), x: 8, pin: .maxXMargin))
        view.addSubview(arrow("chevron.right", "Dita tjetër", #selector(nextDay), x: width - 38, pin: .minXMargin))

        let label = NSButton(title: "", target: self, action: #selector(goToToday))
        label.isBordered = false
        label.frame = NSRect(x: 38, y: 1, width: width - 76, height: 24)
        label.autoresizingMask = .width
        view.addSubview(label)
        dayLabel = label
        updateDayLabel(t)

        let item = NSMenuItem()
        item.view = view
        return item
    }

    /// A submenu with a calendar to jump to any date.
    func datePickerItem(_ t: Takvim) -> NSMenuItem {
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.isBordered = false
        picker.isBezeled = false
        picker.drawsBackground = false
        var calendar = t.calendar
        calendar.locale = Locale(identifier: "sq_AL")
        picker.calendar = calendar
        picker.locale = calendar.locale
        picker.timeZone = t.timeZone
        picker.dateValue = Date()
        picker.target = self
        picker.action = #selector(pickedDate(_:))
        let size = picker.fittingSize
        datePicker = picker

        let today = NSButton(title: "Sot", target: self, action: #selector(goToToday))
        today.controlSize = .small
        today.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        today.sizeToFit()

        let pad: CGFloat = 12
        let view = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 2 * pad,
                                        height: size.height + today.frame.height + 3 * pad / 2))
        picker.frame = NSRect(x: pad, y: today.frame.height + pad, width: size.width, height: size.height)
        today.frame.origin = NSPoint(x: (view.frame.width - today.frame.width) / 2, y: pad / 2)
        view.addSubview(picker)
        view.addSubview(today)

        let pickerItem = NSMenuItem()
        pickerItem.view = view
        let sub = NSMenu()
        sub.addItem(pickerItem)
        let root = NSMenuItem(title: "Zgjidh datën", action: nil, keyEquivalent: "")
        root.submenu = sub
        return root
    }

    func updateDayLabel(_ t: Takvim) {
        let day = viewDay ?? Date()
        let df = DateFormatter()
        df.locale = Locale(identifier: "sq_AL")
        df.timeZone = t.timeZone
        df.dateFormat = "EEEE, d MMMM yyyy"
        var text = df.string(from: day)
        text = text.prefix(1).uppercased() + text.dropFirst()
        let cal = t.calendar
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: day)).day ?? 0
        switch days {
        case 1: text = "Nesër · " + text
        case -1: text = "Dje · " + text
        default: break
        }
        dayLabel?.attributedTitle = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
                         .foregroundColor: NSColor.labelColor])
        dayLabel?.toolTip = days == 0 ? nil : "Kthehu te sot"
    }

    /// Shows the prayer times of `day` in the open menu.
    func showDay(_ day: Date) {
        guard let t = takvim() else { return }
        let now = Date()
        let cal = t.calendar
        let isToday = cal.isDate(day, inSameDayAs: now)
        viewDay = isToday ? nil : cal.date(bySettingHour: 12, minute: 0, second: 0, of: day)
        for item in listItems where item.menu === menu { menu.removeItem(item) }
        listItems = prayerItems(t, day: viewDay ?? now, now: now)
        for (i, item) in listItems.enumerated() { menu.insertItem(item, at: listStart + i) }
        updateDayLabel(t)
        if let picker = datePicker, !cal.isDate(picker.dateValue, inSameDayAs: viewDay ?? now) {
            picker.dateValue = viewDay ?? now
        }
    }

    func shiftDay(_ days: Int) {
        guard let t = takvim(),
              let day = t.calendar.date(byAdding: .day, value: days, to: viewDay ?? Date()) else { return }
        showDay(day)
    }

    @objc func previousDay() { shiftDay(-1) }
    @objc func nextDay() { shiftDay(1) }
    @objc func goToToday() { showDay(Date()) }
    @objc func pickedDate(_ sender: NSDatePicker) { showDay(sender.dateValue) }

    func profileMenu() -> NSMenuItem {
        let root = NSMenuItem(title: "Takvimi", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for def in profileDefs {
            guard let t = takvimCache[def.id] ?? Takvim(def: def) else { continue }
            takvimCache[def.id] = t
            if t.cities.count > 1 {
                let item = NSMenuItem(title: def.name, action: nil, keyEquivalent: "")
                item.state = def.id == profileId ? .on : .off
                let citiesMenu = NSMenu()
                for city in t.cities {
                    let c = NSMenuItem(title: city.name, action: #selector(pickPlace(_:)), keyEquivalent: "")
                    c.target = self
                    c.representedObject = [def.id, city.name]
                    c.state = (def.id == profileId && city.name == currentCity(in: t).name) ? .on : .off
                    citiesMenu.addItem(c)
                }
                item.submenu = citiesMenu
                sub.addItem(item)
            } else {
                let item = NSMenuItem(title: "\(def.name) – \(def.baseCity)",
                                      action: #selector(pickPlace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [def.id, def.baseCity]
                item.state = def.id == profileId ? .on : .off
                sub.addItem(item)
            }
        }
        root.submenu = sub
        return root
    }

    func adjustMenu() -> NSMenuItem {
        let root = NSMenuItem(title: "Korrigjo minutat (për qytetin tënd)", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for m in -10...10 {
            let label = m == 0 ? "0 (pa korrigjim)" : "\(m > 0 ? "+" : "−")\(abs(m)) min"
            let item = NSMenuItem(title: label, action: #selector(pickAdjust(_:)), keyEquivalent: "")
            item.target = self
            item.tag = m
            item.state = m == adjustMinutes ? .on : .off
            sub.addItem(item)
        }
        root.submenu = sub
        return root
    }

    func notifyMenu() -> NSMenuItem {
        let title = notifyMinutes > 0 ? "Njoftim \(notifyMinutes) min para vaktit" : "Njoftim para vaktit (joaktiv)"
        let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for m in [0] + notifyChoices {
            let item = NSMenuItem(title: m == 0 ? "Pa njoftim" : "\(m) min para vaktit",
                                  action: #selector(pickNotify(_:)), keyEquivalent: "")
            item.target = self
            item.tag = m
            item.state = m == notifyMinutes ? .on : .off
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let test = NSMenuItem(title: "Dërgo një njoftim provë", action: #selector(sendTestNotification),
                              keyEquivalent: "")
        test.target = self
        sub.addItem(test)
        root.submenu = sub
        return root
    }

    func addFooter(to menu: NSMenu) {
        let open = NSMenuItem(title: "Hap Sirat", action: #selector(openSirat), keyEquivalent: "")
        open.target = self
        menu.addItem(open)

        let login = NSMenuItem(title: "Hape vetë kur ndizet Mac-u", action: #selector(toggleLogin),
                               keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        if let version = Bundle(path: siratApp + "/Wrapper/Runner.app")?
            .infoDictionary?["CFBundleShortVersionString"] as? String {
            menu.addItem(info("Burimi: Sirat \(version)"))
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Mbyll Sirat4mac", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: Actions

    @objc func pickPlace(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        profileId = pair[0]
        cityName = pair[1]
        refresh()
    }

    @objc func pickAdjust(_ sender: NSMenuItem) {
        adjustMinutes = sender.tag
        refresh()
    }

    @objc func pickNotify(_ sender: NSMenuItem) {
        notifyMinutes = sender.tag
        refresh()
    }

    @objc func sendTestNotification() {
        guard let t = takvim(), let (prayer, date) = nextPrayer(t, now: Date(), prayersOnly: true) else { return }
        let lead = notifyMinutes > 0 ? notifyMinutes : 15
        showReminder(prayer, title: "\(prayer.name) edhe \(lead) min",
                     body: "Hyrja e kohës: \(clock(date, t)) · (njoftim provë)")
    }

    @objc func openSirat() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: siratApp),
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
