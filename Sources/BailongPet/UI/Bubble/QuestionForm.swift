import SwiftUI

private struct QuestionInput: NSViewRepresentable {
    let box: MessageInputBox
    func makeNSView(context: Context) -> MessageInputBox { box }
    func updateNSView(_ view: MessageInputBox, context: Context) {}
}

private final class QuestionChoices: ObservableObject {
    @Published var option: Int?
    @Published var skipped = false
    @Published var enabled = true
}

private struct QuestionPage: View {
    let question: TaskQuestion
    let page: Int
    let count: Int
    let width: CGFloat
    let scale: CGFloat
    let fontSize: CGFloat
    let editor: MessageInputBox
    @ObservedObject var choices: QuestionChoices
    let select: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            Text(L10n.format(.tasks, "questionForm.page", String(page + 1), String(count))
                 + (choices.skipped ? L10n.text(.tasks, "questionForm.page.2") : ""))
                .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
            Text(question.prompt).fixedSize(horizontal: false, vertical: true)
            if !question.options.isEmpty {
                Picker(question.prompt, selection: Binding<Int?>(
                    get: { choices.option }, set: { if let index = $0 { select(index) } }
                )) {
                    ForEach(question.options.indices, id: \.self) { index in
                        let option = question.options[index]
                        VStack(alignment: .leading, spacing: 3 * scale) {
                            Text("\(index + 1). " + option.title + (option.recommended ? L10n.text(.tasks, "questionForm.text.heading") : ""))
                            if let detail = option.detail, !detail.isEmpty {
                                Text(detail).foregroundStyle(.secondary).font(.system(size: max(10 * scale, fontSize - 2 * scale)))
                            }
                        }.fixedSize(horizontal: false, vertical: true).tag(Optional(index))
                    }
                    if question.allowsOther {Text(L10n.text(.tasks, "questionForm.title")).tag(Optional(question.options.count))}
                }
                .labelsHidden().pickerStyle(.radioGroup).petAccentTint().disabled(!choices.enabled)
            }
            if question.options.isEmpty || question.allowsOther {
                QuestionInput(box: editor).id(question.id).frame(height: 80 * scale)
            }
        }
        .font(.system(size: fontSize))
        .padding(.horizontal, 5 * scale)
        .padding(.top, 5 * scale)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(PetTheme())
    }
}

// 每个表单只拥有这一笔请求的草稿、题号和编辑器。卡片切换不会重建输入上下文。
final class QuestionForm: NSView {
    let questions: [TaskQuestion]
    private var scale: CGFloat, fontSize: CGFloat
    private let choices = QuestionChoices()
    private var selections = [String: Int]()
    private(set) var skippedIDs = Set<String>()
    private var inputs = [MessageEditor]()
    private var editors = [MessageInputBox]()
    private var host: NSHostingView<QuestionPage>?
    private var layoutPage: Int?
    private var needsReflow = true
    var isSubmitting = false {
        didSet {
            choices.enabled = !isSubmitting
            for input in inputs { input.update(font: .systemFont(ofSize: fontSize), editable: !isSubmitting) }
        }
    }
    private(set) var currentIndex = 0
    var onChange: () -> Void = {}, onNavigate: () -> Void = {}, onSubmit: () -> Void = {}, onSkipAll: () -> Void = {}
    var canGoBack: Bool { !isSubmitting && currentIndex > 0 }
    var canSkip: Bool { !isSubmitting && questions.indices.contains(currentIndex) }
    override var isFlipped: Bool { true }

