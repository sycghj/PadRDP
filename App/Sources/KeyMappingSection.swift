import PadRDPCore
import SwiftUI

struct KeyMappingSection: View {
    @Binding var mappings: [KeyMapping]
    @State private var editing: KeyMapping?

    var body: some View {
        Section {
            ForEach(mappings) { rule in
                Button(rule.label) { editing = rule }
            }
            .onDelete { mappings.remove(atOffsets: $0) }
            Button {
                editing = KeyMapping(
                    source: KeyChord(HIDKeyboardUsage.digit1, modifiers: [.alt]),
                    target: KeyChord(HIDKeyboardUsage.f1, modifiers: [.shift])
                )
            } label: {
                Label("添加映射", systemImage: "plus")
            }
        } header: {
            Text("自定义按键与组合键")
        } footer: {
            Text("点按编辑，左滑删除，最后点“保存生效”。按实体修饰键精确匹配，优先于内置规则。系统未交给应用的按键无法改映射。")
        }
        .sheet(item: $editing) { rule in
            KeyMappingEditor(original: rule, mappings: $mappings)
        }
    }
}

private struct KeyMappingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding private var mappings: [KeyMapping]
    @State private var rule: KeyMapping

    init(original: KeyMapping, mappings: Binding<[KeyMapping]>) {
        _mappings = mappings
        _rule = State(initialValue: original)
    }

    var body: some View {
        NavigationStack {
            Form {
                chordSection($rule.source, isTarget: false)
                chordSection($rule.target, isTarget: true)
                Section {
                    Text(rule.label).font(.headline)
                    if !rule.canSave(in: mappings) {
                        Text("请更换重复或无效的按键。").foregroundStyle(.red)
                    }
                } footer: {
                    Text("单键映射支持按住和松开。涉及组合键时，每次按下主键只触发一次。左右修饰键都可触发，单独按 Shift 仍然直通。")
                }
            }
            .navigationTitle("编辑按键映射")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if let index = mappings.firstIndex(where: { $0.id == rule.id }) {
                            mappings[index] = rule
                        } else {
                            mappings.append(rule)
                        }
                        dismiss()
                    }
                    .disabled(!rule.canSave(in: mappings))
                }
            }
        }
    }

    private func chordSection(_ chord: Binding<KeyChord>, isTarget: Bool) -> some View {
        Section(isTarget ? "发送到 Windows" : "实体键盘输入") {
            Picker("主键", selection: chord.usage) {
                ForEach(KeyChord.availableKeys, id: \.self) { usage in
                    Text(KeyChord.keyName(usage)).tag(usage)
                }
            }
            .pickerStyle(.navigationLink)
            HStack {
                ForEach(ShortcutModifier.allCases, id: \.self) { modifier in
                    Toggle(modifier.label(isTarget: isTarget), isOn: Binding(
                        get: { chord.wrappedValue.modifiers.contains(modifier) },
                        set: { enabled in
                            if enabled {
                                chord.wrappedValue.modifiers.insert(modifier)
                            } else {
                                chord.wrappedValue.modifiers.remove(modifier)
                            }
                        }
                    ))
                    .toggleStyle(.button)
                }
            }
        }
    }
}
