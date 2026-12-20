import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

struct MonitorEditor: PHView {
    private enum TriggerType: String, CaseIterable {
        case interval = "On interval"
        case events = "On event"
    }

    @PHState private var configuration: MonitorConfiguration
    @PHState private var modelCatalog: (directory: String, models: [ConversationModelOption])?
    @PHState private var modelPickerOpen = false
    @PHState private var triggerType: TriggerType
    @PHState private var eventQuery = ""
    @PHFocusState private var eventSearchFocused: Bool
    @PHState private var eventDraft: MonitorEventTrigger
    @PHState private var interval: String
    @PHState private var timeout: String
    @PHState private var ttl: String
    @PHState private var error: String?
    @PHState private var isSaving = false
    let onSave: (MonitorConfiguration) async throws -> Void

    init(configuration: MonitorConfiguration, onSave: @escaping (MonitorConfiguration) async throws -> Void) {
        _configuration = PHState(initialValue: configuration)
        _triggerType = PHState(initialValue: configuration.eventTrigger == nil ? .interval : .events)
        _eventDraft = PHState(initialValue: configuration.eventTrigger ?? MonitorEventTrigger(names: []))
        _interval = PHState(initialValue: String(configuration.intervalSeconds))
        _timeout = PHState(initialValue: String(configuration.timeoutSeconds))
        _ttl = PHState(initialValue: configuration.ttlSeconds.map(String.init) ?? "")
        self.onSave = onSave
    }

    var body: some PHView {
        AtomScroll(props: ScrollProps(spacing: 16), common: AtomCommon(testID: "monitor-editor-scroll")) {
            section("Name") {
                AtomTextField(props: TextFieldProps(text: configuration.name),
                              common: AtomCommon(testID: "monitor-name", label: "Name", fillWidth: true),
                              onChange: { configuration.name = $0 })
            }
            section("Trigger") {
                triggerRow(.interval, id: "monitor-trigger-type-0") {
                    AtomTextField(props: TextFieldProps(text: interval),
                                  common: AtomCommon(testID: "monitor-interval", label: "Interval in seconds", width: 72),
                                  onChange: { interval = $0 })
                    AtomText(props: TextProps(text: "seconds", size: 12, color: "secondary"))
                }
                triggerRow(.events, id: "monitor-trigger-type-1") {
                    eventPicker
                }
            }
            section("Action") {
                AtomSegmented(selection: $configuration.action.kind, options: MonitorStep.Kind.allCases,
                              label: { $0 == .script ? "Bash" : "Prompt" },
                              common: AtomCommon(testID: "monitor-action-type", label: "Action type"))
                AtomTextField(
                    props: TextFieldProps(text: configuration.action.text,
                                          placeholder: configuration.action.kind == .script ? "Enter a Bash command" : "Enter a prompt",
                                          multiline: true, design: configuration.action.kind == .script ? "monospaced" : nil,
                                          lineLimit: 5, minimumLines: 3),
                    common: AtomCommon(testID: "monitor-action", label: "Action", fillWidth: true),
                    onChange: { configuration.action.text = $0 }
                )
                if configuration.action.kind == .prompt {
                    promptControls
                }
            }
            section("Options") {
                field("Working directory", id: "monitor-directory", text: $configuration.workingDirectory)
                AtomStack(props: StackProps(axis: "h", spacing: 10)) {
                    field("Timeout (seconds)", id: "monitor-timeout", text: $timeout)
                    field("Lifetime (optional seconds)", id: "monitor-ttl", text: $ttl)
                }
                if triggerType == .events {
                    toggle("Run once", id: "monitor-run-once", isOn: eventDraft.once == true) {
                        eventDraft.once = eventDraft.once != true
                    }
                }
                toggle("Delete when done", id: "monitor-delete-when-done", isOn: configuration.deleteWhenDone) {
                    configuration.deleteWhenDone.toggle()
                }
            }
        }
        if let error {
            AtomText(props: TextProps(text: error, size: 12, color: "red"),
                     common: AtomCommon(testID: "monitor-editor-error", fillWidth: true))
        }
        AtomStack(props: StackProps(axis: "h"), common: AtomCommon(fillWidth: true)) {
            AtomSpacer()
            AtomButton(props: ButtonProps(style: "prominent", disabled: isSaving, shortcut: AppShortcut.save),
                       common: AtomCommon(testID: "monitor-save"), action: save) {
                AtomText(props: TextProps(text: "Save"))
            }
        }
    }

