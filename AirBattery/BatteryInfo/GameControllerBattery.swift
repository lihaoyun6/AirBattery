//
//  GameControllerBattery.swift
//  AirBattery
//
//  Game controllers (DualSense, DualShock 4, Xbox...) report their battery over
//  HID reports, not the Bluetooth battery service, so only GameController sees it.
//
import SwiftUI
import GameController

class GameControllerBattery {
    static var shared: GameControllerBattery = GameControllerBattery()

    @AppStorage("readBTDevice") var readBTDevice = true
    @AppStorage("deviceName") var deviceName = "Mac"

    func startScan() {
        print("ℹ️ Start scanning game controllers...")
        // AirBattery is never the frontmost app, and GameController only tracks
        // controllers for the active app unless asked to monitor in the background.
        if #available(macOS 11.3, *) { GCController.shouldMonitorBackgroundEvents = true }
        for name in [NSNotification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in self.scanDevices() }
        }
        scanDevices()
    }

    func scanDevices() {
        if !readBTDevice { return }
        let now = Date().timeIntervalSince1970
        for controller in GCController.controllers() {
            guard let battery = controller.battery else { continue }
            let name = controller.vendorName ?? "Game Controller"
            AirBatteryModel.updateDevice(Device(
                deviceID: "@GameController-\(name)",
                deviceType: "Gamepad",
                deviceName: name,
                batteryLevel: min(100, max(0, Int(battery.batteryLevel * 100))),
                isCharging: battery.batteryState == .charging ? 1 : 0,
                isCharged: battery.batteryState == .full,
                parentName: deviceName,
                lastUpdate: now))
        }
    }
}