    private func answer(at index: Int) -> String {
        let question = questions[index]
        let option = selections[question.id].flatMap { question.options.indices.contains($0) ? question.options[$0].title : nil }
        return [option ?? "", inputs[index].string.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
    var answers: [String: String] {
        var result = [String: String]()
        for (index, question) in questions.enumerated() where !skippedIDs.contains(question.id) {
            let reply = answer(at: index)
            if !reply.isEmpty { result[question.id] = reply }
        }
        return result
    }
    var isLast: Bool { currentIndex == questions.count - 1 }
    var complete: Bool { isLast && questions.indices.allSatisfy { skippedIDs.contains(questions[$0].id) || !answer(at: $0).isEmpty } }
    var actionTitle: String {
        L10n.text(.tasks, isLast ? (answers.isEmpty && complete ? "questionForm.answer.text" : "questionForm.answer.text.2") : "questionForm.answer.text.3")
    }
    var canAdvance: Bool {
        guard canSkip else { return false }
        return isLast ? complete : !answer(at: currentIndex).isEmpty || skippedIDs.contains(questions[currentIndex].id)
    }

    init(questions: [TaskQuestion], width: CGFloat, scale: CGFloat, fontSize: CGFloat) {
        self.questions = questions
        self.scale = scale
        self.fontSize = fontSize
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        for (index, question) in questions.enumerated() {
            let input = MessageEditor()
            let box = ChatViewLayout.inputBox(input)
            input.update(font: .systemFont(ofSize: fontSize), editable: true)
            input.placeholder = L10n.text(.tasks, question.options.isEmpty ? "questionForm.text" : "questionForm.text.2")
            input.setAccessibilityLabel(question.prompt + L10n.text(.tasks, "questionForm.text.3"))
            input.onTextChange = { [weak self] in self?.changedInput(index) }
            input.send = { [weak self] in self?.advance() }
            inputs.append(input)
            editors.append(box)
        }
        reflow(width: width)
    }
    required init?(coder: NSCoder) { fatalError() }

    func restoreDrafts(from previous: QuestionForm) {
        for (index, question) in questions.enumerated() {
            guard let old = previous.questions.firstIndex(where: { $0.id == question.id && $0.prompt == question.prompt }) else { continue }
            inputs[index].string = previous.inputs[old].string
            if let selection = previous.selections[question.id] {
                let oldOptions = previous.questions[old].options
                selections[question.id] = oldOptions.indices.contains(selection)
                    ? question.options.firstIndex(where: { $0.title == oldOptions[selection].title }) : question.options.count
            }
            if previous.skippedIDs.contains(question.id) { skippedIDs.insert(question.id) }
            updatePlaceholder(index)
        }
        if previous.questions.indices.contains(previous.currentIndex),
           let index = questions.firstIndex(where: { $0.id == previous.questions[previous.currentIndex].id }) { currentIndex = index }
        needsReflow = true
        reflow(width: frame.width)
    }
    func updateAppearance(scale: CGFloat, fontSize: CGFloat) {
        guard self.scale != scale || self.fontSize != fontSize else { return }
        self.scale = scale
        self.fontSize = fontSize
        for input in inputs { input.update(font: .systemFont(ofSize: fontSize), editable: !isSubmitting) }
        needsReflow = true
    }
    func reflow(width: CGFloat) {
        guard questions.indices.contains(currentIndex), needsReflow || frame.width != width || layoutPage != currentIndex else { return }
        needsReflow = false
        layoutPage = currentIndex
        let question = questions[currentIndex]
        choices.skipped = skippedIDs.contains(question.id)
        choices.option = selections[question.id]
        let page = QuestionPage(question: question, page: currentIndex, count: questions.count, width: width,
                                scale: scale, fontSize: fontSize, editor: editors[currentIndex], choices: choices,
                                select: { [weak self] in self?.selectOption($0) })
        let content: NSHostingView<QuestionPage>
        if let host { host.rootView = page; content = host }
        else { content = NSHostingView(rootView: page); host = content; addSubview(content) }
        let size = NSSize(width: width, height: ceil(content.fittingSize.height))
        content.frame = NSRect(origin: .zero, size: size)
        setFrameSize(size)
        window?.invalidateCursorRects(for: self)
    }

    private func navigate(to index: Int) {
        window?.makeFirstResponder(nil)
        currentIndex = index
        onNavigate()
        onChange()
    }
    func previousPage() { if canGoBack { navigate(to: currentIndex - 1) } }
    func skipPage() {
        guard canSkip else { return }
        if questions[currentIndex].skipsWholeForm {
            skippedIDs = Set(questions.map(\.id)); onSkipAll(); return
        }
        skippedIDs.insert(questions[currentIndex].id)
        choices.skipped = true
        if !isLast { navigate(to: currentIndex + 1) }
        else if answers.isEmpty { onSkipAll() }
        else { onNavigate(); onChange() }
    }
    func advance() {
        guard canAdvance else { return }
        if isLast { onSubmit() } else { navigate(to: currentIndex + 1) }
    }
    private func selectOption(_ index: Int) {
        guard canSkip else { return }
        let question = questions[currentIndex]
        skippedIDs.remove(question.id)
        choices.skipped = false
        selections[question.id] = index
        choices.option = index
        updatePlaceholder(currentIndex)
        onChange()
    }
    private func updatePlaceholder(_ index: Int) {
        let question = questions[index]
        let chosen = selections[question.id]
        let key = chosen.map { question.options.indices.contains($0) ? "questionForm.selectOption.text" : "questionForm.text" }
            ?? (question.options.isEmpty ? "questionForm.text" : "questionForm.text.2")
        inputs[index].placeholder = L10n.text(.tasks, key)
    }
    private func changedInput(_ index: Int) {
        let question = questions[index]
        skippedIDs.remove(question.id)
        if !question.options.isEmpty, selections[question.id].map({ !question.options.indices.contains($0) }) ?? true {
            selections[question.id] = inputs[index].string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : question.options.count
        }
        if index == currentIndex {
            if choices.skipped { choices.skipped = false }
            if choices.option != selections[question.id] { choices.option = selections[question.id] }
        }
        onChange()
    }
}

final class QuestionResizeDelegate: NSObject, NSWindowDelegate {
    var resized: () -> Void = {}
    func windowDidResize(_ notification:Notification) {
        guard let window = notification.object as? NSWindow,window.inLiveResize else {return}
        resized()
    }
}
