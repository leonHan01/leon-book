import AppKit
import Foundation
import LeonBookPublishingModule

extension NativeAppModel {
    var isFilteringQuestions: Bool {
        questionSession.isFiltering
    }

    var hotQuestions: [NativeQuestion] { questionSession.hotQuestions }

    func reloadQuestionList(selecting questionID: String? = nil) async throws {
        guard !Task.isCancelled else { return }
        let loadingID = loadingOperations.begin(.questions)
        defer { loadingOperations.end(loadingID) }
        questionListGeneration += 1
        let request = questionListGeneration
        let generation = workspaceGeneration
        let activeStore = store
        let requestedSearch = questionSearchText
        let requestedTag = selectedQuestionTag
        let currentQuestionID = selectedQuestion?.id
        let preferredQuestionID = questionID ?? currentQuestionID
        func requestIsCurrent() -> Bool {
            !Task.isCancelled && request == questionListGeneration
                && generation == workspaceGeneration
                && requestedSearch == questionSearchText && requestedTag == selectedQuestionTag
        }
        let loadedQuestions = try await activeStore.listQuestions(
            searchText: requestedSearch,
            tag: requestedTag
        )
        guard requestIsCurrent() else { return }
        let loadedFacets = try await activeStore.listQuestionTagFacets()
        let loadedTotal = try await activeStore.countQuestions()
        let loadedHotQuestions = try await activeStore.listHotQuestions()
        guard requestIsCurrent() else { return }
        let nextSelection = preferredQuestionID.flatMap { preferredID in
            loadedQuestions.first(where: { $0.id == preferredID })
                ?? loadedHotQuestions.first(where: { $0.id == preferredID })
        }
        let loadedAnswers: [NativeQuestionAnswer]
        if let nextSelection {
            loadedAnswers = try await activeStore.listQuestionAnswers(questionID: nextSelection.id)
        } else {
            loadedAnswers = []
        }

        guard requestIsCurrent() else { return }

        let selectionChangedWhileLoading = selectedQuestion?.id != currentQuestionID
        let hasAnswerDraft = !questionAnswerDraft.isEmpty || editingQuestionAnswerID != nil
        let wouldDiscardAnswer = hasAnswerDraft && nextSelection?.id != selectedQuestion?.id
        if selectionChangedWhileLoading || wouldDiscardAnswer {
            questionSession.applyList(
                questions: loadedQuestions, hotQuestions: loadedHotQuestions,
                totalCount: loadedTotal, tagFacets: loadedFacets
            )
            return
        }

        let discardedMedia = questionSession.applyReload(
            questions: loadedQuestions,
            hotQuestions: loadedHotQuestions,
            totalCount: loadedTotal,
            tagFacets: loadedFacets,
            selectedQuestion: nextSelection,
            answers: loadedAnswers
        )
        discardUnreferencedMedia(discardedMedia)
    }

