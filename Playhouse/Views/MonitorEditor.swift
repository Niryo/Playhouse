import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

struct MonitorEditor: PHView {
    @PHState private var configuration: MonitorConfiguration
    @PHState private var interval: String
    @PHState private var timeout: String
    @PHState private var ttl: String
    @PHState private var error: String?
    @PHState private var isSaving = false
    let onSave: (MonitorConfiguration) async throws -> Void

    init(configuration: MonitorConfiguration, onSave: @escaping (MonitorConfiguration) async throws -> Void) {
        _configuration = PHState(initialValue: configuration)
        _interval = PHState(initialValue: String(configuration.intervalSeconds))
        _timeout = PHState(initialValue: String(configuration.timeoutSeconds))
        _ttl = PHState(initialValue: configuration.ttlSeconds.map(String.init) ?? "")
        self.onSave = onSave
    }

    var body: some PHView {
        AtomScroll(props: ScrollProps(spacing: 12), common: AtomCommon(testID: "monitor-editor-scroll")) {
            AtomText(props: TextProps(text: "Enabled monitors run unattended with your local user permissions.", size: 12, color: "secondary"))
            field("Name", id: "monitor-name", text: $configuration.name)
            field("Working directory", id: "monitor-directory", text: $configuration.workingDirectory)
            AtomStack(props: StackProps(axis: "h", spacing: 10)) {
                field("Interval (seconds)", id: "monitor-interval", text: $interval)
                field("Timeout (seconds)", id: "monitor-timeout", text: $timeout)
                field("TTL (optional seconds)", id: "monitor-ttl", text: $ttl)
            }
            step("Stop condition", id: "monitor-stop", value: $configuration.stopCondition)
            step("Action", id: "monitor-action", value: $configuration.action)
            if configuration.action.kind == .prompt || configuration.stopCondition.kind == .prompt {
                AtomText(props: TextProps(text: "Provider", size: 12, weight: "semibold"))
                AtomSegmented(
                    selection: PHBinding(get: { configuration.provider ?? .codex }, set: { configuration.provider = $0 }),
                    options: ConversationProvider.allCases, label: { $0.displayName },
                    common: AtomCommon(testID: "monitor-provider", label: "Provider")
                )
            }
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomToggle(props: ToggleProps(isOn: configuration.deleteWhenDone),
                           common: AtomCommon(testID: "monitor-delete-when-done", label: "Delete when done"),
                           onToggle: { configuration.deleteWhenDone.toggle() })
                AtomText(props: TextProps(text: "Delete when done", size: 12))
            }
        }
        if let error {
            AtomText(props: TextProps(text: error, size: 12, color: "red"),
                     common: AtomCommon(testID: "monitor-editor-error", fillWidth: true))
        }
        AtomButton(props: ButtonProps(style: "automatic", disabled: isSaving),
                   common: AtomCommon(testID: "monitor-save"), action: save) {
            AtomText(props: TextProps(text: isSaving ? "Saving…" : "Save Monitor", weight: "semibold"))
        }
    }

    private func field(_ label: String, id: String, text: PHBinding<String>) -> some PHView {
        AtomStack(props: StackProps(spacing: 3, align: "leading"), common: AtomCommon(fillWidth: true)) {
            AtomText(props: TextProps(text: label, size: 12, weight: "semibold"))
            AtomTextField(props: TextFieldProps(text: text.wrappedValue),
                          common: AtomCommon(testID: id, label: label, fillWidth: true),
                          onChange: { text.wrappedValue = $0 })
        }
    }

    private func step(_ title: String, id: String, value: PHBinding<MonitorStep>) -> some PHView {
        AtomStack(props: StackProps(spacing: 5, align: "leading"), common: AtomCommon(fillWidth: true)) {
            AtomStack(props: StackProps(axis: "h", spacing: 8)) {
                AtomText(props: TextProps(text: title, size: 12, weight: "semibold"))
                AtomSpacer()
                AtomSegmented(selection: value.kind, options: MonitorStep.Kind.allCases,
                              label: { $0 == .script ? "Bash" : "Prompt" },
                              common: AtomCommon(testID: "\(id)-type", label: "\(title) type"))
            }
            AtomTextField(
                props: TextFieldProps(text: value.wrappedValue.text, multiline: true,
                                      design: value.wrappedValue.kind == .script ? "monospaced" : nil, lineLimit: 5),
                common: AtomCommon(testID: id, label: title, fillWidth: true),
                onChange: { value.text.wrappedValue = $0 }
            )
        }
    }

    private func save() {
        guard !isSaving else { return }
        var config = configuration
        config.intervalSeconds = Int(interval) ?? 0
        config.timeoutSeconds = Int(timeout) ?? 0
        config.ttlSeconds = ttl.isEmpty ? nil : Int(ttl) ?? 0
        if config.provider == nil, config.action.kind == .prompt || config.stopCondition.kind == .prompt {
            config.provider = .codex
        }
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                try await onSave(config)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
