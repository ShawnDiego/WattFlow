#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '/^@MainActor/,$d' App/WattFlow.swift >"$tmp/main.swift"
cat >>"$tmp/main.swift" <<'SWIFT'
func sensor(_ key:String,_ value:Double)->HIDSensors.Reading {
    .init(id:0,name:"Charger "+key,key:key,usage:2,value:value)
}
let usb = [sensor("VQ0u",9),sensor("IQ0u",2),sensor("IQ0u",3)]
let battery = [sensor("IQ0B",4),sensor("VP0u",4.2)]
let s = Sample(usb+battery,connected:true)
precondition(s.watts == 22.5 && s.battery == 16.8)
precondition(Sample().watts == nil)
precondition(Sample(battery).battery == nil)
precondition(Sample([sensor("VQ0u",5),sensor("IQ0u",0)]).watts == 0)
precondition(Sample([sensor("VQ0u",5),sensor("IQ0u",.nan)]).watts == nil)
precondition(Sample([sensor("VQ1u",9)]+battery,connected:true).watts == nil)
precondition(Sample([sensor("TG0C",32),sensor("TG0H",34),sensor("TG0B",48)]).temp == 34)
let wireless = Sample([sensor("VQ1u",9)]+battery,connected:true)
precondition(wireless.useCell && wireless.plotted == 16.8)
precondition(Sample(battery,connected:true).plotted == 16.8)
precondition(Sample([sensor("VQ1u",9)],connected:true).plotted == nil)
precondition(s.plotted == 22.5)
let temperatureReadings = [
    HIDSensors.Reading(id:3,name:"PMU",key:"TP1b",usage:5,value:42),
    HIDSensors.Reading(id:1,name:"Battery",key:"TG0B",usage:5,value:36),
    HIDSensors.Reading(id:2,name:"Battery",key:"TG0B",usage:5,value:37),
    HIDSensors.Reading(id:4,name:"Current",key:"IQ0B",usage:2,value:2)
]
let temperatures = Sample(temperatureReadings).temperatures
precondition(temperatures.map(\.id) == [1,2,3])
precondition(temperatures.map(\.value) == [36,37,42])
func temperature(_ name:String)->HIDSensors.Reading {
    .init(id:0,name:name,key:"",usage:5,value:30)
}
precondition(temperature("gas gauge battery").chineseTemperatureName == "电池电量计温度")
precondition(temperature("PMU tdie12").chineseTemperatureName == "电源管理芯片温度 12")
precondition(temperature("PMU tdev2").chineseTemperatureName == "电源管理传感器 tdev2")
precondition(temperature("Unknown").chineseTemperatureName == "其他温度传感器")
precondition(temperature("gas gauge battery").temperatureGroup == .battery)
precondition(temperature("Charger TQ0j").temperatureGroup == .charging)
precondition(temperature("NAND CH0 temp").temperatureGroup == .flash)
precondition(temperature("PMU tdie12").temperatureGroup == .powerDie)
precondition(temperature("PMU tdev2").temperatureGroup == .powerOther)
precondition(temperature("AppleHapticsSupportTemperatureReporter").temperatureGroup == .haptics)
precondition(temperature("Unknown").temperatureGroup == .other)
let stableID = HIDSensors.Reading.identity(name:"gas gauge battery",key:"TG0B",usage:5,ordinal:0)
let firstReading = HIDSensors.Reading(id:4,name:"gas gauge battery",key:"TG0B",usage:5,value:36,identity:stableID)
let returnedReading = HIDSensors.Reading(id:19,name:"gas gauge battery",key:"TG0B",usage:5,value:37,identity:stableID)
let firstTime = Date(timeIntervalSince1970:1_000)
let secondTime = Date(timeIntervalSince1970:1_001)
var catalog = TemperatureCatalog()
catalog.update([firstReading],at:firstTime)
precondition(catalog.sensors.count == 1 && catalog.sensors[0].available)
let availableCache = try! JSONDecoder().decode([TemperatureSnapshot].self,from:JSONEncoder().encode(catalog.sensors))
precondition(!TemperatureCatalog(previous:availableCache).sensors[0].available)
catalog.update([],at:secondTime)
precondition(catalog.sensors.count == 1 && !catalog.sensors[0].available && catalog.sensors[0].lastSeen == firstTime && catalog.sensors[0].reading.value == 36)
let cached = try! JSONDecoder().decode([TemperatureSnapshot].self,from:JSONEncoder().encode(catalog.sensors))
var restored = TemperatureCatalog(previous:cached)
precondition(restored.sensors.count == 1 && !restored.sensors[0].available && restored.sensors[0].id == stableID)
restored.update([returnedReading],at:secondTime)
precondition(restored.sensors.count == 1 && restored.sensors[0].available && restored.sensors[0].reading.value == 37 && restored.sensors[0].lastSeen == secondTime)
let siblingID = HIDSensors.Reading.identity(name:"gas gauge battery",key:"TG0B",usage:5,ordinal:1)
precondition(stableID != siblingID)
precondition(temperature("PMU tcal").temperatureDescription.contains("不一定是实时温度"))
print("31 checks passed")
SWIFT
xcrun swiftc App/HIDSensors.swift App/Formatting.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
