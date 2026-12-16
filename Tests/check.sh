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
print("11 checks passed")
SWIFT
xcrun swiftc App/HIDSensors.swift App/Formatting.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