    func refreshQuestionList(after delay: TimeInterval = 0) {
        questionSearchTask?.cancel()
        questionSearchTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            do {
                try await self.reloadQuestionList()
            } catch {
                guard !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    func selectQuestion(_ question: NativeQuestion) -> Bool {
        guard privacyModeEnabled || !question.isPrivate else { return false }
        if question.id == selectedQuestion?.id {
            recordQuestionView(questionID: question.id)
            return true
        }
        if !questionAnswerDraft.isEmpty || editingQuestionAnswerID != nil {
            guard confirmDiscardQuestionAnswerDraft() else { return false }
        }
        let discardedMedia = questionSession.beginSelecting(question)
        discardUnreferencedMedia(discardedMedia)
        if let concealed = concealedQuestionAnswerDrafts.removeValue(forKey: question.id) {
            questionAnswerDraft = concealed.draft
            editingQuestionAnswerID = concealed.id
            editingQuestionAnswerUpdatedAt = concealed.updatedAt
        }
        let generation = workspaceGeneration
        let activeStore = store
        recordQuestionView(questionID: question.id)
        Task {
            defer {
                if generation == workspaceGeneration, selectedQuestion?.id == question.id {
                    isLoadingQuestionAnswers = false
                }
            }
            do {
                let loadedAnswers = try await activeStore.listQuestionAnswers(questionID: question.id)
                guard generation == workspaceGeneration, selectedQuestion?.id == question.id else { return }
                questionAnswers = loadedAnswers
                errorMessage = nil
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
        return true
    }

    @discardableResult
    func recordQuestionView(questionID: String) -> Task<Void, Never> {
        let generation = workspaceGeneration
        let activeStore = store
        return Task { [weak self] in
            do {
                let viewed = try await activeStore.recordQuestionView(id: questionID)
                let hotQuestions = try await activeStore.listHotQuestions()
                guard let self, generation == workspaceGeneration else { return }
                questionSession.hotQuestions = hotQuestions
                if let index = questions.firstIndex(where: { $0.id == questionID }) {
                    questions[index] = questions[index].withViewCount(viewed.viewCount)
                }
                if let selected = selectedQuestion, selected.id == questionID {
                    selectedQuestion = selected.withViewCount(viewed.viewCount)
                }
            } catch {
                guard let self, generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func selectQuestionTag(_ tag: String?) {
        let normalized = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedQuestionTag = normalized?.isEmpty == false ? normalized : nil
        refreshQuestionList()
    }

    func clearQuestionFilters() {
        questionSearchText = ""
        selectedQuestionTag = nil
        refreshQuestionList()
    }

    func publishQuestion(title: String, body: String, tagsText: String, isPrivate: Bool = false) async -> Bool {
        guard authorizeFirstPartyModule(
            PublishingFirstPartyModule.id,
            permission: .contentPublish,
            action: "发布问题"
        ) else { return false }
        recordFirstPartyModuleEvent(
            moduleID: PublishingFirstPartyModule.id,
            name: "publishing.requested",
            payload: ["kind": "question"]
        )
        guard !isBackingUp, !isPublishingQuestion else { return false }
        let workspace = workspaceGeneration
        let publishingStore = store
        isPublishingQuestion = true
        defer { if store === publishingStore { isPublishingQuestion = false } }
        do {
            try FirstPartyPublicationPolicy.validate(.init(
                kind: .question,
                title: title,
                body: body
            ))
            let saved = try await store.saveQuestion(
                title: title,
                body: body,
                tags: NativeQuestionTag.parse(tagsText),
                isPrivate: isPrivate
            )
            guard workspace == workspaceGeneration else { return true }
            questionSearchText = ""
            selectedQuestionTag = nil
            await refreshPublishedQuestion(selecting: saved.id, workspace: workspace)
            guard workspace == workspaceGeneration else { return true }
            recordFirstPartyModuleEvent(
                moduleID: PublishingFirstPartyModule.id,
                name: "publishing.completed",
                payload: ["kind": "question", "id": saved.id]
            )
            return true
        } catch {
            if workspace == workspaceGeneration { errorMessage = error.localizedDescription }
            return false
        }
    }

    func changeQuestionPrivacy(_ question: NativeQuestion) async {
        let activeStore = store
        do {
            try await activeStore.setQuestionPrivacy(id: question.id, isPrivate: !question.isPrivate, expectedUpdatedAt: question.updatedAt)
            guard activeStore === store else { return }
            NativeWorkspaceWindows.reloadAfterContentPrivacyChange(in: activeStore.rootURL, excluding: self, questionIDs: [question.id])
            if !privacyModeEnabled {
                questionListGeneration += 1
                questions.removeAll { $0.id == question.id }
                questionSession.hotQuestions.removeAll { $0.id == question.id }
                questionTagFacets = []
                selectedQuestionTag = nil
                concealQuestionDetail(id: question.id)
                invalidateContentPreviews()
            }
            try await reloadQuestionList()
            scheduleBackup()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func uploadQuestionAnswerPastedImages(_ images: [NSImage]) {
        guard !isBackingUp, !isUploadingMedia, let questionID = selectedQuestion?.id else { return }
        let remaining = max(0, 9 - questionAnswerDraft.images.count)
        guard remaining > 0 else {
            errorMessage = NativeLocalization.text("每个回答最多添加 9 张图片。")
            return
        }
        let imagesToUpload = Array(images.prefix(remaining))
        guard !imagesToUpload.isEmpty else { return }

        let activeStore = store
        Task {
            let generation = beginUpload()
            defer { endUpload() }
            do {
                let uploadedImages = try await NativeMediaUpload.images(
                    imagesToUpload,
                    destination: .questionAnswers,
                    temporaryNamePrefix: "question-answer",
                    store: activeStore
                )
                guard generation == workspaceGeneration, selectedQuestion?.id == questionID else {
                    try? await activeStore.discardUnreferencedMedia(uploadedImages)
                    return
                }
                questionAnswerDraft.images.append(contentsOf: uploadedImages)
                try await refreshActivity()
                scheduleBackup()
                errorMessage = nil
            } catch {
                guard generation == workspaceGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func removeQuestionAnswerImage(_ image: NativeMedia) {
        questionAnswerDraft.images.removeAll { $0.id == image.id }
        discardUnreferencedMedia([image])
    }

    @discardableResult
    func beginEditingQuestionAnswer(_ answer: NativeQuestionAnswer) -> Bool {
        guard !isPublishingQuestionAnswer, answer.questionID == selectedQuestion?.id else { return false }
        if editingQuestionAnswerID == answer.id { return true }
        if !questionAnswerDraft.isEmpty || editingQuestionAnswerID != nil {
            guard confirmDiscardQuestionAnswerDraft() else { return false }
        }
        let discardedMedia = questionSession.beginEditing(answer)
        discardUnreferencedMedia(discardedMedia)
        errorMessage = nil
        return true
    }

    func cancelQuestionAnswerEditing() {
        guard !isPublishingQuestionAnswer else { return }
        let discardedMedia = questionSession.discardAnswerDraft()
        discardUnreferencedMedia(discardedMedia)
        errorMessage = nil
    }

    func publishQuestionAnswer() async -> Bool {
        guard authorizeFirstPartyModule(
            PublishingFirstPartyModule.id,
            permission: .contentPublish,
            action: "发布回答"
        ) else { return false }
        recordFirstPartyModuleEvent(
            moduleID: PublishingFirstPartyModule.id,
            name: "publishing.requested",
            payload: ["kind": "answer"]
        )
        guard !isBackingUp, !isUploadingMedia, !isPublishingQuestionAnswer,
              let selectedQuestion, !questionAnswerDraft.isEmpty else { return false }
        let workspace = workspaceGeneration
        let submittedDraft = questionAnswerDraft
        let submittedID = editingQuestionAnswerID
        let publishingStore = store
        isPublishingQuestionAnswer = true
        defer { if store === publishingStore { isPublishingQuestionAnswer = false } }
        do {
            try FirstPartyPublicationPolicy.validate(.init(
                kind: .answer,
                body: submittedDraft.body,
                attachmentCount: submittedDraft.images.count
            ))
            let saved: NativeQuestionAnswer
            if let submittedID, let editingQuestionAnswerUpdatedAt {
                saved = try await store.updateQuestionAnswer(
                    id: submittedID,
                    body: submittedDraft.body,
                    images: submittedDraft.images,
                    expectedUpdatedAt: editingQuestionAnswerUpdatedAt
                )
            } else {
                saved = try await store.saveQuestionAnswer(
                    questionID: selectedQuestion.id,
                    body: submittedDraft.body,
                    images: submittedDraft.images
                )
            }
            // A privacy change invalidates list requests, not a committed answer.
            guard store === publishingStore else { return true }
            if let hidden = concealedQuestionAnswerDrafts[selectedQuestion.id], hidden.id == submittedID {
                concealedQuestionAnswerDrafts[selectedQuestion.id] = hidden.draft == submittedDraft
                    ? nil : (hidden.draft, saved.id, saved.updatedAt)
            } else if self.selectedQuestion?.id == selectedQuestion.id, editingQuestionAnswerID == submittedID {
                if questionAnswerDraft == submittedDraft {
                    questionSession.discardAnswerDraft()
                } else {
                    editingQuestionAnswerID = saved.id
                    editingQuestionAnswerUpdatedAt = saved.updatedAt
                }
            }
            await refreshPublishedQuestion(selecting: self.selectedQuestion?.id, workspace: workspaceGeneration)
            guard workspace == workspaceGeneration else { return true }
            recordFirstPartyModuleEvent(
                moduleID: PublishingFirstPartyModule.id,
                name: "publishing.completed",
                payload: ["kind": "answer", "questionID": selectedQuestion.id]
            )
            return true
        } catch {
            guard workspace == workspaceGeneration else { return false }
            if let storeError = error as? NativeStoreError,
               case .questionAnswerConflict = storeError {
                try? await reloadQuestionList()
            }
            if workspace == workspaceGeneration { errorMessage = error.localizedDescription }
            return false
        }
    }

    private func refreshPublishedQuestion(selecting id: String?, workspace: Int) async {
        scheduleBackup()
        do {
            try await reloadQuestionList(selecting: id)
            if workspace == workspaceGeneration { errorMessage = nil }
        } catch {
            if workspace == workspaceGeneration {
                errorMessage = NativeLocalization.text("已保存，刷新问答列表失败：\(error.localizedDescription)")
            }
        }
    }

    private func confirmDiscardQuestionAnswerDraft() -> Bool {
        guard !questionAnswerDraft.isEmpty || editingQuestionAnswerID != nil else { return true }
        let alert = NSAlert()
        alert.messageText = NativeLocalization.text("放弃未发布的回答？")
        alert.informativeText = NativeLocalization.text("当前回答草稿中的 Markdown 内容和图片将被放弃。")
        alert.addButton(withTitle: NativeLocalization.text("继续编辑"))
        alert.addButton(withTitle: NativeLocalization.text("放弃")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
