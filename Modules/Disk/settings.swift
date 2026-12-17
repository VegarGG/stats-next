//
//  settings.swift
//  Disk
//
//  Created by Serhiy Mytrovtsiy on 12/05/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

var textWidgetHelp = """
<h2>Description</h2>
You can use a combination of any of the variables.
<h3>Examples:</h3>
<ul>
<li>$capacity.free/$capacity.total</li>
<li>↓ $ssd.read ↑ $ssd.write · $ssd.temperature · USB-C $ssd.power</li>
<li>Free: $capacity.free ($percentage.used)</li>
<li>Used: $capacity.used ($percentage.used)</li>
</ul>
<h2>Available variables</h2>
<ul>
<li><b>$capacity.free</b>: <small>Free space of active drive.</small></li>
<li><b>$capacity.used</b>: <small>Used space of active drive.</small></li>
<li><b>$capacity.total</b>: <small>Total space of active drive.</small></li>
<li><b>$percentage.free</b>: <small>Free space (percentage) of active drive.</small></li>
<li><b>$percentage.used</b>: <small>Used space (percentage) of active drive.</small></li>
</ul>
<h3>External SSDs</h3>
<p>Choose a volume under Disk to show. The following values cover its physical SSD. A dash indicates an unavailable reading.</p>
<ul>
<li><b>$ssd.read</b> and <b>$ssd.write</b> show live transfer speeds.</li>
<li><b>$ssd.capacity</b> shows the whole device capacity.</li>
<li><b>$ssd.temperature</b> shows the SMART temperature.</li>
<li><b>$ssd.lifetimeRead</b> and <b>$ssd.lifetimeWrite</b> show SMART lifetime transfers.</li>
<li><b>$ssd.power</b> shows USB-C port power from the Mac, including other devices on that port and excluding any separate power supply.</li>
</ul>
"""

internal class Settings: NSStackView, Settings_v, NSTextFieldDelegate {
    private let title: String
    
    private var removableState: Bool = false
    private var updateIntervalValue: Int = 10
    private var updateSMARTIntervalValue: Int = 30
    private var numberOfProcesses: Int = 5
    private var baseValue: String = "byte"
    private var speedUnitValue: String = NetworkSpeedUnitAuto
    private var SMARTState: Bool = true
    private var ATASMARTState: Bool = false
    private var textValue: String = "$capacity.free/$capacity.total"
    
    public var selectedDiskHandler: () -> Void = {}
    public var callback: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var setSMARTInterval: ((_ value: Int) -> Void) = {_ in }
    public var callbackWhenUpdateNumberOfProcesses: (() -> Void) = {}
    
    private var selectedDisk: String
    private var button: NSPopUpButton?
    private var diskNames: [String] = []
    
    private let textWidgetHelpPanel: HelpHUD = HelpHUD(textWidgetHelp)
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        
        self.selectedDisk = Store.shared.string(key: "\(self.title)_disk", defaultValue: "")
        self.removableState = Store.shared.bool(key: "\(self.title)_removable", defaultValue: self.removableState)
        self.updateIntervalValue = Store.shared.int(key: "\(self.title)_updateInterval", defaultValue: self.updateIntervalValue)
        self.updateSMARTIntervalValue = Store.shared.int(key: "\(self.title)_updateSMARTInterval", defaultValue: self.updateSMARTIntervalValue)
        self.numberOfProcesses = Store.shared.int(key: "\(self.title)_processes", defaultValue: self.numberOfProcesses)
        self.baseValue = Store.shared.string(key: "\(self.title)_base", defaultValue: self.baseValue)
        self.speedUnitValue = networkSpeedUnit(from: Store.shared.string(key: "\(self.title)_speedUnit", defaultValue: self.speedUnitValue)).key
        self.SMARTState = Store.shared.bool(key: "\(self.title)_SMART", defaultValue: self.SMARTState)
        self.ATASMARTState = Store.shared.bool(key: "\(self.title)_ATASMART", defaultValue: self.ATASMARTState)
        self.textValue = Store.shared.string(key: "\(self.title)_textWidgetValue", defaultValue: self.textValue)
        
        super.init(frame: NSRect.zero)
        
