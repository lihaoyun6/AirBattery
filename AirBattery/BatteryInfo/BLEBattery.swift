//
//  AirpodsBattery.swift
//  AirBattery
//
//  Created by apple on 2024/2/9.
//
//  =================================================
//  AirPods Pro/Beats BLE 常规广播数据包定义分析:
//  advertisementData长度 = 29bit
//  00~01: 制造商ID, 固定4c00
//  02~04: 未知
//  05~06: 设备型号ID:
//           0220 = Airpods
//           0e20 = Airpods Pro
//           0a20 = Airpods Max
//           0f20 = Airpods 2
//           1320 = Airpods 3
//           1420 = Airpods Pro 2
//           0320 = PowerBeats
//           0b20 = PowerBeats Pro
//           0c20 = Beats Solo Pro
//           1120 = Beats Studio Buds
//           1020 = Beats Flex
//           0520 = BeatsX
//           0620 = Beats Solo3
//           0920 = Beats Studio3
//           1720 = Beats Studio Pro
//           1220 = Beats Fit Pro
//           1620 = Beats Studio Buds+
//  07.1:  未知
//  07.2:  耳机取出状态:
//           5 = 两只耳机都在盒内
//           1 = 任意一只耳机被取出
//  08.1:  粗略电量(左耳):
//           0~10: x10 = 电量, f: 失联
//  08.2:  粗略电量(右耳):
//           0~10: x10 = 电量, f: 失联
//  09.1:  未知
//  09.2:  充电状态
//  10.1:  翻转指示
//  10.2:  未知
//  14:    左耳电量/充电指示
//           ff = 失联
//           <64(hex) = 未充电, 当前电量
//           >64(hex) = 在充电, 减80(hex)为当前电量
//  15:    右耳电量/充电指示
//           ff = 失联
//           <64(hex) = 未充电, 当前电量
//           >64(hex) = 电量(在充电, 减80(hex)为当前电量)
//  16:    充电盒电量/充电指示
//           ff = 失联
//           <64(hex) = 未在充电
//           >64(hex) = 在充电, 减80(hex)为当前电量
//  17~19: 未知
//  20~23: 未知
//  24~28: 未知
//  =================================================
//  AirPods Pro 2 BLE 合盖广播数据包定义分析:
//  advertisementData长度 = 25bit
//  00~01: 制造商ID, 固定4c00
//  02~03: 未知
//  04:    耳机取出状态:
//           24 = 双耳都在盒外
//           26 = 仅右耳被取出
//           2c = 仅左耳被取出
//           2e = 双耳都在盒内
//  05:    未知
//  06~10: 未知
//  11:    未知
//  12:    充电盒电量/充电指示
//           失联 = ff
//           <64(hex) = 电量(未在充电)
//           >64(hex) = 电量(在充电, 减80(hex)为当前电量)
//  13:    左耳电量/充电指示
//           被取出 = ff
//           >64(hex) = 电量(在充电, 减80(hex)为当前电量)
//  14:    右耳电量/充电指示
//           被取出 = ff
//           >64(hex) = 电量(在充电, 减80(hex)为当前电量)
//  15~20: 未知
//  21~22: 未知
//  23~24: 未知
//  =================================================
import SwiftUI
import Foundation
import CoreBluetooth
import IOBluetooth
import WidgetKit