    private var promptControls: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 12)) {
            AtomMenu(
                props: MenuProps(
                    color: "accent", text: provider.displayName, textSize: 12, textWeight: "medium",
                    indicator: true, items: [ConversationProvider.allCases.map { option in
                        .init(id: option.rawValue, title: option.displayName, testID: "monitor-provider-\(option.rawValue)",
                              checked: option == provider)
                    }]
                ),
                common: AtomCommon(testID: "monitor-provider", label: "Provider: \(provider.displayName)", value: provider.displayName),
                onMenu: { id in
                    guard let selected = ConversationProvider(rawValue: id), selected != provider else { return }
                    configuration.provider = selected
                    configuration.model = nil
                    modelCatalog = nil
                    modelPickerOpen = false
                }
            )
            ComposerModelPicker(
                picker: modelPicker, prefix: "monitor-",
                customModel: PHBinding(get: { configuration.model ?? "" }, set: { configuration.model = $0 }),
                toggle: toggleModelPicker,
                dismiss: { modelPickerOpen = false },
                selectModel: selectModel,
                selectEffort: { configuration.effort = ConversationEffort(rawValue: $0) }
            )
        }
        .task(id: provider) {
            if configuration.model != nil { await loadModels() }
        }
    }

    private var provider: ConversationProvider { configuration.provider ?? .codex }

    private var modelOptions: [ConversationModelOption] {
        guard let modelCatalog, modelCatalog.directory == configuration.workingDirectory else { return [] }
        return modelCatalog.models
    }

    private var modelPicker: ComposerModel.ModelPicker {
        let modelID = configuration.model ?? ""
        let name = modelOptions.first { $0.id == modelID }?.name ?? (modelID.isEmpty ? "Provider default" : modelID)
        let effort = configuration.effort?.title ?? "Default"
        let models = [ConversationModelOption(id: "", name: "Provider default", isDefault: true)] + modelOptions
        let supported = modelOptions.effortChoices(for: modelID)
        let efforts = ConversationEffort.allCases.filter { supported.contains($0) || $0 == configuration.effort }
        let providerDefault = ComposerModel.Option(value: "", label: "Default")
        return .init(
            name: name, effort: effort, label: "Model: \(name), effort: \(effort)",
            open: modelPickerOpen,
            models: models.map { option in
                .init(id: option.id, title: option.name, checked: option.id == modelID, icon: nil,
                      help: "Select \(option.name)", testID: option.id.isEmpty ? "model-option-default" : "model-option-\(option.id)")
            },
            effortChoices: [providerDefault] + efforts.map { .init(value: $0.rawValue, label: $0.title) },
            selectedEffort: configuration.effort?.rawValue ?? ""
        )
    }

    private func selectModel(_ id: String) {
        configuration.model = id.isEmpty ? nil : id
        if let effort = configuration.effort, !modelOptions.effortChoices(for: id).contains(effort) {
            configuration.effort = nil
        }
    }

    private func toggleModelPicker() {
        modelPickerOpen.toggle()
        guard modelPickerOpen else { return }
        Task { await loadModels() }
    }

    private func loadModels() async {
        let selected = provider
        let directory = configuration.workingDirectory
        guard let models: [ConversationModelOption] = try? await DaemonClient().call("monitor.models", [
            "provider": .string(selected.rawValue), "workingDirectory": .string(directory)
        ]).decoded(), !Task.isCancelled, provider == selected, configuration.workingDirectory == directory else { return }
        modelCatalog = (directory, models.filter { $0.id != "default" && !$0.id.isEmpty })
    }

    private func triggerRow<Content: PHView>(
        _ type: TriggerType, id: String, @PHViewBuilder content: @escaping () -> Content
    ) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 10, align: "top"), common: AtomCommon(fillWidth: true)) {
            AtomButton(props: ButtonProps(style: "plain"),
                       common: AtomCommon(testID: id, label: type.rawValue, value: triggerType == type ? "Selected" : "Not selected", width: 100, frameAlign: "leading"),
                       action: { triggerType = type }) {
                AtomLabel(props: LabelProps(text: type.rawValue,
                                            icon: (triggerType == type ? PHIcon.largecircleFillCircle : PHIcon.circle).name,
                                            size: 13))
            }
            if triggerType == type {
                content()
            }
        }
    }

    private var matchingEvents: [String] {
        let candidates = [MonitorEventTrigger.allEvents] + PlayhouseEventName.names
        let query = eventQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidates.filter { name in
            !eventDraft.names.contains(name) && (query.isEmpty || eventTitle(name).localizedCaseInsensitiveContains(query))
        }
    }

    private func eventTitle(_ name: String) -> String {
        name == MonitorEventTrigger.allEvents ? "All app events" : name
    }

    private var eventPicker: some PHView {
        AtomStack(props: StackProps(spacing: 6, align: "leading"), common: AtomCommon(fillWidth: true)) {
            PHForEach(eventDraft.names, id: \.self) { name in
                AtomButton(props: ButtonProps(style: "bordered"),
                           common: AtomCommon(testID: "monitor-remove-event-\(name)", label: "Remove \(eventTitle(name))"),
                           action: { toggleEvent(name) }) {
                    AtomText(props: TextProps(text: "\(eventTitle(name))  ×", size: 12))
                }
            }
            AtomTextField(props: TextFieldProps(text: eventQuery, placeholder: "Search app events"),
                          common: AtomCommon(testID: "monitor-events", label: "Search app events", fillWidth: true),
                          onChange: { eventQuery = $0 },
                          onSubmit: { if let first = matchingEvents.first { selectEvent(first) } },
                          onEscape: { eventQuery = ""; eventSearchFocused = false },
                          focus: $eventSearchFocused)
            if eventSearchFocused || !eventQuery.isEmpty {
                PHForEach(Array(matchingEvents.prefix(5)), id: \.self) { name in
                    let id = name == MonitorEventTrigger.allEvents ? "all" : name
                    AtomButton(props: ButtonProps(style: "plain"),
                               common: AtomCommon(testID: "monitor-event-\(id)", label: eventTitle(name)),
                               action: { selectEvent(name) }) {
                        AtomText(props: TextProps(text: eventTitle(name), size: 12))
                    }
                }
                if matchingEvents.isEmpty {
                    AtomText(props: TextProps(text: "No matching app events", size: 12, color: "secondary"))
                }
            }
            if !eventDraft.fields.isEmpty {
                AtomText(props: TextProps(text: "A legacy payload filter is active.", size: 12, color: "secondary"))
                AtomButton(props: ButtonProps(style: "plain"),
                           common: AtomCommon(testID: "monitor-unfilter-events"),
                           action: { eventDraft = MonitorEventTrigger(names: eventDraft.names, once: eventDraft.once) }) {
                    AtomText(props: TextProps(text: "Use unfiltered events"))
                }
            }
        }
    }

    private func selectEvent(_ name: String) {
        toggleEvent(name)
        eventQuery = ""
        eventSearchFocused = false
    }

    private func toggleEvent(_ name: String) {
        let wildcard = MonitorEventTrigger.allEvents
        var names = eventDraft.names
        if names.contains(name) {
            names.removeAll { $0 == name }
        } else if name == wildcard {
            names = [wildcard]
        } else {
            names.removeAll { $0 == wildcard }
            names.append(name)
        }
        eventDraft = MonitorEventTrigger(names: names, once: eventDraft.once)
    }

    private func section<Content: PHView>(_ title: String, @PHViewBuilder content: @escaping () -> Content) -> some PHView {
        AtomStack(props: StackProps(spacing: 8, align: "leading"), common: AtomCommon(fillWidth: true)) {
            AtomText(props: TextProps(text: title, size: 16, weight: "semibold"),
                     common: AtomCommon(testID: "monitor-heading-\(title.lowercased())"))
            AtomStack(props: StackProps(spacing: 8, align: "leading"),
                      common: AtomCommon(fillWidth: true, paddingLeading: 16)) {
                content()
            }
        }
    }

    private func toggle(_ title: String, id: String, isOn: Bool, action: @escaping () -> Void) -> some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8)) {
            AtomToggle(props: ToggleProps(isOn: isOn),
                       common: AtomCommon(testID: id, label: title), onToggle: action)
            AtomText(props: TextProps(text: title, size: 12))
        }
    }

    private func field(_ label: String, id: String, text: PHBinding<String>, placeholder: String? = nil) -> some PHView {
        AtomStack(props: StackProps(spacing: 3, align: "leading"), common: AtomCommon(fillWidth: true)) {
            AtomText(props: TextProps(text: label, size: 12, weight: "semibold"))
            AtomTextField(props: TextFieldProps(text: text.wrappedValue, placeholder: placeholder),
                          common: AtomCommon(testID: id, label: label, fillWidth: true),
                          onChange: { text.wrappedValue = $0 })
        }
    }

    private func save() {
        guard !isSaving else { return }
        var config = configuration
        config.eventTrigger = triggerType == .events ? eventDraft : nil
        if triggerType == .interval {
            config.intervalSeconds = Int(interval) ?? 0
        }
        config.timeoutSeconds = Int(timeout) ?? 0
        config.ttlSeconds = ttl.isEmpty ? nil : Int(ttl) ?? 0
        if config.provider == nil, config.action.kind == .prompt || config.stopCondition?.kind == .prompt {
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