        self.orientation = .vertical
        self.spacing = Constants.Settings.margin
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func load(widgets: [widget_t]) {
        self.subviews.forEach{ $0.removeFromSuperview() }
        
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Update interval"), component: self.selectView(
                action: #selector(self.changeUpdateInterval),
                items: ReaderUpdateIntervals,
                selected: "\(self.updateIntervalValue)"
            ))
        ]))
        
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Number of top processes"), component: self.selectView(
                action: #selector(self.changeNumberOfProcesses),
                items: NumbersOfProcesses.map{ KeyValue_t(key: "\($0)", value: "\($0)") },
                selected: "\(self.numberOfProcesses)"
            ))
        ]))
        
        self.button = self.selectView(
            action: #selector(self.handleSelection),
            items: [],
            selected: ""
        )
        self.updateDiskMenu()
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Disk to show"), component: self.button!),
            PreferencesRow(localizedString("Show removable disks"), component: self.switchView(
                action: #selector(self.toggleRemovable),
                state: self.removableState
            ))
        ]))
        
        if widgets.contains(.speed) || widgets.contains(.text) {
            self.addArrangedSubview(PreferencesSection([
                PreferencesRow(localizedString("Base"), component: self.selectView(
                    action: #selector(self.toggleBase),
                    items: SpeedBase,
                    selected: self.baseValue
                )),
                PreferencesRow(localizedString("Units"), component: self.selectView(
                    action: #selector(self.toggleSpeedUnit),
                    items: NetworkSpeedUnits,
                    selected: self.speedUnitValue
                ))
            ]))
        }
        
        self.addArrangedSubview(PreferencesSection(title: "SMART", [
            PreferencesRow("SMART", component: self.switchView(
                action: #selector(self.toggleSMART),
                state: self.SMARTState
            )),
            PreferencesRow(localizedString("Update interval"), component: self.selectView(
                action: #selector(self.changeSMARTUpdateInterval),
                items: ReaderUpdateIntervals,
                selected: "\(self.updateSMARTIntervalValue)"
            )),
            PreferencesRow("ATA SMART", component: self.switchView(
                action: #selector(self.toggleATASMART),
                state: self.ATASMARTState
            ))
        ]))
        
        if widgets.contains(where: { $0 == .text }) {
            let textField = self.inputField(id: "text", value: self.textValue, placeholder: localizedString("This will be visible in the text widget"))
            self.addArrangedSubview(PreferencesSection([
                PreferencesRow(localizedString("Text widget value"), component: textField) { [weak self] in
                    self?.textWidgetHelpPanel.show()
                }
            ]))
        }
    }
    
    internal func setList(_ list: Disks) {
        DispatchQueue.main.async(execute: {
            self.diskNames = list.map { $0.mediaName }
            self.updateDiskMenu()
        })
    }
    
    private func updateDiskMenu() {
        guard let button = self.button, self.diskNames != button.itemTitles else { return }
        button.removeAllItems()
        button.addItems(withTitles: self.diskNames)
        if self.diskNames.contains(self.selectedDisk) {
            button.selectItem(withTitle: self.selectedDisk)
        }
    }
    
    private func inputField(id: String, value: String, placeholder: String) -> NSView {
        let field: NSTextField = NSTextField()
        field.identifier = NSUserInterfaceItemIdentifier(id)
        field.widthAnchor.constraint(equalToConstant: 250).isActive = true
        field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        field.textColor = .textColor
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.focusRingType = .none
        field.stringValue = value
        field.delegate = self
        field.placeholderString = placeholder
        return field
    }
    
    @objc private func changeNumberOfProcesses(_ sender: NSMenuItem) {
        if let value = Int(sender.title) {
            self.numberOfProcesses = value
            Store.shared.set(key: "\(self.title)_processes", value: value)
            self.callbackWhenUpdateNumberOfProcesses()
        }
    }
    @objc private func handleSelection(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem else { return }
        self.selectedDisk = item.title
        Store.shared.set(key: "\(self.title)_disk", value: item.title)
        self.selectedDiskHandler()
    }
    @objc private func toggleRemovable(_ sender: NSControl) {
        self.removableState = controlState(sender)
        Store.shared.set(key: "\(self.title)_removable", value: self.removableState)
        self.callback()
    }
    @objc private func changeUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.setUpdateInterval(value: value)
    }
    @objc private func changeSMARTUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.updateSMARTIntervalValue = value
        Store.shared.set(key: "\(self.title)_updateSMARTInterval", value: value)
        self.setSMARTInterval(value)
    }
    public func setUpdateInterval(value: Int) {
        self.updateIntervalValue = value
        Store.shared.set(key: "\(self.title)_updateInterval", value: value)
        self.setInterval(value)
    }
    
    @objc private func toggleBase(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.baseValue = key
        Store.shared.set(key: "\(self.title)_base", value: self.baseValue)
    }
    @objc private func toggleSpeedUnit(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.speedUnitValue = networkSpeedUnit(from: key).key
        Store.shared.set(key: "\(self.title)_speedUnit", value: self.speedUnitValue)
    }
    @objc private func toggleSMART(_ sender: NSControl) {
        self.SMARTState = controlState(sender)
        Store.shared.set(key: "\(self.title)_SMART", value: self.SMARTState)
        self.callback()
    }
    @objc private func toggleATASMART(_ sender: NSControl) {
        self.ATASMARTState = controlState(sender)
        Store.shared.set(key: "\(self.title)_ATASMART", value: self.ATASMARTState)
        self.callback()
    }
    
    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField {
            if field.identifier == NSUserInterfaceItemIdentifier("text") {
                self.textValue = field.stringValue
                Store.shared.set(key: "\(self.title)_textWidgetValue", value: self.textValue)
            }
        }
    }
}