class BLEBattery: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @AppStorage("ideviceOverBLE") var ideviceOverBLE = false
    //@AppStorage("cStatusOfBLE") var cStatusOfBLE = false
    @AppStorage("readBTDevice") var readBTDevice = true
    @AppStorage("readBLEDevice") var readBLEDevice = false
    @AppStorage("updateInterval") var updateInterval = 1
    @AppStorage("twsMerge") var twsMerge = 5
    
    var centralManager: CBCentralManager!
    var peripherals: [CBPeripheral?] = []
    var otherAppleDevices: [String] = []
    var bleDevicesLevel: [String:UInt8] = [:]
    var bleDevicesVendor: [String:String] = [:]
    var bleDevicesModel: [String:String] = [:]
    var scanTimer: Timer?

    // Edifier / HuaZai (BES) proprietary BLE GATT control protocol
    private let edifierAdvServiceUUID = CBUUID(string: "F500")
    private let edifierServiceUUID = CBUUID(string: "4809F501-1A48-11E9-AB14-D663BD873D93")
    private let edifierNotifyUUID = CBUUID(string: "48090001-1A48-11E9-AB14-D663BD873D93")
    private let edifierWriteUUID = CBUUID(string: "48090002-1A48-11E9-AB14-D663BD873D93")
    private let edifierQueryTwsState = Data([0xAA, 0xEC, 0xF2, 0x00, 0x00, 0x88])
    private let edifierCaseCacheKey = "edifierCachedCaseLevels"
    private let edifierUUIDCacheKey = "edifierKnownPeripheralUUIDs"
    private struct EdifierMeta {
        let mac: String
        let name: String
    }
    private var edifierMetaByPeripheral: [UUID: EdifierMeta] = [:]
    private var edifierWriteChars: [UUID: CBCharacteristic] = [:]
    private var edifierLastQuery: [UUID: Double] = [:]
    private var edifierCachedCaseLevels: [String: Int] = (ud.dictionary(forKey: "edifierCachedCaseLevels") as? [String: Int]) ?? [:]
    private var edifierKnownUUIDs: [String: String] = (ud.dictionary(forKey: "edifierKnownPeripheralUUIDs") as? [String: String]) ?? [:]
    //var a = 1
    //var mfgData: Data!
    
    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }
    
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            // 开始扫描
            scan(longScan: true)
        } else {
            // 蓝牙不可用，停止扫描
            //stopScan()
        }
    }

    func startScan() {
        // 每隔一段时间启动一次扫描
        let interval = TimeInterval(29 * updateInterval)
        scanTimer = Timer.scheduledTimer(timeInterval: interval, target: self, selector: #selector(scan), userInfo: nil, repeats: true)
        print("ℹ️ Start scanning BLE devices...")
        // 立即启动一次扫描
        scan(longScan: true)
    }

    @objc func scan(longScan: Bool = false) {
        if centralManager.state == .poweredOn {
            refreshKnownEdifierDevices()
            if !centralManager.isScanning {
                centralManager.scanForPeripherals(withServices: nil, options: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + (longScan ? 15.0 : 5.0)) {
                    self.stopScan()
                }
            }
        }
    }

    func stopScan() {
        centralManager.stopScan()
    }
    
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        if edifierMetaByPeripheral[peripheral.identifier] != nil {
            peripheral.discoverServices([edifierServiceUUID])
        } else {
            peripheral.discoverServices([CBUUID(string: "180F"), CBUUID(string: "180A")])
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if edifierMetaByPeripheral[peripheral.identifier] != nil {
            edifierWriteChars.removeValue(forKey: peripheral.identifier)
        }
    }
    
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        var get = false
        let now = Double(Date().timeIntervalSince1970)
        if readBTDevice && handleEdifierDiscovery(peripheral: peripheral, advertisementData: advertisementData, now: now) {
            return
        }
        if let deviceName = peripheral.name{
            if AirBatteryModel.checkIfBlocked(name: deviceName) { return }
            if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, data.count > 0 {
                if data[0] != 76 {
                    //获取非Apple的普通BLE设备数据
                    if readBLEDevice {
                        if let device = AirBatteryModel.getByName(deviceName) {
                            if now - device.lastUpdate > Double(60 * updateInterval) { get = true } } else { get = true }
                    }
                } else {
                    if data.count > 2 {
                        //获取ios个人热点广播数据
                        if [16, 12].contains(data[2]) && !otherAppleDevices.contains(deviceName) && ideviceOverBLE {
                            if let device = AirBatteryModel.getByName(deviceName), let _ = device.deviceModel { if now - device.lastUpdate > Double(60 * updateInterval) { get = true } } else { get = true }
                        }
                        //获取Airpods合盖状态消息
                        if data.count == 25 && data[2] == 18 && readBTDevice { getAirpods(peripheral: peripheral, data: data, messageType: "close") }
                        //获取Airpods开盖状态消息
                        if data.count == 29 && data[2] == 7 && readBTDevice { getAirpods(peripheral: peripheral, data: data, messageType: "open") }
                    }
                }
            }
        }
        if get {
            if !self.peripherals.contains(where: { $0?.identifier == peripheral.identifier }) {
                self.peripherals.append(peripheral)
            }
            self.centralManager.connect(peripheral, options: nil)
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        //guard let name = peripheral.name else { return }
        //let blockedItems = (ud.object(forKey: "blockedDevices") as? [String]) ?? [String]()
        //if blockedItems.contains(name) && !whitelistMode { return }
        //if !blockedItems.contains(name) && whitelistMode { return }
        guard let services = peripheral.services, !services.isEmpty else {
            if let index = self.peripherals.firstIndex(where: { $0?.identifier == peripheral.identifier }) {
                self.peripherals.remove(at: index)
            }
            return
        }
        for service in services {
            if service.uuid == edifierServiceUUID {
                peripheral.discoverCharacteristics([edifierNotifyUUID, edifierWriteUUID], for: service)
            } else if service.uuid == CBUUID(string: "180F") {
                peripheral.discoverCharacteristics([CBUUID(string: "2A19")], for: service)
            } else if service.uuid == CBUUID(string: "180A") {
                peripheral.discoverCharacteristics([CBUUID(string: "2A24"), CBUUID(string: "2A29")], for: service)
            }
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        //guard let name = peripheral.name else { return }
        //let blockedItems = (ud.object(forKey: "blockedDevices") as? [String]) ?? [String]()
        //if blockedItems.contains(name) && !whitelistMode { return }
        //if !blockedItems.contains(name) && whitelistMode { return }
        guard let characteristics = service.characteristics else { return }
        if service.uuid == edifierServiceUUID {
            for characteristic in characteristics {
                if characteristic.uuid == edifierNotifyUUID {
                    peripheral.setNotifyValue(true, for: characteristic)
                } else if characteristic.uuid == edifierWriteUUID {
                    edifierWriteChars[peripheral.identifier] = characteristic
                }
            }
            if let writeChar = edifierWriteChars[peripheral.identifier] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak peripheral] in
                    guard let self = self, let peripheral = peripheral, peripheral.state == .connected else { return }
                    self.sendEdifierTwsQuery(peripheral: peripheral, characteristic: writeChar)
                }
            }
            return
        }
        if service.uuid == CBUUID(string: "180F") || service.uuid == CBUUID(string: "180A") {
            for characteristic in characteristics {
                if characteristic.uuid == CBUUID(string: "2A19") || characteristic.uuid == CBUUID(string: "2A24") || characteristic.uuid == CBUUID(string: "2A29") {
                    peripheral.readValue(for: characteristic)
                }
            }
        }
    }

    private func applyDeviceModelIfReady(deviceName: String) {
        guard let model = bleDevicesModel[deviceName], let vendor = bleDevicesVendor[deviceName] else { return }
        if vendor == "Apple Inc." && model.contains("Watch") {
            if !otherAppleDevices.contains(deviceName) { otherAppleDevices.append(deviceName) }
            return
        }
        if var device = AirBatteryModel.getByName(deviceName), device.deviceModel != model {
            if vendor == "Apple Inc." {
                device.deviceType = model.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "\\d", with: "", options: .regularExpression, range: nil)
                device.deviceModel = model
            } else {
                device.deviceType = getType(deviceName)
            }
            device.lastUpdate = Date().timeIntervalSince1970
            AirBatteryModel.updateDevice(device)
        }
    }
    
    //电量信息
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        //guard let name = peripheral.name else { return }
        //let blockedItems = (ud.object(forKey: "blockedDevices") as? [String]) ?? [String]()
        //if blockedItems.contains(name) && !whitelistMode { return }
        //if !blockedItems.contains(name) && whitelistMode { return }
        if characteristic.uuid == edifierNotifyUUID {
            if let data = characteristic.value {
                handleEdifierNotification(peripheral: peripheral, data: data)
            }
            return
        }
        
        if characteristic.uuid == CBUUID(string: "2A19"){
            if let data = characteristic.value, !data.isEmpty, let deviceName = peripheral.name {
                let now = Date().timeIntervalSince1970
                let level = Int(data[0])
                if level > 100 { return }
                var charging = 0
                //if let lastLevel = bleDevicesLevel[deviceName], cStatusOfBLE {
                if let lastLevel = bleDevicesLevel[deviceName] {
                    if level > lastLevel { charging = 1 }
                    //if level < lastLevel { charging = 0 }
                }
                bleDevicesLevel[deviceName] = data[0]
                if var device = AirBatteryModel.getByName(deviceName) {
                    device.deviceID = peripheral.identifier.uuidString
                    device.batteryLevel = level
                    device.lastUpdate = now
                    if charging != -1 { device.isCharging = charging }
                    AirBatteryModel.updateDevice(device)
                } else {
                    let device = Device(deviceID: peripheral.identifier.uuidString, deviceType: getType(deviceName), deviceName: deviceName, batteryLevel: level, isCharging: charging, lastUpdate: now)
                    AirBatteryModel.updateDevice(device)
                }
                applyDeviceModelIfReady(deviceName: deviceName)
            }
        }
        
        //设备型号
        if characteristic.uuid == CBUUID(string: "2A24") {
            if let data = characteristic.value, let model = data.ascii(), let deviceName = peripheral.name {
                bleDevicesModel[deviceName] = model
                applyDeviceModelIfReady(deviceName: deviceName)
            }
        }
        
        //厂商信息
        if characteristic.uuid == CBUUID(string: "2A29") {
            if let deviceName = peripheral.name {
                //Apple = Apple Inc.
                if let data = characteristic.value, let vendor = data.ascii() {
                    bleDevicesVendor[deviceName] = vendor
                    applyDeviceModelIfReady(deviceName: deviceName)
                }
            }
        }
        //self.centralManager.cancelPeripheralConnection(peripheral)
    }
    
    func getLevel(_ name: String, _ side: String) -> UInt8{
        //guard let result = process(path: "/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"]) else { return 255 }
        if let json = try? JSONSerialization.jsonObject(with: Data(SPBluetoothDataModel.shared.data.utf8), options: []) as? [String: Any],
        let SPBluetoothDataTypeRaw = json["SPBluetoothDataType"] as? [Any],
        let SPBluetoothDataType = SPBluetoothDataTypeRaw[0] as? [String: Any],
        let device_connected = SPBluetoothDataType["device_connected"] as? [Any] {
            for device in device_connected{
                let d = device as! [String: Any]
                if let n = d.keys.first,n == name,let info = d[n] as? [String: Any] {
                    if let level = info["device_batteryLevel"+side] as? String {
                        return UInt8(level.replacingOccurrences(of: "%", with: "")) ?? 255
                    }
                }
            }
        }
        return 255
    }
    
    func getType(_ name: String) -> String{
        //guard let result = process(path: "/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"]) else { return "general_bt" }
        if let json = try? JSONSerialization.jsonObject(with: Data(SPBluetoothDataModel.shared.data.utf8), options: []) as? [String: Any],
        let SPBluetoothDataTypeRaw = json["SPBluetoothDataType"] as? [Any],
        let SPBluetoothDataType = SPBluetoothDataTypeRaw[0] as? [String: Any],
        let device_connected = SPBluetoothDataType["device_connected"] as? [Any] {
            for device in device_connected{
                let d = device as! [String: Any]
                if let n = d.keys.first,n == name,let info = d[n] as? [String: Any] {
                    if let type = info["device_minorType"] as? String {
                        return type
                    }
                }
            }
        }
        return "general_bt"
    }
    
    func getAirpods(peripheral: CBPeripheral, data: Data, messageType: String) {
        guard let name = peripheral.name else { return }
        if AirBatteryModel.checkIfBlocked(name: name) { return }
        
        if let deviceName = peripheral.name{
            //NSLog("AirPods: \(messageType) message [\(data.hexEncodedString())]")
            let now = Date().timeIntervalSince1970
            let dataHex = data.hexEncodedString()
            let index = dataHex.index(dataHex.startIndex, offsetBy: 14)
            let flip = (strtoul(String(dataHex[index]), nil, 16) & 0x02) == 0
            let deviceID = peripheral.identifier.uuidString
            var model = (messageType == "open" ? getHeadphoneModel(String(format: "%02x%02x", data[6], data[5])) : "Airpods Pro 2")
            if let Case = AirBatteryModel.getByName(deviceName + " (Case)".local) { model = Case.deviceModel ?? model }
            
            var caseLevel = data[messageType == "open" ? 16 : 12]
            var caseCharging = 0
            if caseLevel != 255 {
                caseCharging = caseLevel > 100 ? 1 : 0
                caseLevel = (caseLevel ^ 128) & caseLevel
            }else{ caseLevel = getLevel(deviceName, "Case") }
            
            var leftLevel = data[messageType == "open" ? (flip ? 15 : 14) : 13]
            var leftCharging = 0
            if leftLevel != 255 {
                leftCharging = leftLevel > 100 ? 1 : 0
                leftLevel = (leftLevel ^ 128) & leftLevel
            }else{ leftLevel = getLevel(deviceName, "Left") }
            
            var rightLevel = data[messageType == "open" ? (flip ? 14 : 15) : 14]
            var rightCharging = 0
            if rightLevel != 255 {
                rightCharging = rightLevel > 100 ? 1 : 0
                rightLevel = (rightLevel ^ 128) & rightLevel
            }else{ rightLevel = getLevel(deviceName, "Right") }
            
            if !["Airpods Max", "Beats Solo Pro", "Beats Solo 3", "Beats Studio Pro"].contains(model) {
                if caseLevel != 255 { AirBatteryModel.updateDevice(Device(deviceID: deviceID, deviceType: "ap_case", deviceName: deviceName + " (Case)".local, deviceModel: model, batteryLevel: Int(caseLevel), isCharging: caseCharging, lastUpdate: now)) }
                
                if leftLevel != 255 && rightLevel != 255 && (abs(Int(leftLevel) - Int(rightLevel)) < twsMerge) && leftCharging == rightCharging {
                    AirBatteryModel.hideDevice(deviceName + " 🄻")
                    AirBatteryModel.hideDevice(deviceName + " 🅁")
                    AirBatteryModel.updateDevice(Device(deviceID: deviceID + "_All", deviceType: "ap_pod_all", deviceName: deviceName + " 🄻🅁", deviceModel: model, batteryLevel: Int(min(leftLevel, rightLevel)), isCharging: leftCharging, isHidden: false, parentName: deviceName + " (Case)".local, lastUpdate: now))
                } else {
                    AirBatteryModel.hideDevice(deviceName + " 🄻🅁")
                    if leftLevel != 255 { AirBatteryModel.updateDevice(Device(deviceID: deviceID + "_Left", deviceType: "ap_pod_left", deviceName: deviceName + " 🄻", deviceModel: model, batteryLevel: Int(leftLevel), isCharging: leftCharging, isHidden: false, parentName: deviceName + " (Case)".local ,lastUpdate: now)) }
                    if rightLevel != 255 { AirBatteryModel.updateDevice(Device(deviceID: deviceID + "_Right", deviceType: "ap_pod_right", deviceName: deviceName + " 🅁", deviceModel: model, batteryLevel: Int(rightLevel), isCharging: rightCharging, isHidden: false, parentName: deviceName + " (Case)".local, lastUpdate: now)) }
                }
            } else {
                if model == "Beats Studio Pro" {
                    AirBatteryModel.updateDevice(Device(deviceID: deviceID, deviceType: "ap_case", deviceName: deviceName, deviceModel: model, batteryLevel: Int(rightLevel), isCharging: rightCharging, lastUpdate: now))
                } else {
                    leftLevel = leftLevel != 255 ? leftLevel : 0
                    rightLevel = rightLevel != 255 ? rightLevel : 0
                    AirBatteryModel.updateDevice(Device(deviceID: deviceID, deviceType: "ap_case", deviceName: deviceName, deviceModel: model, batteryLevel: Int(max(rightLevel, leftLevel)), isCharging: rightCharging + leftCharging > 0 ? 1 : 0, lastUpdate: now))
                }
            }
            //print("Type: \(messageType), C:\(caseLevel), L:\(leftLevel), R:\(rightLevel), Flip:\(messageType == "open" ? "\(flip)" : "none")")
            //print("Raw Data: \(data.hexEncodedString())")
        }
    }
    
    private func findPairedEdifierDevice(mac: String) -> (name: String, connected: Bool)? {
        guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return nil }
        for dev in devices {
            let addr = (dev.addressString ?? "").replacingOccurrences(of: "-", with: ":").uppercased()
            if addr == mac {
                let name = (dev.name?.isEmpty == false) ? dev.name! : "Edifier TWS"
                return (name, dev.isConnected())
            }
        }
        return nil
    }

    private func handleEdifierDiscovery(peripheral: CBPeripheral, advertisementData: [String: Any], now: Double) -> Bool {
        let advServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let isEdifierMfg = (mfgData?.count ?? 0) >= 8 && mfgData![0] == 0xE0 && mfgData![1] == 0x07
        guard isEdifierMfg || advServices.contains(edifierAdvServiceUUID) else { return false }

        guard let data = mfgData, data.count >= 8, data[0] == 0xE0, data[1] == 0x07 else { return true }
        let mac = data[2..<8].map { String(format: "%02X", $0) }.joined(separator: ":")
        guard let paired = findPairedEdifierDevice(mac: mac), paired.connected else { return true }
        if AirBatteryModel.checkIfBlocked(name: paired.name) { return true }

        edifierMetaByPeripheral[peripheral.identifier] = EdifierMeta(mac: mac, name: paired.name)
        if edifierKnownUUIDs[mac] != peripheral.identifier.uuidString {
            edifierKnownUUIDs[mac] = peripheral.identifier.uuidString
            ud.set(edifierKnownUUIDs, forKey: edifierUUIDCacheKey)
        }
        let last = edifierLastQuery[peripheral.identifier] ?? 0
        if now - last < Double(50 * updateInterval) && AirBatteryModel.isManagedTWS(paired.name) {
            return true
        }

        if !self.peripherals.contains(where: { $0?.identifier == peripheral.identifier }) {
            self.peripherals.append(peripheral)
        }
        if peripheral.state == .connected, let writeChar = edifierWriteChars[peripheral.identifier] {
            sendEdifierTwsQuery(peripheral: peripheral, characteristic: writeChar)
        } else if peripheral.state == .disconnected {
            self.centralManager.connect(peripheral, options: nil)
        }
        return true
    }

    private func refreshKnownEdifierDevices() {
        guard readBTDevice else { return }
        for (mac, uuidStr) in edifierKnownUUIDs {
            if let uuid = UUID(uuidString: uuidStr), edifierMetaByPeripheral[uuid] == nil,
               let paired = findPairedEdifierDevice(mac: mac), paired.connected {
                edifierMetaByPeripheral[uuid] = EdifierMeta(mac: mac, name: paired.name)
            }
        }
        let now = Date().timeIntervalSince1970
        for (id, meta) in edifierMetaByPeripheral {
            guard let paired = findPairedEdifierDevice(mac: meta.mac), paired.connected else { continue }
            if AirBatteryModel.checkIfBlocked(name: paired.name) { continue }
            let last = edifierLastQuery[id] ?? 0
            if now - last < Double(50 * updateInterval) { continue }

            guard let peripheral = centralManager.retrievePeripherals(withIdentifiers: [id]).first else { continue }
            if !self.peripherals.contains(where: { $0?.identifier == id }) {
                self.peripherals.append(peripheral)
            }
            if peripheral.state == .connected, let writeChar = edifierWriteChars[id] {
                sendEdifierTwsQuery(peripheral: peripheral, characteristic: writeChar)
            } else if peripheral.state == .disconnected {
                centralManager.connect(peripheral, options: nil)
            }
        }
    }

    private func sendEdifierTwsQuery(peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        edifierLastQuery[peripheral.identifier] = Date().timeIntervalSince1970
        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(edifierQueryTwsState, for: characteristic, type: writeType)
    }

    private func handleEdifierNotification(peripheral: CBPeripheral, data: Data) {
        guard let meta = edifierMetaByPeripheral[peripheral.identifier] else { return }
        guard data.count >= 6 else { return }
        guard data[0] == 0xBB || data[0] == 0xCC, data[1] == 0xEC, data[2] == 0xF2 else { return }
        let payloadLen = (Int(data[3]) << 8) | Int(data[4])
        guard payloadLen >= 5, data.count >= 5 + payloadLen + 1 else { return }

        var checksum = 0
        for i in 0..<(5 + payloadLen) {
            checksum = (checksum + Int(data[i])) & 0xFF
        }
        guard checksum == Int(data[5 + payloadLen]) else { return }

        let rawPayload = Array(data[5..<(5 + payloadLen)])
        let xorPayload = rawPayload.map { $0 ^ 0xA5 }
        let plain: [UInt8]
        if xorPayload[0] <= 0x03 && xorPayload[1] <= 100 && xorPayload[2] <= 100 {
            plain = xorPayload
        } else if rawPayload[0] <= 0x03 && rawPayload[1] <= 100 && rawPayload[2] <= 100 {
            plain = rawPayload
        } else {
            return
        }

        let leftLevel = (1...100).contains(plain[1]) ? Int(plain[1]) : 255
        let rightLevel = (1...100).contains(plain[2]) ? Int(plain[2]) : 255
        let caseRaw = Int(plain[3])
        let caseOffline = plain[4] == 0x03
        if !caseOffline && (1...100).contains(caseRaw) {
            edifierCachedCaseLevels[meta.name] = caseRaw
            ud.set(edifierCachedCaseLevels, forKey: edifierCaseCacheKey)
        }
        let caseLevel = (!caseOffline && (1...100).contains(caseRaw)) ? caseRaw : (edifierCachedCaseLevels[meta.name] ?? 255)
        guard leftLevel != 255 || rightLevel != 255 || caseLevel != 255 else { return }

        let now = Date().timeIntervalSince1970
        let displayName = meta.name
        let caseDisplayName = displayName + " (Case)".local
        let model = "Edifier TWS"
        let podParent = caseLevel != 255 ? caseDisplayName : ""

        AirBatteryModel.registerManagedTWS(displayName)
        if caseLevel != 255 {
            AirBatteryModel.updateDevice(Device(deviceID: meta.mac + "_Case", deviceType: "ap_case", deviceName: caseDisplayName, deviceModel: model, batteryLevel: caseLevel, isCharging: 0, lastUpdate: now))
        }

        if leftLevel != 255 && rightLevel != 255 && abs(leftLevel - rightLevel) < twsMerge {
            AirBatteryModel.hideDevice(displayName + " 🄻")
            AirBatteryModel.hideDevice(displayName + " 🅁")
            AirBatteryModel.updateDevice(Device(deviceID: meta.mac + "_All", deviceType: "ap_pod_all", deviceName: displayName + " 🄻🅁", deviceModel: model, batteryLevel: min(leftLevel, rightLevel), isCharging: 0, isHidden: false, parentName: podParent, lastUpdate: now))
        } else {
            AirBatteryModel.hideDevice(displayName + " 🄻🅁")
            if leftLevel != 255 {
                AirBatteryModel.updateDevice(Device(deviceID: meta.mac + "_Left", deviceType: "ap_pod_left", deviceName: displayName + " 🄻", deviceModel: model, batteryLevel: leftLevel, isCharging: 0, isHidden: false, parentName: podParent, lastUpdate: now))
            }
            if rightLevel != 255 {
                AirBatteryModel.updateDevice(Device(deviceID: meta.mac + "_Right", deviceType: "ap_pod_right", deviceName: displayName + " 🅁", deviceModel: model, batteryLevel: rightLevel, isCharging: 0, isHidden: false, parentName: podParent, lastUpdate: now))
            }
        }

        AirBatteryModel.writeData()
        WidgetCenter.shared.reloadAllTimelines()
    }
    
    func getPaired() -> [String]{
        var paired:[String] = []
        //guard let result = process(path: "/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"]) else { return paired }
        if let json = try? JSONSerialization.jsonObject(with: Data(SPBluetoothDataModel.shared.data.utf8), options: []) as? [String: Any],
        let SPBluetoothDataTypeRaw = json["SPBluetoothDataType"] as? [Any],
        let SPBluetoothDataType = SPBluetoothDataTypeRaw[0] as? [String: Any]{
            if let device_connected = SPBluetoothDataType["device_connected"] as? [Any]{
                for device in device_connected{
                    let d = device as! [String: Any]
                    if let key = d.keys.first { paired.append(key) }
                }
            }
            if let device_connected = SPBluetoothDataType["device_not_connected"] as? [Any]{
                for device in device_connected{
                    let d = device as! [String: Any]
                    if let key = d.keys.first { paired.append(key) }
                }
            }
        }
        return paired
    }
}
