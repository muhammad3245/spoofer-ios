import Foundation
import UIKit
@preconcurrency import UserNotifications

/// Ported from Rockykln/locsim: warns when iOS shifts the system time zone
/// to match a distant spoofed coordinate, and explains how to lock Settings Time Zone.
@MainActor
final class TimeZoneWatch: ObservableObject {
    static let shared = TimeZoneWatch()

    @Published private(set) var changedTo: TimeZone?
    @Published private(set) var dismissed = false

    private var real: TimeZone?
    private var recentReal: (zone: TimeZone, until: Date)?
    private var notified = false
    private var handledZone: String?
    private var observer: NSObjectProtocol?
    private static let notificationID = "spooferpro.timeZoneChanged"

    var showsNotice: Bool { changedTo != nil && !dismissed }

    private init() {
        clearNotification()
    }

    func started() {
        guard real == nil else { return }
        NSTimeZone.resetSystemTimeZone()
        if let recent = recentReal, Date() < recent.until {
            real = recent.zone
        } else {
            real = TimeZone.current
        }
        recentReal = nil
        changedTo = nil
        dismissed = false
        notified = false
        handledZone = nil
        observer = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        clearNotification()
        check()
    }

    func stopped() {
        guard let real else { return }
        recentReal = (real, Date().addingTimeInterval(10 * 60))
        self.real = nil
        changedTo = nil
        handledZone = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        clearNotification()
    }

    func check() {
        guard let real else { return }
        NSTimeZone.resetSystemTimeZone()
        let now = TimeZone.current
        guard now.identifier != real.identifier else {
            changedTo = nil
            dismissed = false
            handledZone = nil
            if notified { clearNotification() }
            notified = false
            return
        }
        changedTo = now
        if let handledZone, handledZone != now.identifier {
            dismissed = false
            if notified { clearNotification() }
            notified = false
        }
        handledZone = now.identifier
        if UIApplication.shared.applicationState != .active, !notified, !dismissed {
            notified = true
            notify(now)
        }
    }

    func dismiss() {
        dismissed = true
    }

    static func helpText(for zone: TimeZone) -> String {
        let name = zone.localizedName(for: .generic, locale: .current) ?? zone.identifier
        return "System clock shifted to \(name). To lock your real time zone, turn off Settings > Privacy & Security > Location Services > System Services > Setting Time Zone."
    }

    private func notify(_ zone: TimeZone) {
        let content = UNMutableNotificationContent()
        content.title = "Time Zone Shifted"
        content.body = Self.helpText(for: zone)
        let req = UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func clearNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }
}
